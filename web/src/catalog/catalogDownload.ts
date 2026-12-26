// One bulk catalog download at a time, across the Settings cards that start them (rebuild and
// export). Two at once can exhaust the device, and a rebuild empties a board that an export is
// reading. Module state rather than React's: a rebuild goes on after the user leaves Settings.

import { useSyncExternalStore } from 'react'

interface CatalogDownload {
  busy: boolean
  /** Goes up with every download started, so a file made during an earlier one can be told
   *  apart from the current catalog. */
  run: number
}

let state: CatalogDownload = { busy: false, run: 0 }
const listeners = new Set<() => void>()

function set(next: CatalogDownload): void {
  state = next
  for (const l of listeners) l()
}

/** Claim the download. Returns its run number, or null when another one is going. */
export function beginCatalogDownload(): number | null {
  if (state.busy) return null
  set({ busy: true, run: state.run + 1 })
  return state.run
}

export function endCatalogDownload(): void {
  set({ ...state, busy: false })
}

function subscribe(listener: () => void): () => void {
  listeners.add(listener)
  return () => listeners.delete(listener)
}

export function useCatalogDownload(): CatalogDownload {
  return useSyncExternalStore(subscribe, () => state)
}
