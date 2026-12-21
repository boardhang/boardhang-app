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
// A load takes several requests on a big logbook, so loads and writes overlap: one
// load runs at a time (a second call joins it), and what it publishes keeps the
// writes made while it ran (LoadInFlight).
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

/** Who is signed in, or why that could not be read. A session read that fails is not
 *  a sign-out: with the access token expired and the refresh request failing (a phone
 *  waking on gym wifi), auth-js hands back no session AND an error, and the user is
 *  still signed in. Callers must not treat that as "nobody". */
async function currentUser(): Promise<{ userId: string | null; error: string | null }> {
  if (!supabase) return { userId: null, error: null }
  try {
    const { data, error } = await supabase.auth.getSession()
    if (data.session) return { userId: data.session.user.id, error: null }
    return { userId: null, error: error ? error.message : null }
  } catch (e) {
    return { userId: null, error: e instanceof Error ? e.message : String(e) }
  }
}

// ─── Loads in flight ──────────────────────────────────────────────────────────

/** One local save or removal of a row, from the optimistic change until the server
 *  answers. A running load is told about each one, so its result keeps them. */
interface LocalWrite {
  id: string
  /** The row as this write leaves it; null = removed. */
  row: Ascent | null
  /** Set when a load published with this write laid over its rows: the row as that
   *  load read it (undefined = not there). If the server then refuses the write, this
   *  is what goes back, not what the store held when the write began: before a first
   *  load the store is empty although the server has the row. */
  readByLoad?: { row: Ascent | undefined }
}

/** Local writes the server has not answered yet, oldest first. A load that starts
 *  now may read their rows before they reach the server, so it begins with these. */
const openWrites = new Set<LocalWrite>()

/**
 * Bookkeeping for the load that is running. A big logbook is several requests long,
 * so things happen while it runs:
 *  - `writes`: every local write still unanswered when the load started or made
 *    since, oldest first. The load may have read those rows before the write reached
 *    the server, so its result is patched with them before it is published.
 *  - `newestPage`: the first page of the read, which holds today's rows. A tap that
 *    can't wait for the whole load (settleAscents gives up after its cap) reads it
 *    through getAscentsSnapshot; it is never published to the store on its own.
 *  - `userId`, `done`, `progressAt`: a second loadAscents call for the same user
 *    joins this load through `done`, for as long as `progressAt` (the start, then
 *    each page landing) is recent.
 */
interface LoadInFlight {
  userId: string
  writes: LocalWrite[]
  newestPage: Ascent[] | null
  done: Promise<void>
  progressAt: number
}

/** A running load that has not got anywhere for this long counts as hung, and the
 *  next loadAscents call replaces it instead of joining it. */
const STALLED_AFTER_MS = 10_000

/** Counts loads and resets. A load whose number is no longer the current one was
 *  replaced by a newer load or by a reset (sign-out), and drops what it read. */
let loadGeneration = 0
let loadInFlight: LoadInFlight | null = null
/** Counts resets alone, for a loadAscents call that is still reading the session. */
let resets = 0

/** Start a local write: called right after the optimistic change to the store's rows,
 *  so the store and the load in flight (if any) stay in step. */
function beginLocalWrite(id: string, row: Ascent | null): LocalWrite {
  const write: LocalWrite = { id, row }
  openWrites.add(write)
  loadInFlight?.writes.push(write)
  return write
}

/** The server took the write. A load in flight keeps it: that load may have read the
 *  row before the write landed. */
function finishLocalWrite(write: LocalWrite): void {
  openWrites.delete(write)
}

/** The server refused the write: take it back, and only it. A load in flight forgets
 *  it. The store's row goes back to what a load read underneath it, or else to what
 *  it was when the write began (`before`) — unless the store no longer shows this
 *  write's row: a later write to the same row, or a load that never knew of this one,
 *  has replaced it, and that newer row stays. */
function undoLocalWrite(write: LocalWrite, before: Ascent | undefined): void {
  openWrites.delete(write)
  if (loadInFlight) loadInFlight.writes = loadInFlight.writes.filter((w) => w !== write)
  const shown = state.ascents.find((a) => a.id === write.id) ?? null
  if (shown !== write.row) return
  const back = write.readByLoad ? write.readByLoad.row : before
  const rest = state.ascents.filter((a) => a.id !== write.id)
  setState({ ascents: back ? sortNewestFirst([back, ...rest]) : rest })
}

