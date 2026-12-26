// One bulk catalog download at a time (a rebuild or an export). Two at once can exhaust the
// device, and a rebuild empties a board that an export is reading. Module state rather than
// React's: a download goes on after the user leaves Settings, and must still hold off another.

import { useSyncExternalStore } from 'react'

let busy = false
const listeners = new Set<() => void>()

function set(next: boolean): void {
  busy = next
  for (const l of listeners) l()
}

/** Claim the download. False when another one is going. */
export function beginCatalogDownload(): boolean {
  if (busy) return false
  set(true)
  return true
}

export function endCatalogDownload(): void {
  set(false)
}

function subscribe(listener: () => void): () => void {
  listeners.add(listener)
  return () => listeners.delete(listener)
}

/** Whether a bulk catalog download is going. */
export function useCatalogDownloading(): boolean {
  return useSyncExternalStore(subscribe, () => busy)
}
