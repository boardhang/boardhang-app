// The sheet that answers "Is this board at a gym?" on the add-board setup page: a search
// over the gym list, as a list or on a map. Only a gym on the list can be chosen; there is
// no way to add one. No position is read here: the map starts on the same view for everyone.
//
// The sheet takes one history entry while open (useHistoryBackClose), so Back closes it
// and stays on the setup page.

import { useEffect, useMemo, useRef, useState, type RefObject } from 'react'
import { List, Map as MapIcon } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Drawer, DrawerContent, DrawerDescription, DrawerHeader, DrawerTitle } from '@/components/ui/drawer'
import { Input } from '@/components/ui/input'
import { Skeleton } from '@/components/ui/skeleton'
import { ToggleGroup, ToggleGroupItem } from '@/components/ui/toggle-group'
import { useHistoryBackClose } from '../beta/useHistoryBackClose'
import { GymMap, type GymMapHandle, type MapView } from '../gyms/GymMap'
import { searchGyms } from '../gyms/gymSearch'
import {
  boardLabel,
  boardLine,
  gymBoards,
  hasBoards,
  isReportedBoard,
  REPORTED_BY_CLIMBER,
  type Gym,
} from '../gyms/gymsStore'

/** How many matches the sheet lists. A broader search says to keep typing. */
export const GYM_PICKER_LIMIT = 50

/** The key of the sheet's history entry. */
const HISTORY_KEY = 'gymPicker'

/** Europe, where most of the list is. */
const MAP_START: MapView = { center: { lat: 50, lng: 10 }, zoom: 3.3 }
/** How close a search brings the map to a single match. */
const MATCH_ZOOM = 12

type View = 'list' | 'map'

interface GymPickerProps {
  open: boolean
  onOpenChange: (open: boolean) => void
  /** The gym list. Empty while it loads. */
  gyms: Gym[]
  /** Whether the list is still loading: placeholders stand in for the matches. */
  loading: boolean
  onPick: (gym: Gym) => void
  /** What gets focus when the sheet closes: the row that opened it. */
  returnFocusTo: RefObject<HTMLElement | null>
}

