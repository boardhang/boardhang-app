// Which continent each country of the gym list is shown under on the gyms front page.
// Kept by hand: a country that is new to the list must be added here, and
// `continents.test.ts` fails until it is. A country missing from the table is still shown,
// under "Elsewhere", so no country page ever loses its link.

export const CONTINENTS: { name: string; countries: string[] }[] = [
  {
    name: 'Europe',
    countries: [
      'Andorra',
      'Austria',
      'Belarus',
      'Belgium',
      'Bulgaria',
      'Croatia',
      'Cyprus',
      'Czechia',
      'Denmark',
      'Estonia',
      'Finland',
      'France',
      'Germany',
      'Greece',
      'Guernsey',
      'Hungary',
      'Iceland',
      'Ireland',
      'Italy',
      'Latvia',
      'Luxembourg',
      'Moldova',
      'Netherlands',
      'Norway',
      'Poland',
      'Portugal',
      'Romania',
      'Russia',
      'Slovakia',
      'Slovenia',
      'Spain',
      'Sweden',
      'Switzerland',
      'Ukraine',
      'United Kingdom',
    ],
  },
  { name: 'North America', countries: ['Canada', 'Mexico', 'United States'] },
  {
    name: 'Asia',
    countries: [
      'Armenia',
      'China',
      'India',
      'Iran',
      'Israel',
      'Japan',
      'Lebanon',
      'Malaysia',
      'Oman',
      'Philippines',
      'Saudi Arabia',
      'Singapore',
      'South Korea',
      'Taiwan',
      'Thailand',
      'Turkey',
      'Turkmenistan',
      'United Arab Emirates',
      'Vietnam',
    ],
  },
  { name: 'Oceania', countries: ['Australia', 'New Zealand'] },
  { name: 'South America', countries: ['Argentina', 'Brazil', 'Chile', 'Colombia', 'Peru'] },
  { name: 'Africa', countries: ['Kenya', 'Malawi', 'South Africa'] },
]

/** The heading for countries the table does not name. */
export const ELSEWHERE = 'Elsewhere'

/**
 * Countries grouped by continent, in the table's order, each group sorted by `size`
 * (largest first, then by name). Groups with no country are left out; countries the table
 * does not name come last, under "Elsewhere".
 */
export function byContinent<T extends { name: string }>(
  countries: T[],
  size: (country: T) => number,
): { name: string; countries: T[] }[] {
  const sorted = [...countries].sort((a, b) => size(b) - size(a) || a.name.localeCompare(b.name, 'en'))
  const named = new Set(CONTINENTS.flatMap((continent) => continent.countries))
  const groups = CONTINENTS.map((continent) => ({
    name: continent.name,
    countries: sorted.filter((country) => continent.countries.includes(country.name)),
  }))
  groups.push({ name: ELSEWHERE, countries: sorted.filter((country) => !named.has(country.name)) })
  return groups.filter((group) => group.countries.length > 0)
}
