import { describe, expect, it } from 'vitest'
import { FIND_GYM_SEARCH_DEFAULTS, parseLatLng, validateFindGymSearch } from './findGymSearch'
import {
  boardsPresent,
  boundsOf,
  distanceKm,
  filterGyms,
  fold,
  formatDistance,
  hasFilters,
  nearestGyms,
  NO_FILTERS,
  searchGyms,
} from './gymSearch'
import type { Gym } from './gymsStore'

const gym = (id: string, name: string, city: string, country: string, lat: number, lng: number): Gym => ({
  id,
  name,
  city,
  country,
  lat,
  lng,
})

const GYMS = [
  gym('gym-0001', 'Klättercentret Telefonplan', 'Stockholm', 'Sweden', 59.299, 17.991),
  gym('gym-0002', 'Karbin', 'Stockholm', 'Sweden', 59.34, 18.05),
  gym('gym-0003', 'IKSU Sport', 'Umeå', 'Sweden', 63.818, 20.318),
  gym('gym-0004', 'Ørland klatreklubb', 'Brekstad', 'Norway', 63.69, 9.67),
  gym('gym-0005', 'The School Room', 'Sheffield', 'United Kingdom', 53.386, -1.476),
]

describe('searchGyms', () => {
  const names = (query: string) => searchGyms(GYMS, query).map((g) => g.id)

  it('matches the gym name, the city and the country', () => {
    expect(names('karbin')).toEqual(['gym-0002'])
    expect(names('stockholm')).toEqual(['gym-0001', 'gym-0002'])
    expect(names('norway')).toEqual(['gym-0004'])
  })

  it('ignores case and accents', () => {
    expect(names('UMEA')).toEqual(['gym-0003'])
    expect(names('umeå')).toEqual(['gym-0003'])
    expect(names('klattercentret')).toEqual(['gym-0001'])
    expect(names('orland')).toEqual(['gym-0004'])
  })

  it('needs every word, in any order', () => {
    expect(names('sweden karbin')).toEqual(['gym-0002'])
    expect(names('sweden sheffield')).toEqual([])
  })

  it('returns everything for an empty query and nothing for no match', () => {
    expect(names('   ')).toHaveLength(5)
    expect(names('zzz')).toEqual([])
  })

  it('folds text the same way for both sides', () => {
    expect(fold('Peißenberg')).toBe('peissenberg')
  })
})

describe('filters', () => {
  const board = (g: Gym, layoutId: number, boardName: string): Gym => ({ ...g, layoutId, angle: 40, boardName })
  const LIST: Gym[] = [
    { ...GYMS[0], led: true },
    board({ ...GYMS[1], led: true }, 3, 'MoonBoard 2024'),
    board({ ...GYMS[2], led: false }, 3, 'MoonBoard 2024'),
    board(GYMS[3], 5, 'MoonBoard Masters 2019'),
    GYMS[4],
  ]
  const ids = (led: boolean, layoutIds: number[]) => filterGyms(LIST, { led, layoutIds }).map((g) => g.id)

  it('passes everything with no filter on', () => {
    expect(hasFilters(NO_FILTERS)).toBe(false)
    expect(filterGyms(LIST, NO_FILTERS)).toBe(LIST)
  })

  it('keeps only gyms the list says have LED lights', () => {
    expect(ids(true, [])).toEqual(['gym-0001', 'gym-0002'])
  })

  it('keeps only gyms known to have one of the chosen boards', () => {
    expect(ids(false, [3])).toEqual(['gym-0002', 'gym-0003'])
    expect(ids(false, [3, 5])).toEqual(['gym-0002', 'gym-0003', 'gym-0004'])
    // A gym with no setup has no known board, so a board filter never shows it.
    expect(ids(false, [2])).toEqual([])
  })

  it('counts a gym a climber reported like a confirmed one', () => {
    const reported: Gym = { ...board(GYMS[4], 5, 'MoonBoard Masters 2019'), state: 'reported' }
    const list = [...LIST.slice(0, 4), reported]
    expect(filterGyms(list, { led: false, layoutIds: [5] }).map((g) => g.id)).toEqual(['gym-0004', 'gym-0005'])
    expect(boardsPresent(list)).toEqual([
      { layoutId: 3, name: 'MoonBoard 2024', count: 2 },
      { layoutId: 5, name: 'MoonBoard Masters 2019', count: 2 },
    ])
  })

  it('combines LED and board', () => {
    expect(ids(true, [3])).toEqual(['gym-0002'])
    expect(ids(true, [5])).toEqual([])
  })

  it('offers only the boards some gym has, most gyms first', () => {
    expect(boardsPresent(LIST)).toEqual([
      { layoutId: 3, name: 'MoonBoard 2024', count: 2 },
      { layoutId: 5, name: 'MoonBoard Masters 2019', count: 1 },
    ])
    expect(boardsPresent(GYMS)).toEqual([])
  })
})

