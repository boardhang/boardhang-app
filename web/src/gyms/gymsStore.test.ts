import { act, renderHook, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  boardHoldSetNames,
  boardLabel,
  boardLine,
  ensureGymsLoaded,
  gymBoards,
  gymLayoutIds,
  GYMS_SAVED_KEY,
  hasBoards,
  isReportedBoard,
  listingFromTable,
  normaliseHoldSetIds,
  REPORTED_BY_CLIMBER,
  resetGymsStore,
  retryGyms,
  setGymBoards,
  useGyms,
  type Gym,
  type GymBoard,
  type GymListing,
} from './gymsStore'
import { instagramUrl } from './gymLinks'

// ── The fake Supabase client ───────────────────────────────────────────────────────────
// One chainable stand-in for `supabase.from('gyms').select(…).order('id').range(from, to)`,
// reconfigured per test through `h`:
//   configured  false makes the module export a null client (Supabase not set up)
//   pages       served window by window, keyed on the cumulative `range()` offset
//   error       when set, every page answers with it instead
//   throws      when set, the query rejects (a network failure)
//   hold        when set, each page waits for this promise first
const h = vi.hoisted(() => ({
  configured: true,
  pages: [] as Record<string, unknown>[][],
  error: null as { message: string; code?: string } | null,
  throws: null as Error | null,
  hold: null as Promise<void> | null,
  calls: { from: [] as string[], select: [] as string[], order: [] as unknown[][], range: [] as number[][] },
}))

vi.mock('../supabase/client', () => {
  const builder: Record<string, unknown> = {
    from: (table: string) => {
      h.calls.from.push(table)
      return builder
    },
    select: (columns: string) => {
      h.calls.select.push(columns)
      return builder
    },
    order: (...args: unknown[]) => {
      h.calls.order.push(args)
      return builder
    },
    abortSignal: () => builder,
    range: async (from: number, to: number) => {
      h.calls.range.push([from, to])
      if (h.hold) await h.hold
      if (h.throws) throw h.throws
      if (h.error) return { data: null, error: h.error }
      let offset = 0
      for (const page of h.pages) {
        if (offset === from) return { data: page, error: null }
        offset += page.length
      }
      return { data: [], error: null }
    },
  }
  return {
    get supabase() {
      return h.configured ? builder : null
    },
    isConfigured: true,
  }
})

// ── Fixtures ───────────────────────────────────────────────────────────────────────────
const id = (n: number) => `gym-${String(n).padStart(4, '0')}`

/** A table row as the live read selects it. */
const row = (n: number, over: Record<string, unknown> = {}) => ({
  id: id(n),
  name: `Gym ${n}`,
  city: 'Town',
  country: 'Land',
  lat: 10 + n / 1000,
  lng: 20,
  website: null,
  instagram: null,
  led: null,
  state: 'unconfirmed',
  boards: [],
  ...over,
})
/** One entry of a row's `boards`, as the table holds it. */
const entry = (layoutId: number, angle: number, holdSets: number[] | null = null, state = 'confirmed') => ({
  layout_id: layoutId,
  angle,
  hold_sets: holdSets,
  state,
})
const rows = (count: number, start = 1) => Array.from({ length: count }, (_, i) => row(start + i))

/** A gym as the static file and the saved copy carry it. */
const gym = (n: number, over: Partial<Gym> = {}): Gym => ({
  id: id(n),
  name: `Gym ${n}`,
  city: 'Town',
  country: 'Land',
  lat: 10 + n / 1000,
  lng: 20,
  ...over,
})
const gyms = (count: number, over: Partial<Gym> = {}) => Array.from({ length: count }, (_, i) => gym(i + 1, over))

const NAMES: Record<number, string> = { 3: 'MoonBoard 2024', 4: 'MoonBoard Masters 2017', 5: 'MoonBoard Masters 2019' }
/** One board of a gym, as the static file and the saved copy carry it. */
const board = (layoutId: number, angle: number, over: Partial<GymBoard> = {}): GymBoard => ({
  layoutId,
  angle,
  boardName: NAMES[layoutId],
  ...over,
})

const MISSING_TABLE = { message: 'relation "public.gyms" does not exist', code: '42P01' }

