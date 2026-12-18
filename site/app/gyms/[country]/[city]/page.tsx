import type { Metadata } from 'next'
import { notFound } from 'next/navigation'
import { GymMap } from '@/components/gym-map'
import { Crumbs, GymList, gymMetadata, MapLink, PlaceCredit, pinsFor } from '@/components/gym-parts'
import { appMapRegionUrl, getDirectory, plural } from '@/lib/gyms'

type Params = { country: string; city: string }

// Every gym in the table has a page: read when the site builds and refreshed once a day, so a
// gym added since gets its page within a day. An address the read lacks is not found.
export const revalidate = 86400

export async function generateStaticParams(): Promise<Params[]> {
  return (await getDirectory()).countries.flatMap((country) =>
    country.cities.map((city) => ({ country: country.slug, city: city.slug })),
  )
}

export async function generateMetadata({ params }: { params: Promise<Params> }): Promise<Metadata> {
  const p = await params
  const city = (await getDirectory()).city(p.country, p.city)
  if (!city) return {}
  const n = city.listed.length
  return gymMetadata(
    { kind: 'city', listedGyms: n },
    city.path,
    `MoonBoards in ${city.name}`,
    `${plural(n, 'climbing gym', 'climbing gyms')} with a MoonBoard in ${city.name}, ${city.country}: where they are, and which board each has where that is known.`,
  )
}

export default async function CityPage({ params }: { params: Promise<Params> }) {
  const p = await params
  const city = (await getDirectory()).city(p.country, p.city)
  if (!city) notFound()
  const n = city.listed.length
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
            {plural(n, 'gym', 'gyms')} in {city.name}, {city.country} {n === 1 ? 'has' : 'have'} a MoonBoard.
          </p>
          <GymMap className="mt-6 h-72" pins={pinsFor(city.listed)} />
          <GymList gyms={city.listed} ask />
          <p className="mt-6 empty:hidden">
            <MapLink href={appMapRegionUrl(city.listed)}>See {city.name} on the map in Boardhang</MapLink>
          </p>
        </>
      )}
      <PlaceCredit />
    </>
  )
}
