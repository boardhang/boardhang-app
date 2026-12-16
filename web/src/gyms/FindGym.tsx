// "Find a gym" (`/boards/find`): a map of gyms with a MoonBoard, a search box and a strip
// of gym cards that follows the map. Opened from the boards drawer and the first-run
// page; works with no board added and signed out. See docs/gym-directory.md.
//
// The cards are the keyboard and screen-reader route to every gym (the map's pins are
// canvas), and they keep working when the map cannot load.

import { useEffect, useMemo, useRef, useState } from 'react'
import { useNavigate, useRouter, useRouterState, useSearch } from '@tanstack/react-router'
import { ArrowLeft, LocateFixed, Search, WifiOff } from 'lucide-react'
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
  areaHolds,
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
  type MapArea,
} from './gymSearch'
import {
  boardLabel,
  boardLine,
  ensureGymsLoaded,
  gymBoards,
  gymLayoutIds,
  hasBoards,
  isReportedBoard,
  REPORTED_BY_CLIMBER,
  retryGyms,
  useGyms,
  type Gym,
} from './gymsStore'
import { describeNearMeIssue, useNearMe } from './useNearMe'

/** Europe, where most of the list is: the view with no link and no location. */
const DEFAULT_VIEW: MapView = { center: { lat: 50, lng: 10 }, zoom: 3.3 }
const GYM_ZOOM = 13
const REGION_ZOOM = 10
const NEAR_ME_ZOOM = 9
/** A scroll of the strip counts as the user's for this long after they last touched it. */
const STRIP_TOUCH_MS = 3000
/** How long after a strip scroll a map move still counts as caused by it. */
const STRIP_MOVE_MS = 2500
/** The strip has stopped scrolling when it has been still this long. */
const SCROLL_SETTLE_MS = 140
/** Beyond this, "Near me" shows the user and the nearest gym together. */
const FAR_KM = 200

/** The card's state for a screen reader: every board the gym lists, and whose word each is. */
function statusLabel(gym: Gym): string {
  return hasBoards(gym) ? gymBoards(gym).map(boardLabel).join('. ') : 'Not confirmed'
}

/** A board's name on a filter pill: "MoonBoard Masters 2019" is "MoonBoard 2019" there. */
function pillName(name: string): string {
  return name.replace(' Masters', '')
}

/** What the gym lists: each board on a line of its own, with "Reported by a climber" under
 *  a board that is one. */