export function GymPicker({ open, onOpenChange, gyms, loading, onPick, returnFocusTo }: GymPickerProps) {
  const [query, setQuery] = useState('')
  const [view, setView] = useState<View>('list')
  /** The gym whose pin was tapped: shown in a card, chosen with its button. */
  const [tappedId, setTappedId] = useState<string | null>(null)
  const [mapFailed, setMapFailed] = useState(false)
  /** The map has shown: a search typed before that is fitted then. */
  const [mapReady, setMapReady] = useState(false)
  const searchBox = useRef<HTMLInputElement>(null)
  const mapRef = useRef<GymMapHandle>(null)

  const close = (next: boolean) => {
    // A query belongs to one visit: the next one starts on the prompt again.
    if (!next) {
      setQuery('')
      setView('list')
      setTappedId(null)
      // The next visit tries the map afresh.
      setMapFailed(false)
      setMapReady(false)
    }
    onOpenChange(next)
  }
  useHistoryBackClose(open, () => close(false), HISTORY_KEY)

  const searching = query.trim() !== ''
  const matches = useMemo(
    () => (open && searching && !loading ? searchGyms(gyms, query) : []),
    [open, searching, loading, gyms, query],
  )
  const shown = matches.slice(0, GYM_PICKER_LIMIT)

  // The map shows every gym, or the matches of a search, and moves to them.
  const onMap = view === 'map' && !mapFailed
  const mapGyms = searching ? matches : gyms
  const tapped = tappedId === null ? null : (mapGyms.find((gym) => gym.id === tappedId) ?? null)
  useEffect(() => {
    if (onMap && mapReady && searching && matches.length > 0) mapRef.current?.fitTo(matches, MATCH_ZOOM)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [query, onMap, mapReady, loading])

  const pick = (gym: Gym) => {
    onPick(gym)
    close(false)
  }

  return (
    <Drawer open={open} onOpenChange={close} showSwipeHandle>
      <DrawerContent initialFocus={searchBox} finalFocus={returnFocusTo}>
        <DrawerHeader className="pb-2">
          <DrawerTitle>Which gym?</DrawerTitle>
          <DrawerDescription className="sr-only">
            Search the list of gyms with a MoonBoard, or find the gym on the map.
          </DrawerDescription>
          <div className="mt-2 flex items-center gap-2">
            <Input
              ref={searchBox}
              type="search"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              placeholder="Search a gym or a city"
              aria-label="Search a gym or a city"
              autoComplete="off"
              className="h-10 min-w-0 flex-1 text-base md:text-sm"
            />
            <ToggleGroup
              value={[view]}
              onValueChange={(next) => {
                const picked = next[0] as View | undefined
                if (!picked) return
                setView(picked)
                setMapReady(false)
              }}
              variant="outline"
              aria-label="Show the gyms as"
              className="shrink-0"
            >
              <ToggleGroupItem value="list" aria-label="List" className="h-10 px-3">
                <List />
              </ToggleGroupItem>
              <ToggleGroupItem value="map" aria-label="Map" className="h-10 px-3">
                <MapIcon />
              </ToggleGroupItem>
            </ToggleGroup>
          </div>
        </DrawerHeader>

        {onMap ? (
          // The map takes its own drags: the sheet must not read them as a swipe to close.
          <div data-base-ui-swipe-ignore className="relative h-[55vh] overflow-hidden border-t">
            {loading ? (
              <Skeleton className="size-full rounded-none" />
            ) : (
              <GymMap
                ref={mapRef}
                gyms={mapGyms}
                selectedId={tapped?.id ?? null}
                me={null}
                initialView={MAP_START}
                onSelect={setTappedId}
                onMoveEnd={() => setMapReady(true)}
                onFailed={() => setMapFailed(true)}
              />
            )}
            {/* Over the map's own controls: the hint at the top, the tapped gym's card at the
                bottom, where the map's credit line is. */}
            <div aria-live="polite" className="pointer-events-none absolute inset-0 z-10 flex flex-col justify-between p-3">
              {!tapped && !loading ? (
                <p className="mx-auto w-fit rounded-full bg-background/90 px-3 py-1 text-xs text-muted-foreground shadow">
                  {searching && matches.length === 0 ? 'No gym matches.' : 'Tap a gym on the map.'}
                </p>
              ) : (
                <span />
              )}
              {tapped && (
                <div className="pointer-events-auto mb-[env(safe-area-inset-bottom)] flex items-center gap-3 rounded-xl border bg-background p-3 shadow">
                  <div className="min-w-0 flex-1">
                    <div className="truncate text-sm font-medium">{tapped.name}</div>
                    <div className="truncate text-xs text-muted-foreground">
                      {tapped.city}, {tapped.country}
                    </div>
                    {hasBoards(tapped) ? (
                      gymBoards(tapped).map((board) => (
                        <div key={`${board.layoutId}-${board.angle}`} className="truncate text-xs text-muted-foreground">
                          {boardLine(board)}
                        </div>
                      ))
                    ) : (
                      <div className="truncate text-xs text-muted-foreground">No board listed yet</div>
                    )}
                  </div>
                  <Button className="shrink-0" onClick={() => pick(tapped)}>
                    Choose
                  </Button>
                </div>
              )}
            </div>
          </div>
        ) : (
          <div
            aria-live="polite"
            className="h-[55vh] space-y-1 overflow-y-auto px-4 pb-[calc(1.5rem+env(safe-area-inset-bottom))]"
          >
            {view === 'map' && mapFailed && (
              <p role="status" className="px-2 pt-2 text-center text-sm text-muted-foreground">
                The map needs a connection. You can still search the list.
              </p>
            )}
            {loading ? (
              [0, 1, 2].map((i) => (
                <Skeleton key={i} data-testid="gym-picker-placeholder" className="h-12 w-full rounded-md" />
              ))
            ) : !searching ? (
              <p className="px-2 py-6 text-center text-sm text-muted-foreground">Type the name of a gym or a city.</p>
            ) : shown.length === 0 ? (
              <p className="px-2 py-6 text-center text-sm text-muted-foreground">
                No gym matches. Only gyms on the list can be chosen
              </p>
            ) : (
              <>
                {shown.map((gym) => {
                  const place = `${gym.name}, ${gym.city}, ${gym.country}`
                  const label = [place, ...gymBoards(gym).map(boardLabel)].join('. ')
                  return (
                    <button
                      key={gym.id}
                      type="button"
                      data-gym={gym.id}
                      aria-label={label}
                      onClick={() => pick(gym)}
                      className="flex w-full min-w-0 flex-col rounded-md px-2 py-2 text-left outline-none transition-colors hover:bg-accent/50 focus-visible:ring-3 focus-visible:ring-ring/50"
                    >
                      <span className="truncate text-sm font-medium">{gym.name}</span>
                      <span className="truncate text-xs text-muted-foreground">
                        {gym.city}, {gym.country}
                      </span>
                      {gymBoards(gym).map((board) => (
                        <span key={`${board.layoutId}-${board.angle}`} className="truncate text-xs text-muted-foreground">
                          {boardLine(board)}
                          {isReportedBoard(board) && ` · ${REPORTED_BY_CLIMBER}`}
                        </span>
                      ))}
                    </button>
                  )
                })}
                {matches.length > shown.length && (
                  <p className="px-2 pt-2 text-center text-xs text-muted-foreground">
                    Showing the first {GYM_PICKER_LIMIT}. Keep typing to narrow the list.
                  </p>
                )}
              </>
            )}
          </div>
        )}
      </DrawerContent>
    </Drawer>
  )
}
