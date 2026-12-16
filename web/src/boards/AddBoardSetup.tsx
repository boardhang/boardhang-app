// Add a board, step 2 of 2: "How is it set up?". The angle and hold sets are a draft
// held here; nothing reaches the board store until "Add board" is pressed, so leaving
// the page any other way adds nothing.
//
// The draft starts from the store's values for the board: the defaults for a board
// never added, or the remembered setup for one that was added and removed earlier.
//
// Under the setup fields is the optional gym row: "Is this board at a gym?". It is part of
// this step, not a third one. A chosen gym is held here too and changes nothing about the
// local add. What the row shows, and what is sent after the add, depends on where this
// board is among the boards the gym lists (`gymCase` below, docs/gym-directory.md): a
// report when the gym can take the board, a flag when the climber ticked a box, or nothing.
// Neither is waited for. The row is hidden when the gym list cannot load.

import { useEffect, useId, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { useNavigate } from '@tanstack/react-router'
import { ChevronRight, X } from 'lucide-react'
import { useAuth } from '../auth/AuthProvider'
import { SignInDialog } from '../auth/SignInDialog'
import type { CatalogBoardDef } from '../board/boards'
import { getActiveHoldSetsRaw, getAngle, useBoardStore } from '../board/boardStore'
import { holdSetContext } from '../board/holdSetMembership'
import { catalogNavTarget } from '../catalog/catalogNav'
import {
  sendFlagOrReportWithMessages,
  sendReportOnceSignedIn,
  sendReportWithMessages,
  setupsMatch,
  type SetupDraft,
} from '../gyms/gymReports'
import {
  boardHoldSetNames,
  ensureGymsLoaded,
  gymBoards,
  hasBoards,
  isReportedBoard,
  REPORTED_BY_CLIMBER,
  useGyms,
  type Gym,
} from '../gyms/gymsStore'
import { useBottomSlot } from '../shell/bottomSlot'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import { AddBoardHeader } from './AddBoardHeader'
import { BoardSetupFields } from './BoardSetupFields'
import { GymPicker } from './GymPicker'
import { setupSummary } from './boardDisplay'
import { useGoBack } from './useGoBack'

/**
 * Where the climber's board is among the boards the chosen gym lists, judged by this
 * device's copy of the gym:
 *  - `first`: the gym lists no board. A report makes this its first one.
 *  - `same`: the gym lists this board at this angle. Nothing to send.
 *  - `hold-sets`: it lists this board at this angle with other hold sets.
 *  - `angle`: it lists this board type at another angle.
 *  - `add`: it lists boards, none of this type, and the climber is signed in. A report
 *    adds the board.
 *  - `sign-in`: the same gym for a signed-out climber, whose report would change nothing.
 *  - `waiting`: the same gym while the session is still being restored.
 */
type GymCase = 'first' | 'same' | 'hold-sets' | 'angle' | 'add' | 'sign-in' | 'waiting'

/** What the climber can choose to tell Boardhang, each off by default. */
type Tell = 'hold-sets' | 'angle-wrong' | 'both-angles' | 'also-has'

/** The choices each case offers. A report cannot say any of them. */
const TELLS: Record<GymCase, readonly Tell[]> = {
  first: [],
  same: [],
  'hold-sets': ['hold-sets'],
  angle: ['angle-wrong', 'both-angles'],
  add: [],
  'sign-in': ['also-has'],
  waiting: [],
}

const TELL_LABEL: Record<Tell, string> = {
  'hold-sets': 'Tell Boardhang the listed hold sets are wrong',
  'angle-wrong': 'Tell Boardhang the listed angle is wrong',
  'both-angles': 'Tell Boardhang this gym has it at both angles',
  'also-has': 'Tell Boardhang this gym also has this board',
}

interface AddBoardSetupProps {
  board: CatalogBoardDef
  /** The gym the row starts on: the route's `?gym`. An id that is not on the list shows none. */
  gymId?: string
}

export function AddBoardSetup({ board, gymId: linkedGymId }: AddBoardSetupProps) {
  const navigate = useNavigate()
  // Step 1 is the entry behind this one; a deep link has none, so go there directly.
  const back = useGoBack('/boards/add')
  const bottomSlot = useBottomSlot()
  const { addBoard, setAngle, setActiveHoldSetsRaw, activateBoard } = useBoardStore()
  const [angle, setDraftAngle] = useState(() => getAngle(board))
  const [holdSetsRaw, setDraftHoldSetsRaw] = useState(() => getActiveHoldSetsRaw(board.layoutId))

  // Whether the climber changed the hold-set selection on this page. A selection they
  // did not touch is sent to a gym as "not known", whatever it holds.
  const [holdSetsChanged, setHoldSetsChanged] = useState(false)

  const { filterable, active: selected } = holdSetContext(board.membershipResource, holdSetsRaw)

  // ── The gym row ─────────────────────────────────────────────────────────────
  const gymsState = useGyms()
  useEffect(() => ensureGymsLoaded(), [])
  const [gymId, setGymId] = useState<string | null>(linkedGymId || null)
  const [tell, setTell] = useState<Tell | null>(null)
  const [pickerOpen, setPickerOpen] = useState(false)
  const [signInOpen, setSignInOpen] = useState(false)
  const rowButton = useRef<HTMLButtonElement>(null)
  const refocusRow = useRef(false)
  const tellLabelId = useId()

  // Signed in is any status but signed out. While the session is still being restored the
  // status reads signed out, so that moment is told apart.
  const { status, isRestoring } = useAuth()
  const signedIn = status !== 'signedOut'

  // Read from the list on every render, so the row shows what the list says now. With the
  // list failed (or still loading) there is no gym, and nothing is sent.
  const gym = gymId ? (gymsState.gyms.find((g: Gym) => g.id === gymId) ?? null) : null
  const draft: SetupDraft = { layoutId: board.layoutId, angle, holdSets: selected, holdSetsChanged }
  const listed = gym !== null && hasBoards(gym)
  const match = gym !== null && listed ? setupsMatch(gym, draft) : null
  const gymCase: GymCase | null = !gym
    ? null
    : !match
      ? 'first'
      : match.listed === 'same'
        ? 'same'
        : match.listed === 'differs'
          ? match.differs === 'angle'
            ? 'angle'
            : 'hold-sets'
          : signedIn
            ? 'add'
            : isRestoring
              ? 'waiting'
              : 'sign-in'
  // A choice belongs to the row it was ticked on. When the case changes (another angle,
  // other hold sets, a sign-in) it is dropped, and it does not come back with the case.
  const [caseSeen, setCaseSeen] = useState(gymCase)
  if (caseSeen !== gymCase) {
    setCaseSeen(gymCase)
    setTell(null)
  }
  const told = gymCase && tell && TELLS[gymCase].includes(tell) ? tell : null

  const chooseGym = (id: string | null) => {
    setGymId(id)
    setTell(null)
  }

  // The clear control is gone once it is used: hand focus to the row's button.
  useEffect(() => {
    if (!refocusRow.current) return
    refocusRow.current = false
    rowButton.current?.focus()
  }, [gymId])

  // "Add board" can be pressed again before the navigation takes this page away. The
  // second press must not add, navigate or send again.
  const committed = useRef(false)

  function commit() {
    if (committed.current) return
    committed.current = true
    // `addBoard` leaves the active board alone when another board is already active,
    // so the new board is made active explicitly.
    addBoard(board.layoutId)
    setAngle(board.layoutId, angle)
    setActiveHoldSetsRaw(board.layoutId, holdSetsRaw)
    activateBoard(board.layoutId)
    // Replace this step, so Back from the catalog does not re-enter a finished flow.
    void navigate({ ...catalogNavTarget(board), replace: true })
    // After the local add, and not waited for: the board is added whatever becomes of this.
    // The message for the answer is raised by gymReports, over the catalog.
    if (!gym || !gymCase) return
    const ref = { id: gym.id, name: gym.name }
    switch (gymCase) {
      case 'first':
      case 'add':
        void sendReportWithMessages(ref, draft)
        break
      // Pressed before the session was restored: what to send is decided once it is.
      case 'waiting':
        void sendReportOnceSignedIn(ref, draft)
        break
      default: {
        if (!told) break
        // A flag about a listed board names it: the entry this board was compared with.
        const entry = match && match.listed !== 'no' ? match.entry : null
        void sendFlagOrReportWithMessages(ref, draft, {
          about: entry && { layoutId: entry.layoutId, angle: entry.angle },
          addition: told === 'both-angles' || told === 'also-has',
        })
      }
    }
  }

  return (
    <div className="flex flex-1 flex-col gap-5">
      <AddBoardHeader
        step={2}
        title="How is it set up?"
        onBack={back}
      />
      <BoardSetupFields
        board={board}
        angle={angle}
        holdSetsRaw={holdSetsRaw}
        onAngle={setDraftAngle}
        onHoldSetsRaw={(raw) => {
          setDraftHoldSetsRaw(raw)
          setHoldSetsChanged(true)
        }}
      />
      {gymsState.status !== 'failed' && (
        <div role="group" aria-label="Is this board at a gym? (optional)" className="space-y-1.5">
          <div className="text-xs font-medium text-muted-foreground">Is this board at a gym? (optional)</div>
          {gym ? (
            <div className="space-y-2 rounded-xl border p-3">
              <div className="flex items-start gap-2">
                <button
                  ref={rowButton}
                  type="button"
                  aria-label={`${gym.name}, ${gym.city}, ${gym.country}. Change gym`}
                  onClick={() => setPickerOpen(true)}
                  className="min-w-0 flex-1 rounded-md text-left outline-none focus-visible:ring-3 focus-visible:ring-ring/50"
                >
                  <span className="block truncate text-sm font-medium">{gym.name}</span>
                  <span className="block truncate text-xs text-muted-foreground">
                    {gym.city}, {gym.country}
                  </span>
                </button>
                <Button
                  variant="ghost"
                  size="icon"
                  className="-mt-1 -mr-1 shrink-0"
                  aria-label={`Remove ${gym.name}`}
                  onClick={() => {
                    refocusRow.current = true
                    chooseGym(null)
                  }}
                >
                  <X />
                </Button>
              </div>
              {listed ? (
                <div className="space-y-1.5 text-sm text-muted-foreground">
                  {gymBoards(gym).map((entry) => {
                    const holdSets = boardHoldSetNames(entry)
                    return (
                      <div key={`${entry.layoutId}-${entry.angle}`}>
                        <p>
                          Listed with {entry.boardName} at {entry.angle}°
                        </p>
                        {holdSets.length > 0 && <p>Hold sets: {holdSets.join(', ')}</p>}
                        {isReportedBoard(entry) && <p>{REPORTED_BY_CLIMBER}</p>}
                      </div>
                    )
                  })}
                </div>
              ) : (
                <p className="text-sm text-muted-foreground">
                  No board is listed for this gym yet. Adding this board shows it on the gym map as reported by
                  a climber.
                </p>
              )}
              {gymCase === 'add' && (
                <p role="status" className="text-sm">
                  Your board will be added to this gym, shown as reported by a climber.
                </p>
              )}
              {gymCase === 'sign-in' && (
                <Button variant="outline" size="sm" onClick={() => setSignInOpen(true)}>
                  Sign in to add yours
                </Button>
              )}
              {/* Each is off by default, and of two only one can be on. */}
              {gymCase &&
                TELLS[gymCase].map((choice) => (
                  <label key={choice} className="flex items-start gap-2 text-sm">
                    <Checkbox
                      checked={told === choice}
                      onCheckedChange={(v) => setTell(v === true ? choice : null)}
                      aria-labelledby={`${tellLabelId}-${choice}`}
                      className="mt-0.5"
                    />
                    <span id={`${tellLabelId}-${choice}`}>{TELL_LABEL[choice]}</span>
                  </label>
                ))}
            </div>
          ) : (
            <Button
              ref={rowButton}
              variant="outline"
              size="lg"
              className="w-full justify-between font-normal"
              onClick={() => setPickerOpen(true)}
            >
              Choose a gym
              <ChevronRight className="text-muted-foreground" />
            </Button>
          )}
          <GymPicker
            open={pickerOpen}
            onOpenChange={setPickerOpen}
            gyms={gymsState.gyms}
            loading={gymsState.status === 'loading'}
            onPick={(picked) => chooseGym(picked.id)}
            returnFocusTo={rowButton}
          />
          {/* Over the step, which stays mounted with its draft. The dialog closes itself
              when the session lands, and the row then reads "Your board will be added". */}
          <SignInDialog open={signInOpen} onOpenChange={setSignInOpen} title="Sign in to add your board" />
        </div>
      )}
      {/* Docked in the shell's slot above the bottom bar: it never scrolls away and
          never covers the controls. */}
      {bottomSlot &&
        createPortal(
          <div className="flex items-center gap-3 border-t border-border bg-background px-4 py-2.5">
            <div className="min-w-0 flex-1">
              <div className="truncate text-sm font-medium">{board.name}</div>
              <div className="truncate text-xs text-muted-foreground">
                {setupSummary(angle, selected.size, filterable.length)}
              </div>
            </div>
            <Button size="lg" className="px-4" onClick={commit}>
              Add board
            </Button>
          </div>,
          bottomSlot,
        )}
    </div>
  )
}
