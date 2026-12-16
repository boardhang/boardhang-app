// A board and its angle, picked from pictures: the tiles and the angle toggles the flag
// sheet and the add-a-board sheet share. It holds no state; the sheet owns what is chosen.

import { Check } from 'lucide-react'
import { Badge } from '@/components/ui/badge'
import { Toggle } from '@/components/ui/toggle'
import { cn } from '@/lib/utils'
import { boardByLayoutId, type CatalogBoardDef } from '../board/boards'
import { BoardPicture } from '../boards/BoardPicture'

/** A board and an angle, either of which may not be chosen yet. */
export interface BoardAngle {
  layoutId: number | null
  angle: number | null
}

interface BoardAnglePickerProps extends BoardAngle {
  /** The boards to choose from, in the order shown. */
  boards: readonly CatalogBoardDef[]
  onChange: (next: BoardAngle) => void
  /** Whether the gym lists this board type, or this type at this angle. What it lists is
   *  marked "Listed now". Left out when nothing on offer is listed. */
  isListed?: (layoutId: number, angle?: number) => boolean
  /** The accessible names of the two groups. */
  boardsLabel: string
  anglesLabel: string
}

/** The name under a board's picture: "Mini 2025", "Masters 2019", "2024". */
function tileName(board: CatalogBoardDef): string {
  return board.name.replace('MoonBoard ', '')
}

export function BoardAnglePicker({
  boards,
  layoutId,
  angle,
  onChange,
  isListed = () => false,
  boardsLabel,
  anglesLabel,
}: BoardAnglePickerProps) {
  const board = layoutId === null ? undefined : boardByLayoutId(layoutId)

  /** Tapping the chosen board un-chooses it. */
  function chooseBoard(id: number) {
    const next = layoutId === id ? null : id
    // Keep the angle only when the next board has it too. A board with one angle takes it:
    // the server refuses a board without an angle.
    const nextAngles = next === null ? [] : (boardByLayoutId(next)?.angles ?? [])
    const nextAngle = nextAngles.length === 1 ? nextAngles[0] : angle !== null && nextAngles.includes(angle) ? angle : null
    onChange({ layoutId: next, angle: nextAngle })
  }

  return (
    <>
      <div role="group" aria-label={boardsLabel} className="grid grid-cols-3 gap-2 pt-2">
        {boards.map((b) => (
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
        <div role="group" aria-label={anglesLabel} className="space-y-1.5">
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
                  onPressedChange={() => onChange({ layoutId, angle: angle === a ? null : a })}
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
