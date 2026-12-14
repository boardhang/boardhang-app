// Pure helpers for the "Find a gym" page: text search and distance sorting over the gym
// list. No React, no map.

import type { Gym } from './gymsStore'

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
