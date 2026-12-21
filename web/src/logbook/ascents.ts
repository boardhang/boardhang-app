// Online-first logbook store. Unlike the iOS app (offline-first SwiftData + a sync
// manager), the web client reads and writes the shared Supabase `ascents` table
// directly: it's a viewer + logger that round-trips every change. Cross-device works
// because iOS and web are peers on the same owner-scoped table (migration 0002).
//
// Reads: all of the signed-in user's non-deleted ascents (RLS scopes to the owner),
// newest first, paged past the server's 1000-row read cap (fetchAllAscentRows). The
// whole logbook is loaded, not a window: stats, sessions, sent markers and the CSV
// export all read this one list. Board filtering is applied by the screen, mirroring iOS.
// Writes: optimistic local update + a Supabase upsert/update; on failure we roll the
// optimistic change back and surface the error. Deletes are soft (deleted = true).
// A load takes several requests on a big logbook, so loads and writes overlap: only
// the latest load publishes, and it keeps the writes made while it ran (LoadInFlight).
//
// Reactive via useSyncExternalStore, same shape as boardStore / recentsStore.

import { useEffect, useSyncExternalStore } from 'react'
import { supabase } from '../supabase/client'
import { useAuth } from '../auth/AuthProvider'
import { attemptId } from './attemptId'
import { ascentIdentity } from './problemHistory'

export interface Ascent {
  id: string
  /** ISO-8601 timestamp. */
  date: string
  sourceCatalogId: string | null
  userProblemId: string | null
  problemName: string
  problemGrade: string
  votedGrade: string
  tries: number
  stars: number
  comment: string
  sent: boolean
  boardLayoutId: number
}

/** Fields needed to create a new ascent. `id` is supplied by the caller — a random
 *  UUID for a send, or the deterministic attempt id for an unsent same-day attempt. */
export interface NewAscent {
  id: string
  date: string
  sourceCatalogId: string | null
  userProblemId?: string | null
  problemName: string
  problemGrade: string
  votedGrade: string
  tries: number
  stars: number
  comment: string
  sent: boolean
  boardLayoutId: number
}

/** Mutable fields when editing an existing ascent. */
export interface AscentPatch {
  date: string
  votedGrade: string
  tries: number
  stars: number
  comment: string
  sent: boolean
}

// ─── Row mapping (snake_case Postgres ↔ camelCase model) ──────────────────────

interface AscentRow {
  id: string
  date: string
  source_catalog_id: string | null
  user_problem_id: string | null
  problem_name: string
  problem_grade: string
  voted_grade: string
  tries: number
  stars: number
  comment: string
  sent: boolean
  board_layout_id: number
}

function fromRow(r: AscentRow): Ascent {
  return {
    id: r.id,
    date: r.date,
    sourceCatalogId: r.source_catalog_id,
    userProblemId: r.user_problem_id,
    problemName: r.problem_name,
    problemGrade: r.problem_grade,
    votedGrade: r.voted_grade,
    tries: r.tries,
    stars: r.stars,
    comment: r.comment,
    sent: r.sent,
    boardLayoutId: r.board_layout_id,
  }
}

// ─── Reactive store ───────────────────────────────────────────────────────────

export type AscentsStatus = 'idle' | 'loading' | 'loaded' | 'error'

export interface AscentsState {
  status: AscentsStatus
  /** Non-deleted ascents for the signed-in user, newest first. */
  ascents: Ascent[]
  error: string | null
}

let state: AscentsState = { status: 'idle', ascents: [], error: null }
const listeners = new Set<() => void>()

function setState(next: Partial<AscentsState>): void {
  state = { ...state, ...next }
  for (const l of listeners) l()
}

function sortNewestFirst(list: Ascent[]): Ascent[] {
  return [...list].sort((a, b) => b.date.localeCompare(a.date))
}

async function currentUserId(): Promise<string | null> {
  if (!supabase) return null
  const { data } = await supabase.auth.getSession()
  return data.session?.user.id ?? null
}

