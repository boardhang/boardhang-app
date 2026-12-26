// How many new benchmarks Home last showed for a board at an angle, kept on this device. Only
// a hint for the skeleton, so that the card it stands in for has the same height: the list
// itself is known only once the logbook and the server have answered.

import { safeGetItem, safeSetItem } from '@/lib/pwa'

const key = (layoutId: number, angle: number) => `home.newBenchmarksShown_${layoutId}_${angle}`

/** 0 when nothing is remembered. */
export function loadNewBenchmarksShown(layoutId: number, angle: number): number {
  const count = Number(safeGetItem(key(layoutId, angle)))
  return Number.isInteger(count) && count > 0 ? count : 0
}

export function saveNewBenchmarksShown(layoutId: number, angle: number, count: number): void {
  safeSetItem(key(layoutId, angle), String(count))
}
