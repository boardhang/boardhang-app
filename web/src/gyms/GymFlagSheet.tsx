// "Something not right? Tell us" for a gym's listed board: a small sheet over the gym sheet that
// sends a flag, with an optional board and angle the climber believes is right and an
// optional note. A flag changes nothing anyone sees; it is stored for the owner.
//
// The sheet takes one history entry while open (useHistoryBackClose), so Back closes it
// and leaves the gym sheet open.

import { useRef, useState, type RefObject } from 'react'
import { Loader2 } from 'lucide-react'
import { toast } from 'sonner'
import { Button } from '@/components/ui/button'
import { Drawer, DrawerContent, DrawerDescription, DrawerHeader, DrawerTitle } from '@/components/ui/drawer'
import { Textarea } from '@/components/ui/textarea'
import { Toggle } from '@/components/ui/toggle'
import { useHistoryBackClose } from '../beta/useHistoryBackClose'
import { BOARDS, boardByLayoutId } from '../board/boards'
import { flagGymSetup, markGymFlagged, type FlagOutcome } from './gymReports'
import { hasSetup, type Gym } from './gymsStore'

/** The key of the sheet's history entry. */
const HISTORY_KEY = 'gymFlag'

/** The longest note. The database cuts a note at the same length. */
const NOTE_MAX = 280

/** Every angle any board has, shown disabled while no board is chosen. */
const ALL_ANGLES = [...new Set(BOARDS.flatMap((board) => board.angles))]

/** The line shown in the sheet when a flag was not sent. */
function notSentLine(result: Exclude<FlagOutcome['result'], 'sent' | 'already-sent'>): string {
  switch (result) {
    case 'limit':
      return 'Not sent. Too many have been sent today. Try again tomorrow.'
    case 'invalid':
      return 'Not sent. That board and angle do not go together.'
    case 'no-setup':
      return 'Not sent. This gym no longer has a board listed.'
    case 'unavailable':
      return 'Not sent. Check your connection and try again.'
  }
}

function show(kind: 'success' | 'info', text: string): void {
  try {
    toast[kind](text)
  } catch {
    // A message that cannot be shown must not undo the send.
  }
}

interface GymFlagSheetProps {
  gym: Gym
  open: boolean
  onOpenChange: (open: boolean) => void
  /** The flag went out, or one from this device was there already. */
  onSent: () => void
  /** What gets focus when the sheet closes: the action that opened it. */
  returnFocusTo: RefObject<HTMLElement | null>
}

