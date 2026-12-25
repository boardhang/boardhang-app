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

import { useMemo } from 'react'
import { useAuth } from '../auth/AuthProvider'
import { getAngle } from '../board/boardStore'
import type { CatalogBoardDef } from '../board/boards'
import { useNewBenchmarksSince } from '../catalog/benchmarkNewsStore'
import { cn } from '@/lib/utils'
import { useEnsureAscentsLoaded } from '../logbook/ascents'
import { pickedGrades } from '../logbook/benchmarkProgress'
import { BenchmarkProgress, useBenchmarkProgress, useGradeChoice } from '../logbook/BenchmarkProgressRows'
import { NewBenchmarks, useNewBenchmarks } from './NewBenchmarks'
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
  const progress = useBenchmarkProgress(board, useSentIds(layoutId), {
    signedIn: useAuth().status !== 'signedOut',
    confirmed: listed.confirmed,
  })
  const choice = useGradeChoice(layoutId)

  if (progress === undefined) return null
  const hasProgress = progress.length > 0
  const hasNew = listed.problems.length > 0
  if (!hasProgress && !hasNew) return null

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
