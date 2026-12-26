// The new benchmarks in Home's Benchmarks section (`BenchmarksSection`): the active board's
// at its angle, in the catalog's own rows, under a "5 new" strip. It lists the ones
// climbable on the hold sets on the wall that the climber has not sent, the ones around
// their top grade first.
//
// A benchmark stays for 30 days from the first visit to Home that could show it, so someone
// back after two months gets everything added while they were away (the store keeps the
// visits and says where the list starts). It leaves earlier when the climber sends it, or
// taps "Mark as seen" in the strip, which clears the list and offers an Undo; opening one
// does not remove it.
// With grades picked in the progress half, the ones in other grades are folded away under a
// row that says how many there are, and so are the ones past the first three in the picked
// grades, under a row of their own above it; the strip keeps counting them all, and "Mark as seen"
// clears them all.
// A row opens its problem among those benchmarks. With more than three, "Show all N" under
// the rows opens them all; that also clears the catalog banner, which would otherwise
// announce the same benchmarks above them.
//
// The rows come from this device's catalog cache, and each new list of benchmarks is
// checked against the server, which brings the ones the cache lacks and drops the ones that
// are no longer benchmarks. While one is missing and the server has not answered, "Mark as
// seen" stays away: it would also clear the ones still on their way, which nobody has seen.

