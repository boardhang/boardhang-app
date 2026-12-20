// Photos of the gyms, added by hand (runbook: docs/gym-directory.md, "Add photos of a
// gym"). The site alone shows them: they are not in the gyms table or the app. A gym with
// no entry simply has no gallery.
//
// Each file lives at `site/public/gym-photos/<gym id>/<file>`. Only add a photo we took
// ourselves or have the owner's permission to show, and say whose it is in `credit` when it
// is not ours. `gym-photos.test.ts` fails on a malformed gym id, a missing file or an
// empty description; the nightly export (scripts/export_gyms.py) refuses an id the table
// lacks.

export interface GymPhoto {
  /** The file's name inside the gym's folder, for example `board.jpg`. */
  file: string
  /** What the photo shows, for a visitor who cannot see it. */
  alt: string
  /** Whose photo it is, when it is not ours. Shown under the gallery. */
  credit?: string
}

/** The file types a photo may have. */
export const PHOTO_TYPES = ['.jpg', '.jpeg', '.png', '.webp', '.avif']

/** Gym id to its photos, in the order they are shown. */
export const GYM_PHOTOS: Record<string, GymPhoto[]> = {
  // Palpa Roca, Castelló de la Plana
  'gym-0758': [
    { file: 'board.jpg', alt: 'The MoonBoard at Palpa Roca, beside the gym’s spray wall' },
    { file: 'boards.jpg', alt: 'The Kilter Board at Palpa Roca, with the MoonBoard to its right' },
  ],
  // Moumo Skrapan, Stockholm
  'gym-0454': [{ file: 'board.jpg', alt: 'The MoonBoard Masters 2019 at Moumo Skrapan, beside a Kilter Board' }],
  // Blöckle Boulderhalle, Ravensburg
  'gym-0347': [{ file: 'board.jpg', alt: 'The MoonBoard 2024 at Blöckle Boulderhalle, seen from the front' }],
  // Stuntwerk Senden
  'gym-0651': [{ file: 'board.jpg', alt: 'The MoonBoard Masters 2019 at Stuntwerk Senden, seen from the side' }],
  // urban apes Lübeck
  'gym-0710': [{ file: 'board.jpg', alt: 'The MoonBoard Masters 2017 at urban apes Lübeck, seen from the front' }],
  // Gaia Boulderhalle, Marburg
  'gym-0759': [{ file: 'board.jpg', alt: 'The MoonBoard Masters 2019 at Gaia Boulderhalle, seen from the front' }],
  // Västerviks Klättercenter
  'gym-0760': [{ file: 'board.jpg', alt: 'The MoonBoard Masters 2019 at Västerviks Klättercenter' }],
  // Blocschokolade bouldern & backen, Trier
  'gym-0334': [{ file: 'boards.jpg', alt: 'The two MoonBoards at Blocschokolade bouldern & backen, side by side' }],
  // New York Climbing Elche
  'gym-0766': [
    { file: 'board.jpg', alt: 'The MoonBoard 2024 at New York Climbing Elche, with the gym’s spray wall to its right' },
  ],
}

export interface ShownPhoto {
  src: string
  alt: string
  credit: string | null
}

export function photoSrc(gymId: string, file: string): string {
  return `/gym-photos/${gymId}/${file}`
}

/** A gym's photos with their addresses on the site; empty when it has none. */
export function photosFor(gymId: string): ShownPhoto[] {
  return (GYM_PHOTOS[gymId] ?? []).map((photo) => ({
    src: photoSrc(gymId, photo.file),
    alt: photo.alt,
    credit: photo.credit ?? null,
  }))
}

/** The distinct credits of a set of photos, in the order they first appear. */
export function credits(photos: ShownPhoto[]): string[] {
  return [...new Set(photos.flatMap((photo) => (photo.credit ? [photo.credit] : [])))]
}
