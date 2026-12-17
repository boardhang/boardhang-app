import type { Metadata } from 'next'
import Image from 'next/image'
import { notFound } from 'next/navigation'
import { GymDirections } from '@/components/gym-directions'
import { GymGallery } from '@/components/gym-gallery'
import { GymMap } from '@/components/gym-map'
import { Crumbs, GymList, gymMetadata, MapLink, PlaceCredit, pinsFor } from '@/components/gym-parts'
import {
  appAddBoardUrl,
  appMapGymUrl,
  boardsInWords,
  boardTypeCount,
  boardUrl,
  directionsUrls,
  directory,
  holdSetLine,
  instagramUrl,
  shownBoards,
  tellUsHref,
  tellUsLabel,
  type Gym,
  type GymBoard,
} from '@/lib/gyms'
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
  const boards = shownBoards(gym)
  if (boards.length > 0) {
    const has = `${gym.name} in ${place} has ${boardsInWords(boards)}`
    const open = `Open ${boardTypeCount(boards) === 1 ? 'the' : 'a'} board in Boardhang to browse its problems and light them.`
    return gym.state === 'reported' ? `A climber reported that ${has}. ${open}` : `${has}. ${open}`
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

/** The gym's boards, a row each: the board's picture, what it is, whose word that is, and
 *  the whole row is its link into the app. A link's name says which board it opens. */
function BoardList({ boards }: { boards: GymBoard[] }) {
  return (
    <ul className="divide-y divide-[var(--border)] overflow-hidden rounded-xl border border-[var(--border)]">
      {boards.map((board) => {
        const holdSets = holdSetLine(board)
        return (
          <li key={`${board.layoutId}-${board.angle}`}>
            <a
              href={boardUrl(board)}
              aria-label={`Open this board in Boardhang: ${board.boardName} at ${board.angle}°`}
              className="group flex items-center gap-4 p-3 !text-inherit hover:!no-underline hover:bg-[var(--border)]/30"
            >
              {/* The board's art with every hold set on, already small and WebP
                  (scripts/generate-board-thumbs.mjs), so it is served as it is. */}
              <Image
                src={`/board-thumbs/${board.layoutId}.webp`}
                alt=""
                width={56}
                height={86}
                unoptimized
                className="w-14 shrink-0 rounded-md bg-black"
              />
              <span className="min-w-0 flex-1">
                <span className="block font-medium">{board.boardName}</span>
                <span className="block text-sm text-[var(--muted)]">Set at {board.angle}°</span>
                {holdSets && <span className="block text-sm text-[var(--muted)]">Hold sets: {holdSets}</span>}
                {board.state === 'reported' && (
                  <span className="mt-1 block text-xs text-[var(--muted)]">
                    Reported by a climber. We have not checked it ourselves yet.
                  </span>
                )}
              </span>
              <span
                aria-hidden="true"
                className="shrink-0 text-sm font-medium text-[var(--color-brand)] group-hover:underline"
              >
                Open ›
              </span>
            </a>
          </li>
        )
      })}
    </ul>
  )
}

/** What is said once for the gym, under its boards, whatever their number. */
function BoardNotes({ gym, several = false }: { gym: Gym; several?: boolean }) {
  return (
    <>
      <p className="mt-3 text-sm text-[var(--muted)]">
        Open {several ? 'a' : 'the'} board to browse its problems and light them over Bluetooth at the wall.
      </p>
      <TellUs gym={gym} />
    </>
  )
}

function BoardBlock({ gym }: { gym: Gym }) {
  const boards = shownBoards(gym)
  const addBoard = appAddBoardUrl(gym)
  if (boards.length > 0) {
    return (
      <section aria-label={boards.length > 1 ? 'Boards' : 'Board'} className="mt-6">
        <BoardList boards={boards} />
        <BoardNotes gym={gym} several={boards.length > 1} />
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
  const profile = instagramUrl(gym.instagram)
  // A wall that tilts is one MoonBoard, whatever the number of angles it is listed at.
  const boardCount = boardTypeCount(shownBoards(gym))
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
        {closed ? 'Was a gym with a MoonBoard' : boardCount > 1 ? `${boardCount} MoonBoards` : 'MoonBoard'} in{' '}
        {gym.city}, {gym.country}
      </p>

      {!closed && <GymMap className="mt-6 h-64" pins={pinsFor([gym], false)} />}
      {!closed && <GymDirections className="mt-3" gymName={gym.name} {...directionsUrls(gym)} />}

      <BoardBlock gym={gym} />
      {!closed && <GymGallery className="mt-8" photos={photosFor(gym.id)} />}

      {(gym.address || gym.website || profile) && (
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
          {profile && (
            <>
              <dt className="text-[var(--muted)]">Instagram</dt>
              <dd>
                <a href={profile} rel="nofollow noopener">
                  @{gym.instagram}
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
