// The sheet over the map for one gym: its name and place, what we know about its board,
// "I climb here" for a gym with no known board, "This is not correct" for a gym with one,
// the "Tell us" link and its website. Which gym is open lives in the URL (`?gym=`), so
// this component only renders it; FindGym owns opening and closing.

import { useRef, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { ExternalLink } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Drawer, DrawerContent, DrawerDescription, DrawerTitle } from '@/components/ui/drawer'
import { GymFlagSheet } from './GymFlagSheet'
import { CONTACT_EMAIL, displayUrl, openBoardTarget, tellUsHref, tellUsLabel } from './gymLinks'
import { hasFlaggedGym } from './gymReports'
import { gymHoldSetNames, hasSetup, isReported, REPORTED_BY_CLIMBER, type Gym } from './gymsStore'

export function GymSheet({ gym, onClose }: { gym: Gym | null; onClose: () => void }) {
  return (
    <Drawer
      open={gym !== null}
      onOpenChange={(open) => {
        if (!open) onClose()
      }}
      showSwipeHandle
    >
      <DrawerContent>{gym && <GymSheetBody key={gym.id} gym={gym} />}</DrawerContent>
    </Drawer>
  )
}

function GymSheetBody({ gym }: { gym: Gym }) {
  const navigate = useNavigate()
  const holdSets = gymHoldSetNames(gym)
  const [flagOpen, setFlagOpen] = useState(false)
  // Read from the module's memory on every render, so a gym flagged earlier in this
  // page load still says "Sent"; the state only makes this sheet render again.
  const [, setSentTick] = useState(0)
  const flagSent = hasFlaggedGym(gym.id)
  const flagAction = useRef<HTMLButtonElement>(null)

  return (
    <div className="space-y-4 overflow-y-auto px-4 pt-2 pb-6">
      <div>
        <DrawerTitle className="text-xl font-semibold">{gym.name}</DrawerTitle>
        <DrawerDescription>
          {gym.city}, {gym.country}
        </DrawerDescription>
      </div>

      {hasSetup(gym) ? (
        <div className="space-y-3">
          <div className="rounded-xl border p-3">
            <p className="text-xs font-semibold tracking-wide text-muted-foreground uppercase">Board</p>
            <p className="mt-1 font-medium">{gym.boardName}</p>
            <p className="text-sm text-muted-foreground">Set at {gym.angle}°</p>
            {holdSets.length > 0 && (
              <p className="mt-1 text-sm text-muted-foreground">Hold sets: {holdSets.join(', ')}</p>
            )}
            {isReported(gym) && <p className="mt-2 text-sm font-medium">{REPORTED_BY_CLIMBER}</p>}
          </div>
          <Button
            className="w-full"
            size="lg"
            onClick={() => {
              // Built on the tap, not on render: it writes the gym's angle to the store.
              const target = openBoardTarget(gym)
              if (target) void navigate(target)
            }}
          >
            Open this board
          </Button>
          {/* After a flag the action stays focusable (aria-disabled, not disabled), so focus
              has somewhere to return to when the flag sheet closes. */}
          <Button
            ref={flagAction}
            variant="outline"
            className="w-full aria-disabled:opacity-50"
            aria-disabled={flagSent || undefined}
            onClick={() => {
              if (!flagSent) setFlagOpen(true)
            }}
          >
            {flagSent ? 'Sent' : 'This is not correct'}
          </Button>
          <GymFlagSheet
            gym={gym}
            open={flagOpen}
            onOpenChange={setFlagOpen}
            onSent={() => setSentTick((n) => n + 1)}
            returnFocusTo={flagAction}
          />
        </div>
      ) : (
        <div className="space-y-3">
          <div className="rounded-xl border border-dashed p-3">
            <p className="font-medium">Not confirmed</p>
            <p className="mt-1 text-sm text-muted-foreground">
              This gym comes from a public list of MoonBoard locations from May 2026. Nobody has checked
              which board it has, or that it is still there.
            </p>
          </div>
          {/* Starts the add-board flow with this gym chosen (boards/addBoardSearch.ts). The
              tap sends nothing: the report goes out when the board is added. */}
          <Button
            className="w-full"
            size="lg"
            onClick={() => void navigate({ to: '/boards/add', search: { gym: gym.id } })}
          >
            I climb here
          </Button>
        </div>
      )}

      {/* The list's word, not ours, and only a yes: a "no" from May 2026 may be out of date. */}
      {gym.led === true && (
        <p className="text-sm text-muted-foreground">LED lights: yes, according to the public list.</p>
      )}

      <p className="text-sm">
        <a href={tellUsHref(gym)} className="font-medium text-primary underline underline-offset-4">
          {tellUsLabel(gym)}
        </a>
        <span className="text-muted-foreground"> or write to {CONTACT_EMAIL}</span>
      </p>

      {gym.website && (
        <a
          href={gym.website}
          target="_blank"
          rel="noreferrer"
          className="flex items-center gap-1.5 text-sm text-muted-foreground"
        >
          <ExternalLink className="size-3.5" />
          {displayUrl(gym.website)}
        </a>
      )}
    </div>
  )
}
