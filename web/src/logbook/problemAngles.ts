// The Logbook and Home show the climbs of the active board at the angle it is set to. An
// ascent row stores its board but not its angle; its problem has exactly one, so the angle is
// looked up by problem id: in this device's catalog cache, else on the server (a slab never
// opened here, or a problem since removed from the catalog, whose row is kept).
//
// A climb whose angle can't be found (offline, or the user's own problem) shows at every
// angle: better in one list too many than missing from both.

import { useEffect, useMemo, useState, useSyncExternalStore } from 'react'
import { hasAngleChoice, type CatalogBoardDef } from '../board/boards'
import { getAngle } from '../board/boardStore'
import { getCatalogProblemsByIds } from '../catalog/catalogSync'
import { supabase } from '../supabase/client'
import type { Ascent } from './ascents'

/** Answers from the server, kept so they also hold offline. A problem's angle never changes. */
const STORAGE_KEY = 'problemAngles'
/** Ids per request: they travel in the URL. */
const BATCH = 100
/** Longest wait for the device's database, and then for the server: the screens show no climbs
 *  until the lookup is done, so neither may keep it open. */
const TIMEOUT_MS = 5000
/** Wait before asking again after a failed request. */
const RETRY_MS = 15_000

/** Problem id → angle; null = looked for and not found (tried again on the next visit, or
 *  sooner if the request failed). */
let angles: ReadonlyMap<string, number | null> = new Map(Object.entries(readStored()))
const listeners = new Set<() => void>()

function readStored(): Record<string, number> {
  try {
    return JSON.parse(localStorage.getItem(STORAGE_KEY) ?? '{}') as Record<string, number>
  } catch {
    return {}
  }
}

/** Add answers. "Not found" never replaces an angle: lookups overlap (Home and the Logbook
 *  ask for the same climbs), and one may fail after another has found it. */
function publish(found: Iterable<[string, number | null]>): void {
  const next = new Map(angles)
  for (const [id, angle] of found) {
    if (angle !== null || typeof next.get(id) !== 'number') next.set(id, angle)
  }
  angles = next
  for (const l of listeners) l()
}

function subscribe(l: () => void): () => void {
  listeners.add(l)
  return () => listeners.delete(l)
}

/** `work`, or a rejection once it has taken too long. */
async function inTime<T>(work: PromiseLike<T>): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined
  const tooLong = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error('timed out')), TIMEOUT_MS)
  })
  try {
    return await Promise.race([work, tooLong])
  } finally {
    clearTimeout(timer)
  }
}

/** The server's answers; `failed` when any of the requests got none. */
async function fetchAngles(ids: string[]): Promise<{ found: [string, number][]; failed: boolean }> {
  if (!supabase) return { found: [], failed: false }
  const client = supabase
  const batches: string[][] = []
  for (let i = 0; i < ids.length; i += BATCH) batches.push(ids.slice(i, i + BATCH))
  let failed = false
  const pages = await Promise.all(
    batches.map(async (batch): Promise<[string, number][]> => {
      try {
        // The abort ends the request itself, but not the token refresh supabase-js may do
        // before it, which can take 30 s on a bad connection.
        const { data, error } = await inTime(
          client
            .from('catalog_problems')
            .select('source_catalog_id, angle')
            .in('source_catalog_id', batch)
            .abortSignal(AbortSignal.timeout(TIMEOUT_MS)),
        )
        if (error) failed = true
        return (data ?? []).map((r) => [r.source_catalog_id as string, r.angle as number])
      } catch {
        failed = true
        return []
      }
    }),
  )
  return { found: pages.flat(), failed }
}

/** The problems this device has cached; none if its database fails or doesn't answer in time. */
async function readCached(ids: string[]): Promise<Map<string, { angle: number }>> {
  try {
    return await inTime(getCatalogProblemsByIds(ids))
  } catch {
    return new Map()
  }
}

/** Look up the angles not known yet: the cache first, then the server for the rest. False when
 *  a request failed, so asking again may find more. */
export async function resolveAngles(ids: string[]): Promise<boolean> {
  const wanted = [...new Set(ids)].filter((id) => typeof angles.get(id) !== 'number')
  if (wanted.length === 0) return true
  const cached = await readCached(wanted)
  if (cached.size > 0) publish([...cached].map(([id, p]) => [id, p.angle]))

  const missing = wanted.filter((id) => !cached.has(id))
  if (missing.length === 0) return true
  const { found, failed } = await fetchAngles(missing)
  const fetched = new Map(found)
  publish(missing.map((id) => [id, fetched.get(id) ?? null]))
  if (fetched.size > 0) {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify({ ...readStored(), ...Object.fromEntries(fetched) }))
    } catch {
      /* best-effort: asked again next time */
    }
  }
  return !failed
}

export interface AngleAscents {
  /** The climbs on the board at its current angle, plus those whose angle can't be found. */
  ascents: Ascent[]
  /** The climbs on the board at its other angle. */
  otherAngle: Ascent[]
  /** False until the board's first lookup is done, and again when a load brings several new
   *  problems (an import): `ascents` is then missing climbs, so show none of it. One newly
   *  logged problem doesn't turn a filled list back to loading. */
  ready: boolean
}

/** The ascents on `board` at the angle it is set to. */
export function useAngleAscents(all: Ascent[], board: CatalogBoardDef): AngleAscents {
  const known = useSyncExternalStore(subscribe, () => angles)
  const byAngle = hasAngleChoice(board)
  const angle = getAngle(board)
  const onBoard = useMemo(
    () => all.filter((a) => a.boardLayoutId === board.layoutId),
    [all, board.layoutId],
  )

  useEffect(() => {
    if (!byAngle) return
    const ids = onBoard.map((a) => a.sourceCatalogId).filter((x): x is string => x !== null)
    let state: 'asking' | 'failed' | 'done' = 'failed'
    let stopped = false
    let timer: ReturnType<typeof setTimeout> | undefined
    const ask = async () => {
      if (state !== 'failed') return
      state = 'asking'
      clearTimeout(timer)
      const answered = await resolveAngles(ids)
      state = answered ? 'done' : 'failed'
      if (!answered && !stopped) timer = setTimeout(() => void ask(), RETRY_MS)
    }
    const onOnline = () => void ask()
    void ask()
    window.addEventListener('online', onOnline)
    return () => {
      stopped = true
      clearTimeout(timer)
      window.removeEventListener('online', onOnline)
    }
  }, [byAngle, onBoard])

  const split = useMemo(() => {
    if (!byAngle) return { ascents: onBoard, otherAngle: [], unknown: 0 }
    const otherAngle: Ascent[] = []
    const unknown = new Set<string | null>()
    const ascents = onBoard.filter((a) => {
      const own = a.sourceCatalogId === null ? null : known.get(a.sourceCatalogId)
      if (own === undefined) unknown.add(a.sourceCatalogId)
      else if (own !== null && own !== angle) otherAngle.push(a)
      return own === null || own === angle
    })
    return { ascents, otherAngle, unknown: unknown.size }
  }, [byAngle, onBoard, known, angle])

  // The board whose first lookup is done. An empty logbook (not loaded yet, or signed out)
  // has had none.
  const [settledBoard, setSettledBoard] = useState<number | null>(null)
  const settled = onBoard.length === 0 ? null : split.unknown === 0 ? board.layoutId : settledBoard
  if (settled !== settledBoard) setSettledBoard(settled)

  return {
    ascents: split.ascents,
    otherAngle: split.otherAngle,
    ready: split.unknown === 0 || (split.unknown === 1 && settled === board.layoutId && split.ascents.length > 0),
  }
}