// ─── Loads in flight ──────────────────────────────────────────────────────────

/**
 * Bookkeeping for the load that is running. A big logbook is several requests long,
 * so things happen while it runs:
 *  - `writes`: every ascent saved or removed locally since the load started (null =
 *    removed). The load may have read those rows before the write reached the server,
 *    so its result is patched with them before it is published.
 *  - `newestPage`: the first page of the read, which holds today's rows. A tap that
 *    can't wait for the whole load (settleAscents gives up after its cap) reads it
 *    through getAscentsSnapshot; it is never published to the store on its own.
 */
interface LoadInFlight {
  writes: Map<string, Ascent | null>
  newestPage: Ascent[] | null
}

/** Counts loads and resets. A load whose number is no longer the current one was
 *  overtaken by a newer load or by a reset (sign-out), and drops what it read. */
let loadGeneration = 0
let loadInFlight: LoadInFlight | null = null

/** Tell the load in flight (if any) about a local write, so its result keeps it.
 *  Called wherever a write changes the store's rows, so the two stay in step.
 *  Returns an undo for a write the server then refused. */
function noteLocalWrite(id: string, row: Ascent | null): () => void {
  const writes = loadInFlight?.writes
  if (!writes) return () => {}
  const had = writes.has(id)
  const before = writes.get(id) ?? null
  writes.set(id, row)
  return () => {
    if (had) writes.set(id, before)
    else writes.delete(id)
  }
}

/** `rows` with the local writes laid over them, newest first. */
function withLocalWrites(rows: Ascent[], writes: Map<string, Ascent | null>): Ascent[] {
  const byId = new Map(rows.map((a) => [a.id, a]))
  for (const [id, row] of writes) {
    if (row) byId.set(id, row)
    else byId.delete(id)
  }
  return sortNewestFirst([...byId.values()])
}

/** Undo one failed write: put that row back the way it was (or take it out), leaving
 *  every other row as it is NOW. A load may have published since the write began, so
 *  restoring the whole earlier list would throw that load away. */
function restoreRow(id: string, before: Ascent | undefined): void {
  const rest = state.ascents.filter((a) => a.id !== id)
  setState({ ascents: before ? sortNewestFirst([before, ...rest]) : rest })
}

/** Rows per request when reading the logbook. Hosted PostgREST caps every read at
 *  1000 rows (the project's max-rows setting) and returns the first 1000 WITHOUT an
 *  error, so the page must not exceed the cap or a page would come back short and end
 *  the read early. */
const PAGE_SIZE = 1000

/**
 * Every non-deleted ascent row of the signed-in user (RLS scopes to the owner), read
 * a page at a time until a short page says there are no more. Offset paging over a
 * stable order (date, then id as the tie-breaker), deduplicated by id: a row logged
 * on another device mid-read shifts later rows down one place, so one row can come
 * back twice. (A row deleted mid-read shifts them up and one row can be missed until
 * the next load; the window is the gap between two requests, and only logbooks past
 * one page have it.) Any failed page fails the whole read, so the caller never
 * publishes a half-loaded logbook.
 *
 * `isCurrent` is asked after every page: once the load has been overtaken the read
 * stops and returns null. `onNewestPage` gets the first page as soon as it lands.
 */
async function fetchAllAscentRows(
  client: NonNullable<typeof supabase>,
  isCurrent: () => boolean,
  onNewestPage: (rows: AscentRow[]) => void,
): Promise<{ rows: AscentRow[]; error: string | null } | null> {
  const byId = new Map<string, AscentRow>()
  for (let from = 0; ; from += PAGE_SIZE) {
    const { data, error } = await client
      .from('ascents')
      .select('*')
      .eq('deleted', false)
      .order('date', { ascending: false })
      .order('id', { ascending: true })
      .range(from, from + PAGE_SIZE - 1)
    if (!isCurrent()) return null
    if (error) return { rows: [], error: error.message }
    const page = (data ?? []) as AscentRow[]
    if (from === 0) onNewestPage(page)
    for (const row of page) byId.set(row.id, row)
    if (page.length < PAGE_SIZE) return { rows: [...byId.values()], error: null }
  }
}

