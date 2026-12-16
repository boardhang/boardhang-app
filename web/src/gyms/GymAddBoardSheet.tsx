// "Another board here? Add it" for a gym that lists a board: a small sheet over the gym
// sheet where a signed-in climber picks a board type the gym does not list, and its angle,
// and sends it as a report. The gym's sheet opens this one only for a signed-in climber.
// Nothing is added on the device: this is for a board the climber may already have in the
// app, or does not want there.
//
// The sheet waits for the answer, as the flag sheet does. Added: it closes with a thank-you
// and the gym's sheet shows the board. Anything else shows a line and keeps it open.
//
// The sheet takes one history entry while open (useHistoryBackClose), so Back closes it
// and leaves the gym sheet open.

import { useEffect, useRef, useState, type RefObject } from 'react'
import { Loader2 } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Drawer, DrawerContent, DrawerDescription, DrawerHeader, DrawerTitle } from '@/components/ui/drawer'
import { useHistoryBackClose } from '../beta/useHistoryBackClose'
import { boardNameWithoutBrand } from '../boards/boardDisplay'
import { BoardAnglePicker } from './BoardAnglePicker'
import { addedThanks, hasSession, reportGymSetup, showLine, type ReportOutcome } from './gymReports'
import { gymBoards, unlistedBoards, type Gym } from './gymsStore'

/** The key of the sheet's history entry. */
const HISTORY_KEY = 'gymAddBoard'

/** The line shown in the sheet when the board was not added. `signedIn` is whether the
 *  client still holds a session; it matters for one answer only. */
function notAddedLine(outcome: Exclude<ReportOutcome, { result: 'applied' }>, signedIn: boolean): string {
  switch (outcome.result) {
    case 'already-known':
      return outcome.board
        ? `Not added. This gym already lists a ${boardNameWithoutBrand(outcome.board.boardName)} at ${outcome.board.angle}°.`
        : 'Not added. This gym already lists this board.'
    // The database does not accept the account (its email is not confirmed, or it is
    // closed). With no session left, the climber was signed out since the sheet opened.
    case 'sign-in-needed':
      return signedIn
        ? 'Not added. This account cannot add boards to gyms.'
        : 'Not added. Sign in to add a board to this gym.'
    case 'further-limit':
    case 'limit':
      return 'Not added today. Try again tomorrow.'
    // Sent from this device before. Not "not added": the gym may list it by now, or the
    // owner may have taken it off again.
    case 'already-sent':
      return 'You have already sent this board for this gym.'
    case 'invalid':
      return 'Not added. That board and angle do not go together.'
    case 'unavailable':
      return 'Not sent. Check your connection and try again.'
  }
}

interface GymAddBoardSheetProps {
  gym: Gym
  open: boolean
  onOpenChange: (open: boolean) => void
  /** What gets focus when the sheet closes: the action that opened it. */
  returnFocusTo: RefObject<HTMLElement | null>
}

export function GymAddBoardSheet({ gym, open, onOpenChange, returnFocusTo }: GymAddBoardSheetProps) {
  const [picked, setPicked] = useState<number | null>(null)
  const [angle, setAngle] = useState<number | null>(null)
  const [sending, setSending] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const title = useRef<HTMLHeadingElement>(null)
  // Which visit this is: bumped on every close, so an answer that arrives after the sheet
  // was closed can tell it belongs to an earlier one.
  const visit = useRef(0)

  const close = (next: boolean) => {
    // What was picked belongs to one visit: the next one starts with nothing chosen.
    if (!next) {
      visit.current += 1
      setPicked(null)
      setAngle(null)
      setProblem(null)
      // A call that is still out belongs to the visit that made it: the next one does not
      // wait for it.
      setSending(false)
    }
    onOpenChange(next)
  }
  useHistoryBackClose(open, () => close(false), HISTORY_KEY)

  useEffect(() => {
    if (open) title.current?.focus()
  }, [open])

  const listed = gymBoards(gym)
  // Read from the gym on every render: an answer can bring a longer list, and a board
  // that is listed by then is no longer on offer, chosen or not.
  const offered = unlistedBoards(gym)
  const layoutId = offered.some((board) => board.layoutId === picked) ? picked : null

  const blocked = layoutId === null || angle === null
  const blockedLine = layoutId === null ? 'Choose a board to add.' : 'Choose the angle to add it.'

  async function send() {
    if (sending || layoutId === null || angle === null) return
    setSending(true)
    setProblem(null)
    const sentIn = visit.current
    // Hold sets are not asked for here, so they go as not known.
    const outcome = await reportGymSetup(gym.id, { layoutId, angle })
    const signedIn = outcome.result === 'sign-in-needed' && (await hasSession())
    // The sheet may have been closed meanwhile, and be open again. That visit is not this
    // answer's to close, to give a problem it did not have, or to take off its own wait.
    const sameVisit = visit.current === sentIn
    if (sameVisit) setSending(false)
    if (outcome.result === 'applied') {
      showLine('success', addedThanks(gym))
      if (sameVisit) close(false)
      return
    }
    if (sameVisit) setProblem(notAddedLine(outcome, signedIn))
  }

  return (
    <Drawer open={open} onOpenChange={close} showSwipeHandle>
      <DrawerContent initialFocus={title} finalFocus={returnFocusTo}>
        <DrawerHeader className="pb-2 group-data-[swipe-axis=y]/drawer-popup:text-left">
          <DrawerTitle ref={title} tabIndex={-1} className="outline-none">
            Which board is also here?
          </DrawerTitle>
          <DrawerDescription>
            Listed now: {listed.map((entry) => `${entry.boardName} at ${entry.angle}°`).join(', ')}
          </DrawerDescription>
        </DrawerHeader>

        <div className="space-y-4 overflow-y-auto px-4 pt-2 pb-[calc(1.5rem+env(safe-area-inset-bottom))]">
          <BoardAnglePicker
            boards={offered}
            layoutId={layoutId}
            angle={layoutId === null ? null : angle}
            onChange={(next) => {
              setPicked(next.layoutId)
              setAngle(next.angle)
            }}
            boardsLabel="The board to add"
            anglesLabel="Its angle"
          />

          <p className="text-sm text-muted-foreground">
            The board is added to this gym, shown as reported by a climber. Nothing changes in your own boards.
          </p>

          {problem && (
            <p role="alert" className="text-sm text-destructive">
              {problem}
            </p>
          )}

          <div className="space-y-1.5">
            {blocked && (
              <p id="gym-add-board-why" className="text-center text-xs text-muted-foreground">
                {blockedLine}
              </p>
            )}
            <Button
              className="w-full"
              size="lg"
              disabled={sending || blocked}
              aria-describedby={blocked ? 'gym-add-board-why' : undefined}
              onClick={() => void send()}
            >
              {sending ? (
                <>
                  <Loader2 className="animate-spin" aria-hidden="true" />
                  Adding
                </>
              ) : (
                'Add to this gym'
              )}
            </Button>
          </div>
        </div>
      </DrawerContent>
    </Drawer>
  )
}
