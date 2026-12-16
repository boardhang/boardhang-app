// "Something not right? Tell us" for what a gym lists: a small sheet over the gym sheet
// that sends a flag. It opens on one question, "What is wrong?", and each answer shows only
// what it needs: the board and its angle, or just a note. An answer that is about one
// board asks "Which board?" first when the gym lists more than one. A flag changes nothing
// anyone sees; it is stored for the owner.
//
// The sheet takes one history entry while open (useHistoryBackClose), so Back closes it
// and leaves the gym sheet open.

import { useEffect, useRef, useState, type ReactNode, type RefObject } from 'react'
import { Ban, Building2, Check, ChevronLeft, ChevronRight, LayoutGrid, Loader2, MessageSquare } from 'lucide-react'
import { toast } from 'sonner'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Drawer, DrawerContent, DrawerDescription, DrawerHeader, DrawerTitle } from '@/components/ui/drawer'
import { Textarea } from '@/components/ui/textarea'
import { Toggle } from '@/components/ui/toggle'
import { cn } from '@/lib/utils'
import { useHistoryBackClose } from '../beta/useHistoryBackClose'
import { BOARDS, boardByLayoutId, type CatalogBoardDef } from '../board/boards'
import { BoardPicture } from '../boards/BoardPicture'
import { flagGymSetup, markGymFlagged, type FlagOutcome } from './gymReports'
import { gymBoards, type Gym, type GymBoard } from './gymsStore'

/** The key of the sheet's history entry. */
const HISTORY_KEY = 'gymFlag'

/** The longest note. The database cuts a note at the same length. */
const NOTE_MAX = 280

/** What the climber says is wrong. `null` is the question itself. */
type Answer = 'setup' | 'gone' | 'other'

/** What a flag is about: one of the gym's boards, or the gym as a whole. */
type About = GymBoard | 'gym'

/** The title of the step that asks which of a gym's boards a flag is about. */
const WHICH_TITLE = 'Which board?'

/** A flag has no reason field: a "gone" flag is told apart by how its note starts. */
const GONE_NOTE = 'Board gone or gym closed. '

const ANSWERS: { answer: Answer; label: string; title: string; icon: ReactNode }[] = [
  { answer: 'setup', label: 'The board or the angle is wrong', title: 'Which board does it have?', icon: <LayoutGrid /> },
  {
    answer: 'gone',
    label: 'The board is gone or the gym is closed',
    title: 'The board is gone or the gym is closed',
    icon: <Ban />,
  },
  { answer: 'other', label: 'Something else', title: 'Something else', icon: <MessageSquare /> },
]

const NOTE_COPY: Record<Answer, { label: string; placeholder: string }> = {
  setup: { label: 'Add a note', placeholder: 'Anything that helps us check' },
  gone: { label: 'Tell us more', placeholder: 'When did it go, if you know' },
  other: { label: 'What is not right?', placeholder: 'Like the lights, the address or the hold sets' },
}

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

