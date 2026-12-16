// The "Find a gym" route's URL search-param schema (`/boards/find`). Mirrors
// logbookSearch.ts: the strip middleware on the route removes every param at its default.
//
//   ?gym={id}             the gym whose sheet is open. Held in the URL so Back closes the
//                         sheet and a link from the content site can open one.
//   ?ll={lat},{lng}&z={n} the view to start on, for a link to a city or a country.
//
// A link with `?gym` centres on that gym and ignores `?ll`.

import type { LatLng } from './gymSearch'

export interface FindGymSearch {
  /** The open gym's id; `''`/absent = no sheet. */
  gym?: string
  /** `"{lat},{lng}"`; `''`/absent = the default view. */
  ll?: string
  /** Zoom for `ll`; `0`/absent = the default. */
  z?: number
}

export const FIND_GYM_SEARCH_DEFAULTS: Required<FindGymSearch> = {
  gym: '',
  ll: '',
  z: 0,
}

const MAX_ZOOM = 18

/** Coerce a raw parsed search object into the typed schema: the route's `validateSearch`. */
export function validateFindGymSearch(raw: Record<string, unknown>): FindGymSearch {
  const z = typeof raw.z === 'number' ? raw.z : Number(raw.z)
  return {
    gym: typeof raw.gym === 'string' ? raw.gym : '',
    ll: typeof raw.ll === 'string' && parseLatLng(raw.ll) !== null ? raw.ll : '',
    z: Number.isFinite(z) && z > 0 ? Math.min(MAX_ZOOM, z) : 0,
  }
}

/** `"59.33,18.06"` as a point, or null when it is not one. */
export function parseLatLng(text: string): LatLng | null {
  const parts = text.split(',')
  if (parts.length !== 2) return null
  const [lat, lng] = parts.map((part) => Number(part.trim()))
  if (!Number.isFinite(lat) || !Number.isFinite(lng)) return null
  if (parts.some((part) => part.trim() === '')) return null
  if (Math.abs(lat) > 90 || Math.abs(lng) > 180) return null
  return { lat, lng }
}
