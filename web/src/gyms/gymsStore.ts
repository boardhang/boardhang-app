// The gym list the "Find a gym" page shows. It is read in three steps (docs/gym-directory.md):
//
//   1. live, from the `gyms` table (the master copy of each gym's state and boards), so a
//      climber's report shows on the next load with no app update;
//   2. else the last good live list, kept on this device;
//   3. else the static file `/gyms.json`, written by scripts/publish_gym_data.py. The
//      service worker keeps a copy of it (stale-while-revalidate, vite.config.ts).
//
// The saved copy, or the static file when there is none, is shown at once and the live
// list replaces it when it arrives. A live read is good only when it returns at least half
// as many gyms as the copy it would replace, and never zero: an empty or half-seeded
// table, a missing table, no Supabase configuration and no connection all end at a
// working map. Each read has a time limit, so the page never waits for ever.
//
// The boards the server answered a report with (`setGymBoards`) are kept apart from the
// lists and laid over every list shown or saved, until a live read that started after them
// answers: a read already under way when the report went out still has the old row.

import { useSyncExternalStore } from 'react'
import { BOARDS, boardByLayoutId, type CatalogBoardDef } from '../board/boards'
import { supabase } from '../supabase/client'
import { withTimeLimit } from './timeLimit'

/** One board a gym lists: a board type at an angle. The same type at two angles is two
 *  boards, which is how a wall that tilts is listed. */
export interface GymBoard {
  layoutId: number
  angle: number
  boardName: string
  /** The board's hold sets, sorted ids, when known. */
  holdSets?: number[]
  /** Only ever "reported": the board is a climber's word. A confirmed board has no state. */
  state?: 'reported'
}

/** A gym as the published file carries it. Live rows are mapped into the same shape. */
export interface Gym {
  id: string
  name: string
  city: string
  country: string
  lat: number
  lng: number
  website?: string
  /** The gym's Instagram account, the bare handle. Not checked here: the sheet builds the
   *  link only through `instagramUrl`, which refuses any other shape. */
  instagram?: string
  /** Whether the gym's boards have LED lights, as the public list had it. Not checked by us. */
  led?: boolean
  /** Only ever "reported": every board the gym lists is a climber's word. A gym with a
   *  confirmed board has no state; a gym with no board is not confirmed. */
  state?: 'reported'
  /** Every board the gym lists, in the list's order: layout id rising, then the steeper
   *  angle first. Absent for a gym with no board. */
  boards?: GymBoard[]
}

/** A gym's state and boards, as a `Gym` holds them. */
export type GymListing = Pick<Gym, 'state' | 'boards'>

const NO_BOARDS: GymBoard[] = []

/** The boards a gym lists. Empty for a gym with none. */
export function gymBoards(gym: Pick<Gym, 'boards'>): GymBoard[] {
  return gym.boards ?? NO_BOARDS
}

/** Whether the gym lists any board, reported or confirmed. This decides the filled pin,
 *  whether the gym is on the map page, and which sheet it gets. */
export function hasBoards(gym: Pick<Gym, 'boards'>): boolean {
  return gymBoards(gym).length > 0
}

/** Whether the board is a climber's report that the app admin has not checked. */
export function isReportedBoard(board: GymBoard): boolean {
  return board.state === 'reported'
}

/** The board types a gym lists, each once: a type at two angles is one type. */
export function gymLayoutIds(gym: Pick<Gym, 'boards'>): number[] {
  return [...new Set(gymBoards(gym).map((board) => board.layoutId))]
}

/** The board types a gym does not list, in the app's order: the ones a report can add to it. */
export function unlistedBoards(gym: Pick<Gym, 'boards'>): CatalogBoardDef[] {
  const listed = gymLayoutIds(gym)
  return BOARDS.filter((board) => !listed.includes(board.layoutId))
}

/** The words shown with a board that is a climber's report. */
export const REPORTED_BY_CLIMBER = 'Reported by a climber'

/** A board as one line: "MoonBoard 2024 · 25°". */
export function boardLine(board: GymBoard): string {
  return `${board.boardName} · ${board.angle}°`
}

