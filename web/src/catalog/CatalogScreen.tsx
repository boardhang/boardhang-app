// Wires the routed board's slab into the browsing UI: the filter bar, the list,
// the recents sheet, and the detail pager. The URL is the source of truth —
// filters, sort, search, the resolved angle, and the open problem all come from
// `?…` search params and are written back with `navigate` (replace for
// filters/search, push-on-open / replace-on-swipe for the problem drawer). Owns
// the single useSlab and derives the filter context (favorites + installed-hold-set
// climbable check).

import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { Loader2 } from 'lucide-react'
import { toast } from 'sonner'
import { getRouteApi } from '@tanstack/react-router'
import { FONT_GRADES, GRADE_FILTER_FLOOR, gradeIndex } from '../board/grades'
import { boardByLayoutId, defaultAngle } from '../board/boards'
import { getActiveHoldSetsRaw, getAngle, setAngle, useBoardStore } from '../board/boardStore'
import { holdSetContext, isClimbable } from '../board/holdSetMembership'
import { CatalogList } from './CatalogList'
import { FilterSheet } from './FilterSheet'
import { FilterPillBar } from './FilterPillBar'
import { SessionBar } from './SessionBar'
import { RecentsSheet } from './RecentsSheet'
import { LastOpenedBar } from './LastOpenedBar'
import { dismissLastOpened } from './lastOpenedStore'
import { useBottomSlot } from '../shell/bottomSlot'
import { isAngleEdited } from '../boards/angleEdited'
import { useHeaderFilterSlot } from '../shell/headerFilterSlot'
import { useHeaderSessionSlot } from '../shell/headerSessionSlot'
import { ProblemDetail } from './ProblemDetail'
import { Drawer, DrawerContent, DrawerTitle } from '@/components/ui/drawer'
import { Button } from '@/components/ui/button'
import { cn } from '@/lib/utils'
import {
  applyFilters,
  setterOptions,
  type FilterContext,
  type FilterState,
  type SetterOption,
} from './filters'
import { filtersToSearch, searchToFilters } from './catalogSearch'
import { saveSeed } from './filterSeed'
import { useFavorites } from './favoritesStore'
import {
  fetchEventIdsSince,
  recentBenchmarks,
  filterNewsIds,
  markSeen,
  refreshBenchmarkNews,
  useBenchmarkNewsVersion,
} from './benchmarkNewsStore'
import { NewBenchmarksBanner } from './NewBenchmarksBanner'
import { newBenchmarksSearch } from './catalogNav'
import { loadLists, useSavedLists } from '../lists/listsStore'
import { useListMemberIds } from '../lists/useListMemberIds'
import { useSlab } from './useSlab'
import { usePullToRefresh } from './usePullToRefresh'
import { useProblemDrawer } from './useProblemDrawer'
import { useEnsureAscentsLoaded } from '../logbook/ascents'
import { sendsKnown } from '../logbook/sendsKnown'
import { useAuth } from '../auth/AuthProvider'
import { useSessions } from '../sessions/sessionsStore'
import { useSessionQueue } from '../sessions/queueStore'
import { useMemberAscents, withSelfSends } from '../sessions/memberAscentsStore'
import { useBoardSelfSends } from './useBoardSelfSends'
import { useMemberSenders } from './useMemberSenders'
import { getCatalogProblemsByIds, pullCatalogProblems, type CatalogProblem } from './catalogSync'

const routeApi = getRouteApi('/board/$layoutId/catalog')

