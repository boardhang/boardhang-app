import { useRef, useState } from 'react'
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Gym } from '../gyms/gymsStore'
import { FakeMap } from '../test/fakeMapLibre'

// A stand-in for MapLibre: jsdom has no WebGL (see test/fakeMapLibre.ts).
const h = vi.hoisted(() => ({ loadMapLibre: vi.fn() }))
vi.mock('../gyms/mapLibre', () => ({
  loadMapLibre: () => h.loadMapLibre(),
  MAP_STYLE_LIGHT: 'light-style',
  MAP_STYLE_DARK: 'dark-style',
}))

import { GYM_PICKER_LIMIT, GymPicker } from './GymPicker'

const IKSU: Gym = { id: 'gym-0003', name: 'IKSU Sport', city: 'Umeå', country: 'Sweden', lat: 63.818, lng: 20.318 }
const ROCK: Gym = { id: 'gym-0007', name: 'Rock & Klätter', city: 'Umeå', country: 'Sweden', lat: 63.8, lng: 20.3 }
const KARBIN: Gym = {
  id: 'gym-0002',
  name: 'Karbin',
  city: 'Stockholm',
  country: 'Sweden',
  lat: 59.34,
  lng: 18.05,
  boards: [{ layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' }],
}
const REPORTED: Gym = {
  id: 'gym-0006',
  name: 'Klatreverket',
  city: 'Oslo',
  country: 'Norway',
  lat: 59.95,
  lng: 10.78,
  state: 'reported',
  boards: [{ layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019', state: 'reported' }],
}
/** Two boards, the first one a climber's report. */
const BLOC: Gym = {
  id: 'gym-0009',
  name: 'Blocschokolade',
  city: 'Trier',
  country: 'Germany',
  lat: 49.75,
  lng: 6.64,
  boards: [
    { layoutId: 4, angle: 25, boardName: 'MoonBoard Masters 2017', state: 'reported' },
    { layoutId: 5, angle: 40, boardName: 'MoonBoard Masters 2019' },
  ],
}
const GYMS = [IKSU, ROCK, KARBIN, REPORTED]

// history.back() is mocked: jsdom's real traversal is async and would fire stray popstates
// into later tests (see useHistoryBackClose.test.ts).
let getCurrentPosition: ReturnType<typeof vi.fn>
const originalGeo = Object.getOwnPropertyDescriptor(navigator, 'geolocation')

beforeEach(() => {
  vi.spyOn(window.history, 'back').mockImplementation(() => {})
  FakeMap.last = null
  h.loadMapLibre.mockReset().mockResolvedValue({ Map: FakeMap })
  getCurrentPosition = vi.fn()
  Object.defineProperty(navigator, 'geolocation', { value: { getCurrentPosition }, configurable: true })
})
afterEach(() => {
  vi.restoreAllMocks()
  window.history.replaceState({}, '')
  if (originalGeo) Object.defineProperty(navigator, 'geolocation', originalGeo)
  else delete (navigator as { geolocation?: unknown }).geolocation
})

/** The picker behind a row button, as the setup page mounts it. */
function Harness({ gyms = GYMS, loading = false, onPick = () => {} }: { gyms?: Gym[]; loading?: boolean; onPick?: (gym: Gym) => void }) {
  const [open, setOpen] = useState(false)
  const row = useRef<HTMLButtonElement>(null)
  return (
    <>
      <button ref={row} type="button" onClick={() => setOpen(true)}>
        Choose a gym
      </button>
      <GymPicker open={open} onOpenChange={setOpen} gyms={gyms} loading={loading} onPick={onPick} returnFocusTo={row} />
    </>
  )
}

// `hidden`: while the sheet is open the page behind it is hidden from assistive tech.
const row = () => screen.getByRole('button', { name: 'Choose a gym', hidden: true })

async function openPicker(props: Parameters<typeof Harness>[0] = {}) {
  render(<Harness {...props} />)
  fireEvent.click(row())
  return within(await screen.findByRole('dialog', { name: 'Which gym?' }))
}

const searchBox = () => screen.getByRole('searchbox', { name: 'Search a gym or a city' })
const type = (text: string) => fireEvent.change(searchBox(), { target: { value: text } })
const results = () => screen.queryAllByRole('button').filter((b) => b.hasAttribute('data-gym'))

describe('GymPicker', () => {
  it('opens on a prompt to type, with no list', async () => {
    const sheet = await openPicker()
    expect(sheet.getByText('Type the name of a gym or a city.')).toBeInTheDocument()
    expect(results()).toHaveLength(0)
  })

  it('finds the Umeå gyms for "umea"', async () => {
    await openPicker()
    type('umea')
    expect(results().map((b) => b.getAttribute('data-gym'))).toEqual(['gym-0003', 'gym-0007'])
    expect(screen.queryByText('Type the name of a gym or a city.')).toBeNull()
  })

  it('shows a match’s listed setup when it has one, and whose word it is', async () => {
    await openPicker()
    type('karbin')
    expect(results()[0]).toHaveAccessibleName('Karbin, Stockholm, Sweden. MoonBoard 2024 · 25°')
    type('klatreverket')
    expect(results()[0]).toHaveAccessibleName(
      'Klatreverket, Oslo, Norway. MoonBoard Masters 2019 · 40°. Reported by a climber',
    )
    type('iksu')
    expect(results()[0]).toHaveAccessibleName('IKSU Sport, Umeå, Sweden')
  })

  it('gives each board of a match a line of its own', async () => {
    await openPicker({ gyms: [...GYMS, BLOC] })
    type('blocschokolade')
    expect(results()[0]).toHaveAccessibleName(
      'Blocschokolade, Trier, Germany. MoonBoard Masters 2017 · 25°. Reported by a climber. MoonBoard Masters 2019 · 40°',
    )
    const lines = [...results()[0].querySelectorAll('span.text-xs')].map((line) => line.textContent)
    expect(lines).toEqual([
      'Trier, Germany',
      'MoonBoard Masters 2017 · 25° · Reported by a climber',
      'MoonBoard Masters 2019 · 40°',
    ])
  })

  it('says that only listed gyms can be chosen when nothing matches', async () => {
    const sheet = await openPicker()
    type('zzzz')
    expect(results()).toHaveLength(0)
    expect(sheet.getByText('No gym matches. Only gyms on the list can be chosen')).toBeInTheDocument()
  })

  it('shows placeholders while the list loads', async () => {
    const sheet = await openPicker({ gyms: [], loading: true })
    expect(sheet.getAllByTestId('gym-picker-placeholder').length).toBeGreaterThan(0)
    expect(sheet.queryByText('Type the name of a gym or a city.')).toBeNull()
    type('umea')
    expect(sheet.getAllByTestId('gym-picker-placeholder').length).toBeGreaterThan(0)
    expect(sheet.queryByText(/No gym matches/)).toBeNull()
  })

  it('cuts a long list of matches and says so', async () => {
    const many: Gym[] = Array.from({ length: GYM_PICKER_LIMIT + 5 }, (_, i) => ({
      id: `gym-1${String(i).padStart(3, '0')}`,
      name: `Sydney Wall ${i}`,
      city: 'Sydney',
      country: 'Australia',
      lat: -33.87,
      lng: 151.2,
    }))
    const sheet = await openPicker({ gyms: many })
    type('sydney')
    expect(results()).toHaveLength(GYM_PICKER_LIMIT)
    expect(sheet.getByText(`Showing the first ${GYM_PICKER_LIMIT}. Keep typing to narrow the list.`)).toBeInTheDocument()
  })

  it('hands the picked gym over and closes', async () => {
    const onPick = vi.fn()
    await openPicker({ onPick })
    type('iksu')
    fireEvent.click(results()[0])
    expect(onPick).toHaveBeenCalledWith(IKSU)
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
  })

  it('starts each visit with an empty search', async () => {
    await openPicker()
    type('umea')
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    fireEvent.click(row())
    await screen.findByRole('dialog', { name: 'Which gym?' })
    expect(searchBox()).toHaveValue('')
    expect(results()).toHaveLength(0)
  })

  it('moves focus to the search field on open and back to the row on close', async () => {
    await openPicker()
    await waitFor(() => expect(searchBox()).toHaveFocus())
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    await waitFor(() => expect(row()).toHaveFocus())
  })

  it('has a search field that does not zoom the page on an iPhone', async () => {
    await openPicker()
    expect(searchBox().className).toMatch(/\btext-base\b/)
    expect(searchBox().className).toMatch(/\bmd:text-sm\b/)
  })

  it('takes one history entry while open, and Back closes it', async () => {
    const before = window.history.length
    await openPicker()
    expect(window.history.state?.gymPicker).toBe(true)
    expect(window.history.length).toBe(before + 1)

    // Back: the entry under the sheet's does not carry its key.
    act(() => {
      window.history.replaceState({ ...window.history.state, gymPicker: undefined }, '')
      window.dispatchEvent(new PopStateEvent('popstate'))
    })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
  })

  it('pops its own history entry when it is closed from its own controls', async () => {
    await openPicker()
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(window.history.back).toHaveBeenCalledTimes(1))
  })
})

describe('GymPicker on the map', () => {
  const views = () => within(screen.getByRole('group', { name: 'Show the gyms as' }))
  const viewButton = (name: 'List' | 'Map') => views().getByRole('button', { name })
  const mapRegion = () => screen.queryByRole('region', { name: /Map of gyms/ })
  const pinIds = (map: FakeMap) => map.sources.get('gyms')!.data.features.map((f) => f.properties.id).sort()
  const selectedPin = (map: FakeMap) => {
    const filter = map.setFilter.mock.calls.filter(([layer]) => layer === 'gym-selected').at(-1)?.[1] as unknown[]
    return (filter?.at(-1) as unknown[] | undefined)?.at(-1)
  }
  const tap = (map: FakeMap, gym: Gym) =>
    act(() => map.fire(`click:gym-pins-${gym.boards ? 'filled' : 'hollow'}`, { features: [{ properties: { id: gym.id } }] }))
  const TAP_HINT = 'Tap a gym on the map.'

  /** Switch the open sheet to the map and wait for the map and its style. */
  async function showMap() {
    fireEvent.click(viewButton('Map'))
    await waitFor(() => expect(FakeMap.last).not.toBeNull())
    const map = FakeMap.last!
    act(() => {
      map.fire('style.load')
      map.fire('load')
    })
    return map
  }

  async function openOnMap(props: Parameters<typeof Harness>[0] = {}) {
    const sheet = await openPicker(props)
    const map = await showMap()
    return { sheet, map }
  }

  it('opens on the list, with a "List" and "Map" switch next to the search box and no map loaded', async () => {
    await openPicker()
    expect(views().getAllByRole('button').map((b) => b.getAttribute('aria-label'))).toEqual(['List', 'Map'])
    expect(viewButton('List')).toHaveAttribute('aria-pressed', 'true')
    expect(viewButton('Map')).toHaveAttribute('aria-pressed', 'false')
    expect(searchBox().parentElement).toContainElement(screen.getByRole('group', { name: 'Show the gyms as' }))
    expect(mapRegion()).toBeNull()
    expect(h.loadMapLibre).not.toHaveBeenCalled()
  })

  it('shows every gym on a map that starts over Europe, and asks for no position', async () => {
    const { sheet, map } = await openOnMap()
    expect(viewButton('Map')).toHaveAttribute('aria-pressed', 'true')
    expect(viewButton('List')).toHaveAttribute('aria-pressed', 'false')
    expect(mapRegion()).not.toBeNull()
    expect(map.options.center).toEqual([10, 50])
    expect(map.options.zoom).toBe(3.3)
    expect(pinIds(map)).toEqual(GYMS.map((gym) => gym.id).sort())
    // A gym with a board has a filled pin, one without a hollow one.
    const setup = Object.fromEntries(map.sources.get('gyms')!.data.features.map((f) => [f.properties.id, f.properties.setup]))
    expect(setup[KARBIN.id]).toBe(true)
    expect(setup[IKSU.id]).toBe(false)
    expect(sheet.getByText(TAP_HINT)).toBeInTheDocument()
    // The list and its prompt are not there.
    expect(sheet.queryByText('Type the name of a gym or a city.')).toBeNull()
    expect(results()).toHaveLength(0)
    // No position: not asked for, and no dot for it.
    expect(getCurrentPosition).not.toHaveBeenCalled()
    expect(map.sources.get('me')!.data.features).toHaveLength(0)
    expect(map.flyTo).not.toHaveBeenCalled()
    expect(map.fitBounds).not.toHaveBeenCalled()
  })

  it('keeps the map’s drags from the sheet’s swipe to close', async () => {
    await openOnMap()
    expect(mapRegion()!.closest('[data-base-ui-swipe-ignore]')).not.toBeNull()
    // The header, with the handle to swipe by, is outside it.
    expect(searchBox().closest('[data-base-ui-swipe-ignore]')).toBeNull()
  })

  it('narrows the pins to the matches of a search and fits the map to them, no closer than zoom 12', async () => {
    const { sheet, map } = await openOnMap()
    type('umea')
    await waitFor(() => expect(pinIds(map)).toEqual([IKSU.id, ROCK.id]))
    expect(map.fitBounds).toHaveBeenCalledTimes(1)
    const [[sw, ne], options] = map.fitBounds.mock.calls[0] as [[number, number][], { maxZoom: number }]
    expect(sw).toEqual([ROCK.lng, ROCK.lat])
    expect(ne).toEqual([IKSU.lng, IKSU.lat])
    expect(options.maxZoom).toBe(12)
    expect(sheet.getByText(TAP_HINT)).toBeInTheDocument()
    // One match: still no closer than that.
    type('karbin')
    await waitFor(() => expect(pinIds(map)).toEqual([KARBIN.id]))
    expect(map.fitBounds).toHaveBeenCalledTimes(2)
    expect(map.fitBounds.mock.calls[1][0]).toEqual([
      [KARBIN.lng, KARBIN.lat],
      [KARBIN.lng, KARBIN.lat],
    ])
    expect((map.fitBounds.mock.calls[1][1] as { maxZoom: number }).maxZoom).toBe(12)
    // Cleared: every gym again, and the map stays where it is.
    type('')
    await waitFor(() => expect(pinIds(map)).toHaveLength(GYMS.length))
    expect(map.fitBounds).toHaveBeenCalledTimes(2)
  })

  it('says so when a search has no match, with no pins and no move', async () => {
    const { sheet, map } = await openOnMap()
    type('zzzz')
    await waitFor(() => expect(pinIds(map)).toEqual([]))
    expect(sheet.getByText('No gym matches.')).toBeInTheDocument()
    expect(sheet.queryByText(TAP_HINT)).toBeNull()
    expect(map.fitBounds).not.toHaveBeenCalled()
  })

  it('a tap on a pin shows the gym in a card and does not pick it', async () => {
    const onPick = vi.fn()
    const { sheet, map } = await openOnMap({ onPick })
    tap(map, KARBIN)
    expect(sheet.getByText('Karbin')).toBeInTheDocument()
    expect(sheet.getByText('Stockholm, Sweden')).toBeInTheDocument()
    expect(sheet.getByText('MoonBoard 2024 · 25°')).toBeInTheDocument()
    expect(sheet.getByRole('button', { name: 'Choose' })).toBeInTheDocument()
    expect(sheet.queryByText(TAP_HINT)).toBeNull()
    expect(onPick).not.toHaveBeenCalled()
    expect(screen.getByRole('dialog', { name: 'Which gym?' })).toBeInTheDocument()
    // Its pin gets the ring.
    await waitFor(() => expect(selectedPin(map)).toBe(KARBIN.id))

    // Another pin: the card changes to it. A gym with no board says so.
    tap(map, IKSU)
    expect(sheet.getByText('IKSU Sport')).toBeInTheDocument()
    expect(sheet.getByText('Umeå, Sweden')).toBeInTheDocument()
    expect(sheet.getByText('No board listed yet')).toBeInTheDocument()
    expect(sheet.queryByText('Karbin')).toBeNull()
    expect(sheet.getAllByRole('button', { name: 'Choose' })).toHaveLength(1)
    expect(onPick).not.toHaveBeenCalled()
  })

  it('the card names every board of a gym with several', async () => {
    const { sheet, map } = await openOnMap({ gyms: [...GYMS, BLOC] })
    tap(map, BLOC)
    expect(sheet.getByText('Blocschokolade')).toBeInTheDocument()
    expect(sheet.getByText('MoonBoard Masters 2017 · 25°')).toBeInTheDocument()
    expect(sheet.getByText('MoonBoard Masters 2019 · 40°')).toBeInTheDocument()
    expect(sheet.queryByText('No board listed yet')).toBeNull()
  })

  it('"Choose" on the card hands the gym over and closes', async () => {
    const onPick = vi.fn()
    const { sheet, map } = await openOnMap({ onPick })
    tap(map, REPORTED)
    expect(sheet.getByText('MoonBoard Masters 2019 · 40°')).toBeInTheDocument()
    fireEvent.click(sheet.getByRole('button', { name: 'Choose' }))
    expect(onPick).toHaveBeenCalledTimes(1)
    expect(onPick).toHaveBeenCalledWith(REPORTED)
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    await waitFor(() => expect(row()).toHaveFocus())
  })

  it('drops the card when a search no longer shows that gym, and shows it again when it does', async () => {
    const { sheet, map } = await openOnMap()
    tap(map, KARBIN)
    type('umea')
    expect(sheet.queryByRole('button', { name: 'Choose' })).toBeNull()
    expect(sheet.getByText(TAP_HINT)).toBeInTheDocument()
    await waitFor(() => expect(selectedPin(map)).toBe(''))
    type('stockholm')
    expect(sheet.getByText('Karbin')).toBeInTheDocument()
    expect(sheet.getByRole('button', { name: 'Choose' })).toBeInTheDocument()
  })

  it('keeps the search when switching between the map and the list', async () => {
    const { map } = await openOnMap()
    type('umea')
    await waitFor(() => expect(pinIds(map)).toEqual([IKSU.id, ROCK.id]))
    fireEvent.click(viewButton('List'))
    expect(mapRegion()).toBeNull()
    expect(searchBox()).toHaveValue('umea')
    expect(results().map((b) => b.getAttribute('data-gym'))).toEqual([IKSU.id, ROCK.id])
    expect(screen.queryByText(TAP_HINT)).toBeNull()
  })

  it('opens on the list again on the next visit, with the search and the tapped gym cleared', async () => {
    const { map } = await openOnMap()
    type('sweden')
    tap(map, KARBIN)
    expect(screen.getByRole('button', { name: 'Choose' })).toBeInTheDocument()
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())

    fireEvent.click(row())
    const sheet = within(await screen.findByRole('dialog', { name: 'Which gym?' }))
    expect(viewButton('List')).toHaveAttribute('aria-pressed', 'true')
    expect(mapRegion()).toBeNull()
    expect(searchBox()).toHaveValue('')
    expect(sheet.getByText('Type the name of a gym or a city.')).toBeInTheDocument()
    // On the map again: every gym, and no card left from the last visit.
    FakeMap.last = null
    const next = await showMap()
    expect(next).not.toBe(map)
    expect(pinIds(next)).toHaveLength(GYMS.length)
    expect(sheet.queryByRole('button', { name: 'Choose' })).toBeNull()
    expect(sheet.getByText(TAP_HINT)).toBeInTheDocument()
  })

  it('opens on the list again after a gym was chosen from the map', async () => {
    const { sheet, map } = await openOnMap()
    tap(map, KARBIN)
    fireEvent.click(sheet.getByRole('button', { name: 'Choose' }))
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    fireEvent.click(row())
    await screen.findByRole('dialog', { name: 'Which gym?' })
    expect(viewButton('List')).toHaveAttribute('aria-pressed', 'true')
    expect(mapRegion()).toBeNull()
  })

  it('shows a placeholder for the map while the list loads, and loads no map', async () => {
    const sheet = await openPicker({ gyms: [], loading: true })
    fireEvent.click(viewButton('Map'))
    expect(viewButton('Map')).toHaveAttribute('aria-pressed', 'true')
    const area = document.querySelector('[data-base-ui-swipe-ignore]')!
    expect(area.querySelector('[data-slot="skeleton"]')).not.toBeNull()
    expect(mapRegion()).toBeNull()
    expect(h.loadMapLibre).not.toHaveBeenCalled()
    expect(sheet.queryByText(TAP_HINT)).toBeNull()
    expect(sheet.queryByText('No gym matches.')).toBeNull()
    // The list's own placeholders are not what shows here.
    expect(sheet.queryByTestId('gym-picker-placeholder')).toBeNull()
  })

  it('shows the list and says the map needs a connection when the map cannot load', async () => {
    h.loadMapLibre.mockReset().mockRejectedValue(new Error('offline'))
    const onPick = vi.fn()
    const sheet = await openPicker({ onPick })
    fireEvent.click(viewButton('Map'))
    expect(await sheet.findByRole('status')).toHaveTextContent('The map needs a connection. You can still search the list.')
    expect(mapRegion()).toBeNull()
    expect(sheet.getByText('Type the name of a gym or a city.')).toBeInTheDocument()
    expect(sheet.queryByText(TAP_HINT)).toBeNull()
    // The list works as ever.
    type('iksu')
    fireEvent.click(results()[0])
    expect(onPick).toHaveBeenCalledWith(IKSU)
  })

  it('says the same when the map’s style cannot load', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true })
    try {
      const sheet = await openPicker()
      fireEvent.click(viewButton('Map'))
      await waitFor(() => expect(FakeMap.last).not.toBeNull())
      act(() => {
        FakeMap.last!.fire('error')
        vi.runAllTimers()
      })
      expect(await sheet.findByRole('status')).toHaveTextContent('The map needs a connection.')
      expect(FakeMap.last!.remove).toHaveBeenCalled()
    } finally {
      vi.useRealTimers()
    }
  })
})