/** A board as one line for a screen reader, with whose word it is. */
export function boardLabel(board: GymBoard): string {
  return isReportedBoard(board) ? `${boardLine(board)}. ${REPORTED_BY_CLIMBER}` : boardLine(board)
}

/** Hold-set ids as the app keeps and sends them: whole numbers, sorted, no repeats. */
export function normaliseHoldSetIds(ids: Iterable<unknown>): number[] {
  return [...new Set([...ids].filter((id): id is number => Number.isInteger(id)))].sort((a, b) => a - b)
}

/** The names of a board's known hold sets, from the board registry. An id the board does
 *  not have is left out. Empty when the hold sets are not known. */
export function boardHoldSetNames(board: GymBoard): string[] {
  if (!board.holdSets) return []
  const sets = boardByLayoutId(board.layoutId)?.holdSets ?? []
  return board.holdSets.flatMap((id) => sets.find((s) => s.id === id)?.name ?? [])
}

export type GymsState =
  | { status: 'loading'; gyms: [] }
  | { status: 'loaded'; gyms: Gym[] }
  | { status: 'failed'; gyms: [] }

const GYMS_URL = '/gyms.json'
/** The localStorage key of the last good live list: `{ v: 2, gyms: Gym[] }`. */
export const GYMS_SAVED_KEY = 'gymsLastGood'
// Version 1 held one board per gym, in fields on the gym. Such a copy has the shape of a
// list of gyms with no board, so it is told apart by its version and dropped.
const SAVED_VERSION = 2

const TABLE = 'gyms'
const COLUMNS = 'id,name,city,country,lat,lng,website,instagram,led,state,boards'
// PostgREST caps a response at 1,000 rows whatever the range asks for, so the table is read
// page by page in id order until a page comes back empty.
const PAGE_SIZE = 1000
/** The longest the whole live read may take. Past it the read counts as failed. */
const LIVE_TIMEOUT_MS = 15_000
/** The longest the static file may take. */
const STATIC_TIMEOUT_MS = 10_000

let state: GymsState = { status: 'loading', gyms: [] }
let started = false
// Bumped by every new load and by a reset, so a load that was overtaken changes nothing.
let run = 0
const listeners = new Set<() => void>()
// The boards `setGymBoards` was given, by gym id. `at` is the value of `patchClock` when
// they came in: a live read drops the ones that were there when it started.
const patches = new Map<string, { listing: GymListing; at: number }>()
let patchClock = 0

function set(next: GymsState): void {
  state = next
  for (const listener of listeners) listener()
}

function isBoard(value: unknown): value is GymBoard {
  if (typeof value !== 'object' || value === null) return false
  const b = value as Record<string, unknown>
  return (
    Number.isInteger(b.layoutId) &&
    Number.isInteger(b.angle) &&
    typeof b.boardName === 'string' &&
    (b.holdSets === undefined || (Array.isArray(b.holdSets) && b.holdSets.every(Number.isInteger))) &&
    (b.state === undefined || b.state === 'reported')
  )
}

function isGym(value: unknown): value is Gym {
  if (typeof value !== 'object' || value === null) return false
  const g = value as Record<string, unknown>
  return (
    typeof g.id === 'string' &&
    typeof g.name === 'string' &&
    typeof g.city === 'string' &&
    typeof g.country === 'string' &&
    typeof g.lat === 'number' &&
    typeof g.lng === 'number' &&
    (g.boards === undefined || (Array.isArray(g.boards) && g.boards.every(isBoard))) &&
    // The shape of before boards were a list: the board sat in fields on the gym. The
    // service worker can still hand out such a copy of the static file once. Read as it
    // is, the gym would look like one with no board, so it is not a gym of this shape.
    !('layoutId' in g)
  )
}

// ─── The saved copy (best-effort: private mode and a full quota must not break the page) ──

function readSaved(): Gym[] | null {
  try {
    const raw = localStorage.getItem(GYMS_SAVED_KEY)
    if (raw === null) return null
    const body = JSON.parse(raw) as { v?: unknown; gyms?: unknown } | null
    if (body?.v !== SAVED_VERSION || !Array.isArray(body.gyms)) return null
    if (body.gyms.length === 0 || !body.gyms.every(isGym)) return null
    return body.gyms
  } catch {
    return null
  }
}

