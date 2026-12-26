// Download-and-cache the MoonBoard catalog for the PWA, one board+angle "slab" at a
// time. Mirrors the iOS CatalogSyncManager: lazy per board (call syncSlab when a board is
// selected), high-water-mark deltas (pull what changed since, apply `deleted` tombstones),
// cached locally so browsing is fast and offline after the first sync. Cache = IndexedDB
// (the ~thousands of problems per slab are too big for localStorage); the per-slab cursor
// = localStorage.

import { supabase } from '../supabase/client'
import type { HoldType } from '../types'

export interface CatalogHold {
  c: number
  r: number
  t: HoldType
}

export interface CatalogProblem {
  source_catalog_id: string
  layout_id: number
  angle: number
  name: string
  grade: string
  /** Setter's suggested grade, when it differs from the consensus `grade`. */
  user_grade: string | null
  setter: string
  stars: number
  repeats: number
  is_benchmark: boolean
  /** Ascent method label (e.g. "Footless"), or null when unmarked. */
  method: string | null
  holds: CatalogHold[]
  /** When the server last changed the row, for telling two copies apart. */
  updated_at?: string
}

/** The full row as it arrives from Supabase (superset of what the UI needs). */
interface CatalogRow extends CatalogProblem {
  updated_at: string
  deleted: boolean
}

const DB_NAME = 'moonboard-catalog'
const STORE = 'problems'
const DB_VERSION = 1
const EPOCH = '1970-01-01T00:00:00+00:00'
// PostgREST caps a response at ~1000 rows, so a slab larger than that (the full
// boards run to ~20k) must be pulled page-by-page. We terminate on an EMPTY page and
// advance by the rows actually returned (not by a fixed PAGE_SIZE stride), so even a
// server whose cap is BELOW PAGE_SIZE still syncs the whole slab instead of stopping
// after one short page — the original single-page truncation bug.
const PAGE_SIZE = 1000
// A single page can fail transiently (flaky mobile radio, a 5xx, a timeout) in the middle
// of a 20k-row slab. Retry the page a couple of times before giving up on the whole pull —
// without this, one blip discards every page fetched so far and the user starts over.
const PAGE_RETRIES = 2
const RETRY_BASE_MS = 250
// A row's `updated_at` is when its write began, and it shows only once that write is done. With
// two writers at once, rows can turn up with a time before one we have already seen. No write
// to the catalog takes this long, so what is this much older than the start of a pull is
// complete in it. Goes by the device's clock: one that is minutes fast shortens the look back.
const LOOK_BACK_MS = 5 * 60 * 1000

/** The newest `updated_at` that is cached. */
function cursorKey(layoutId: number, angle: number): string {
  return `catalogCursor.${layoutId}_${angle}`
}

/** The time up to which no row is missing, at or before the cursor: where a pull starts. */
function completeKey(layoutId: number, angle: number): string {
  return `catalogComplete.${layoutId}_${angle}`
}

/** LOOK_BACK_MS before `ms`, written like the server's times so the two compare as text. */
function lookBackFrom(ms: number): string {
  return new Date(ms - LOOK_BACK_MS).toISOString().replace('Z', '+00:00')
}

/** Where a pull starts. A cursor from before `completeKey` existed is looked back from once. */
function pullStart(layoutId: number, angle: number, cursor: string): string {
  if (cursor === EPOCH) return EPOCH
  const complete = localStorage.getItem(completeKey(layoutId, angle))
  // Past the cursor only when an older version of the app, which knows just that, set it back.
  if (complete !== null) return complete < cursor ? complete : cursor
  const at = Date.parse(cursor)
  return Number.isNaN(at) ? EPOCH : lookBackFrom(at)
}

function delay(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms))
}

/** Human-readable text for a thrown/PostgREST error, for the Settings rebuild UI. */
function errorMessage(err: unknown): string {
  if (err instanceof Error) return err.message
  if (typeof err === 'object' && err !== null && 'message' in err) {
    return String((err as { message: unknown }).message)
  }
  return String(err)
}

function openDB(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, DB_VERSION)
    req.onupgradeneeded = () => {
      const db = req.result
      if (!db.objectStoreNames.contains(STORE)) {
        const store = db.createObjectStore(STORE, { keyPath: 'source_catalog_id' })
        store.createIndex('slab', ['layout_id', 'angle'])
      }
    }
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  })
}

