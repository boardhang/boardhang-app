// Per-slab "new benchmarks since I last looked" store. Reads the public benchmark_events
// table (rows the server-side trigger writes on every catalog rising edge, see
// supabase/migrations/0018_benchmark_notifications.sql / plan KTD1) and diffs against a
// device-local watermark to surface unseen problems on the catalog banner and the boards drawer's
// tile mark. Everything but the fetch is synchronous, cache-backed, and useSyncExternalStore-driven —
// mirrors recentsStore.ts.
//
// Home's section follows its own rule, kept at the end of this file: each benchmark for 30
// days from the first time Home could show it, whatever the watermark says.
//
// Design points from the plan:
//   • Watermark defaults to now-on-first-touch so a fresh device / first-ever slab sync doesn't
//     present pre-existing benchmarks as new (R4).
//   • Query filters `discarded_at is null`, so an operator `--discard` retracts the banner and
//     tile mark along with the push (KTD1); `notified_at` is IGNORED by the client so banners survive
//     the drain and don't require the sender to have run.
//   • Fetch is best-effort and per-added-board: null supabase client, offline, or a
//     server-side failure degrades to "no unseen" — the boards drawer stays fully-offline usable.
//   • Advancing the watermark to `now()` also drops the in-memory cache so the banner and tile mark
//     clear in the same frame.

import { useSyncExternalStore } from 'react'
import { supabase } from '../supabase/client'

/** One unseen benchmark event on a slab. */
export interface BenchmarkEvent {
  /** Catalog problem the event points at — the id the deep link resolves against. */
  sourceCatalogId: string
  /** ISO timestamp the event was captured at (server clock). */
  createdAt: string
}

/** Snapshot for a single slab. Empty ids = no tile mark, no banner. */
export interface BenchmarkNewsSnapshot {
  /** Ids of unseen events on this slab, most-recent first. */
  ids: string[]
  /** Timestamps aligned with `ids`; index [0] is the freshest event. */
  createdAt: string[]
}

const EMPTY_SNAPSHOT: BenchmarkNewsSnapshot = Object.freeze({
  ids: [] as string[],
  createdAt: [] as string[],
}) as BenchmarkNewsSnapshot

const watermarkKey = (layoutId: number, angle: number) => `benchmarkSeen_${layoutId}_${angle}`
const slabKey = (layoutId: number, angle: number) => `${layoutId}_${angle}`

// Guard against the trigger's rare clock skew where a captured event's created_at can be
// microseconds ahead of the row's insert time. Not doing this is not disastrous (worst case
// the watermark bumps to a value that swallows an in-flight event on this device), but adding
// a fixed offset when a slab first touches makes "fresh device shows nothing" deterministic.
const WATERMARK_STARTUP_OFFSET_MS = 1_000

// ─── localStorage (best-effort — matches boardStore's Bluefy/quota guards) ────
function readLS(key: string): string | null {
  try {
    return localStorage.getItem(key)
  } catch {
    return null
  }
}

function writeLS(key: string, value: string): void {
  try {
    localStorage.setItem(key, value)
  } catch {
    // Best-effort; degrades to a re-derived default next read.
  }
}

/** The watermark for this slab, or null when we've never touched it (first-touch case). */
export function getWatermark(layoutId: number, angle: number): string | null {
  const raw = readLS(watermarkKey(layoutId, angle))
  return raw && !Number.isNaN(Date.parse(raw)) ? raw : null
}

/** Get the watermark, seeding to now() the first time this slab is touched so pre-existing
 *  benchmarks never present as new on a fresh device (R4). */
function ensureWatermark(layoutId: number, angle: number): string {
  const existing = getWatermark(layoutId, angle)
  if (existing) return existing
  const seeded = new Date(Date.now() + WATERMARK_STARTUP_OFFSET_MS).toISOString()
  writeLS(watermarkKey(layoutId, angle), seeded)
  return seeded
}

/** Advance the watermark to now(); clears the slab's cached snapshot so the banner + tile mark drop
 *  in the same frame. Called on view, dismiss, and the R3 "silent advance" path.
 *
 *  Bumps the slab's generation counter FIRST so any in-flight `refreshBenchmarkNews` for this
 *  slab (kicked off by the same effect that renders the banner) is treated as stale on arrival
 *  and does not re-populate the cache with the pre-clear result set (finding #1 — dismiss race
 *  where a slow fetch resurrects a just-cleared banner within 1-2s of the tap). */