function writeSaved(gyms: Gym[]): void {
  try {
    localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: SAVED_VERSION, gyms }))
  } catch {
    // Not saved: the next visit falls back to the static file.
  }
}

// ─── The static file ─────────────────────────────────────────────────────────────────────

async function readStatic(): Promise<Gym[] | null> {
  try {
    return await withTimeLimit(STATIC_TIMEOUT_MS, async (signal) => {
      const response = await fetch(GYMS_URL, { signal })
      if (!response.ok) return null
      // The app host answers an unknown path with the app's own HTML, so a body that is not
      // a JSON array of gyms is a failed load, not an empty list.
      const body: unknown = await response.json()
      return Array.isArray(body) && body.length > 0 && body.every(isGym) ? body : null
    })
  } catch {
    return null
  }
}

// ─── The live read ───────────────────────────────────────────────────────────────────────

/** One entry of a `boards` list as the table holds it, in the file's key order. Null for
 *  an entry that is not a board, and for a board this version of the app does not have. */
function toBoard(entry: unknown): GymBoard | null {
  if (typeof entry !== 'object' || entry === null) return null
  const { layout_id: layoutId, angle, hold_sets: holdSets, state } = entry as Record<string, unknown>
  if (typeof layoutId !== 'number' || !Number.isInteger(layoutId)) return null
  if (typeof angle !== 'number' || !Number.isInteger(angle)) return null
  if (state !== 'reported' && state !== 'confirmed') return null
  const board = boardByLayoutId(layoutId)
  if (!board) return null
  const sets = Array.isArray(holdSets) ? normaliseHoldSetIds(holdSets) : []
  return {
    layoutId,
    angle,
    boardName: board.name,
    ...(sets.length > 0 ? { holdSets: sets } : {}),
    ...(state === 'reported' ? { state } : {}),
  }
}

/**
 * A gym's `state` and `boards` as the table holds them, in a row of `gyms` or in an answer
 * to a report, as a gym holds them. Null when `boards` is not a list or the state is not
 * one a listed gym has: there is nothing to go by. An entry the app does not have is
 * dropped and the gym keeps the rest; with none left, or for an unconfirmed gym, it is a
 * gym with no board.
 */
export function listingFromTable(state: unknown, boards: unknown): GymListing | null {
  if (!Array.isArray(boards)) return null
  if (state === 'unconfirmed') return {}
  if (state !== 'reported' && state !== 'confirmed') return null
  const kept = boards.flatMap((entry) => toBoard(entry) ?? [])
  if (kept.length === 0) return {}
  return { ...(state === 'reported' ? { state } : {}), boards: kept }
}

/** One table row as a gym, or null for a closed gym or a row that is not a gym. */
function toGym(row: Record<string, unknown>): Gym | null {
  if (row.state === 'closed') return null
  const base = { id: row.id, name: row.name, city: row.city, country: row.country, lat: row.lat, lng: row.lng }
  if (!isGym(base)) return null
  const gym: Gym = base
  if (typeof row.website === 'string' && row.website !== '') gym.website = row.website
  if (typeof row.instagram === 'string' && row.instagram !== '') gym.instagram = row.instagram
  if (typeof row.led === 'boolean') gym.led = row.led
  // A row whose boards cannot be read is shown as a gym with no known board.
  return { ...gym, ...listingFromTable(row.state, row.boards) }
}

/** One `range()` window. It is asked for once here: supabase-js tries a read that got no
 *  answer again by itself (three more times, over 7 s), and tries of our own on top of
 *  those multiplied into a long wait. */
async function fetchPage(
  client: NonNullable<typeof supabase>,
  from: number,
  signal: AbortSignal,
): Promise<Record<string, unknown>[]> {
  const { data, error } = await client
    .from(TABLE)
    .select(COLUMNS)
    .order('id', { ascending: true })
    .abortSignal(signal)
    .range(from, from + PAGE_SIZE - 1)
  if (error) throw error
  return (data ?? []) as unknown as Record<string, unknown>[]
}

/** Every gym in the table that is not closed, or null when the read failed, took longer
 *  than `LIVE_TIMEOUT_MS` or Supabase is not configured. Never throws. */
