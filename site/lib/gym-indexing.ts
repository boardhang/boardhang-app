// The gym directory's two switches and its one indexing rule (docs/gym-directory.md).
// Every directory page takes its robots value from here, and so does the sitemap, so the
// two cannot disagree.

import type { Metadata } from 'next'
import type { GymDirectory, GymState } from './gyms'

/**
 * The switch. `false` takes every directory page, the front page included, out of search
 * engines (noindex) and out of the sitemap. It takes effect with the next site deploy.
 */
export const GYM_PAGES_INDEXABLE = true

/**
 * Whether the app's map page (`/boards/find`) has shipped. While `false`, no directory
 * page links to it, so no indexed page points at an app route that does not exist. It is
 * off until the app's map page ships (release 4); turn it on only after that route is live.
 */
export const APP_MAP_LIVE = false

export type DirectoryPage =
  | { kind: 'front' }
  /** `listedGyms` counts the gyms that are not closed. */
  | { kind: 'country' | 'city'; listedGyms: number }
  | { kind: 'gym'; state: GymState }

/**
 * May search engines index this page? The front page, and a country or city that lists at
 * least one gym: yes. A gym's own page: only once it is confirmed, so a gym whose board a
 * climber reported stays out until the owner has checked it. Switch off: nothing.
 */
export function isIndexable(page: DirectoryPage, indexable: boolean = GYM_PAGES_INDEXABLE): boolean {
  if (!indexable) return false
  switch (page.kind) {
    case 'front':
      return true
    case 'country':
    case 'city':
      return page.listedGyms > 0
    case 'gym':
      return page.state === 'confirmed'
  }
}

/** The `robots` metadata for a directory page: noindex, or nothing when it may be indexed. */
export function robotsFor(
  page: DirectoryPage,
  indexable: boolean = GYM_PAGES_INDEXABLE,
): Metadata['robots'] | undefined {
  return isIndexable(page, indexable) ? undefined : { index: false, follow: true }
}

/** The directory paths the sitemap lists, sorted. Exactly the pages `isIndexable` allows. */
export function gymSitemapPaths(directory: GymDirectory, indexable: boolean = GYM_PAGES_INDEXABLE): string[] {
  const paths: string[] = []
  if (isIndexable({ kind: 'front' }, indexable)) paths.push('/gyms')
  for (const country of directory.countries) {
    if (isIndexable({ kind: 'country', listedGyms: country.listed.length }, indexable)) paths.push(country.path)
    for (const city of country.cities) {
      if (isIndexable({ kind: 'city', listedGyms: city.listed.length }, indexable)) paths.push(city.path)
    }
  }
  for (const gym of directory.gyms) {
    if (isIndexable({ kind: 'gym', state: gym.state }, indexable)) paths.push(directory.gymPath(gym))
  }
  return paths.sort()
}