export function markSeen(layoutId: number, angle: number): void {
  bumpSlabGeneration(layoutId, angle)
  writeLS(watermarkKey(layoutId, angle), new Date().toISOString())
  cache.delete(slabKey(layoutId, angle))
  emit()
}

// ─── Reactive layer (mirrors recentsStore.ts) ─────────────────────────────────
const listeners = new Set<() => void>()
const cache = new Map<string, BenchmarkNewsSnapshot>()
// Monotonic version bumped on every mutation. useSyncExternalStore's getSnapshot must return a
// referentially-stable value between mutations — a number is; a freshly-built Map is not (a
// naive Map return causes an infinite render loop). Callers that need derived data (like the
// per-slab new-benchmarks set in the boards drawer) subscribe on this and useMemo their own derivation.
let version = 0

// Per-slab generation counter. `markSeen` (and any future mutation that should invalidate an
// in-flight fetch on ONE slab) bumps the slab's entry; `refreshBenchmarkNews` snapshots the
// value at fetch start and drops the result on resolution if the counter advanced. Semantically
// this is the KTD7 `cacheGeneration` pattern from `web/src/lists/listsSync.ts`, sliced per slab
// because per-slab mutations are per slab too.
const slabGeneration = new Map<string, number>()

// Global identity generation counter. `clearBenchmarkNewsCache` (called by
// `syncBenchmarkNewsIdentity` on user change) bumps this — a fetch that captured the previous
// value is dropped on resolution regardless of per-slab generation. Distinct axis from
// slabGeneration because an identity switch invalidates every slab, including ones that were
// never touched by markSeen (so slabGeneration has no entry for them).
let identityGeneration = 0

function bumpSlabGeneration(layoutId: number, angle: number): void {
  const k = slabKey(layoutId, angle)
  slabGeneration.set(k, (slabGeneration.get(k) ?? 0) + 1)
}

function currentSlabGeneration(layoutId: number, angle: number): number {
  return slabGeneration.get(slabKey(layoutId, angle)) ?? 0
}

function emit(): void {
  version++
  for (const l of listeners) l()
}

function snapshotFor(layoutId: number, angle: number): BenchmarkNewsSnapshot {
  return cache.get(slabKey(layoutId, angle)) ?? EMPTY_SNAPSHOT
}

/** Load the unseen events for `slabs` from the server and cache them. Best-effort: an offline
 *  client, an unconfigured build, or a network/PostgREST error resolves to an empty snapshot
 *  for each slab rather than throwing (the boards drawer must stay usable offline). */