describe('distance', () => {
  it('measures along the globe', () => {
    const stockholm = { lat: 59.33, lng: 18.06 }
    expect(distanceKm(stockholm, stockholm)).toBe(0)
    expect(distanceKm(stockholm, { lat: 63.82, lng: 20.26 })).toBeGreaterThan(500)
    expect(distanceKm(stockholm, { lat: 63.82, lng: 20.26 })).toBeLessThan(530)
  })

  it('sorts nearest first and cuts to the limit', () => {
    const fromUmea = nearestGyms(GYMS, { lat: 63.8, lng: 20.3 })
    expect(fromUmea.map((g) => g.id)).toEqual(['gym-0003', 'gym-0002', 'gym-0001', 'gym-0004', 'gym-0005'])
    expect(nearestGyms(GYMS, { lat: 53.4, lng: -1.5 }, 1).map((g) => g.id)).toEqual(['gym-0005'])
  })

  it('formats a distance for a card', () => {
    expect(formatDistance(0.004)).toBe('10 m')
    expect(formatDistance(0.853)).toBe('850 m')
    expect(formatDistance(4.23)).toBe('4.2 km')
    expect(formatDistance(310.4)).toBe('310 km')
  })

  it('finds the box around points', () => {
    expect(boundsOf([])).toBeNull()
    expect(boundsOf([GYMS[0], GYMS[2], GYMS[4]])).toEqual([
      { lat: 53.386, lng: -1.476 },
      { lat: 63.818, lng: 20.318 },
    ])
  })
})

describe('the route search', () => {
  it('keeps a gym id, a valid position and a zoom', () => {
    expect(validateFindGymSearch({ gym: 'gym-0012', ll: '59.33,18.06', z: 10 })).toEqual({
      gym: 'gym-0012',
      ll: '59.33,18.06',
      z: 10,
    })
  })

  it('falls back to the defaults for anything else', () => {
    expect(validateFindGymSearch({})).toEqual(FIND_GYM_SEARCH_DEFAULTS)
    expect(validateFindGymSearch({ gym: 12, ll: 'stockholm', z: 'far' })).toEqual(FIND_GYM_SEARCH_DEFAULTS)
    expect(validateFindGymSearch({ ll: '95,18', z: -3 })).toEqual(FIND_GYM_SEARCH_DEFAULTS)
    expect(validateFindGymSearch({ z: 99 }).z).toBe(18)
  })

  it('parses a position', () => {
    expect(parseLatLng('59.33,18.06')).toEqual({ lat: 59.33, lng: 18.06 })
    expect(parseLatLng('-33.9, 151.2')).toEqual({ lat: -33.9, lng: 151.2 })
    expect(parseLatLng('59.33')).toBeNull()
    expect(parseLatLng('59.33,')).toBeNull()
    expect(parseLatLng('1,2,3')).toBeNull()
  })
})
