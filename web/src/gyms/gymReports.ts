// Telling Boardhang which board a gym has, and flagging a listed board as wrong
// (docs/gym-directory.md). This module owns the random device id, the rule for whether a
// climber's board is among the boards a gym lists, the two database calls and the messages
// shown for their results.
//
// The calls go to two database functions, `report_gym_setup` and `flag_gym_setup`, which
// answer with a result instead of raising. Nothing here throws: whatever goes wrong ends
// as the outcome "unavailable", so adding a board never waits for or fails on a report.
// A call that gets no answer within `CALL_TIMEOUT_MS` ends the same way.
//
// A request carries the gym id, the device id, a board, an angle, hold sets and, for a
// flag, a note. It never carries a position.

import { toast } from 'sonner'
import { boardByLayoutId } from '../board/boards'
import { holdSetContext } from '../board/holdSetMembership'
import { boardNameWithoutBrand } from '../boards/boardDisplay'
import { supabase } from '../supabase/client'
import {
  gymBoards,
  listingFromTable,
  normaliseHoldSetIds,
  setGymBoards,
  type Gym,
  type GymBoard,
  type GymListing,
} from './gymsStore'
import { withTimeLimit } from './timeLimit'

/** The host of the production app (the same host as `CANONICAL_ORIGIN` in
 *  api/_lib/origin.ts). Reports and flags are sent only from here. */
export const GYM_REPORTS_HOST = 'www.boardhang.app'

/** The localStorage key of the developer flag. On any other host (a preview, a local
 *  build) nothing is sent unless it is set to '1':
 *
 *      localStorage.setItem('gymReportsDev', '1')
 */
export const GYM_REPORTS_DEV_KEY = 'gymReportsDev'

/** The localStorage key of the device id: a random UUID made on first use. It is not a
 *  secret and names no one; the database uses it to count one device's reports and flags. */
export const GYM_REPORTS_DEVICE_KEY = 'gymReportsDeviceId'

/** A board setup as the climber has it on the add-board page. */
export interface SetupDraft {
  layoutId: number
  angle: number
  /** The hold-set selection: `holdSetContext().active` on the setup page. Null, absent or
   *  empty means not known. */
  holdSets?: Iterable<number> | null
  /** Whether the climber changed the selection on the setup page. Only `false` matters:
   *  an untouched selection counts as not known. A report or a flag sends hold sets only
   *  when this is `true`. */
  holdSetsChanged?: boolean
}

/** What a flag may suggest as the right setup. Every part is optional. */
export interface FlagSuggestion {
  layoutId?: number | null
  angle?: number | null
  holdSets?: Iterable<number> | null
  holdSetsChanged?: boolean
}

/** One board of a gym's list, named by its type and angle. */
export interface BoardRef {
  layoutId: number
  angle: number
}

export interface FlagOptions {
  suggestion?: FlagSuggestion | null
  /** A short note. Trimmed; empty is sent as none. The database cuts it at 280 characters. */
  note?: string | null
  /** The listed board the flag is about, as this device's list has it. Left out for a
   *  flag about the gym as a whole. */
  about?: BoardRef | null
  /** The flag says the gym has one more board, not that a listed one is wrong. Its note
   *  then starts with `ADDITION_NOTE`. */
  addition?: boolean
}

/** A flag has no reason field: a flag that reports one more board is told apart by how its
 *  note starts. The owner's `flags` command looks for this exact sentence
 *  (`ADDITION_PREFIX` in scripts/gym_admin.py), so change both together. */
export const ADDITION_NOTE = 'This gym also has this board.'

/**
 * How a report ended.
 *  - `applied`: the gym now lists this board.
 *  - `already-known`: the gym lists this board type already, at this angle or another, and
 *    nothing changed; `board` is that entry, when the answer carried the gym's list.
 *  - `sign-in-needed`: the gym lists boards of other types, and adding one more takes an
 *    account the database accepts. Nothing was stored.
 *  - `further-limit`: the same case, signed in, on a day when no more boards can be added
 *    to gyms that list one. Nothing was stored.
 */
export type ReportOutcome =
  | { result: 'applied' }
  | { result: 'already-known'; board: GymBoard | null }
  | { result: 'sign-in-needed' | 'further-limit' | 'already-sent' | 'limit' | 'invalid' | 'unavailable' }