export async function refreshBenchmarkNews(slabs: Array<{ layoutId: number; angle: number }>): Promise<void> {
  if (!supabase || slabs.length === 0) return
  // Snapshot the per-slab generation counter alongside the watermark BEFORE issuing the fetch —
  // if markSeen (or any future mutation that bumps the generation) fires while this fetch is in
  // flight, we detect the drift on resolution and discard that slab's result rather than
  // repopulating the cache with the pre-clear rows (finding #1).
  const bounds = slabs.map((s) => ({
    ...s,
    watermark: ensureWatermark(s.layoutId, s.angle),
    gen: currentSlabGeneration(s.layoutId, s.angle),
    identityGen: identityGeneration,
  }))

  // One request per slab keeps the OR filter simple and lets a single failure degrade only
  // that slab. The volumes are small (a handful of added boards × a handful of unseen events).
  const outcomes = await Promise.all(
    bounds.map(async ({ layoutId, angle, watermark, gen, identityGen }) => {
      try {
        const { data, error } = await supabase!
          .from('benchmark_events')
          .select('source_catalog_id, created_at')
          .eq('layout_id', layoutId)
          .eq('angle', angle)
          .is('discarded_at', null)
          .gt('created_at', watermark)
          .order('created_at', { ascending: false })
          .limit(500)
        if (error) return { layoutId, angle, gen, identityGen, snapshot: EMPTY_SNAPSHOT }
        const ids: string[] = []
        const createdAt: string[] = []
        for (const row of data ?? []) {
          const rowRec = row as { source_catalog_id?: unknown; created_at?: unknown }
          if (typeof rowRec.source_catalog_id === 'string' && typeof rowRec.created_at === 'string') {
            ids.push(rowRec.source_catalog_id)
            createdAt.push(rowRec.created_at)
          }
        }
        return {
          layoutId, angle, gen, identityGen,
          snapshot: ids.length === 0 ? EMPTY_SNAPSHOT : { ids, createdAt },
        }
      } catch {
        return { layoutId, angle, gen, identityGen, snapshot: EMPTY_SNAPSHOT }
      }
    }),
  )
  let anyLanded = false
  for (const { layoutId, angle, gen, identityGen, snapshot } of outcomes) {
    // Discard the slab's result if either the per-slab generation advanced (markSeen while
    // in flight — finding #1) OR the identity generation advanced (user switch / sign-out
    // via syncBenchmarkNewsIdentity — finding #7). The identity guard is what saves fresh
    // slabs that had no slabGeneration entry when the fetch started.
    if (identityGen !== identityGeneration) continue
    if (currentSlabGeneration(layoutId, angle) !== gen) continue
    cache.set(slabKey(layoutId, angle), snapshot)
    anyLanded = true
  }
  // Only bump the reactive version when at least one slab's result actually landed, so a
  // fully-invalidated fetch (every result discarded) doesn't spuriously re-run derivations
  // that would just re-read the cache values markSeen already set.
  if (anyLanded) emit()
}

/** The events matching a caller-supplied filter (typically climbable + hold-set installed).
 *  Callers usually want the *count* — that's the number to show in "N new benchmarks". Returned
 *  order matches the cached fresh-first order. */
export function filterNewsIds(
  layoutId: number,
  angle: number,
  keep: (sourceCatalogId: string) => boolean,
): string[] {
  const snap = snapshotFor(layoutId, angle)
  return snap.ids.filter(keep)
}

/** Reactive snapshot for a slab; empty when unseen count is zero, unconfigured, or offline. */
export function useBenchmarkNews(layoutId: number, angle: number): BenchmarkNewsSnapshot {
  return useSyncExternalStore(
    (cb) => {
      listeners.add(cb)
      return () => listeners.delete(cb)
    },
    () => snapshotFor(layoutId, angle),
  )
}

/** A version number that increments whenever any slab's unseen-events cache mutates (fetch
 *  result landed, watermark advanced). Callers useMemo their derived data on `[version, …]`
 *  so a Map / array they build stays referentially stable across renders. */
export function useBenchmarkNewsVersion(): number {
  return useSyncExternalStore(
    (cb) => {
      listeners.add(cb)
      return () => listeners.delete(cb)
    },
    () => version,
  )
}

/** Non-reactive: how many unseen events a slab currently has (0 when uncached or empty). Used
 *  inside `useMemo` on the reactive version to derive the boards drawer's new-benchmarks set. */
export function unseenCount(layoutId: number, angle: number): number {
  return snapshotFor(layoutId, angle).ids.length
}

/** Result of a `?newSince=<iso>` fetch: `ids` is the set of problems promoted after `since` on
 *  the given slab. `error` distinguishes "the server said no rows" from "we couldn't reach the
 *  server" so the deep-link view can decide between "nothing new here anymore" and "still trying".
 */
export interface NewSinceFetch {
  ids: string[]
  error: boolean
}

/** Fetch event ids on `(layoutId, angle)` with `created_at > since and discarded_at is null` —
 *  the exact set the `?newSince=<since>` catalog view renders. Independent of the watermark: a
 *  device that hasn't seen these events yet and one that has both resolve the same set. */
export async function fetchEventIdsSince(
  layoutId: number,
  angle: number,
  since: string,
): Promise<NewSinceFetch> {
  const events = await fetchEventsSince(layoutId, angle, since)
  return events ? { ids: events.map((e) => e.sourceCatalogId), error: false } : { ids: [], error: true }
}

/** The slab's undiscarded events after `since`, newest first, or null when the server could
 *  not be reached or refused. */