/** Put a last-good copy on the device, as an earlier visit would have. */
const save = (list: Gym[]) => localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: 2, gyms: list }))
const saved = (): Gym[] | null => {
  const raw = localStorage.getItem(GYMS_SAVED_KEY)
  return raw === null ? null : (JSON.parse(raw) as { gyms: Gym[] }).gyms
}

let fetchMock: ReturnType<typeof vi.fn>
/** What `/gyms.json` answers: a list, or null for a failed request. */
function staticFile(list: Gym[] | null) {
  fetchMock = vi.fn(async () =>
    list === null
      ? new Response('nope', { status: 500 })
      : new Response(JSON.stringify(list), { headers: { 'Content-Type': 'application/json' } }),
  )
  vi.stubGlobal('fetch', fetchMock)
}

/** Open the page's store and wait for it to settle on `status` with `count` gyms. */
async function load(status: 'loaded' | 'failed', count: number) {
  const hook = renderHook(() => useGyms())
  act(() => ensureGymsLoaded())
  await waitFor(() => {
    expect(hook.result.current.status).toBe(status)
    expect(hook.result.current.gyms).toHaveLength(count)
  })
  return hook
}

beforeEach(() => {
  localStorage.clear()
  resetGymsStore()
  h.configured = true
  h.pages = []
  h.error = null
  h.throws = null
  h.hold = null
  h.calls = { from: [], select: [], order: [], range: [] }
  staticFile(null)
})

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('the live read', () => {
  it('pages through the table in id order: 1,000 and 200 rows load 1,200 gyms', async () => {
    h.pages = [rows(1000), rows(200, 1001)]
    const hook = await load('loaded', 1200)
    expect(h.calls.from).toEqual(['gyms', 'gyms', 'gyms'])
    expect(h.calls.range).toEqual([
      [0, 999],
      [1000, 1999],
      [1200, 2199],
    ])
    expect(h.calls.order[0]).toEqual(['id', { ascending: true }])
    expect(hook.result.current.gyms.at(-1)?.id).toBe(id(1200))
  })

  it('asks only for the columns the app shows', async () => {
    h.pages = [rows(3)]
    await load('loaded', 3)
    expect(h.calls.select[0]).toBe('id,name,city,country,lat,lng,website,instagram,led,state,boards')
  })

  it('maps each state to the shape the static file has', async () => {
    h.pages = [
      [
        row(1, { website: 'https://example.com', instagram: 'blocschmiede', led: true }),
        row(2, { state: 'confirmed', boards: [entry(3, 25)], led: false }),
        row(3, { state: 'reported', boards: [entry(5, 40, [19, 17, 17], 'reported')] }),
        row(4, { state: 'closed', boards: [] }),
        row(5, { state: 'reported', boards: [entry(99, 40, [1], 'reported')] }),
        row(6, { state: 'confirmed', boards: [entry(3, 40, [])] }),
      ],
    ]
    staticFile(gyms(6))
    const hook = await load('loaded', 5)
    await waitFor(() => expect(saved()).not.toBeNull())
    const [plain, confirmed, reported, unknownBoard, noSets] = hook.result.current.gyms
    expect(plain).toEqual({ ...gym(1), website: 'https://example.com', instagram: 'blocschmiede', led: true })
    expect(confirmed).toEqual({ ...gym(2), led: false, boards: [board(3, 25)] })
    expect(reported).toEqual({
      ...gym(3),
      state: 'reported',
      boards: [board(5, 40, { holdSets: [17, 19], state: 'reported' })],
    })
    // A closed gym is left out. A gym whose only board the app does not have is shown as a
    // gym with no board, without the reported mark.
    expect(unknownBoard).toEqual(gym(5))
    expect(noSets).toEqual({ ...gym(6), boards: [board(3, 40)] })

    expect(hasBoards(plain)).toBe(false)
    expect([hasBoards(confirmed), gymBoards(confirmed).map(isReportedBoard)]).toEqual([true, [false]])
    expect([hasBoards(reported), gymBoards(reported).map(isReportedBoard)]).toEqual([true, [true]])
    expect(hasBoards(unknownBoard)).toBe(false)
  })

  it('maps a row with two boards to the same gym as the static file gives', async () => {
    // What scripts/publish_gym_data.py writes for this gym, key for key and in this order.
    const published: Gym = {
      ...gym(1),
      website: 'https://example.com',
      instagram: 'blocschmiede',
      led: true,
      boards: [
        { layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017', holdSets: [11, 12], state: 'reported' },
        { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' },
      ],
    }
    h.pages = [
      [
        row(1, {
          website: 'https://example.com',
          instagram: 'blocschmiede',
          led: true,
          state: 'confirmed',
          boards: [entry(4, 25, [12, 11], 'reported'), entry(5, 40)],
        }),
        row(2, { state: 'reported', boards: [entry(3, 40, null, 'reported'), entry(3, 25, null, 'reported')] }),
      ],
    ]
    staticFile([published, gym(2)])
    const hook = await load('loaded', 2)
    await waitFor(() => expect(saved()).not.toBeNull())
    const [mixed, tilting] = hook.result.current.gyms
    expect(JSON.stringify(mixed)).toBe(JSON.stringify(published))
    expect(Object.keys(mixed)).toEqual(['id', 'name', 'city', 'country', 'lat', 'lng', 'website', 'instagram', 'led', 'boards'])
    // Every board of a reported gym is a climber's word, and so is the gym.
    expect(tilting).toEqual({
      ...gym(2),
      state: 'reported',
      boards: [board(3, 40, { state: 'reported' }), board(3, 25, { state: 'reported' })],
    })
    expect(gymLayoutIds(tilting)).toEqual([3])
    expect(gymLayoutIds(mixed)).toEqual([4, 5])
  })

  it('gives a gym its Instagram handle, and none for a row without one', async () => {
    h.pages = [
      [
        row(1, { instagram: 'blocschmiede' }),
        row(2, { instagram: null }),
        row(3, { instagram: '' }),
        row(4, { instagram: 123 }),
        // A table from before the column: the key is not there at all.
        (({ instagram: _instagram, ...rest }) => rest)(row(5)),
      ],
    ]
    const hook = await load('loaded', 5)
    const [withHandle, ...without] = hook.result.current.gyms
    // The file's key order: a gym with a handle and no website has it right after `lng`.
    expect(JSON.stringify(withHandle)).toBe(JSON.stringify({ ...gym(1), instagram: 'blocschmiede' }))
    expect(without).toEqual([gym(2), gym(3), gym(4), gym(5)])
    for (const g of without) expect('instagram' in g).toBe(false)
  })

  // The table refuses such a handle, so this is a row it should never hold. The gym is kept
  // as it is, like one with an odd website: the sheet is where no link is built from it.
  it.each(['x/../evil', '@name', 'Name', 'name\n', '..'])('keeps the whole list when a row’s handle is %j', async (handle) => {
    h.pages = [[row(1, { instagram: handle, led: true }), row(2), row(3)]]
    const hook = await load('loaded', 3)
    expect(hook.result.current.gyms[0]).toEqual({ ...gym(1), instagram: handle, led: true })
    expect(instagramUrl(hook.result.current.gyms[0].instagram)).toBeNull()
    await waitFor(() => expect(saved()).toHaveLength(3))
  })

  it('drops a board the app does not have and keeps the rest of the list', async () => {
    h.pages = [
      [
        row(1, { state: 'confirmed', boards: [entry(3, 40), entry(99, 40), entry(5, 25, null, 'reported')] }),
        row(2, { state: 'confirmed', boards: [entry(99, 40), entry(98, 25, null, 'reported')] }),
        // Rows the table would refuse, read without a crash: not a list, an entry that is not a board.
        row(3, { state: 'confirmed', boards: null }),
        row(4, { state: 'confirmed', boards: ['x', { layout_id: 3 }, { layout_id: 3, angle: 40, state: 'gone' }] }),
        row(5, { state: 'unconfirmed', boards: [entry(3, 40)] }),
      ],
    ]
    const hook = await load('loaded', 5)
    const [kept, none, notAList, junk, wrongState] = hook.result.current.gyms
    expect(kept).toEqual({ ...gym(1), boards: [board(3, 40), board(5, 25, { state: 'reported' })] })
    expect(none).toEqual(gym(2))
    expect(notAList).toEqual(gym(3))
    expect(junk).toEqual(gym(4))
    expect(wrongState).toEqual(gym(5))
  })

  it('replaces the saved copy when it is good', async () => {
    save(gyms(4))
    h.pages = [[...rows(4), row(5, { state: 'reported', boards: [entry(3, 40, null, 'reported')] })]]
    const hook = await load('loaded', 5)
    expect(saved()).toEqual(hook.result.current.gyms)
    expect(saved()?.[4]).toMatchObject({ state: 'reported', boards: [{ boardName: 'MoonBoard 2024' }] })
    expect(JSON.parse(localStorage.getItem(GYMS_SAVED_KEY) ?? '{}').v).toBe(2)
    // The saved copy was there, so the static file was never asked for.
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('shows the static file first and the live list when it arrives', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.pages = [rows(8)]
    staticFile(gyms(6))
    const hook = await load('loaded', 6)
    await act(async () => release())
    await waitFor(() => expect(hook.result.current.gyms).toHaveLength(8))
    expect(saved()).toHaveLength(8)
  })
})

describe('a failed live read', () => {
  it('shows the saved copy when the device has one', async () => {
    save(gyms(4, { led: true }))
    h.error = MISSING_TABLE
    const hook = await load('loaded', 4)
    expect(hook.result.current.gyms[0].led).toBe(true)
    expect(saved()).toHaveLength(4)
  })

  it('shows the static file when there is no saved copy, and saves nothing', async () => {
    h.error = MISSING_TABLE
    staticFile(gyms(7))
    await load('loaded', 7)
    expect(fetchMock).toHaveBeenCalledWith('/gyms.json', { signal: expect.any(AbortSignal) })
    expect(saved()).toBeNull()
  })

  it('shows a static file that has a handle on some gyms and none on others', async () => {
    h.error = MISSING_TABLE
    staticFile([gym(1, { instagram: 'blocschmiede' }), gym(2), gym(3, { website: 'https://example.com' })])
    const hook = await load('loaded', 3)
    expect(hook.result.current.gyms.map((g) => g.instagram)).toEqual(['blocschmiede', undefined, undefined])
  })

  it.each(['x/../evil', '@name', 'Name', 'name\n', '..', ''])(
    'shows the whole static file when one gym’s handle is %j',
    async (handle) => {
      h.error = MISSING_TABLE
      staticFile([gym(1, { instagram: handle }), gym(2), gym(3)])
      const hook = await load('loaded', 3)
      expect(hook.result.current.gyms[0].name).toBe('Gym 1')
      expect(instagramUrl(hook.result.current.gyms[0].instagram)).toBeNull()
    },
  )

  it('ends in the failed state with neither, and a retry can recover', async () => {
    h.error = MISSING_TABLE
    const hook = await load('failed', 0)
    h.error = null
    h.pages = [rows(3)]
    act(() => retryGyms())
    expect(hook.result.current.status).toBe('loading')
    await waitFor(() => expect(hook.result.current.status).toBe('loaded'))
    expect(hook.result.current.gyms).toHaveLength(3)
  })

  it('treats a missing table as a failed read, asked once, not a crash', async () => {
    h.error = MISSING_TABLE
    staticFile(gyms(2))
    await load('loaded', 2)
    expect(h.calls.range).toHaveLength(1)
  })

  // supabase-js tries a failed read again by itself (three more times, over 7 s), so the
  // store asks once: its own tries would multiply with those.
  it('asks once after a network failure, then falls back', async () => {
    h.throws = new TypeError('Failed to fetch')
    staticFile(gyms(2))
    await load('loaded', 2)
    await new Promise((resolve) => setTimeout(resolve, 600))
    expect(h.calls.range).toHaveLength(1)
    expect(saved()).toBeNull()
  })

  it('treats no rows as failed: the saved copy shows and is not replaced', async () => {
    save(gyms(4))
    h.pages = []
    const hook = await load('loaded', 4)
    await waitFor(() => expect(h.calls.range).toHaveLength(1))
    await act(async () => {})
    expect(hook.result.current.gyms).toHaveLength(4)
    expect(saved()).toHaveLength(4)
  })

  it('treats fewer than half the saved copy as failed', async () => {
    save(gyms(10))
    h.pages = [rows(4)]
    const hook = await load('loaded', 10)
    await waitFor(() => expect(h.calls.range).toHaveLength(2))
    await act(async () => {})
    expect(hook.result.current.gyms).toHaveLength(10)
    expect(saved()).toHaveLength(10)
  })

  it('accepts exactly half the saved copy', async () => {
    save(gyms(10))
    h.pages = [rows(5)]
    await load('loaded', 5)
    expect(saved()).toHaveLength(5)
  })

  it('treats fewer than half the static file as failed when there is no saved copy', async () => {
    h.pages = [rows(4)]
    staticFile(gyms(10))
    const hook = await load('loaded', 10)
    await waitFor(() => expect(h.calls.range).toHaveLength(2))
    await act(async () => {})
    expect(hook.result.current.gyms).toHaveLength(10)
    expect(saved()).toBeNull()
  })

  it('treats no rows as failed with neither copy', async () => {
    h.pages = []
    await load('failed', 0)
  })
})

describe('a live read that never answers', () => {
  const never = () => new Promise<void>(() => {})

  it('shows the static file at once', async () => {
    h.hold = never()
    staticFile(gyms(6))
    await load('loaded', 6)
  })

  it('ends in the failed state after 15 s when the static file failed too', async () => {
    vi.useFakeTimers()
    h.hold = never()
    const hook = renderHook(() => useGyms())
    act(() => ensureGymsLoaded())
    await act(() => vi.advanceTimersByTimeAsync(14_000))
    expect(hook.result.current.status).toBe('loading')
    await act(() => vi.advanceTimersByTimeAsync(1_500))
    expect(hook.result.current.status).toBe('failed')
  })

  it('still loads a live list that arrives after the static file failed', async () => {
    vi.useFakeTimers()
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.pages = [rows(4)]
    const hook = renderHook(() => useGyms())
    act(() => ensureGymsLoaded())
    await act(() => vi.advanceTimersByTimeAsync(5_000))
    expect(hook.result.current.status).toBe('loading')
    release()
    await act(() => vi.advanceTimersByTimeAsync(100))
    expect(hook.result.current).toMatchObject({ status: 'loaded', gyms: { length: 4 } })
  })

  it('gives up on a static file that never answers after 10 s', async () => {
    vi.useFakeTimers()
    h.error = MISSING_TABLE
    // Like the browser's fetch: pending until its signal aborts it.
    vi.stubGlobal(
      'fetch',
      vi.fn(
        (_url: string, init?: RequestInit) =>
          new Promise((_resolve, reject) => init?.signal?.addEventListener('abort', () => reject(new Error('aborted')))),
      ),
    )
    const hook = renderHook(() => useGyms())
    act(() => ensureGymsLoaded())
    await act(() => vi.advanceTimersByTimeAsync(9_000))
    expect(hook.result.current.status).toBe('loading')
    await act(() => vi.advanceTimersByTimeAsync(1_500))
    expect(hook.result.current.status).toBe('failed')
  })
})

describe('without Supabase', () => {
  it('loads the static file and never throws', async () => {
    h.configured = false
    staticFile(gyms(3))
    await load('loaded', 3)
    expect(h.calls.from).toEqual([])
    expect(saved()).toBeNull()
  })

  it('treats the app’s own HTML as a failed static file', async () => {
    h.configured = false
    vi.stubGlobal('fetch', vi.fn(async () => new Response('<!doctype html>', { headers: { 'Content-Type': 'text/html' } })))
    await load('failed', 0)
  })
})

describe('a static file from before boards were a list', () => {
  // The service worker serves its copy of /gyms.json first and refreshes it afterwards, so
  // the first load after an update can meet the old file.
  const old = [1, 2, 3].map((n) => ({ ...gym(n), layoutId: 3, angle: 40, boardName: 'MoonBoard 2024' }))
  const oldFile = () =>
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify(old), { headers: { 'Content-Type': 'application/json' } })))

  it('is a failed static file, not a list of gyms with no board', async () => {
    h.error = MISSING_TABLE
    oldFile()
    await load('failed', 0)
  })

  it('keeps the page loading until the live list arrives', async () => {
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.pages = [[row(1, { state: 'confirmed', boards: [entry(3, 40)] }), row(2), row(3)]]
    oldFile()
    const hook = renderHook(() => useGyms())
    act(() => ensureGymsLoaded())
    await act(async () => {})
    expect(hook.result.current.status).toBe('loading')
    await act(async () => release())
    await waitFor(() => expect(hook.result.current.status).toBe('loaded'))
    expect(hook.result.current.gyms[0]).toEqual({ ...gym(1), boards: [board(3, 40)] })
  })
})

