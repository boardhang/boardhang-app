// "Near me" on the "Find a gym" page. The browser's location question is asked only from
// the button's handler, never on load. The position is used once, on this device, to
// centre the map and sort the cards: nothing is stored and nothing is sent.

import { useCallback, useRef, useState } from 'react'
import type { LatLng } from './gymSearch'

export type NearMeIssue = 'denied' | 'unavailable' | 'timeout' | 'unsupported'

/** Which way a location request failed, from the browser's error code. */
export function classifyLocationError(error: unknown): NearMeIssue {
  const code = typeof error === 'object' && error !== null ? (error as { code?: unknown }).code : undefined
  if (code === 1) return 'denied'
  if (code === 3) return 'timeout'
  return 'unavailable'
}

/** One plain sentence (two for a denial) per failure. */
export function describeNearMeIssue(issue: NearMeIssue): string {
  switch (issue) {
    case 'denied':
      return 'Location is turned off for this site, and the browser will not ask again. Allow it in the browser’s site settings, or search for a city instead.'
    case 'unavailable':
      return 'Your device could not work out where it is. Try again, or search for a city instead.'
    case 'timeout':
      return 'Finding your location took too long. Try again, or search for a city instead.'
    case 'unsupported':
      return 'This browser cannot share a location here. Search for a city instead.'
  }
}

const OPTIONS: PositionOptions = { enableHighAccuracy: false, timeout: 10_000, maximumAge: 60_000 }

export function useNearMe(onFound: (at: LatLng) => void) {
  const [locating, setLocating] = useState(false)
  const [issue, setIssue] = useState<NearMeIssue | null>(null)
  const found = useRef(onFound)
  found.current = onFound

  const locate = useCallback(() => {
    // No API at all: an insecure context, or a browser without it.
    if (typeof navigator === 'undefined' || !('geolocation' in navigator) || !navigator.geolocation) {
      setIssue('unsupported')
      return
    }
    setLocating(true)
    setIssue(null)
    navigator.geolocation.getCurrentPosition(
      (position) => {
        setLocating(false)
        found.current({ lat: position.coords.latitude, lng: position.coords.longitude })
      },
      (error) => {
        setLocating(false)
        setIssue(classifyLocationError(error))
      },
      OPTIONS,
    )
  }, [])

  return { locate, locating, issue }
}
