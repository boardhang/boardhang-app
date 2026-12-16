// Add a board, step 2 of 2: "How is it set up?". The angle and hold sets are a draft
// held here; nothing reaches the board store until "Add board" is pressed, so leaving
// the page any other way adds nothing.
//
// The draft starts from the store's values for the board: the defaults for a board
// never added, or the remembered setup for one that was added and removed earlier.
//
// Under the setup fields is the optional gym row: "Is this board at a gym?". It is part of
// this step, not a third one. A chosen gym is held here too and changes nothing about the
// local add; after the add, a gym that lists no board gets a report of this setup, and a
// gym that lists boards without this one among them gets a flag when the climber ticked the
// box. Neither is waited for (docs/gym-directory.md). The row is hidden when the gym list
// cannot load.

import { useEffect, useId, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { useNavigate } from '@tanstack/react-router'
import { ChevronRight, X } from 'lucide-react'
import type { CatalogBoardDef } from '../board/boards'
import { getActiveHoldSetsRaw, getAngle, useBoardStore } from '../board/boardStore'
import { holdSetContext } from '../board/holdSetMembership'
import { catalogNavTarget } from '../catalog/catalogNav'
import {
  sendFlagOrReportWithMessages,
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
  const [tellWrong, setTellWrong] = useState(false)
  const [pickerOpen, setPickerOpen] = useState(false)
  const rowButton = useRef<HTMLButtonElement>(null)
  const refocusRow = useRef(false)
  const wrongLabelId = useId()

  // Read from the list on every render, so the row shows what the list says now. With the
  // list failed (or still loading) there is no gym, and nothing is sent.
  const gym = gymId ? (gymsState.gyms.find((g: Gym) => g.id === gymId) ?? null) : null
  const draft: SetupDraft = { layoutId: board.layoutId, angle, holdSets: selected, holdSetsChanged }
  const listed = gym !== null && hasBoards(gym)
  // The gym lists boards and this one is not among them as it is set up here.
  const differs = gym !== null && listed && setupsMatch(gym, draft).listed !== 'same'

  const chooseGym = (id: string | null) => {
    setGymId(id)
    setTellWrong(false)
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
    if (!gym) return
    const ref = { id: gym.id, name: gym.name }
    if (!listed) void sendReportWithMessages(ref, draft)
    else if (differs && tellWrong) void sendFlagOrReportWithMessages(ref, draft)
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
              {differs && (
                <label className="flex items-start gap-2 text-sm">
                  <Checkbox
                    checked={tellWrong}
                    onCheckedChange={(v) => setTellWrong(v === true)}
                    aria-labelledby={wrongLabelId}
                    className="mt-0.5"
                  />
                  <span id={wrongLabelId}>Tell Boardhang this gym’s listed setup is wrong</span>
                </label>
              )}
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
