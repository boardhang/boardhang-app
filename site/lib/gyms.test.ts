import { describe, expect, it } from 'vitest'
import {
  appMapGymUrl,
  appMapRegionUrl,
  appMapUrl,
  boardUrl,
  createDirectory,
  directory,
  regionView,
  tellUsHref,
  tellUsLabel,
  type Gym,
} from './gyms'

function gym(n: number, over: Partial<Gym> = {}): Gym {
  return {
    id: `gym-${String(n).padStart(4, '0')}`,
    slug: `gym-${n}`,
    countrySlug: 'sweden',
    citySlug: 'stockholm',
    name: `Gym ${n}`,
    country: 'Sweden',
    city: 'Stockholm',
    lat: 59.3,
    lng: 18,
    address: null,
    website: null,
    led: null,
    state: 'unconfirmed',
    layoutId: null,
    angle: null,
    boardName: null,
    ...over,
  }
}

const confirmed = (n: number, over: Partial<Gym> = {}) =>
  gym(n, { state: 'confirmed', layoutId: 3, angle: 40, boardName: 'MoonBoard 2024', ...over })

describe('createDirectory', () => {
  const dir = createDirectory([
    gym(1),
    confirmed(2),
    gym(3, { state: 'closed' }),
    gym(4, { citySlug: 'umea', city: 'Umeå' }),
    gym(5, { countrySlug: 'norway', country: 'Norway', citySlug: 'oslo', city: 'Oslo', state: 'closed' }),
  ])

  it('groups gyms by country and city, names sorted', () => {
    expect(dir.countries.map((c) => c.name)).toEqual(['Norway', 'Sweden'])
    expect(dir.country('sweden')?.cities.map((c) => c.name)).toEqual(['Stockholm', 'Umeå'])
    expect(dir.city('sweden', 'stockholm')?.path).toBe('/gyms/sweden/stockholm')
  })

  it('leaves closed gyms out of lists and counts but keeps their page', () => {
    expect(dir.listed.map((g) => g.id)).toEqual(['gym-0001', 'gym-0002', 'gym-0004'])
    expect(dir.city('sweden', 'stockholm')?.listed.map((g) => g.id)).toEqual(['gym-0001', 'gym-0002'])
    expect(dir.gym('sweden', 'stockholm', 'gym-3')?.state).toBe('closed')
    expect(dir.country('norway')?.listed).toEqual([])
    expect(dir.city('norway', 'oslo')?.gyms).toHaveLength(1)
  })

  it('finds nothing for an address that is not in the data', () => {
    expect(dir.country('finland')).toBeUndefined()
    expect(dir.city('sweden', 'oslo')).toBeUndefined()
    expect(dir.gym('sweden', 'stockholm', 'nope')).toBeUndefined()
    expect(dir.gym('norway', 'stockholm', 'gym-1')).toBeUndefined()
  })

  it('finds a gym through its frozen slugs after its display city was corrected', () => {
    const moved = createDirectory([gym(1), gym(2), gym(3, { city: 'Solna', name: 'Renamed Gym' })])
    const found = moved.gym('sweden', 'stockholm', 'gym-3')
    expect(found?.city).toBe('Solna')
    expect(moved.gymPath(found as Gym)).toBe('/gyms/sweden/stockholm/gym-3')
    // The page for the address keeps the name most of its gyms carry.
    expect(moved.city('sweden', 'stockholm')?.name).toBe('Stockholm')
    expect(moved.city('sweden', 'solna')).toBeUndefined()
  })
})

describe('the committed list', () => {
  it('gives every gym a page address that finds it again', () => {
    expect(directory.gyms.length).toBeGreaterThan(700)
    for (const g of directory.gyms) {
      expect(directory.gym(g.countrySlug, g.citySlug, g.slug)?.id).toBe(g.id)
    }
  })
})