describe('the saved copy', () => {
  it('is ignored when it is not a gym list', async () => {
    localStorage.setItem(GYMS_SAVED_KEY, '{"v":2,"gyms":[{"id":1}]}')
    h.error = MISSING_TABLE
    staticFile(gyms(2))
    await load('loaded', 2)
    localStorage.setItem(GYMS_SAVED_KEY, 'not json')
    resetGymsStore()
    await load('loaded', 2)
    // A gym whose boards are not boards is not a gym list either.
    localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: 2, gyms: [{ ...gym(1), boards: [{ layoutId: 3 }] }] }))
    resetGymsStore()
    await load('loaded', 2)
  })

  it('from before gyms had an Instagram handle still loads, and the live list gives it the handles', async () => {
    // The same version, with no `instagram` on any gym: the field is optional, so the copy
    // is good and the static file is never asked for.
    save(gyms(4, { website: 'https://example.com', led: true }))
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.pages = [[row(1, { instagram: 'blocschmiede' }), ...rows(3, 2)]]
    const hook = await load('loaded', 4)
    expect(fetchMock).not.toHaveBeenCalled()
    expect(hook.result.current.gyms[0]).toEqual(gym(1, { website: 'https://example.com', led: true }))
    await act(async () => release())
    await waitFor(() => expect(hook.result.current.gyms[0]).toEqual(gym(1, { instagram: 'blocschmiede' })))
    expect(saved()?.[0]).toEqual(gym(1, { instagram: 'blocschmiede' }))
    expect(JSON.parse(localStorage.getItem(GYMS_SAVED_KEY) ?? '{}').v).toBe(2)
  })

  it.each(['x/../evil', '@name', 'Name', 'name\n', '..', '', null, 123])(
    'is kept whole when one gym’s handle is %j',
    async (handle) => {
      save([{ ...gym(1), instagram: handle } as unknown as Gym, gym(2), gym(3)])
      h.error = MISSING_TABLE
      staticFile(gyms(7))
      const hook = await load('loaded', 3)
      expect(fetchMock).not.toHaveBeenCalled()
      expect(hook.result.current.gyms[0].name).toBe('Gym 1')
      expect(instagramUrl(hook.result.current.gyms[0].instagram)).toBeNull()
    },
  )

  it('of the version that held one board per gym is dropped, and the static file is used', async () => {
    // Version 1: the board sat in fields on the gym. Read as it is, every gym would look
    // like one with no board, so the copy is told apart by its version.
    const old = [1, 2, 3, 4].map((n) => ({ ...gym(n), layoutId: 3, angle: 40, boardName: 'MoonBoard 2024' }))
    localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: 1, gyms: old }))
    h.error = MISSING_TABLE
    staticFile(gyms(2, { boards: [board(5, 40)] }))
    const hook = await load('loaded', 2)
    expect(fetchMock).toHaveBeenCalled()
    expect(hook.result.current.gyms.every(hasBoards)).toBe(true)
  })

  it('does not stop the list loading when storage cannot be read or written', async () => {
    vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new Error('denied')
    })
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new Error('quota')
    })
    h.pages = [rows(3)]
    await load('loaded', 3)
  })

  it('re-renders a mounted subscriber once when the live list arrives after it', async () => {
    save(gyms(4))
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.pages = [[...rows(4), row(5)]]
    let renders = 0
    const hook = renderHook(() => {
      renders += 1
      return useGyms()
    })
    act(() => ensureGymsLoaded())
    // The saved copy is there at once, with no wait.
    expect(hook.result.current).toMatchObject({ status: 'loaded' })
    expect(hook.result.current.gyms).toHaveLength(4)
    const before = renders
    await act(async () => release())
    await waitFor(() => expect(hook.result.current.gyms).toHaveLength(5))
    expect(renders).toBe(before + 1)
  })

  it('does not re-render when the live list equals the copy on show', async () => {
    h.pages = [rows(4)]
    await load('loaded', 4)
    resetGymsStore()
    let renders = 0
    const hook = renderHook(() => {
      renders += 1
      return useGyms()
    })
    act(() => ensureGymsLoaded())
    const shown = hook.result.current.gyms
    const before = renders
    await waitFor(() => expect(h.calls.range).toHaveLength(4))
    await act(async () => {})
    expect(hook.result.current.gyms).toBe(shown)
    expect(renders).toBe(before)
  })
})

