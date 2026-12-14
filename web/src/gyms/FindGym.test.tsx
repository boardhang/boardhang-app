import { act, fireEvent, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { renderWithRouter } from '../test/renderWithRouter'
import { getAddedBoardIds } from '../board/boardStore'
import { resetGymsStore, type Gym } from './gymsStore'

// ── A stand-in for MapLibre: jsdom has no WebGL ────────────────────────────────────────
type Handler = (event: Record<string, unknown>) => void

class FakeMap {
  static last: FakeMap | null = null
  options: { center: [number, number]; zoom: number; style: string }
  handlers = new Map<string, Handler[]>()
  sources = new Map<string, { data: { features: { properties: Record<string, unknown> }[] }; setData: ReturnType<typeof vi.fn> }>()
  layers = new Map<string, unknown>()
  center = { lat: 0, lng: 0 }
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
    FakeMap.last = this
  }
  on(type: string, a: unknown, b?: unknown) {
    const key = typeof a === 'string' ? `${type}:${a}` : type
    const handler = (typeof a === 'function' ? a : b) as Handler
    this.handlers.set(key, [...(this.handlers.get(key) ?? []), handler])
  }
  fire(key: string, event: Record<string, unknown> = {}) {
    for (const handler of this.handlers.get(key) ?? []) handler(event)
  }
  addSource(id: string, spec: { data: never }) {
    const source = { data: spec.data, setData: vi.fn((data: never) => void (source.data = data)) }
    this.sources.set(id, source)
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
const IKSU: Gym = { id: 'gym-0003', name: 'IKSU Sport', city: 'Umeå', country: 'Sweden', lat: 63.818, lng: 20.318 }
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
const SCHOOL: Gym = { id: 'gym-0005', name: 'The School Room', city: 'Sheffield', country: 'United Kingdom', lat: 53.386, lng: -1.476 }
// Enough far-away gyms that the strip's 20-card limit matters.
const FILLER: Gym[] = Array.from({ length: 25 }, (_, i) => ({
  id: `gym-01${String(i).padStart(2, '0')}`,
  name: `Sydney Wall ${i}`,
  city: 'Sydney',
  country: 'Australia',
  lat: -33.87 - i / 100,
  lng: 151.2,
}))
const GYMS = [KLATTER, KARBIN, IKSU, OSLO, SCHOOL, ...FILLER]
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
    // The default view is over Europe, so the five European gyms lead.
    expect(cardNames().slice(0, 5).sort()).toEqual(['IKSU Sport', 'Karbin', 'Klättercentret', 'Oslo Klatresenter', 'The School Room'])
    expect(card(KLATTER)).toHaveAccessibleName('Klättercentret, Stockholm, Sweden. Not confirmed')
    expect(card(KARBIN)).toHaveAccessibleName('Karbin, Stockholm, Sweden. MoonBoard 2024 · 25°')
    expect(card(KARBIN)).toHaveTextContent('MoonBoard 2024 · 25°')
  })

  it('finds gyms by city, without case or accents', async () => {
    await open()
    fireEvent.change(searchBox(), { target: { value: 'stockholm' } })
    expect(cardNames().sort()).toEqual(['Karbin', 'Klättercentret'])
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
  const pinIds = (map: FakeMap) => map.sources.get('gyms')!.data.features.map((f) => f.properties.id).sort()

  it('offers LED and one filter per board some gym has', async () => {
    await open()
    const names = within(screen.getByRole('group', { name: 'Filters' }))
      .getAllByRole('button')
      .map((b) => b.textContent?.trim())
    expect(names).toEqual(['LED lights', 'MoonBoard 2024 1', 'MoonBoard Masters 2019 1'])
  })

  it('LED narrows the cards and the pins to gyms the list says have lights', async () => {
    const { map } = await open()
    fireEvent.click(filter(/LED lights/))
    expect(filter(/LED lights/)).toHaveAttribute('aria-pressed', 'true')
    expect(cardNames().sort()).toEqual(['Karbin', 'Klättercentret'])
    await waitFor(() => expect(pinIds(map)).toEqual(['gym-0001', 'gym-0002']))
    fireEvent.click(filter(/LED lights/))
    expect(cards()).toHaveLength(20)
    await waitFor(() => expect(pinIds(map)).toHaveLength(GYMS.length))
  })

  it('a board filter shows only gyms confirmed to have that board; two boards show either', async () => {
    const { map } = await open()
    fireEvent.click(filter(/MoonBoard 2024/))
    expect(cardNames()).toEqual(['Karbin'])
    await waitFor(() => expect(pinIds(map)).toEqual(['gym-0002']))
    fireEvent.click(filter(/Masters 2019/))
    expect(cardNames().sort()).toEqual(['Karbin', 'Oslo Klatresenter'])
  })

  it('combines with LED and with the search, and says so when nothing is left', async () => {
    await open()
    fireEvent.click(filter(/Masters 2019/))
    fireEvent.click(filter(/LED lights/))
    expect(screen.getByText('No gym matches these filters.')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Clear search and filters' }))
    expect(cards()).toHaveLength(20)
    expect(filter(/LED lights/)).toHaveAttribute('aria-pressed', 'false')

    fireEvent.click(filter(/LED lights/))
    fireEvent.change(searchBox(), { target: { value: 'oslo' } })
    expect(screen.getByText('No gym matches “oslo” with these filters.')).toBeInTheDocument()
  })
})

describe('the map', () => {
  it('gets one source with a feature per gym, each marked as having a setup or not', async () => {
    const { map } = await open()
    const features = map.sources.get('gyms')!.data.features
    expect(features).toHaveLength(GYMS.length)
    const setup = Object.fromEntries(features.map((f) => [f.properties.id, f.properties.setup]))
    expect(setup['gym-0002']).toBe(true)
    expect(setup['gym-0001']).toBe(false)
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
    fireEvent.change(searchBox(), { target: { value: 'stockholm' } })
    expect(cardNames().sort()).toEqual(['Karbin', 'Klättercentret'])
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
    const strip = card(KLATTER).parentElement!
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
    fireEvent.change(searchBox(), { target: { value: 'stockholm' } })
    await waitFor(() =>
      expect(map.sources.get('gyms')!.data.features.map((f) => f.properties.id).sort()).toEqual(['gym-0001', 'gym-0002']),
    )
    expect(map.fitBounds).toHaveBeenCalled()
    const [sw, ne] = map.fitBounds.mock.calls.at(-1)![0] as [number, number][]
    expect(sw).toEqual([17.991, 59.299])
    expect(ne).toEqual([18.05, 59.34])
  })

  it('starts on the view a region link names', async () => {
    const { map } = await open('/boards/find?ll=59.33,18.06&z=10')
    expect(map.options.center).toEqual([18.06, 59.33])
    expect(map.options.zoom).toBe(10)
    // The strip follows: Stockholm's gyms are nearest.
    expect(cardNames().slice(0, 2).sort()).toEqual(['Karbin', 'Klättercentret'])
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
    expect(filter(/MoonBoard 2024/)).toHaveTextContent('MoonBoard 2024 2')
    fireEvent.click(filter(/MoonBoard 2024/))
    expect(cardNames().sort()).toEqual(['Karbin', 'Klatreverket'])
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

describe('the gym sheet', () => {
  it('opens for a card, and Back closes it and stays on the page', async () => {
    const { router } = await open()
    fireEvent.click(card(KLATTER))
    const sheet = await screen.findByRole('dialog', { name: 'Klättercentret' })
    expect(sheet).toHaveTextContent('Not confirmed')
    expect(router.state.location.search).toMatchObject({ gym: 'gym-0001' })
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
    fireEvent.click(card(KLATTER))
    await screen.findByRole('dialog', { name: 'Klättercentret' })
    act(() => router.history.back())
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    act(() => router.history.forward())
    await screen.findByRole('dialog', { name: 'Klättercentret' })
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(router.state.location.pathname).toBe('/boards/find')
    // One Back now leaves the map page: there is a single plain entry, not two.
    act(() => router.history.back())
    await waitFor(() => expect(router.state.location.pathname).toBe('/logbook'))
  })

  it('moves focus to the search box when the closed gym’s card is no longer in the strip', async () => {
    const { map } = await open()
    // A pin far outside the 20 nearest cards.
    act(() => map.fire('click:gym-pins-hollow', { features: [{ properties: { id: FILLER[24].id } }] }))
    await screen.findByRole('dialog', { name: FILLER[24].name })
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    await waitFor(() => expect(searchBox()).toHaveFocus())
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