/** Result of a slab sync: the cached problems plus whether the network pull succeeded. */
export interface SyncResult {
  problems: CatalogProblem[]
  /** True when the delta pull completed (including a valid empty/unconfigured result);
   *  false when it failed (offline, 5xx, CORS, timeout) and the slab is served stale. */
  synced: boolean
  /** True when it stopped because a full pull of the slab started meanwhile, which has the
   *  say from there: this result is no news about the connection. */
  superseded?: boolean
  /** Why the pull failed, when `synced` is false. Surfaced by the Settings rebuild so a
   *  repeatable failure (quota, CORS, 5xx) is diagnosable instead of a silent short slab. */
  error?: string
}

/**
 * Page the full catalog delta for one slab (rows with `updated_at >= cursor`) from
 * Supabase. Exported so the pagination can be unit-tested without IndexedDB.
 *
 * Two correctness properties the naive single-`.select()` lacked:
 * - Terminates on an EMPTY page and goes on after the last row actually returned, so a
 *   `max-rows` cap below PAGE_SIZE can't be misread as the last page (silent truncation).
 * - Uses `>= cursor`, not `>`: a strict `>` permanently skips a row whose `updated_at`
 *   exactly equals the stored cursor — realistic because a batch upsert stamps every row
 *   in the transaction with the same `updated_at`, so a client that syncs mid-import and
 *   parks its cursor on that value would never see the rest of that batch. Re-pulling the
 *   boundary rows is a no-op on apply (`store.put` is keyed by PK, idempotent).
 * Ordered by (updated_at, source_catalog_id), and each page starts after the last row of the
 * page before, not at an offset. A row that is written during the pull moves to the end of
 * that order; with offsets the rows behind it would move up, and as many would be skipped.
 */
export async function fetchCatalogDeltas(
  client: NonNullable<typeof supabase>,
  layoutId: number,
  angle: number,
  cursor: string,
): Promise<CatalogRow[]> {
  const rows: CatalogRow[] = []
  await eachCatalogDeltaPage(client, layoutId, angle, cursor, (page) => {
    rows.push(...page)
  })
  return rows
}

/**
 * The streaming form of {@link fetchCatalogDeltas}: hand each non-empty page to `onPage`
 * as it arrives instead of accumulating the whole slab in memory. `syncSlab` uses this to
 * write page-by-page, which matters on a 20k-row board: the rows already fetched are
 * durably cached (and the cursor advanced) even if a later page fails, so a repeatedly
 * interrupted pull converges instead of discarding everything on each attempt.
 *
 * A page that errors is retried PAGE_RETRIES times with a short backoff before the pull
 * gives up; `onPage` throwing (an IndexedDB write failure) aborts immediately — retrying
 * the network for a full disk would only spin.
 */
export async function eachCatalogDeltaPage(
  client: NonNullable<typeof supabase>,
  layoutId: number,
  angle: number,
  cursor: string,
  onPage: (page: CatalogRow[]) => void | Promise<void>,
): Promise<void> {
  let after: CatalogRow | null = null
  for (;;) {
    const page: CatalogRow[] = await fetchPage(client, layoutId, angle, cursor, after)
    if (page.length === 0) break
    await onPage(page)
    after = page[page.length - 1]
  }
}

/** A value inside an `or()` filter, where a bare comma, bracket or quote has a meaning. */
function quoted(value: string): string {
  return `"${value.replace(/[\\"]/g, '\\$&')}"`
}

/** The page that follows the row `after` (null = the first one), retried past transient failures. Throws the last error. */
async function fetchPage(
  client: NonNullable<typeof supabase>,
  layoutId: number,
  angle: number,
  cursor: string,
  after: CatalogRow | null,
): Promise<CatalogRow[]> {
  let lastError: unknown
  for (let attempt = 0; attempt <= PAGE_RETRIES; attempt++) {
    if (attempt > 0) await delay(RETRY_BASE_MS * attempt)
    let query = client
      .from('catalog_problems')
      .select('*')
      .eq('layout_id', layoutId)
      .eq('angle', angle)
      .gte('updated_at', after?.updated_at ?? cursor)
    if (after) {
      const at = quoted(after.updated_at)
      query = query.or(`updated_at.gt.${at},source_catalog_id.gt.${quoted(after.source_catalog_id)}`)
    }
    const { data, error } = await query
      .order('updated_at', { ascending: true })
      .order('source_catalog_id', { ascending: true })
      .limit(PAGE_SIZE)
    if (!error) return (data ?? []) as CatalogRow[]
    lastError = error
  }
  throw lastError
}