async function readLive(): Promise<Gym[] | null> {
  const client = supabase
  if (!client) return null
  try {
    return await withTimeLimit(LIVE_TIMEOUT_MS, async (signal) => {
      const gyms: Gym[] = []
      for (let from = 0; ; ) {
        const page = await fetchPage(client, from, signal)
        if (page.length === 0) break
        for (const row of page) {
          const gym = toGym(row)
          if (gym) gyms.push(gym)
        }
        from += page.length
      }
      return gyms
    })
  } catch {
    return null
  }
}

/** The gym with its state and boards replaced, in the file's key order. */
function withListing(gym: Gym, listing: GymListing): Gym {
  const { state: _state, boards: _boards, ...rest } = gym
  return {
    ...rest,
    ...(listing.state ? { state: listing.state } : {}),
    ...(listing.boards && listing.boards.length > 0 ? { boards: listing.boards } : {}),
  }
}

/** The list with the boards from `setGymBoards` laid over it. */
function patched(gyms: Gym[]): Gym[] {
  if (patches.size === 0) return gyms
  return gyms.map((gym) => {
    const patch = patches.get(gym.id)
    return patch ? withListing(gym, patch.listing) : gym
  })
}

async function load(): Promise<void> {
  const mine = ++run
  // Started before anything is awaited, so it runs alongside the static file.
  const readFrom = patchClock
  const live = readLive()

  let base = readSaved()
  if (base) set({ status: 'loaded', gyms: patched(base) })
  else {
    base = await readStatic()
    if (mine !== run) return
    if (base) set({ status: 'loaded', gyms: patched(base) })
  }

  // With nothing to show, the page stays on "loading" until the live read answers, fails
  // or runs out of time.
  const fresh = await live
  if (mine !== run) return
  const good = fresh !== null && fresh.length > 0 && fresh.length * 2 >= (base?.length ?? 0)
  if (!good) {
    if (!base) set({ status: 'failed', gyms: [] })
    return
  }
  // This read started after these boards came in, so it is the server's word on them.
  for (const [gymId, patch] of patches) if (patch.at <= readFrom) patches.delete(gymId)
  const next = patched(fresh)
  writeSaved(next)
  // The same list as the one on show (the usual case on a second visit): nothing to redraw.
  if (state.status === 'loaded' && JSON.stringify(state.gyms) === JSON.stringify(next)) return
  set({ status: 'loaded', gyms: next })
}

/** Fetch the list once. Safe to call on every render of the page. */
export function ensureGymsLoaded(): void {
  if (started) return
  started = true
  void load()
}

/** Try again after a failed load. */
export function retryGyms(): void {
  set({ status: 'loading', gyms: [] })
  started = true
  void load()
}

/** Set one gym's state and boards, as the server last answered them, in the loaded list
 *  and in the saved copy, so the map shows them without waiting for the next live read.
 *  They replace what the gym listed: the server's list is the whole list. They are also
 *  kept for the lists a load shows or saves from now on, until a live read that starts
 *  after this call answers. Changes no list for a gym that is not in it. */
export function setGymBoards(gymId: string, listing: GymListing): void {
  patches.set(gymId, { listing, at: ++patchClock })
  if (state.status !== 'loaded') return
  const patch = (gyms: Gym[]): Gym[] | null => {
    const index = gyms.findIndex((gym) => gym.id === gymId)
    if (index === -1) return null
    const next = withListing(gyms[index], listing)
    return gyms.map((gym, i) => (i === index ? next : gym))
  }
  const next = patch(state.gyms)
  if (!next) return
  set({ status: 'loaded', gyms: next })
  // Only a copy that is already there: the static file must not become "the last good
  // live list" by way of one edit.
  const saved = readSaved()
  const nextSaved = saved && patch(saved)
  if (nextSaved) writeSaved(nextSaved)
}

export function useGyms(): GymsState {
  return useSyncExternalStore(
    (listener) => {
      listeners.add(listener)
      return () => listeners.delete(listener)
    },
    () => state,
  )
}

/** Test-only: forget the loaded list and the boards from `setGymBoards`. The saved copy on the device is left alone. */
export function resetGymsStore(): void {
  state = { status: 'loading', gyms: [] }
  started = false
  run += 1
  patches.clear()
}
