import type { Metadata } from 'next'
import { notFound } from 'next/navigation'
import { GymGallery } from '@/components/gym-gallery'
import { GymMap } from '@/components/gym-map'
import { Crumbs, GymList, gymMetadata, MapLink, PlaceCredit, pinsFor } from '@/components/gym-parts'
import { appAddBoardUrl, appMapGymUrl, boardUrl, directionsUrls, directory, holdSetLine, tellUsHref, tellUsLabel, type Gym } from '@/lib/gyms'
import { photosFor } from '@/lib/gym-photos'
import { APP_URL, CONTACT_EMAIL } from '@/lib/urls'

type Params = { country: string; city: string; gym: string }

// Only the gyms in the data file have a page; anything else is not found.
export const dynamicParams = false

export function generateStaticParams(): Params[] {
  return directory.gyms.map((gym) => ({ country: gym.countrySlug, city: gym.citySlug, gym: gym.slug }))
}

function describe(gym: Gym): string {
  const place = `${gym.city}, ${gym.country}`
  if (gym.state === 'confirmed') {
    return `${gym.name} in ${place} has a ${gym.boardName} set at ${gym.angle}°. Open the board in Boardhang to browse its problems and light them.`
  }
  if (gym.state === 'reported') {
    return `A climber reported that ${gym.name} in ${place} has a ${gym.boardName} set at ${gym.angle}°. Open the board in Boardhang to browse its problems and light them.`
  }
  if (gym.state === 'closed') return `${gym.name} in ${place} is closed, or its MoonBoard is gone.`
  return `${gym.name} in ${place} is on a public list of MoonBoard locations from May 2026. Nobody has confirmed which board it has.`
}

export async function generateMetadata({ params }: { params: Promise<Params> }): Promise<Metadata> {
  const p = await params
  const gym = directory.gym(p.country, p.city, p.gym)
  if (!gym) return {}
  return gymMetadata(
    { kind: 'gym', state: gym.state },
    directory.gymPath(gym),
    `${gym.name}, ${gym.city}`,
    describe(gym),
  )
}

const primary =
  'inline-flex items-center rounded-lg bg-[var(--color-brand)] px-5 py-2.5 font-medium !text-white no-underline hover:opacity-90'

/** The "Tell us" mail link, with the address as text for a device with no mail app. */
function TellUs({ gym }: { gym: Gym }) {
  return (
    <p className="mt-4 text-sm">
      <a href={tellUsHref(gym)} className="font-medium">
        {tellUsLabel(gym)}
      </a>
      <span className="text-[var(--muted)]"> or write to {CONTACT_EMAIL}</span>
    </p>
  )
}

/** The one thing the public list says about the board itself. Shown as the list's word,
 *  not ours, and only when it says yes: a "no" from May 2026 may be out of date. */
function LedLine({ gym }: { gym: Gym }) {
  if (gym.led !== true) return null
  return <p className="mt-3 text-sm text-[var(--muted)]">LED lights: yes, according to the public list.</p>
}

const mapApp =
  'inline-flex items-center rounded-lg border border-[var(--border)] px-4 py-2 text-sm font-medium !text-[var(--foreground)] no-underline hover:bg-[var(--border)]/30'

/** "Get directions", in the visitor's choice of map app. Two plain links: the page cannot
 *  know which app the device has, and a link works with scripting off. */
function Directions({ gym }: { gym: Gym }) {
  const to = directionsUrls(gym)
  return (
    <div className="mt-4">
      <p className="text-sm font-medium">Get directions</p>
      <p className="mt-2 grid grid-cols-2 gap-2 sm:flex">
        <a href={to.google} rel="noopener" className={`${mapApp} justify-center`}>
          Google Maps
        </a>
        <a href={to.apple} rel="noopener" className={`${mapApp} justify-center`}>
          Apple Maps
        </a>
      </p>
    </div>
  )
}

