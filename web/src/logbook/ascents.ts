// Online-first logbook store. Unlike the iOS app (offline-first SwiftData + a sync
// manager), the web client reads and writes the shared Supabase `ascents` table
// directly: it's a viewer + logger that round-trips every change. Cross-device works
// because iOS and web are peers on the same owner-scoped table (migration 0002).
//
// Reads: all of the signed-in user's non-deleted ascents (RLS scopes to the owner),
// newest first. Board filtering is applied by the screen, mirroring iOS.
// Writes: optimistic local update + a Supabase upsert/update; on failure we roll the
// optimistic change back and surface the error. Deletes are soft (deleted = true).
// The day's tries row is the exception (`addAttemptTries`): it is found by person,
// problem and UTC day, then updated or inserted, and the store changes once, from the
// row the server returned.
//
// Reactive via useSyncExternalStore, same shape as boardStore / recentsStore.

import { useEffect, useSyncExternalStore } from 'react'
import { supabase } from '../supabase/client'
import { useAuth } from '../auth/AuthProvider'
import { utcDay } from './attemptId'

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

/** Fields needed to create a new ascent. `id` is supplied by the caller: a random UUID. */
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

/** Fetch the signed-in user's ascents. Signed-out / unconfigured → an empty loaded
 *  set (the screen shows its sign-in prompt). Best-effort: a network failure lands in
 *  the `error` status without clearing whatever was already shown. */
export async function loadAscents(): Promise<void> {
  if (!supabase) {
    setState({ status: 'loaded', ascents: [], error: null })
    return
  }
  const userId = await currentUserId()
  if (!userId) {
    setState({ status: 'loaded', ascents: [], error: null })
    return
  }
  setState({ status: 'loading', error: null })
  const { data, error } = await supabase
    .from('ascents')
    .select('*')
    .eq('deleted', false)
    .order('date', { ascending: false })
  if (error) {
    setState({ status: 'error', error: error.message })
    return
  }
  setState({
    status: 'loaded',
    ascents: sortNewestFirst((data as AscentRow[]).map(fromRow)),
    error: null,
  })
}

/** Clear the store (e.g. on sign-out) so one user's logbook never bleeds into the next. */
export function resetAscents(): void {
  setState({ status: 'idle', ascents: [], error: null })
}

/** The store's current rows WITHOUT waiting for a React re-render — event handlers
 *  that just awaited a write need a fresh snapshot, not the render-closure array. */
export function getAscentsSnapshot(): Ascent[] {
  return state.ascents
}

/**
 * Resolve once the store has settled enough for a read-your-history decision (the
 * sent-today gate, the absorb seed). Kicks off a (re)load when idle or errored — a
 * user-initiated retry — and waits for the in-flight load either way, capped so a
 * hung fetch can't wedge the tap; on timeout or a failed load the caller proceeds
 * with whatever the store holds.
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
 * Create an ascent under the caller's random id (the upsert is a plain insert).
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
  const prev = state.ascents
  // Replace any existing row with the same id (attempt merge), else prepend.
  const withoutDup = prev.filter((a) => a.id !== optimistic.id)
  setState({ ascents: sortNewestFirst([optimistic, ...withoutDup]) })

  if (!supabase) return
  const userId = await currentUserId()
  if (!userId) {
    setState({ ascents: prev })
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
    setState({ ascents: prev })
    throw new Error(error.message)
  }
  // Reconcile with the server representation (authoritative id/fields).
  const saved = fromRow(data as AscentRow)
  setState({
    ascents: sortNewestFirst([saved, ...state.ascents.filter((a) => a.id !== saved.id)]),
  })
}

/** The problem a day's tries row belongs to, as the unique index
 *  `ascents_unsent_attempt_key` keys it: the catalog id when the row has one, otherwise
 *  the user-problem id. */
type AttemptProblem = { catalogId: string } | { catalogId: null; userProblemId: string }

/** Whether a store row is the unsent row of `problem` on UTC day `day` (yyyy-MM-dd).
 *  The store holds live rows only. */
function isAttemptRowFor(a: Ascent, problem: AttemptProblem, day: string): boolean {
  if (a.sent || utcDay(new Date(a.date)) !== day) return false
  return problem.catalogId !== null
    ? a.sourceCatalogId === problem.catalogId
    : a.sourceCatalogId === null && a.userProblemId === problem.userProblemId
}

/**
 * Read the person's live unsent row for `problem` on UTC day `day`. The filters mirror
 * `ascents_unsent_attempt_key` field for field, so at most one row matches, whatever
 * id it was saved under. `failed` is set when the read did not answer.
 */
async function findAttemptRow(
  client: NonNullable<typeof supabase>,
  userId: string,
  problem: AttemptProblem,
  day: string,
): Promise<{ row: AscentRow | null; failed: boolean }> {
  const dayStart = `${day}T00:00:00.000Z`
  const nextDayStart = new Date(Date.parse(dayStart) + 24 * 60 * 60 * 1000).toISOString()
  const query = client
    .from('ascents')
    .select('*')
    .eq('user_id', userId)
    .eq('sent', false)
    .eq('deleted', false)
    .gte('date', dayStart)
    .lt('date', nextDayStart)
  const { data, error } = await (
    problem.catalogId !== null
      ? query.eq('source_catalog_id', problem.catalogId)
      : query.eq('user_problem_id', problem.userProblemId).is('source_catalog_id', null)
  ).maybeSingle()
  if (error) return { row: null, failed: true }
  return { row: (data as AscentRow | null) ?? null, failed: false }
}

