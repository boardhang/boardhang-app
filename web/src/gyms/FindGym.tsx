// "Find a gym" (`/boards/find`): a map of gyms with a MoonBoard, a search box and a strip
// of gym cards that follows the map. Opened from the boards drawer and the first-run
// page; works with no board added and signed out. See docs/gym-directory.md.
//
// The cards are the keyboard and screen-reader route to every gym (the map's pins are
// canvas), and they keep working when the map cannot load.

import { useEffect, useMemo, useRef, useState } from 'react'
import { useNavigate, useRouter, useRouterState, useSearch } from '@tanstack/react-router'
import { ArrowLeft, Lightbulb, LocateFixed, Search, WifiOff } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Skeleton } from '@/components/ui/skeleton'
import { Toggle } from '@/components/ui/toggle'
import { cn } from '@/lib/utils'
import { useGoBack } from '../boards/useGoBack'
import { parseLatLng } from './findGymSearch'
import { GymMap, type GymMapHandle, type MapView } from './GymMap'
import { GymSheet } from './GymSheet'
import {
  boardsPresent,
  distanceKm,
  filterGyms,
  formatDistance,
  hasFilters,
  nearestGyms,
  NO_FILTERS,
  searchGyms,
  type GymFilters,
  type LatLng,
} from './gymSearch'
import { ensureGymsLoaded, hasSetup, isReported, retryGyms, useGyms, type Gym } from './gymsStore'
import { describeNearMeIssue, useNearMe } from './useNearMe'

/** How many cards the strip shows when nothing is searched. */
const STRIP_SIZE = 20
/** Europe, where most of the list is: the view with no link and no location. */
const DEFAULT_VIEW: MapView = { center: { lat: 50, lng: 10 }, zoom: 3.3 }
const GYM_ZOOM = 13
const REGION_ZOOM = 10
const NEAR_ME_ZOOM = 9
/** Beyond this, "Near me" shows the user and the nearest gym together. */
const FAR_KM = 200

const REPORTED = 'Reported by a climber'

function statusText(gym: Gym): string {
  return hasSetup(gym) ? `${gym.boardName} · ${gym.angle}°` : 'Not confirmed'
}

/** The card's state for a screen reader: the setup, and whose word it is. */
function statusLabel(gym: Gym): string {
  return isReported(gym) ? `${statusText(gym)}. ${REPORTED}` : statusText(gym)
}

function StatusLine({ gym }: { gym: Gym }) {
  const known = hasSetup(gym)
  return (
    <>
      <span className={cn('flex items-center gap-1.5 text-sm', !known && 'text-muted-foreground')}>
        <span
          aria-hidden
          className={cn(
            'size-2.5 shrink-0 rounded-full',
            known ? 'bg-[#3b82f6]' : 'box-border border-2 border-[#3b82f6]',
          )}
        />
        <span className="truncate">{statusText(gym)}</span>
      </span>
      {isReported(gym) && <span className="mt-0.5 block truncate text-xs text-muted-foreground">{REPORTED}</span>}
    </>
  )
}