async function fetchEventsSince(layoutId: number, angle: number, since: string): Promise<BenchmarkEvent[] | null> {
  if (!supabase) return null
  try {
    const { data, error } = await supabase
      .from('benchmark_events')
      .select('source_catalog_id, created_at')
      .eq('layout_id', layoutId)
      .eq('angle', angle)
      .is('discarded_at', null)
      .gt('created_at', since)
      .order('created_at', { ascending: false })
      .limit(500)
    if (error) return null
    const events: BenchmarkEvent[] = []
    for (const row of data ?? []) {
      const rec = row as { source_catalog_id?: unknown; created_at?: unknown }
      if (typeof rec.source_catalog_id === 'string' && typeof rec.created_at === 'string') {
        events.push({ sourceCatalogId: rec.source_catalog_id, createdAt: rec.created_at })
      }
    }
    return events
  } catch {
    return null
  }
}

// ─── Identity lifecycle (mirrors syncSessionsIdentity, docs/solutions/offline-first-sync Trap 3) ──

const LAST_USER_KEY = 'benchmarkNewsLastUser'

/** Best-effort scrub of every `benchmarkSeen_*` watermark from localStorage. Called by
 *  `syncBenchmarkNewsIdentity` on identity change so a shared device never lets user B
 *  inherit user A's dismissal state (finding #7). */
function clearWatermarksLocalStorage(): void {
  try {
    const doomed: string[] = []
    for (let i = 0; i < localStorage.length; i++) {
      const k = localStorage.key(i)
      if (k && k.startsWith('benchmarkSeen_')) doomed.push(k)
    }
    for (const k of doomed) {
      try {
        localStorage.removeItem(k)
      } catch {
        /* ignore per-key failure */
      }
    }
  } catch {
    /* localStorage completely unavailable — nothing to clear */
  }
}

/** Clear the in-memory cache + persisted watermarks + bump every slab's generation. Called
 *  from `syncBenchmarkNewsIdentity` when the signed-in identity changes. Same shape as
 *  `clearSessionsCache` in sessionsStore.ts. */
export function clearBenchmarkNewsCache(): void {
  // Bump the global identity generation FIRST so any in-flight fetch from before the identity
  // change is dropped on resolution rather than repopulating user A's snapshot into user B's
  // session — this single bump invalidates every in-flight fetch across every slab, including
  // ones that had no per-slab generation entry when the fetch started (a fresh Boards-page
  // mount is the common case).
  identityGeneration += 1
  cache.clear()
  clearWatermarksLocalStorage()
  emit()
}

/**
 * Reconcile with the signed-in identity, called from `AuthProvider.resolveSession` beside
 * `syncSessionsIdentity` / `syncListsIdentity`. Clears the store + watermarks whenever the
 * user id changes (sign-out or a different user) so on a shared device user B never inherits
 * user A's dismissal state. A same-user restore is a no-op — token refresh must not churn the
 * store (matches R9/AE4 semantics from the plan even though push isn't the concern here).
 *
 * Sync + localStorage-only, no Supabase calls — safe to await inside the auth callback
 * (no re-entrant Supabase call, no deadlock risk).
 */
export function syncBenchmarkNewsIdentity(userId: string | null): void {
  const next = userId ?? ''
  let prev: string | null = null
  try {
    prev = localStorage.getItem(LAST_USER_KEY)
  } catch {
    /* ignore */
  }
  if (prev === next) return
  clearBenchmarkNewsCache()
  try {
    localStorage.setItem(LAST_USER_KEY, next)
  } catch {
    /* ignore */
  }
  // Again, now that the new identity is on record: Home's section reads its visits by it.
  emit()
}

// Test hook: reset all in-memory state so unit tests can start clean. Not exported from index.
export function __resetBenchmarkNewsForTests(): void {
  cache.clear()
  recent.clear()
  recentFailed.clear()
  recentRequests.clear()
  listeners.clear()
  slabGeneration.clear()
  identityGeneration = 0
  // Also reset the monotonic version counter so a test asserting on absolute version values
  // starts from zero — otherwise it accumulates across tests via the module singleton and a
  // future test subscribing on `useBenchmarkNewsVersion` sees non-zero initial state.
  version = 0
}

