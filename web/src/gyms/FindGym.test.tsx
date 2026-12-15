import { act, fireEvent, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { renderWithRouter } from '../test/renderWithRouter'
import { getAddedBoardIds } from '../board/boardStore'
import { resetGymsStore, type Gym } from './gymsStore'

// ── A stand-in for MapLibre: jsdom has no WebGL ────────────────────────────────────────
type Handler = (event: Record<string, unknown>) => void

type Feature = { properties: Record<string, unknown> }
interface FakeSource {
  data: { features: Feature[] }
  setData: ReturnType<typeof vi.fn>
  getClusterLeaves: ReturnType<typeof vi.fn>
  getClusterChildren: ReturnType<typeof vi.fn>
  getClusterExpansionZoom: ReturnType<typeof vi.fn>
}

class FakeMap {
  static last: FakeMap | null = null
  options: { center: [number, number]; zoom: number; style: string }
  handlers = new Map<string, Handler[]>()
  sources = new Map<string, FakeSource>()
  layers = new Map<string, unknown>()
  center = { lat: 0, lng: 0 }
  zoom = 0
  /** The clusters drawn now, as `querySourceFeatures` gives them. None unless a test says so. */
  clusters: Feature[] = []
  /** Resolvers of `once(type)` promises still waiting. */
  waiting = new Map<string, (() => void)[]>()
  flyTo = vi.fn()
  fitBounds = vi.fn()
  easeTo = vi.fn()
  setStyle = vi.fn()
  setFilter = vi.fn()
  remove = vi.fn()
  touchZoomRotate = { disableRotation: () => {} }

  constructor(options: FakeMap['options']) {
    this.options = options
    this.center = { lat: options.center[1], lng: options.center[0] }
    this.zoom = options.zoom
    FakeMap.last = this
  }
  on(type: string, a: unknown, b?: unknown) {
    const key = typeof a === 'string' ? `${type}:${a}` : type
    const handler = (typeof a === 'function' ? a : b) as Handler
    this.handlers.set(key, [...(this.handlers.get(key) ?? []), handler])
  }
  once(type: string) {
    return new Promise<void>((resolve) => this.waiting.set(type, [...(this.waiting.get(type) ?? []), resolve]))
  }
  fire(key: string, event: Record<string, unknown> = {}) {
    for (const handler of this.handlers.get(key) ?? []) handler(event)
    for (const resolve of this.waiting.get(key) ?? []) resolve()
    this.waiting.delete(key)
  }
  addSource(id: string, spec: { data: never }) {
    const source: FakeSource = {
      data: spec.data,
      setData: vi.fn((data: never) => void (source.data = data)),
      getClusterLeaves: vi.fn(async () => []),
      getClusterChildren: vi.fn(async () => []),
      getClusterExpansionZoom: vi.fn(async () => 0),
    }
    this.sources.set(id, source)
  }
  querySourceFeatures() {
    return this.clusters
  }
  getZoom() {
    return this.zoom
  }
  getSource(id: string) {
    return this.sources.get(id)
  }
  addLayer(layer: { id: string }) {
    this.layers.set(layer.id, layer)
  }
  getLayer(id: string) {
    return this.layers.get(id)
  }
  getCenter() {
    return this.center
  }
  getCanvas() {
    return { style: {} }
  }
}

const h = vi.hoisted(() => ({ loadMapLibre: vi.fn() }))
vi.mock('./mapLibre', () => ({
  loadMapLibre: () => h.loadMapLibre(),
  MAP_STYLE_LIGHT: 'light-style',
  MAP_STYLE_DARK: 'dark-style',
}))

// No Supabase here: the list comes from the static file, as in a build with no credentials.
// The live read, the saved copy and the fallbacks are covered in gymsStore.test.ts.
vi.mock('../supabase/client', () => ({ supabase: null, isConfigured: false }))

// ── The gym list ───────────────────────────────────────────────────────────────────────
// The one gym whose board nobody has told us: it is in the list, and not on this page.
const KLATTER: Gym = { id: 'gym-0001', name: 'Klättercentret', city: 'Stockholm', country: 'Sweden', lat: 59.299, lng: 17.991, led: true }
const KARBIN: Gym = {
  id: 'gym-0002',
  name: 'Karbin',
  city: 'Stockholm',
  country: 'Sweden',
  lat: 59.34,
  lng: 18.05,
  led: true,
  layoutId: 3,
  angle: 25,
  boardName: 'MoonBoard 2024',
}
const IKSU: Gym = {
  id: 'gym-0003',
  name: 'IKSU Sport',
  city: 'Umeå',
  country: 'Sweden',
  lat: 63.818,
  lng: 20.318,
  layoutId: 3,
  angle: 40,
  boardName: 'MoonBoard 2024',
}
const OSLO: Gym = {
  id: 'gym-0004',
  name: 'Oslo Klatresenter',
  city: 'Oslo',
  country: 'Norway',
  lat: 59.93,
  lng: 10.76,
  led: false,
  layoutId: 5,
  angle: 40,
  boardName: 'MoonBoard Masters 2019',
}
const SCHOOL: Gym = {
  id: 'gym-0005',
  name: 'The School Room',
  city: 'Sheffield',
  country: 'United Kingdom',
  lat: 53.386,
  lng: -1.476,
  layoutId: 5,
  angle: 25,
  boardName: 'MoonBoard Masters 2019',
}
// Enough far-away gyms that the strip's 20-card limit matters.
const FILLER: Gym[] = Array.from({ length: 25 }, (_, i) => ({
  id: `gym-01${String(i).padStart(2, '0')}`,
  name: `Sydney Wall ${i}`,
  city: 'Sydney',
  country: 'Australia',
  lat: -33.87 - i / 100,
  lng: 151.2,
  layoutId: 2,
  angle: 40,
  boardName: 'MoonBoard 2016',
}))
const GYMS = [KLATTER, KARBIN, IKSU, OSLO, SCHOOL, ...FILLER]
/** The gyms the page shows: those whose board is known. */
const SHOWN = GYMS.filter((gym) => gym !== KLATTER)
// A setup a climber reported: the board is known, and it is not the admin's word.
const REPORTED: Gym = {
  id: 'gym-0006',
  name: 'Klatreverket',
  city: 'Oslo',
  country: 'Norway',
  lat: 59.95,
  lng: 10.78,
  state: 'reported',
  layoutId: 3,
  angle: 40,
  boardName: 'MoonBoard 2024',
  holdSets: [5, 6],
}

function respondWith(make: () => Promise<Response> | Response) {
  const fetchMock = vi.fn(async () => make())
  vi.stubGlobal('fetch', fetchMock)
  return fetchMock
}
const json = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })

