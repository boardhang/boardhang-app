// Photos of the gyms (runbook: docs/gym-directory.md, "Add photos of a gym"). The rows are in
// the `gym_photos` table and the files in the public Storage bucket `gym-photos`, both on the
// Supabase project the gym list is read from. A gym's photos come with the gym
// (lib/gyms-source.ts), and a gym with none simply has no gallery.

import type { RemotePattern } from 'next/dist/shared/lib/image-config'

export interface ShownPhoto {
  /** The file's public address in the bucket. */
  src: string
  /** What the photo shows, for a visitor who cannot see it. */
  alt: string
  /** Whose photo it is, when it is not ours. Shown under the gallery. */
  credit: string | null
}

/** Where a Supabase project serves the bucket's files to anyone, after its own address. */
const PUBLIC_PATH = '/storage/v1/object/public/gym-photos/'

/** A photo's public address: `base` is the project's address without a trailing slash, and
 *  `path` the row's stored path, `<gym id>/<name>.jpg`. */
export function photoSrc(base: string, path: string): string {
  return `${base}${PUBLIC_PATH}${path}`
}

/** The distinct credits of a set of photos, in the order they first appear. */
export function credits(photos: ShownPhoto[]): string[] {
  return [...new Set(photos.flatMap((photo) => (photo.credit ? [photo.credit] : [])))]
}

/** The addresses `next/image` may fetch and resize, for next.config.ts: the photo bucket's
 *  public files on the project in `SUPABASE_URL`, and nothing else there. Not another bucket,
 *  such as `avatars`, which users write to, and no query string.
 *
 *  An address that is not a bare https host (a local stand-in on http, a port, a path, a
 *  wildcard) gives no pattern, so a build against it shows no photo. On Vercel's production
 *  that is a broken build and it throws, as the gym read does without its address. */
export function photoRemotePatterns(env: Record<string, string | undefined>): RemotePattern[] {
  const hostname = projectHost(env.SUPABASE_URL)
  if (hostname === null) {
    if (env.VERCEL_ENV === 'production') {
      throw new Error('gym photos: SUPABASE_URL is not set to a plain https project address, so no photo could load')
    }
    return []
  }
  return [{ protocol: 'https', hostname, port: '', pathname: `${PUBLIC_PATH}**`, search: '' }]
}

/** The host of a project address that is `https://<host>` and nothing more, bar trailing
 *  slashes; null for any other. */
function projectHost(address = ''): string | null {
  const trimmed = address.replace(/\/+$/, '')
  // A star in the host is a wildcard to the image pattern, and `?` or `#` starts a part that
  // a bare address lacks, even when nothing follows it.
  if (/[*?#]/.test(trimmed)) return null
  let url: URL
  try {
    url = new URL(trimmed)
  } catch {
    return null
  }
  const bare = url.protocol === 'https:' && !url.port && !url.username && !url.password && url.pathname === '/'
  // Letters, digits, dots and hyphens only: the image pattern reads other characters as a glob.
  return bare && /^[a-z0-9.-]+$/.test(url.hostname) ? url.hostname : null
}
