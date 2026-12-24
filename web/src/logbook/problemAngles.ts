// The Logbook and Home show the climbs of the active board at the angle it is set to. An
// ascent row stores its board but not its angle; its problem has exactly one, so the angle is
// looked up by problem id: in this device's catalog cache, else on the server (a slab never
// opened here, or a problem since removed from the catalog, whose row is kept).
//
// A climb whose angle can't be found (offline, or the user's own problem) shows at every
// angle: better in one list too many than missing from both.

import { useEffect, useMemo, useSyncExternalStore } from 'react'
import { hasAngleChoice, type CatalogBoardDef } from '../board/boards'
import { getAngle } from '../board/boardStore'
import { getCatalogProblemsByIds } from '../catalog/catalogSync'
import { supabase } from '../supabase/client'
import type { Ascent } from './ascents'

/** Answers from the server, kept so they also hold offline. A problem's angle never changes. */
const STORAGE_KEY = 'problemAngles'
/** Ids per request: they travel in the URL. */
const BATCH = 100
const TIMEOUT_MS = 5000

/** Problem id → angle; null = looked for and not found (tried again on the next visit). */
let angles: ReadonlyMap<string, number | null> = new Map(Object.entries(readStored()))
const listeners = new Set<() => void>()

function readStored(): Record<string, number> {
  try {
    return JSON.parse(localStorage.getItem(STORAGE_KEY) ?? '{}') as Record<string, number>
  } catch {
    return {}
  }
}

function publish(found: Iterable<[string, number | null]>): void {
  angles = new Map([...angles, ...found])
  for (const l of listeners) l()
}

function subscribe(l: () => void): () => void {
  listeners.add(l)
  return () => listeners.delete(l)
}

async function fetchAngles(ids: string[]): Promise<[string, number][]> {
  if (!supabase) return []
  const client = supabase
  const batches: string[][] = []
  for (let i = 0; i < ids.length; i += BATCH) batches.push(ids.slice(i, i + BATCH))
  const pages = await Promise.all(
    batches.map(async (batch): Promise<[string, number][]> => {
      try {
        const { data } = await client
          .from('catalog_problems')
          .select('source_catalog_id, angle')
          .in('source_catalog_id', batch)
          .abortSignal(AbortSignal.timeout(TIMEOUT_MS))
        return (data ?? []).map((r) => [r.source_catalog_id as string, r.angle as number])
      } catch {
        return []
      }
    }),
  )
  return pages.flat()
}

/** Look up the angles not known yet: the cache first, then the server for the rest. */
export async function resolveAngles(ids: string[]): Promise<void> {
  const wanted = [...new Set(ids)].filter((id) => typeof angles.get(id) !== 'number')
  if (wanted.length === 0) return
  const cached = await getCatalogProblemsByIds(wanted).catch(() => new Map<string, never>())
  if (cached.size > 0) publish([...cached].map(([id, p]) => [id, p.angle]))

  const missing = wanted.filter((id) => !cached.has(id))
  if (missing.length === 0) return
  const fetched = new Map(await fetchAngles(missing))
  publish(missing.map((id) => [id, fetched.get(id) ?? null]))
  if (fetched.size > 0) {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify({ ...readStored(), ...Object.fromEntries(fetched) }))
    } catch {
      /* best-effort: asked again next time */
    }
  }
}

export interface AngleAscents {
  /** The climbs on the board at its current angle, plus those whose angle can't be found. */
  ascents: Ascent[]
  /** Climbs on the board at its other angle. */
  otherAngleCount: number
  /** False while some angles are still being looked up (their climbs are left out). */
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
    void resolveAngles(onBoard.map((a) => a.sourceCatalogId).filter((x): x is string => x !== null))
  }, [byAngle, onBoard])

  return useMemo(() => {
    if (!byAngle) return { ascents: onBoard, otherAngleCount: 0, ready: true }
    let otherAngleCount = 0
    let ready = true
    const ascents = onBoard.filter((a) => {
      const own = a.sourceCatalogId === null ? null : known.get(a.sourceCatalogId)
      if (own === undefined) ready = false
      else if (own !== null && own !== angle) otherAngleCount++
      return own === null || own === angle
    })
    return { ascents, otherAngleCount, ready }
  }, [byAngle, onBoard, known, angle])
}
