// The gym list the "Find a gym" page shows. It is a static file, `/gyms.json`, written by
// scripts/publish_gym_data.py and fetched when the page first opens, not bundled: the
// service worker keeps a copy (stale-while-revalidate, vite.config.ts), so the page works
// offline after one visit and a newly confirmed gym shows up without an app update.
// See docs/gym-directory.md.

import { useSyncExternalStore } from 'react'

/** A gym as the published file carries it. A gym with a board is a confirmed one. */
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
  layoutId?: number
  angle?: number
  boardName?: string
}

/** Whether the app admin has confirmed which board the gym has. */
export function isConfirmed(gym: Gym): gym is Gym & { layoutId: number; angle: number; boardName: string } {
  return gym.layoutId !== undefined && gym.angle !== undefined && gym.boardName !== undefined
}

export type GymsState =
  | { status: 'loading'; gyms: [] }
  | { status: 'loaded'; gyms: Gym[] }
  | { status: 'failed'; gyms: [] }

const GYMS_URL = '/gyms.json'

let state: GymsState = { status: 'loading', gyms: [] }
let started = false
const listeners = new Set<() => void>()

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

async function load(): Promise<void> {
  try {
    const response = await fetch(GYMS_URL)
    if (!response.ok) throw new Error(`HTTP ${response.status}`)
    // The app host answers an unknown path with the app's own HTML, so a body that is not
    // a JSON array of gyms is a failed load, not an empty list.
    const body: unknown = await response.json()
    if (!Array.isArray(body) || !body.every(isGym)) throw new Error('not a gym list')
    set({ status: 'loaded', gyms: body })
  } catch {
    set({ status: 'failed', gyms: [] })
  }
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

export function useGyms(): GymsState {
  return useSyncExternalStore(
    (listener) => {
      listeners.add(listener)
      return () => listeners.delete(listener)
    },
    () => state,
  )
}

/** Test-only: forget the loaded list. */
export function resetGymsStore(): void {
  state = { status: 'loading', gyms: [] }
  started = false
}