/** The name under a board's picture: "Mini 2025", "Masters 2019", "2024". */
function tileName(board: CatalogBoardDef): string {
  return board.name.replace('MoonBoard ', '')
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
  const [answer, setAnswer] = useState<Answer | null>(null)
  // The answer to "Which board?". Null until it is asked and answered.
  const [about, setAbout] = useState<About | null>(null)
  const [layoutId, setLayoutId] = useState<number | null>(null)
  const [angle, setAngle] = useState<number | null>(null)
  const [note, setNote] = useState('')
  const [sending, setSending] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const title = useRef<HTMLHeadingElement>(null)
  // Which visit this is: bumped on every close, so an answer that arrives after the sheet
  // was closed can tell it belongs to an earlier one.
  const visit = useRef(0)

  /** Back to the question, with nothing filled in. */
  const clearForm = () => {
    setAnswer(null)
    setAbout(null)
    setLayoutId(null)
    setAngle(null)
    setNote('')
    setProblem(null)
  }

  const close = (next: boolean) => {
    // What was filled in belongs to one visit: the next one starts on the question.
    if (!next) {
      visit.current += 1
      clearForm()
    }
    onOpenChange(next)
  }
  useHistoryBackClose(open, () => close(false), HISTORY_KEY)

  // A new step has a new title: move focus there so a screen reader reads it.
  useEffect(() => {
    if (open) title.current?.focus()
  }, [answer, about, open])

  const listed = gymBoards(gym)
  // "The board or the angle is wrong" and "the board is gone" are about one board. With
  // one board listed there is nothing to ask.
  const asksWhich = (answer === 'setup' || answer === 'gone') && listed.length > 1
  /** On the step that asks which board. */
  const choosingBoard = asksWhich && about === null
  /** The listed board the flag is about, when it is about one. A gym's one board needs no
   *  asking; "the whole gym" and "something else" name none. */
  const aboutBoard: GymBoard | null =
    about !== null && about !== 'gym' ? about : answer === 'setup' && listed.length === 1 ? listed[0] : null
  /** Whether the gym lists this board type, or this board type at this angle. */
  const isListed = (id: number, at?: number) =>
    listed.some((entry) => entry.layoutId === id && (at === undefined || entry.angle === at))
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

  /** "Only the angle is wrong" is the common case: the board in question starts chosen,
   *  when it has more than one angle to choose from. */
  function startOn(entry: GymBoard) {
    if ((boardByLayoutId(entry.layoutId)?.angles.length ?? 0) > 1) setLayoutId(entry.layoutId)
  }

  function openAnswer(next: Answer) {
    if (next === 'setup' && listed.length === 1) startOn(listed[0])
    if (next === 'gone') setNote(GONE_NOTE)
    setAnswer(next)
  }

  function chooseAbout(next: About) {
    if (answer === 'setup' && next !== 'gym') startOn(next)
    setAbout(next)
  }

  /** One step back: from the form to "Which board?" when that was asked, else to the question. */
  function back() {
    if (!asksWhich || about === null) return clearForm()
    setAbout(null)
    setLayoutId(null)
    setAngle(null)
    setProblem(null)
  }

  /** A board is only a suggestion together with its angle. */
  const needsAngle = board !== undefined && angle === null
  /** The board and angle chosen are listed: there is nothing to tell us. */
  const sameAsListed = layoutId !== null && angle !== null && isListed(layoutId, angle)
  /** Neither a board nor a note: a flag that says nothing. */
  const empty = layoutId === null && note.trim() === ''
  const blocked = needsAngle || sameAsListed || empty
  const blockedLine = needsAngle
    ? 'Choose the angle to send.'
    : sameAsListed
      ? 'That is what is listed now. Choose another board or angle.'
      : answer === 'setup'
        ? 'Choose a board or write a note to send.'
        : 'Write a note to send.'

  async function send() {
    if (sending || blocked) return
    setSending(true)
    setProblem(null)
    const sentIn = visit.current
    const { result } = await flagGymSetup(gym.id, {
      suggestion: { layoutId, angle: layoutId === null ? null : angle },
      note,
      about: aboutBoard && { layoutId: aboutBoard.layoutId, angle: aboutBoard.angle },
    })
    setSending(false)
    if (result === 'sent' || result === 'already-sent') {
      markGymFlagged(gym.id)
      show(
        result === 'sent' ? 'success' : 'info',
        result === 'sent'
          ? `Thanks. We'll check ${gym.name}.`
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

  const step = ANSWERS.find((a) => a.answer === answer)

  return (
    <Drawer open={open} onOpenChange={close} showSwipeHandle>
      <DrawerContent initialFocus={title} finalFocus={returnFocusTo}>
        <DrawerHeader className="pb-2 group-data-[swipe-axis=y]/drawer-popup:text-left">
          {answer !== null && (
            <Button variant="ghost" size="sm" className="mb-1 -ml-2 self-start" disabled={sending} onClick={back}>
              <ChevronLeft aria-hidden="true" />
              Back
            </Button>
          )}
          <DrawerTitle ref={title} tabIndex={-1} className="outline-none">
            {choosingBoard ? WHICH_TITLE : (step?.title ?? 'What is wrong?')}
          </DrawerTitle>
          <DrawerDescription>
            {about === 'gym'
              ? 'About the whole gym'
              : about !== null
                ? `About ${about.boardName} at ${about.angle}°`
                : listed.length > 0
                  ? `Listed now: ${listed.map((entry) => `${entry.boardName} at ${entry.angle}°`).join(', ')}`
                  : `${gym.name} has no board listed.`}
          </DrawerDescription>
        </DrawerHeader>

        <div className="space-y-4 overflow-y-auto px-4 pt-2 pb-[calc(1.5rem+env(safe-area-inset-bottom))]">
          {answer === null ? (
            <ul className="space-y-2">
              {ANSWERS.map(({ answer: a, label, icon }) => (
                <li key={a}>
                  <Button
                    variant="outline"
                    className="h-auto w-full justify-start gap-3 px-3 py-2.5 text-left whitespace-normal"
                    onClick={() => openAnswer(a)}
                  >
                    <span className="flex size-9 shrink-0 items-center justify-center rounded-md bg-muted text-muted-foreground">
                      {icon}
                    </span>
                    <span className="flex-1">{label}</span>
                    <ChevronRight aria-hidden="true" className="text-muted-foreground" />
                  </Button>
                </li>
              ))}
            </ul>
          ) : choosingBoard ? (
            <ul className="space-y-2">
              {listed.map((entry) => {
                const pictured = boardByLayoutId(entry.layoutId)
                return (
                  <li key={`${entry.layoutId}-${entry.angle}`}>
                    <Button
                      variant="outline"
                      className="h-auto w-full justify-start gap-3 px-3 py-2.5 text-left whitespace-normal"
                      onClick={() => chooseAbout(entry)}
                    >
                      {/* The same height for every picture, as on the tiles. */}
                      <div className="flex w-9 shrink-0 justify-center" aria-hidden="true">
                        {pictured && (
                          <div
                            className="h-9"
                            style={{ aspectRatio: `${pictured.geometry.width} / ${pictured.geometry.height}` }}
                          >
                            <BoardPicture board={pictured} className="w-full" />
                          </div>
                        )}
                      </div>
                      <span className="flex-1">
                        {entry.boardName} at {entry.angle}°
                      </span>
                      <ChevronRight aria-hidden="true" className="text-muted-foreground" />
                    </Button>
                  </li>
                )
              })}
              {answer === 'gone' && (
                <li>
                  <Button
                    variant="outline"
                    className="h-auto w-full justify-start gap-3 px-3 py-2.5 text-left whitespace-normal"
                    onClick={() => chooseAbout('gym')}
                  >
                    <span className="flex size-9 shrink-0 items-center justify-center rounded-md bg-muted text-muted-foreground">
                      <Building2 />
                    </span>
                    <span className="flex-1">The whole gym</span>
                    <ChevronRight aria-hidden="true" className="text-muted-foreground" />
                  </Button>
                </li>
              )}
            </ul>
          ) : (
            <>
              {answer === 'setup' && (
                <>
                  <div role="group" aria-label="The right board" className="grid grid-cols-3 gap-2 pt-2">
                    {BOARDS.map((b) => (
                      <PictureTile
                        key={b.layoutId}
                        board={b}
                        chosen={layoutId === b.layoutId}
                        listed={isListed(b.layoutId)}
                        onChoose={() => chooseBoard(b.layoutId)}
                      />
                    ))}
                  </div>
                  {board && board.angles.length > 1 && (
                    <div role="group" aria-label="The right angle" className="space-y-1.5">
                      <div className="text-xs font-medium text-muted-foreground">At which angle?</div>
                      <div className="flex gap-2">
                        {board.angles.map((a) => {
                          const listedNow = isListed(board.layoutId, a)
                          return (
                            <Toggle
                              key={a}
                              variant="outline"
                              size="lg"
                              aria-label={listedNow ? `${a}°, listed now` : `${a}°`}
                              pressed={angle === a}
                              onPressedChange={() => setAngle(angle === a ? null : a)}
                              className="h-12 flex-1 gap-2 text-base"
                            >
                              {a}°
                              {listedNow && <span className="text-xs font-normal text-muted-foreground">Listed now</span>}
                            </Toggle>
                          )
                        })}
                      </div>
                    </div>
                  )}
                  {board && board.angles.length === 1 && (
                    <p className="text-sm text-muted-foreground">
                      {board.name} is always {board.angles[0]}°.
                    </p>
                  )}
                </>
              )}

              <div className="space-y-1.5">
                <div className="flex items-baseline justify-between text-xs text-muted-foreground">
                  <label htmlFor="gym-flag-note" className="font-medium">
                    {NOTE_COPY[answer].label} <span className="font-normal">(optional)</span>
                  </label>
                  <span>
                    {note.length}/{NOTE_MAX}
                  </span>
                </div>
                <Textarea
                  id="gym-flag-note"
                  value={note}
                  maxLength={NOTE_MAX}
                  rows={2}
                  onChange={(e) => setNote(e.target.value.slice(0, NOTE_MAX))}
                  placeholder={NOTE_COPY[answer].placeholder}
                  className="min-h-14 text-base md:text-sm"
                />
              </div>

              {problem && (
                <p role="alert" className="text-sm text-destructive">
                  {problem}
                </p>
              )}

              <div className="space-y-1.5">
                {blocked && (
                  <p id="gym-flag-why" className="text-center text-xs text-muted-foreground">
                    {blockedLine}
                  </p>
                )}
                <Button
                  className="w-full"
                  size="lg"
                  disabled={sending || blocked}
                  aria-describedby={blocked ? 'gym-flag-why' : undefined}
                  onClick={() => void send()}
                >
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
            </>
          )}
        </div>
      </DrawerContent>
    </Drawer>
  )
}

interface PictureTileProps {
  board: CatalogBoardDef
  chosen: boolean
  listed: boolean
  onChoose: () => void
}

/** A board to tap, as its picture: climbers know a board by how it looks. */
function PictureTile({ board, chosen, listed, onChoose }: PictureTileProps) {
  const { width, height } = board.geometry
  return (
    <button
      type="button"
      aria-pressed={chosen}
      aria-label={listed ? `${board.name}, listed now` : board.name}
      onClick={onChoose}
      className={cn(
        'relative flex flex-col items-center rounded-xl border p-1.5 pt-2 transition-colors outline-none hover:bg-muted focus-visible:ring-3 focus-visible:ring-ring/50',
        chosen && 'border-primary bg-primary/5 ring-2 ring-primary hover:bg-primary/10',
      )}
    >
      {/* Every picture gets the same height, so a Mini looks wider than a full board, as it
          does on the wall. */}
      <div className="h-20" style={{ aspectRatio: `${width} / ${height}` }}>
        <BoardPicture board={board} className="w-full" />
      </div>
      <span className="mt-1.5 w-full truncate text-center text-xs font-medium">{tileName(board)}</span>
      {listed && (
        <Badge variant="secondary" className="absolute -top-2 left-1/2 h-4 -translate-x-1/2 px-1.5 text-[10px]">
          Listed now
        </Badge>
      )}
      {chosen && (
        <span className="absolute top-1 right-1 flex size-5 items-center justify-center rounded-full bg-primary text-primary-foreground ring-2 ring-background">
          <Check className="size-3" strokeWidth={3} aria-hidden="true" />
        </span>
      )}
    </button>
  )
}