/** Fetch the signed-in user's ascents, all of them (paged past the server's row cap).
 *  Signed-out / unconfigured → an empty loaded set (the screen shows its sign-in
 *  prompt). Best-effort: a network failure lands in the `error` status without
 *  clearing whatever was already shown.
 *
 *  Only the latest load publishes: one overtaken by a newer load, or by a reset
 *  (sign-out), drops what it read. A load also drops its rows when the signed-in user
 *  at the end is not the one it started for, so two accounts never share a list, and
 *  starts over for whoever is signed in now. */
export async function loadAscents(): Promise<void> {
  const generation = ++loadGeneration
  const isCurrent = () => generation === loadGeneration
  if (!supabase) {
    loadInFlight = null
    setState({ status: 'loaded', ascents: [], error: null })
    return
  }
  const userId = await currentUserId()
  if (!isCurrent()) return
  if (!userId) {
    loadInFlight = null
    setState({ status: 'loaded', ascents: [], error: null })
    return
  }
  // A load that overtakes one still running takes over its bookkeeping: a write made
  // during the older load may not have reached the server before this one reads.
  const load: LoadInFlight = loadInFlight ?? { writes: new Map(), newestPage: null }
  loadInFlight = load
  setState({ status: 'loading', error: null })
  const result = await fetchAllAscentRows(supabase, isCurrent, (rows) => {
    load.newestPage = rows.map(fromRow)
  })
  if (!result) return
  if (result.error) {
    loadInFlight = null
    setState({ status: 'error', error: result.error })
    return
  }
  // The pages were each read under whatever session was current at the time.
  const userAtEnd = await currentUserId()
  if (!isCurrent()) return
  if (userAtEnd !== userId) {
    resetAscents()
    return loadAscents()
  }
  loadInFlight = null
  setState({
    status: 'loaded',
    ascents: withLocalWrites(result.rows.map(fromRow), load.writes),
    error: null,
  })
}

/** Clear the store (e.g. on sign-out) so one user's logbook never bleeds into the next.
 *  Also retires any load still running, so its rows are never published afterwards. */
export function resetAscents(): void {
  loadGeneration++
  loadInFlight = null
  setState({ status: 'idle', ascents: [], error: null })
}

/** The freshest rows known right now, WITHOUT waiting for a React re-render — event
 *  handlers that just awaited a write or settleAscents need a fresh snapshot, not the
 *  render-closure array. Normally the store's rows. While a load is still running it
 *  also holds that load's newest page (today's rows), laid over the store's rows, with
 *  the writes made during the load on top: settleAscents can give up before a long
 *  load ends, and the sent-today check must not read an empty or stale list then. */
export function getAscentsSnapshot(): Ascent[] {
  const load = loadInFlight
  if (!load?.newestPage) return state.ascents
  const byId = new Map(state.ascents.map((a) => [a.id, a]))
  for (const a of load.newestPage) byId.set(a.id, a)
  return withLocalWrites([...byId.values()], load.writes)
}

/** The whole store state (status, rows, error) without subscribing. */
export function getAscentsState(): AscentsState {
  return state
}

/**
 * Resolve once the store has settled enough for a read-your-history decision (the
 * sent-today gate, the absorb seed). Kicks off a (re)load when idle or errored — a
 * user-initiated retry — and waits for the in-flight load either way, capped so a
 * hung fetch can't wedge the tap; on timeout or a failed load the caller proceeds
 * with whatever getAscentsSnapshot holds. A big logbook's load is several requests
 * and can outlast the cap, which is why that snapshot includes the load's newest
 * page as soon as it has landed.
 */
