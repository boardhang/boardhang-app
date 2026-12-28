// The store behind the import by login: what the database says about the person's import,
// and the four things they can do about it (request, cancel, remove, mark seen).
//
// logbook_import_overview() (migration 0024) is the only source of truth. The app works out no
// gate, no pause and no count itself; it reads the overview again whenever something may have
// changed: at start, when a screen opens, when the app comes back to the front, on a live
// nudge (loginImportRealtime.ts), after every action, and every 20 seconds while a request is
// open or the last read failed and the page is visible.
//
// The login itself never enters this store. requestLoginImport() locks it (seal.ts) and lets
// go of it; what may be kept for a retry is the locked text and the request's id, outside the
// state, until the request is answered or the sheet is closed. Nothing here is logged or
// written to storage.
//
// Answers can overlap and arrive out of order. Two guards keep the newest truth on screen:
//   • `generation` changes with the account: whatever was on its way for another account is
//     dropped.
//   • every read of the overview has a number: an answer older than the one shown, or read
//     before an action that has since been answered, is dropped.
//
// Inert when signed out or when Supabase is not configured: it makes no call.

import { supabase } from '../../supabase/client'
import { reloadAscents } from '../ascents'
import { loginSealer } from './seal'

/** How often the overview is read again while a request is open or a read has failed. */
export const POLL_MS = 20_000

/** A call without an answer for this long counts as not answered. A device that loses its
 *  connection can leave a call open for minutes, and the retry must not wait for that. */
export const ANSWER_LIMIT_MS = 30_000

export type ImportJobStatus = 'queued' | 'running' | 'succeeded' | 'failed' | 'canceled' | 'expired'

export interface ImportCounts {
  added: number
  already_there: number
  waiting: number
  left_out: number
}

/** A request, in the database's own field names. */
export interface ImportJob {
  id: string
  status: ImportJobStatus
  /** Set while running. */
  stage: 'signing_in' | 'reading' | 'saving' | null
  /** Set when failed, or when the service canceled the request. */
  code:
    | 'login_rejected'
    | 'login_unclear'
    | 'service_error'
    | 'logbook_empty'
    | 'login_not_entered'
    | 'canceled_by_service'
    | null
  /** Set when succeeded. */
  counts: ImportCounts | null
  created_at: string
  finished_at: string | null
  removed_at: string | null
  seen: boolean
}

/** What logbook_import_overview() returns, as it comes. */
export interface ImportOverview {
  /** Open to this account, and the import is switched on. Whether this BUILD can lock a login is a
   *  separate question: see `configured` in the state. */
  available: boolean
  open_job: ImportJob | null
  latest_ending: ImportJob | null
  paused_until: string | null
  too_many_until: string | null
  imported_count: number
  waiting_count: number
  /** Imports that succeeded, newest first, removed ones included. */
  past_imports: ImportJob[]
  /** The latest ended request the person has not seen the outcome of. */
  unseen: ImportJob | null
  /** The limit for all people together is reached, so a request would be refused now. Missing
   *  from a database older than migration 0028, which has no such limit. */
  full?: boolean
}

/** Why the database refused a request. */
const REFUSAL_CODES = [
  'not_invited',
  'switched_off',
  'open_request',
  'paused',
  'too_many',
  'full',
  'update_app',
] as const
type RefusalCode = (typeof REFUSAL_CODES)[number]

export type SendRefusal =
  | RefusalCode
  /** The login is longer than can be locked. Nothing was sent. */
  | 'too_long'
  /** The browser could not lock the login. Nothing was sent. */
  | 'seal_failed'
  /** The call got no answer after the sheet was closed, so there is nothing to retry with. */
  | 'not_sent'

export type SendState =
  | { phase: 'idle' }
  | { phase: 'sending' }
  /** The call got no answer. retryLoginImport() sends the same request again. */
  | { phase: 'retry' }
  | { phase: 'refused'; reason: SendRefusal; until: string | null }

export interface LoginImportState {
  /** Whether this build carries a key to lock a login with. */
  configured: boolean
  userId: string | null
  /** `inert`: signed out or no Supabase. `loading`: no answer yet. `error`: the last read
   *  failed; `overview` is then the last good one, or null when there never was one. */
  status: 'inert' | 'loading' | 'ready' | 'error'
  overview: ImportOverview | null
  send: SendState
}