/** Merge one page into IndexedDB (tombstones delete, rest upsert); returns the page's
 *  newest `updated_at` so the caller can advance the high-water mark. */
async function applyPage(rows: CatalogRow[], mayBeOld = false): Promise<string> {
  const db = await openDB()
  try {
    const tx = db.transaction(STORE, 'readwrite')
    const store = tx.objectStore(STORE)
    let newest = EPOCH
    for (const row of rows) {
      if (row.updated_at > newest) newest = row.updated_at
      if (mayBeOld) {
        const held = await requestResult<CatalogRow | undefined>(store.get(row.source_catalog_id))
        if (held && held.updated_at > row.updated_at) continue
        // Not held although the slab is synced past it: a sync may have removed it since.
        if (!held && row.updated_at <= (localStorage.getItem(cursorKey(row.layout_id, row.angle)) ?? EPOCH)) continue
      }
      if (row.deleted) store.delete(row.source_catalog_id)
      else store.put(row)
    }
    await txDone(tx)
    return newest
  } finally {
    db.close()
  }
}

/** Per slab, how many times it was started over from its first row. A sync that was already
 *  running must not write its cursor any more: the full pull that follows, or the one after
 *  that if it fails partway, would go on from there and never fetch the rows before it. */
const restarts = new Map<string, number>()

function forgetCursor(layoutId: number, angle: number): void {
  const key = cursorKey(layoutId, angle)
  restarts.set(key, (restarts.get(key) ?? 0) + 1)
  localStorage.removeItem(key)
  localStorage.removeItem(completeKey(layoutId, angle))
}

/**
 * Pull catalog deltas for one board+angle slab from Supabase, merge them into IndexedDB,
 * and advance the high-water-mark cursor. Lazy per board — call it when a board is
 * selected. Best-effort: on an offline / transient failure it leaves the cursor untouched
 * and returns whatever is already cached (with `synced: false`), so the next call retries
 * and callers can flag the data as degraded. Problems are sorted by (grade, name).
 */
export async function syncSlab(layoutId: number, angle: number): Promise<SyncResult> {
  const key = cursorKey(layoutId, angle)
  const cursor = localStorage.getItem(key) ?? EPOCH
  const restartsBefore = restarts.get(key)
  const isSuperseded = () => restarts.get(key) !== restartsBefore
  const stopIfSuperseded = () => {
    if (isSuperseded()) throw new Error('The catalog was started over during the sync')
  }
  const start = pullStart(layoutId, angle, cursor)
  // The server's clock is at the cursor or past it, which helps a device whose clock is slow.
  const completeAtMost = lookBackFrom(Math.max(Date.now(), Date.parse(cursor) || 0))
  let synced = true
  let superseded = false
  let error: string | undefined
  try {
    // High-water-mark delta pull: rows changed since our cursor, oldest-first so the
    // cursor advances monotonically. When Supabase is unconfigured we degrade to "no
    // data" (the app still runs) rather than failing — same as the old anon REST path.
    if (supabase) {
      await eachCatalogDeltaPage(supabase, layoutId, angle, start, async (page) => {
        stopIfSuperseded()
        const newest = await applyPage(page)
        stopIfSuperseded()
        // Persist per page, not once at the end: pages arrive oldest-first, so every row
        // older than `newest` is already committed and a pull that dies on a later page
        // leaves a shorter — never a gappy — slab. Safe against equal `updated_at` values
        // because the next pull re-fetches the boundary with `>=` (idempotent `put`).
        if (newest > (localStorage.getItem(key) ?? EPOCH)) localStorage.setItem(key, newest)
        // Also per page, so a pull that breaks off is gone on with, not started again.
        const complete = newest < completeAtMost ? newest : completeAtMost
        if (complete > (localStorage.getItem(completeKey(layoutId, angle)) ?? start)) {
          localStorage.setItem(completeKey(layoutId, angle), complete)
        }
      })
      // The last, empty page never reaches the callback, so a restart during it shows only here.
      stopIfSuperseded()
    }
  } catch (err) {
    // Offline / transient — fall through to the cached slab; whatever pages landed stay
    // cached and so does the place they reached, so the next call resumes.
    synced = false
    superseded = isSuperseded()
    error = errorMessage(err)
  }
  return { problems: await readSlab(layoutId, angle), synced, superseded, error }
}

