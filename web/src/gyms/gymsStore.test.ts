import { act, renderHook, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  ensureGymsLoaded,
  GYMS_SAVED_KEY,
  gymHoldSetNames,
  hasSetup,
  isReported,
  normaliseHoldSetIds,
  REPORTED_BY_CLIMBER,
  resetGymsStore,
  retryGyms,
  setGymSetup,
  setupLine,
  useGyms,
  type Gym,
} from './gymsStore'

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
  led: null,
  state: 'unconfirmed',
  layout_id: null,
  angle: null,
  hold_sets: null,
  ...over,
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

const MISSING_TABLE = { message: 'relation "public.gyms" does not exist', code: '42P01' }

/** Put a last-good copy on the device, as an earlier visit would have. */
const save = (list: Gym[]) => localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: 1, gyms: list }))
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
    expect(h.calls.select[0]).toBe('id,name,city,country,lat,lng,website,led,state,layout_id,angle,hold_sets')
  })

  it('maps each state to the shape the static file has', async () => {
    h.pages = [
      [
        row(1, { website: 'https://example.com', led: true }),
        row(2, { state: 'confirmed', layout_id: 3, angle: 25, led: false }),
        row(3, { state: 'reported', layout_id: 5, angle: 40, hold_sets: [19, 17, 17] }),
        row(4, { state: 'closed', layout_id: 3, angle: 40 }),
        row(5, { state: 'reported', layout_id: 99, angle: 40, hold_sets: [1] }),
        row(6, { state: 'confirmed', layout_id: 3, angle: 40, hold_sets: [] }),
      ],
    ]
    staticFile(gyms(6))
    const hook = await load('loaded', 5)
    await waitFor(() => expect(saved()).not.toBeNull())
    const [plain, confirmed, reported, unknownBoard, noSets] = hook.result.current.gyms
    expect(plain).toEqual({ ...gym(1), website: 'https://example.com', led: true })
    expect(confirmed).toEqual({ ...gym(2), led: false, layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' })
    expect(reported).toEqual({
      ...gym(3),
      state: 'reported',
      layoutId: 5,
      angle: 40,
      boardName: 'MoonBoard Masters 2019',
      holdSets: [17, 19],
    })
    // A closed gym is left out. A board the app does not have is shown as no setup.
    expect(unknownBoard).toEqual(gym(5))
    expect(noSets).toEqual({ ...gym(6), layoutId: 3, angle: 40, boardName: 'MoonBoard 2024' })

    expect(hasSetup(plain) || isReported(plain)).toBe(false)
    expect([hasSetup(confirmed), isReported(confirmed)]).toEqual([true, false])
    expect([hasSetup(reported), isReported(reported)]).toEqual([true, true])
    expect(hasSetup(unknownBoard)).toBe(false)
  })

  it('replaces the saved copy when it is good', async () => {
    save(gyms(4))
    h.pages = [[...rows(4), row(5, { state: 'reported', layout_id: 3, angle: 40 })]]
    const hook = await load('loaded', 5)
    expect(saved()).toEqual(hook.result.current.gyms)
    expect(saved()?.[4]).toMatchObject({ state: 'reported', boardName: 'MoonBoard 2024' })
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

describe('the saved copy', () => {
  it('is ignored when it is not a gym list', async () => {
    localStorage.setItem(GYMS_SAVED_KEY, '{"v":1,"gyms":[{"id":1}]}')
    h.error = MISSING_TABLE
    staticFile(gyms(2))
    await load('loaded', 2)
    localStorage.setItem(GYMS_SAVED_KEY, 'not json')
    resetGymsStore()
    await load('loaded', 2)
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

describe('setGymSetup', () => {
  it('updates the gym in the list and in the saved copy, and tells subscribers', async () => {
    h.pages = [rows(3)]
    const hook = await load('loaded', 3)
    await waitFor(() => expect(saved()).toHaveLength(3))
    const before = hook.result.current.gyms
    act(() => setGymSetup(id(2), { state: 'reported', layoutId: 3, angle: 25, holdSets: [6, 5] }))
    const after = hook.result.current.gyms
    const reported = { ...gym(2), state: 'reported', layoutId: 3, angle: 25, boardName: 'MoonBoard 2024', holdSets: [5, 6] }
    expect(after).not.toBe(before)
    expect(after[1]).toEqual(reported)
    expect(after[0]).toBe(before[0])
    expect(before[1]).toEqual(gym(2))
    expect(saved()?.[1]).toEqual(reported)

    // The owner confirmed it without hold sets: the reported mark and the old sets go.
    act(() => setGymSetup(id(2), { state: 'confirmed', layoutId: 5, angle: 40, holdSets: null }))
    const confirmed = { ...gym(2), layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' }
    expect(hook.result.current.gyms[1]).toEqual(confirmed)
    expect(saved()?.[1]).toEqual(confirmed)
  })

  it('leaves a device with no saved copy without one', async () => {
    h.error = MISSING_TABLE
    staticFile(gyms(3))
    const hook = await load('loaded', 3)
    act(() => setGymSetup(id(1), { state: 'reported', layoutId: 3, angle: 40 }))
    expect(isReported(hook.result.current.gyms[0])).toBe(true)
    expect(saved()).toBeNull()
  })

  it('does nothing for an unknown gym, an unknown board or a list that is not loaded', async () => {
    expect(() => setGymSetup(id(1), { state: 'reported', layoutId: 3, angle: 40 })).not.toThrow()
    h.pages = [rows(3)]
    const hook = await load('loaded', 3)
    const before = hook.result.current.gyms
    act(() => setGymSetup('gym-9999', { state: 'reported', layoutId: 3, angle: 40 }))
    act(() => setGymSetup(id(1), { state: 'reported', layoutId: 99, angle: 40 }))
    expect(hook.result.current.gyms).toBe(before)
  })
})

describe('a setup set while a live read is in flight', () => {
  const REPORT = { state: 'reported', layoutId: 3, angle: 25 } as const
  const reported = { ...gym(2), state: 'reported', layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' }

  it('outlives that read, in the list and in the saved copy, until a later read answers', async () => {
    save(gyms(3))
    let release = () => {}
    h.hold = new Promise<void>((resolve) => (release = resolve))
    h.pages = [rows(3)] // as the table was before the report
    const hook = await load('loaded', 3)
    act(() => setGymSetup(id(2), REPORT))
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

  it('shows on a list that loads after it was set', async () => {
    h.hold = new Promise<void>(() => {})
    staticFile(gyms(3))
    setGymSetup(id(2), REPORT)
    const hook = await load('loaded', 3)
    expect(hook.result.current.gyms[1]).toEqual(reported)
    expect(saved()).toBeNull()
  })

  it('is forgotten by a reset', async () => {
    setGymSetup(id(2), REPORT)
    resetGymsStore()
    h.hold = new Promise<void>(() => {})
    staticFile(gyms(3))
    const hook = await load('loaded', 3)
    expect(hook.result.current.gyms[1]).toEqual(gym(2))
  })
})

describe('the shared wording', () => {
  it('writes a setup as one line, and nothing for a gym with none', () => {
    expect(setupLine({ ...gym(1), layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' })).toBe('MoonBoard 2024 · 25°')
    expect(setupLine(gym(1))).toBeNull()
    expect(REPORTED_BY_CLIMBER).toBe('Reported by a climber')
  })

  it('normalises hold-set ids: whole numbers, sorted, no repeats', () => {
    expect(normaliseHoldSetIds([6, 5, 6, 1.5, '7', null])).toEqual([5, 6])
    expect(normaliseHoldSetIds(new Set([3, 1]))).toEqual([1, 3])
  })
})

describe('gymHoldSetNames', () => {
  it('names the hold sets from the registry and leaves out an id the board lacks', () => {
    const at = (holdSets?: number[]) => gym(1, { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019', holdSets })
    expect(gymHoldSetNames(at([17, 18, 99]))).toEqual(['Hold Set A', 'Hold Set B'])
    expect(gymHoldSetNames(at())).toEqual([])
    expect(gymHoldSetNames(gym(1))).toEqual([])
  })
})