function StatusLine({ gym }: { gym: Gym }) {
  if (!hasBoards(gym)) return <span className="block truncate text-sm text-muted-foreground">Not confirmed</span>
  return (
    <>
      {gymBoards(gym).map((board, i) => (
        <span key={`${board.layoutId}-${board.angle}`} className={cn('block', i > 0 && 'mt-1')}>
          <span className="block truncate text-sm">{boardLine(board)}</span>
          {isReportedBoard(board) && (
            <span className="mt-0.5 block truncate text-xs text-muted-foreground">{REPORTED_BY_CLIMBER}</span>
          )}
        </span>
      ))}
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
  const [me, setMe] = useState<LatLng | null>(null)
  const [mapFailed, setMapFailed] = useState(false)
  const mapRef = useRef<GymMapHandle>(null)
  const strip = useRef<HTMLDivElement>(null)
  const searchBox = useRef<HTMLInputElement>(null)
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
  // What the map shows, as of the last move that counts for the cards (see onMoveEnd).
  const [area, setArea] = useState<MapArea | null>(null)
  // The cards' order: nearest first from the user's position once "Near me" has it, and
  // from the middle of the map until then.
  const origin = me ?? area?.center ?? initialView.center

  // The map is of gyms that list a board (reported or confirmed). A gym without one stays
  // in the list for the add-board flow's picker, and a link with its id still opens its
  // sheet; it has no pin and no card.
  const shown = useMemo(() => gyms.filter(hasBoards), [gyms])

  const [filters, setFilters] = useState<GymFilters>(NO_FILTERS)
  const boards = useMemo(() => boardsPresent(shown), [shown])
  const filtering = hasFilters(filters)
  const toggleBoard = (layoutId: number) =>
    setFilters((f) => ({
      ...f,
      layoutIds: f.layoutIds.includes(layoutId)
        ? f.layoutIds.filter((id) => id !== layoutId)
        : [...f.layoutIds, layoutId],
    }))

  // What the pins and the cards show: the gyms that pass the filters and match the search.
  const matches = useMemo(() => searchGyms(filterGyms(shown, filters), query), [shown, filters, query])
  const searching = query.trim() !== ''

  // The cards are the gyms on the part of the map in view; a search shows every match
  // (and fits the map to them). With no map, or before it has shown, they are all the gyms.
  const cards = useMemo(() => {
    const inView = area && !searching && !mapFailed ? matches.filter((gym) => areaHolds(area, gym)) : matches
    return nearestGyms(inView, origin)
  }, [matches, origin, area, searching, mapFailed])

  // Each pill's number: the gyms with that board among what the cards would show with no
  // board filter on, so it follows the map and the search. A gym counts once under each
  // board type it has. The pills themselves stay put.
  const boardCounts = useMemo(() => {
    const found = searchGyms(shown, query)
    const inView = area && !searching && !mapFailed ? found.filter((gym) => areaHolds(area, gym)) : found
    const counts = new Map<number, number>()
    for (const gym of inView) {
      for (const layoutId of gymLayoutIds(gym)) counts.set(layoutId, (counts.get(layoutId) ?? 0) + 1)
    }
    return counts
  }, [shown, query, area, searching, mapFailed])

  // A search moves the map to its matches.
  useEffect(() => {
    if (searching && matches.length > 0) {
      movedByStrip.current = 0
      mapRef.current?.fitTo(matches, GYM_ZOOM - 1)
    }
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

  // ── Scrolling the cards moves the map ───────────────────────────────────────
  // When the user scrolls the strip and it comes to rest, the map centres on the card in
  // the middle and marks its pin. Only the user's own scrolls count: the strip also
  // scrolls when a sheet opens and when the cards change.
  const [focusId, setFocusId] = useState<string | null>(null)
  const stripTouchedAt = useRef(0)
  const scrollTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  // When a strip scroll last asked the map to show a gym. The map moves that follow (it
  // zooms in on a cluster, say) must not change the cards the user is scrolling through.
  // It lapses, so a later move the page did not ask for (a resize) is not dropped.
  const movedByStrip = useRef(0)
  const touchStrip = () => {
    stripTouchedAt.current = Date.now()
  }
  useEffect(() => () => clearTimeout(scrollTimer.current), [])

  const focusMiddleCard = () => {
    const el = strip.current
    // With a sheet open the map belongs to that gym: the strip scrolls its card into view.
    if (!el || selected) return
    const middle = el.getBoundingClientRect().left + el.clientWidth / 2
    let best: { id: string; off: number } | null = null
    for (const card of el.querySelectorAll<HTMLElement>('[data-gym]')) {
      const box = card.getBoundingClientRect()
      const off = Math.abs(box.left + box.width / 2 - middle)
      if (!best || off < best.off) best = { id: card.dataset.gym ?? '', off }
    }
    const gym = best && matches.find((g) => g.id === best.id)
    if (!gym || gym.id === focusId) return
    setFocusId(gym.id)
    movedByStrip.current = Date.now()
    mapRef.current?.showGym(gym)
  }

  const onStripScroll = () => {
    if (!showMap || Date.now() - stripTouchedAt.current > STRIP_TOUCH_MS) return
    stripTouchedAt.current = Date.now()
    clearTimeout(scrollTimer.current)
    scrollTimer.current = setTimeout(focusMiddleCard, SCROLL_SETTLE_MS)
  }

  const pickCard = (gym: Gym) => {
    setFocusId(gym.id)
    movedByStrip.current = 0
    mapRef.current?.flyTo(gym, GYM_ZOOM)
    openSheet(gym)
  }

  const pickPin = (id: string) => {
    const gym = gyms.find((g) => g.id === id)
    if (!gym) return
    // The pin stays the marked one after the sheet closes.
    setFocusId(gym.id)
    openSheet(gym)
  }

  const onMoveEnd = (next: MapArea, byUser: boolean) => {
    if (byUser) movedByStrip.current = 0
    else if (Date.now() - movedByStrip.current < STRIP_MOVE_MS) return
    setArea(next)
  }

  // An empty part of the map: go to the gym nearest its middle.
  const showNearest = () => {
    const [nearest] = nearestGyms(matches, area?.center ?? origin, 1)
    if (!nearest) return
    movedByStrip.current = 0
    mapRef.current?.flyTo(nearest, REGION_ZOOM)
  }

  // ── Near me ─────────────────────────────────────────────────────────────────
  const nearMe = useNearMe((at) => {
    setMe(at)
    setFocusId(null)
    movedByStrip.current = 0
    // The cards are re-sorted from here: start at the nearest.
    strip.current?.scrollTo?.({ left: 0 })
    const [nearest] = nearestGyms(shown, at, 1)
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
            selectedId={selected?.id ?? focusId}
            me={me}
            initialView={initialView}
            onSelect={pickPin}
            onMoveEnd={onMoveEnd}
            onFailed={() => setMapFailed(true)}
          />
        </div>
      )}

      {/* Top: back, search, Near me. */}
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
        <div className="flex items-center justify-end gap-2">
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
        {/* Filters: only the boards some gym has are offered. */}
        {loaded && (
          <div className="pointer-events-auto flex items-center gap-2 overflow-x-auto" role="group" aria-label="Filters">
            {boards.map((board) => (
              <Toggle
                key={board.layoutId}
                variant="outline"
                size="sm"
                pressed={filters.layoutIds.includes(board.layoutId)}
                onPressedChange={() => toggleBoard(board.layoutId)}
                className="shrink-0 bg-background shadow"
              >
                {pillName(board.name)}{' '}
                <span className="text-muted-foreground">{boardCounts.get(board.layoutId) ?? 0}</span>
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
        onScroll={onStripScroll}
        onWheel={touchStrip}
        onTouchMove={touchStrip}
        onKeyDown={touchStrip}
        onTouchStart={touchStrip}
        onTouchEnd={touchStrip}
        onMouseDown={touchStrip}
        className={cn(
          'z-10 flex gap-2',
          showMap ? 'absolute inset-x-0 bottom-0 snap-x overflow-x-auto p-3' : 'flex-col',
        )}
      >
        {state.status === 'loading' &&
          [0, 1, 2].map((i) => (
            <Skeleton key={i} data-testid="gym-card-placeholder" className="h-24 w-60 shrink-0 rounded-xl" />
          ))}
        {loaded && cards.length === 0 && matches.length > 0 && (
          <div className="w-full rounded-xl border bg-background p-3 text-center text-sm shadow">
            <p className="text-muted-foreground">No gyms in this part of the map.</p>
            <Button className="mt-2" variant="secondary" size="sm" onClick={showNearest}>
              Go to the nearest
            </Button>
          </div>
        )}
        {loaded && matches.length === 0 && (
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
              gym.id === (selected?.id ?? focusId) && 'ring-2 ring-foreground',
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
