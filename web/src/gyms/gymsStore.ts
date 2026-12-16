// The gym list the "Find a gym" page shows. It is read in three steps (docs/gym-directory.md):
//
//   1. live, from the `gyms` table (the master copy of each gym's state and setup), so a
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
// A setup the server answered a report with (`setGymSetup`) is kept apart from the lists
// and laid over every list shown or saved, until a live read that started after it
// answers: a read already under way when the report went out still has the old row.

import { useSyncExternalStore } from 'react'
import { boardByLayoutId } from '../board/boards'
import { supabase } from '../supabase/client'
import { withTimeLimit } from './timeLimit'

/** A gym as the published file carries it. Live rows are mapped into the same shape. */
export interface Gym {
  id: string
  name: string
  city: string
  country: string
  lat: number
  lng: number
  website?: string
  /** Whether the board has LED lights, as the public list had it. Not checked by us. */
  led?: boolean
  /** Only ever "reported": the setup is a climber's word. A confirmed gym has a board and
   *  no state; a gym with no board is not confirmed. */
  state?: 'reported'
  layoutId?: number
  angle?: number
  boardName?: string
  /** The board's hold sets, sorted ids, when known. */
  holdSets?: number[]
}

type GymWithSetup = Gym & { layoutId: number; angle: number; boardName: string }

/** Whether the gym's board and angle are known, reported or confirmed. This decides the
 *  filled pin, the board filters and "Open this board". */
export function hasSetup(gym: Gym): gym is GymWithSetup {
  return gym.layoutId !== undefined && gym.angle !== undefined && gym.boardName !== undefined
}

/** Whether the setup is a climber's report that the app admin has not checked. */
export function isReported(gym: Gym): gym is GymWithSetup & { state: 'reported' } {
  return hasSetup(gym) && gym.state === 'reported'
}

/** The words shown with a setup that is a climber's report. */
export const REPORTED_BY_CLIMBER = 'Reported by a climber'

/** A gym's setup as one line, "MoonBoard 2024 · 25°", or null when it has none. */
export function setupLine(gym: Gym): string | null {
  return hasSetup(gym) ? `${gym.boardName} · ${gym.angle}°` : null
}

/** Hold-set ids as the app keeps and sends them: whole numbers, sorted, no repeats. */
export function normaliseHoldSetIds(ids: Iterable<unknown>): number[] {
  return [...new Set([...ids].filter((id): id is number => Number.isInteger(id)))].sort((a, b) => a - b)
}

/** The names of the gym's known hold sets, from the board registry. An id the board does
 *  not have is left out. Empty when the hold sets are not known. */
export function gymHoldSetNames(gym: Gym): string[] {
  if (gym.layoutId === undefined || !gym.holdSets) return []
  const sets = boardByLayoutId(gym.layoutId)?.holdSets ?? []
  return gym.holdSets.flatMap((id) => sets.find((s) => s.id === id)?.name ?? [])
}

export type GymsState =
  | { status: 'loading'; gyms: [] }
  | { status: 'loaded'; gyms: Gym[] }
  | { status: 'failed'; gyms: [] }

const GYMS_URL = '/gyms.json'
/** The localStorage key of the last good live list: `{ v: 1, gyms: Gym[] }`. */
export const GYMS_SAVED_KEY = 'gymsLastGood'
const SAVED_VERSION = 1

const TABLE = 'gyms'
const COLUMNS = 'id,name,city,country,lat,lng,website,led,state,layout_id,angle,hold_sets'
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
// The setups `setGymSetup` was given, by gym id. `at` is the value of `patchClock` when
// the setup came in: a live read drops the ones that were there when it started.
const patches = new Map<string, { setup: GymSetup; at: number }>()
let patchClock = 0

function set(next: GymsState): void {
  state = next
  for (const listener of listeners) listener()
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
    typeof g.lng === 'number'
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

/** The setup fields of a gym, in the file's key order. Null for a board the app lacks. */
function setupFields(
  reported: boolean,
  layoutId: number,
  angle: number,
  holdSets: unknown,
): Pick<Gym, 'state' | 'layoutId' | 'angle' | 'boardName' | 'holdSets'> | null {
  const board = boardByLayoutId(layoutId)
  if (!board) return null
  const sets = Array.isArray(holdSets) ? normaliseHoldSetIds(holdSets) : []
  return {
    ...(reported ? { state: 'reported' as const } : {}),
    layoutId,
    angle,
    boardName: board.name,
    ...(sets.length > 0 ? { holdSets: sets } : {}),
  }
}

/** One table row as a gym, or null for a closed gym or a row that is not a gym. */
function toGym(row: Record<string, unknown>): Gym | null {
  if (row.state === 'closed') return null
  const base = { id: row.id, name: row.name, city: row.city, country: row.country, lat: row.lat, lng: row.lng }
  if (!isGym(base)) return null
  const gym: Gym = base
  if (typeof row.website === 'string' && row.website !== '') gym.website = row.website
  if (typeof row.led === 'boolean') gym.led = row.led
  if (
    (row.state === 'reported' || row.state === 'confirmed') &&
    typeof row.layout_id === 'number' &&
    typeof row.angle === 'number'
  ) {
    // A board this version of the app does not have: shown as a gym with no known setup.
    Object.assign(gym, setupFields(row.state === 'reported', row.layout_id, row.angle, row.hold_sets))
  }
  return gym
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

/** The list with the setups from `setGymSetup` laid over it. */
function patched(gyms: Gym[]): Gym[] {
  if (patches.size === 0) return gyms
  return gyms.map((gym) => {
    const patch = patches.get(gym.id)
    return (patch && withSetup(gym, patch.setup)) ?? gym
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
  // This read started after these setups came in, so it is the server's word on them.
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

/** A gym's setup as the server last answered it: after a report is accepted, or when the
 *  server says the gym already has one. */
export interface GymSetup {
  state: 'reported' | 'confirmed'
  layoutId: number
  angle: number
  holdSets?: number[] | null
}

function withSetup(gym: Gym, setup: GymSetup): Gym | null {
  const fields = setupFields(setup.state === 'reported', setup.layoutId, setup.angle, setup.holdSets)
  if (!fields) return null
  const { state: _state, layoutId: _layoutId, angle: _angle, boardName: _boardName, holdSets: _holdSets, ...rest } = gym
  return { ...rest, ...fields }
}

/** Set one gym's setup in the loaded list and in the saved copy, so the map shows it
 *  without waiting for the next live read. The setup is also kept for the lists a load
 *  shows or saves from now on, until a live read that starts after this call answers.
 *  Does nothing for a board the app does not have, and changes no list for a gym that is
 *  not in it. */
export function setGymSetup(gymId: string, setup: GymSetup): void {
  if (!boardByLayoutId(setup.layoutId)) return
  patches.set(gymId, { setup, at: ++patchClock })
  if (state.status !== 'loaded') return
  const patch = (gyms: Gym[]): Gym[] | null => {
    const index = gyms.findIndex((gym) => gym.id === gymId)
    const next = index === -1 ? null : withSetup(gyms[index], setup)
    return next ? gyms.map((gym, i) => (i === index ? next : gym)) : null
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

/** Test-only: forget the loaded list and the setups from `setGymSetup`. The saved copy on the device is left alone. */
export function resetGymsStore(): void {
  state = { status: 'loading', gyms: [] }
  started = false
  run += 1
  patches.clear()
}