describe('tellUsHref', () => {
  it('encodes a name with & and non-Latin characters; the subject is the id then the name', () => {
    const href = tellUsHref(gym(7, { name: 'Rock & 闷头 Klättring' }))
    expect(href.startsWith('mailto:hello@boardhang.app?subject=')).toBe(true)
    expect(href).not.toContain('Rock & ')
    const query = new URLSearchParams(href.slice(href.indexOf('?') + 1))
    expect(query.get('subject')).toBe('gym-0007 Rock & 闷头 Klättring')
    expect(query.get('body')).toContain('Gym: Rock & 闷头 Klättring, Stockholm, Sweden (gym-0007)')
    expect([...query.keys()]).toEqual(['subject', 'body'])
  })

  it('does not ask which board a closed gym has', () => {
    const body = new URLSearchParams(tellUsHref(gym(3, { state: 'closed' })).split('?')[1]).get('body')
    expect(body).toContain('(gym-0003)')
    expect(body).not.toContain('Which MoonBoard')
    expect(tellUsLabel(gym(3, { state: 'closed' }))).toBe('Something wrong? Tell us')
  })

  it('reads as a lead on an unconfirmed gym and as a correction on a confirmed one', () => {
    expect(tellUsLabel(gym(1))).toBe('Been here? Tell us which board it has')
    expect(tellUsLabel(confirmed(1))).toBe('Something wrong? Tell us')
  })
})

describe('boardUrl', () => {
  it('omits angle for the default angle and includes it otherwise', () => {
    expect(boardUrl(confirmed(1))).toBe('https://www.boardhang.app/board/3/catalog')
    expect(boardUrl(confirmed(1, { angle: 25 }))).toBe('https://www.boardhang.app/board/3/catalog?angle=25')
  })

  it('is nothing for a gym that is not confirmed', () => {
    expect(boardUrl(gym(1))).toBeNull()
    expect(boardUrl(gym(1, { state: 'closed' }))).toBeNull()
  })
})

describe('map links', () => {
  it('return nothing while the app map is not live', () => {
    expect(appMapUrl(false)).toBeNull()
    expect(appMapGymUrl(gym(1), false)).toBeNull()
    expect(appMapRegionUrl([gym(1)], false)).toBeNull()
  })

  it('are on in this build', () => {
    expect(appMapUrl()).toBe('https://www.boardhang.app/boards/find')
    expect(appMapGymUrl(gym(1))).toBe('https://www.boardhang.app/boards/find?gym=gym-0001')
    expect(appMapRegionUrl([gym(1)])).toMatch(/\/boards\/find\?ll=59\.3,18&z=12$/)
  })

  it('open the map on a gym, or on a region by centre and zoom', () => {
    expect(appMapUrl(true)).toBe('https://www.boardhang.app/boards/find')
    expect(appMapGymUrl(gym(12), true)).toBe('https://www.boardhang.app/boards/find?gym=gym-0012')
    expect(appMapGymUrl(gym(12, { state: 'closed' }), true)).toBeNull()
    expect(appMapRegionUrl([gym(1, { lat: 59.3, lng: 18.06 })], true)).toBe(
      'https://www.boardhang.app/boards/find?ll=59.3,18.06&z=12',
    )
    expect(appMapRegionUrl([], true)).toBeNull()
  })

  it('zooms out as the gyms spread', () => {
    const city = regionView([gym(1, { lat: 59.3, lng: 18.0 }), gym(2, { lat: 59.35, lng: 18.1 })])
    const country = regionView([gym(1, { lat: 55.6, lng: 13.0 }), gym(2, { lat: 67.85, lng: 20.2 })])
    const world = regionView([gym(1, { lat: -37, lng: -122 }), gym(2, { lat: 60, lng: 140 })])
    expect(city.zoom).toBeGreaterThan(country.zoom)
    expect(country.zoom).toBeGreaterThan(world.zoom)
    expect(world.zoom).toBe(1)
    expect(country).toMatchObject({ lat: 61.725, lng: 16.6 })
  })
})
