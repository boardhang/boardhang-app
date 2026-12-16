import { describe, expect, it } from 'vitest'
import { byContinent, CONTINENTS, ELSEWHERE } from './continents'
import { directory } from './gyms'

const c = (name: string, gyms: number) => ({ name, gyms })

describe('the continent table', () => {
  it('names every country of the gym list, so none is shown under "Elsewhere"', () => {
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