const IDLE: SendState = { phase: 'idle' }

let state: LoginImportState = {
  configured: loginSealer.configured,
  userId: null,
  status: 'inert',
  overview: null,
  send: IDLE,
}
const listeners = new Set<() => void>()

/** Changes with the account. */
let generation = 0
/** The number of the last overview read that was started. */
let lastRead = 0
/** Reads up to this number are out of date: a newer one is shown, or an action was answered
 *  after they started. */
let staleThrough = 0
/** Whether the app is mounted and wants the overview kept fresh. */
let running = false
let pollTimer: ReturnType<typeof setInterval> | null = null

/** The request being sent, or kept for a retry. Holds the locked text, never the login. */
let kept: { jobId: string; keyId: string; sealed: string } | null = null
/** The id of the last request sent, to recognise it if it turns out to have arrived. */
let lastSentId: string | null = null
/** The sheet was closed while the call was on its way: keep nothing for a retry. */
let sheetClosed = false
/** The request last marked seen, so that two places showing it make one call. */
let markedSeen: string | null = null

function setState(next: Partial<LoginImportState>): void {
  state = { ...state, ...next }
  syncPoll()
  for (const l of listeners) l()
}

export function subscribeLoginImport(listener: () => void): () => void {
  listeners.add(listener)
  return () => listeners.delete(listener)
}

export function getLoginImportState(): LoginImportState {
  return state
}

/** Whether the person has, or can have, a request to hear about. */
export function hearsAboutImports(overview: ImportOverview | null): boolean {
  if (!overview) return false
  return overview.available || overview.open_job !== null || overview.latest_ending !== null
}

/** Whether there is anything to remove: climbs in the logbook, or climbs that wait. */
export function hasImportedClimbs(overview: ImportOverview): boolean {
  return overview.imported_count > 0 || overview.waiting_count > 0
}

/** Whether a login sent now would be taken, as far as the overview knows. */
export function canSendLogin({ configured, overview }: LoginImportState): boolean {
  return (
    configured &&
    overview !== null &&
    overview.available &&
    !overview.open_job &&
    !overview.paused_until &&
    !overview.too_many_until &&
    !overview.full
  )
}

/** Whether an import ever succeeded, removed since or not. */
export function hasImported(overview: ImportOverview): boolean {
  return overview.past_imports.length > 0
}

// ─── Account and lifetime ─────────────────────────────────────────────────────

/** Point the store at the signed-in account (null = signed out). Called on every auth event;
 *  the same account again changes nothing. Makes no call itself, so it is safe there. */
export function syncLoginImportIdentity(userId: string | null): void {
  const next = supabase ? userId : null
  if (next === state.userId) return
  generation++
  staleThrough = lastRead
  kept = null
  lastSentId = null
  sheetClosed = false
  markedSeen = null
  setState({ userId: next, status: next ? 'loading' : 'inert', overview: null, send: IDLE })
}

function isVisible(): boolean {
  return document.visibilityState === 'visible'
}

function onVisibilityChange(): void {
  syncPoll()
  if (isVisible()) void refreshLoginImport()
}

/** Read the overview and keep it fresh until the returned function is called. */
export function startLoginImport(): () => void {
  running = true
  document.addEventListener('visibilitychange', onVisibilityChange)
  syncPoll()
  void refreshLoginImport()
  return () => {
    running = false
    document.removeEventListener('visibilitychange', onVisibilityChange)
    syncPoll()
  }
}

/** The timer runs only while there is something to wait for and someone to see it. */
function syncPoll(): void {
  const wanted =
    running && isVisible() && (state.status === 'error' || Boolean(state.overview?.open_job))
  if (wanted && pollTimer === null) {
    pollTimer = setInterval(() => void refreshLoginImport(), POLL_MS)
  } else if (!wanted && pollTimer !== null) {
    clearInterval(pollTimer)
    pollTimer = null
  }
}

// ─── Reading ──────────────────────────────────────────────────────────────────