export function CatalogScreen() {
  const { layoutId } = routeApi.useParams()
  const search = routeApi.useSearch()
  const navigate = routeApi.useNavigate()

  const { addedBoards, addBoard } = useBoardStore()
  // beforeLoad guarantees the board exists in the registry (unknown ids redirect).
  const board = boardByLayoutId(Number(layoutId))!
  const added = addedBoards.some((b) => b.layoutId === board.layoutId)

  // Angle comes from the URL (?angle), never a fresh getAngle() in render — the URL
  // is the single truth, so localStorage can't drift from it. Fall back to the
  // board's default when the URL omits it or names an angle the board doesn't have.
  const angle = board.angles.includes(search.angle) ? search.angle : defaultAngle(board)

  // Mirror the resolved angle back into boardStore so the screens that can't read this
  // route (the boards drawer, the edit page) stay coherent with a deep-linked ?angle.
  // Only writes when it differs.
  //
  // One exception: an angle just set on the board's edit page beats the URL. Browser
  // Back from that page lands on a history entry that still carries the old ?angle, and
  // mirroring it would undo the edit — so move the URL to the stored angle instead (see
  // boards/angleEdited). Safe to run twice: it navigates only while the two differ.
  useEffect(() => {
    const stored = getAngle(board)
    if (stored === angle) return
    if (isAngleEdited(board.layoutId)) {
      void navigate({
        search: (prev) => ({ ...prev, angle: stored === defaultAngle(board) ? 0 : stored }),
        replace: true,
      })
      return
    }
    setAngle(board.layoutId, angle)
  }, [board, angle, navigate])

  const { problems, loading, degraded, resync: resyncSlab, refresh } = useSlab(board.layoutId, angle)
  // Pulls under way: by hand and for the ?newSince view, and one can overtake the other.
  const [pulls, setPulls] = useState(0)
  const trackPull = useCallback(async (pull: () => Promise<boolean | null>) => {
    setPulls((n) => n + 1)
    try {
      return await pull()
    } finally {
      setPulls((n) => n - 1)
    }
  }, [])
  const { favoriteIds } = useFavorites()

  // Logged sends → the green "sent" check on rows/detail (iOS parity). The ascents
  // store is a global singleton the Logbook tab also feeds; ensure it's loaded here too
  // so the check appears even when the catalog is opened without first visiting the logbook.
  const { status: ascentsStatus, failed: ascentsFailed } = useEnsureAscentsLoaded()
  const { status: authStatus, isRestoring } = useAuth()
  // Two derived gates (see plan KTD5): `statusReady` decides whether the status
  // predicate + count run (needs ascents actually loaded, else a ?status= deep-link
  // would blank the list before data arrives); `signedOut` decides whether the chips
  // are disabled with the sign-in hint (definitively signed out, not mid-restore, so
  // a returning user never sees a "Sign in" flash).
  const signedIn = authStatus !== 'signedOut'
  const statusReady = signedIn && ascentsStatus === 'loaded'
  const signedOut = !isRestoring && authStatus === 'signedOut'
  // Board-scoped self sends/logs from the local logbook — the single source shared by the row
  // green-check, the session sends pill's self chip, and the session Sent filter (via
  // withSelfSends below), so those surfaces can't drift and self's fresh send is instant.
  const { sentIds, loggedIds } = useBoardSelfSends(board)

  // ── Collaboration session (board-scoped) ─────────────────────────────────────
  // A session targets one board; only apply it on its own board's catalog. When a session
  // for a different board is active, this passes null so the projection clears here. This
  // read feeds the list PREDICATE (FilterContext.session below); the Filters-sheet UI rows
  // read the same stores directly via useSessionFilterRows (no prop drilling).
  const { activeSession, memberStatus, selfId } = useSessions()
  const sessionForBoard =
    activeSession && activeSession.boardLayoutId === board.layoutId ? activeSession : null
  const memberAsc = useMemberAscents(sessionForBoard?.id ?? null)
  // Realtime for the session's channel is subscribed app-wide in AppLayout (keyed on the active
  // session id), so a co-member's send arrives here as a debounced refreshMemberAscents() and
  // join/leave toasts fire on any screen. This board-scoped projection stays the read source.
  // Per-row "who sent it" sends pill (crew, self included). Reads the same session + projection
  // stores directly (no prop drilling), mirroring the useSessionFilterRows pattern; undefined
  // when no session targets this board.
  const memberSenders = useMemberSenders(board)

  // Which problems are already in the session's active queue — drives the in-queue marker on the
  // catalog rows (mirrors the sentIds Set). Null session → empty set (the marker never shows off
  // a session, matching where swipe-to-queue is offered).
  const { activeItems: queueActiveItems } = useSessionQueue(sessionForBoard?.id ?? null)
  const queuedIds = useMemo(
    () => new Set(queueActiveItems.map((i) => i.sourceCatalogId)),
    [queueActiveItems],
  )

  const filters = useMemo(() => searchToFilters(search), [search])

  // Persist filter changes to the URL (source of truth) and write them through to the
  // cold-launch seed. filtersToSearch omits angle/problem, so spreading preserves them.
  // Takes only the changed fields and merges them into `prev`, the router's newest search:
  // `filters` lags a tap by a moment, so merging into it would undo a tap made just before.
  const setFilters = useCallback(
    (patch: Partial<FilterState>) => {
      void navigate({
        search: (prev) => {
          const next = { ...searchToFilters(prev), ...patch }
          saveSeed(board.layoutId, angle, next)
          return { ...prev, ...filtersToSearch(next) }
        },
        replace: true,
      })
    },
    [board.layoutId, angle, navigate],
  )

  // ── Saved-list filter (board-scoped) ─────────────────────────────────────────
  // Warm the lists store on mount: nothing else on the catalog surface calls loadLists
  // (AddToListSheet does it on open), so without this a valid ?list= deep-link would resolve
  // against an empty store. Cached-first: instant from IndexedDB when warm, one pull when cold.
  useEffect(() => {
    if (signedIn) void loadLists()
  }, [signedIn])

  const { status: listsStatus, lists: savedLists } = useSavedLists()
  const listsLoaded = listsStatus === 'loaded'
  // This board's lists (a list binds one board), mirroring AddToListSheet's scoping.
  const boardLists = useMemo(
    () => savedLists.filter((l) => l.boardLayoutId === board.layoutId),
    [savedLists, board.layoutId],
  )
  const boardListIds = useMemo(() => new Set(boardLists.map((l) => l.id)), [boardLists])
  // Prune the URL's list ids to the board's live lists — but ONLY once lists have loaded, so a
  // valid ?list= deep-link isn't stripped against a still-empty store on a cold launch (R5/TD4).
  // While idle/loading the raw filter is kept verbatim and the facet is a no-op via
  // listMembersReady (below), so nothing is dropped and the grid isn't blanked mid-load.
  const listFilter = useMemo(
    () => (listsLoaded ? filters.listFilter.filter((id) => boardListIds.has(id)) : filters.listFilter),
    [listsLoaded, filters.listFilter, boardListIds],
  )
  // Self-heal the URL when a loaded prune actually dropped an id (deleted / foreign-board /
  // signed-out). Pruning only ever removes ids, so a length delta is a sound "changed" signal.
  useEffect(() => {
    if (listsLoaded && listFilter.length !== filters.listFilter.length) {
      setFilters({ listFilter })
    }
  }, [listsLoaded, listFilter, filters, setFilters])
  const { ids: listMemberIds, ready: memberIdsReady } = useListMemberIds(listFilter)
  // The list predicate only applies once the lists store is loaded AND the membership read
  // has resolved. Gating on `listsLoaded` is load-bearing: `memberIdsReady` alone flips true
  // as soon as an IndexedDB read resolves — even against an empty/cleared cache (signed out,
  // or before the cold pull) — which would blank the grid for a selected-but-unresolved list.
  // Until both hold, the facet fails OPEN (shows everything) rather than to zero.
  const listMembersReady = listsLoaded && memberIdsReady
  // Filter on the PRUNED ids, not the raw URL value: a fully-pruned set (every id stale/foreign)
  // is a no-op immediately, so an unresolvable ?list= deep-link never flashes an empty grid in
  // the render before the self-heal effect rewrites the URL.
  const effectiveFilters = useMemo<FilterState>(() => ({ ...filters, listFilter }), [filters, listFilter])

  // The slab's actual grade span (ordinal) for the grade buttons, floored at 6A+ (issue #96) —
  // stray sub-6A+ catalog grades must not become the lowest button. (The Method
  // filter uses a fixed label list, not slab-derived — see FilterControls / METHOD_LABELS.)
  const gradeSpan = useMemo<[number, number]>(() => {
    const idx = problems.map((p) => gradeIndex(p.grade)).filter((i) => i < FONT_GRADES.length)
    if (idx.length === 0) return [GRADE_FILTER_FLOOR, FONT_GRADES.length - 1]
    return [
      Math.max(Math.min(...idx), GRADE_FILTER_FLOOR),
      Math.max(Math.max(...idx), GRADE_FILTER_FLOOR),
    ]
  }, [problems])

  // Installed-hold-set climbable check. The raw string is read in render (boardStore
  // re-renders this component when it changes) and is a memo dep, so toggling installed
  // sets re-derives the filter without relying on a coincidental re-render.
  const activeHoldSetsRaw = getActiveHoldSetsRaw(board.layoutId)
  const context = useMemo<FilterContext>(() => {
    const { membership, active } = holdSetContext(board.membershipResource, activeHoldSetsRaw)
    return {
      favoriteIds,
      listMemberIds,
      listMembersReady,
      isClimbable: (holds) => isClimbable(membership, holds, active),
      sentIds,
      loggedIds,
      statusReady,
      // In a session the per-member clause replaces the single-user one (self = row #1);
      // gated on the projection's atomic readiness so the list is never blanked mid-load.
      session: sessionForBoard
        ? {
            ready: memberAsc.ready,
            members: memberAsc.members,
            memberStatus,
            // Self's row reads from the local logbook (instant, authoritative); other members
            // stay projection-sourced. Presence is projection-driven — self is overridden only
            // when already in the member set.
            sets: withSelfSends(memberAsc.bySets, selfId, sentIds, loggedIds),
          }
        : undefined,
    }
  }, [
    board,
    favoriteIds,
    listMemberIds,
    listMembersReady,
    activeHoldSetsRaw,
    sentIds,
    loggedIds,
    statusReady,
    sessionForBoard,
    memberStatus,
    selfId,
    memberAsc.ready,
    memberAsc.members,
    memberAsc.bySets,
  ])

  // ── New benchmarks: events store + banner + ?newSince deep-link view ──────────
  // Best-effort fetch when the slab mounts / changes; the store degrades to zero-unseen on
  // failure (the boards drawer stays offline-usable). We do NOT block the render on this.
  useEffect(() => {
    void refreshBenchmarkNews([{ layoutId: board.layoutId, angle }])
  }, [board.layoutId, angle])

  const newsVersion = useBenchmarkNewsVersion()

  // Which unseen events on this slab are climbable given the installed hold sets. The banner
  // count comes from here (R1); a slab where all unseen events land on uninstalled hold sets
  // shows no banner and silently advances the watermark below (R3 no-dead-end). Benchmarks
  // only, like the view it opens: one that has lost its status since is not announced.
  const climbableUnseenIds = useMemo(() => {
    void newsVersion  // subscribe on cache mutations without pulling the map into deps
    if (loading) return []  // don't decide climbability against a partial slab
    const byId = new Map(problems.map((p) => [p.source_catalog_id, p]))
    return filterNewsIds(board.layoutId, angle, (id) => {
      const p = byId.get(id)
      return p ? p.is_benchmark && context.isClimbable(p.holds) : false
    })
  }, [newsVersion, problems, loading, board.layoutId, angle, context])

  // The news can be newer than the problems on screen: the boards drawer fetches it again over
  // an open catalog. When an unseen event's problem is missing here or not a benchmark, pull
  // the slab's changes once per arrival of news, so only a copy synced after the news decides.
  const hasStaleUnseen = useMemo(() => {
    void newsVersion
    if (loading) return false
    const benchmarks = new Set(problems.filter((p) => p.is_benchmark).map((p) => p.source_catalog_id))
    return filterNewsIds(board.layoutId, angle, (id) => !benchmarks.has(id)).length > 0
  }, [newsVersion, problems, loading, board.layoutId, angle])
  const newsKey = `${board.layoutId}:${angle}:${newsVersion}`
  const [syncedNewsKey, setSyncedNewsKey] = useState<string | null>(null)
  const awaitingSync = hasStaleUnseen && syncedNewsKey !== newsKey
  useEffect(() => {
    if (!awaitingSync) return
    let cancelled = false
    refresh()
      .then((synced) => {
        if (synced && !cancelled) setSyncedNewsKey(newsKey)
      })
      .catch(() => {
        /* best-effort: the news stays unseen until the next fetch of it */
      })
    return () => {
      cancelled = true
    }
  }, [awaitingSync, newsKey, refresh])

  // R3 no-dead-end: when the slab has unseen events but ALL are hold-set-filtered, silently
  // advance the watermark so the banner never dead-ends AND the Boards-page dot clears. Only
  // runs when the slab is loaded (so a mid-load partial doesn't spuriously advance) and there
  // was at least one raw unseen event to begin with. Not after a failed sync, nor before the
  // one above: the copy may be from before the promotion, and the news would be lost.
  const rawUnseenCount = useMemo(() => {
    void newsVersion
    return filterNewsIds(board.layoutId, angle, () => true).length
  }, [newsVersion, board.layoutId, angle])
  useEffect(() => {
    if (!loading && !degraded && !awaitingSync && rawUnseenCount > 0 && climbableUnseenIds.length === 0) {
      markSeen(board.layoutId, angle)
    }
  }, [loading, degraded, awaitingSync, rawUnseenCount, climbableUnseenIds.length, board.layoutId, angle])

  // Deep link: `?newSince=<iso>` renders only the events promoted after that timestamp on this
  // slab. Independent of the watermark — a shared URL resolves the same set for anyone.
  const newSince = search.newSince
  // The view Home opens: only what the climber has not sent.
  const newUnsent = newSince !== '' && search.newUnsent === 1
  // Home has just listed these benchmarks, so its view starts from the ones it holds and
  // keeps them if the server cannot be reached. Null when it holds none (a shared link).
  const heldByHome = useCallback(() => {
    if (!newUnsent) return null
    const from = Date.parse(newSince)
    const held = recentBenchmarks(board.layoutId, angle).filter((e) => Date.parse(e.createdAt) > from)
    return held.length > 0 ? { kind: 'ready' as const, ids: new Set(held.map((e) => e.sourceCatalogId)) } : null
  }, [newUnsent, newSince, board.layoutId, angle])
  const [newSinceState, setNewSinceState] = useState<
    { kind: 'idle' } | { kind: 'loading' } | { kind: 'ready'; ids: Set<string> } | { kind: 'error' }
    // Seed with 'loading' when the URL already carries ?newSince on mount — otherwise the
    // first render hits the strip's else branch and briefly shows "Showing new benchmarks"
    // before the fetch effect flips state to 'loading'.
  >(() => (newSince ? (heldByHome() ?? { kind: 'loading' }) : { kind: 'idle' }))
  // The problems a repair was run for, on this view, slab and try: one run each.
  const repaired = useRef<{ key: string; ids: Set<string> }>({ key: '', ids: new Set() })
  const [repairFailed, setRepairFailed] = useState(false)
  useEffect(() => {
    if (!newSince) {
      setNewSinceState({ kind: 'idle' })
      repaired.current = { key: '', ids: new Set() }
      return
    }
    let cancelled = false
    const held = heldByHome()
    setNewSinceState(held ?? { kind: 'loading' })
    void fetchEventIdsSince(board.layoutId, angle, newSince).then((res) => {
      if (cancelled) return
      if (res.error) setNewSinceState(held ?? { kind: 'error' })
      else setNewSinceState({ kind: 'ready', ids: new Set(res.ids) })
    })
    return () => {
      cancelled = true
    }
  }, [newSince, board.layoutId, angle, heldByHome])

  // The slab this screen shows; null once it is closed.
  const openSlab = useRef<string | null>(null)
  useEffect(() => {
    openSlab.current = `${board.layoutId}:${angle}`
    return () => {
      openSlab.current = null
    }
  }, [board.layoutId, angle])
  // When the slab lacks some of the events' problems, or holds them from before they became
  // benchmarks, bring them, once each per view and slab. A delta sync does it for one that is newer
  // than the slab, and goes on with a first download that was cut short. Only for one that is
  // still absent after that, although the server has it (a cache can lose rows that no delta
  // returns to), is the whole slab pulled again.
  // Tried again, as on Home, when the connection returns or the app comes back to the front.
  const [repairTries, setRepairTries] = useState(0)
  const repairOwed = newSince !== '' && (degraded || repairFailed)
  useEffect(() => {
    if (!repairOwed) return
    const retry = () => {
      if (document.visibilityState === 'visible') setRepairTries((n) => n + 1)
    }
    document.addEventListener('visibilitychange', retry)
    window.addEventListener('online', retry)
    return () => {
      document.removeEventListener('visibilitychange', retry)
      window.removeEventListener('online', retry)
    }
  }, [repairOwed])
  const repairKey = `${newSince}:${board.layoutId}:${angle}:${repairTries}`
  useEffect(() => {
    if (newSinceState.kind !== 'ready' || loading) return
    const benchmarks = new Set(problems.filter((p) => p.is_benchmark).map((p) => p.source_catalog_id))
    if (repaired.current.key !== repairKey) repaired.current = { key: repairKey, ids: new Set() }
    const { ids: done } = repaired.current
    const lacking = [...newSinceState.ids].filter((id) => !benchmarks.has(id) && !done.has(id))
    if (lacking.length === 0) return
    for (const id of lacking) done.add(id)
    setRepairFailed(false)
    const failed = () => setRepairFailed(true)
    const slab = openSlab.current
    void trackPull(async () => {
      const synced = await refresh()
      if (!synced) return synced
      const held = await getCatalogProblemsByIds(lacking)
      const absent = lacking.filter((id) => !held.has(id))
      if (absent.length === 0) return synced
      const live = await pullCatalogProblems(absent)
      if (!live) failed()
      // Closed, or on another slab, by now: nobody is waiting for it here.
      if (openSlab.current !== slab) return null
      return live && live.size > 0 ? resyncSlab() : synced
    }).catch(failed)
  }, [newSinceState, problems, loading, repairKey, trackPull, refresh, resyncSlab])

  // The deep-link view narrows the displayed list to only the `?newSince` id set. Other
  // filters are left ALONE for the transform (the "view" tap resets them to defaults via the
  // URL, but a user tweak inside the view still works).
  const newSinceReadyIds =
    newSinceState.kind === 'ready' && newSince !== '' ? newSinceState.ids : null

  // Row-level "new benchmark" set. When `?newSince` is active it's the resolved id set from
  // that fetch (so the deep-link view highlights exactly the promoted problems). Otherwise
  // it's the current unseen ids from the events store — the dot on the row matches the
  // banner's climbable-count set. Falls back to an empty set on error / offline.
  const newBenchmarkIds = useMemo(() => {
    if (newSinceReadyIds) return newSinceReadyIds
    // Include ALL unseen ids, not only the climbable ones — a user browsing beyond the
    // installed-hold-set filter (e.g. with "show all" or after tweaking sets) still sees the
    // cue on any row that IS new. `void newsVersion` re-subscribes to store mutations.
    void newsVersion
    return new Set(filterNewsIds(board.layoutId, angle, () => true))
  }, [newSinceReadyIds, newsVersion, board.layoutId, angle])
  // In the view Home opens, the open problem stays until it is closed or paged away from, so
  // logging its send does not pull it out from under the climber.
  const openInNewView = newUnsent ? search.problem : ''
  const hiddenSentIds = useMemo(() => {
    if (!newUnsent) return null
    const hidden = new Set(sentIds)
    hidden.delete(openInNewView)
    return hidden
  }, [newUnsent, sentIds, openInNewView])
  // Until the logbook has answered, that view lists nothing, as on Home: a sent one would show
  // and then go.
  const awaitingSends =
    newUnsent && !sendsKnown({ status: authStatus, isRestoring }, { status: ascentsStatus, failed: ascentsFailed })
  // What the ?newSince view can hold, before the other filters. One that has lost its
  // benchmark status since is no new benchmark.
  const inNewView = useCallback(
    (p: CatalogProblem) =>
      !newSinceReadyIds ||
      (!awaitingSends &&
        newSinceReadyIds.has(p.source_catalog_id) &&
        p.is_benchmark &&
        !hiddenSentIds?.has(p.source_catalog_id)),
    [newSinceReadyIds, awaitingSends, hiddenSentIds],
  )
  const transform = useMemo(
    () => (list: CatalogProblem[]) => {
      const filtered = applyFilters(list, effectiveFilters, context)
      return newSinceReadyIds ? filtered.filter(inNewView) : filtered
    },
    [effectiveFilters, context, newSinceReadyIds, inNewView],
  )
  const displayed = useMemo(() => transform(problems), [transform, problems])
  // Why the ?newSince view is empty, when it is: "none left" may only be said when that is so.
  const newViewEmpty = useMemo((): NewViewEmpty | null => {
    if (!newSinceReadyIds || displayed.length > 0) return null
    if (loading || pulls > 0 || awaitingSends) return 'loading'
    const benchmarks = new Set(problems.filter((p) => p.is_benchmark).map((p) => p.source_catalog_id))
    if ((degraded || repairFailed) && [...newSinceReadyIds].some((id) => !benchmarks.has(id))) return 'unreachable'
    const inView = problems.filter(inNewView)
    if (inView.length === 0) return 'none'
    return inView.some((p) => context.isClimbable(p.holds)) ? 'filtered' : 'holdSets'
  }, [newSinceReadyIds, displayed.length, loading, pulls, awaitingSends, degraded, repairFailed, problems, inNewView, context])

  // The setter picker's rows: every setter on the slab (within a ?newSince view, on those
  // problems) with the count of theirs that pass every OTHER filter. A lazily-evaluated thunk,
  // cached per (slab, filters, context): the extra slab pass and the sort of up to ~7k setters
  // run only while a setter sheet is actually open, never for a filter change nobody is looking
  // at. Keyed off the same inputs as `transform`, so a count can never lag the list.
  const getSetterOptions = useMemo(() => {
    let cache: SetterOption[] | null = null
    return () => {
      if (!cache) {
        const scope = newSinceReadyIds ? problems.filter(inNewView) : problems
        cache = setterOptions(scope, effectiveFilters, context)
      }
      return cache
    }
  }, [problems, effectiveFilters, context, newSinceReadyIds, inNewView])

  // Banner action: capture the current watermark (defines the URL's slab-scoped view), reset
  // other filters, then advance the watermark so the banner + dot clear in the same frame.
  const openNewBenchmarks = useCallback(() => {
    const view = newBenchmarksSearch(board.layoutId, angle)
    void navigate({ search: (prev) => ({ ...prev, ...view }), replace: true })
    markSeen(board.layoutId, angle)
  }, [board.layoutId, angle, navigate])

  const dismissNewBenchmarks = useCallback(() => {
    markSeen(board.layoutId, angle)
  }, [board.layoutId, angle])

  const clearNewSince = useCallback(() => {
    // "Show all" from the ?newSince view means the user has seen everything the deep link
    // resolved — advance the watermark alongside clearing the URL, so the banner and dot
    // don't re-appear on the next catalog mount (matches the semantics of the View button
    // that opened this deep-link view in the first place).
    markSeen(board.layoutId, angle)
    void navigate({ search: (prev) => ({ ...prev, newSince: '', newUnsent: 0 }), replace: true })
  }, [board.layoutId, angle, navigate])

  // Ring the actively-filtered holds on thumbnails + the detail board (iOS parity).
  const highlightHolds = useMemo(() => new Set(filters.holdsFilter), [filters.holdsFilter])

  // ── Problem drawer, driven by ?problem (shared useProblemDrawer hook) ───────
  // The open problem's id lives in ?problem (deep-linkable); the hook owns the
  // push/close/history protocol. The pager *domain* it snapshots is a recents snapshot
  // when opened from the recents sheet (so paging stays within recents, filter-
  // independent — iOS parity), else null → the filtered `displayed` list.
  const openId = search.problem
  const { pagerStack, openProblem: openDrawer, showProblem, pageOver, closeDrawer } = useProblemDrawer({
    openId,
    pushProblem: (id) => void navigate({ search: (prev) => ({ ...prev, problem: id }) }),
    replaceProblem: (id) =>
      void navigate({ search: (prev) => ({ ...prev, problem: id }), replace: true }),
    clearProblem: () => void navigate({ search: (prev) => ({ ...prev, problem: '' }), replace: true }),
  })
  const pagerList = pagerStack ?? displayed
  // Resolve against the active pager domain, falling back to the full slab so a
  // deep-linked problem the filters exclude still opens (standalone, prev/next off).
  const current = openId
    ? (pagerList.find((p) => p.source_catalog_id === openId) ??
      problems.find((p) => p.source_catalog_id === openId))
    : undefined
  // A deep link can request a problem before its slab has synced (cold cache / first
  // open). Keep the drawer open showing a spinner rather than nothing until the slab
  // resolves; if it loads and the id still isn't there, the drawer closes.
  const problemPending =
    Boolean(openId) && !current && (loading || (pulls > 0 && Boolean(newSinceReadyIds?.has(openId))))
  const drawerOpen = current !== undefined || problemPending

  // Pull-to-refresh: a downward drag at the top of the list forces a full slab re-pull
  // (resets the sync cursor), repairing a stale/incomplete cache — e.g. a slab cached
  // before a catalog re-import. Disabled while the problem drawer is open so it can't
  // fire under the overlay. The anchor lives at the top of the scroll content.
  const pullAnchorRef = useRef<HTMLDivElement>(null)
  const pull = usePullToRefresh(
    pullAnchorRef,
    async () => {
      const synced = await trackPull(resyncSlab)
      if (synced === null) return // a later full pull reports for itself
      // Top-center: the gesture originates at the top of the list, so the confirmation
      // reads there rather than at the app-default bottom (per-toast position override).
      toast(synced ? 'Catalog synced' : 'Offline — showing cached catalog', {
        position: 'top-center',
      })
    },
    !drawerOpen,
  )

  // List taps: page over the filtered list (no snapshot). Recent taps: page over the
  // recents snapshot RecentsSheet hands over.
  const openProblem = (problem: CatalogProblem) => openDrawer(problem.source_catalog_id)
  const openRecent = (stack: CatalogProblem[], index: number) =>
    openDrawer(stack[index].source_catalog_id, stack)

  // The last-opened bar renders into the shell's slot above the nav (a real grid row),
  // so it needs no sticky offset and never overlaps the list or the FAB column.
  const bottomSlot = useBottomSlot()
  // The sticky header's filter-pill row. Portaled up so it lives in the frosted header
  // (inheriting the blur/scroll-shadow) while reading `filters` and writing through the
  // one seed-writing `setFilters`. `inSession` mirrors the list predicate's session
  // branch; `statusReady` gates status pills exactly like activeFilterCount.
  const headerFilterSlot = useHeaderFilterSlot()
  // The sticky header's session slot. With a session live for THIS board the SessionBar
  // portals into it (issue #98) so the crew bar stays visible as the list scrolls; the
  // start/resume affordances stay an in-flow row (no reason to pin them). Falls back to
  // in-flow when the slot hasn't mounted.
  const headerSessionSlot = useHeaderSessionSlot()

  return (
    <div className="flex flex-1 flex-col">
      {headerFilterSlot &&
        createPortal(
          <FilterPillBar
            filters={filters}
            onChange={setFilters}
            inSession={sessionForBoard !== null}
            statusReady={statusReady}
            signedOut={signedOut}
            boardLists={boardLists}
            getSetterOptions={getSetterOptions}
            layoutId={board.layoutId}
            gradeSpan={gradeSpan}
            board={board}
          />,
          headerFilterSlot,
        )}
      {/* Pull-to-refresh indicator: a zero-height strip at the top of the scroll content
          that grows as the user drags down (see usePullToRefresh). Snaps back with a
          transition on release; held open with a spinner while the resync runs. */}
      <div
        ref={pullAnchorRef}
        aria-hidden={pull.distance === 0}
        className="flex items-end justify-center overflow-hidden"
        style={{ height: pull.distance, transition: pull.pulling ? undefined : 'height 200ms ease-out' }}
      >
        <div className="flex items-center gap-2 pb-2 text-xs text-muted-foreground">
          <Loader2
            className={cn('size-4', pull.refreshing && 'animate-spin')}
            style={pull.refreshing ? undefined : { transform: `rotate(${Math.round(pull.distance * 4)}deg)` }}
          />
          <span>{pull.refreshing ? 'Syncing…' : pull.armed ? 'Release to sync' : 'Pull to sync'}</span>
        </div>
      </div>
      {!added && <UnaddedBoardBanner name={board.name} onAdd={() => addBoard(board.layoutId)} />}
      {/* Opening from the queue pages over the queue's order (the stack SessionBar/QueueDrawer
          hands up becomes the pager domain). The always-on queue strip is independent of this.
          Active session for this board → portal the bar into the sticky header (issue #98);
          otherwise it renders in flow right here. */}
      {sessionForBoard && headerSessionSlot ? (
        createPortal(<SessionBar board={board} onOpenProblem={openDrawer} />, headerSessionSlot)
      ) : (
        <SessionBar board={board} onOpenProblem={openDrawer} />
      )}
      {/* New-benchmarks surface sits BELOW SessionBar so an active session's crew controls
          stay the primary at-a-glance surface on the catalog. Dev-picker below swaps the
          visual design between variants — production ships whichever `useBannerVariant`
          resolves to (localStorage default). */}
      {added && !newSince && climbableUnseenIds.length > 0 && (
        <NewBenchmarksBanner
          count={climbableUnseenIds.length}
          onView={openNewBenchmarks}
          onDismiss={dismissNewBenchmarks}
        />
      )}
      {newSince && (
        <NewSinceStrip
          state={newSinceState}
          empty={newViewEmpty}
          unsentOnly={newUnsent}
          onShowAll={clearNewSince}
        />
      )}
      <CatalogList
        board={board}
        angle={angle}
        problems={awaitingSends ? NO_PROBLEMS : problems}
        loading={loading || awaitingSends}
        degraded={degraded}
        favoriteIds={favoriteIds}
        sentIds={sentIds}
        queuedIds={queuedIds}
        newBenchmarkIds={newBenchmarkIds}
        senders={memberSenders?.senders}
        sendersDimmed={memberSenders?.state === 'paused'}
        transform={transform}
        searchActive={filters.search.trim().length > 0}
        highlightHolds={highlightHolds}
        onSelect={openProblem}
      />
      {/* Bottom safe-area for the floating FABs: the FAB rail reserves no scroll space
          (it's a zero-height sticky rail), so without this the last rows would sit under
          the FABs at full scroll and their far-right corner wouldn't be tappable. A modest
          buffer — not the full FAB-stack height, which would re-introduce a large trailing
          gap — so the last row's content clears the lower FAB. */}
      <div aria-hidden className="h-24 shrink-0" />
      {/* Shared FAB column: recents on top, filter below (mirrors iOS's VStack).
          A zero-height sticky rail (mt-auto pins it to the bottom of the scroll region,
          sticky keeps it there as a long list scrolls) with the FABs absolutely anchored
          to it and stacking upward — so the FABs float over the list without reserving
          any trailing scroll space. pointer-events fall through except on the FABs. */}
      <div className="pointer-events-none sticky bottom-4 z-30 mt-auto h-0">
        <div className="absolute bottom-0 right-0 flex flex-col items-end gap-3">
          <RecentsSheet board={board} angle={angle} problems={problems} favoriteIds={favoriteIds} sentIds={sentIds} onSelect={openRecent} />
          <FilterSheet
            state={filters}
            onChange={setFilters}
            board={board}
            gradeSpan={gradeSpan}
            statusReady={statusReady}
            signedOut={signedOut}
            boardLists={boardLists}
            getSetterOptions={getSetterOptions}
          />
        </div>
      </div>

      {/* Last-opened bar: portaled into the shell's slot so it sits as a real row above
          the nav. Renders nothing until a problem has been opened this session. */}
      {bottomSlot &&
        createPortal(
          <LastOpenedBar
            board={board}
            angle={angle}
            problems={problems}
            sentIds={sentIds}
            highlightHolds={highlightHolds}
            onOpen={openDrawer}
            onDismiss={() => dismissLastOpened(board.layoutId, angle)}
          />,
          bottomSlot,
        )}

      <Drawer open={drawerOpen} onOpenChange={(open) => !open && closeDrawer()} showSwipeHandle>
        <DrawerContent>
          <DrawerTitle className="sr-only">Problem details</DrawerTitle>
          {/* ProblemDetail owns its own scroll container (it measures the details to size the
              sheet so Beta sits below the fold — see there). The pending placeholder keeps a
              simple padded box. */}
          {current ? (
            <ProblemDetail
              problem={current}
              displayed={pagerList}
              board={board}
              angle={angle}
              favoriteIds={favoriteIds}
              sentIds={sentIds}
              highlightHolds={highlightHolds}
              onNavigate={showProblem}
              onPageOverQueue={pageOver}
            />
          ) : problemPending ? (
            <div
              className="flex min-h-[40vh] flex-col items-center justify-center gap-3 px-4 py-10 text-muted-foreground"
              data-testid="problem-pending"
            >
              <Loader2 className="size-6 animate-spin" />
              <p className="text-sm">Loading problem…</p>
            </div>
          ) : null}
        </DrawerContent>
      </Drawer>
    </div>
  )
}

