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
// The rows come from this device's catalog cache, and each new list of benchmarks is
// checked against the server, which brings the ones the cache lacks and drops the ones that
// are no longer benchmarks. While one is missing and the server has not answered, the clear
// button stays away: it would also clear the ones still on their way, which nobody has seen.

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
  recordNewBenchmarksVisit,
  refreshRecentBenchmarks,
  useHomeVisitor,
  useNewBenchmarksSince,
  useRecentBenchmarks,
} from '../catalog/benchmarkNewsStore'
import { catalogNavTarget, newBenchmarksSearch } from '../catalog/catalogNav'
import { CatalogRow } from '../catalog/CatalogRow'
import { getCatalogProblemsByIds, pullCatalogProblems, type CatalogProblem } from '../catalog/catalogSync'
import { loadAscents, useEnsureAscentsLoaded } from '../logbook/ascents'
import { useSessionQueue } from '../sessions/queueStore'
import { clearAllMemberStatus, useSessions } from '../sessions/sessionsStore'
import { Button } from '@/components/ui/button'
import { orderNewBenchmarks, topGradeIndex } from './newBenchmarkOrder'
import { sectionTitle } from './sectionTitle'

/** Problems shown before the link to the rest. */
const NEW_BENCHMARK_ROWS = 3

interface Listed {
  problems: CatalogProblem[]
  /** The date to clear the section through: the newest of `problems`. Null while the catalog
   *  still owes us one. */
  clearThrough: string | null
  /** Everything the list depends on has answered, so it is final, empty or not. */
  settled: boolean
}
const WAITING: Listed = { problems: [], clearThrough: null, settled: false }

export function NewBenchmarks({ board }: { board: CatalogBoardDef }) {
  const navigate = useNavigate()
  const angle = getAngle(board)
  const since = useNewBenchmarksSince(board.layoutId, angle)
  const { problems, clearThrough } = useNewBenchmarks(board, angle, since)
  // A swipe on a row queues it for the active session; the row's marker is what confirms it.
  const { activeSession } = useSessions()
  const { activeItems } = useSessionQueue(activeSession?.id ?? null)
  const queuedIds = useMemo(() => new Set(activeItems.map((i) => i.sourceCatalogId)), [activeItems])
  if (problems.length === 0) return null

  const count = problems.length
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
          {clearThrough !== null && (
            <Button
              variant="ghost"
              size="icon"
              className="h-8 w-8 text-muted-foreground hover:text-foreground"
              aria-label="Clear new benchmarks"
              onClick={() => clearNewBenchmarks(board.layoutId, angle, clearThrough)}
            >
              <X className="h-4 w-4" />
            </Button>
          )}
        </div>
      </div>
      <div className="overflow-hidden rounded-xl border *:last:border-b-0">
        {problems.slice(0, NEW_BENCHMARK_ROWS).map((p) => (
          <CatalogRow
            key={p.source_catalog_id}
            problem={p}
            board={board}
            isNewBenchmark
            isQueued={queuedIds.has(p.source_catalog_id)}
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
function useNewBenchmarks(board: CatalogBoardDef, angle: number, since: string): Listed {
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
  const { entries: cached, confirmed } = useCachedProblems(events)
  // Read in render: the board store re-renders Home when the wall's hold sets change.
  const activeHoldSetsRaw = getActiveHoldSetsRaw(layoutId)

  const { status, isRestoring } = useAuth()
  const { status: logbookStatus, ascents } = useEnsureAscentsLoaded()
  // Nothing else loads a logbook again that failed to, and until it has loaded, sent
  // benchmarks are listed as new.
  useEffect(() => {
    if (logbookStatus !== 'error') return
    const retry = () => void loadAscents()
    const retryIfVisible = () => {
      if (document.visibilityState === 'visible') retry()
    }
    document.addEventListener('visibilitychange', retryIfVisible)
    window.addEventListener('online', retry)
    return () => {
      document.removeEventListener('visibilitychange', retryIfVisible)
      window.removeEventListener('online', retry)
    }
  }, [logbookStatus])
  // Signed in, the list waits for the logbook, or a sent benchmark would show and then go. Rows
  // alone do not mean it has loaded: a climb logged during the first load is there before it.
  // A logbook that failed to load holds nothing back: nothing counts as sent. That goes on
  // while it is loaded again, or the section would go and come back with every retry.
  const [failedFor, setFailedFor] = useState<string | null>(null)
  if (logbookStatus === 'error' && failedFor !== visitor) setFailedFor(visitor)
  if (logbookStatus === 'loaded' && failedFor !== null) setFailedFor(null)
  const sendsKnown =
    !isRestoring &&
    (status === 'signedOut' || logbookStatus === 'loaded' || failedFor === visitor)

  const listed = useMemo((): Listed => {
    if (!sendsKnown) return WAITING
    const sent = new Set(ascents.filter((a) => a.sent && a.boardLayoutId === layoutId).map((a) => a.sourceCatalogId))
    const { membership, active } = holdSetContext(board.membershipResource, activeHoldSetsRaw)
    const from = Date.parse(since)
    // The list can hold one from before `since`: fetched on an earlier day, or just cleared.
    const current = events.filter((e) => Date.parse(e.createdAt) > from)
    const settled = confirmed === events || current.every((e) => cached.get(e.sourceCatalogId)?.is_benchmark)
    const listed = current.flatMap(({ sourceCatalogId, createdAt }) => {
      const problem = cached.get(sourceCatalogId)
      // One without the seal was cached before it became a benchmark, or has stopped being one.
      if (!problem?.is_benchmark || sent.has(sourceCatalogId) || !isClimbable(membership, problem.holds, active)) return []
      return [{ problem, createdAt }]
    })
    if (listed.length === 0) return { problems: [], clearThrough: null, settled }
    return {
      problems: orderNewBenchmarks(listed, topGradeIndex(ascents, layoutId)),
      // The events come newest first, so the first listed is the newest.
      clearThrough: settled ? listed[0].createdAt : null,
      settled,
    }
  }, [sendsKnown, ascents, layoutId, events, since, cached, confirmed, board.membershipResource, activeHoldSetsRaw])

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

  return listed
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
}
const NOTHING_KNOWN: Known = { entries: new Map(), confirmed: null }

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
  // What the section shows now, for the next list to start from: on a board whose catalog was
  // never downloaded the cache holds none of it.
  const shown = useRef(known)
  useEffect(() => {
    let cancelled = false
    const show = (next: Known) => {
      if (events.length > 0) lastKnown.set(events, next)
      if (cancelled) return
      shown.current = next
      setKnown(next)
    }
    const before = lastKnown.get(events)
    if (events.length === 0 || before?.confirmed === events) {
      show(before ?? NOTHING_KNOWN)
      return
    }
    const ids = events.map((e) => e.sourceCatalogId)
    void (async () => {
      try {
        const cached = await getCatalogProblemsByIds(ids)
        if (cancelled) return
        show({ entries: new Map([...shown.current.entries, ...cached]), confirmed: null })
        const current = await pullCatalogProblems(ids)
        if (current) show({ entries: current, confirmed: events })
      } catch {
        /* best-effort: the section lists what the cache holds */
      }
    })()
    return () => {
      cancelled = true
    }
  }, [events])
  return known
}
