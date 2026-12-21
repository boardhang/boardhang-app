// The gym directory's data layer: look-ups by country, city and gym, and the links the
// pages share. Pure functions over the gym list, which `getDirectory()` reads from the `gyms`
// table through lib/gyms-source.ts (docs/gym-directory.md). Addresses come from the frozen
// slugs on each record, never from the display names, so a rename or a corrected city does
// not move a page.

import { cache } from 'react'
import { fetchGyms } from './gyms-source'
import { APP_MAP_LIVE } from './gym-indexing'
import type { ShownPhoto } from './gym-photos'
import { APP_URL, CONTACT_EMAIL } from './urls'

/** `reported`: a climber said which board the gym has and the owner has not checked it.
 *  It reads like a confirmed gym everywhere except in search engines (gym-indexing.ts). */
export type GymState = 'unconfirmed' | 'reported' | 'confirmed' | 'closed'

/** One board of a gym, at one angle. A wall that tilts is one entry per angle. */
export interface GymBoard {
  layoutId: number
  angle: number
  boardName: string
  /** The hold sets on the board, as their ids, sorted. Null when nobody has said. */
  holdSets: number[] | null
  /** Whose word the board is: a climber's report, or confirmed by us. */
  state: 'reported' | 'confirmed'
  /** The names of `holdSets`, in the same order. */
  holdSetNames: string[] | null
}

export interface Gym {
  id: string
  slug: string
  countrySlug: string
  citySlug: string
  name: string
  country: string
  city: string
  lat: number
  lng: number
  address: string | null
  website: string | null
  /** The gym's Instagram account, the bare handle. Pages link it only through
   *  `instagramUrl`. */
  instagram: string | null
  /** Whether the board has LED lights, as the public list had it. Not checked by us. */
  led: boolean | null
  state: GymState
  /** The boards the site holds for the gym, in the list's order; empty when none is known.
   *  Pages read them through `shownBoards`. */
  boards: GymBoard[]
  /** The gym's photos, in the order they are shown; empty when it has none. A closed gym
   *  keeps its photos and its page shows none. */
  photos: ShownPhoto[]
}

export interface City {
  slug: string
  name: string
  countrySlug: string
  country: string
  path: string
  /** Every gym filed under this address, closed ones included. */
  gyms: Gym[]
  /** The gyms that are not closed: what lists, counts and maps show. */
  listed: Gym[]
}

export interface Country {
  slug: string
  name: string
  path: string
  gyms: Gym[]
  listed: Gym[]
  cities: City[]
}

export interface GymDirectory {
  gyms: Gym[]
  listed: Gym[]
  countries: Country[]
  country(slug: string): Country | undefined
  city(countrySlug: string, citySlug: string): City | undefined
  gym(countrySlug: string, citySlug: string, slug: string): Gym | undefined
  gymPath(gym: Gym): string
}

const isListed = (g: Gym) => g.state !== 'closed'

/** The name most of the gyms carry. A corrected gym keeps its old slug, so the gyms under
 *  one slug can disagree; the listed majority names the page. */
function commonName(gyms: Gym[], pick: (g: Gym) => string): string {
  const pool = gyms.some(isListed) ? gyms.filter(isListed) : gyms
  const counts = new Map<string, number>()
  for (const g of pool) counts.set(pick(g), (counts.get(pick(g)) ?? 0) + 1)
  return [...counts.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))[0][0]
}

function groupBy(gyms: Gym[], key: (g: Gym) => string): Map<string, Gym[]> {
  const groups = new Map<string, Gym[]>()
  for (const g of gyms) {
    const list = groups.get(key(g))
    if (list) list.push(g)
    else groups.set(key(g), [g])
  }
  return groups
}

const byName = (a: { name: string }, b: { name: string }) => a.name.localeCompare(b.name, 'en')

/** The gym's page address, from its frozen slugs. */
export function gymPath(gym: Gym): string {
  return `/gyms/${gym.countrySlug}/${gym.citySlug}/${gym.slug}`
}