/**
 * Set `tries` and `date` on a row, and nothing else, while it is still live and unsent.
 * Returns the changed row, or null when no row changed (it was sent or tombstoned in
 * the meantime, or is not there).
 */
async function setAttemptTries(
  client: NonNullable<typeof supabase>,
  id: string,
  tries: number,
  date: string,
): Promise<AscentRow | null> {
  const { data, error } = await client
    .from('ascents')
    .update({ tries, date })
    .eq('id', id)
    .eq('sent', false)
    .eq('deleted', false)
    .select()
  if (error) throw new Error(error.message)
  return ((data ?? []) as AscentRow[])[0] ?? null
}

/**
 * Add unsent tries to the day's tries row for a problem — the deferred flush of the
 * inline "Log try" stepper. The tries ACCUMULATE (existing + added), so several
 * sessions the same day sum up on one row.
 *
 * The row is found by person, problem and UTC day, never by its id: `ascents.id` is one
 * primary key across everyone, so an id computed from problem and day clashes between
 * two people on the same board. A found row gets `tries` and `date` updated; a miss
 * inserts a row under a random id. Nothing is upserted, so a send or a tombstone that
 * holds an older id is never written over.
 *
 * The unique index allows one live unsent row per person, problem and UTC day. An
 * insert that loses to another tab or device is refused (23505), and one more round
 * adds to the row that won. The store changes once, from the row the server returned;
 * a failed save leaves it as it was.
 */
export async function addAttemptTries(input: {
  sourceCatalogId: string | null
  userProblemId?: string | null
  problemName: string
  problemGrade: string
  boardLayoutId: number
  /** ISO timestamp; its UTC calendar day is the day the tries belong to. */
  date: string
  addTries: number
}): Promise<void> {
  if (input.addTries <= 0) return
  const userId = await currentUserId()
  if (!supabase || !userId) throw new Error('You need to be signed in to log an ascent.')
  const client = supabase

  let problem: AttemptProblem
  if (input.sourceCatalogId !== null) problem = { catalogId: input.sourceCatalogId }
  else if (input.userProblemId) problem = { catalogId: null, userProblemId: input.userProblemId }
  else throw new Error('Tries need a problem to be logged on.')
  const day = utcDay(new Date(input.date))

  const insert = () =>
    client
      .from('ascents')
      .insert({
        id: crypto.randomUUID(),
        user_id: userId,
        date: input.date,
        source_catalog_id: input.sourceCatalogId,
        user_problem_id: input.userProblemId ?? null,
        problem_name: input.problemName,
        problem_grade: input.problemGrade,
        // An attempt has no meaningful voted grade: keep it equal to the problem grade.
        voted_grade: input.problemGrade,
        tries: input.addTries,
        stars: 0,
        comment: '',
        sent: false,
        board_layout_id: input.boardLayoutId,
        deleted: false,
      })
      .select()
      .single()

  // The SERVER copy is authoritative when it answers: the store can hold a stale
  // pre-absorb row from another tab or device, and trusting it would resurrect tries a
  // send already folded in (double-counting the day). When the read fails, the store's
  // row for the key stands in. The store is newest first, so should it hold several,
  // the first match is the newest.
  const lookup = await findAttemptRow(client, userId, problem, day)
  const found: { id: string; tries: number } | null = lookup.failed
    ? (state.ascents.find((a) => isAttemptRowFor(a, problem, day)) ?? null)
    : lookup.row

  // An update that changes no row (the row was sent or tombstoned since) goes on as a miss.
  let saved = found
    ? await setAttemptTries(client, found.id, found.tries + input.addTries, input.date)
    : null
  if (!saved) {
    const first = await insert()
    if (!first.error) {
      saved = first.data as AscentRow
    } else if ((first.error as { code?: string }).code !== '23505') {
      throw new Error(first.error.message)
    } else {
      // A live row for the key appeared after the lookup (another tab or device won).
      // One more round: add to that row. Whatever goes wrong now fails the save.
      const lost = 'Could not save your tries. Try again.'
      const again = await findAttemptRow(client, userId, problem, day)
      if (again.failed) throw new Error(lost)
      if (again.row) {
        saved = await setAttemptTries(
          client,
          again.row.id,
          again.row.tries + input.addTries,
          input.date,
        )
        if (!saved) throw new Error(lost)
      } else {
        const second = await insert()
        if (second.error) throw new Error(second.error.message)
        saved = second.data as AscentRow
      }
    }
  }

  // One store change, from the server's row: it replaces every unsent store row for the
  // key (a stale row can sit under another id) and any store row under its own id.
  const row = fromRow(saved)
  setState({
    ascents: sortNewestFirst([
      row,
      ...state.ascents.filter((a) => a.id !== row.id && !isAttemptRowFor(a, problem, day)),
    ]),
  })
}

/** Edit an existing ascent (optimistic; rolls back on failure). */
export async function updateAscent(id: string, patch: AscentPatch): Promise<void> {
  const prev = state.ascents
  setState({
    ascents: sortNewestFirst(prev.map((a) => (a.id === id ? { ...a, ...patch } : a))),
  })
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
    setState({ ascents: prev })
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
  const prev = state.ascents
  setState({ ascents: prev.filter((a) => a.id !== id) })
  if (!supabase) return
  const { error } = await supabase.from('ascents').update({ deleted: true }).eq('id', id)
  if (error) {
    setState({ ascents: prev })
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