/** How a flag ended. `no-setup`: the gym has no setup to flag. */
export type FlagOutcome = { result: 'sent' | 'already-sent' | 'limit' | 'invalid' | 'no-setup' | 'unavailable' }

/** What the add flow's "tell Boardhang" ended up sending. */
export type FlagOrReportOutcome =
  | { sent: 'flag'; outcome: FlagOutcome }
  | { sent: 'report'; outcome: ReportOutcome }

/** The part of a gym the messages need. */
export type GymRef = { id: string; name: string }

const UNAVAILABLE = { result: 'unavailable' } as const
/** The longest a call may take. Past it the outcome is "unavailable": the flag sheet must
 *  not sit on "Sending" for ever. */
const CALL_TIMEOUT_MS = 15_000
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

// ─── Where sending is on, and who is sending ─────────────────────────────────────────────

/** Whether this build sends reports and flags: the production app, or a build a developer
 *  switched on with `GYM_REPORTS_DEV_KEY`. */
export function gymReportsEnabled(): boolean {
  try {
    if (globalThis.location?.hostname === GYM_REPORTS_HOST) return true
    return localStorage.getItem(GYM_REPORTS_DEV_KEY) === '1'
  } catch {
    return false
  }
}

function randomUuid(): string {
  if (typeof crypto.randomUUID === 'function') return crypto.randomUUID()
  // `randomUUID` needs a secure context; a developer's build on a LAN address has none.
  const b = crypto.getRandomValues(new Uint8Array(16))
  b[6] = (b[6] & 0x0f) | 0x40
  b[8] = (b[8] & 0x3f) | 0x80
  const hex = Array.from(b, (byte) => byte.toString(16).padStart(2, '0')).join('')
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
}

/** This device's id, made on first use. Null when it cannot be kept (storage is blocked
 *  or full): an id that changes on every call would dodge the per-device limits, so
 *  nothing is sent then. */
function deviceId(): string | null {
  try {
    const kept = localStorage.getItem(GYM_REPORTS_DEVICE_KEY)
    if (kept !== null && UUID.test(kept)) return kept
    const made = randomUuid()
    localStorage.setItem(GYM_REPORTS_DEVICE_KEY, made)
    return localStorage.getItem(GYM_REPORTS_DEVICE_KEY) === made ? made : null
  } catch {
    return null
  }
}

// ─── Hold sets and matching ──────────────────────────────────────────────────────────────

function sortedIds(ids: Iterable<number> | null | undefined): number[] | null {
  if (!ids) return null
  const sorted = normaliseHoldSetIds(ids)
  return sorted.length > 0 ? sorted : null
}

/** The hold sets a side knows, sorted, or null. A selection the climber did not change
 *  is not known. */
function knownHoldSets(side: { holdSets?: Iterable<number> | null; holdSetsChanged?: boolean }): number[] | null {
  return side.holdSetsChanged === false ? null : sortedIds(side.holdSets)
}

/** The hold sets a report or a flag sends: the board's filterable ids in the selection,
 *  sorted, and only when the climber changed the selection. Otherwise null, "not known". */
export function reportHoldSets(draft: FlagSuggestion): number[] | null {
  if (draft.holdSetsChanged !== true) return null
  const ids = sortedIds(draft.holdSets)
  if (!ids) return null
  const board = typeof draft.layoutId === 'number' ? boardByLayoutId(draft.layoutId) : undefined
  if (!board) return ids
  const filterable = holdSetContext(board.membershipResource, '').filterable
  if (filterable.length === 0) return ids
  const kept = ids.filter((id) => filterable.includes(id))
  return kept.length > 0 ? kept : null
}

/** Where a climber's board is among the boards a gym lists. `entry` is the listed board it
 *  was compared with. */
export type SetupMatch =
  | { listed: 'no' }
  | { listed: 'same'; entry: GymBoard }
  | { listed: 'differs'; entry: GymBoard; differs: 'angle' | 'hold-sets' }

/** The entry of a list that a board of this type at this angle goes with: the one of the
 *  type at the angle, or failing that the first one of the type. */
export function entryOfType(boards: GymBoard[], layoutId: number, angle: number): GymBoard | null {
  const ofType = boards.filter((board) => board.layoutId === layoutId)
  return ofType.find((board) => board.angle === angle) ?? ofType[0] ?? null
}

