// Whether a list that leaves out what the climber has sent can be shown yet. Shared by Home's
// new benchmarks and the catalog view they open, so the two wait for the same thing.

import type { AuthStatus } from '../auth/types'
import type { AscentsState } from './ascents'

/** Signed in, such a list waits for the logbook, or a sent problem would show and then go. Rows
 *  alone do not mean it has loaded: a climb logged during the first load is there before it. A
 *  logbook that failed to load holds nothing back (nothing counts as sent), also while it is
 *  loaded again, or the list would go and come back with every retry. */
export function sendsKnown(
  auth: { status: AuthStatus; isRestoring: boolean },
  logbook: Pick<AscentsState, 'status' | 'failed'>,
): boolean {
  if (auth.isRestoring) return false
  return auth.status === 'signedOut' || logbook.status === 'loaded' || logbook.status === 'error' || logbook.failed === true
}
