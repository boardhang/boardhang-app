// Finds new versions of the installed app and applies one when the person says so.
//
// The browser downloads a new version in the background and holds it as a "waiting"
// service worker. We only announce it (UpdateBanner): a reload drops the Bluetooth
// connection to the board, so it must never happen unasked. A person who ignores the
// banner gets the new version the next time they fully close and reopen the app.
//
// Browsers look for a new worker on page load, but an installed app can stay open for
// days, so we also ask when the app comes back to the screen and once an hour.

import { useSyncExternalStore } from 'react'

const HOUR_MS = 60 * 60 * 1000
const RETURN_CHECK_MS = 10 * 60 * 1000

/** The downloaded version waiting to be applied, or null when there is nothing to offer. */
let offered: ServiceWorker | null = null
const listeners = new Set<() => void>()

function setOffered(next: ServiceWorker | null): void {
  offered = next
  listeners.forEach((listener) => listener())
}

function subscribe(listener: () => void): () => void {
  listeners.add(listener)
  return () => listeners.delete(listener)
}

export function useUpdateReady(): boolean {
  return useSyncExternalStore(subscribe, () => offered !== null)
}

/** Hide the banner until the next version arrives or the app is opened again. */
export function dismissUpdate(): void {
  setOffered(null)
}

/** Switch to the offered version, then reload into it. */
export function applyUpdate(reload: () => void = () => window.location.reload()): void {
  const worker = offered
  if (!worker) return
  // Another tab already applied it, or a newer version replaced it: a reload is enough.
  if (worker.state !== 'installed') return reload()
  worker.addEventListener('statechange', () => {
    // `redundant`: a newer version replaced this one while the person was tapping.
    if (worker.state === 'activated' || worker.state === 'redundant') reload()
  })
  worker.postMessage({ type: 'SKIP_WAITING' })
}

export async function initAppUpdate(): Promise<void> {
  if (!('serviceWorker' in navigator)) return
  let registration: ServiceWorkerRegistration
  try {
    registration = await navigator.serviceWorker.register('/sw.js')
  } catch {
    return // Blocked or offline: the app still runs, just without an offline copy.
  }

  const watch = (worker: ServiceWorker | null) => {
    worker?.addEventListener('statechange', () => {
      // Without an active worker this is the first install, not an update.
      if (worker.state === 'installed' && registration.active) setOffered(worker)
    })
  }
  if (registration.waiting && registration.active) setOffered(registration.waiting)
  watch(registration.installing)
  registration.addEventListener('updatefound', () => watch(registration.installing))

  let lastCheck = Date.now()
  const check = () => {
    lastCheck = Date.now()
    registration.update().catch(() => {}) // Offline: the next check tries again.
  }
  setInterval(check, HOUR_MS)
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible' && Date.now() - lastCheck >= RETURN_CHECK_MS) check()
  })
}
