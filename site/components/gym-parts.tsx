// Shared pieces of the gym directory pages (app/gyms/**). Server components: every fact
// is in the HTML, and the map beside them (gym-map.tsx) is an enhancement.

import type { Metadata } from 'next'
import Link from 'next/link'
import type { ReactNode } from 'react'
import { robotsFor, type DirectoryPage } from '@/lib/gym-indexing'
import { boardKnown, directory, type Gym } from '@/lib/gyms'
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

export function Dot({ filled }: { filled: boolean }) {
  return (
    <span
      aria-hidden
      className={
        filled
          ? 'inline-block size-2.5 shrink-0 rounded-full bg-[var(--color-brand)]'
          : 'box-border inline-block size-2.5 shrink-0 rounded-full border-2 border-[var(--color-brand)]'
      }
    />
  )
}

/** The gym's state in words, with the pin it has on the map. */
export function Status({ gym }: { gym: Gym }) {
  return boardKnown(gym) ? (
    <span className="inline-flex flex-wrap items-center gap-x-1.5">
      <Dot filled />
      {gym.boardName} · {gym.angle}°
      {gym.state === 'reported' && <span className="text-[var(--muted)]">· Reported by a climber</span>}
    </span>
  ) : (
    <span className="inline-flex items-center gap-1.5 text-[var(--muted)]">
      <Dot filled={false} />
      Not confirmed
    </span>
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
    <ul className={`${className} divide-y divide-[var(--border)] border-y border-[var(--border)]`}>
      {gyms.map((gym) => (
        <li key={gym.id} className="py-4">
          <Link
            href={directory.gymPath(gym)}
            className="text-lg font-semibold !text-[var(--foreground)] hover:underline"
          >
            {gym.name}
          </Link>
          {gym.address && <p className="mt-0.5 text-sm text-[var(--muted)]">{gym.address}</p>}
          <p className="mt-1.5 text-sm">
            <Status gym={gym} />
          </p>
        </li>
      ))}
    </ul>
  )
}

export function Legend() {
  return (
    <p className="mt-3 flex flex-wrap gap-x-5 gap-y-1 text-sm text-[var(--muted)]">
      <span className="inline-flex items-center gap-1.5">
        <Dot filled /> Board known: confirmed by us, or reported by a climber
      </span>
      <span className="inline-flex items-center gap-1.5">
        <Dot filled={false} /> Not confirmed: from a public list, nobody has checked it
      </span>
    </p>
  )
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