describe('setGymBoards', () => {
  it('replaces the gym’s boards in the list and in the saved copy, and tells subscribers once', async () => {
    h.pages = [rows(3)]
    let renders = 0
    const hook = renderHook(() => {
      renders += 1
      return useGyms()
    })
    act(() => ensureGymsLoaded())
    await waitFor(() => expect(hook.result.current.gyms).toHaveLength(3))
    await waitFor(() => expect(saved()).toHaveLength(3))
    const before = hook.result.current.gyms
    const rendersBefore = renders
    act(() => setGymBoards(id(2), { state: 'reported', boards: [board(3, 25, { holdSets: [5, 6], state: 'reported' })] }))
    expect(renders).toBe(rendersBefore + 1)
    const after = hook.result.current.gyms
    const reported = { ...gym(2), state: 'reported', boards: [board(3, 25, { holdSets: [5, 6], state: 'reported' })] }
    expect(after).not.toBe(before)
    expect(after[1]).toEqual(reported)
    expect(after[0]).toBe(before[0])
    expect(before[1]).toEqual(gym(2))
    expect(saved()?.[1]).toEqual(reported)

    // The server's list is the whole list: a board that is not in it is gone, and so is the
    // gym's reported mark once a board is confirmed.
    const two = { boards: [board(4, 25, { state: 'reported' }), board(5, 40)] }
    act(() => setGymBoards(id(2), two))
    expect(hook.result.current.gyms[1]).toEqual({ ...gym(2), ...two })
    expect(JSON.stringify(hook.result.current.gyms[1])).toBe(JSON.stringify({ ...gym(2), ...two }))
    expect(saved()?.[1]).toEqual({ ...gym(2), ...two })

    // The owner took every board off.
    act(() => setGymBoards(id(2), {}))
    expect(hook.result.current.gyms[1]).toEqual(gym(2))
    expect(saved()?.[1]).toEqual(gym(2))
  })

  it('leaves a device with no saved copy without one', async () => {
    h.error = MISSING_TABLE
    staticFile(gyms(3))
    const hook = await load('loaded', 3)
    act(() => setGymBoards(id(1), { state: 'reported', boards: [board(3, 40, { state: 'reported' })] }))
    expect(gymBoards(hook.result.current.gyms[0]).map(isReportedBoard)).toEqual([true])
    expect(saved()).toBeNull()
  })

  it('does nothing for an unknown gym or a list that is not loaded', async () => {
    expect(() => setGymBoards(id(1), { boards: [board(3, 40)] })).not.toThrow()
    resetGymsStore()
    h.pages = [rows(3)]
    const hook = await load('loaded', 3)
    const before = hook.result.current.gyms
    act(() => setGymBoards('gym-9999', { boards: [board(3, 40)] }))
    expect(hook.result.current.gyms).toBe(before)
  })
})

