// The gym list as the site reads it from the `gyms` table. `fetch` is a fake that plays the
// table's REST API over rows held here, and the two environment variables are stubbed by
// every test: the shell's SUPABASE_* point at production, and no test may reach it.

import { readFileSync } from 'node:fs'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { fetchGyms, GYMS_TAG, MIN_GYMS, type GymRow } from './gyms-source'
import { getDirectory } from './gyms'

const URL_BASE = 'https://table.example.test'
const KEY = 'test-service-role-key-not-real'

type RowBoard = GymRow['boards'][number]
type RowPhoto = GymRow['gym_photos'][number]

function row(n: number, over: Partial<GymRow> = {}): GymRow {
  return {
    id: `gym-${String(n).padStart(4, '0')}`,
    slug: `gym-${n}`,
    country_slug: 'sweden',
    city_slug: 'stockholm',
    name: `Gym ${n}`,
    country: 'Sweden',
    city: 'Stockholm',
    lat: 59.3,
    lng: 18,
    address: null,
    website: null,
    instagram: null,
    led: null,
    state: 'unconfirmed',
    boards: [],
    gym_photos: [],
    ...over,
  }
}

function rowPhoto(id: number, over: Partial<RowPhoto> = {}): RowPhoto {
  return { id, path: `gym-0001/${String(id).padStart(16, '0')}.jpg`, alt: `Photo ${id}`, credit: null, position: 0, ...over }
}

function rowBoard(over: Partial<RowBoard> = {}): RowBoard {
  return { layout_id: 3, angle: 40, hold_sets: null, state: 'confirmed', ...over }
}

/** `n` plain rows, gym-0001 up. */
function rows(n: number): GymRow[] {
  return Array.from({ length: n }, (_, i) => row(i + 1))
}

/** Enough plain rows to clear the floor, numbered from 1001 so they sort after the rows a
 *  test adds by hand. */
function filler(): GymRow[] {
  return Array.from({ length: MIN_GYMS }, (_, i) => row(1001 + i))
}

interface Served {
  status?: number
  /** Leave the count off every answer, as a server that ignores `Prefer: count=exact`. */
  noCount?: boolean
  /** Claim this total in place of the real one. */
  total?: number
}

/** A fake of PostgREST's `/rest/v1/gyms`: keyset paging by `id=gt.`, `order=id.asc`,
 *  `limit`, and the clamp of 1000 rows that the hosted server applies whatever is asked. */
function serve(table: GymRow[], opts: Served = {}) {
  const sorted = [...table].sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
  return vi.fn(async (input: string | URL | Request, init?: RequestInit) => {
    if (opts.status && opts.status !== 200) {
      return new Response(JSON.stringify({ message: 'nope' }), { status: opts.status })
    }
    const url = new URL(String(input))
    const after = url.searchParams.get('id')?.replace(/^gt\./, '')
    const limit = Math.min(Number(url.searchParams.get('limit') ?? 1000), 1000)
    const from = after ? sorted.filter((r) => r.id > after) : sorted
    const page = from.slice(0, limit)
    const start = sorted.length - from.length
    const headers = new Headers(init?.headers)
    const counted = headers.get('Prefer') === 'count=exact' && !opts.noCount
    const total = counted ? String(opts.total ?? sorted.length) : '*'
    const range = page.length ? `${start}-${start + page.length - 1}/${total}` : `*/${total}`
    return new Response(JSON.stringify(page), { status: 200, headers: { 'Content-Range': range } })
  })
}

beforeEach(() => {
  vi.stubEnv('SUPABASE_URL', URL_BASE)
  vi.stubEnv('SUPABASE_SERVICE_ROLE_KEY', KEY)
  // A fetch that fails loudly, so a test that forgets to serve rows cannot reach a network.
  vi.stubGlobal(
    'fetch',
    vi.fn(async () => {
      throw new Error('unexpected fetch')
    }),
  )
})

