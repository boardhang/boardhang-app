// The logbook's empty state: a dashed box with a title, a line of text and an optional
// action. The Logbook tab uses it, and Home shows `NoAscents` under "Last session", so
// both screens say the same thing when nothing is logged.

import type { ReactNode } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { hasAngleChoice, type CatalogBoardDef } from '../board/boards'
import { getAngle, getOtherAngle } from '../board/boardStore'
import { Button } from '@/components/ui/button'
import { cn } from '@/lib/utils'

export function EmptyState({
  title,
  body,
  action,
  heading: Heading = 'h2',
  className,
}: {
  title: string
  body: string
  action?: ReactNode
  /** The title's heading level: h3 when the box sits under a section heading. */
  heading?: 'h2' | 'h3'
  className?: string
}) {
  return (
    <div className={cn('rounded-lg border border-dashed border-border p-6 text-center', className)}>
      <Heading className="text-sm font-semibold">{title}</Heading>
      <p className="mx-auto mt-1 max-w-xs text-sm text-muted-foreground">{body}</p>
      {action && <div className="mt-4">{action}</div>}
    </div>
  )
}

/** Nothing logged on the board at its angle: nothing at all, or only at its other angle or on
 *  other boards. Either way it offers the import from the MoonBoard app, unless told not to. */
export function NoAscents({
  board,
  loggedElsewhere,
  otherAngleCount,
  offerImport = true,
  heading,
  className,
}: {
  board: CatalogBoardDef
  /** Ascents exist, at the other angle or on other boards. */
  loggedElsewhere: boolean
  /** Ascents on this board at its other angle. */
  otherAngleCount: number
  /** False where the screen already shows the import. */
  offerImport?: boolean
  heading?: 'h2' | 'h3'
  className?: string
}) {
  const navigate = useNavigate()
  const angle = getAngle(board)
  const importButton = offerImport && (
    <Button variant="outline" onClick={() => void navigate({ to: '/logbook/import' })}>
      Import from MoonBoard
    </Button>
  )
  return loggedElsewhere ? (
    <EmptyState
      title={hasAngleChoice(board) ? `No ascents on ${board.name} at ${angle}°` : `No ascents on ${board.name}`}
      body={
        otherAngleCount > 0
          ? `You have ${otherAngleCount} logged at ${getOtherAngle(board)}°. Change the board’s angle to see ${otherAngleCount === 1 ? 'it' : 'them'}.`
          : 'Switch boards to see ascents logged elsewhere, or bring in your history from the MoonBoard app.'
      }
      action={importButton}
      heading={heading}
      className={className}
    />
  ) : (
    <EmptyState
      title="No logged ascents yet"
      body="When you log tries or an ascent, it'll show up in your logbook."
      action={importButton}
      heading={heading}
      className={className}
    />
  )
}