let getCurrentPosition: ReturnType<typeof vi.fn>
const originalGeo = Object.getOwnPropertyDescriptor(navigator, 'geolocation')

beforeEach(() => {
  localStorage.clear()
  window.dispatchEvent(new StorageEvent('storage')) // reset the boardStore snapshot
  resetGymsStore()
  FakeMap.last = null
  h.loadMapLibre.mockReset().mockResolvedValue({ Map: FakeMap })
  respondWith(() => json(GYMS))
  getCurrentPosition = vi.fn()
  Object.defineProperty(navigator, 'geolocation', { value: { getCurrentPosition }, configurable: true })
})

afterEach(() => {
  vi.unstubAllGlobals()
  if (originalGeo) Object.defineProperty(navigator, 'geolocation', originalGeo)
  else delete (navigator as { geolocation?: unknown }).geolocation
})

const searchBox = () => screen.getByRole('searchbox', { name: /Search a gym/ })
// `hidden`: while a gym's sheet is open the page behind it is hidden from assistive tech.
const cards = () => screen.queryAllByRole('button', { hidden: true }).filter((b) => b.hasAttribute('data-gym'))
const cardNames = () => cards().map((b) => b.getAttribute('aria-label')!.split(',')[0])
const card = (gym: Gym) => cards().find((b) => b.getAttribute('data-gym') === gym.id)!
const pinIds = (map: FakeMap) => map.sources.get('gyms')!.data.features.map((f) => f.properties.id).sort()

/** Render the page and wait for the list and the map's style. */
async function open(path = '/boards/find') {
  const utils = renderWithRouter(path)
  await waitFor(() => expect(cards().length).toBeGreaterThan(0))
  await waitFor(() => expect(FakeMap.last).not.toBeNull())
  const map = FakeMap.last!
  act(() => map.fire('style.load'))
  return { ...utils, map }
}

const moveTo = (map: FakeMap, lat: number, lng: number, byUser = true) =>
  act(() => {
    map.center = { lat, lng }
    map.fire('moveend', byUser ? { originalEvent: {} } : {})
  })

describe('the route', () => {
  it('renders with no board added and is not sent to the first-run page', async () => {
    expect(getAddedBoardIds()).toEqual([])
    const { router } = await open()
    expect(router.state.location.pathname).toBe('/boards/find')
    expect(screen.getByRole('heading', { name: 'Find a gym' })).toBeInTheDocument()
    expect(screen.queryByRole('heading', { name: 'Add your first board' })).toBeNull()
  })

  it('disables the search box and shows placeholders while the list loads', async () => {
    let release: (r: Response) => void = () => {}
    respondWith(() => new Promise<Response>((resolve) => (release = resolve)))
    renderWithRouter('/boards/find')
    expect(await screen.findAllByTestId('gym-card-placeholder')).toHaveLength(3)
    expect(searchBox()).toBeDisabled()
    expect(cards()).toHaveLength(0)
    await act(async () => release(json(GYMS)))
    await waitFor(() => expect(searchBox()).toBeEnabled())
    expect(screen.queryByTestId('gym-card-placeholder')).toBeNull()
  })

  it('says so and offers a retry when the list fails to load', async () => {
    const fetchMock = respondWith(() => new Response('nope', { status: 500 }))
    renderWithRouter('/boards/find')
    expect(await screen.findByText('The list of gyms could not load. Check your connection.')).toBeInTheDocument()
    expect(cards()).toHaveLength(0)
    fetchMock.mockImplementation(async () => json(GYMS))
    fireEvent.click(screen.getByRole('button', { name: 'Try again' }))
    await waitFor(() => expect(cards().length).toBeGreaterThan(0))
    expect(screen.queryByText(/could not load/)).toBeNull()
  })

  it('treats the app’s own HTML as a failed load, not an empty list', async () => {
    respondWith(() => new Response('<!doctype html><html></html>', { headers: { 'Content-Type': 'text/html' } }))
    renderWithRouter('/boards/find')
    expect(await screen.findByText(/could not load/)).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Try again' })).toBeInTheDocument()
  })
})