import { type ReactNode, useEffect, useId, useMemo, useRef, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { ChevronDown, Sparkles } from 'lucide-react'
import { toast } from 'sonner'
import { useAuth } from '../auth/AuthProvider'
import { getActiveHoldSetsRaw, getAngle } from '../board/boardStore'
import type { CatalogBoardDef } from '../board/boards'
import { GRADE_FILTER_FLOOR, gradeIndex } from '../board/grades'
import type { GradeRange } from '../board/gradeRange'
import { holdSetContext, isClimbable } from '../board/holdSetMembership'
import {
  type BenchmarkEvent,
  clearNewBenchmarks,
  markSeen,
  reachesBackTo,
  recordNewBenchmarksVisit,
  refreshRecentBenchmarks,
  useHomeVisitor,
  useRecentBenchmarks,
  useRecentBenchmarksStatus,
} from '../catalog/benchmarkNewsStore'
import { catalogNavTarget, newBenchmarksSearch } from '../catalog/catalogNav'
import { CatalogRow } from '../catalog/CatalogRow'
import { getCatalogProblemsByIds, pullCatalogProblems, type CatalogProblem } from '../catalog/catalogSync'
import { useEnsureAscentsLoaded } from '../logbook/ascents'
import { rangeText } from '../logbook/benchmarkProgress'
import { sendsKnown } from '../logbook/sendsKnown'
import { useSessionQueue } from '../sessions/queueStore'
import { clearAllMemberStatus, useSessions } from '../sessions/sessionsStore'
import { Button } from '@/components/ui/button'
import { cn } from '@/lib/utils'
import { orderNewBenchmarks, topGradeIndex } from './newBenchmarkOrder'

/** Problems shown before the link to the rest. */
export const NEW_BENCHMARK_ROWS = 3

/** The last "marked as seen" message of each slab. */
const seenMessages = new Map<string, string | number>()

/** How long the message with Undo stays up. */
const UNDO_MS = 5_000

export interface Listed {
  problems: CatalogProblem[]
  /** The date to clear the section through: the newest of `problems`. Null while the catalog
   *  still owes us one, or the list may lack older ones: a clear would take those too. */
  clearThrough: string | null
  /** Everything the list depends on has answered, so it is final, empty or not. */
  settled: boolean
  /** The benchmarks or their problems are still on their way. False once either has failed. */
  pending: boolean
  /** The benchmarks whose problems the server has answered for, now in the catalog cache too. */
  confirmed: BenchmarkEvent[] | null
}

/** The "5 new" strip and the first rows. Render only with something listed. */
export function NewBenchmarks({
  board,
  since,
  listed: { problems, clearThrough },
  grades,
}: {
  board: CatalogBoardDef
  /** Where the list starts, from `useNewBenchmarksSince`. */
  since: string
  /** From `useNewBenchmarks`. */
  listed: Listed
  /** The grades picked in the progress half; null for all of them. */
  grades: GradeRange | null
}) {
  const navigate = useNavigate()
  const angle = getAngle(board)
  // A swipe on a row queues it for the active session; the row's marker is what confirms it.
  const { activeSession } = useSessions()
  const { activeItems } = useSessionQueue(activeSession?.id ?? null)
  const queuedIds = useMemo(() => new Set(activeItems.map((i) => i.sourceCatalogId)), [activeItems])

  const count = problems.length
  const inGrades = grades ? problems.filter((p) => isInGrades(p, grades)) : problems
  const others = grades ? problems.filter((p) => !isInGrades(p, grades)) : []
  // Also in the folds' keys, so that picking other grades folds the rest away again.
  const gradesText = grades ? rangeText(grades) : ''
  const openView = (problem: string) => {
    const target = catalogNavTarget(board)
    // The view opens with every filter reset, and in a session on this board the status chips
    // are filters too: left on, they would hide some of what is listed here.
    if (activeSession?.boardLayoutId === board.layoutId) clearAllMemberStatus()
    void navigate({
      ...target,
      search: { ...target.search, ...newBenchmarksSearch(board.layoutId, angle, since), problem },
    })
  }

  const markAsSeen = (through: string) => {
    const undo = clearNewBenchmarks(board.layoutId, angle, through)
    // Only the last clear can be undone, so an earlier message still up would offer nothing.
    const slab = `${board.layoutId}_${angle}`
    const earlier = seenMessages.get(slab)
    if (earlier !== undefined) toast.dismiss(earlier)
    const message = toast.success(`${count} ${count === 1 ? 'benchmark' : 'benchmarks'} marked as seen`, {
      duration: UNDO_MS,
      action: { label: 'Undo', onClick: undo },
    })
    seenMessages.set(slab, message)
  }

  const row = (p: CatalogProblem) => (
    <CatalogRow
      key={p.source_catalog_id}
      problem={p}
      board={board}
      isNewBenchmark
      isQueued={queuedIds.has(p.source_catalog_id)}
      onSelect={() => openView(p.source_catalog_id)}
    />
  )

  return (
    <section aria-label="New benchmarks">
      <div className="flex min-h-10 items-center justify-between gap-3 border-b border-border bg-muted pr-1 pl-3">
        <h3 className="flex items-center gap-1.5 text-xs font-semibold tabular-nums">
          <Sparkles aria-hidden strokeWidth={2.5} className="size-3.5 text-benchmark" />
          {count} new
        </h3>
        {clearThrough !== null && (
          <Button variant="link" size="sm" className="h-10 px-2 text-xs" onClick={() => markAsSeen(clearThrough)}>
            Mark as seen
          </Button>
        )}
      </div>
      {inGrades.length > 0 && (
        <div className="*:last:border-b-0">{inGrades.slice(0, NEW_BENCHMARK_ROWS).map(row)}</div>
      )}
      {/* With none in other grades, "Show all N" already opens exactly these. */}
      {others.length > 0 && inGrades.length > NEW_BENCHMARK_ROWS && (
        <Fold
          key={`in ${gradesText}`}
          label={`${inGrades.length - NEW_BENCHMARK_ROWS} more in ${gradesText}`}
          className="border-t border-border/50"
        >
          {inGrades.slice(NEW_BENCHMARK_ROWS).map(row)}
        </Fold>
      )}
      {others.length > 0 && (
        <Fold
          key={`outside ${gradesText}`}
          label={othersText(others.length, inGrades.length > 0 ? null : gradesText)}
          className={cn(inGrades.length > 0 && 'border-t border-border/50')}
        >
          {others.map(row)}
        </Fold>
      )}
      {count > NEW_BENCHMARK_ROWS && (
        <Button
          variant="ghost"
          className="h-11 w-full rounded-none border-0 border-t border-border/50 text-xs text-muted-foreground tabular-nums"
          aria-label={`Show all ${count} new benchmarks`}
          onClick={() => {
            openView('')
            markSeen(board.layoutId, angle)
          }}
        >
          Show all {count}
        </Button>
      )}
    </section>
  )
}

/** A row that says what is folded away under it, and unfolds it. */
function Fold({ label, className, children }: { label: string; className?: string; children: ReactNode }) {
  const [unfolded, setUnfolded] = useState(false)
  const id = useId()
  return (
    <>
      <button
        type="button"
        aria-expanded={unfolded}
        aria-controls={id}
        onClick={() => setUnfolded(!unfolded)}
        className={cn(
          'flex min-h-11 w-full items-center justify-between gap-3 px-3 text-left text-xs font-medium text-muted-foreground tabular-nums transition-colors hover:text-foreground',
          className,
        )}
      >
        {label}
        <ChevronDown aria-hidden className={cn('size-4 shrink-0 transition-transform', unfolded && 'rotate-180')} />
      </button>
      {unfolded && (
        <div id={id} className="border-t border-border/50 *:last:border-b-0">
          {children}
        </div>
      )}
    </>
  )
}

/** Grades below the filter's lowest count as that one, as in the progress half. */
function isInGrades(problem: CatalogProblem, [lo, hi]: GradeRange): boolean {
  const grade = Math.max(gradeIndex(problem.grade), GRADE_FILTER_FLOOR)
  return grade >= lo && grade <= hi
}

/** `emptyGrades`: the picked grades when none of the new ones is in them. */
function othersText(count: number, emptyGrades: string | null): string {
  const where = count === 1 ? 'in another grade' : 'in other grades'
  return emptyGrades === null ? `${count} more ${where}` : `None in ${emptyGrades}. ${count} ${where}`
}

/** The slab's benchmarks added after `since` that are climbable on the wall's hold sets and
 *  not sent by the climber, in the section's order. Empty until the benchmarks, the catalog
 *  cache and, signed in, the logbook have all answered. */
export function useNewBenchmarks(board: CatalogBoardDef, angle: number, since: string): Listed {
  const { layoutId } = board
  const [visit, setVisit] = useState<Visit | null>(null)
  // Best-effort: offline, or with the fetch failing, the section shows what it last fetched.
  // Again when `since` moves (a clear, a new day), as the list fetched before may not reach
  // back to it; for another account, whose visit has to go on record; and, like the sessions
  // to resume, when the app comes back to the front or the connection returns.
  const visitor = useHomeVisitor()
  useEffect(() => {
    let cancelled = false
    const refresh = async () => {
      if (document.visibilityState !== 'visible') return
      const at = new Date()
      const events = await refreshRecentBenchmarks(layoutId, angle, at)
      if (events && !cancelled) setVisit({ layoutId, angle, visitor, at, events })
    }
    void refresh()
    document.addEventListener('visibilitychange', refresh)
    window.addEventListener('online', refresh)
    return () => {
      cancelled = true
      document.removeEventListener('visibilitychange', refresh)
      window.removeEventListener('online', refresh)
    }
  }, [layoutId, angle, since, visitor])
  const events = useRecentBenchmarks(layoutId, angle)
  const fetchStatus = useRecentBenchmarksStatus(layoutId, angle)
  const { entries: cached, confirmed, asked } = useCachedProblems(events)
  // Read in render: the board store re-renders Home when the wall's hold sets change.
  const activeHoldSetsRaw = getActiveHoldSetsRaw(layoutId)

  const { status, isRestoring } = useAuth()
  const { status: logbookStatus, ascents, failed } = useEnsureAscentsLoaded()
  const known = sendsKnown({ status, isRestoring }, { status: logbookStatus, failed })

  const listed = useMemo((): Omit<Listed, 'pending'> => {
    if (!known) return { problems: [], clearThrough: null, settled: false, confirmed }
    const sent = new Set(ascents.filter((a) => a.sent && a.boardLayoutId === layoutId).map((a) => a.sourceCatalogId))
    const { membership, active } = holdSetContext(board.membershipResource, activeHoldSetsRaw)
    const from = Date.parse(since)
    // The list can hold one from before `since`: fetched on an earlier day, or just cleared.
    const current = events.filter((e) => Date.parse(e.createdAt) > from)
    const settled =
      fetchStatus === 'fetched' &&
      (confirmed === events || current.every((e) => cached.get(e.sourceCatalogId)?.is_benchmark))
    const listed = current.flatMap(({ sourceCatalogId, createdAt }) => {
      const problem = cached.get(sourceCatalogId)
      // One without the seal was cached before it became a benchmark, or has stopped being one.
      if (!problem?.is_benchmark || sent.has(sourceCatalogId) || !isClimbable(membership, problem.holds, active)) return []
      return [{ problem, createdAt }]
    })
    if (listed.length === 0) return { problems: [], clearThrough: null, settled, confirmed }
    return {
      problems: orderNewBenchmarks(listed, topGradeIndex(ascents, layoutId)),
      // The events come newest first, so the first listed is the newest.
      clearThrough: settled && reachesBackTo(events, since) ? listed[0].createdAt : null,
      settled,
      confirmed,
    }
  }, [known, ascents, layoutId, events, fetchStatus, since, cached, confirmed, board.membershipResource, activeHoldSetsRaw])

  // The one place where a visit to Home goes on record, which starts the 30 days: Home is in
  // front of the climber and the section has settled on what this visit fetched. In a hidden
  // tab nothing is recorded; coming back to it fetches again.
  const { settled } = listed
  useEffect(() => {
    if (!visit || !settled || document.visibilityState !== 'visible') return
    if (visit.layoutId !== layoutId || visit.angle !== angle || visit.visitor !== visitor || visit.events !== events) return
    recordNewBenchmarksVisit(layoutId, angle, visit.at)
    setVisit(null)
  }, [visit, settled, layoutId, angle, visitor, events])

  const pending = fetchStatus === 'pending' || (fetchStatus === 'fetched' && !settled && events.length > 0 && asked !== events)
  return { ...listed, pending }
}

/** A visit to Home that the server has answered and that is not on record yet: which slab,
 *  whose, when the benchmarks were asked for, and the answer. */
interface Visit {
  layoutId: number
  angle: number
  visitor: string
  at: Date
  events: BenchmarkEvent[]
}

/** What this device knows about a list of events. */
interface Known {
  entries: Map<string, CatalogProblem>
  /** The events whose problems the server has answered for, so `entries` is as good as it gets. */
  confirmed: BenchmarkEvent[] | null
  /** The events whose problems the server was asked for, whether it answered or not. */
  asked: BenchmarkEvent[] | null
  /** The problems the server has answered for, for these events or a list before them. One
   *  that is not in `entries` was retired. */
  answered: Set<string>
}
const NOTHING_KNOWN: Known = { entries: new Map(), confirmed: null, asked: null, answered: new Set() }

/** What is known already, with what the cache holds. The cache can be behind the server's last
 *  answer (it is not always written to) or, after a sync of the catalog, ahead of it. */
function withCached({ entries, answered }: Known, cached: Map<string, CatalogProblem>): Known {
  const merged = new Map(entries)
  for (const [id, row] of cached) {
    const shown = entries.get(id)
    if (shown ? (row.updated_at ?? '') >= (shown.updated_at ?? '') : !answered.has(id)) merged.set(id, row)
  }
  return { entries: merged, confirmed: null, asked: null, answered }
}

/** What was last known for a list of events. The store hands Home the same list until its next
 *  fetch, so on the way back to Home the section is drawn at once instead of a frame late, and
 *  the server is not asked again about the same list. */
const lastKnown = new WeakMap<BenchmarkEvent[], Known>()

/** The events' problems as this device's catalog cache holds them, then as the server has them
 *  now: the cache can lack one, hold it from before it became a benchmark, or still hold it as
 *  one after it was retired or lost its status. Only those problems are fetched, not the slab.
 *  When the server cannot be reached, it is asked again with the next fetch of the events. */
function useCachedProblems(events: BenchmarkEvent[]): Known {
  const [known, setKnown] = useState(() => lastKnown.get(events) ?? NOTHING_KNOWN)
  // What the section has shown, for the next list to start from: on a board whose catalog was
  // never downloaded the cache holds none of it. It keeps the problems of the lists before,
  // which an Undo of "Mark as seen" brings back.
  const shown = useRef(known)
  useEffect(() => {
    let cancelled = false
    const show = (next: Known) => {
      if (events.length > 0) lastKnown.set(events, next)
      if (cancelled) return
      const earlier = [...shown.current.entries].filter(([id]) => !next.answered.has(id))
      shown.current = {
        entries: new Map([...earlier, ...next.entries]),
        confirmed: null,
        asked: null,
        answered: new Set([...shown.current.answered, ...next.answered]),
      }
      setKnown(next)
    }
    const before = lastKnown.get(events)
    if (events.length === 0 || before?.confirmed === events) {
      show(before ?? NOTHING_KNOWN)
      return
    }
    const ids = events.map((e) => e.sourceCatalogId)
    void (async () => {
      let held = shown.current
      try {
        const cached = await getCatalogProblemsByIds(ids)
        if (cancelled) return
        held = withCached(shown.current, cached)
        show(held)
        const current = await pullCatalogProblems(ids)
        if (current) {
          show({ entries: current, confirmed: events, asked: events, answered: new Set(ids) })
          return
        }
      } catch {
        /* best-effort: the section lists what the cache holds */
      }
      // Not after leaving: a later visit may have had its answer by now.
      if (!cancelled) show({ ...held, asked: events })
    })()
    return () => {
      cancelled = true
    }
  }, [events])
  return known
}
