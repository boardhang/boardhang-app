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
// The day's tries row is the exception (`addAttemptTries`): it is found by person,
// problem and UTC day, then updated or inserted, and the store changes once, from the
// row the server returned.
// A load takes several requests on a big logbook, so loads and writes overlap: one
// load runs at a time (a second call joins it), and what it publishes keeps the
// writes made while it ran (LoadInFlight). A reload behind a list already shown
// leaves the status 'loaded': only a first load, or a retry, shows as 'loading'.
//
// Reactive via useSyncExternalStore, same shape as boardStore / recentsStore.

import { useEffect, useSyncExternalStore } from 'react'
import { supabase } from '../supabase/client'
import { useAuth } from '../auth/AuthProvider'
import { utcDay } from './sessions'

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
  /** The last load that ended failed. Still true while the logbook is loaded again. */
  failed?: boolean
  /** `ascents` is this user's whole logbook, kept up to date by later loads. Still true when one
   *  of those fails; false while all there is are climbs logged since the first load failed. */
  complete?: boolean
}

let state: AscentsState = { status: 'idle', ascents: [], error: null }
const listeners = new Set<() => void>()

function setState(next: Partial<AscentsState>): void {
  state = { ...state, ...next }
  if (next.status && next.status !== 'loading') state.failed = next.status === 'error'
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

/** The error for a write with no signed-in user: either nobody is signed in, or the
 *  session could not be read (`sessionError`), which is not the same thing. */
function notSignedIn(sessionError: string | null): Error {
  return new Error(
    sessionError
      ? `Couldn’t check your sign-in: ${sessionError}`
      : 'You need to be signed in to log an ascent.',
  )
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
 *    joins this load through `done`, which resolves when the load ends (published,
 *    failed, or retired by a reset). `progressAt` is when the load last got
 *    anywhere: its start, a page landing, or another read starting.
 *  - `reads`: how many reads this load has started. Normally one. When the load has
 *    not got anywhere for a while, the next call starts another read beside the
 *    first instead of throwing the first away: on a slow connection the first is
 *    still on its way, and whichever read finishes first is the one published.
 */
interface LoadInFlight {
  userId: string
  writes: LocalWrite[]
  newestPage: Ascent[] | null
  done: Promise<void>
  /** Resolves `done`. Given a promise, `done` waits for that one too. */
  end: (after?: Promise<void>) => void
  progressAt: number
  reads: number
}

/** A running load that has not got anywhere for this long may have hung, and the next
 *  loadAscents call starts another read beside it as well as joining it. */
const STALLED_AFTER_MS = 10_000

/** The load that is running, if any. A read whose load is no longer this one was
 *  retired (its load ended, or a reset cleared the store) and drops what it holds. */
let loadInFlight: LoadInFlight | null = null
/** Counts resets, for a loadAscents call that is still reading the session. */
let resets = 0
/** Whose rows the store shows as 'loaded' (null: nobody's, or a signed-out empty
 *  list). A reload for this user runs behind the list without leaving 'loaded'. */
let shownUserId: string | null = null

/** End the running load without publishing: its reads drop what they hold, and
 *  whoever joined it stops waiting. */
function retireLoad(): void {
  const load = loadInFlight
  loadInFlight = null
  load?.end()
}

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

/** A save the server has already answered, made with no optimistic change before it
 *  (the day's tries row). A load in flight keeps it for the same reason: it may have
 *  read the row's page before the save landed. */
function noteSavedWrite(row: Ascent): void {
  loadInFlight?.writes.push({ id: row.id, row })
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
 * The first page also asks the server how many rows there are in all (`counted`,
 * null if it did not say). A short page is not proof of the end: a page read signed
 * out comes back empty without an error. The caller checks the rows against it.
 *
 * `isLive` is asked after every page: once the load has ended the read stops and
 * returns null. `onPage` hears of each page as it lands.
 */
async function fetchAllAscentRows(
  client: NonNullable<typeof supabase>,
  isLive: () => boolean,
  onPage: (rows: AscentRow[], isNewest: boolean) => void,
): Promise<{ rows: AscentRow[]; counted: number | null; error: string | null } | null> {
  const byId = new Map<string, AscentRow>()
  let last: AscentRow | null = null
  let counted: number | null = null
  for (;;) {
    let query = client
      .from('ascents')
      .select('*', last ? undefined : { count: 'exact' })
      .eq('deleted', false)
    if (last) {
      // Older than the last row read, or the same instant with a later id. The values
      // are quoted because a timestamp holds PostgREST's reserved `.` and `:`.
      query = query.or(
        `date.lt."${last.date}",and(date.eq."${last.date}",id.gt."${last.id}")`,
      )
    }
    const { data, error, count } = await query
      .order('date', { ascending: false })
      .order('id', { ascending: true })
      .limit(PAGE_SIZE)
    if (!isLive()) return null
    if (error) return { rows: [], counted, error: error.message }
    const page = (data ?? []) as AscentRow[]
    if (!last) counted = count ?? null
    onPage(page, last === null)
    for (const row of page) byId.set(row.id, row)
    if (page.length < PAGE_SIZE) return { rows: [...byId.values()], counted, error: null }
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
 *  time would keep a big logbook from ever finishing. If that load has not got
 *  anywhere for a while, the call also starts another read beside it (startRead).
 *
 *  A reload for the user whose list is already shown as 'loaded' leaves the status
 *  alone: screens that wait for 'loaded' (the catalog's status filter, the export)
 *  keep working on the list shown until the new one replaces it. Only a first load,
 *  or a retry after an error, shows as 'loading'.
 *
 *  A load drops its rows when the signed-in user at the end is not the one it started
 *  for, so two accounts never share a list, and starts over for whoever is signed in
 *  now. A reset (sign-out) retires it. */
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
    retireLoad()
    shownUserId = null
    setState({ status: 'loaded', ascents: [], error: null, complete: false })
    return
  }
  if (loadInFlight && loadInFlight.userId !== user.userId) resetAscents()
  const running = loadInFlight
  if (running) {
    if (Date.now() - running.progressAt >= STALLED_AFTER_MS) startRead(supabase, running)
    return running.done
  }

  let end: LoadInFlight['end'] = () => {}
  const done = new Promise<void>((resolve) => (end = resolve))
  const load: LoadInFlight = {
    userId: user.userId,
    writes: [...openWrites],
    newestPage: null,
    done,
    end,
    progressAt: Date.now(),
    reads: 0,
  }
  loadInFlight = load
  const behindShownList = state.status === 'loaded' && shownUserId === user.userId
  if (!behindShownList) setState({ status: 'loading', error: null })
  startRead(supabase, load)
  return load.done
}

/** Load the logbook with a read that starts after this call, for a change made on the
 *  server. A load that is already running may have read its pages before the change, and
 *  loadAscents would only join it: so wait for that one first. */
export async function reloadAscents(): Promise<void> {
  const resetsBefore = resets
  if (isLoadPending()) await loadAscents()
  // Reset (sign-out) while waiting: the cleared store stands.
  if (resets !== resetsBefore) return
  await loadAscents()
}

/** Start a read for `load`: its first, or another one beside a read that has not got
 *  anywhere for a while. The older read is not cancelled. It may only be slow, and a
 *  read that is thrown away each time a screen mounts never finishes. */
function startRead(client: NonNullable<typeof supabase>, load: LoadInFlight): void {
  const read = ++load.reads
  load.progressAt = Date.now()
  readAndPublish(client, load, read).catch((e: unknown) =>
    failRead(load, read, e instanceof Error ? e.message : String(e)),
  )
}

/** One read of `load` failed. The newest read speaks for the load, so its failure
 *  fails the load (and drops any older read still on its way). An older read was
 *  already given up on: its failure changes nothing while a newer one is reading. */
function failRead(load: LoadInFlight, read: number, error: string): void {
  if (loadInFlight !== load || read !== load.reads) return
  loadInFlight = null
  setState({ status: 'error', error })
  load.end()
}

/** The body of one read: read every page, then publish and end the load — unless the
 *  load has ended meanwhile (another read published, or a reset), in which case this
 *  read ends without touching the store. */
async function readAndPublish(
  client: NonNullable<typeof supabase>,
  load: LoadInFlight,
  read: number,
): Promise<void> {
  const isLive = () => loadInFlight === load
  const result = await fetchAllAscentRows(client, isLive, (rows, isNewest) => {
    load.progressAt = Date.now()
    if (isNewest) load.newestPage = rows.map(fromRow)
  })
  if (!result) return
  if (result.error) return failRead(load, read, result.error)
  // The pages were each read under whatever session was current at the time. With no
  // readable session a page is read signed out and comes back empty, which looks like
  // the last page: such a read is not the logbook, so it is not published.
  const userAtEnd = await currentUser()
  if (!isLive()) return
  if (userAtEnd.error) return failRead(load, read, userAtEnd.error)
  if (userAtEnd.userId !== load.userId) {
    // Detach first, so the reset does not end `done`: it waits for the new load.
    loadInFlight = null
    resetAscents()
    load.end(loadAscents())
    return
  }
  const rows = result.rows.map(fromRow)
  const readById = new Map(rows.map((a) => [a.id, a]))
  // The session check above cannot see a page that was read signed out if the session
  // reads fine again by now. The row count can: the pages must hold every row the
  // first page counted. Rows this device wrote during the load are let off, since a
  // delete (or a date edit) can take a counted row out of the pages still to come;
  // that a row logged meanwhile is let off too only makes the check one row kinder.
  if (result.counted !== null) {
    const letOff = new Set(load.writes.map((w) => w.id).filter((id) => !readById.has(id)))
    if (rows.length + letOff.size < result.counted) {
      return failRead(
        load,
        read,
        `The logbook came back incomplete (${rows.length} of ${result.counted} rows). Try again.`,
      )
    }
  }
  for (const write of load.writes) write.readByLoad = { row: readById.get(write.id) }
  loadInFlight = null
  shownUserId = load.userId
  setState({ status: 'loaded', ascents: withLocalWrites(rows, load.writes), error: null, complete: true })
  load.end()
}

/** Clear the store (e.g. on sign-out) so one user's logbook never bleeds into the next.
 *  Also retires any load still running, so its rows are never published afterwards. */
export function resetAscents(): void {
  resets++
  retireLoad()
  shownUserId = null
  openWrites.clear()
  setState({ status: 'idle', ascents: [], error: null, complete: false })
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
 * user-initiated retry — and waits for the in-flight load either way (a reload
 * behind a list already shown included), capped so a hung fetch can't wedge the tap;
 * on timeout or a failed load the caller proceeds with whatever getAscentsSnapshot
 * holds. A big logbook's load is several requests and can outlast the cap, which is
 * why that snapshot includes the load's newest page as soon as it has landed.
 */
export async function settleAscents(capMs = 5000): Promise<void> {
  if (!supabase) return
  if (!isLoadPending() && state.status === 'loaded') return
  // The call that starts a load can end before the logbook is in (a sign-out while
  // it reads the session). So after it, still wait out a load that is running.
  const started = isLoadPending() ? Promise.resolve() : loadAscents()
  const settled = started.then(untilNoLoadPending)
  await Promise.race([settled, new Promise<void>((resolve) => setTimeout(resolve, capMs))])
}

/** Is a load running? The status alone does not say: a reload behind a list already
 *  shown leaves it 'loaded'. */
function isLoadPending(): boolean {
  return state.status === 'loading' || loadInFlight !== null
}

/** Resolves once no load is running. Every way a load ends changes the store. */
function untilNoLoadPending(): Promise<void> {
  if (!isLoadPending()) return Promise.resolve()
  return new Promise((resolve) => {
    const unsub = subscribe(() => {
      if (!isLoadPending()) {
        unsub()
        resolve()
      }
    })
  })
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
  const before = state.ascents.find((a) => a.id === optimistic.id)
  // Replace any existing row with the same id (attempt merge), else prepend.
  const withoutDup = state.ascents.filter((a) => a.id !== optimistic.id)
  setState({ ascents: sortNewestFirst([optimistic, ...withoutDup]) })
  const write = beginLocalWrite(optimistic.id, optimistic)

  if (!supabase) return finishLocalWrite(write)
  const { userId, error: sessionError } = await currentUser()
  if (!userId) {
    undoLocalWrite(write, before)
    throw notSignedIn(sessionError)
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
  const { userId, error: sessionError } = await currentUser()
  if (!supabase || !userId) throw notSignedIn(sessionError)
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
  // A load in flight is told of the row too, or what it publishes would drop the save.
  // It is not told of the stale rows: it reads the server, which no longer has them.
  const row = fromRow(saved)
  setState({
    ascents: sortNewestFirst([
      row,
      ...state.ascents.filter((a) => a.id !== row.id && !isAttemptRowFor(a, problem, day)),
    ]),
  })
  noteSavedWrite(row)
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
  const ascents = useAscents()
  // A load that failed is tried again when the connection returns or the app comes back to
  // the front: until one succeeds, no screen knows what has been sent.
  const owed = signedIn && ascents.status === 'error'
  useEffect(() => {
    if (!owed) return
    const retry = () => {
      if (document.visibilityState === 'visible') void loadAscents()
    }
    document.addEventListener('visibilitychange', retry)
    window.addEventListener('online', retry)
    return () => {
      document.removeEventListener('visibilitychange', retry)
      window.removeEventListener('online', retry)
    }
  }, [owed])
  return ascents
}
