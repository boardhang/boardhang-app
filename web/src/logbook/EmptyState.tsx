// The logbook's empty state: a dashed box with a title, a line of text and an optional
// action. The Logbook tab uses it, and Home shows `NoAscents` under "Last session", so
// both screens say the same thing when nothing is logged.

import type { ReactNode } from 'react'
import { useNavigate } from '@tanstack/react-router'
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

/** Nothing logged on the board: nothing at all, or only on other boards. Either way it
 *  offers the import from the MoonBoard app. */
export function NoAscents({
  boardName,
  loggedElsewhere,
  heading,
  className,
}: {
  boardName: string
  /** Ascents exist, on other boards. */
  loggedElsewhere: boolean
  heading?: 'h2' | 'h3'
  className?: string
}) {
  const navigate = useNavigate()
  const importButton = (
    <Button variant="outline" onClick={() => void navigate({ to: '/logbook/import' })}>
      Import from MoonBoard
    </Button>
  )
  return loggedElsewhere ? (
    <EmptyState
      title={`No ascents on ${boardName}`}
      body="Switch boards to see ascents logged elsewhere, or bring in your history from the MoonBoard app."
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