/**
 * Whether the climber's board is among the boards the gym lists. The entry it goes with is
 * the one of its board type at its angle, or failing that the one of its board type. No
 * such entry: the type is not listed. An entry at another angle differs, and so does one
 * whose hold sets contradict the climber's. Hold sets are compared as sets, and only when
 * both sides know them. A gym with no board lists nothing.
 */
export function setupsMatch(gym: Pick<Gym, 'boards'>, draft: SetupDraft): SetupMatch {
  const entry = entryOfType(gymBoards(gym), draft.layoutId, draft.angle)
  if (!entry) return { listed: 'no' }
  if (entry.angle !== draft.angle) return { listed: 'differs', entry, differs: 'angle' }
  const [listed, mine] = [sortedIds(entry.holdSets), knownHoldSets(draft)]
  if (!listed || !mine) return { listed: 'same', entry }
  const agree = listed.length === mine.length && listed.every((id, i) => id === mine[i])
  return agree ? { listed: 'same', entry } : { listed: 'differs', entry, differs: 'hold-sets' }
}

// ─── The two calls ───────────────────────────────────────────────────────────────────────

/** Call one of the functions. The answer's `result` and the whole answer, or null when
 *  sending is off, there is no device id, no client, no connection, no answer in time or
 *  no such answer. */
async function call(
  fn: 'report_gym_setup' | 'flag_gym_setup',
  args: (device: string) => Record<string, unknown>,
): Promise<{ result: string; body: Record<string, unknown> } | null> {
  try {
    if (!gymReportsEnabled()) return null
    const client = supabase
    if (!client) return null
    const device = deviceId()
    if (!device) return null
    // supabase-js does not try a function call again by itself, so this is one request.
    const answer = await withTimeLimit(CALL_TIMEOUT_MS, (signal) => client.rpc(fn, args(device)).abortSignal(signal))
    if (!answer) return null
    const { data, error } = answer
    if (error || typeof data !== 'object' || data === null || Array.isArray(data)) return null
    const body = data as Record<string, unknown>
    return typeof body.result === 'string' ? { result: body.result, body } : null
  } catch {
    return null
  }
}

/** Hand the gym's list out of an answer to the store, which replaces this device's copy of
 *  that gym's boards with it. An answer without a list leaves the copy alone. Returns the
 *  list, or null when the answer carried none. */
function takeListing(gymId: string, body: Record<string, unknown>): GymListing | null {
  const listing = listingFromTable(body.state, body.boards)
  if (!listing) return null
  try {
    setGymBoards(gymId, listing)
  } catch {
    // The map catches up on its next load.
  }
  return listing
}

/**
 * Report a board a gym has. The first report of a gym becomes its first board. A gym that
 * lists the board type already is left as it is. A gym that lists other board types gets
 * the board added when the caller is signed in. Every answer given after the gym was read
 * says what the gym lists, and this device's copy of the gym takes that. Never throws.
 */
export async function reportGymSetup(gymId: string, draft: SetupDraft): Promise<ReportOutcome> {
  const holdSets = reportHoldSets(draft)
  const answer = await call('report_gym_setup', (device) => ({
    p_gym_id: gymId,
    p_device_id: device,
    p_layout_id: draft.layoutId,
    p_angle: draft.angle,
    p_hold_sets: holdSets,
  }))
  if (!answer) return UNAVAILABLE
  switch (answer.result) {
    case 'applied':
      takeListing(gymId, answer.body)
      return { result: 'applied' }
    case 'already_known': {
      const listing = takeListing(gymId, answer.body)
      return {
        result: 'already-known',
        board: entryOfType(listing?.boards ?? [], draft.layoutId, draft.angle),
      }
    }
    case 'sign_in_needed':
      takeListing(gymId, answer.body)
      return { result: 'sign-in-needed' }
    case 'limit':
      // The limit on further boards is answered after the gym was read, so it carries the
      // gym's list. The device's and the all-devices limit, and a pause, carry none.
      return { result: takeListing(gymId, answer.body) ? 'further-limit' : 'limit' }
    case 'already_sent':
      return { result: 'already-sent' }
    case 'invalid':
      return { result: 'invalid' }
    default:
      return UNAVAILABLE
  }
}