/** What the list gets while it waits, so that it shows its loading rows. */
const NO_PROBLEMS: CatalogProblem[] = []

function UnaddedBoardBanner({ name, onAdd }: { name: string; onAdd: () => void }) {
  return (
    <div className="flex items-center justify-between gap-3 border-b border-border bg-muted px-3 py-2 text-sm">
      <span className="min-w-0 truncate text-muted-foreground">
        Previewing <span className="font-medium text-foreground">{name}</span>
      </span>
      <Button size="sm" onClick={onAdd}>
        Add this board
      </Button>
    </div>
  )
}


// The `?newSince=<iso>` strip. Renders four states:
//   • loading       → "Loading new benchmarks…" (while the events query is in flight, or the
//     slab they are looked up in is still loading)
//   • error         → "Couldn't load new benchmarks — show all" (network/config problem)
//   • ready, nothing visible → why, per `NewViewEmpty` (KTD1 empty states)
//   • ready, non-empty → "Showing new benchmarks — show all" (the standard active state)
type NewViewEmpty =
  /** The catalog is still being read or synced, so it may only be early. */
  | 'loading'
  /** Some of them are not on this device, or from before they became benchmarks, and the
   *  catalog could not be synced. */
  | 'unreachable'
  /** There are some, all on hold sets that are not on the wall. */
  | 'holdSets'
  /** There are some, all hidden by the other filters. */
  | 'filtered'
  /** All sent (in the view Home opens), retired or no longer benchmarks. */
  | 'none'

