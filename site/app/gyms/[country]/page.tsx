import type { Metadata } from 'next'
import Link from 'next/link'
import { notFound } from 'next/navigation'
import { GymMap } from '@/components/gym-map'
import { Crumbs, gymMetadata, Legend, MapLink, PlaceCredit, pinsFor } from '@/components/gym-parts'
import { appMapRegionUrl, confirmedCount, directory, plural } from '@/lib/gyms'

type Params = { country: string }

// Only the countries in the data file have a page; anything else is not found.
export const dynamicParams = false

export function generateStaticParams(): Params[] {
  return directory.countries.map((country) => ({ country: country.slug }))
}

export async function generateMetadata({ params }: { params: Promise<Params> }): Promise<Metadata> {
  const country = directory.country((await params).country)
  if (!country) return {}
  const n = country.listed.length
  return gymMetadata(
    { kind: 'country', listedGyms: n },
    country.path,
    `MoonBoards in ${country.name}`,
    `${plural(n, 'climbing gym', 'climbing gyms')} with a MoonBoard in ${country.name}, by town and city and on a map.`,
  )
}

export default async function CountryPage({ params }: { params: Promise<Params> }) {
  const country = directory.country((await params).country)
  if (!country) notFound()
  const cities = country.cities
    .filter((city) => city.listed.length > 0)
    .sort((a, b) => b.listed.length - a.listed.length || a.name.localeCompare(b.name, 'en'))
  const n = country.listed.length
  const confirmed = confirmedCount(country.listed)
  return (
    <>
      <Crumbs items={[{ label: 'Gyms', path: '/gyms' }, { label: country.name }]} />
      <h1 className="text-3xl font-semibold">MoonBoards in {country.name}</h1>
      {n === 0 ? (
        <p className="mt-4 text-[var(--muted)]">No gym is listed in {country.name} now.</p>
      ) : (
        <>
          <p className="mt-4 text-[var(--muted)]">
            {plural(n, 'gym', 'gyms')} in {country.name} {n === 1 ? 'has' : 'have'} a MoonBoard, in{' '}
            {plural(cities.length, 'town', 'towns and cities')}.{' '}
            {confirmed === 0
              ? `We do not know ${n === 1 ? 'its board' : 'any of their boards'} yet.`
              : `We know the board of ${confirmed}.`}
          </p>
          <Legend />
          <GymMap className="mt-6 h-80" pins={pinsFor(country.listed)} />
          <ul className="mt-6 divide-y divide-[var(--border)] border-y border-[var(--border)]">
            {cities.map((city) => (
              <li key={city.slug} className="py-4">
                <div className="flex items-baseline justify-between gap-4">
                  <Link href={city.path} className="text-lg font-semibold !text-[var(--foreground)] hover:underline">
                    {city.name}
                  </Link>
                  <span className="shrink-0 text-sm text-[var(--muted)]">
                    {plural(city.listed.length, 'gym', 'gyms')}
                  </span>
                </div>
                <p className="mt-0.5 text-sm text-[var(--muted)]">{city.listed.map((gym) => gym.name).join(' · ')}</p>
              </li>
            ))}
          </ul>
          <p className="mt-6 empty:hidden">
            <MapLink href={appMapRegionUrl(country.listed)}>See {country.name} on the map in Boardhang</MapLink>
          </p>
        </>
      )}
      <PlaceCredit />
    </>
  )
}