/** Flag what a gym lists as wrong, or as short of a board, with an optional suggested
 *  board, the listed board it is about and a note. Changes nothing anyone sees and shows no
 *  message. Never throws. */
export async function flagGymSetup(gymId: string, options: FlagOptions = {}): Promise<FlagOutcome> {
  const suggestion = options.suggestion ?? {}
  const written = options.note?.trim() ?? ''
  const note = options.addition ? `${ADDITION_NOTE} ${written}`.trim() : written
  const about = options.about ?? null
  const answer = await call('flag_gym_setup', (device) => ({
    p_gym_id: gymId,
    p_device_id: device,
    p_layout_id: suggestion.layoutId ?? null,
    p_angle: suggestion.angle ?? null,
    p_hold_sets: reportHoldSets(suggestion),
    p_note: note ? note : null,
    p_about_layout_id: about?.layoutId ?? null,
    p_about_angle: about?.angle ?? null,
  }))
  switch (answer?.result) {
    case 'sent':
    case 'limit':
    case 'invalid':
      return { result: answer.result }
    case 'already_sent':
      return { result: 'already-sent' }
    case 'no_setup':
      return { result: 'no-setup' }
    default:
      return UNAVAILABLE
  }
}

/** What the add flow's flag says beside the climber's setup: the listed board it is about,
 *  and whether it reports one more board. */
export type AddFlowFlag = Pick<FlagOptions, 'about' | 'addition'>

/** The add flow's flag: the climber's setup as the suggestion. The device's list can be
 *  old, so when the server says the gym lists no board after all, the same setup is sent
 *  as a report instead. Shows no message. Never throws. */
export async function flagGymSetupOrReport(
  gymId: string,
  draft: SetupDraft,
  flag: AddFlowFlag = {},
): Promise<FlagOrReportOutcome> {
  const outcome = await flagGymSetup(gymId, { suggestion: draft, about: flag.about, addition: flag.addition })
  if (outcome.result !== 'no-setup') return { sent: 'flag', outcome }
  return { sent: 'report', outcome: await reportGymSetup(gymId, draft) }
}

// ─── Who is sending ──────────────────────────────────────────────────────────────────────

/** Whether a session is there, asked once the client has finished restoring it. This
 *  module has no access to the app's sign-in state (a hook), and a message can be due
 *  after the page that sent the report is gone. No client, no answer in time and a failed
 *  read all count as signed out. Never throws. */
export async function hasSession(): Promise<boolean> {
  try {
    const client = supabase
    if (!client) return false
    const answer = await withTimeLimit(CALL_TIMEOUT_MS, () => client.auth.getSession())
    return Boolean(answer?.data.session)
  } catch {
    return false
  }
}

// ─── Flags sent since the page loaded ────────────────────────────────────────────────────
// Kept in this module, not in a component, so a gym's sheet still says "Sent" when it is
// opened again. It is gone on the next page load; the database still refuses a second flag.

const flaggedGyms = new Set<string>()

/** Remember that this device's flag for the gym is in: sent now, or sent before. */
export function markGymFlagged(gymId: string): void {
  flaggedGyms.add(gymId)
}

/** Whether a flag for this gym was sent, or found already sent, during this page load. */
export function hasFlaggedGym(gymId: string): boolean {
  return flaggedGyms.has(gymId)
}

/** Forget the flagged gyms. For tests. */
export function resetFlaggedGyms(): void {
  flaggedGyms.clear()
}

// ─── Messages ────────────────────────────────────────────────────────────────────────────
// Raised here, not by the page that sent the report: the add flow has navigated to the
// catalog by the time the answer arrives.

interface Message {
  kind: 'success' | 'info'
  text: string
  /** The message gets a "See it" button that opens this gym on the map. */
  seeGymId?: string
}

// "See it" opens the gym on the map. This module has no router (the router imports it), so
// the app shell hands the way in.
let openGymOnMap: ((gymId: string) => void) | null = null

/** Tell this module how to open a gym on the map; null takes it away again. */
export function setOpenGymOnMap(open: ((gymId: string) => void) | null): void {
  openGymOnMap = open
}

/** The thank-you for a board that was added to a gym, wherever it was added from. */
export function addedThanks(gym: { name: string }): string {
  return `Thanks. Other climbers can now find this board at ${gym.name}.`
}