function NewSinceStrip({
  state,
  empty,
  unsentOnly,
  onShowAll,
}: {
  state: { kind: 'idle' } | { kind: 'loading' } | { kind: 'ready'; ids: Set<string> } | { kind: 'error' }
  /** Why the view shows nothing, or null when it shows something. */
  empty: NewViewEmpty | null
  /** The view leaves out sent problems. */
  unsentOnly: boolean
  onShowAll: () => void
}) {
  let text: string
  if (state.kind === 'ready' && state.ids.size === 0) text = 'Nothing new here anymore'
  else if (state.kind === 'loading' || empty === 'loading') text = 'Loading new benchmarks…'
  else if (state.kind === 'error' || empty === 'unreachable') text = "Couldn't load new benchmarks"
  else if (empty === 'holdSets') text = "These new benchmarks use hold sets you don't have"
  else if (empty === 'filtered') text = 'No new benchmarks match your filters'
  else if (empty === 'none') text = unsentOnly ? 'No new benchmarks left to send' : 'Nothing new here anymore'
  else text = 'Showing new benchmarks'

  return (
    <div
      role="status"
      data-testid="new-since-strip"
      className="flex items-center justify-between gap-3 border-b border-border bg-muted/60 px-3 py-2 text-sm"
    >
      <span className="min-w-0 truncate text-muted-foreground">{text}</span>
      <Button size="sm" variant="outline" onClick={onShowAll}>
        Show all
      </Button>
    </div>
  )
}