/**
 * Force a full re-pull of one slab: reset the high-water-mark cursor to EPOCH so the next
 * sync re-fetches the ENTIRE slab from scratch, repairing a cache that's missing rows — e.g.
 * one cached before a catalog re-import, or left short by the old single-page truncation bug.
 * Additive (re-`put`s every current row via the normal paged sync); rows deleted server-side
 * are still pruned by the usual `deleted`-tombstone delta. Backs the catalog pull-to-refresh.
 */
export async function resyncSlab(layoutId: number, angle: number): Promise<SyncResult> {
  forgetCursor(layoutId, angle)
  return syncSlab(layoutId, angle)
}

/** How many live problems the server has for a slab. Throws when it cannot be reached. */
async function countServerSlab(
  client: NonNullable<typeof supabase>,
  layoutId: number,
  angle: number,
): Promise<number> {
  const { count, error } = await client
    .from('catalog_problems')
    .select('source_catalog_id', { count: 'exact', head: true })
    .eq('layout_id', layoutId)
    .eq('angle', angle)
    .eq('deleted', false)
  if (error) throw error
  if (count === null) throw new Error('The server sent no problem count')
  return count
}

/**
 * Sync one slab and check it against the server's count, for a caller that must have all of
 * it. `syncSlab` alone cannot promise that: it pulls only from the cursor on, so rows the
 * browser evicted below it stay missing while `synced` is true. A short slab is pulled again
 * in full once; if it is short even then, or cannot be checked, `synced` is false.
 *
 * Fewer than the server has is short; more is not, since a row removed without a tombstone
 * stays cached until a rebuild.
 */
export async function syncWholeSlab(layoutId: number, angle: number): Promise<SyncResult> {
  let result = await syncSlab(layoutId, angle)
  if (!supabase || !result.synced) return result
  try {
    if (result.problems.length >= (await countServerSlab(supabase, layoutId, angle))) return result
    result = await resyncSlab(layoutId, angle)
    if (!result.synced) return result
    const expected = await countServerSlab(supabase, layoutId, angle)
    if (result.problems.length >= expected) return result
    return { ...result, synced: false, error: `Only ${result.problems.length} of ${expected} problems are cached` }
  } catch (err) {
    return { ...result, synced: false, error: errorMessage(err) }
  }
}

/**
 * Hard reset of one slab: drop every cached row AND its cursor, then re-download the slab
 * from scratch. The nuclear option behind Settings → Catalog data → Rebuild, for the case
 * pull-to-refresh can't fix — a cache that a browser storage eviction, an aborted first
 * sync, or a full origin quota left permanently short (the only previous cure was deleting
 * the browser/PWA and reinstalling).
 *
 * Deliberately destructive-then-refetch, in that order: it frees the origin's quota before
 * writing, and prunes rows an additive `resyncSlab` would keep (a problem deleted server
 * side while we were away, whose tombstone predates our cursor). The trade-off is that a
 * rebuild interrupted by a dead network leaves the slab shorter than it started — so the
 * UI confirms first, and the next sync refills it.
 */
export async function rebuildSlab(layoutId: number, angle: number): Promise<SyncResult> {
  await clearSlab(layoutId, angle)
  return syncSlab(layoutId, angle)
}

/** Delete one slab's cached rows and forget its cursor (leaves other boards alone). */
export async function clearSlab(layoutId: number, angle: number): Promise<void> {
  forgetCursor(layoutId, angle)
  const db = await openDB()
  try {
    const tx = db.transaction(STORE, 'readwrite')
    const store = tx.objectStore(STORE)
    const keys = await requestResult<IDBValidKey[]>(
      store.index('slab').getAllKeys(IDBKeyRange.only([layoutId, angle])),
    )
    for (const id of keys) store.delete(id)
    await txDone(tx)
  } finally {
    db.close()
  }
}

/** How many problems are cached for a slab — what the catalog can show offline. Backs the
 *  per-board counts in Settings, so "only 150 problems" is visible instead of guessed. */