afterEach(() => {
  vi.unstubAllEnvs()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('fetchGyms paging', () => {
  it('reads 1,200 rows served 1000 at a time, in id order', async () => {
    const table = rows(1200)
    const fetch = serve([...table].reverse())
    vi.stubGlobal('fetch', fetch)
    const gyms = await fetchGyms()
    expect(gyms).toHaveLength(1200)
    expect(gyms.map((g) => g.id)).toEqual(table.map((r) => r.id))
    expect(fetch).toHaveBeenCalledTimes(2)
    const second = new URL(String(fetch.mock.calls[1][0]))
    expect(second.searchParams.get('id')).toBe('gt.gym-1000')
    expect(second.searchParams.get('order')).toBe('id.asc')
  })

  it('asks for the columns it maps, ordered by id, 1000 at a time', async () => {
    const fetch = serve(filler())
    vi.stubGlobal('fetch', fetch)
    await fetchGyms()
    const first = new URL(String(fetch.mock.calls[0][0]))
    expect(`${first.origin}${first.pathname}`).toBe(`${URL_BASE}/rest/v1/gyms`)
    expect(first.searchParams.get('order')).toBe('id.asc')
    expect(first.searchParams.get('limit')).toBe('1000')
    expect(first.searchParams.get('id')).toBeNull()
    // the photos ride in the same request, embedded: their columns sit inside the brackets
    expect(first.searchParams.get('select')).toBe(
      'id,slug,country_slug,city_slug,name,country,city,lat,lng,address,website,instagram,led,state,boards,' +
        'gym_photos(id,path,alt,credit,position)',
    )
  })

  it('caches every request for a day under the gyms tag, with the key in its headers', async () => {
    const fetch = serve(rows(1200))
    vi.stubGlobal('fetch', fetch)
    await fetchGyms()
    for (const [, init] of fetch.mock.calls) {
      expect((init as RequestInit & { next?: unknown }).next).toEqual({ revalidate: 86400, tags: [GYMS_TAG] })
      const headers = new Headers(init?.headers)
      expect(headers.get('apikey')).toBe(KEY)
      expect(headers.get('Authorization')).toBe(`Bearer ${KEY}`)
    }
    expect(GYMS_TAG).toBe('gyms')
    expect(new Headers(fetch.mock.calls[0][1]?.headers).get('Prefer')).toBe('count=exact')
  })

  it('never puts the key in what it returns', async () => {
    vi.stubGlobal('fetch', serve(rows(1200)))
    const gyms = await fetchGyms()
    expect(JSON.stringify(gyms)).not.toContain(KEY)
  })

  it('accepts a SUPABASE_URL with a trailing slash', async () => {
    vi.stubEnv('SUPABASE_URL', `${URL_BASE}/`)
    const fetch = serve(filler())
    vi.stubGlobal('fetch', fetch)
    await fetchGyms()
    expect(String(fetch.mock.calls[0][0])).toMatch(new RegExp(`^${URL_BASE}/rest/v1/gyms\\?`))
  })
})

describe('fetchGyms mapping', () => {
  it('maps a row to the Gym shape, with board and hold-set names', async () => {
    const kfum = row(1, {
      slug: 'the-kfum-board',
      country_slug: 'sweden',
      city_slug: 'umea',
      name: 'KFUM',
      city: 'Umeå',
      lat: 63.8281098,
      lng: 20.2709391,
      address: 'Järnvägsallén 20, 903 28 Umeå',
      website: 'https://umea.kfum.se',
      instagram: 'kfumumea',
      led: true,
      state: 'confirmed',
      boards: [
        rowBoard({ layout_id: 3, angle: 40, hold_sets: [5, 8] }),
        rowBoard({ layout_id: 3, angle: 25, hold_sets: null }),
      ],
    })
    vi.stubGlobal('fetch', serve([kfum, ...filler()]))
    const [gym] = await fetchGyms()
    expect(gym).toEqual({
      id: 'gym-0001',
      slug: 'the-kfum-board',
      countrySlug: 'sweden',
      citySlug: 'umea',
      name: 'KFUM',
      country: 'Sweden',
      city: 'Umeå',
      lat: 63.8281098,
      lng: 20.2709391,
      address: 'Järnvägsallén 20, 903 28 Umeå',
      website: 'https://umea.kfum.se',
      instagram: 'kfumumea',
      led: true,
      state: 'confirmed',
      boards: [
        {
          layoutId: 3,
          angle: 40,
          boardName: 'MoonBoard 2024',
          holdSets: [5, 8],
          state: 'confirmed',
          holdSetNames: ['Hold Set D', 'Wooden Holds'],
        },
        { layoutId: 3, angle: 25, boardName: 'MoonBoard 2024', holdSets: null, state: 'confirmed', holdSetNames: null },
      ],
      photos: [],
    })
  })

  it("drops a hold-set id the board does not have, and says nothing for a list of only those", async () => {
    const gym = row(1, {
      state: 'confirmed',
      boards: [
        // 17 is a Masters 2019 hold set, not a 2024 one.
        rowBoard({ layout_id: 3, angle: 40, hold_sets: [6, 17] }),
        rowBoard({ layout_id: 3, angle: 25, hold_sets: [17] }),
        rowBoard({ layout_id: 5, angle: 40, hold_sets: [] }),
      ],
    })
    vi.stubGlobal('fetch', serve([gym, ...filler()]))
    const [{ boards }] = await fetchGyms()
    expect(boards.map((b) => [b.holdSets, b.holdSetNames])).toEqual([
      [[6], ['Hold Set E']],
      [null, null],
      [[], []],
    ])
  })

  it("leaves a confirmed gym's reported board out, and keeps an unconfirmed gym's", async () => {
    const confirmed = row(1, {
      state: 'confirmed',
      boards: [rowBoard({ layout_id: 2, state: 'confirmed' }), rowBoard({ layout_id: 3, state: 'reported' })],
    })
    const reported = row(2, { state: 'reported', boards: [rowBoard({ layout_id: 3, state: 'reported' })] })
    vi.stubGlobal('fetch', serve([confirmed, reported, ...filler()]))
    const [a, b] = await fetchGyms()
    expect(a.boards.map((x) => [x.layoutId, x.state])).toEqual([[2, 'confirmed']])
    expect(b.boards.map((x) => [x.layoutId, x.state])).toEqual([[3, 'reported']])
  })

  it('keeps a closed gym', async () => {
    vi.stubGlobal('fetch', serve([row(1, { state: 'closed' }), ...filler()]))
    const [gym] = await fetchGyms()
    expect(gym).toMatchObject({ id: 'gym-0001', state: 'closed' })
  })

  it("keeps a confirmed gym whose board the site lacks is only a reported one it would not show", async () => {
    const confirmed = row(1, {
      state: 'confirmed',
      boards: [rowBoard({ state: 'confirmed' }), rowBoard({ layout_id: 99, state: 'reported' })],
    })
    vi.stubGlobal('fetch', serve([confirmed, ...filler()]))
    const [gym] = await fetchGyms()
    expect(gym.id).toBe('gym-0001')
    expect(gym.boards).toHaveLength(1)
  })
})

describe('fetchGyms photos', () => {
  const BUCKET = `${URL_BASE}/storage/v1/object/public/gym-photos`

  it('gives a gym its photos in position order, each with its address in the bucket', async () => {
    const photos = [
      rowPhoto(1, { position: 1, alt: 'The second', credit: 'Ada Example' }),
      rowPhoto(2, { position: 0, alt: 'The first' }),
    ]
    vi.stubGlobal('fetch', serve([row(1, { gym_photos: photos }), ...filler()]))
    const [gym] = await fetchGyms()
    expect(gym.photos).toEqual([
      { src: `${BUCKET}/gym-0001/0000000000000002.jpg`, alt: 'The first', credit: null },
      { src: `${BUCKET}/gym-0001/0000000000000001.jpg`, alt: 'The second', credit: 'Ada Example' },
    ])
  })

  it('orders two photos of the same position by id', async () => {
    const photos = [rowPhoto(9, { position: -1 }), rowPhoto(4, { position: -1 }), rowPhoto(7, { position: -2 })]
    vi.stubGlobal('fetch', serve([row(1, { gym_photos: photos }), ...filler()]))
    const [gym] = await fetchGyms()
    expect(gym.photos.map((photo) => photo.alt)).toEqual(['Photo 7', 'Photo 4', 'Photo 9'])
  })

  it('gives a gym with an empty embed no photos, and keeps a closed gym’s', async () => {
    vi.stubGlobal('fetch', serve([row(1), row(2, { state: 'closed', gym_photos: [rowPhoto(3)] }), ...filler()]))
    const [none, closed] = await fetchGyms()
    expect(none.photos).toEqual([])
    expect(closed.photos).toHaveLength(1)
  })

  it('builds the addresses from a SUPABASE_URL with a trailing slash too', async () => {
    vi.stubEnv('SUPABASE_URL', `${URL_BASE}/`)
    vi.stubGlobal('fetch', serve([row(1, { gym_photos: [rowPhoto(1)] }), ...filler()]))
    const [gym] = await fetchGyms()
    expect(gym.photos[0].src).toBe(`${BUCKET}/gym-0001/0000000000000001.jpg`)
  })

  it('throws on a row that came without its photos, naming the gym', async () => {
    const { gym_photos: _, ...bare } = row(7)
    vi.stubGlobal('fetch', serve([bare as GymRow, ...filler()]))
    await expect(fetchGyms()).rejects.toThrow(/gyms: gym-0007 came without its photos/)
    vi.stubGlobal('fetch', serve([row(8, { gym_photos: null as unknown as RowPhoto[] }), ...filler()]))
    await expect(fetchGyms()).rejects.toThrow(/gyms: gym-0008 came without its photos/)
  })
})

describe('fetchGyms refuses a bad read', () => {
  async function failure(): Promise<Error> {
    const err = await fetchGyms().then(
      () => null,
      (e: unknown) => e as Error,
    )
    expect(err).toBeInstanceOf(Error)
    expect(err!.message).not.toContain(KEY)
    return err!
  }

  it('throws on a 500', async () => {
    vi.stubGlobal('fetch', serve(filler(), { status: 500 }))
    expect((await failure()).message).toMatch(/500/)
  })

  it('throws on a 401', async () => {
    vi.stubGlobal('fetch', serve(filler(), { status: 401 }))
    expect((await failure()).message).toMatch(/401/)
  })

  it('throws when the pages run out short of the total', async () => {
    vi.stubGlobal('fetch', serve(rows(1200), { total: 1300 }))
    expect((await failure()).message).toMatch(/1200.*1300|1300.*1200/)
  })

  it('throws when the pages come to more than the total', async () => {
    vi.stubGlobal('fetch', serve(rows(1200), { total: 1100 }))
    await failure()
  })

  it('throws when the answer carries no exact count', async () => {
    vi.stubGlobal('fetch', serve(rows(1200), { noCount: true }))
    expect((await failure()).message).toMatch(/count/i)
  })

  it(`throws on fewer than MIN_GYMS gyms`, async () => {
    vi.stubGlobal('fetch', serve(rows(MIN_GYMS - 1)))
    expect((await failure()).message).toMatch(String(MIN_GYMS))
  })

  // A gym the site cannot show means lib/boards.generated.json is behind the table. Leaving
  // the gym out would turn its page into a 404 on the next refresh; throwing keeps the last
  // good pages and fails the next deploy, naming the gym.
  it('throws on a shown board of a layout the board table lacks, naming the gym', async () => {
    const bad = row(7, { state: 'confirmed', boards: [rowBoard({ layout_id: 99 })] })
    vi.stubGlobal('fetch', serve([bad, ...filler()]))
    expect((await failure()).message).toMatch(/gym-0007.*layout 99/)
  })

  it("throws on a shown board at an angle the board table lacks, a reported gym's included", async () => {
    const bad = row(7, { state: 'reported', boards: [rowBoard({ layout_id: 6, angle: 25, state: 'reported' })] })
    vi.stubGlobal('fetch', serve([bad, ...filler()]))
    expect((await failure()).message).toMatch(/gym-0007.*25°/)
  })

  it('throws on a state the site does not know', async () => {
    vi.stubGlobal('fetch', serve([row(7, { state: 'gone' as GymRow['state'] }), ...filler()]))
    expect((await failure()).message).toMatch(/gym-0007.*gone/)
  })

  it('throws on an empty table', async () => {
    vi.stubGlobal('fetch', serve([]))
    await failure()
  })

  it.each(['SUPABASE_URL', 'SUPABASE_SERVICE_ROLE_KEY'])('throws before any request without %s', async (name) => {
    const fetch = serve(filler())
    vi.stubGlobal('fetch', fetch)
    vi.stubEnv(name, undefined)
    expect((await failure()).message).toContain(name)
    vi.stubEnv(name, '')
    expect((await failure()).message).toContain(name)
    expect(fetch).not.toHaveBeenCalled()
  })
})

describe('the server-only guard', () => {
  it('gyms-source.ts imports server-only, so a client component that imports it fails the build', () => {
    const source = readFileSync(new URL('./gyms-source.ts', import.meta.url), 'utf8')
    expect(source).toMatch(/^import 'server-only'$/m)
    expect(source).not.toMatch(/NEXT_PUBLIC_/)
  })
})

describe('getDirectory', () => {
  it('builds the directory from the table, closed gyms included', async () => {
    vi.stubGlobal('fetch', serve([row(1, { state: 'closed' }), ...filler()]))
    const directory = await getDirectory()
    expect(directory.gyms).toHaveLength(MIN_GYMS + 1)
    expect(directory.listed).toHaveLength(MIN_GYMS)
    expect(directory.gym('sweden', 'stockholm', 'gym-1')?.state).toBe('closed')
  })
})
