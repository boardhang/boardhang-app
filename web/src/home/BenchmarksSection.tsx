// Home's Benchmarks section, one card in two halves: how many of the board's benchmarks the
// climber has sent (`BenchmarkProgress`), and under it the new ones (`NewBenchmarks`). Either
// half can be missing, and with neither the section is hidden.
//
// The grades picked in the progress half apply to both: new ones in other grades are folded
// away under a row that counts them.
//
// Progress is there once the climber is signed in and has logged something on this board, on
// a device that holds the board's catalog. The new ones wait for it, or it would push them
// down as it arrived.
//
// While the logbook first loads there is a skeleton, with room for as many new ones as the
// section last showed. That room stays until the new ones have answered or failed, also once the
// progress above it is there. It can give way to nothing: whether there is anything to show is
// known only then.

import { useEffect, useMemo, useState } from 'react'
import { useAuth } from '../auth/AuthProvider'
import { getAngle } from '../board/boardStore'
import type { CatalogBoardDef } from '../board/boards'
import { useNewBenchmarksSince } from '../catalog/benchmarkNewsStore'
import { cn } from '@/lib/utils'
import { useEnsureAscentsLoaded } from '../logbook/ascents'
import { pickedGrades } from '../logbook/benchmarkProgress'
import { BenchmarkProgress, useBenchmarkProgress, useGradeChoice } from '../logbook/BenchmarkProgressRows'
import { sendsKnown } from '../logbook/sendsKnown'
import { BenchmarksSkeleton, NewBenchmarksSkeleton } from './HomeSkeletons'
import { NewBenchmarks, useNewBenchmarks } from './NewBenchmarks'
import { loadNewBenchmarksShown, saveNewBenchmarksShown } from './newBenchmarksShown'
import { sectionTitle } from './sectionTitle'

export function BenchmarksSection({ board }: { board: CatalogBoardDef }) {
  // Another board has its own picked grades, and its new ones start folded.
  return <Section key={board.layoutId} board={board} />
}

function Section({ board }: { board: CatalogBoardDef }) {
  const { layoutId } = board
  const angle = getAngle(board)
  const since = useNewBenchmarksSince(layoutId, angle)
  const listed = useNewBenchmarks(board, angle, since)
  const { status, isRestoring } = useAuth()
  const { status: logbookStatus, failed } = useEnsureAscentsLoaded()
  const waiting = !sendsKnown({ status, isRestoring }, { status: logbookStatus, failed })
  const progress = useBenchmarkProgress(board, useSentIds(layoutId), {
    signedIn: status !== 'signedOut',
    confirmed: listed.confirmed,
  })
  const choice = useGradeChoice(layoutId)

  // Once shown, the skeleton stays until the catalog cache has answered too. That read alone
  // takes no time to speak of, and a skeleton for it would only flicker on the way back to Home.
  const [waited, setWaited] = useState(waiting)
  if (waiting && !waited) setWaited(true)

  // Room for the new ones is only for their first answer at this angle: a later fetch, also one
  // after a failure, must not bring the skeleton back.
  const [answeredAngle, setAnsweredAngle] = useState<number | null>(null)
  if (!listed.pending && answeredAngle !== angle) setAnsweredAngle(angle)
  const newPending = listed.pending && answeredAngle !== angle

  const newCount = listed.problems.length
  const { settled } = listed
  useEffect(() => {
    if (settled) saveNewBenchmarksShown(layoutId, angle, newCount)
  }, [settled, layoutId, angle, newCount])

  if (waiting || (progress === undefined && waited)) {
    return <BenchmarksSkeleton newCount={loadNewBenchmarksShown(layoutId, angle)} />
  }
  if (progress === undefined) return null
  const hasProgress = progress.length > 0
  const hasNew = newCount > 0
  const room = !hasNew && newPending ? loadNewBenchmarksShown(layoutId, angle) : 0
  if (!hasProgress && !hasNew && room === 0) return null

  return (
    <section aria-label="Benchmarks" className="space-y-2">
      <h2 className={sectionTitle}>Benchmarks</h2>
      <div className="overflow-hidden rounded-xl border">
        {hasProgress && <BenchmarkProgress board={board} rows={progress} choice={choice} />}
        {hasNew && (
          <div className={cn(hasProgress && 'border-t')}>
            <NewBenchmarks
              board={board}
              since={since}
              listed={listed}
              grades={pickedGrades(progress, choice.mode, choice.picked)}
            />
          </div>
        )}
        {room > 0 && (
          <div className={cn(hasProgress && 'border-t')}>
            <NewBenchmarksSkeleton count={room} />
          </div>
        )}
      </div>
    </section>
  )
}

/** The problems the climber has sent on this board. Null when there is no progress to show:
 *  signed out, nothing logged on the board, or the logbook not loaded yet. A load that failed
 *  is not enough, as it is for the new ones: a climb logged since would count as the only one. */
function useSentIds(layoutId: number): ReadonlySet<string> | null {
  const { status, isRestoring } = useAuth()
  const { ascents, complete } = useEnsureAscentsLoaded()
  const known = status !== 'signedOut' && !isRestoring && complete === true
  return useMemo(() => {
    if (!known) return null
    const onBoard = ascents.filter((a) => a.boardLayoutId === layoutId)
    if (onBoard.length === 0) return null
    return new Set(onBoard.flatMap((a) => (a.sent && a.sourceCatalogId ? [a.sourceCatalogId] : [])))
  }, [known, ascents, layoutId])
}