export async function countSlab(layoutId: number, angle: number): Promise<number> {
  const db = await openDB()
  try {
    const tx = db.transaction(STORE, 'readonly')
    const index = tx.objectStore(STORE).index('slab')
    return await requestResult<number>(index.count(IDBKeyRange.only([layoutId, angle])))
  } finally {
    db.close()
  }
}

/**
 * Look up cached catalog problems by their stable ids (primary key), returning a map
 * keyed by `source_catalog_id`. Used to enrich logbook rows with setter/benchmark/holds
 * — an offline, board-agnostic lookup. Missing ids (user problems, uncached entries)
 * are simply absent from the map, so callers fall back gracefully.
 */
export async function getCatalogProblemsByIds(
  ids: string[],
): Promise<Map<string, CatalogProblem>> {
  const result = new Map<string, CatalogProblem>()
  const unique = [...new Set(ids)]
  if (unique.length === 0) return result
  const db = await openDB()
  const tx = db.transaction(STORE, 'readonly')
  const store = tx.objectStore(STORE)
  const found = await Promise.all(unique.map((id) => requestResult<CatalogProblem | undefined>(store.get(id))))
  db.close()
  for (const problem of found) {
    if (problem) result.set(problem.source_catalog_id, problem)
  }
  return result
}

/** Ids per request in `pullCatalogProblems`, to keep the URL short. */
const PULL_IDS = 100

/**
 * Fetch these problems as they are on the server now, without the retired ones: a few rows by
 * id, for a caller that has no use for the rest of the slab. Null when the server cannot be
 * reached. The cache is brought up to date with them where it holds the slab. A slab that was
 * never synced (no cursor) stays empty: whoever reads one takes any row for the whole board.
 */
export async function pullCatalogProblems(ids: string[]): Promise<Map<string, CatalogProblem> | null> {
  const found = new Map<string, CatalogProblem>()
  if (!supabase) return found
  const unique = [...new Set(ids)]
  for (let from = 0; from < unique.length; from += PULL_IDS) {
    const { data, error } = await supabase
      .from('catalog_problems')
      .select('*')
      .in('source_catalog_id', unique.slice(from, from + PULL_IDS))
    if (error) return null
    const rows = (data ?? []) as CatalogRow[]
    for (const row of rows) if (!row.deleted) found.set(row.source_catalog_id, row)
    const held = rows.filter((r) => localStorage.getItem(cursorKey(r.layout_id, r.angle)) !== null)
    // A sync that overlapped this may have written a newer copy or removed it, and does not come
    // back to it: its cursor is past it.
    // Best-effort: with the storage full the caller still gets its rows.
    if (held.length > 0) await applyPage(held, true).catch(() => {})
  }
  return found
}

/** Read a slab's cached problems from IndexedDB (used offline and after a sync). */
export async function readSlab(layoutId: number, angle: number): Promise<CatalogProblem[]> {
  const db = await openDB()
  const tx = db.transaction(STORE, 'readonly')
  const index = tx.objectStore(STORE).index('slab')
  const problems = await requestResult<CatalogProblem[]>(index.getAll(IDBKeyRange.only([layoutId, angle])))
  db.close()
  return problems.sort((a, b) =>
    a.grade === b.grade ? a.name.localeCompare(b.name) : a.grade.localeCompare(b.grade),
  )
}

/** A slab's cached benchmarks, in no particular order: Home reads them at every visit, and
 *  sorting a whole slab (`readSlab`) is the slow part on a big board. */
export async function readSlabBenchmarks(layoutId: number, angle: number): Promise<CatalogProblem[]> {
  const db = await openDB()
  try {
    const index = db.transaction(STORE, 'readonly').objectStore(STORE).index('slab')
    const problems = await requestResult<CatalogProblem[]>(index.getAll(IDBKeyRange.only([layoutId, angle])))
    return problems.filter((p) => p.is_benchmark)
  } finally {
    db.close()
  }
}

function txDone(tx: IDBTransaction): Promise<void> {
  return new Promise((resolve, reject) => {
    tx.oncomplete = () => resolve()
    tx.onerror = () => reject(tx.error)
    tx.onabort = () => reject(tx.error)
  })
}

function requestResult<T>(req: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  })
}
