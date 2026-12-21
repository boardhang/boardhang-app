// The gym list, read from the `gyms` table (docs/gym-directory.md). One cached read feeds
// every page: each request goes into Next's Data Cache for a day under the `gyms` tag, so a
// build or a daily refresh fetches the table a handful of times, not once per page.
//
// A bad read throws and nothing falls back. A throw fails `next build`, and on a background
// refresh it makes Vercel keep the last good page; an empty list would turn every gym page
// into a 404 instead.
//
// The table is read with the service-role key, the only one that sees closed gyms (a closed
// gym keeps its page). `server-only` makes a client component that imports this module fail
// the build, so the key cannot reach a browser.

import 'server-only'
import boardTable from './boards.generated.json'
import { photoSrc, type ShownPhoto } from './gym-photos'
import type { Gym, GymBoard, GymState } from './gyms'

/** The fewest gyms a good read can hold: safely below the 682 the table held when the site
 *  first read it. The table refuses a delete (supabase/migrations/0020_gyms_identity.sql) and
 *  a gym is retired by closing it, so the count only grows; fewer means a broken read. */
export const MIN_GYMS = 600

/** The Data Cache tag of every gym read, for an on-demand refresh. */
export const GYMS_TAG = 'gyms'

/** A day, in seconds: how long one read serves the pages. */
const REVALIDATE = 86400

/** Hosted PostgREST answers at most this many rows, whatever the request asks for. */
const PAGE = 1000

/** A row of `public.gyms` as the REST API returns it, the columns the site reads. */
export interface GymRow {
  id: string
  slug: string
  country_slug: string
  city_slug: string
  name: string
  country: string
  city: string
  lat: number
  lng: number
  address: string | null
  website: string | null
  instagram: string | null
  led: boolean | null
  state: GymState
  boards: { layout_id: number; angle: number; hold_sets: number[] | null; state: 'reported' | 'confirmed' }[]
  /** The gym's rows of `public.gym_photos`, embedded in the request, in no set order. */
  gym_photos: { id: number; path: string; alt: string; credit: string | null; position: number }[]
}

const COLUMNS = [
  'id', 'slug', 'country_slug', 'city_slug', 'name', 'country', 'city', 'lat', 'lng',
  'address', 'website', 'instagram', 'led', 'state', 'boards',
] as const

/** The gym's photos, embedded in the same request (supabase/migrations/0021_gym_photos.sql).
 *  The table's checks keep a photo row sound, so a row is taken as it comes. PostgREST gives
 *  at most 1,000 embedded photos for one gym, far more than a page shows. */
const SELECT = `${COLUMNS.join(',')},gym_photos(id,path,alt,credit,position)`

/** The board table from scripts/publish_board_table.py, keyed by layout id: the board's name,
 *  the angles the app has a catalog at, and its hold sets by id. */
type BoardTable = Record<string, { name: string; angles: number[]; holdSets: Record<string, string> }>
const BOARDS = boardTable as BoardTable

const STATES: readonly string[] = ['unconfirmed', 'reported', 'confirmed', 'closed'] satisfies GymState[]

/** Every gym in the table, closed ones included, in id order. Throws when the environment
 *  lacks the table's address or key, when the table answers anything but OK, when the rows
 *  read differ from the total the table reports, and when fewer than `MIN_GYMS` gyms remain. */
export async function fetchGyms(): Promise<Gym[]> {
  const base = requireEnv('SUPABASE_URL').replace(/\/+$/, '')
  const key = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

  // Keyset paging on the primary key: the 1000-row clamp is silent, so an offset or a big
  // Range is not enough (docs/solutions/developer-experience/
  // paginate-supabase-rest-reads-past-the-1000-row-clamp.md). The first page asks for the
  // exact count, and the loop stops at it.
  const rows: GymRow[] = []
  let total: number | null = null
  while (total === null || rows.length < total) {
    const last = rows.length ? rows[rows.length - 1].id : null
    const params = new URLSearchParams({ select: SELECT, order: 'id.asc', limit: String(PAGE) })
    if (last !== null) params.set('id', `gt.${last}`)
    const headers: Record<string, string> = { apikey: key, Authorization: `Bearer ${key}`, Accept: 'application/json' }
    if (total === null) headers.Prefer = 'count=exact'

    const response = await fetch(`${base}/rest/v1/gyms?${params}`, {
      headers,
      next: { revalidate: REVALIDATE, tags: [GYMS_TAG] },
    })
    if (!response.ok) {
      const body = (await response.text().catch(() => '')).slice(0, 200)
      throw new Error(`gyms: the table answered ${response.status} ${response.statusText} ${body}`.trim())
    }
    if (total === null) {
      const tail = (response.headers.get('Content-Range') ?? '').split('/').pop() ?? ''
      if (!/^\d+$/.test(tail)) throw new Error('gyms: the table gave no exact count of its rows')
      total = Number(tail)
    }
    const page = (await response.json()) as GymRow[]
    if (page.length === 0) break
    rows.push(...page)
  }
  if (rows.length !== total) {
    throw new Error(`gyms: read ${rows.length} rows but the table counts ${total}`)
  }

  const gyms = rows.map((row) => gymFromRow(row, base))
  if (gyms.length < MIN_GYMS) {
    throw new Error(`gyms: only ${gyms.length} gyms, fewer than the ${MIN_GYMS} a good read holds`)
  }
  return gyms
}

