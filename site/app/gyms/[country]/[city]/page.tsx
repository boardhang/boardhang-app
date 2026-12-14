import type { Metadata } from 'next'
import { notFound } from 'next/navigation'
import { GymMap } from '@/components/gym-map'
import { Crumbs, GymList, gymMetadata, Legend, MapLink, PlaceCredit, pinsFor } from '@/components/gym-parts'
import { appMapRegionUrl, confirmedCount, directory, plural } from '@/lib/gyms'

type Params = { country: string; city: string }

// Only the cities in the data file have a page; anything else is not found.
export const dynamicParams = false

export function generateStaticParams(): Params[] {
  return directory.countries.flatMap((country) =>
    country.cities.map((city) => ({ country: country.slug, city: city.slug })),
  )
}

export async function generateMetadata({ params }: { params: Promise<Params> }): Promise<Metadata> {
  const p = await params
  const city = directory.city(p.country, p.city)
  if (!city) return {}
  const n = city.listed.length
  return gymMetadata(
    { kind: 'city', listedGyms: n },
    city.path,
    `MoonBoards in ${city.name}`,
    `${plural(n, 'climbing gym', 'climbing gyms')} with a MoonBoard in ${city.name}, ${city.country}: where they are, and which board each has where that is confirmed.`,
  )
}

export default async function CityPage({ params }: { params: Promise<Params> }) {
  const p = await params
  const city = directory.city(p.country, p.city)
  if (!city) notFound()
  const n = city.listed.length
  const confirmed = confirmedCount(city.listed)
  return (
    <>
      <Crumbs
        items={[
          { label: 'Gyms', path: '/gyms' },
          { label: city.country, path: `/gyms/${city.countrySlug}` },
          { label: city.name },
        ]}
      />
      <h1 className="text-3xl font-semibold">MoonBoards in {city.name}</h1>
      {n === 0 ? (
        <p className="mt-4 text-[var(--muted)]">
          No gym is listed in {city.name}, {city.country} now.
        </p>
      ) : (
        <>
          <p className="mt-4 text-[var(--muted)]">
            {plural(n, 'gym', 'gyms')} in {city.name}, {city.country} {n === 1 ? 'has' : 'have'} a MoonBoard.{' '}
            {confirmed === 0
              ? `We do not know yet which board ${n === 1 ? 'it has' : 'any of them has'}: if you climb here, tell us.`
              : `We know the board of ${confirmed}.`}
          </p>
          <Legend />
          <GymMap className="mt-6 h-72" pins={pinsFor(city.listed)} />
          <GymList gyms={city.listed} />
          <p className="mt-6 empty:hidden">
            <MapLink href={appMapRegionUrl(city.listed)}>See {city.name} on the map in Boardhang</MapLink>
          </p>
        </>
      )}
      <PlaceCredit />
    </>
  )
}