export function GymFlagSheet({ gym, open, onOpenChange, onSent, returnFocusTo }: GymFlagSheetProps) {
  const [layoutId, setLayoutId] = useState<number | null>(null)
  const [angle, setAngle] = useState<number | null>(null)
  const [note, setNote] = useState('')
  const [sending, setSending] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const title = useRef<HTMLHeadingElement>(null)
  // Which visit this is: bumped on every close, so an answer that arrives after the sheet
  // was closed can tell it belongs to an earlier one.
  const visit = useRef(0)

  const close = (next: boolean) => {
    // What was filled in belongs to one visit: the next one starts empty.
    if (!next) {
      visit.current += 1
      setLayoutId(null)
      setAngle(null)
      setNote('')
      setProblem(null)
    }
    onOpenChange(next)
  }
  useHistoryBackClose(open, () => close(false), HISTORY_KEY)

  const board = layoutId === null ? undefined : boardByLayoutId(layoutId)

  function chooseBoard(id: number) {
    const next = layoutId === id ? null : id
    setLayoutId(next)
    // Keep the angle only when the next board has it too. A board with one angle takes it:
    // the server refuses a board without an angle.
    const nextAngles = next === null ? [] : (boardByLayoutId(next)?.angles ?? [])
    if (nextAngles.length === 1) setAngle(nextAngles[0])
    else if (angle !== null && !nextAngles.includes(angle)) setAngle(null)
  }

  /** A board is only a suggestion together with its angle. */
  const needsAngle = board !== undefined && angle === null

  async function send() {
    if (sending || needsAngle) return
    setSending(true)
    setProblem(null)
    const sentIn = visit.current
    const { result } = await flagGymSetup(gym.id, {
      suggestion: { layoutId, angle: layoutId === null ? null : angle },
      note,
    })
    setSending(false)
    if (result === 'sent' || result === 'already-sent') {
      markGymFlagged(gym.id)
      show(
        result === 'sent' ? 'success' : 'info',
        result === 'sent'
          ? `Thanks. We will check the setup listed for ${gym.name}.`
          : `You have already told us about ${gym.name}.`,
      )
      onSent()
      // The sheet was closed meanwhile, and may be open again: that visit is not this one's
      // to close.
      if (visit.current === sentIn) close(false)
      return
    }
    // Not for a later visit either: it would open on a problem it did not have.
    if (visit.current === sentIn) setProblem(notSentLine(result))
  }

  return (
    <Drawer open={open} onOpenChange={close} showSwipeHandle>
      <DrawerContent initialFocus={title} finalFocus={returnFocusTo}>
        <DrawerHeader className="pb-2">
          <DrawerTitle ref={title} tabIndex={-1} className="outline-none">
            What is not correct?
          </DrawerTitle>
          <DrawerDescription>
            {hasSetup(gym)
              ? `${gym.name} is listed with a ${gym.boardName} at ${gym.angle}°.`
              : `${gym.name} has no board listed.`}{' '}
            Tell us what it has if you know. Every field is optional.
          </DrawerDescription>
        </DrawerHeader>

        <div className="space-y-4 overflow-y-auto px-4 pt-2 pb-[calc(1.5rem+env(safe-area-inset-bottom))]">
          <div role="group" aria-label="The right board" className="space-y-1.5">
            <div className="text-xs font-medium text-muted-foreground">The right board</div>
            <div className="flex flex-wrap gap-1.5">
              {BOARDS.map((b) => (
                <Toggle
                  key={b.layoutId}
                  variant="outline"
                  pressed={layoutId === b.layoutId}
                  onPressedChange={() => chooseBoard(b.layoutId)}
                >
                  {b.name}
                </Toggle>
              ))}
            </div>
          </div>

          <div role="group" aria-label="The right angle" className="space-y-1.5">
            <div className="text-xs font-medium text-muted-foreground">The right angle</div>
            <div className="flex items-center gap-1.5">
              {(board?.angles ?? ALL_ANGLES).map((a) => (
                <Toggle
                  key={a}
                  variant="outline"
                  disabled={!board}
                  pressed={board !== undefined && angle === a}
                  onPressedChange={() => setAngle(angle === a ? null : a)}
                >
                  {a}°
                </Toggle>
              ))}
              {!board && <span className="text-xs text-muted-foreground">Choose a board first.</span>}
              {needsAngle && <span className="text-xs text-muted-foreground">Choose its angle too.</span>}
            </div>
          </div>

          <div className="space-y-1.5">
            <div className="flex items-baseline justify-between text-xs text-muted-foreground">
              <label htmlFor="gym-flag-note" className="font-medium">
                Note
              </label>
              <span>
                {note.length}/{NOTE_MAX}
              </span>
            </div>
            <Textarea
              id="gym-flag-note"
              value={note}
              maxLength={NOTE_MAX}
              onChange={(e) => setNote(e.target.value.slice(0, NOTE_MAX))}
              placeholder="Anything that helps us check"
              className="text-base md:text-sm"
            />
          </div>

          {problem && (
            <p role="alert" className="text-sm text-destructive">
              {problem}
            </p>
          )}

          <Button className="w-full" size="lg" disabled={sending || needsAngle} onClick={() => void send()}>
            {sending ? (
              <>
                <Loader2 className="animate-spin" aria-hidden="true" />
                Sending
              </>
            ) : (
              'Send'
            )}
          </Button>
        </div>
      </DrawerContent>
    </Drawer>
  )
}