export async function settleAscents(capMs = 5000): Promise<void> {
  if (!supabase) return
  if (state.status === 'loaded') return
  const load: Promise<void> =
    state.status === 'loading'
      ? new Promise((resolve) => {
          const unsub = subscribe(() => {
            if (state.status !== 'loading') {
              unsub()
              resolve()
            }
          })
        })
      : loadAscents()
  await Promise.race([load, new Promise<void>((resolve) => setTimeout(resolve, capMs))])
}

/**
 * Create (or upsert) an ascent. Sends use a random id (upsert is a plain insert);
 * unsent attempts pass the deterministic attempt id so re-logging the same problem/day
 * merges onto one row (last-write-wins), matching the server's partial unique index.
 * Optimistic: the row appears immediately and is reconciled with the server copy.
 */
export async function createAscent(input: NewAscent): Promise<void> {
  const optimistic: Ascent = {
    id: input.id,
    date: input.date,
    sourceCatalogId: input.sourceCatalogId,
    userProblemId: input.userProblemId ?? null,
    problemName: input.problemName,
    problemGrade: input.problemGrade,
    votedGrade: input.votedGrade,
    tries: input.tries,
    stars: input.stars,
    comment: input.comment,
    sent: input.sent,
    boardLayoutId: input.boardLayoutId,
  }
  const before = state.ascents.find((a) => a.id === optimistic.id)
  // Replace any existing row with the same id (attempt merge), else prepend.
  const withoutDup = state.ascents.filter((a) => a.id !== optimistic.id)
  setState({ ascents: sortNewestFirst([optimistic, ...withoutDup]) })
  const forgetWrite = noteLocalWrite(optimistic.id, optimistic)
  const rollBack = () => {
    forgetWrite()
    restoreRow(optimistic.id, before)
  }

  if (!supabase) return
  const userId = await currentUserId()
  if (!userId) {
    rollBack()
    throw new Error('You need to be signed in to log an ascent.')
  }
  const { data, error } = await supabase
    .from('ascents')
    .upsert(
      {
        id: input.id,
        user_id: userId,
        date: input.date,
        source_catalog_id: input.sourceCatalogId,
        user_problem_id: input.userProblemId ?? null,
        problem_name: input.problemName,
        problem_grade: input.problemGrade,
        voted_grade: input.votedGrade,
        tries: input.tries,
        stars: input.stars,
        comment: input.comment,
        sent: input.sent,
        board_layout_id: input.boardLayoutId,
        deleted: false,
      },
      { onConflict: 'id' },
    )
    .select()
    .single()
  if (error) {
    rollBack()
    throw new Error(error.message)
  }
  // Reconcile with the server representation (authoritative id/fields).
  const saved = fromRow(data as AscentRow)
  noteLocalWrite(saved.id, saved)
  setState({
    ascents: sortNewestFirst([saved, ...state.ascents.filter((a) => a.id !== saved.id)]),
  })
}

/**
 * Add unsent tries to today's attempt row for a problem — the deferred flush of the
 * inline "Log try" stepper. Mirrors iOS `flushPending` + `revive`: same-day attempts
 * converge on one row via the deterministic attempt id, and the tries ACCUMULATE
 * (existing + added) rather than overwrite, so multiple sessions the same day sum up.
 */
export async function addAttemptTries(input: {
  sourceCatalogId: string | null
  userProblemId?: string | null
  problemName: string
  problemGrade: string
  boardLayoutId: number
  /** ISO timestamp; the UTC calendar day buckets the attempt id. */
  date: string
  addTries: number
}): Promise<void> {
  if (input.addTries <= 0) return
  const id = await attemptId(ascentIdentity(input), new Date(input.date))

  // Accumulate onto any existing attempt row for today (iOS revive semantics). The
  // SERVER copy is authoritative when reachable: the local store can hold a stale
  // pre-absorb row from another tab or device, and trusting it would resurrect tries
  // a send already folded in (double-counting the day). Fall back to the local copy
  // only when the read fails or Supabase isn't configured.
  let existingTries = 0
  let serverAnswered = false
  if (supabase) {
    const { data, error } = await supabase
      .from('ascents')
      .select('tries, deleted')
      .eq('id', id)
      .maybeSingle()
    if (!error) {
      serverAnswered = true
      const row = data as { tries: number; deleted: boolean } | null
      if (row && !row.deleted) existingTries = row.tries
    }
  }
  if (!serverAnswered) {
    const local = state.ascents.find((a) => a.id === id)
    if (local) existingTries = local.tries
  }

  await createAscent({
    id,
    date: input.date,
    sourceCatalogId: input.sourceCatalogId,
    userProblemId: input.userProblemId ?? null,
    problemName: input.problemName,
    problemGrade: input.problemGrade,
    votedGrade: input.problemGrade,
    tries: existingTries + input.addTries,
    stars: 0,
    comment: '',
    sent: false,
    boardLayoutId: input.boardLayoutId,
  })
}