// ─── Home's section: 30 days from the first time a benchmark shows ────────────
//
// A benchmark stays in Home's section for 30 days from the first visit to Home that could
// show it. Open the app often and that is 30 days from the day it was added. Come back
// after two months and everything added since the last visit is there, for 30 days from
// the return. A device new to the slab starts with the last 30 days.
//
// The device keeps the last visit to Home of each day, per slab and account. A benchmark is
// first shown on the first visit after it was added, so the ones still inside their 30 days
// are those added after the newest visit that is itself 30 days old: one date answers for
// all of them.

/** Days a benchmark stays in Home's "New benchmarks" section. */
export const NEW_BENCHMARK_DAYS = 30

/** The UTC midnight `NEW_BENCHMARK_DAYS` before today. A whole day, so what the section
 *  lists holds still through a day. */
export function newBenchmarksCutoff(now: Date = new Date()): string {
  return new Date(
    Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() - NEW_BENCHMARK_DAYS),
  ).toISOString()
}

/** What the device keeps for Home's section on one slab. */
interface HomeVisits {
  /** The last visit of each day, oldest first; none older than the one the section
   *  counts from. A device new to the slab gets one more in front, 30 days before its
   *  first visit. */
  visits: string[]
  /** The server's date of the newest benchmark listed when the climber cleared the
   *  section, or null. */
  clearedAt: string | null
}

// Kept per account and outside the watermarks' `benchmarkSeen_` prefix. Another account
// starts as a new device, but an account's own visits and clear outlive a sign-out, and a
// launch that reads as signed out (offline with an expired session), which wipes the
// watermarks.
const homeVisitor = () => readLS(LAST_USER_KEY) || 'anon'
const homeVisitsKey = (layoutId: number, angle: number) => `benchmarkHome_${homeVisitor()}_${layoutId}_${angle}`

/** Whose visits Home's section counts: the account, or 'anon'. Reactive, because two of them
 *  can have the same `newBenchmarksSince` and still each need their own visit on record. */
export function useHomeVisitor(): string {
  return useSyncExternalStore((cb) => {
    listeners.add(cb)
    return () => listeners.delete(cb)
  }, homeVisitor)
}

function readHomeVisits(layoutId: number, angle: number): HomeVisits {
  try {
    const parsed = JSON.parse(readLS(homeVisitsKey(layoutId, angle)) ?? 'null') as Partial<HomeVisits> | null
    const visits = Array.isArray(parsed?.visits)
      ? parsed.visits.filter((v) => typeof v === 'string' && !Number.isNaN(Date.parse(v))).sort()
      : []
    const clearedAt =
      typeof parsed?.clearedAt === 'string' && !Number.isNaN(Date.parse(parsed.clearedAt)) ? parsed.clearedAt : null
    return { visits, clearedAt }
  } catch {
    return { visits: [], clearedAt: null }
  }
}

/** The newest visit that is 30 days old, or null on a device new to the slab. */
function countedFrom(visits: string[], cutoff: string): string | null {
  return visits.findLast((v) => v <= cutoff) ?? null
}

/** Note that Home showed the slab's section now. A later visit the same day takes the
 *  earlier one's place: a benchmark added between the two has been shown. */
export function recordNewBenchmarksVisit(layoutId: number, angle: number, now: Date = new Date()): void {
  const { visits, clearedAt } = readHomeVisits(layoutId, angle)
  const cutoff = newBenchmarksCutoff(now)
  const at = now.toISOString()
  const today = at.slice(0, 10)
  const earlier = visits.filter((v) => v.slice(0, 10) !== today)
  const next = visits.length === 0 ? [cutoff, at] : [...earlier, at].sort()
  // Visits older than the one the section counts from no longer decide anything.
  const from = countedFrom(next, cutoff)
  const kept = from ? next.filter((v) => v >= from) : next
  writeLS(homeVisitsKey(layoutId, angle), JSON.stringify({ visits: kept, clearedAt } satisfies HomeVisits))
  emit()
}

