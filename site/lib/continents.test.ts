import { describe, expect, it } from 'vitest'
import { byContinent, CONTINENTS, ELSEWHERE } from './continents'
import { createDirectory, type Gym } from './gyms'

const c = (name: string, gyms: number) => ({ name, gyms })

/** A gym in each of a few countries, one on every continent; the list itself is the gyms
 *  table's, read at build time, so a country new to it shows under "Elsewhere" until the
 *  table above names it. */
function gymIn(country: string, n: number, over: Partial<Gym> = {}): Gym {
  const slug = country.toLowerCase().replace(/ /g, '-')
  return {
    id: `gym-${String(n).padStart(4, '0')}`,
    slug: `gym-${n}`,
    countrySlug: slug,
    citySlug: 'city',
    name: `Gym ${n}`,
    country,
    city: 'City',
    lat: 0.1,
    lng: 0.1,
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

const directory = createDirectory([
  gymIn('Sweden', 1),
  gymIn('Germany', 2),
  gymIn('United States', 3),
  gymIn('Japan', 4),
  gymIn('Australia', 5),
  gymIn('Brazil', 6),
  gymIn('Kenya', 7),
  // A country whose only gym is closed: on no list, so on no continent either.
  gymIn('Malawi', 8, { state: 'closed' }),
])

describe('the continent table', () => {
  it('names every country of a directory, so none is shown under "Elsewhere"', () => {
    const named = new Set(CONTINENTS.flatMap((continent) => continent.countries))
    const missing = directory.countries.map((country) => country.name).filter((name) => !named.has(name))
    expect(missing).toEqual([])
  })

  it('names no country twice', () => {
    const all = CONTINENTS.flatMap((continent) => continent.countries)
    expect(all.length).toBe(new Set(all).size)
  })
})

describe('byContinent', () => {
  it('groups in the table’s order, largest country first, then by name', () => {
    const groups = byContinent(
      [c('Kenya', 2), c('Sweden', 25), c('Germany', 61), c('Japan', 28), c('Norway', 25)],
      (country) => country.gyms,
    )
    expect(groups.map((group) => [group.name, group.countries.map((country) => country.name)])).toEqual([
      ['Europe', ['Germany', 'Norway', 'Sweden']],
      ['Asia', ['Japan']],
      ['Africa', ['Kenya']],
    ])
  })

  it('keeps a country the table does not name, last, under "Elsewhere"', () => {
    const groups = byContinent([c('Atlantis', 3), c('Spain', 33)], (country) => country.gyms)
    expect(groups.map((group) => group.name)).toEqual(['Europe', ELSEWHERE])
    expect(groups[1].countries.map((country) => country.name)).toEqual(['Atlantis'])
  })

  it('loses no country', () => {
    const countries = directory.countries.filter((country) => country.listed.length > 0)
    const grouped = byContinent(countries, (country) => country.listed.length).flatMap((group) => group.countries)
    expect(grouped.map((country) => country.slug).sort()).toEqual(countries.map((country) => country.slug).sort())
  })
})
