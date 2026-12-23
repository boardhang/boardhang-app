import { useState } from 'react'
import type { ImportJob, LoginImportState } from './loginImportStore'

export interface HeldEnding {
  /** The request whose ending this visit is about. */
  ended: ImportJob | null
  resultClosed: boolean
  closeResult: () => void
}

/** Holds on to an ending for as long as the import screen is open, the request-your-data view
 *  included. `shown`: whether the list, which tells it, is on screen. */
export function useHeldEnding({ userId, overview }: LoginImportState, shown: boolean): HeldEnding {
  const [held, setHeld] = useState<{
    userId: string | null
    job: ImportJob
    resultClosed: boolean
  } | null>(null)
  const unseen = overview?.unseen ?? null

  if (held && held.userId !== userId) {
    setHeld(null)
  } else if (shown && unseen && unseen.id !== held?.job.id) {
    setHeld({ userId, job: unseen, resultClosed: false })
  } else if (held && overview?.open_job && !unseen) {
    setHeld(null) // a new request: the last one's ending is over
  }

  return {
    ended: held?.job ?? null,
    resultClosed: held?.resultClosed ?? false,
    closeResult: () => setHeld((h) => h && { ...h, resultClosed: true }),
  }
}
