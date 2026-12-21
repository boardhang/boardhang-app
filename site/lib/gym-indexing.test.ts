import { describe, expect, it } from 'vitest'
import { gymSitemapPaths, isIndexable, robotsFor } from './gym-indexing'
import { createDirectory, type Gym, type GymBoard } from './gyms'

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
    instagram: null,
    led: null,
    state: 'unconfirmed',
    boards: [],
    photos: [],
    ...over,
  }
}

function board(over: Partial<GymBoard> = {}): GymBoard {
  return {
    layoutId: 3,
    angle: 40,
    boardName: 'MoonBoard 2024',
    holdSets: null,
    state: 'confirmed',
    holdSetNames: null,
    ...over,
  }
}

const confirmed = (n: number, over: Partial<Gym> = {}) => gym(n, { state: 'confirmed', boards: [board()], ...over })
const reported = (n: number, over: Partial<Gym> = {}) =>
  gym(n, { state: 'reported', boards: [board({ state: 'reported' })], ...over })
const closed = (n: number, over: Partial<Gym> = {}) => gym(n, { state: 'closed', ...over })

describe('isIndexable, switch on', () => {
  it('indexes the front page, and a country and a city that list a gym', () => {
    expect(isIndexable({ kind: 'front' }, true)).toBe(true)
    expect(isIndexable({ kind: 'country', listedGyms: 1 }, true)).toBe(true)
    expect(isIndexable({ kind: 'city', listedGyms: 1 }, true)).toBe(true)
  })

  it('indexes a confirmed gym only', () => {
    expect(isIndexable({ kind: 'gym', state: 'confirmed' }, true)).toBe(true)
    expect(isIndexable({ kind: 'gym', state: 'unconfirmed' }, true)).toBe(false)
    expect(isIndexable({ kind: 'gym', state: 'closed' }, true)).toBe(false)
  })

  it('does not index a reported gym: a climber said it, the owner has not checked it', () => {
    expect(isIndexable({ kind: 'gym', state: 'reported' }, true)).toBe(false)
    expect(isIndexable({ kind: 'gym', state: 'reported' }, false)).toBe(false)
  })

  it('indexes a city and a country whose only listed gym is reported', () => {
    const dir = createDirectory([reported(1)])
    const city = dir.city('sweden', 'stockholm')
    expect(city?.listed.map((g) => g.state)).toEqual(['reported'])
    expect(isIndexable({ kind: 'city', listedGyms: city?.listed.length ?? 0 }, true)).toBe(true)
    expect(isIndexable({ kind: 'country', listedGyms: dir.country('sweden')?.listed.length ?? 0 }, true)).toBe(true)
  })

  it('does not index a city or a country whose gyms are all closed', () => {
    expect(isIndexable({ kind: 'city', listedGyms: 0 }, true)).toBe(false)
    expect(isIndexable({ kind: 'country', listedGyms: 0 }, true)).toBe(false)
  })
})

describe('isIndexable, switch off', () => {
  it('indexes nothing', () => {
    expect(isIndexable({ kind: 'front' }, false)).toBe(false)
    expect(isIndexable({ kind: 'country', listedGyms: 5 }, false)).toBe(false)
    expect(isIndexable({ kind: 'city', listedGyms: 5 }, false)).toBe(false)
    expect(isIndexable({ kind: 'gym', state: 'confirmed' }, false)).toBe(false)
  })
})

describe('robotsFor', () => {
  it('is noindex for a page that must stay out, and nothing for one that may be indexed', () => {
    expect(robotsFor({ kind: 'gym', state: 'unconfirmed' }, true)).toEqual({ index: false, follow: true })
    expect(robotsFor({ kind: 'gym', state: 'reported' }, true)).toEqual({ index: false, follow: true })
    expect(robotsFor({ kind: 'gym', state: 'confirmed' }, true)).toBeUndefined()
    expect(robotsFor({ kind: 'front' }, false)).toEqual({ index: false, follow: true })
  })
})

describe('gymSitemapPaths', () => {
  const directory = createDirectory([
    gym(1),
    confirmed(2),
    closed(3),
    gym(4, { citySlug: 'umea', city: 'Umeå' }),
    closed(5, { citySlug: 'kiruna', city: 'Kiruna' }),
    closed(6, { countrySlug: 'norway', country: 'Norway', citySlug: 'oslo', city: 'Oslo' }),
    confirmed(7, { countrySlug: 'denmark', country: 'Denmark', citySlug: 'aarhus', city: 'Aarhus' }),
    reported(8),
    reported(9, { countrySlug: 'finland', country: 'Finland', citySlug: 'oulu', city: 'Oulu' }),
  ])

  it('lists the front page, every country and city with a listed gym, and every confirmed gym', () => {
    expect(gymSitemapPaths(directory, true)).toEqual([
      '/gyms',
      '/gyms/denmark',
      '/gyms/denmark/aarhus',
      '/gyms/denmark/aarhus/gym-7',
      '/gyms/finland',
      '/gyms/finland/oulu',
      '/gyms/sweden',
      '/gyms/sweden/stockholm',
      '/gyms/sweden/stockholm/gym-2',
      '/gyms/sweden/umea',
    ])
  })

  it('has no unconfirmed gym, no closed gym and no all-closed city or country', () => {
    const paths = gymSitemapPaths(directory, true)
    expect(paths).not.toContain('/gyms/sweden/stockholm/gym-1')
    expect(paths).not.toContain('/gyms/sweden/stockholm/gym-3')
    expect(paths).not.toContain('/gyms/sweden/kiruna')
    expect(paths).not.toContain('/gyms/norway')
    expect(paths).not.toContain('/gyms/norway/oslo')
  })

  it('has no reported gym, but keeps the city and country whose only listed gym is reported', () => {
    const paths = gymSitemapPaths(directory, true)
    expect(paths).not.toContain('/gyms/sweden/stockholm/gym-8')
    expect(paths).not.toContain('/gyms/finland/oulu/gym-9')
    expect(paths).toContain('/gyms/finland/oulu')
    expect(paths).toContain('/gyms/finland')
  })

  it('lists a gym page only for a confirmed gym, whatever states the data holds', () => {
    const gymPaths = gymSitemapPaths(directory, true).filter((path) => path.split('/').length === 5)
    const confirmedPaths = directory.gyms.filter((g) => g.state === 'confirmed').map((g) => directory.gymPath(g))
    expect(gymPaths).toEqual(confirmedPaths.sort())
  })

  it('has no directory entry at all with the switch off', () => {
    expect(gymSitemapPaths(directory, false)).toEqual([])
  })
})
