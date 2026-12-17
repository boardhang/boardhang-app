// Shared pieces of the gym directory pages (app/gyms/**). Server components: every fact
// and every link is in the HTML. The map beside them (gym-map.tsx) is an enhancement.

import type { Metadata } from 'next'
import Link from 'next/link'
import type { ReactNode } from 'react'
import { robotsFor, type DirectoryPage } from '@/lib/gym-indexing'
import { appAddBoardUrl, boardKnown, boardLine, directory, shownBoards, type Gym, type GymBoard } from '@/lib/gyms'
import { og } from '@/lib/og'
import type { MapPin } from './gym-map'

/** Metadata every directory page shares: canonical, Open Graph and the robots value. */
export function gymMetadata(page: DirectoryPage, path: string, title: string, description: string): Metadata {
  return {
    title,
    description,
    alternates: { canonical: path },
    openGraph: og({ title, description, url: path }),
    robots: robotsFor(page),
  }
}

export function Crumbs({ items }: { items: { label: string; path?: string }[] }) {
  return (
    <nav aria-label="Breadcrumb" className="mb-4 text-sm text-[var(--muted)]">
      {items.map((item, i) => (
        <span key={item.label}>
          {i > 0 && (
            <span aria-hidden className="mx-1.5">
              ›
            </span>
          )}
          {item.path !== undefined ? <Link href={item.path}>{item.label}</Link> : item.label}
        </span>
      ))}
    </nav>
  )
}

/** The gyms whose board is known come first; the rest follow under their own label, so a
 *  page leads with what a climber can rely on. */
export function GymList({ gyms }: { gyms: Gym[] }) {
  const known = gyms.filter(boardKnown)
  const unknown = gyms.filter((gym) => !boardKnown(gym))
  if (known.length === 0 || unknown.length === 0) return <GymRows gyms={gyms} />
  return (
    <>
      <GymRows gyms={known} />
      <p className="mt-10 text-sm font-semibold tracking-wide text-[var(--muted)] uppercase">
        Board not known yet ({unknown.length})
      </p>
      <p className="mt-1 text-sm text-[var(--muted)]">
        From a public list of MoonBoard locations. If you climb at one, add its board in Boardhang.
      </p>
      <GymRows gyms={unknown} className="mt-3" />
    </>
  )
}

function GymRows({ gyms, className = 'mt-6' }: { gyms: Gym[]; className?: string }) {
  return (
    <ul className={`${className} grid gap-3`}>
      {gyms.map((gym) => (
        <GymRow key={gym.id} gym={gym} />
      ))}
    </ul>
  )
}

/** A gym in a list: a card that is one link to the gym's page, where its boards open and
 *  its directions are. The name's link is stretched over the whole card (`after:inset-0`).
 *  Each board the gym lists is a small chip; a gym whose board is not known has a dashed
 *  border and one link of its own, "Add its board", which sits above the card's link
 *  (`relative z-10`). */
function GymRow({ gym }: { gym: Gym }) {
  const boards = shownBoards(gym)
  const known = boards.length > 0
  // Shown boards are all confirmed or all reported (`shownBoards`), so the label is said once.
  const reported = known && boards.every((board) => board.state === 'reported')
  const addBoard = appAddBoardUrl(gym)
  return (
    <li
      className={`relative flex gap-4 rounded-xl border border-[var(--border)] p-4 hover:bg-[var(--border)]/20 ${known ? '' : 'border-dashed'}`}
    >
      <div className="min-w-0 flex-1">
        <Link
          href={directory.gymPath(gym)}
          className="text-lg leading-snug font-semibold !text-[var(--foreground)] no-underline after:absolute after:inset-0 hover:!no-underline"
        >
          {gym.name}
        </Link>
        {gym.address && <p className="mt-0.5 text-sm text-[var(--muted)]">{gym.address}</p>}
        {known ? (
          <div className="mt-2.5 flex flex-wrap items-center gap-1.5">
            {boards.map((board) => (
              <span
                key={`${board.layoutId}-${board.angle}`}
                className="rounded-md bg-[var(--border)]/50 px-2 py-0.5 text-xs font-medium"
              >
                {shortBoardLine(board)}
              </span>
            ))}
            {reported && <span className="text-xs text-[var(--muted)]">Reported by a climber</span>}
          </div>
        ) : (
          <>
            <p className="mt-1 text-sm text-[var(--muted)]">Board not known yet</p>
            {addBoard && (
              <p className="relative z-10 mt-2 text-sm font-medium">
                <a href={addBoard}>Add its board</a>
              </p>
            )}
          </>
        )}
      </div>
      <span aria-hidden className="shrink-0 self-center text-xl text-[var(--muted)]">
        ›
      </span>
    </li>
  )
}

/** A board in a chip: "Masters 2017 · 25°". Only "MoonBoard Masters" is shortened: a bare
 *  "2024" would not say which board it is. */
function shortBoardLine(board: GymBoard): string {
  return boardLine(board).replace(/^MoonBoard (?=Masters )/, '')
}

/** A link to the map in the app. Renders nothing while the map page has not shipped
 *  (`href` is null then, see `APP_MAP_LIVE`). */
export function MapLink({ href, children }: { href: string | null; children: ReactNode }) {
  if (!href) return null
  return (
    <a
      href={href}
      className="inline-flex items-center rounded-lg border border-[var(--border)] px-4 py-2 text-sm font-medium !text-[var(--foreground)] no-underline hover:bg-[var(--border)]/30"
    >
      {children}
    </a>
  )
}

/** Looked-up city and country names are OpenStreetMap data (gym-data/README.md). */
export function PlaceCredit() {
  return (
    <p className="mt-10 text-xs text-[var(--muted)]">
      Place names ©{' '}
      <a href="https://www.openstreetmap.org/copyright">OpenStreetMap contributors</a>.
    </p>
  )
}

/** The pins for a list of gyms. Closed gyms have no pin. */
export function pinsFor(gyms: Gym[], link = true): MapPin[] {
  return gyms
    .filter((gym) => gym.state !== 'closed')
    .map((gym) => ({
      lat: gym.lat,
      lng: gym.lng,
      filled: boardKnown(gym),
      href: link ? directory.gymPath(gym) : undefined,
    }))
}