/** The call's answer, or a rejection once it has taken too long. The call itself goes on, and
 *  may still arrive: a request sent again carries the same id. */
function inTime<T>(calling: PromiseLike<T>): Promise<T> {
  let timer: ReturnType<typeof setTimeout>
  const limit = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error('no answer in time')), ANSWER_LIMIT_MS)
  })
  return Promise.race([calling, limit]).finally(() => clearTimeout(timer))
}

/** Call a database function. Null when no answer came, whatever the reason. */
async function call<T>(name: string, args?: Record<string, unknown>): Promise<T | null> {
  if (!supabase) return null
  try {
    const { data, error } = await inTime(supabase.rpc(name, args))
    return error ? null : ((data as T | null) ?? null)
  } catch {
    return null
  }
}

/** Read the overview again. A failed read keeps the overview shown and reports `error`. */
export async function refreshLoginImport(): Promise<void> {
  if (!state.userId) return
  const mine = generation
  const read = ++lastRead
  const overview = await call<ImportOverview>('logbook_import_overview')
  if (mine !== generation || read <= staleThrough) return
  staleThrough = read
  if (!overview) {
    setState({ status: 'error' })
    return
  }
  const before = state.overview
  // A request whose call got no answer has arrived after all: there is nothing to retry, and
  // "not sent" is not true.
  const { send } = state
  const unanswered =
    send.phase === 'retry' || (send.phase === 'refused' && send.reason === 'not_sent')
  const arrived =
    unanswered &&
    lastSentId !== null &&
    (overview.open_job?.id === lastSentId || overview.latest_ending?.id === lastSentId)
  if (arrived) kept = null
  // A refusal is over once the open request it was about is shown, or once a later request
  // has ended: the ending is the news then, and must not be hidden behind the refusal.
  const overtaken =
    send.phase === 'refused' &&
    ((send.reason === 'open_request' && overview.open_job !== null) ||
      (overview.unseen !== null && overview.unseen.id !== before?.unseen?.id))
  setState({ status: 'ready', overview, ...(arrived || overtaken ? { send: IDLE } : {}) })
  if (before && logbookChanged(before, overview)) void reloadAscents()
}

/** An import succeeded, or climbs came in or went without one (a waiting climb's problem was
 *  added, or a removal on another screen). */
function logbookChanged(before: ImportOverview, now: ImportOverview): boolean {
  const latest = now.past_imports[0]?.id
  return (
    before.imported_count !== now.imported_count ||
    (latest !== undefined && latest !== before.past_imports[0]?.id)
  )
}

/** An action was answered: reads that started before it are out of date. */
function refreshAfterAction(): void {
  staleThrough = lastRead
  void refreshLoginImport()
}

// ─── Actions ──────────────────────────────────────────────────────────────────

/** Lock the login and queue a request. The outcome is in `send`: idle once accepted. The
 *  caller clears its fields as soon as it has called this. A second call while one is on its
 *  way does nothing. */
export async function requestLoginImport(username: string, password: string): Promise<void> {
  const userId = state.userId
  if (!userId || state.send.phase === 'sending') return
  const mine = generation
  kept = null
  sheetClosed = false
  setState({ send: { phase: 'sending' } })
  const jobId = crypto.randomUUID()
  const result = await loginSealer.seal(jobId, userId, username, password)
  if (mine !== generation) return
  if (!result.ok) {
    const reason = result.reason === 'too_long' ? 'too_long' : 'seal_failed'
    setState({ send: { phase: 'refused', reason, until: null } })
    return
  }
  kept = { jobId, keyId: result.keyId, sealed: result.sealed }
  await sendKept()
}

/** Send the request that got no answer once more, unchanged. If the first call did arrive,
 *  the database recognises the id and answers that it has it. */
export async function retryLoginImport(): Promise<void> {
  if (!kept || state.send.phase !== 'retry') return
  sheetClosed = false
  setState({ send: { phase: 'sending' } })
  await sendKept()
}

/** The sheet with the form was opened. A call may still be on its way from before it was
 *  closed: without an answer, that one can be retried here again. */
export function openLoginImportSheet(): void {
  sheetClosed = false
}

