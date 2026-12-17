// The sheet over the map for one gym: its name and place, every board it lists with its own
// "Open this board", "I climb here" for a gym with no known board, "Another board here? Add
// it" and "Something not right? Tell us" for a gym with one, the "Tell us" link, its
// website and its Instagram profile. Which gym is open lives in the URL (`?gym=`), so this component only renders it;
// FindGym owns opening and closing.

import { useEffect, useRef, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { ExternalLink, Lightbulb, LightbulbOff } from 'lucide-react'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Drawer, DrawerContent, DrawerDescription, DrawerTitle } from '@/components/ui/drawer'
import { cn } from '@/lib/utils'
import { useAuth } from '../auth/AuthProvider'
import { SignInDialog } from '../auth/SignInDialog'
import { boardByLayoutId } from '../board/boards'
import { BoardPicture } from '../boards/BoardPicture'
import { GymAddBoardSheet } from './GymAddBoardSheet'
import { GymFlagSheet } from './GymFlagSheet'
import { CONTACT_EMAIL, displayUrl, instagramUrl, openBoardTarget, tellUsHref, tellUsLabel } from './gymLinks'
import { hasFlaggedGym } from './gymReports'
import {
  boardHoldSetNames,
  gymBoards,
  hasBoards,
  isReportedBoard,
  REPORTED_BY_CLIMBER,
  unlistedBoards,
  type Gym,
  type GymBoard,
} from './gymsStore'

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
  const boards = gymBoards(gym)
  const profile = instagramUrl(gym.instagram)
  const [flagOpen, setFlagOpen] = useState(false)
  // Read from the module's memory on every render, so a gym flagged earlier in this
  // page load still says "Sent"; the state only makes this sheet render again.
  const [, setSentTick] = useState(0)
  const flagSent = hasFlaggedGym(gym.id)
  const flagAction = useRef<HTMLButtonElement>(null)

  // "Another board here? Add it" takes an account: the database adds a further board only
  // for a signed-in climber. A tap without one opens sign-in and remembers the intent, and
  // the add sheet opens when the session lands (the pattern of lists/useAddToList.tsx).
  const { status, isRestoring } = useAuth()
  const signedIn = status !== 'signedOut'
  const [addOpen, setAddOpen] = useState(false)
  const [signInOpen, setSignInOpen] = useState(false)
  const [resume, setResume] = useState(false)
  const addAction = useRef<HTMLButtonElement>(null)
  // Shown among the boards of a gym that lists one, when it lacks at least one board type.
  const lacksABoardType = unlistedBoards(gym).length > 0

  function addAnotherBoard() {
    if (signedIn) return setAddOpen(true)
    setResume(true)
    // While the session is still being restored, who is asking is not known yet: the
    // effect below goes on once it is.
    if (!isRestoring) setSignInOpen(true)
  }

  useEffect(() => {
    if (!resume || isRestoring) return
    if (signedIn) {
      setResume(false)
      setAddOpen(true)
    } else if (!signInOpen) {
      // The tap came during the restore, and there turned out to be no session.
      setSignInOpen(true)
    }
  }, [resume, isRestoring, signedIn, signInOpen])

  return (
    <div className="space-y-4 overflow-y-auto px-4 pt-2 pb-6">
      <div>
        <DrawerTitle className="text-xl font-semibold">{gym.name}</DrawerTitle>
        <DrawerDescription>
          {gym.city}, {gym.country}
        </DrawerDescription>
      </div>

      {hasBoards(gym) ? (
        <div className="space-y-3">
          {/* The LED flag is about the gym, not one board of it, so it is said once: in the
              box of a gym's one board, and above the boxes of a gym with several. */}
          {boards.length > 1 && gym.led !== undefined && (
            <div>
              <LedBadge led={gym.led} />
            </div>
          )}
          {boards.map((listed) => (
            <BoardBox
              key={`${listed.layoutId}-${listed.angle}`}
              listed={listed}
              led={boards.length === 1 ? gym.led : undefined}
              // With several boards each button says which one it opens.
              openLabel={boards.length > 1 ? `Open this board: ${listed.boardName} at ${listed.angle}°` : undefined}
              onOpen={() => {
                // Built on the tap, not on render: it writes the gym's angle to the store.
                const target = openBoardTarget(listed)
                if (target) void navigate(target)
              }}
            />
          ))}
          {/* For a board type the gym does not list. One it lists at another angle, or with
              other hold sets, is a matter for "Tell us" below. */}
          {lacksABoardType && (
            <Button ref={addAction} variant="outline" size="lg" className="w-full" onClick={addAnotherBoard}>
              Another board here? Add it
            </Button>
          )}
          <SignInDialog
            open={signInOpen}
            onOpenChange={(next) => {
              setSignInOpen(next)
              // Dismissed without a sign-in: drop the intent, so a later, unrelated sign-in
              // does not open the add sheet on this gym.
              if (!next && !signedIn) setResume(false)
            }}
            title="Sign in to add a board"
          />
          <GymAddBoardSheet gym={gym} open={addOpen} onOpenChange={setAddOpen} returnFocusTo={addAction} />
          {/* After a flag the action stays focusable (aria-disabled, not disabled), so focus
              has somewhere to return to when the flag sheet closes. */}
          <div className="text-center">
            <Button
              ref={flagAction}
              variant="link"
              size="sm"
              className="text-muted-foreground aria-disabled:opacity-50"
              aria-disabled={flagSent || undefined}
              onClick={() => {
                if (!flagSent) setFlagOpen(true)
              }}
            >
              {flagSent ? 'Thanks, sent' : 'Something not right? Tell us'}
            </Button>
          </div>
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

      {/* A gym with a board has the flag link above for this; one without has only email. */}
      {!hasBoards(gym) && (
        <p className="text-sm">
          <a href={tellUsHref(gym)} className="font-medium text-primary underline underline-offset-4">
            {tellUsLabel(gym)}
          </a>
          <span className="text-muted-foreground"> or write to {CONTACT_EMAIL}</span>
        </p>
      )}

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

      {profile && (
        <a
          href={profile}
          target="_blank"
          rel="noreferrer"
          className="flex items-center gap-1.5 text-sm text-muted-foreground"
        >
          <ExternalLink className="size-3.5" />@{gym.instagram}
        </a>
      )}
    </div>
  )
}

/** The public list's word from May 2026 on LED lights, so a "no" is worded as what is listed. */
function LedBadge({ led, className }: { led: boolean; className?: string }) {
  return led ? (
    <Badge variant="secondary" className={className}>
      <Lightbulb /> LED lights
    </Badge>
  ) : (
    <Badge variant="outline" className={cn('text-muted-foreground', className)}>
      <LightbulbOff /> No LED lights listed
    </Badge>
  )
}

/** One board of a gym: its picture, name, angle, known hold sets and whose word it is, and
 *  the button that opens it at that angle. `led` is the gym's LED flag, for the box of a
 *  gym's one board. */
function BoardBox({
  listed,
  led,
  openLabel,
  onOpen,
}: {
  listed: GymBoard
  led?: boolean
  openLabel?: string
  onOpen: () => void
}) {
  const board = boardByLayoutId(listed.layoutId)
  const holdSets = boardHoldSetNames(listed)
  return (
    <div className="space-y-3">
      <div className="flex items-center gap-3 rounded-xl border p-3">
        {board && (
          <BoardPicture
            board={board}
            visibleHoldSetIds={listed.holdSets ? new Set(listed.holdSets) : undefined}
            className="w-16 shrink-0"
          />
        )}
        <div className="min-w-0 flex-1">
          <p className="text-xs font-semibold tracking-wide text-muted-foreground uppercase">Board</p>
          <p className="mt-1 font-medium">{listed.boardName}</p>
          <p className="text-sm text-muted-foreground">Set at {listed.angle}°</p>
          {holdSets.length > 0 && <p className="mt-1 text-sm text-muted-foreground">Hold sets: {holdSets.join(', ')}</p>}
          {led !== undefined && <LedBadge led={led} className="mt-2" />}
          {isReportedBoard(listed) && <p className="mt-2 text-sm font-medium">{REPORTED_BY_CLIMBER}</p>}
        </div>
      </div>
      <Button className="w-full" size="lg" aria-label={openLabel} onClick={onOpen}>
        Open this board
      </Button>
    </div>
  )
}