/** `rows` with the local writes laid over them (the latest write to a row wins),
 *  newest first. */
function withLocalWrites(rows: Ascent[], writes: LocalWrite[]): Ascent[] {
  const byId = new Map(rows.map((a) => [a.id, a]))
  for (const { id, row } of writes) {
    if (row) byId.set(id, row)
    else byId.delete(id)
  }
  return sortNewestFirst([...byId.values()])
}

/** Rows per request when reading the logbook. Hosted PostgREST caps every read at
 *  1000 rows (the project's max-rows setting) and returns the first 1000 WITHOUT an
 *  error, so the page must not exceed the cap or a page would come back short and end
 *  the read early. */
const PAGE_SIZE = 1000

/**
 * Every non-deleted ascent row of the signed-in user (RLS scopes to the owner), read
 * a page at a time until a short page says there are no more. Each page starts after
 * the last row of the page before it, in a stable order (date, then id as the
 * tie-breaker), NOT at a row count: a row that leaves the list mid-read (a delete, an
 * absorbed attempt row, a date edit) would shift every later row up one place and a
 * count would step over one. Deduplicated by id, since a row whose date was edited
 * mid-read can come back twice. Rows written mid-read on this device are the caller's
 * to lay over the result; one logged on another device shows up on the next load.
 * Any failed page fails the whole read, so the caller never publishes a half-loaded
 * logbook.
 *
 * `isCurrent` is asked after every page: once the load has been replaced the read
 * stops and returns null. `onPage` hears of each page as it lands.
 */
async function fetchAllAscentRows(
  client: NonNullable<typeof supabase>,
  isCurrent: () => boolean,
  onPage: (rows: AscentRow[], isNewest: boolean) => void,
): Promise<{ rows: AscentRow[]; error: string | null } | null> {
  const byId = new Map<string, AscentRow>()
  let last: AscentRow | null = null
  for (;;) {
    let query = client.from('ascents').select('*').eq('deleted', false)
    if (last) {
      // Older than the last row read, or the same instant with a later id. The values
      // are quoted because a timestamp holds PostgREST's reserved `.` and `:`.
      query = query.or(
        `date.lt."${last.date}",and(date.eq."${last.date}",id.gt."${last.id}")`,
      )
    }
    const { data, error } = await query
      .order('date', { ascending: false })
      .order('id', { ascending: true })
      .limit(PAGE_SIZE)
    if (!isCurrent()) return null
    if (error) return { rows: [], error: error.message }
    const page = (data ?? []) as AscentRow[]
    onPage(page, last === null)
    for (const row of page) byId.set(row.id, row)
    if (page.length < PAGE_SIZE) return { rows: [...byId.values()], error: null }
    last = page[page.length - 1]
  }
}

/** Fetch the signed-in user's ascents, all of them (paged past the server's row cap).
 *  Signed-out / unconfigured → an empty loaded set (the screen shows its sign-in
 *  prompt). Best-effort: a network failure, or a session that could not be read, lands
 *  in the `error` status without clearing whatever was already shown.
 *
 *  One load runs at a time. A call made while a load for the same user is running
 *  joins it: every screen that shows sent state asks on mount, and starting over each
 *  time would keep a big logbook from ever finishing. Only a load that has hung is
 *  replaced, and only the latest load publishes: one replaced by a newer load, or by a
 *  reset (sign-out), drops what it read. A load also drops its rows when the signed-in
 *  user at the end is not the one it started for, so two accounts never share a list,
 *  and starts over for whoever is signed in now. */
export async function loadAscents(): Promise<void> {
  if (!supabase) {
    setState({ status: 'loaded', ascents: [], error: null })
    return
  }
  const resetsBefore = resets
  const user = await currentUser()
  // Reset (sign-out) while the session was being read: the cleared store stands.
  if (resets !== resetsBefore) return
  if (user.error) {
    // Not a sign-out. A running load goes on (it checks the session itself at its
    // end); otherwise say so and keep the rows shown.
    if (loadInFlight) return loadInFlight.done
    setState({ status: 'error', error: user.error })
    return
  }
  if (!user.userId) {
    loadGeneration++
    loadInFlight = null
    setState({ status: 'loaded', ascents: [], error: null })
    return
  }
  if (loadInFlight && loadInFlight.userId !== user.userId) resetAscents()
  const running = loadInFlight
  if (running && Date.now() - running.progressAt < STALLED_AFTER_MS) return running.done

  const generation = ++loadGeneration
  // A load that replaces a hung one takes over its bookkeeping: a write made during
  // the older load may not have reached the server before this one reads.
  const load: LoadInFlight = {
    userId: user.userId,
    writes: running?.writes ?? [...openWrites],
    newestPage: running?.newestPage ?? null,
    done: Promise.resolve(),
    progressAt: Date.now(),
  }
  loadInFlight = load
  setState({ status: 'loading', error: null })
  load.done = readAndPublish(supabase, load, generation)
  return load.done
}