describe('cards and search', () => {
  it('shows the 20 gyms nearest the view, with each gym’s state', async () => {
    await open()
    expect(cards()).toHaveLength(20)
    // The default view is over Europe, so the four European gyms lead.
    expect(cardNames().slice(0, 4).sort()).toEqual(['IKSU Sport', 'Karbin', 'Oslo Klatresenter', 'The School Room'])
    expect(card(KARBIN)).toHaveAccessibleName('Karbin, Stockholm, Sweden. MoonBoard 2024 · 25°')
    expect(card(KARBIN)).toHaveTextContent('MoonBoard 2024 · 25°')
  })

  it('finds gyms by city, without case or accents', async () => {
    await open()
    fireEvent.change(searchBox(), { target: { value: 'sweden' } })
    expect(cardNames().sort()).toEqual(['IKSU Sport', 'Karbin'])
    fireEvent.change(searchBox(), { target: { value: 'umea' } })
    expect(cardNames()).toEqual(['IKSU Sport'])
    fireEvent.change(searchBox(), { target: { value: 'NORWAY' } })
    expect(cardNames()).toEqual(['Oslo Klatresenter'])
  })

  it('shows every match of a search, past the 20-card limit, and restores the nearest 20 when cleared', async () => {
    await open()
    fireEvent.change(searchBox(), { target: { value: 'sydney' } })
    expect(cards()).toHaveLength(25)
    fireEvent.change(searchBox(), { target: { value: '' } })
    expect(cards()).toHaveLength(20)
  })

  it('says so when nothing matches, with a way to clear the search', async () => {
    await open()
    fireEvent.change(searchBox(), { target: { value: 'zzzz' } })
    expect(screen.getByText('No gym matches “zzzz”.')).toBeInTheDocument()
    expect(cards()).toHaveLength(0)
    fireEvent.click(screen.getByRole('button', { name: 'Clear search' }))
    expect(cards()).toHaveLength(20)
    expect(searchBox()).toHaveValue('')
  })
})

