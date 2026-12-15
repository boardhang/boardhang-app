// A gym's photos (lib/gym-photos.ts), as a strip to swipe through. No script: the strip is
// a scrolling row that snaps to each photo, and each photo is a link to its full-size file.
// The boxes have a fixed shape, so a photo of any size fits and nothing shifts while it
// loads.

import Image from 'next/image'
import { credits, type ShownPhoto } from '@/lib/gym-photos'

const box = 'relative block overflow-hidden rounded-xl border border-[var(--border)] bg-[var(--border)]/30'

export function GymGallery({ photos, className = '' }: { photos: ShownPhoto[]; className?: string }) {
  if (photos.length === 0) return null
  const by = credits(photos)
  const alone = photos.length === 1
  return (
    <figure className={className}>
      <h2 className="mb-3 flex items-baseline justify-between text-xl font-semibold">
        {alone ? 'Photo' : 'Photos'}
        {!alone && <span className="text-sm font-normal text-[var(--muted)]">{photos.length}</span>}
      </h2>
      {/* The row runs to the screen's edge, so the next photo shows that there is more. A
          lone photo is as wide as the page's column. */}
      <ul className="-mx-4 flex snap-x snap-mandatory gap-2 overflow-x-auto scroll-px-4 px-4 [scrollbar-width:none]">
        {photos.map((photo, i) => (
          <li key={photo.src} className={alone ? 'w-full shrink-0' : 'w-[78%] shrink-0 snap-start sm:w-[46%]'}>
            <a href={photo.src} className={`${box} aspect-[3/2]`}>
              <Image
                src={photo.src}
                alt={photo.alt}
                fill
                priority={i === 0}
                sizes={alone ? '(min-width: 48rem) 44rem, 100vw' : '(min-width: 40rem) 22rem, 78vw'}
                className="object-cover"
              />
            </a>
          </li>
        ))}
      </ul>
      {by.length > 0 && (
        <figcaption className="mt-2 text-xs text-[var(--muted)]">
          {alone ? 'Photo' : 'Photos'}: {by.join(', ')}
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
