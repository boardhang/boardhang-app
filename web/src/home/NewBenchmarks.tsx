// Home's "New benchmarks" section: the active board's new benchmarks at its angle, in the
// catalog's own rows. It lists the ones climbable on the hold sets on the wall that the
// climber has not sent, the ones around their top grade first.
//
// A benchmark stays for 30 days from the first visit to Home that could show it, so someone
// back after two months gets everything added while they were away (the store keeps the
// visits and says where the list starts). It leaves earlier when the climber sends it, or
// clears the section with the button beside the heading; opening one does not remove it.
// A row opens its problem among those benchmarks. With more than three, "All N" opens them
// all; that also clears the catalog banner, which would otherwise announce the same
// benchmarks above them.
//
// The rows come from this device's catalog cache. A benchmark the cache does not hold yet
// (added since the board's catalog was last opened) is fetched with one catalog sync.

import { useEffect, useMemo, useRef, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { X } from 'lucide-react'
import { useAuth } from '../auth/AuthProvider'
import { getActiveHoldSetsRaw, getAngle } from '../board/boardStore'
import type { CatalogBoardDef } from '../board/boards'
import { holdSetContext, isClimbable } from '../board/holdSetMembership'
import {
  type BenchmarkEvent,
  clearNewBenchmarks,
  markSeen,
  refreshRecentBenchmarks,
  useNewBenchmarksSince,
  useRecentBenchmarks,
} from '../catalog/benchmarkNewsStore'
import { catalogNavTarget, newBenchmarksSearch } from '../catalog/catalogNav'
import { CatalogRow } from '../catalog/CatalogRow'
import { getCatalogProblemsByIds, syncSlab, type CatalogProblem } from '../catalog/catalogSync'
import { useEnsureAscentsLoaded } from '../logbook/ascents'
import { Button } from '@/components/ui/button'
import { orderNewBenchmarks, topGradeIndex } from './newBenchmarkOrder'
import { sectionTitle } from './sectionTitle'

/** Problems shown before the link to the rest. */
const NEW_BENCHMARK_ROWS = 3

const NO_ENTRIES: Map<string, CatalogProblem> = new Map()
const NO_PROBLEMS: CatalogProblem[] = []

export function NewBenchmarks({ board }: { board: CatalogBoardDef }) {
  const navigate = useNavigate()
  const angle = getAngle(board)
  const since = useNewBenchmarksSince(board.layoutId, angle)
  const problems = useNewBenchmarks(board, angle, since)
  if (problems.length === 0) return null

  const count = problems.length
  const openView = (problem: string) => {
    const target = catalogNavTarget(board)
    void navigate({
      ...target,
      search: { ...target.search, ...newBenchmarksSearch(board.layoutId, angle, since), problem },
    })
  }

  return (
    <section aria-label="New benchmarks" className="space-y-2">
      <div className="flex items-center justify-between gap-3">
        <h2 className={sectionTitle}>New benchmarks</h2>
        {/* The negative margins keep the heading's line as tall as the other sections'. */}
        <div className="-my-2 -mr-2 flex items-center gap-1">
          {count > NEW_BENCHMARK_ROWS && (
            <Button
              variant="link"
              size="sm"
              className="h-auto p-0"
              aria-label={`View all ${count} new benchmarks`}
              onClick={() => {
                openView('')
                markSeen(board.layoutId, angle)
              }}
            >
              All {count}
            </Button>
          )}
          <Button
            variant="ghost"
            size="icon"
            className="h-8 w-8 text-muted-foreground hover:text-foreground"
            aria-label="Clear new benchmarks"
            onClick={() => clearNewBenchmarks(board.layoutId, angle)}
          >
            <X className="h-4 w-4" />
          </Button>
        </div>
      </div>
      <div className="overflow-hidden rounded-xl border *:last:border-b-0">
        {problems.slice(0, NEW_BENCHMARK_ROWS).map((p) => (
          <CatalogRow
            key={p.source_catalog_id}
            problem={p}
            board={board}
            isNewBenchmark
            onSelect={() => openView(p.source_catalog_id)}
          />
        ))}
      </div>
    </section>
  )
}

/** The slab's benchmarks added after `since` that are climbable on the wall's hold sets and
 *  not sent by the climber, in the section's order. Empty until the benchmarks, the catalog
 *  cache and, signed in, the logbook have all answered. */
function useNewBenchmarks(board: CatalogBoardDef, angle: number, since: string): CatalogProblem[] {
  const { layoutId } = board
  // Best-effort: offline, or with the fetch failing, the section shows what it last fetched.
  // Again when `since` moves (another account, a clear, a new day): the list fetched before
  // may not reach back to it.
  useEffect(() => {
    void refreshRecentBenchmarks(layoutId, angle)
  }, [layoutId, angle, since])
  const events = useRecentBenchmarks(layoutId, angle)
  const cached = useCachedProblems(layoutId, angle, events)
  // Read in render: the board store re-renders Home when the wall's hold sets change.
  const activeHoldSetsRaw = getActiveHoldSetsRaw(layoutId)

  const { status, isRestoring } = useAuth()
  const { status: logbookStatus, ascents } = useEnsureAscentsLoaded()
  // Signed in, the list waits for the logbook, or a sent benchmark would show and then go.
  // A logbook that failed to load holds nothing back: nothing counts as sent.
  const sendsKnown =
    !isRestoring && (status === 'signedOut' || logbookStatus === 'loaded' || logbookStatus === 'error' || ascents.length > 0)

  return useMemo(() => {
    if (!sendsKnown) return NO_PROBLEMS
    const sent = new Set(ascents.filter((a) => a.sent && a.boardLayoutId === layoutId).map((a) => a.sourceCatalogId))
    const { membership, active } = holdSetContext(board.membershipResource, activeHoldSetsRaw)
    const from = Date.parse(since)
    const listed = events.flatMap(({ sourceCatalogId, createdAt }) => {
      // The list can hold one from before `since`: fetched on an earlier day, or just cleared.
      if (Date.parse(createdAt) <= from) return []
      const problem = cached.get(sourceCatalogId)
      if (!problem || sent.has(sourceCatalogId) || !isClimbable(membership, problem.holds, active)) return []
      return [{ problem, createdAt }]
    })
    return orderNewBenchmarks(listed, topGradeIndex(ascents, layoutId))
  }, [sendsKnown, ascents, layoutId, events, since, cached, board.membershipResource, activeHoldSetsRaw])
}

/** What the last read found for a list of events. The store hands Home the same list until
 *  its next fetch, so on the way back to Home the section is drawn at once instead of a
 *  frame late. */
const lastRead = new WeakMap<BenchmarkEvent[], Map<string, CatalogProblem>>()

/** The events' problems as this device's catalog cache holds them. When some are missing or
 *  held from before they became benchmarks, the slab is synced once for that set of ids and
 *  the cache is read again after it. */
function useCachedProblems(layoutId: number, angle: number, events: BenchmarkEvent[]): Map<string, CatalogProblem> {
  const [entries, setEntries] = useState(() => lastRead.get(events) ?? NO_ENTRIES)
  const sync = useRef<{ key: string; done: Promise<unknown> } | null>(null)
  useEffect(() => {
    if (events.length === 0) {
      setEntries(NO_ENTRIES)
      return
    }
    const ids = events.map((e) => e.sourceCatalogId)
    let cancelled = false
    const read = async () => {
      const found = await getCatalogProblemsByIds(ids)
      lastRead.set(events, found)
      if (!cancelled) setEntries(found)
      return found
    }
    void (async () => {
      try {
        const found = await read()
        // A problem promoted after this device cached it is there as its old self (no seal,
        // an old grade), so it counts as missing too.
        const missing = ids.filter((id) => !found.get(id)?.is_benchmark).sort()
        if (missing.length === 0 || cancelled) return
        // Every visit to Home fetches the benchmarks again, each time as a new array, and
        // this effect runs again. One sync serves every run with the same ids missing (so a
        // benchmark the catalog never delivers is not fetched over and over), and each run
        // reads the cache again once that sync is done.
        // A sync that could not reach the server is forgotten, so the next run tries again.
        const key = `${layoutId}:${angle}:${missing.join(',')}`
        if (sync.current?.key !== key) {
          const done = syncSlab(layoutId, angle).then((result) => {
            if (!result.synced && sync.current?.key === key) sync.current = null
          })
          sync.current = { key, done }
        }
        await sync.current.done
        if (!cancelled) await read()
      } catch {
        /* best-effort: the section lists what the cache holds */
      }
    })()
    return () => {
      cancelled = true
    }
  }, [layoutId, angle, events])
  return entries
}