describe('filters', () => {
  const filter = (name: RegExp) => within(screen.getByRole('group', { name: 'Filters' })).getByRole('button', { name })

  it('offers one filter per board some gym has, most gyms first, with "Masters" left out of the name', async () => {
    await open()
    const names = within(screen.getByRole('group', { name: 'Filters' }))
      .getAllByRole('button')
      .map((b) => b.textContent?.trim())
    expect(names).toEqual(['MoonBoard 2016 25', 'MoonBoard 2024 2', 'MoonBoard 2019 2'])
    expect(screen.queryByRole('button', { name: /LED/ })).toBeNull()
  })

  it('a board filter narrows the cards and the pins to gyms with that board; two boards show either', async () => {
    const { map } = await open()
    fireEvent.click(filter(/MoonBoard 2024/))
    expect(filter(/MoonBoard 2024/)).toHaveAttribute('aria-pressed', 'true')
    expect(cardNames().sort()).toEqual(['IKSU Sport', 'Karbin'])
    await waitFor(() => expect(pinIds(map)).toEqual(['gym-0002', 'gym-0003']))
    fireEvent.click(filter(/MoonBoard 2019/))
    expect(cardNames().sort()).toEqual(['IKSU Sport', 'Karbin', 'Oslo Klatresenter', 'The School Room'])
    fireEvent.click(filter(/MoonBoard 2024/))
    fireEvent.click(filter(/MoonBoard 2019/))
    expect(cards()).toHaveLength(20)
    await waitFor(() => expect(pinIds(map)).toHaveLength(SHOWN.length))
  })

  it('combines with the search, and says so when nothing is left', async () => {
    await open()
    fireEvent.click(filter(/MoonBoard 2019/))
    fireEvent.change(searchBox(), { target: { value: 'sweden' } })
    expect(screen.getByText('No gym matches “sweden” with these filters.')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Clear search and filters' }))
    expect(cards()).toHaveLength(20)
    expect(searchBox()).toHaveValue('')
    expect(filter(/MoonBoard 2019/)).toHaveAttribute('aria-pressed', 'false')

    fireEvent.click(filter(/MoonBoard 2019/))
    fireEvent.change(searchBox(), { target: { value: 'norway' } })
    expect(cardNames()).toEqual(['Oslo Klatresenter'])
  })
})

describe('the map', () => {
  it('gets one source with a feature per gym whose board is known', async () => {
    const { map } = await open()
    const features = map.sources.get('gyms')!.data.features
    expect(pinIds(map)).toEqual(SHOWN.map((gym) => gym.id).sort())
    expect(features.every((f) => f.properties.setup === true)).toBe(true)
    expect([...map.layers.keys()]).toEqual(
      expect.arrayContaining(['gym-clusters', 'gym-pins-hollow', 'gym-pins-filled', 'gym-selected']),
    )
  })

  it('says the map needs a connection when the library cannot load; search and cards still work', async () => {
    h.loadMapLibre.mockReset().mockRejectedValue(new Error('offline'))
    renderWithRouter('/boards/find')
    expect(await screen.findByText(/The map needs a connection/)).toBeInTheDocument()
    expect(screen.queryByRole('region', { name: /Map of gyms/ })).toBeNull()
    expect(cards()).toHaveLength(20)
    fireEvent.change(searchBox(), { target: { value: 'sweden' } })
    expect(cardNames().sort()).toEqual(['IKSU Sport', 'Karbin'])
  })

  it('says the same when the map style cannot load', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      renderWithRouter('/boards/find')
      await waitFor(() => expect(FakeMap.last).not.toBeNull())
      act(() => {
        FakeMap.last!.fire('error')
        vi.runAllTimers()
      })
      expect(await screen.findByText(/The map needs a connection/)).toBeInTheDocument()
      expect(FakeMap.last!.remove).toHaveBeenCalled()
    } finally {
      vi.useRealTimers()
    }
  })

  it('re-sorts the strip to the gyms nearest the new centre when the map stops', async () => {
    const { map } = await open()
    moveTo(map, -33.9, 151.2)
    expect(cardNames()[0]).toMatch(/^Sydney Wall/)
    expect(cardNames()).not.toContain('Karbin')
    moveTo(map, 63.8, 20.3)
    expect(cardNames()[0]).toBe('IKSU Sport')
  })

  it('does not re-sort while the strip is being touched', async () => {
    const { map } = await open()
    const before = cardNames()
    const strip = card(KARBIN).parentElement!
    fireEvent.touchStart(strip)
    moveTo(map, -33.9, 151.2)
    expect(cardNames()).toEqual(before)
    // A swipe that turns into a scroll cancels the pointer, not the touch: still held.
    fireEvent.pointerCancel(strip)
    moveTo(map, -33.9, 151.2)
    expect(cardNames()).toEqual(before)
    // Letting go applies the centre that arrived meanwhile.
    fireEvent.touchEnd(strip)
    expect(cardNames()[0]).toMatch(/^Sydney Wall/)
  })

  it('narrows the pins to the matches of a search and fits the map to them', async () => {
    const { map } = await open()
    fireEvent.change(searchBox(), { target: { value: 'sweden' } })
    await waitFor(() => expect(pinIds(map)).toEqual(['gym-0002', 'gym-0003']))
    expect(map.fitBounds).toHaveBeenCalled()
    const [sw, ne] = map.fitBounds.mock.calls.at(-1)![0] as [number, number][]
    expect(sw).toEqual([KARBIN.lng, KARBIN.lat])
    expect(ne).toEqual([IKSU.lng, IKSU.lat])
  })

  it('starts on the view a region link names', async () => {
    const { map } = await open('/boards/find?ll=59.33,18.06&z=10')
    expect(map.options.center).toEqual([18.06, 59.33])
    expect(map.options.zoom).toBe(10)
    // The strip follows: Stockholm's gym is nearest.
    expect(cardNames()[0]).toBe('Karbin')
  })

  it('flies to a gym when its card is picked, and keeps that card first until the user pans', async () => {
    const { map } = await open()
    fireEvent.click(card(SCHOOL))
    expect(map.flyTo).toHaveBeenCalledWith(expect.objectContaining({ center: [SCHOOL.lng, SCHOOL.lat] }))
    // The flight's own move-end is not the user's: the picked card stays first.
    moveTo(map, 63.8, 20.3, false)
    expect(cardNames()[0]).toBe('The School Room')
  })
})

describe('a gym a climber reported', () => {
  const filter = (name: RegExp) => within(screen.getByRole('group', { name: 'Filters' })).getByRole('button', { name })
  beforeEach(() => {
    respondWith(() => json([...GYMS, REPORTED]))
  })

  it('says so on its card, next to the board', async () => {
    await open()
    expect(card(REPORTED)).toHaveAccessibleName('Klatreverket, Oslo, Norway. MoonBoard 2024 · 40°. Reported by a climber')
    expect(card(REPORTED)).toHaveTextContent('MoonBoard 2024 · 40°')
    expect(card(REPORTED)).toHaveTextContent('Reported by a climber')
    expect(card(KARBIN)).not.toHaveTextContent('Reported by a climber')
  })

  it('has a filled pin', async () => {
    const { map } = await open()
    const feature = map.sources.get('gyms')!.data.features.find((f) => f.properties.id === REPORTED.id)
    expect(feature?.properties.setup).toBe(true)
  })

  it('counts under its board filter and passes it', async () => {
    await open()
    expect(filter(/MoonBoard 2024/)).toHaveTextContent('MoonBoard 2024 3')
    fireEvent.click(filter(/MoonBoard 2024/))
    expect(cardNames().sort()).toEqual(['IKSU Sport', 'Karbin', 'Klatreverket'])
  })

  it('has a sheet with the setup, "Reported by a climber" and "Open this board"', async () => {
    await open()
    fireEvent.click(card(REPORTED))
    const sheet = await screen.findByRole('dialog', { name: 'Klatreverket' })
    expect(sheet).toHaveTextContent('MoonBoard 2024')
    expect(sheet).toHaveTextContent('Set at 40°')
    expect(sheet).toHaveTextContent('Hold sets: Hold Set D, Hold Set E')
    expect(sheet).toHaveTextContent('Reported by a climber')
    expect(within(sheet).getByRole('button', { name: 'Open this board' })).toBeInTheDocument()
  })
})