export function FindGym() {
  const navigate = useNavigate()
  const router = useRouter()
  const goBack = useGoBack('/')
  const search = useSearch({ from: '/boards/find' })
  const state = useGyms()
  useEffect(() => ensureGymsLoaded(), [])

  const gyms = state.gyms as Gym[]
  const loaded = state.status === 'loaded'

  const [query, setQuery] = useState('')
  const [center, setCenter] = useState<LatLng | null>(null)
  const [me, setMe] = useState<LatLng | null>(null)
  const [pinnedId, setPinnedId] = useState<string | null>(null)
  const [mapFailed, setMapFailed] = useState(false)
  const mapRef = useRef<GymMapHandle>(null)
  const strip = useRef<HTMLDivElement>(null)
  const searchBox = useRef<HTMLInputElement>(null)
  // The strip is "in use" while a finger or the mouse button is down on it. Touch events,
  // not pointer events: the browser cancels a pointer the moment a swipe becomes a scroll,
  // with the finger still down. A map centre that arrives meanwhile waits in `heldCenter`.
  const stripInUse = useRef(false)
  const heldCenter = useRef<LatLng | null>(null)
  const holdStrip = () => {
    stripInUse.current = true
  }
  const releaseStrip = () => {
    stripInUse.current = false
    if (heldCenter.current) {
      setCenter(heldCenter.current)
      heldCenter.current = null
    }
  }

  // An unknown id opens the plain map: no sheet, no error.
  const selected = useMemo(
    () => (search.gym ? (gyms.find((gym) => gym.id === search.gym) ?? null) : null),
    [gyms, search.gym],
  )

  // Where the map starts, worked out once the list is in: a linked gym beats a linked
  // region, which beats the default. Read once by the map.
  const initialView = useMemo<MapView>(() => {
    if (selected) return { center: { lat: selected.lat, lng: selected.lng }, zoom: GYM_ZOOM }
    const linked = search.ll ? parseLatLng(search.ll) : null
    if (linked) return { center: linked, zoom: search.z || REGION_ZOOM }
    return DEFAULT_VIEW
    // Only the first loaded render counts; later URL changes must not move the map.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [loaded])
  const origin = center ?? initialView.center

  const [filters, setFilters] = useState<GymFilters>(NO_FILTERS)
  const boards = useMemo(() => boardsPresent(gyms), [gyms])
  const filtering = hasFilters(filters)
  const toggleBoard = (layoutId: number) =>
    setFilters((f) => ({
      ...f,
      layoutIds: f.layoutIds.includes(layoutId)
        ? f.layoutIds.filter((id) => id !== layoutId)
        : [...f.layoutIds, layoutId],
    }))

  // What the pins and the cards show: the gyms that pass the filters and match the search.
  const matches = useMemo(() => searchGyms(filterGyms(gyms, filters), query), [gyms, filters, query])
  const searching = query.trim() !== ''

  const cards = useMemo(() => {
    const sorted = nearestGyms(matches, origin, searching ? undefined : STRIP_SIZE)
    // A card the user just picked stays first; a gym picked on the map is always there.
    const leadIds = [...new Set([pinnedId, selected?.id])].filter((id): id is string => !!id)
    const front = leadIds
      .map((id) => matches.find((gym) => gym.id === id))
      .filter((gym): gym is Gym => gym !== undefined)
    return [...front, ...sorted.filter((gym) => !leadIds.includes(gym.id))]
  }, [matches, origin, searching, pinnedId, selected])

  // A search moves the map to its matches.
  useEffect(() => {
    if (searching && matches.length > 0) mapRef.current?.fitTo(matches, GYM_ZOOM - 1)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [query, loaded])

  // ── The sheet, held in the URL ──────────────────────────────────────────────
  // Whether the open sheet's history entry is one this page pushed over the plain map. The
  // mark lives in the entry's own state, so it is still right after Back, Forward or a
  // return from another screen. If it is ours, closing goes back to the entry under it; a
  // sheet opened by a link has none, so its `?gym` is replaced away instead.
  const pushedByPage = useRouterState({
    select: (s) => (s.location.state as { gymSheet?: boolean } | undefined)?.gymSheet === true,
  })

  const openSheet = (gym: Gym) => {
    if (search.gym === gym.id) return
    void navigate({
      to: '/boards/find',
      search: (prev) => ({ ...prev, gym: gym.id }),
      state: (prev) => ({ ...prev, gymSheet: true }),
    })
  }

  const closeSheet = () => {
    if (pushedByPage) router.history.back()
    else void navigate({ to: '/boards/find', search: (prev) => ({ ...prev, gym: '' }), replace: true })
  }

  // A gym's sheet opened: bring its card into view. It closed (its own UI, or Back): hand
  // focus back to that gym's card, or to the search box when the card is no longer shown.
  const lastSelected = useRef<string | null>(null)
  useEffect(() => {
    if (selected) {
      lastSelected.current = selected.id
      strip.current
        ?.querySelector(`[data-gym="${selected.id}"]`)
        ?.scrollIntoView?.({ behavior: 'smooth', inline: 'center', block: 'nearest' })
      return
    }
    const id = lastSelected.current
    if (id === null) return
    lastSelected.current = null
    // After the sheet has let go of focus.
    requestAnimationFrame(() => {
      const card = strip.current?.querySelector<HTMLElement>(`[data-gym="${id}"]`)
      ;(card ?? searchBox.current)?.focus()
    })
  }, [selected])

  const pickCard = (gym: Gym) => {
    setPinnedId(gym.id)
    mapRef.current?.flyTo(gym, GYM_ZOOM)
    openSheet(gym)
  }

  const pickPin = (id: string) => {
    const gym = gyms.find((g) => g.id === id)
    if (gym) openSheet(gym)
  }

  const onMoveEnd = (at: LatLng, byUser: boolean) => {
    if (byUser) setPinnedId(null)
    // Re-sorting under a finger that is scrolling the strip would move the cards away, so
    // the new centre waits until the strip is let go.
    if (stripInUse.current) heldCenter.current = at
    else setCenter(at)
  }

  // ── Near me ─────────────────────────────────────────────────────────────────
  const nearMe = useNearMe((at) => {
    setMe(at)
    setCenter(at)
    setPinnedId(null)
    const [nearest] = nearestGyms(gyms, at, 1)
    if (nearest && distanceKm(at, nearest) > FAR_KM) mapRef.current?.fitTo([at, nearest], REGION_ZOOM)
    else mapRef.current?.flyTo(at, NEAR_ME_ZOOM)
  })

  const showMap = loaded && !mapFailed

  return (
    <div className={cn('relative -mx-4 -mb-4 flex min-h-96 flex-1 flex-col', !showMap && 'gap-3 px-4 pb-4')}>
      <h1 className="sr-only">Find a gym</h1>
      {showMap && (
        <div className="absolute inset-0">
          <GymMap
            ref={mapRef}
            gyms={matches}
            selectedId={selected?.id ?? null}
            me={me}
            initialView={initialView}
            onSelect={pickPin}
            onMoveEnd={onMoveEnd}
            onFailed={() => setMapFailed(true)}
          />
        </div>
      )}

      {/* Top: back, search, legend, Near me. */}
      <div className={cn('z-10 space-y-2', showMap && 'pointer-events-none absolute inset-x-0 top-0 p-3')}>
        <div className="pointer-events-auto flex items-center gap-2">
          <Button variant="secondary" size="icon" aria-label="Back" className="shrink-0 shadow" onClick={goBack}>
            <ArrowLeft />
          </Button>
          <div className="relative flex-1">
            <Search className="pointer-events-none absolute top-1/2 left-3 size-4 -translate-y-1/2 text-muted-foreground" />
            <Input
              ref={searchBox}
              type="search"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              disabled={!loaded}
              aria-label="Search a gym, a city or a country"
              placeholder="Search a gym or a city"
              className="h-10 bg-background pl-9 text-base shadow md:text-sm"
            />
          </div>
        </div>
        <div className="flex items-center justify-between gap-2">
          <div className="pointer-events-auto flex items-center gap-3 rounded-full bg-background/90 px-3 py-1 text-xs shadow">
            <span className="flex items-center gap-1.5">
              <span aria-hidden className="size-2.5 rounded-full bg-[#3b82f6]" /> Board known
            </span>
            <span className="flex items-center gap-1.5 text-muted-foreground">
              <span aria-hidden className="box-border size-2.5 rounded-full border-2 border-[#3b82f6]" /> Not
              confirmed
            </span>
          </div>
          {showMap && (
            <Button
              variant="secondary"
              size="sm"
              className="pointer-events-auto shadow"
              onClick={nearMe.locate}
              disabled={nearMe.locating}
            >
              <LocateFixed /> {nearMe.locating ? 'Locating…' : 'Near me'}
            </Button>
          )}
        </div>
        {/* Filters. LED comes from the public list; a board is known only for gyms with a
            setup (reported or confirmed), and only boards some gym has are offered. */}
        {loaded && (
          <div className="pointer-events-auto flex items-center gap-2 overflow-x-auto" role="group" aria-label="Filters">
            <Toggle
              variant="outline"
              size="sm"
              pressed={filters.led}
              onPressedChange={(led) => setFilters((f) => ({ ...f, led }))}
              className="shrink-0 bg-background shadow"
            >
              <Lightbulb /> LED lights
            </Toggle>
            {boards.map((board) => (
              <Toggle
                key={board.layoutId}
                variant="outline"
                size="sm"
                pressed={filters.layoutIds.includes(board.layoutId)}
                onPressedChange={() => toggleBoard(board.layoutId)}
                className="shrink-0 bg-background shadow"
              >
                {board.name} <span className="text-muted-foreground">{board.count}</span>
              </Toggle>
            ))}
          </div>
        )}
        {nearMe.issue && (
          <p role="alert" className="pointer-events-auto rounded-xl border bg-background p-3 text-sm shadow">
            {describeNearMeIssue(nearMe.issue)}
          </p>
        )}
        {loaded && mapFailed && (
          <p role="status" className="flex items-start gap-2 rounded-xl border bg-muted p-3 text-sm text-muted-foreground">
            <WifiOff className="mt-0.5 size-4 shrink-0" />
            The map needs a connection. You can still search the list of gyms.
          </p>
        )}
      </div>

      {state.status === 'failed' && (
        <div role="alert" className="rounded-xl border p-4 text-sm">
          <p>The list of gyms could not load. Check your connection.</p>
          <Button className="mt-3" variant="secondary" size="sm" onClick={retryGyms}>
            Try again
          </Button>
        </div>
      )}

      {/* The gym cards: a strip over the map, or a plain list when there is no map. */}
      <div
        ref={strip}
        onTouchStart={holdStrip}
        onTouchEnd={releaseStrip}
        onTouchCancel={releaseStrip}
        onMouseDown={holdStrip}
        onMouseUp={releaseStrip}
        onMouseLeave={releaseStrip}
        className={cn(
          'z-10 flex gap-2',
          showMap ? 'absolute inset-x-0 bottom-0 snap-x overflow-x-auto p-3' : 'flex-col',
        )}
      >
        {state.status === 'loading' &&
          [0, 1, 2].map((i) => (
            <Skeleton key={i} data-testid="gym-card-placeholder" className="h-24 w-60 shrink-0 rounded-xl" />
          ))}
        {loaded && cards.length === 0 && (
          <div className="w-full rounded-xl border bg-background p-3 text-center text-sm shadow">
            <p className="text-muted-foreground">
              {searching
                ? `No gym matches “${query.trim()}”${filtering ? ' with these filters' : ''}.`
                : 'No gym matches these filters.'}
            </p>
            <Button
              className="mt-2"
              variant="secondary"
              size="sm"
              onClick={() => {
                setQuery('')
                setFilters(NO_FILTERS)
              }}
            >
              {filtering ? 'Clear search and filters' : 'Clear search'}
            </Button>
          </div>
        )}
        {cards.map((gym) => (
          <button
            key={gym.id}
            type="button"
            data-gym={gym.id}
            aria-label={`${gym.name}, ${gym.city}, ${gym.country}. ${statusLabel(gym)}`}
            onClick={() => pickCard(gym)}
            className={cn(
              'rounded-xl border bg-background p-3 text-left shadow outline-none focus-visible:ring-3 focus-visible:ring-ring/50',
              showMap ? 'w-60 shrink-0 snap-center' : 'w-full',
              gym.id === selected?.id && 'ring-2 ring-foreground',
            )}
          >
            <span className="flex items-baseline justify-between gap-2">
              <span className="truncate font-medium">{gym.name}</span>
              {me && <span className="shrink-0 text-xs text-muted-foreground">{formatDistance(distanceKm(me, gym))}</span>}
            </span>
            <span className="block truncate text-xs text-muted-foreground">
              {gym.city}, {gym.country}
            </span>
            <span className="mt-2 block">
              <StatusLine gym={gym} />
            </span>
          </button>
        ))}
      </div>

      <GymSheet gym={selected} onClose={closeSheet} />
    </div>
  )
}