describe('listingFromTable', () => {
  it('reads a state and a list of boards as the table holds them', () => {
    expect(listingFromTable('confirmed', [entry(4, 25, [12, 11], 'reported'), entry(5, 40)])).toEqual({
      boards: [board(4, 25, { holdSets: [11, 12], state: 'reported' }), board(5, 40)],
    })
    expect(listingFromTable('reported', [entry(3, 40, null, 'reported')])).toEqual({
      state: 'reported',
      boards: [board(3, 40, { state: 'reported' })],
    })
  })

  it('is a gym with no board for an empty list, and null for no list at all', () => {
    expect(listingFromTable('unconfirmed', [])).toEqual({})
    expect(listingFromTable('confirmed', [entry(99, 40)])).toEqual({})
    expect(listingFromTable('confirmed', undefined)).toBeNull()
    expect(listingFromTable('confirmed', 'x')).toBeNull()
    expect(listingFromTable(undefined, undefined)).toBeNull()
    // A list with no state to go with it says nothing either: it must not read as "no board".
    expect(listingFromTable(undefined, [entry(5, 40)])).toBeNull()
    expect(listingFromTable('closed', [])).toBeNull()
    expect(listingFromTable('gone', [entry(5, 40)])).toBeNull()
  })
})

describe('boards set while a live read is in flight', () => {
  const REPORT: GymListing = { state: 'reported', boards: [board(3, 25, { state: 'reported' })] }
  const reported = { ...gym(2), ...REPORT }

  it('outlive that read, in the list and in the saved copy, until a later read answers', async () => {
    save(gyms(3))
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.pages = [rows(3)] // as the table was before the report
    const hook = await load('loaded', 3)
    act(() => setGymBoards(id(2), REPORT))
    expect(saved()?.[1]).toEqual(reported)

    await act(async () => release())
    await waitFor(() => expect(h.calls.range).toHaveLength(2))
    await act(async () => {})
    expect(hook.result.current.gyms[1]).toEqual(reported)
    expect(saved()?.[1]).toEqual(reported)

    // A read that started after the report is the server's word: here the owner undid it.
    h.hold = null
    act(() => retryGyms())
    await waitFor(() => expect(h.calls.range).toHaveLength(4))
    await waitFor(() => expect(hook.result.current.gyms[1]).toEqual(gym(2)))
    expect(saved()?.[1]).toEqual(gym(2))
  })

  it('a further board survives the next live read that still lacks it', async () => {
    const listed = row(2, { state: 'confirmed', boards: [entry(5, 40)] })
    save([gym(1), gym(2, { boards: [board(5, 40)] }), gym(3)])
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.pages = [[row(1), listed, row(3)]] // the read under way has the gym with one board
    const hook = await load('loaded', 3)
    const both = { boards: [board(4, 25, { state: 'reported' }), board(5, 40)] }
    act(() => setGymBoards(id(2), both))
    await act(async () => release())
    await waitFor(() => expect(h.calls.range).toHaveLength(2))
    await act(async () => {})
    expect(hook.result.current.gyms[1]).toEqual({ ...gym(2), ...both })
    expect(saved()?.[1]).toEqual({ ...gym(2), ...both })
  })

  it('show on a list that loads after they were set', async () => {
    h.hold = new Promise<void>(() => {})
    staticFile(gyms(3))
    setGymBoards(id(2), REPORT)
    const hook = await load('loaded', 3)
    expect(hook.result.current.gyms[1]).toEqual(reported)
    expect(saved()).toBeNull()
  })

  it('are forgotten by a reset', async () => {
    setGymBoards(id(2), REPORT)
    resetGymsStore()
    h.hold = new Promise<void>(() => {})
    staticFile(gyms(3))
    const hook = await load('loaded', 3)
    expect(hook.result.current.gyms[1]).toEqual(gym(2))
  })
})