describe('a gym whose board is not known', () => {
  const nearMe = () => screen.getByRole('button', { name: /Near me|Locating/ })
  // Nearer to a user in Reykjavik than any gym with a board.
  const REYKJAVIK: Gym = { id: 'gym-0007', name: 'Klifurhúsið', city: 'Reykjavik', country: 'Iceland', lat: 64.13, lng: -21.9, led: true }

  it('has no card and no pin', async () => {
    const { map } = await open()
    expect(cardNames()).not.toContain('Klättercentret')
    expect(pinIds(map)).not.toContain(KLATTER.id)
    // Not hidden behind the 20-card limit either: a search shows every match.
    fireEvent.change(searchBox(), { target: { value: 'sweden' } })
    expect(cardNames().sort()).toEqual(['IKSU Sport', 'Karbin'])
  })

  it('is not found by a search, by name or by city', async () => {
    await open()
    fireEvent.change(searchBox(), { target: { value: 'klattercentret' } })
    expect(cards()).toHaveLength(0)
    expect(screen.getByText('No gym matches “klattercentret”.')).toBeInTheDocument()
    fireEvent.change(searchBox(), { target: { value: 'stockholm' } })
    expect(cardNames()).toEqual(['Karbin'])
  })

  it('has no legend to explain it, and no card says "Not confirmed"', async () => {
    await open()
    expect(screen.queryByText('Board known')).toBeNull()
    expect(screen.queryByText(/Not\s+confirmed/)).toBeNull()
  })

  it('does not count for Near me', async () => {
    respondWith(() => json([...GYMS, REYKJAVIK]))
    const { map } = await open()
    fireEvent.click(nearMe())
    act(() => getCurrentPosition.mock.calls.at(-1)![0]({ coords: { latitude: 64.14, longitude: -21.94 } }))
    // The gym next door is not on the map, so the nearest is Sheffield, far away.
    expect(map.flyTo).not.toHaveBeenCalled()
    const [sw, ne] = map.fitBounds.mock.calls.at(-1)![0] as [number, number][]
    expect(sw).toEqual([-21.94, SCHOOL.lat])
    expect(ne).toEqual([SCHOOL.lng, 64.14])
    expect(cardNames()).not.toContain('Klifurhúsið')
  })

  it('still opens its sheet from a link, centred on it, with no card or pin behind', async () => {
    const { router, map } = await open('/boards/find?gym=gym-0001')
    const sheet = await screen.findByRole('dialog', { name: 'Klättercentret' })
    expect(sheet).toHaveTextContent('Not confirmed')
    expect(map.options.center).toEqual([KLATTER.lng, KLATTER.lat])
    expect(cards().length).toBeGreaterThan(0)
    expect(cardNames()).not.toContain('Klättercentret')
    expect(pinIds(map)).not.toContain(KLATTER.id)
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(router.state.location.pathname).toBe('/boards/find')
    expect(router.state.location.search).not.toHaveProperty('gym')
  })
})

