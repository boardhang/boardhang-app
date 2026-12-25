// Navigation targets for a board's catalog. `catalogNavTarget` rebuilds the last-active
// catalog from the board's persisted angle and cold-launch filters; every place that opens a
// board's catalog (Home, the boards drawer, the nav Search button, a session landing) goes
// through it, so they all reproduce it identically. `newBenchmarksSearch` is the search for the new-benchmarks view
// that Home's "New benchmarks" section and the catalog banner open.

import { boardByLayoutId, defaultAngle, type CatalogBoardDef } from '../board/boards'
import { getAngle } from '../board/boardStore'
import { loadSeed } from './filterSeed'
import { CATALOG_SEARCH_DEFAULTS, filtersToSearch } from './catalogSearch'
import { getWatermark } from './benchmarkNewsStore'
import { DEFAULT_FILTERS } from './filters'

export { boardByLayoutId }

const CATALOG_PATH = /^\/board\/(\d+)\/catalog\/?$/

/** The layout id of the catalog a pathname points at, or null for any other route. */
export function catalogLayoutId(pathname: string): number | null {
  const match = CATALOG_PATH.exec(pathname)
  return match ? Number(match[1]) : null
}

/** A `navigate`/`redirect` target for a board's catalog. Default params are left
 *  in — the route's strip middleware removes them, keeping the URL clean. */
export function catalogNavTarget(board: CatalogBoardDef) {
  const angle = getAngle(board)
  return {
    to: '/board/$layoutId/catalog' as const,
    params: { layoutId: String(board.layoutId) },
    search: {
      ...CATALOG_SEARCH_DEFAULTS,
      ...filtersToSearch(loadSeed(board.layoutId, angle)),
      angle: angle === defaultAngle(board) ? 0 : angle,
    },
  }
}

/** The search for a slab's new-benchmarks view: the other filters reset, no problem open,
 *  and `newSince` = `since`. The catalog banner leaves `since` out and gets the slab's
 *  watermark as it stands: build that one BEFORE `markSeen` advances the watermark, or the
 *  view comes up empty. Home's section passes where its list starts, and its view leaves out
 *  the sent ones as the section does. */
export function newBenchmarksSearch(layoutId: number, angle: number, since?: string) {
  return {
    ...filtersToSearch(DEFAULT_FILTERS),
    problem: '',
    newSince: since ?? getWatermark(layoutId, angle) ?? new Date().toISOString(),
    newUnsent: since === undefined ? 0 : 1,
  }
}