/** The body of one load: read every page, then publish — unless the load was replaced
 *  or reset meanwhile, in which case it ends without touching the store. */
async function readAndPublish(
  client: NonNullable<typeof supabase>,
  load: LoadInFlight,
  generation: number,
): Promise<void> {
  const isCurrent = () => generation === loadGeneration
  const result = await fetchAllAscentRows(client, isCurrent, (rows, isNewest) => {
    load.progressAt = Date.now()
    if (isNewest) load.newestPage = rows.map(fromRow)
  })
  if (!result) return
  if (result.error) {
    loadInFlight = null
    setState({ status: 'error', error: result.error })
    return
  }
  // The pages were each read under whatever session was current at the time. With no
  // readable session a page is read signed out and comes back empty, which looks like
  // the last page: such a read is not the logbook, so it is not published.
  const userAtEnd = await currentUser()
  if (!isCurrent()) return
  if (userAtEnd.error) {
    loadInFlight = null
    setState({ status: 'error', error: userAtEnd.error })
    return
  }
  if (userAtEnd.userId !== load.userId) {
    resetAscents()
    return loadAscents()
  }
  const read = result.rows.map(fromRow)
  const readById = new Map(read.map((a) => [a.id, a]))
  for (const write of load.writes) write.readByLoad = { row: readById.get(write.id) }
  loadInFlight = null
  setState({ status: 'loaded', ascents: withLocalWrites(read, load.writes), error: null })
}

/** Clear the store (e.g. on sign-out) so one user's logbook never bleeds into the next.
 *  Also retires any load still running, so its rows are never published afterwards. */
export function resetAscents(): void {
  loadGeneration++
  resets++
  loadInFlight = null
  openWrites.clear()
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
  // The call that starts a load can end before the logbook is in: a load replaced by
  // a newer one returns early. So after it, still wait out the 'loading' status.
  const started = state.status === 'loading' ? Promise.resolve() : loadAscents()
  const settled = started.then(untilNotLoading)
  await Promise.race([settled, new Promise<void>((resolve) => setTimeout(resolve, capMs))])
}

/** Resolves once the store's status is anything but 'loading'. */
function untilNotLoading(): Promise<void> {
  if (state.status !== 'loading') return Promise.resolve()
  return new Promise((resolve) => {
    const unsub = subscribe(() => {
      if (state.status !== 'loading') {
        unsub()
        resolve()
      }
    })
  })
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
  const write = beginLocalWrite(optimistic.id, optimistic)

  if (!supabase) return finishLocalWrite(write)
  const { userId, error: sessionError } = await currentUser()
  if (!userId) {
    undoLocalWrite(write, before)
    throw new Error(
      sessionError
        ? `Couldn’t check your sign-in: ${sessionError}`
        : 'You need to be signed in to log an ascent.',
    )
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
    undoLocalWrite(write, before)
    throw new Error(error.message)
  }
  // Reconcile with the server representation (authoritative id/fields).
  const saved = fromRow(data as AscentRow)
  write.row = saved
  finishLocalWrite(write)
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
  let write: LocalWrite | null = null
  if (edited) {
    setState({
      ascents: sortNewestFirst(state.ascents.map((a) => (a.id === id ? edited : a))),
    })
    write = beginLocalWrite(id, edited)
  }
  if (!supabase) {
    if (write) finishLocalWrite(write)
    return
  }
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
    if (write) undoLocalWrite(write, before)
    throw new Error(error.message)
  }
  if (write) finishLocalWrite(write)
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
  const write = beginLocalWrite(id, null)
  if (!supabase) return finishLocalWrite(write)
  const { error } = await supabase.from('ascents').update({ deleted: true }).eq('id', id)
  if (error) {
    undoLocalWrite(write, before)
    throw new Error(error.message)
  }
  finishLocalWrite(write)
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
