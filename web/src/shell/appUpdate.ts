// Finds new versions of the installed app and applies one when the person says so.
//
// The browser downloads a new version in the background and holds it as a "waiting"
// service worker. We only announce it (UpdateBanner): a reload drops the Bluetooth
// connection to the board, so it must never happen unasked. A person who ignores the
// banner gets the new version the next time they refresh, or fully close and reopen the app.
//
// The switch on refresh is a script in index.html, not here: it is the way out of a release
// that crashes while loading, when nothing in this bundle runs.
//
// Browsers look for a new worker on page load, but an installed app can stay open for
// days, so we also ask when the app comes back to the screen and once an hour.
//
// Some browsers have no service worker for us (Bluefy, where iPhone users connect to their
// board). They load the newest version on every page load, so there we only compare this
// build with the server's version.json, and Update is a plain reload once the server answers.

import { useSyncExternalStore } from 'react'
import { isThisBuild } from './version'

const HOUR_MS = 60 * 60 * 1000
const RETURN_CHECK_MS = 10 * 60 * 1000
/** Keep in sync with the switch-on-refresh script in index.html. */
const SWITCH_TIMEOUT_MS = 5 * 1000

/** The downloaded version waiting to be applied, 'on-server' when a reload is all it takes
 *  to get it, or null when there is nothing to offer. */
type Offer = ServiceWorker | 'on-server' | null
let offered: Offer = null
const listeners = new Set<() => void>()

function setOffered(next: Offer): void {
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

const reloadPage = () => window.location.reload()

/** Switch to the offered version, then reload into it. `onStalled`: it did not take over in time. */
export function applyUpdate(onStalled: () => void, reload: () => void = reloadPage): void {
  if (offered === 'on-server') void reloadIfReachable(onStalled, reload)
  else if (offered) switchTo(offered, onStalled, reload)
}

/** These browsers keep no copy of the app, so a reload without a signal would replace the
 *  running app with an error page and drop the board. */
async function reloadIfReachable(onStalled: () => void, reload: () => void): Promise<void> {
  const abort = new AbortController()
  const timer = setTimeout(() => abort.abort(), SWITCH_TIMEOUT_MS)
  try {
    const response = await fetch('/version.json', { cache: 'no-store', signal: abort.signal })
    if (!response.ok) return onStalled()
  } catch {
    return onStalled()
  } finally {
    clearTimeout(timer)
  }
  reload()
}

function switchTo(worker: ServiceWorker, onStalled: () => void, reload: () => void): void {
  // Another tab already applied it, or a newer version replaced it: a reload is enough.
  if (worker.state !== 'installed') return reload()
  const onChange = () => {
    // `redundant`: a newer version replaced this one while the person was tapping.
    if (worker.state !== 'activated' && worker.state !== 'redundant') return
    stop()
    reload()
  }
  // After the timeout a late switch must not reload: a board may be connected by then.
  const timer = setTimeout(() => {
    stop()
    onStalled()
  }, SWITCH_TIMEOUT_MS)
  const stop = () => {
    clearTimeout(timer)
    worker.removeEventListener('statechange', onChange)
  }
  worker.addEventListener('statechange', onChange)
  worker.postMessage({ type: 'SKIP_WAITING' })
}

/** Opening a second tab or returning from sign-in also loads the page, but is no refresh. */
function isRefresh(): boolean {
  const [entry] = performance.getEntriesByType('navigation') as PerformanceNavigationTiming[]
  return entry?.type === 'reload'
}

export async function initAppUpdate(): Promise<void> {
  if (!('serviceWorker' in navigator)) return watchServer()
  let registration: ServiceWorkerRegistration
  try {
    registration = await navigator.serviceWorker.register('/sw.js')
  } catch {
    // Blocked or offline: the app still runs, just without an offline copy. A page that an
    // earlier worker serves from its cache would not get the new version by reloading.
    if (!navigator.serviceWorker.controller) watchServer()
    return
  }

  const watch = (worker: ServiceWorker | null) => {
    worker?.addEventListener('statechange', () => {
      // Without an active worker this is the first install, not an update.
      if (worker.state === 'installed' && registration.active) setOffered(worker)
    })
  }
  const { waiting, active } = registration
  if (isRefresh()) {
    // index.html is already switching to the new version, which may have left `waiting` by now:
    // offer it only if that stalls. An uncontrolled page is in its first install, not an update.
    const switching = active?.state === 'activating' && navigator.serviceWorker.controller
    const next = active && (waiting ?? (switching ? active : null))
    if (next) setTimeout(() => setOffered(next), SWITCH_TIMEOUT_MS)
  } else if (waiting && active) setOffered(waiting)
  watch(registration.installing)
  registration.addEventListener('updatefound', () => watch(registration.installing))

  checkRegularly(() => registration.update())
}

function watchServer(): void {
  const look = async () => {
    const response = await fetch('/version.json', { cache: 'no-store' })
    if (!response.ok) return
    setOffered(isThisBuild(await response.json()) ? null : 'on-server')
  }
  look().catch(() => {}) // The browser may have reopened an old copy of the page.
  checkRegularly(look)
}

function checkRegularly(look: () => Promise<unknown>): void {
  let lastCheck = Date.now()
  const check = () => {
    lastCheck = Date.now()
    look().catch(() => {}) // Offline: the next check tries again.
  }
  setInterval(check, HOUR_MS)
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible' && Date.now() - lastCheck >= RETURN_CHECK_MS) check()
  })
}