export function createDirectory(all: Gym[]): GymDirectory {
  const gyms = [...all].sort(byName)
  const countries: Country[] = [...groupBy(gyms, (g) => g.countrySlug).entries()]
    .map(([slug, inCountry]) => {
      const name = commonName(inCountry, (g) => g.country)
      const cities: City[] = [...groupBy(inCountry, (g) => g.citySlug).entries()]
        .map(([citySlug, inCity]) => ({
          slug: citySlug,
          name: commonName(inCity, (g) => g.city),
          countrySlug: slug,
          country: name,
          path: `/gyms/${slug}/${citySlug}`,
          gyms: inCity,
          listed: inCity.filter(isListed),
        }))
        .sort(byName)
      return { slug, name, path: `/gyms/${slug}`, gyms: inCountry, listed: inCountry.filter(isListed), cities }
    })
    .sort(byName)

  const country = (slug: string) => countries.find((c) => c.slug === slug)
  const city = (countrySlug: string, citySlug: string) =>
    country(countrySlug)?.cities.find((c) => c.slug === citySlug)
  return {
    gyms,
    listed: gyms.filter(isListed),
    countries,
    country,
    city,
    gym: (countrySlug, citySlug, slug) => city(countrySlug, citySlug)?.gyms.find((g) => g.slug === slug),
    gymPath,
  }
}

/** The directory over every gym in the table, read once per render: React's `cache()` shares
 *  one read between a page and its metadata, and the fetch beneath it is cached for a day
 *  (lib/gyms-source.ts). Throws when the read fails, so a page never renders from a bad one. */
export const getDirectory = cache(async (): Promise<GymDirectory> => createDirectory(await fetchGyms()))

/** Whether we can say which board the gym has: a climber reported it, or it is confirmed. */
export function boardKnown(gym: Gym): boolean {
  return gym.state === 'reported' || gym.state === 'confirmed'
}

/** The boards a page shows for the gym: none unless its board is known, and a confirmed
 *  gym's confirmed boards only. A confirmed gym's page is indexed, and a board a climber
 *  reported for it waits for the owner. The read of the table already leaves such a board
 *  out (lib/gyms-source.ts); this holds the same line on the page. */
export function shownBoards(gym: Gym): GymBoard[] {
  if (!boardKnown(gym)) return []
  return gym.state === 'confirmed' ? gym.boards.filter((board) => board.state === 'confirmed') : gym.boards
}

/** A board as one line: "MoonBoard 2024 · 25°". */
export function boardLine(board: GymBoard): string {
  return `${board.boardName} · ${board.angle}°`
}

/** How many board types the boards are. A wall that tilts is one type at two angles, so it
 *  is one MoonBoard to a visitor, listed as two entries. */
export function boardTypeCount(boards: GymBoard[]): number {
  return new Set(boards.map((board) => board.layoutId)).size
}

/** "a, b and c". */
export function inWords(items: string[]): string {
  if (items.length < 2) return items.join('')
  return `${items.slice(0, -1).join(', ')} and ${items[items.length - 1]}`
}

/** The boards as part of a sentence, each board type once with its angles:
 *  "a MoonBoard Masters 2017 set at 25° and a MoonBoard 2016 set at 40° and 25°". */
export function boardsInWords(boards: GymBoard[]): string {
  const angles = new Map<string, number[]>()
  for (const board of boards) angles.set(board.boardName, [...(angles.get(board.boardName) ?? []), board.angle])
  return inWords([...angles].map(([name, at]) => `a ${name} set at ${inWords(at.map((angle) => `${angle}°`))}`))
}

/** A board's hold sets as one line of text, or null when none is known. */
export function holdSetLine(board: GymBoard): string | null {
  if (!board.holdSetNames || board.holdSetNames.length === 0) return null
  return board.holdSetNames.join(', ')
}

export function plural(n: number, one: string, many: string): string {
  return `${n} ${n === 1 ? one : many}`
}

// ── "Tell us" ───────────────────────────────────────────────────────────────────────────

/** The link text: a lead on an unconfirmed gym, a correction on any other (a reported gym
 *  included: its board is shown, so what a visitor can add is that it is wrong). */
export function tellUsLabel(gym: Gym): string {
  return gym.state === 'unconfirmed' ? 'Been here? Tell us which board it has' : 'Something wrong? Tell us'
}

/** A mail draft to the contact address. The subject is the gym's id followed by its name,
 *  so a message can be matched to its row in the gyms table. */
export function tellUsHref(gym: Gym): string {
  const subject = `${gym.id} ${gym.name}`
  const head = `Gym: ${gym.name}, ${gym.city}, ${gym.country} (${gym.id})\n\n`
  const body =
    gym.state === 'closed'
      ? `${head}What is wrong (the gym is open, it has a MoonBoard again)?\n`
      : `${head}Which MoonBoard does it have (2016, Masters 2017, Masters 2019, 2024, Mini)?\n\n` +
        'What angle is it set at?\n\n' +
        'Anything else (board gone, gym closed, pin in the wrong place)?\n'
  return `mailto:${CONTACT_EMAIL}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body)}`
}

// ── Links into the app ──────────────────────────────────────────────────────────────────