function requireEnv(name: string): string {
  const value = process.env[name]
  if (!value) throw new Error(`gyms: ${name} is not set`)
  return value
}

/** A row as the site's `Gym`. Throws, like every other bad read, on a row the site cannot
 *  show: a state it does not know, or a board it would show whose layout or angle the board
 *  table lacks. The table's own checks refuse those, so one means lib/boards.generated.json
 *  is behind the database. Leaving the gym out would turn its page into a 404 on the next
 *  refresh; a throw keeps the last good pages and fails the next deploy, naming the gym.
 *  `base` is the project's address, which the photos' addresses are built on. */
function gymFromRow(row: GymRow, base: string): Gym {
  if (!STATES.includes(row.state)) {
    throw new Error(`gyms: ${row.id} has state ${JSON.stringify(row.state)}, which the site does not know`)
  }
  if (!Array.isArray(row.boards)) {
    throw new Error(`gyms: ${row.id} has boards that are not a list`)
  }
  // An answer without the embed is a broken read, not a gym with no photos.
  if (!Array.isArray(row.gym_photos)) {
    throw new Error(`gyms: ${row.id} came without its photos`)
  }
  const photos: ShownPhoto[] = [...row.gym_photos]
    .sort((a, b) => a.position - b.position || a.id - b.id)
    .map((photo) => ({ src: photoSrc(base, photo.path), alt: photo.alt, credit: photo.credit }))
  const boards: GymBoard[] = []
  for (const entry of row.boards) {
    // A confirmed gym's page is indexed, so it shows the confirmed boards only: a board a
    // climber reported for it waits for the owner, and is not looked up at all.
    if (row.state === 'confirmed' && entry.state !== 'confirmed') continue
    const board = Object.hasOwn(BOARDS, String(entry.layout_id)) ? BOARDS[String(entry.layout_id)] : undefined
    if (!board || !board.angles.includes(entry.angle)) {
      throw new Error(
        `gyms: ${row.id} lists ${board ? `${board.name} at ${entry.angle}°` : `layout ${entry.layout_id}`},` +
          ' which lib/boards.generated.json lacks: run scripts/publish_board_table.py',
      )
    }
    const holdSets = knownHoldSets(board.holdSets, entry.hold_sets)
    boards.push({
      layoutId: entry.layout_id,
      angle: entry.angle,
      boardName: board.name,
      holdSets,
      state: entry.state,
      holdSetNames: holdSets && holdSets.map((id) => board.holdSets[String(id)]),
    })
  }
  return {
    id: row.id,
    slug: row.slug,
    countrySlug: row.country_slug,
    citySlug: row.city_slug,
    name: row.name,
    country: row.country,
    city: row.city,
    lat: row.lat,
    lng: row.lng,
    address: row.address,
    website: row.website,
    instagram: row.instagram,
    led: row.led,
    state: row.state,
    boards,
    photos,
  }
}

/** The ids as a `holdSets` value, as gym_lib.known_hold_sets has it: sorted, without
 *  duplicates or an id the board lacks. Null stays null, and so does a list in which no id is
 *  the board's: that says nothing about the board, which is not "no hold sets". A climber's
 *  report is checked by range only, so a listed board can carry an id its board lacks. */
function knownHoldSets(own: Record<string, string>, ids: number[] | null): number[] | null {
  if (ids === null) return null
  const known = [...new Set(ids)].filter((id) => Object.hasOwn(own, String(id))).sort((a, b) => a - b)
  return known.length || ids.length === 0 ? known : null
}
