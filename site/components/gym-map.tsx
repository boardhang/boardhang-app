'use client'

// The small map on the gym directory pages: a client component, like the directions
// button (gym-directions.tsx). It is an enhancement (docs/content-site.md): the list
// beside it carries the same facts, the box
// keeps its height so nothing shifts, and the map library (gym-map-canvas.ts) is only
// fetched once the box scrolls into view. If the library or the tiles fail, the box stays
// empty and the page reads the same.

import { useEffect, useRef } from 'react'

export interface MapPin {
  lat: number
  lng: number
  /** Filled for a gym whose board is known (reported or confirmed), hollow otherwise. */
  filled: boolean
  /** Where a tap on the pin goes: the gym's page. */
  href?: string
}

export function GymMap({ pins, className }: { pins: MapPin[]; className?: string }) {
  const box = useRef<HTMLDivElement>(null)
  const key = JSON.stringify(pins)

  useEffect(() => {
    const el = box.current
    if (!el || pins.length === 0) return
    let dead = false
    let unmount: (() => void) | undefined

    const start = () => {
      import('./gym-map-canvas')
        .then(({ mountGymMap }) => {
          if (!dead) unmount = mountGymMap(el, pins)
        })
        .catch(() => {
          // No map: the list below says everything the map would.
        })
    }

    if (!('IntersectionObserver' in window)) {
      start()
      return () => {
        dead = true
        unmount?.()
      }
    }
    const observer = new IntersectionObserver(
      (entries) => {
        if (entries.some((entry) => entry.isIntersecting)) {
          observer.disconnect()
          start()
        }
      },
      { rootMargin: '200px' },
    )
    observer.observe(el)
    return () => {
      dead = true
      observer.disconnect()
      unmount?.()
    }
    // `key` stands for `pins`: a new array with the same pins must not rebuild the map.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key])

  if (pins.length === 0) return null
  return (
    <div
      role="region"
      aria-label="Map of the gyms listed on this page"
      className={`overflow-hidden rounded-xl border border-[var(--border)] bg-[var(--border)]/30 ${className ?? ''}`}
    >
      <div ref={box} className="size-full" />
    </div>
  )
}
