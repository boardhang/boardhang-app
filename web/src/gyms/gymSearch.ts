// Pure helpers for the "Find a gym" page: text search and distance sorting over the gym
// list. No React, no map.

import { gymBoards, gymLayoutIds, type Gym } from './gymsStore'

export interface LatLng {
  lat: number
  lng: number
}

/** Lower case with accents removed, so "umea" finds "Umeå". */
export function fold(text: string): string {
  return text
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '')
    .replace(/ø/gi, 'o')
    .replace(/æ/gi, 'ae')
    .replace(/ß/g, 'ss')
    .toLowerCase()
}

/** Gyms whose name, city or country contains every word of the query. An empty query
 *  matches everything. */
export function searchGyms(gyms: Gym[], query: string): Gym[] {
  const words = fold(query).split(/\s+/).filter(Boolean)
  if (words.length === 0) return gyms
  return gyms.filter((gym) => {
    const haystack = fold(`${gym.name} ${gym.city} ${gym.country}`)
    return words.every((word) => haystack.includes(word))
  })
}

/** The filters above the map. Empty `layoutIds` means any board. */
export interface GymFilters {
  /** Only gyms known to have one of these boards, reported or confirmed. */
  layoutIds: number[]
}

export const NO_FILTERS: GymFilters = { layoutIds: [] }

export function hasFilters(filters: GymFilters): boolean {
  return filters.layoutIds.length > 0
}

/** Gyms that pass the filter when it is on: those that list one of the boards, as any of
 *  their boards, reported or confirmed. A gym with no board has none to match. */
export function filterGyms(gyms: Gym[], filters: GymFilters): Gym[] {
  if (!hasFilters(filters)) return gyms
  return gyms.filter((gym) => gymBoards(gym).some((board) => filters.layoutIds.includes(board.layoutId)))
}

/** The boards at least one gym is known to have, with how many gyms, most gyms first.
 *  A gym counts once under each board type it has, also when it has the type at two
 *  angles. A board nobody has is not offered as a filter. */
export function boardsPresent(gyms: Gym[]): { layoutId: number; name: string; count: number }[] {
  const boards = new Map<number, { layoutId: number; name: string; count: number }>()
  for (const gym of gyms) {
    for (const layoutId of gymLayoutIds(gym)) {
      const name = gymBoards(gym).find((board) => board.layoutId === layoutId)?.boardName ?? ''
      const entry = boards.get(layoutId) ?? { layoutId, name, count: 0 }
      entry.count += 1
      boards.set(layoutId, entry)
    }
  }
  return [...boards.values()].sort((a, b) => b.count - a.count || a.name.localeCompare(b.name))
}

const EARTH_RADIUS_KM = 6371

/** Great-circle distance in kilometres. */
export function distanceKm(a: LatLng, b: LatLng): number {
  const rad = Math.PI / 180
  const dLat = (b.lat - a.lat) * rad
  const dLng = (b.lng - a.lng) * rad
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.sin(dLng / 2) ** 2
  return 2 * EARTH_RADIUS_KM * Math.asin(Math.min(1, Math.sqrt(h)))
}

/** The gyms sorted nearest first from a point, cut to `limit` when one is given. */
export function nearestGyms(gyms: Gym[], from: LatLng, limit?: number): Gym[] {
  const sorted = gyms
    .map((gym) => ({ gym, km: distanceKm(from, gym) }))
    .sort((a, b) => a.km - b.km || a.gym.id.localeCompare(b.gym.id))
    .map((entry) => entry.gym)
  return limit === undefined ? sorted : sorted.slice(0, limit)
}

/** A distance as the cards show it: "850 m", "4.2 km", "310 km". */
export function formatDistance(km: number): string {
  if (km < 1) return `${Math.max(10, Math.round((km * 1000) / 10) * 10)} m`
  if (km < 10) return `${km.toFixed(1)} km`
  return `${Math.round(km)} km`
}

/** The south-west and north-east corners of the box around some points. */
export function boundsOf(points: LatLng[]): [LatLng, LatLng] | null {
  if (points.length === 0) return null
  const lats = points.map((p) => p.lat)
  const lngs = points.map((p) => p.lng)
  return [
    { lat: Math.min(...lats), lng: Math.min(...lngs) },
    { lat: Math.max(...lats), lng: Math.max(...lngs) },
  ]
}

/** The part of the world the map shows. `west` can be past -180 and `east` past 180 when
 *  the view crosses the date line. */
export interface MapArea {
  center: LatLng
  west: number
  south: number
  east: number
  north: number
}

/** Is this point inside the area? Longitudes are compared around the globe. */
export function areaHolds(area: MapArea, at: LatLng): boolean {
  if (at.lat < area.south || at.lat > area.north) return false
  const width = area.east - area.west
  if (width >= 360) return true
  return (((at.lng - area.west) % 360) + 360) % 360 <= width
}