/** Edit an existing ascent (optimistic; rolls back on failure). */
export async function updateAscent(id: string, patch: AscentPatch): Promise<void> {
  const before = state.ascents.find((a) => a.id === id)
  const edited = before ? { ...before, ...patch } : undefined
  let forgetWrite = () => {}
  if (edited) {
    setState({
      ascents: sortNewestFirst(state.ascents.map((a) => (a.id === id ? edited : a))),
    })
    forgetWrite = noteLocalWrite(id, edited)
  }
  if (!supabase) return
  const { error } = await supabase
    .from('ascents')
    .update({
      date: patch.date,
      voted_grade: patch.votedGrade,
      tries: patch.tries,
      stars: patch.stars,
      comment: patch.comment,
      sent: patch.sent,
    })
    .eq('id', id)
  if (error) {
    forgetWrite()
    if (before) restoreRow(id, before)
    throw new Error(error.message)
  }
}

/**
 * Finish an absorb: soft-delete the attempt row whose tries a send just folded in —
 * but only while the row still holds exactly those tries. A peer device or tab may
 * have added tries while the sheet sat open; deleting then would silently destroy
 * them, so on any mismatch (or an unverifiable read) the row is left in place — a
 * visible leftover beats invisible loss.
 */
export async function absorbAttemptRow(id: string, expectedTries: number): Promise<void> {
  if (supabase) {
    const { data, error } = await supabase
      .from('ascents')
      .select('tries, deleted')
      .eq('id', id)
      .maybeSingle()
    if (error) return
    const row = data as { tries: number; deleted: boolean } | null
    if (!row || row.deleted || row.tries !== expectedTries) return
  }
  await deleteAscent(id)
}

/** Soft-delete an ascent (optimistic remove; rolls back on failure). */
export async function deleteAscent(id: string): Promise<void> {
  const before = state.ascents.find((a) => a.id === id)
  setState({ ascents: state.ascents.filter((a) => a.id !== id) })
  const forgetWrite = noteLocalWrite(id, null)
  if (!supabase) return
  const { error } = await supabase.from('ascents').update({ deleted: true }).eq('id', id)
  if (error) {
    forgetWrite()
    if (before) restoreRow(id, before)
    throw new Error(error.message)
  }
}

function subscribe(listener: () => void): () => void {
  listeners.add(listener)
  return () => listeners.delete(listener)
}

function getSnapshot(): AscentsState {
  return state
}

/** Reactive view of the logbook store. */
export function useAscents(): AscentsState {
  return useSyncExternalStore(subscribe, getSnapshot)
}

/**
 * Reactive ascents, with the auth-gated load lifecycle attached: loads on sign-in
 * (after the initial session restore, so an established user doesn't flash signed-out)
 * and clears on sign-out. Any screen that surfaces sent/logged state uses this so the
 * "load-if-signed-in / reset-if-not" policy lives in one place, not copied per screen.
 */
export function useEnsureAscentsLoaded(): AscentsState {
  const { status, isRestoring } = useAuth()
  const signedIn = status !== 'signedOut'
  useEffect(() => {
    if (isRestoring) return
    if (signedIn) void loadAscents()
    else resetAscents()
  }, [signedIn, isRestoring])
  return useAscents()
}