describe('the shared wording', () => {
  it('writes a board as one line, with whose word it is for a screen reader', () => {
    expect(boardLine(board(3, 25))).toBe('MoonBoard 2024 · 25°')
    expect(boardLabel(board(3, 25))).toBe('MoonBoard 2024 · 25°')
    expect(boardLabel(board(3, 25, { state: 'reported' }))).toBe('MoonBoard 2024 · 25°. Reported by a climber')
    expect(REPORTED_BY_CLIMBER).toBe('Reported by a climber')
  })

  it('normalises hold-set ids: whole numbers, sorted, no repeats', () => {
    expect(normaliseHoldSetIds([6, 5, 6, 1.5, '7', null])).toEqual([5, 6])
    expect(normaliseHoldSetIds(new Set([3, 1]))).toEqual([1, 3])
  })
})

describe('a gym’s boards', () => {
  it('are empty for a gym with none, and each board type is counted once', () => {
    expect(gymBoards(gym(1))).toEqual([])
    expect(hasBoards(gym(1))).toBe(false)
    expect(gymLayoutIds(gym(1))).toEqual([])
    const tilting = gym(1, { boards: [board(3, 40), board(3, 25), board(5, 40)] })
    expect(hasBoards(tilting)).toBe(true)
    expect(gymLayoutIds(tilting)).toEqual([3, 5])
  })
})

describe('boardHoldSetNames', () => {
  it('names the hold sets from the registry and leaves out an id the board lacks', () => {
    expect(boardHoldSetNames(board(5, 40, { holdSets: [17, 18, 99] }))).toEqual(['Hold Set A', 'Hold Set B'])
    expect(boardHoldSetNames(board(5, 40))).toEqual([])
  })
})