/** The sheet with the form was closed: let go of what was kept for a retry. A call already
 *  on its way goes on. A refusal stays, because it is shown outside the sheet. */
export function closeLoginImportSheet(): void {
  if (state.send.phase === 'sending') sheetClosed = true
  if (state.send.phase !== 'retry') return
  kept = null
  setState({ send: IDLE })
}

/** The refusal has been read: stop showing it. */
export function clearLoginImportRefusal(): void {
  if (state.send.phase === 'refused') setState({ send: IDLE })
}

function queued(id: string): ImportJob {
  return {
    id,
    status: 'queued',
    stage: null,
    code: null,
    counts: null,
    created_at: new Date().toISOString(),
    finished_at: null,
    removed_at: null,
    seen: false,
  }
}

async function sendKept(): Promise<void> {
  if (!kept) return
  const mine = generation
  lastSentId = kept.jobId
  const answer = await call<{ result: string; until?: string }>('request_logbook_import', {
    p_job_id: kept.jobId,
    p_key_id: kept.keyId,
    p_sealed: kept.sealed,
  })
  if (mine !== generation) return
  const refusal = REFUSAL_CODES.find((code) => code === answer?.result)
  if (answer?.result === 'ok') {
    const id = kept.jobId
    kept = null
    // Show it as waiting at once, so the row that opens the form is gone with the sheet. The
    // read below brings the request as the database has it.
    setState({ send: IDLE, overview: state.overview && { ...state.overview, open_job: queued(id) } })
  } else if (refusal) {
    kept = null
    setState({ send: { phase: 'refused', reason: refusal, until: answer?.until ?? null } })
  } else if (sheetClosed) {
    kept = null
    setState({ send: { phase: 'refused', reason: 'not_sent', until: null } })
  } else {
    setState({ send: { phase: 'retry' } })
  }
  // Without an answer too: the request may have arrived, and the overview knows.
  refreshAfterAction()
}

/** Cancel the waiting request. `not_waiting`: it had started or ended already. */
export async function cancelLoginImport(): Promise<'ok' | 'not_waiting' | 'error'> {
  const job = state.overview?.open_job
  if (!job) return 'not_waiting'
  const mine = generation
  const answer = await call<{ result: string }>('cancel_logbook_import', { p_job_id: job.id })
  if (mine === generation) {
    // Take it off the screen at once, so that Cancel cannot be pressed again meanwhile.
    if (answer?.result === 'ok' && state.overview?.open_job?.id === job.id) {
      setState({ overview: { ...state.overview, open_job: null } })
    }
    refreshAfterAction()
  }
  if (answer?.result === 'ok' || answer?.result === 'not_waiting') return answer.result
  return 'error'
}

/** Take every imported climb, and every waiting one, out again. */
export async function removeImportedClimbs(): Promise<'ok' | 'open_request' | 'error'> {
  if (!state.userId) return 'error'
  const mine = generation
  const answer = await call<{ result: string }>('remove_imported_climbs')
  if (mine !== generation) return 'error'
  if (answer?.result === 'ok') {
    // The counts are known now. Showing them at once also keeps the read below from taking
    // the drop for a second change and reloading the logbook twice.
    if (state.overview) {
      setState({ overview: { ...state.overview, imported_count: 0, waiting_count: 0 } })
    }
    void reloadAscents()
  }
  refreshAfterAction()
  if (answer?.result === 'ok' || answer?.result === 'open_request') return answer.result
  return 'error'
}

/** The person has seen how a request ended; every earlier one counts as seen too. The
 *  overview's `unseen` goes away with the read that follows, so a view that marks it on
 *  opening must hold on to the request it shows. */
export async function markLoginImportSeen(jobId: string): Promise<void> {
  if (!supabase || !state.userId || markedSeen === jobId) return
  markedSeen = jobId
  const mine = generation
  let failed: boolean
  try {
    const marking = supabase.rpc('logbook_import_mark_seen', { p_job_id: jobId })
    failed = Boolean((await inTime(marking)).error)
  } catch {
    failed = true
  }
  if (mine !== generation) return
  if (failed) {
    if (markedSeen === jobId) markedSeen = null // let the next look try again
    return
  }
  refreshAfterAction()
}
