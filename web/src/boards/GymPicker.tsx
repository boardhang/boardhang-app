// The sheet that answers "Is this board at a gym?" on the add-board setup page: a search
// over the gym list. Only a gym on the list can be chosen; there is no way to add one.
// It asks for nothing but text: no position is read here.
//
// The sheet takes one history entry while open (useHistoryBackClose), so Back closes it
// and stays on the setup page.

import { useRef, useState, type RefObject } from 'react'
import { Drawer, DrawerContent, DrawerDescription, DrawerHeader, DrawerTitle } from '@/components/ui/drawer'
import { Input } from '@/components/ui/input'
import { Skeleton } from '@/components/ui/skeleton'
import { useHistoryBackClose } from '../beta/useHistoryBackClose'
import { searchGyms } from '../gyms/gymSearch'
import { hasSetup, isReported, type Gym } from '../gyms/gymsStore'

/** How many matches the sheet lists. A broader search says to keep typing. */
export const GYM_PICKER_LIMIT = 50

/** The key of the sheet's history entry. */
const HISTORY_KEY = 'gymPicker'

/** A gym's listed setup as one line, or null when it has none. */
function listedSetupText(gym: Gym): string | null {
  return hasSetup(gym) ? `${gym.boardName} · ${gym.angle}°` : null
}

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
  const searchBox = useRef<HTMLInputElement>(null)

  const close = (next: boolean) => {
    // A query belongs to one visit: the next one starts on the prompt again.
    if (!next) setQuery('')
    onOpenChange(next)
  }
  useHistoryBackClose(open, () => close(false), HISTORY_KEY)

  const searching = query.trim() !== ''
  const matches = open && searching && !loading ? searchGyms(gyms, query) : []
  const shown = matches.slice(0, GYM_PICKER_LIMIT)

  return (
    <Drawer open={open} onOpenChange={close} showSwipeHandle>
      <DrawerContent initialFocus={searchBox} finalFocus={returnFocusTo}>
        <DrawerHeader className="pb-2">
          <DrawerTitle>Which gym?</DrawerTitle>
          <DrawerDescription className="sr-only">Search the list of gyms with a MoonBoard.</DrawerDescription>
          <Input
            ref={searchBox}
            type="search"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="Search a gym or a city"
            aria-label="Search a gym or a city"
            autoComplete="off"
            className="mt-2 h-10 text-base md:text-sm"
          />
        </DrawerHeader>

        <div
          aria-live="polite"
          className="h-[55vh] space-y-1 overflow-y-auto px-4 pb-[calc(1.5rem+env(safe-area-inset-bottom))]"
        >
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
                const setup = listedSetupText(gym)
                const place = `${gym.name}, ${gym.city}, ${gym.country}`
                const label = [place, setup, isReported(gym) ? 'Reported by a climber' : null]
                  .filter((part) => part !== null)
                  .join('. ')
                return (
                  <button
                    key={gym.id}
                    type="button"
                    data-gym={gym.id}
                    aria-label={label}
                    onClick={() => {
                      onPick(gym)
                      close(false)
                    }}
                    className="flex w-full min-w-0 flex-col rounded-md px-2 py-2 text-left outline-none transition-colors hover:bg-accent/50 focus-visible:ring-3 focus-visible:ring-ring/50"
                  >
                    <span className="truncate text-sm font-medium">{gym.name}</span>
                    <span className="truncate text-xs text-muted-foreground">
                      {gym.city}, {gym.country}
                    </span>
                    {setup && (
                      <span className="truncate text-xs text-muted-foreground">
                        {setup}
                        {isReported(gym) && ' · Reported by a climber'}
                      </span>
                    )}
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
      </DrawerContent>
    </Drawer>
  )
}