describe('scrolling the cards', () => {
  const SETTLE_MS = 140
  const strip = () => card(KARBIN).parentElement!
  const hasRing = (gym: Gym) => card(gym).className.split(' ').includes('ring-2')
  const selectedPin = (map: FakeMap) => {
    const filter = map.setFilter.mock.calls.filter(([layer]) => layer === 'gym-selected').at(-1)?.[1] as unknown[]
    return (filter?.at(-1) as unknown[] | undefined)?.at(-1)
  }
  /** Lay the cards out as if the strip had been scrolled until this gym's card is in the
   *  middle. jsdom has no layout: every box is zero, so the strip's middle is x = 0. */
  const putInMiddle = (gym: Gym) => {
    const at = cards().findIndex((b) => b.getAttribute('data-gym') === gym.id)
    cards().forEach((b, i) => {
      const left = (i - at) * 250 - 120
      b.getBoundingClientRect = () => ({ left, width: 240, right: left + 240, top: 0, bottom: 0, height: 0, x: left, y: 0, toJSON: () => ({}) })
    })
  }
  /** The strip stops scrolling, and the map's look for a cluster answers. */
  const settle = async (ms = SETTLE_MS) => {
    await act(async () => {
      await vi.advanceTimersByTimeAsync(ms)
    })
  }
  /** The user scrolls the strip with the wheel until this gym's card is in the middle. */
  const scrollTo = async (gym: Gym) => {
    putInMiddle(gym)
    fireEvent.wheel(strip())
    fireEvent.scroll(strip())
    await settle()
  }

  beforeEach(() => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
  })
  afterEach(() => {
    vi.useRealTimers()
  })

  it('moves the map to the card in the middle once the strip settles, at the zoom the map has', async () => {
    const { map } = await open()
    putInMiddle(IKSU)
    fireEvent.wheel(strip())
    fireEvent.scroll(strip())
    // Still scrolling: each scroll event starts the wait again.
    await settle(SETTLE_MS - 40)
    fireEvent.scroll(strip())
    await settle(SETTLE_MS - 40)
    expect(map.easeTo).not.toHaveBeenCalled()
    expect(hasRing(IKSU)).toBe(false)
    await settle(40)
    expect(map.easeTo).toHaveBeenCalledTimes(1)
    expect(map.easeTo).toHaveBeenCalledWith({ center: [IKSU.lng, IKSU.lat], duration: 500 })
    expect(map.flyTo).not.toHaveBeenCalled()
    // The card and its pin are marked like a selected gym's, with no sheet open.
    expect(hasRing(IKSU)).toBe(true)
    expect(cards().filter((b) => b.className.split(' ').includes('ring-2'))).toHaveLength(1)
    await waitFor(() => expect(selectedPin(map)).toBe(IKSU.id))
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('counts a scroll after a touch, a mouse press or a key on the strip', async () => {
    const { map } = await open()
    const inputs = [
      [OSLO, () => fireEvent.touchMove(strip())],
      [IKSU, () => fireEvent.mouseDown(strip())],
      [KARBIN, () => fireEvent.keyDown(card(KARBIN), { key: 'ArrowRight' })],
    ] as const
    for (const [gym, input] of inputs) {
      putInMiddle(gym)
      input()
      fireEvent.scroll(strip())
      await settle()
      expect(map.easeTo).toHaveBeenLastCalledWith({ center: [gym.lng, gym.lat], duration: 500 })
    }
    expect(map.easeTo).toHaveBeenCalledTimes(3)
  })

  it('does not move the map again for the card it is already on', async () => {
    const { map } = await open()
    await scrollTo(IKSU)
    await scrollTo(IKSU)
    expect(map.easeTo).toHaveBeenCalledTimes(1)
  })

  it('does not re-sort the cards when that map move ends; a pan by the user clears the mark and re-sorts', async () => {
    const { map } = await open()
    const before = cardNames()
    expect(before[0]).not.toBe('IKSU Sport')
    await scrollTo(IKSU)
    moveTo(map, IKSU.lat, IKSU.lng, false)
    expect(cardNames()).toEqual(before)
    expect(hasRing(IKSU)).toBe(true)

    moveTo(map, -33.9, 151.2)
    expect(cardNames()[0]).toMatch(/^Sydney Wall/)
    await waitFor(() => expect(selectedPin(map)).toBe(''))
    moveTo(map, 63.8, 20.3)
    expect(cardNames()[0]).toBe('IKSU Sport')
    expect(hasRing(IKSU)).toBe(false)
  })

  it('re-sorts again for a move that is not the strip’s, such as a search fitting the map', async () => {
    const { map } = await open()
    await scrollTo(IKSU)
    fireEvent.change(searchBox(), { target: { value: 'sydney' } })
    fireEvent.change(searchBox(), { target: { value: '' } })
    moveTo(map, -33.9, 151.2, false)
    expect(cardNames()[0]).toMatch(/^Sydney Wall/)
  })

  it('does nothing for a scroll with no recent input from the user', async () => {
    const { map } = await open()
    const before = cardNames()
    putInMiddle(IKSU)
    // The strip scrolled by itself: a sheet opened, or the cards were re-sorted.
    fireEvent.scroll(strip())
    await settle(1000)
    expect(map.easeTo).not.toHaveBeenCalled()
    // The user's last input on the strip was too long ago.
    fireEvent.wheel(strip())
    await settle(3001)
    fireEvent.scroll(strip())
    await settle(1000)
    expect(map.easeTo).not.toHaveBeenCalled()
    expect(hasRing(IKSU)).toBe(false)
    expect(cardNames()).toEqual(before)
  })

  it('zooms in only as far as it takes to lift the pin out of a cluster', async () => {
    const { map } = await open()
    const source = map.sources.get('gyms')!
    // Cluster 1 holds other gyms; cluster 2 holds IKSU inside its child cluster 3.
    map.clusters = [{ properties: { cluster_id: 1, point_count: 4 } }, { properties: { cluster_id: 2, point_count: 3 } }]
    source.getClusterLeaves.mockImplementation(async (id: number) => (id === 1 ? [{ properties: { id: OSLO.id } }] : [{ properties: { id: IKSU.id } }]))
    source.getClusterChildren.mockImplementation(async (id: number) =>
      id === 2 ? [{ properties: { id: KARBIN.id } }, { properties: { cluster_id: 3 } }] : [{ properties: { id: IKSU.id } }],
    )
    source.getClusterExpansionZoom.mockImplementation(async (id: number) => (id === 2 ? 5 : 8))
    await scrollTo(IKSU)
    expect(map.easeTo).toHaveBeenCalledTimes(1)
    expect(map.easeTo).toHaveBeenCalledWith({ center: [IKSU.lng, IKSU.lat], zoom: 8, duration: 500 })

    // Already closer than that: the map keeps its zoom.
    map.zoom = 11
    await scrollTo(OSLO)
    await scrollTo(IKSU)
    expect(map.easeTo).toHaveBeenLastCalledWith({ center: [IKSU.lng, IKSU.lat], duration: 500 })
  })

  it('looks for a cluster again where the map comes to rest, when none was known before the move', async () => {
    const { map } = await open()
    const source = map.sources.get('gyms')!
    await scrollTo(IKSU)
    expect(map.easeTo).toHaveBeenCalledTimes(1)
    // The tiles around the gym are in now, and its pin is in a cluster there.
    map.clusters = [{ properties: { cluster_id: 2, point_count: 2 } }]
    source.getClusterLeaves.mockResolvedValue([{ properties: { id: IKSU.id } }])
    source.getClusterChildren.mockResolvedValue([{ properties: { id: IKSU.id } }])
    source.getClusterExpansionZoom.mockResolvedValue(6)
    act(() => map.fire('idle'))
    await settle(0)
    expect(map.easeTo).toHaveBeenCalledTimes(2)
    expect(map.easeTo).toHaveBeenLastCalledWith({ center: [IKSU.lng, IKSU.lat], zoom: 6, duration: 500 })
  })

  it('leaves the ring on the open sheet’s gym', async () => {
    const { map } = await open()
    act(() => map.fire('click:gym-pins-filled', { features: [{ properties: { id: KARBIN.id } }] }))
    await screen.findByRole('dialog', { name: 'Karbin' })
    await scrollTo(IKSU)
    expect(hasRing(KARBIN)).toBe(true)
    expect(hasRing(IKSU)).toBe(false)
    expect(selectedPin(map)).toBe(KARBIN.id)
  })

  it('keeps the mark on a pin picked afterwards when its sheet closes, not on the card scrolled to before', async () => {
    const { map } = await open()
    await scrollTo(IKSU)
    await waitFor(() => expect(selectedPin(map)).toBe(IKSU.id))
    act(() => map.fire('click:gym-pins-filled', { features: [{ properties: { id: OSLO.id } }] }))
    await screen.findByRole('dialog', { name: 'Oslo Klatresenter' })
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    await waitFor(() => expect(selectedPin(map)).toBe(OSLO.id))
    expect(cardNames()[0]).toBe('Oslo Klatresenter')
    expect(hasRing(OSLO)).toBe(true)
    expect(hasRing(IKSU)).toBe(false)
  })
})

describe('the gym sheet', () => {
  it('opens for a card, and Back closes it and stays on the page', async () => {
    const { router } = await open()
    fireEvent.click(card(KARBIN))
    const sheet = await screen.findByRole('dialog', { name: 'Karbin' })
    expect(sheet).toHaveTextContent('MoonBoard 2024')
    expect(router.state.location.search).toMatchObject({ gym: 'gym-0002' })
    act(() => router.history.back())
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(router.state.location.pathname).toBe('/boards/find')
    expect(router.state.location.search).not.toHaveProperty('gym')
  })

  it('opens for a pin tapped on the map', async () => {
    const { map } = await open()
    act(() => map.fire('click:gym-pins-filled', { features: [{ properties: { id: 'gym-0002' } }] }))
    const sheet = await screen.findByRole('dialog', { name: 'Karbin' })
    expect(within(sheet).getByRole('button', { name: 'Open this board' })).toBeInTheDocument()
    // The ring moves to the selected gym's pin.
    await waitFor(() => expect(map.setFilter).toHaveBeenCalledWith('gym-selected', expect.arrayContaining([['==', ['get', 'id'], 'gym-0002']])))
  })

  it('opens cold from a link, centred on the gym, and closing leaves the plain map', async () => {
    const { router, map } = await open('/boards/find?gym=gym-0002')
    expect(await screen.findByRole('dialog', { name: 'Karbin' })).toBeInTheDocument()
    expect(map.options.center).toEqual([KARBIN.lng, KARBIN.lat])
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    // Still in the app, on the map page, with the gym gone from the URL.
    expect(router.state.location.pathname).toBe('/boards/find')
    expect(router.state.location.search).not.toHaveProperty('gym')
    expect(cards().length).toBeGreaterThan(0)
  })

  it('centres on the gym when a link names both a gym and a region', async () => {
    const { map } = await open('/boards/find?gym=gym-0005&ll=59.33,18.06&z=10')
    expect(map.options.center).toEqual([SCHOOL.lng, SCHOOL.lat])
    expect(map.options.zoom).toBe(13)
  })

  it('opens the plain map for an unknown gym id: no sheet, no error', async () => {
    const { router } = await open('/boards/find?gym=gym-9999')
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(screen.queryByRole('alert')).toBeNull()
    expect(cards()).toHaveLength(20)
    expect(router.state.location.pathname).toBe('/boards/find')
  })

  it('goes back over its own entry when reopened by Forward, leaving no duplicate map entry', async () => {
    const { router } = renderWithRouter('/logbook')
    await act(() => router.navigate({ to: '/boards/find' }))
    await waitFor(() => expect(cards().length).toBeGreaterThan(0))
    fireEvent.click(card(KARBIN))
    await screen.findByRole('dialog', { name: 'Karbin' })
    act(() => router.history.back())
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    act(() => router.history.forward())
    await screen.findByRole('dialog', { name: 'Karbin' })
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(router.state.location.pathname).toBe('/boards/find')
    // One Back now leaves the map page: there is a single plain entry, not two.
    act(() => router.history.back())
    await waitFor(() => expect(router.state.location.pathname).toBe('/logbook'))
  })

  it('moves focus to the search box when the closed gym’s card is no longer in the strip', async () => {
    // A gym whose board is not known has no card: its sheet opens from a link only.
    await open('/boards/find?gym=gym-0001')
    await screen.findByRole('dialog', { name: 'Klättercentret' })
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    await waitFor(() => expect(searchBox()).toHaveFocus())
  })

  it('keeps a gym picked on the map first and marked after its sheet closes, with focus on its card', async () => {
    const { map } = await open()
    // A pin far outside the 20 nearest cards.
    act(() => map.fire('click:gym-pins-filled', { features: [{ properties: { id: FILLER[24].id } }] }))
    await screen.findByRole('dialog', { name: FILLER[24].name })
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(cardNames()[0]).toBe(FILLER[24].name)
    expect(card(FILLER[24]).className.split(' ')).toContain('ring-2')
    await waitFor(() => expect(card(FILLER[24])).toHaveFocus())
    // A pan by the user lets it go.
    moveTo(map, 50, 10)
    expect(cardNames()).not.toContain(FILLER[24].name)
  })

  it('returns focus to the gym’s card when the sheet closes', async () => {
    await open()
    fireEvent.click(card(IKSU))
    await screen.findByRole('dialog', { name: 'IKSU Sport' })
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    await waitFor(() => expect(card(IKSU)).toHaveFocus())
  })
})

describe('Near me', () => {
  const nearMe = () => screen.getByRole('button', { name: /Near me|Locating/ })
  const succeed = (lat: number, lng: number) =>
    act(() => getCurrentPosition.mock.calls.at(-1)![0]({ coords: { latitude: lat, longitude: lng } }))
  const fail = (code: number) => act(() => getCurrentPosition.mock.calls.at(-1)![1]({ code }))

  it('never asks for the location on load', async () => {
    await open()
    expect(getCurrentPosition).not.toHaveBeenCalled()
  })

  it('is disabled while it waits, then centres on the user with the nearest gym first and distances shown', async () => {
    const { map } = await open()
    fireEvent.click(nearMe())
    expect(getCurrentPosition).toHaveBeenCalledTimes(1)
    expect(nearMe()).toBeDisabled()
    expect(nearMe()).toHaveTextContent('Locating…')
    succeed(59.33, 18.06)
    expect(nearMe()).toBeEnabled()
    expect(map.flyTo).toHaveBeenCalledWith(expect.objectContaining({ center: [18.06, 59.33] }))
    expect(cardNames()[0]).toBe('Karbin')
    expect(card(KARBIN)).toHaveTextContent(/1\.\d km/)
    await waitFor(() => expect(map.sources.get('me')!.data.features).toHaveLength(1))
  })

  it('fits the user and the nearest gym together when the user is far from every gym', async () => {
    const { map } = await open()
    fireEvent.click(nearMe())
    succeed(64.14, -21.94) // Reykjavik: Sheffield is the nearest, well over 200 km away
    expect(map.flyTo).not.toHaveBeenCalled()
    const [sw, ne] = map.fitBounds.mock.calls.at(-1)![0] as [number, number][]
    expect(sw).toEqual([-21.94, SCHOOL.lat])
    expect(ne).toEqual([SCHOOL.lng, 64.14])
  })

  it.each([
    [1, /will not ask again/],
    [2, /could not work out where it is/],
    [3, /took too long/],
  ])('shows its own message for error code %i', async (code, text) => {
    await open()
    fireEvent.click(nearMe())
    fail(code)
    expect(screen.getByRole('alert')).toHaveTextContent(text)
    expect(nearMe()).toBeEnabled()
  })

  it('shows the denial again on a second tap, without throwing', async () => {
    await open()
    fireEvent.click(nearMe())
    fail(1)
    fireEvent.click(nearMe())
    fail(1)
    expect(screen.getByRole('alert')).toHaveTextContent(/will not ask again/)
  })

  it('says so when the browser cannot share a location at all', async () => {
    Object.defineProperty(navigator, 'geolocation', { value: undefined, configurable: true })
    await open()
    fireEvent.click(nearMe())
    expect(screen.getByRole('alert')).toHaveTextContent(/cannot share a location/)
  })
})