const APP_MAP = `${APP_URL}/boards/find`

/** Every MoonBoard in the app's registry opens at 40° when a link names no angle.
 *  `web/src/gyms/gymData.test.ts` fails if that stops being true. */
export const DEFAULT_BOARD_ANGLE = 40

/** One of a gym's boards in the app, in the canonical form of docs/content-site.md:
 *  `angle` only when it is not the board's default. */
export function boardUrl(board: GymBoard): string {
  const query = board.angle === DEFAULT_BOARD_ANGLE ? '' : `?angle=${board.angle}`
  return `${APP_URL}/board/${board.layoutId}/catalog${query}`
}

// The shape of a gym's handle, as scripts/gym_lib.py's check and the table's have it:
// Instagram's characters in lower case, 1 to 30, no dot at either end. Without the `m` flag
// `$` is the end of the text, so a line break after the handle is refused too.
const INSTAGRAM_HANDLE = /^[a-z0-9_]([a-z0-9._]{0,28}[a-z0-9_])?$/

/** The gym's Instagram profile, or null when it has no handle or one of another shape, so
 *  a bad record can never become a link to somewhere else. */
export function instagramUrl(handle: string | null): string | null {
  if (typeof handle !== 'string' || !INSTAGRAM_HANDLE.test(handle)) return null
  return `https://www.instagram.com/${handle}/`
}

/** The app's map, plain. Null until the map page has shipped. */
export function appMapUrl(live: boolean = APP_MAP_LIVE): string | null {
  return live ? APP_MAP : null
}

/** The app's map with this gym's sheet open. Only a gym with a known board is on that map. */
export function appMapGymUrl(gym: Gym, live: boolean = APP_MAP_LIVE): string | null {
  if (!live || !boardKnown(gym)) return null
  return `${APP_MAP}?gym=${gym.id}`
}

/** The app's add-board flow with this gym chosen: how a climber tells us the board of a gym
 *  that has none listed. Null for any other gym, and until the app with that flow has shipped. */
export function appAddBoardUrl(gym: Gym, live: boolean = APP_MAP_LIVE): string | null {
  if (!live || gym.state !== 'unconfirmed') return null
  return `${APP_URL}/boards/add?gym=${gym.id}`
}

/** The app's map on the region these gyms cover: `?ll={lat},{lng}&z={zoom}`. The region is
 *  that of the gyms with a known board, the only ones on that map; null when there is none. */
export function appMapRegionUrl(gyms: Gym[], live: boolean = APP_MAP_LIVE): string | null {
  const onMap = gyms.filter(boardKnown)
  if (!live || onMap.length === 0) return null
  const { lat, lng, zoom } = regionView(onMap)
  return `${APP_MAP}?ll=${lat},${lng}&z=${zoom}`
}

const MAX_REGION_ZOOM = 12
const MIN_REGION_ZOOM = 1

/** The centre of the gyms' bounding box and a zoom that shows all of them on a phone. */
export function regionView(gyms: Gym[]): { lat: number; lng: number; zoom: number } {
  const lats = gyms.map((g) => g.lat)
  const lngs = gyms.map((g) => g.lng)
  const south = Math.min(...lats)
  const north = Math.max(...lats)
  const west = Math.min(...lngs)
  const east = Math.max(...lngs)
  const lat = (south + north) / 2
  // A 512 px world at zoom 0; fit the box into about 300 px, the narrow side of a phone.
  // Mercator stretches latitude by 1 / cos(lat), so the box's height is scaled to match.
  const stretch = 1 / Math.max(0.2, Math.cos((lat * Math.PI) / 180))
  const span = Math.max(east - west, (north - south) * stretch)
  const fit = span > 0 ? Math.log2((300 * 360) / (512 * span)) : MAX_REGION_ZOOM
  const zoom = Math.min(MAX_REGION_ZOOM, Math.max(MIN_REGION_ZOOM, fit))
  return { lat: round(lat, 4), lng: round((west + east) / 2, 4), zoom: round(zoom, 1) }
}

function round(value: number, places: number): number {
  const f = 10 ** places
  return Math.round(value * f) / f
}

/** Directions to the gym's pin in the two map apps people have. By position, not by name:
 *  the pin is what we have checked, and a name search can land on another gym. */
export function directionsUrls(gym: Gym): { google: string; apple: string } {
  const at = `${gym.lat},${gym.lng}`
  return {
    google: `https://www.google.com/maps/dir/?api=1&destination=${at}`,
    apple: `https://maps.apple.com/?daddr=${at}&dirflg=d`,
  }
}
