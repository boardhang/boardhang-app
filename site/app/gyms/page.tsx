import Link from 'next/link'
import { GymMap } from '@/components/gym-map'
import { gymMetadata, Legend, MapLink, PlaceCredit, pinsFor } from '@/components/gym-parts'
import { byContinent } from '@/lib/continents'
import { appMapUrl, directory, plural } from '@/lib/gyms'

const countries = directory.countries.filter((country) => country.listed.length > 0)
const continents = byContinent(countries, (country) => country.listed.length)

const title = 'Gyms with a MoonBoard'
const description = `${directory.listed.length} climbing gyms with a MoonBoard in ${countries.length} countries, on a map and by country and city. Find the nearest one and, where its board is known, open it in Boardhang.`

export const metadata = gymMetadata({ kind: 'front' }, '/gyms', title, description)

export default function GymsIndex() {
  return (
    <>
      <h1 className="text-3xl font-semibold">{title}</h1>
      <p className="mt-4 text-[var(--muted)]">
        {plural(directory.listed.length, 'climbing gym', 'climbing gyms')} with a MoonBoard, in{' '}
        {plural(countries.length, 'country', 'countries')}. Find the nearest one. Where a gym’s board is known,
        you can open it in Boardhang to browse and light problems.
      </p>
      <Legend />
      <GymMap className="mt-6 h-80" pins={pinsFor(directory.listed)} />
      <p className="mt-4 empty:hidden">
        <MapLink href={appMapUrl()}>Open the map in Boardhang</MapLink>
      </p>

      {/* Every country, by continent, as plain links in the page: this is how a visitor and
          a search engine reach each country page, so it is never folded away or loaded later. */}
      {continents.map((continent) => {
        const gyms = continent.countries.reduce((sum, country) => sum + country.listed.length, 0)
        return (
          <section key={continent.name}>
            <h2 className="mt-8 flex items-baseline justify-between gap-4 text-xl font-semibold">
              {continent.name}
              <span className="text-sm font-normal text-[var(--muted)]">{plural(gyms, 'gym', 'gyms')}</span>
            </h2>
            <ul className="mt-3 flex flex-wrap gap-x-4 gap-y-2">
              {continent.countries.map((country) => (
                <li key={country.slug}>
                  <Link href={country.path} className="whitespace-nowrap">
                    {country.name}
                  </Link>{' '}
                  <span className="text-sm text-[var(--muted)]">{country.listed.length}</span>
                </li>
              ))}
            </ul>
          </section>
        )
      })}
      <PlaceCredit />
    </>
  )
}