/** Home's section lists the slab's benchmarks added after this. */
export function newBenchmarksSince(layoutId: number, angle: number, now: Date = new Date()): string {
  const { visits, clearedAt } = readHomeVisits(layoutId, angle)
  const cutoff = newBenchmarksCutoff(now)
  const from = countedFrom(visits, cutoff) ?? cutoff
  // Compared as dates; returned as written, so a clear keeps the server's microseconds.
  return clearedAt !== null && Date.parse(clearedAt) >= Date.parse(from) ? clearedAt : from
}

/** Reactive `newBenchmarksSince`. */
export function useNewBenchmarksSince(layoutId: number, angle: number): string {
  return useSyncExternalStore(
    (cb) => {
      listeners.add(cb)
      return () => listeners.delete(cb)
    },
    () => newBenchmarksSince(layoutId, angle),
  )
}

const NO_EVENTS: BenchmarkEvent[] = []
/** What Home's section last fetched for each slab, newest first. Public data, so an account
 *  change leaves it alone; it outlives Home so coming back draws the section at once. */
const recent = new Map<string, BenchmarkEvent[]>()

/** The slabs with nothing in `recent` whose last fetch failed. */
const recentFailed = new Set<string>()

/** The date each of those lists was fetched from. */
const fetchedSince = new WeakMap<BenchmarkEvent[], string>()

/** Whether a list reaches back to `since`. One fetched for another account may not: it stays
 *  up until this account's own has answered, and lacks what was added before it starts. */
export function reachesBackTo(events: BenchmarkEvent[], since: string): boolean {
  const from = fetchedSince.get(events)
  return from !== undefined && Date.parse(from) <= Date.parse(since)
}

/** Per slab, how many `refreshRecentBenchmarks` were sent, and the number of the newest one
 *  whose answer was kept. */
const recentRequests = new Map<string, { sent: number; answered: number }>()

/** Fetch the slab's benchmarks that Home's section lists. Resolves to the new list, or to null
 *  when there is none: offline or on an error the list fetched before stands. Unlike the
 *  unseen events above, the watermark plays no part. */
export async function refreshRecentBenchmarks(
  layoutId: number,
  angle: number,
  now: Date = new Date(),
): Promise<BenchmarkEvent[] | null> {
  const slab = slabKey(layoutId, angle)
  const requests = recentRequests.get(slab) ?? { sent: 0, answered: 0 }
  recentRequests.set(slab, requests)
  const request = ++requests.sent
  const visitor = homeVisitor()
  const since = newBenchmarksSince(layoutId, angle, now)
  const events = await fetchEventsSince(layoutId, angle, since)
  // Not while a later request is still out: that one decides.
  if (!events && request === requests.sent && homeVisitor() === visitor && !recent.has(slab)) {
    recentFailed.add(slab)
    emit()
  }
  // Dropped: an answer older than the one kept, or one asked for another account, whose list
  // may start from a later date. A later request that failed overtakes nothing.
  if (!events || request < requests.answered || homeVisitor() !== visitor) return null
  requests.answered = request
  const list = events.length === 0 ? NO_EVENTS : events
  if (events.length > 0) fetchedSince.set(events, since)
  recent.set(slab, list)
  recentFailed.delete(slab)
  emit()
  return list
}

/** Non-reactive read of what `refreshRecentBenchmarks` last fetched; the same array between
 *  fetches. It can hold a benchmark from before `newBenchmarksSince`, fetched on an earlier
 *  day: the reader leaves those out. */
export function recentBenchmarks(layoutId: number, angle: number): BenchmarkEvent[] {
  return recent.get(slabKey(layoutId, angle)) ?? NO_EVENTS
}

/** Reactive `recentBenchmarks`. */
export function useRecentBenchmarks(layoutId: number, angle: number): BenchmarkEvent[] {
  return useSyncExternalStore(
    (cb) => {
      listeners.add(cb)
      return () => listeners.delete(cb)
    },
    () => recentBenchmarks(layoutId, angle),
  )
}

/** Whether `useRecentBenchmarks` has a list to go by: an empty one can also mean that none was
 *  ever fetched. `failed` stands until a fetch succeeds, also while it is tried again. */
export type RecentBenchmarksStatus = 'pending' | 'failed' | 'fetched'