function BoardBlock({ gym }: { gym: Gym }) {
  const board = boardUrl(gym)
  const addBoard = appAddBoardUrl(gym)
  if ((gym.state === 'confirmed' || gym.state === 'reported') && board) {
    const holdSets = holdSetLine(gym)
    return (
      <section className="mt-6 rounded-xl border border-[var(--border)] p-5">
        <p className="text-xs font-semibold tracking-wide text-[var(--muted)] uppercase">Board</p>
        <p className="mt-1 text-xl font-semibold">{gym.boardName}</p>
        <p className="text-[var(--muted)]">Set at {gym.angle}°</p>
        {holdSets && <p className="text-[var(--muted)]">Hold sets: {holdSets}</p>}
        {gym.state === 'reported' && (
          <p className="mt-3 text-sm">
            <span className="font-medium">Reported by a climber.</span>{' '}
            <span className="text-[var(--muted)]">We have not checked it ourselves yet.</span>
          </p>
        )}
        <p className="mt-4">
          <a href={board} className={primary}>
            Open this board in Boardhang
          </a>
        </p>
        <p className="mt-3 text-sm text-[var(--muted)]">
          Browse the problems for this board and angle, and light them over Bluetooth when you are at the
          wall.
        </p>
        <LedLine gym={gym} />
        <TellUs gym={gym} />
      </section>
    )
  }
  if (gym.state === 'closed') {
    return (
      <section className="mt-6 rounded-xl border border-dashed border-[var(--border)] p-5">
        <p className="text-xl font-semibold">Closed</p>
        <p className="mt-1 text-[var(--muted)]">
          This gym has closed, or its MoonBoard is gone. The page stays so that old links to it still
          work.
        </p>
        <TellUs gym={gym} />
      </section>
    )
  }
  return (
    <section className="mt-6 rounded-xl border border-dashed border-[var(--border)] p-5">
      <p className="text-xl font-semibold">Not confirmed</p>
      <p className="mt-1 text-[var(--muted)]">
        This gym comes from a public list of MoonBoard locations from May 2026. Nobody has checked which
        board it has, or that it is still there.
      </p>
      <LedLine gym={gym} />
      {addBoard ? (
        <>
          <p className="mt-4 font-medium">Do you climb here?</p>
          <p className="mt-1 text-sm text-[var(--muted)]">
            Add its board in Boardhang and it shows here for other climbers. It takes a minute and
            needs no account.
          </p>
          <p className="mt-4">
            <a href={addBoard} className={primary}>
              Add this gym’s board in Boardhang
            </a>
          </p>
        </>
      ) : (
        <p className="mt-4">
          <a href={APP_URL} className={primary}>
            Open Boardhang
          </a>
        </p>
      )}
      <TellUs gym={gym} />
    </section>
  )
}

export default async function GymPage({ params }: { params: Promise<Params> }) {
  const p = await params
  const gym = directory.gym(p.country, p.city, p.gym)
  if (!gym) notFound()
  const city = directory.city(gym.countrySlug, gym.citySlug)
  const others = (city?.listed ?? []).filter((other) => other.id !== gym.id)
  const closed = gym.state === 'closed'
  return (
    <>
      <Crumbs
        items={[
          { label: 'Gyms', path: '/gyms' },
          { label: city?.country ?? gym.country, path: `/gyms/${gym.countrySlug}` },
          { label: city?.name ?? gym.city, path: `/gyms/${gym.countrySlug}/${gym.citySlug}` },
          { label: gym.name },
        ]}
      />
      <h1 className="text-3xl font-semibold">{gym.name}</h1>
      <p className="mt-2 text-[var(--muted)]">
        {closed ? 'Was a gym with a MoonBoard' : 'MoonBoard'} in {gym.city}, {gym.country}
      </p>

      {!closed && <GymMap className="mt-6 h-64" pins={pinsFor([gym], false)} />}
      {!closed && <Directions gym={gym} />}

      <BoardBlock gym={gym} />
      {!closed && <GymGallery className="mt-8" photos={photosFor(gym.id)} />}

      {(gym.address || gym.website) && (
        <dl className="mt-8 grid grid-cols-[6rem_1fr] gap-y-2 text-sm">
          {gym.address && (
            <>
              <dt className="text-[var(--muted)]">Address</dt>
              <dd>{gym.address}</dd>
            </>
          )}
          {gym.website && (
            <>
              <dt className="text-[var(--muted)]">Website</dt>
              <dd>
                <a href={gym.website} rel="nofollow noopener">
                  {gym.website.replace(/^https?:\/\/(www\.)?/, '').replace(/\/$/, '')}
                </a>
              </dd>
            </>
          )}
        </dl>
      )}
      <p className="mt-6 empty:hidden">
        <MapLink href={appMapGymUrl(gym)}>See it on the map in Boardhang</MapLink>
      </p>

      {others.length > 0 && (
        <>
          <h2 className="mt-12 text-xl font-semibold">
            {closed ? 'MoonBoards' : 'Other MoonBoards'} in {city?.name ?? gym.city}
          </h2>
          <GymList gyms={others} />
        </>
      )}
      <PlaceCredit />
    </>
  )
}