/** What to tell the climber after a report sent while adding a board, or null for nothing.
 *  `signedIn` is whether the climber has a session; it matters for one answer only. */
export function reportMessage(gym: GymRef, outcome: ReportOutcome, signedIn = false): Message | null {
  switch (outcome.result) {
    case 'applied':
      return {
        kind: 'success',
        text: addedThanks(gym),
        seeGymId: gym.id,
      }
    case 'already-known':
      return {
        kind: 'info',
        text: outcome.board
          ? `${gym.name} is listed with a ${boardNameWithoutBrand(outcome.board.boardName)} at ${outcome.board.angle}°.`
          : `${gym.name} already has this board listed.`,
        seeGymId: gym.id,
      }
    // The gym lists other boards, and the database did not take this one. Signed out, the
    // way on is to sign in and add it from the gym's sheet, which "See it" opens. Signed
    // in, the account is one the database does not accept (its email is not confirmed, or
    // it was closed), and there is no sign-in to offer.
    case 'sign-in-needed':
      return signedIn
        ? { kind: 'info', text: `Your board was not added to ${gym.name}. This account cannot add boards to gyms.` }
        : { kind: 'info', text: `${gym.name} lists other boards. Sign in to add yours.`, seeGymId: gym.id }
    case 'further-limit':
      return { kind: 'info', text: `Your board was not added to ${gym.name} today. Try again tomorrow.` }
    // Not sent (the limit, no connection, sending off): nothing. The board was added, which
    // is what the climber came for, and there is no retry to offer from a message.
    default:
      return null
  }
}

/** What to tell the climber after a flag sent while adding a board, or null for nothing. */
export function addFlowFlagMessage(gym: GymRef, outcome: FlagOutcome): Message | null {
  switch (outcome.result) {
    case 'sent':
      return { kind: 'success', text: `Thanks. We'll check ${gym.name}.` }
    // Not sent: nothing, as for a report.
    default:
      return null
  }
}

/** Show a line to the climber. Never throws: a line that cannot be shown must not undo or
 *  fail what it is about. */
export function showLine(
  kind: Message['kind'],
  text: string,
  options?: { action?: { label: string; onClick: () => void } },
): void {
  try {
    if (options) toast[kind](text, options)
    else toast[kind](text)
  } catch {
    // Nothing to do: the send or the add flow goes on.
  }
}

function show(message: Message | null): void {
  if (!message) return
  const open = openGymOnMap
  const gymId = message.seeGymId
  showLine(message.kind, message.text, {
    action: open && gymId ? { label: 'See it', onClick: () => open(gymId) } : undefined,
  })
}

/** Show the message for a report's outcome, if it has one. Never throws. */
export async function showReportMessage(gym: GymRef, outcome: ReportOutcome): Promise<void> {
  // Asked only for the one answer whose message depends on it, and after the answer: the
  // call itself waited for the session to be restored.
  const signedIn = outcome.result === 'sign-in-needed' && (await hasSession())
  show(reportMessage(gym, outcome, signedIn))
}

/** `reportGymSetup`, then the message for its outcome. For the add flow: call it after
 *  the local add and do not await it. Never throws. */
export async function sendReportWithMessages(gym: GymRef, draft: SetupDraft): Promise<ReportOutcome> {
  const outcome = await reportGymSetup(gym.id, draft)
  await showReportMessage(gym, outcome)
  return outcome
}

/** For a board the gym gets only from a signed-in climber, pressed while the session was
 *  still being restored: wait for the session, then send the report with its message when
 *  there is one, and nothing when there is none. Never throws. */
export async function sendReportOnceSignedIn(gym: GymRef, draft: SetupDraft): Promise<ReportOutcome | null> {
  if (!(await hasSession())) return null
  return sendReportWithMessages(gym, draft)
}

/** `flagGymSetupOrReport`, then the message for whichever was sent. For what the climber
 *  chose to tell Boardhang in the add flow. Never throws. */
export async function sendFlagOrReportWithMessages(
  gym: GymRef,
  draft: SetupDraft,
  flag: AddFlowFlag = {},
): Promise<FlagOrReportOutcome> {
  const sent = await flagGymSetupOrReport(gym.id, draft, flag)
  if (sent.sent === 'flag') show(addFlowFlagMessage(gym, sent.outcome))
  else await showReportMessage(gym, sent.outcome)
  return sent
}