/** Reactive. */
export function useRecentBenchmarksStatus(layoutId: number, angle: number): RecentBenchmarksStatus {
  return useSyncExternalStore(
    (cb) => {
      listeners.add(cb)
      return () => listeners.delete(cb)
    },
    () => {
      const slab = slabKey(layoutId, angle)
      if (recent.has(slab)) return 'fetched'
      return recentFailed.has(slab) ? 'failed' : 'pending'
    },
  )
}

/** `before` with whatever `since` has on top of it, newest first. The same array when that is
 *  nothing: Home knows a list's problems by it. */
function mergeEvents(since: BenchmarkEvent[], before: BenchmarkEvent[]): BenchmarkEvent[] {
  const key = (e: BenchmarkEvent) => `${e.sourceCatalogId} ${e.createdAt}`
  const had = new Set(before.map(key))
  const added = since.filter((e) => !had.has(key(e)))
  if (added.length === 0) return before
  return [...added, ...before].sort(
    (a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt),
  )
}

const snapshotEvents = ({ ids, createdAt }: BenchmarkNewsSnapshot): BenchmarkEvent[] =>
  ids.map((sourceCatalogId, i) => ({ sourceCatalogId, createdAt: createdAt[i] }))

/** The climber marked the benchmarks in Home's section as seen. `through` is the server's date
 *  of the newest one it listed: that one and everything before it are left out from now on, and
 *  only a later one brings the section back. Clears the catalog banner and the drawer's mark for
 *  the slab as well.
 *
 *  Returns the way back: it puts all three back, with any benchmark fetched since on top,
 *  without the network unless the unseen events had not been loaded yet. It does nothing once another account is in, or after a later clear. */
export function clearNewBenchmarks(layoutId: number, angle: number, through: string): () => void {
  const slab = slabKey(layoutId, angle)
  const visitor = homeVisitor()
  const { visits, clearedAt } = readHomeVisits(layoutId, angle)
  const watermark = getWatermark(layoutId, angle)
  const unseen = cache.get(slab)
  const listed = recent.get(slab)

  writeLS(homeVisitsKey(layoutId, angle), JSON.stringify({ visits, clearedAt: through } satisfies HomeVisits))
  markSeen(layoutId, angle)
  const seenAt = getWatermark(layoutId, angle)

  return () => {
    // The visits as they are now: Home may have recorded one since.
    const now = readHomeVisits(layoutId, angle)
    if (homeVisitor() !== visitor || now.clearedAt !== through) return
    writeLS(homeVisitsKey(layoutId, angle), JSON.stringify({ visits: now.visits, clearedAt } satisfies HomeVisits))
    // Home has fetched again since, from the cleared date: put the longer list back under
    // what that brought, and drop the answers still on their way, which would empty it again.
    if (listed) {
      const merged = mergeEvents(recentBenchmarks(layoutId, angle), listed)
      const from = fetchedSince.get(listed)
      if (from !== undefined) fetchedSince.set(merged, from)
      recent.set(slab, merged)
      const requests = recentRequests.get(slab)
      if (requests) requests.answered = requests.sent + 1
    }
    // Unless the catalog has marked the slab as seen in the meantime.
    if (watermark !== null && getWatermark(layoutId, angle) === seenAt) {
      bumpSlabGeneration(layoutId, angle)
      writeLS(watermarkKey(layoutId, angle), watermark)
      if (unseen && unseen.ids.length > 0) {
        // Home may have listed ones added after these were fetched, before the clear or since.
        const from = Date.parse(watermark)
        const sinceThen = recentBenchmarks(layoutId, angle).filter((e) => Date.parse(e.createdAt) > from)
        const before = mergeEvents(sinceThen, snapshotEvents(unseen))
        const merged = mergeEvents(snapshotEvents(snapshotFor(layoutId, angle)), before)
        cache.set(slab, {
          ids: merged.map((e) => e.sourceCatalogId),
          createdAt: merged.map((e) => e.createdAt),
        })
      } else {
        // Not loaded before the tap (Home does not load them), and what was fetched since came
        // from the later watermark: ask again.
        cache.delete(slab)
        void refreshBenchmarkNews([{ layoutId, angle }])
      }
    }
    emit()
  }
}
