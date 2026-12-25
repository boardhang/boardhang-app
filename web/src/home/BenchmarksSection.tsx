// Home's Benchmarks section, one card in two halves: how many of the board's benchmarks the
// climber has sent (`BenchmarkProgress`), and under it the new ones (`NewBenchmarks`). Either
// half can be missing, and with neither the section is hidden.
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
import { BenchmarkProgress, useBenchmarkProgress } from '../logbook/BenchmarkProgressRows'
import { sendsKnown } from '../logbook/sendsKnown'
import { NewBenchmarks, useNewBenchmarks } from './NewBenchmarks'
import { sectionTitle } from './sectionTitle'

export function BenchmarksSection({ board }: { board: CatalogBoardDef }) {
  const { layoutId } = board
  const angle = getAngle(board)
  const since = useNewBenchmarksSince(layoutId, angle)
  const listed = useNewBenchmarks(board, angle, since)
  const progress = useBenchmarkProgress(board, useSentIds(layoutId))

  if (progress === undefined) return null
  const hasProgress = progress.length > 0
  const hasNew = listed.problems.length > 0
  if (!hasProgress && !hasNew) return null

  return (
    <section aria-label="Benchmarks" className="space-y-2">
      <h2 className={sectionTitle}>Benchmarks</h2>
      <div className="overflow-hidden rounded-xl border">
        {hasProgress && <BenchmarkProgress key={layoutId} board={board} rows={progress} />}
        {hasNew && (
          <div className={cn(hasProgress && 'border-t')}>
            <NewBenchmarks board={board} since={since} listed={listed} />
          </div>
        )}
      </div>
    </section>
  )
}

/** The problems the climber has sent on this board. Null when there is no progress to show:
 *  signed out, the logbook not known yet, or nothing logged on the board. */
function useSentIds(layoutId: number): ReadonlySet<string> | null {
  const { status, isRestoring } = useAuth()
  const { status: logbookStatus, ascents, failed } = useEnsureAscentsLoaded()
  const known = status !== 'signedOut' && sendsKnown({ status, isRestoring }, { status: logbookStatus, failed })
  return useMemo(() => {
    if (!known) return null
    const onBoard = ascents.filter((a) => a.boardLayoutId === layoutId)
    if (onBoard.length === 0) return null
    return new Set(onBoard.flatMap((a) => (a.sent && a.sourceCatalogId ? [a.sourceCatalogId] : [])))
  }, [known, ascents, layoutId])
}
