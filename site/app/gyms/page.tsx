import Link from 'next/link'
import { GymMap } from '@/components/gym-map'
import { gymMetadata, Legend, MapLink, PlaceCredit, pinsFor } from '@/components/gym-parts'
import { appMapUrl, confirmedCount, directory, plural } from '@/lib/gyms'

const countries = directory.countries.filter((country) => country.listed.length > 0)

const total = directory.listed.length
const title = 'Gyms with a MoonBoard'
const description = `${plural(total, 'climbing gym', 'climbing gyms')} with a MoonBoard in ${plural(countries.length, 'country', 'countries')}, on a map and by country and city. Find the nearest one and, where its board is confirmed, open it in Boardhang.`

export const metadata = gymMetadata({ kind: 'front', listedGyms: total }, '/gyms', title, description)

export default function GymsIndex() {
  return (
    <>
      <h1 className="text-3xl font-semibold">{title}</h1>
      {total === 0 ? (
        <p className="mt-4 text-[var(--muted)]">No gym is listed yet.</p>
      ) : (
        <>
          <p className="mt-4 text-[var(--muted)]">
            {plural(total, 'climbing gym', 'climbing gyms')} with a MoonBoard, in{' '}
            {plural(countries.length, 'country', 'countries')}. Every gym here has been checked by us. Find the
            nearest one. Where a gym’s board is confirmed, you can open it in Boardhang to browse and light
            problems.
          </p>
          <Legend />
        </>
      )}
      <GymMap className="mt-6 h-80" pins={pinsFor(directory.listed)} />
      <ul className="mt-6 divide-y divide-[var(--border)] border-y border-[var(--border)]">
        {countries.map((country) => (
          <li key={country.slug} className="flex items-baseline justify-between gap-4 py-4">
            <Link href={country.path} className="text-lg font-semibold !text-[var(--foreground)] hover:underline">
              {country.name}
            </Link>
            <span className="shrink-0 text-sm text-[var(--muted)]">
              {plural(country.listed.length, 'gym', 'gyms')} · board known for {confirmedCount(country.listed)}
            </span>
          </li>
        ))}
      </ul>
      <p className="mt-6 empty:hidden">
        <MapLink href={appMapUrl()}>Open the map in Boardhang</MapLink>
      </p>
      <PlaceCredit />
    </>
  )
}
