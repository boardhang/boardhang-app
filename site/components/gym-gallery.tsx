// A gym's photos (lib/gym-photos.ts). No script: each photo is a link to its full-size
// file. The boxes have a fixed shape, so a photo of any size fits and nothing shifts while
// it loads.

import Image from 'next/image'
import { credits, type ShownPhoto } from '@/lib/gym-photos'

const box = 'relative block overflow-hidden rounded-xl border border-[var(--border)] bg-[var(--border)]/30'

export function GymGallery({ photos, className = '' }: { photos: ShownPhoto[]; className?: string }) {
  if (photos.length === 0) return null
  const [first, ...rest] = photos
  const by = credits(photos)
  return (
    <figure className={className}>
      <a href={first.src} className={`${box} aspect-[3/2]`}>
        <Image
          src={first.src}
          alt={first.alt}
          fill
          priority
          sizes="(min-width: 48rem) 44rem, 100vw"
          className="object-cover"
        />
      </a>
      {rest.length > 0 && (
        <ul className="mt-2 grid grid-cols-3 gap-2">
          {rest.map((photo) => (
            <li key={photo.src}>
              <a href={photo.src} className={`${box} aspect-square`}>
                <Image
                  src={photo.src}
                  alt={photo.alt}
                  fill
                  sizes="(min-width: 48rem) 15rem, 33vw"
                  className="object-cover"
                />
              </a>
            </li>
          ))}
        </ul>
      )}
      {by.length > 0 && (
        <figcaption className="mt-2 text-xs text-[var(--muted)]">
          {by.length === 1 && photos.length === 1 ? 'Photo' : 'Photos'}: {by.join(', ')}
        </figcaption>
      )}
    </figure>
  )
}

/** The gym's first photo, small, for a row in a list of gyms. Decorative there: the row
 *  already names the gym. */
export function GymThumb({ photo }: { photo: ShownPhoto | undefined }) {
  if (!photo) return null
  return (
    <span className={`${box} size-16 shrink-0 rounded-lg`}>
      <Image src={photo.src} alt="" fill sizes="4rem" className="object-cover" />
    </span>
  )
}
