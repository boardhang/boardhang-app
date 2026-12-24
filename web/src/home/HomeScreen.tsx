// The Home tab, at `/`: where the app opens once a board is added. Top to bottom:
//
// • the active board's card — its picture, angle and hold sets; the whole card opens the
//   catalog, and while the board has unseen new benchmarks an amber chip takes the place
//   of its "Browse problems" line;
// • sessions to resume, each with its members' avatars (the boards drawer lists the same
//   sessions, without avatars);
// • the "Join a session" row, for a session a friend started (hidden while one is active);
// • the import by login (`HomeImport`): a banner for the people it is open to who have not
//   used it, then the status of their request and how it ended;
// • the newest day of the user's logbook on this board, in the Logbook's own rows with a
//   "View more" link under them, or, with nothing logged on it, the Logbook tab's empty
//   state (`NoAscents`). While the import above has something to show, that appears only to
//   say that there are climbs at the board's other angle.
//
// Signed out, a skeleton "Last session" takes that place and asks them to sign in.
//
// Resume session hides when there is nothing to resume, and while a session is active
// (except while a tap on one of its rows is being checked). With no board added the
// route redirects to the first-run page at /boards, and Home follows there if the last
// board goes while it is showing.

import { useEffect, useMemo, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { ChevronRight, Sparkles } from 'lucide-react'
import { getActiveHoldSetsRaw, getAngle, getOtherAngle, useBoardStore } from '../board/boardStore'
import { boardByLayoutId, type CatalogBoardDef } from '../board/boards'
import { filterableSetIds, holdSetContext } from '../board/holdSetMembership'
import { BoardPicture } from '../boards/BoardPicture'
import { setupSummary } from '../boards/boardDisplay'
import {
  markSeen,
  refreshBenchmarkNews,
  unseenCount,
  useBenchmarkNewsVersion,
} from '../catalog/benchmarkNewsStore'
import { catalogNavTarget, newBenchmarksSearch } from '../catalog/catalogNav'
import { getCatalogProblemsByIds, type CatalogProblem } from '../catalog/catalogSync'
import { SignInDialog } from '../auth/SignInDialog'
import { useAuth } from '../auth/AuthProvider'
import { AscentRow } from '../logbook/AscentRow'
import { useEnsureAscentsLoaded, type Ascent } from '../logbook/ascents'
import { NoAscents } from '../logbook/EmptyState'
import { useAngleAscents } from '../logbook/problemAngles'
import { priorHistoryIds } from '../logbook/problemHistory'
import { sessions as daySessions } from '../logbook/sessions'
import { JoinSessionRow } from '../sessions/JoinSessionRow'
import { MemberAvatar } from '../sessions/MemberAvatar'
import { useSessionRosters } from '../sessions/sessionRosters'
import { useSessions } from '../sessions/sessionsStore'
import { memberInitials, type Session } from '../sessions/sessionsTypes'
import { useResumableSessions } from '../sessions/useResumableSessions'
import { AvatarGroup, AvatarGroupCount } from '@/components/ui/avatar'
import { Button } from '@/components/ui/button'
import { Skeleton } from '@/components/ui/skeleton'
import { HomeImport } from './HomeImport'
import { lastSessionDay } from './lastSessionDay'
import { resumeRowText } from './resumeRowText'
import { useHomeImport } from './useHomeImport'

const NO_SESSIONS: Session[] = []

/** The board picture's height on the card, the same for every board (a Mini's is wider). */
const CARD_PICTURE_HEIGHT = 84

const sectionTitle = 'text-xs font-semibold uppercase tracking-wide text-muted-foreground'

/** Climbs shown under "Last session". */
const LAST_SESSION_ROWS = 3

export function HomeScreen() {
  const navigate = useNavigate()
  const { addedBoards, activeBoard } = useBoardStore()
  const noBoards = addedBoards.length === 0
  // Joining is for when no session is active. Signed out it still shows: the join route
  // owns sign-in.
  const { activeSession } = useSessions()
  const homeImport = useHomeImport()
  // The route sends a visit with no boards to the first-run page, but the last board can
  // also go while Home is showing (removed in another tab): follow it there.
  useEffect(() => {
    if (noBoards) void navigate({ to: '/boards', replace: true })
  }, [noBoards, navigate])
  // With any board added, the store's active board is always one of them.
  if (noBoards) return null
  const board = activeBoard

  return (
    <div className="flex flex-1 flex-col gap-5 pt-1">
      <BoardCard board={board} />
      <ResumeSessions />
      {!activeSession && <JoinSessionRow />}
      <HomeImport view={homeImport} />
      <LastSessionOrSignIn board={board} importAbove={homeImport.card !== null || homeImport.pending} />
    </div>
  )
}

// ── Last session, or the sign-in ask in its place ──────────────────────────────

function LastSessionOrSignIn({
  board,
  importAbove,
}: {
  board: CatalogBoardDef
  /** An import card is, or may be about to be, above: the empty state would offer the import twice. */
  importAbove: boolean
}) {
  const { status, isRestoring } = useAuth()
  const { status: logbookStatus, ascents } = useEnsureAscentsLoaded()
  const { ascents: boardAscents, otherAngle, ready } = useAngleAscents(ascents, board)
  // Every visit to Home reloads the logbook, which puts it back to "loading": once it has
  // loaded, keep the empty state up through reloads rather than blink it away. Signing out
  // clears the logbook ("idle"), so the next account starts over.
  const [loadedOnce, setLoadedOnce] = useState(logbookStatus === 'loaded')
  if (logbookStatus === 'loaded' && !loadedOnce) setLoadedOnce(true)
  if (logbookStatus === 'idle' && loadedOnce) setLoadedOnce(false)
  // While the session restores we don't know which to show, so show neither.
  if (isRestoring) return null
  if (status === 'signedOut') return <LogbookSignInPrompt />
  // Some climbs' angles are still being looked up: the newest day isn't known yet.
  if (!ready) return null
  if (boardAscents.length > 0) {
    return <LastSession board={board} boardAscents={boardAscents} otherAngle={otherAngle} />
  }
  // Still loading, or it failed: say nothing rather than claim the logbook is empty. After a
  // failed reload the climbs from the last load are still here, so say if they are at the
  // other angle.
  if (!loadedOnce && !(logbookStatus === 'error' && otherAngle.length > 0)) return null
  // Under an import card the empty state goes, unless it says where the climbs are: at the
  // other angle, perhaps the ones that very import added.
  if (importAbove && otherAngle.length === 0) return null
  return (
    <section className="space-y-2">
      <h2 className={sectionTitle}>Last session</h2>
      <NoAscents
        board={board}
        loggedElsewhere={ascents.length > 0}
        otherAngleCount={otherAngle.length}
        offerImport={!importAbove}
        heading="h3"
      />
    </section>
  )
}

// ── The board card ─────────────────────────────────────────────────────────────

function BoardCard({ board }: { board: CatalogBoardDef }) {
  const navigate = useNavigate()
  const angle = getAngle(board)
  const { active, visible, membership } = holdSetContext(
    board.membershipResource,
    getActiveHoldSetsRaw(board.layoutId),
  )

  // Best-effort fetch of this slab's benchmark news; offline it just shows no chip.
  useEffect(() => {
    void refreshBenchmarkNews([{ layoutId: board.layoutId, angle }])
  }, [board.layoutId, angle])
  const newsVersion = useBenchmarkNewsVersion()
  const newCount = useMemo(() => {
    void newsVersion
    return unseenCount(board.layoutId, angle)
  }, [newsVersion, board.layoutId, angle])

  // The chip does what the catalog banner's "View" does: open the new-benchmarks view,
  // then mark them seen (the view's search is built first, from the old watermark).
  const openNew = () => {
    const target = catalogNavTarget(board)
    void navigate({ ...target, search: { ...target.search, ...newBenchmarksSearch(board.layoutId, angle) } })
    markSeen(board.layoutId, angle)
  }

  const details = setupSummary(angle, active.size, filterableSetIds(membership).length)
  const newLabel = newCount === 1 ? '1 new benchmark' : `${newCount} new benchmarks`
  const g = board.geometry

  // The whole card opens the catalog: a full-size button sits under the content, and the
  // chip sits above it so a tap on the chip opens the new benchmarks instead.
  return (
    <section aria-label={board.name} className="relative flex items-center gap-3 rounded-xl border py-3 pr-3.5 pl-3">
      <button
        type="button"
        onClick={() => void navigate(catalogNavTarget(board))}
        aria-label="Browse problems"
        className="absolute inset-0 rounded-xl outline-none focus-visible:ring-3 focus-visible:ring-ring/50"
      />
      <BoardPicture
        board={board}
        visibleHoldSetIds={visible}
        className="pointer-events-none shrink-0"
        style={{ width: Math.round((CARD_PICTURE_HEIGHT * g.width) / g.height) }}
      />
      <div className="pointer-events-none flex min-w-0 flex-1 flex-col items-start">
        <h1 className="w-full truncate text-base font-semibold">{board.name}</h1>
        <p className="text-sm text-muted-foreground">{details}</p>
        {newCount > 0 ? (
          <button
            type="button"
            onClick={openNew}
            aria-label={`View ${newLabel}`}
            className="pointer-events-auto relative z-10 mt-2 inline-flex items-center gap-1.5 rounded-full bg-benchmark/15 py-1 pr-2.5 pl-2 text-sm font-semibold whitespace-nowrap text-amber-800 outline-none focus-visible:ring-3 focus-visible:ring-ring/50 dark:text-amber-300"
          >
            <Sparkles aria-hidden className="size-3.5 text-benchmark" />
            {newLabel}
          </button>
        ) : (
          <span aria-hidden className="mt-1.5 text-sm font-semibold text-primary">
            Browse problems
          </span>
        )}
      </div>
      <ChevronRight aria-hidden className="pointer-events-none size-4.5 shrink-0 text-muted-foreground" />
    </section>
  )
}

// ── Sessions to resume ─────────────────────────────────────────────────────────

function ResumeSessions() {
  const { activeSession, selfId: storeSelfId } = useSessions()
  const { profile } = useAuth()
  // The sessions store learns the user's id only once a session is adopted, so on a cold
  // launch with nothing active fall back to the signed-in profile's id.
  const selfId = storeSelfId ?? profile?.id ?? null
  const { resumable, resumingId, endedNotice, onResume } = useResumableSessions()
  // The section is for when no session is active. While a tap is being checked with the
  // server the store already holds that session, so keep the section until the answer: the
  // row shows "Resuming…", and a session that has ended gives way to the notice.
  const showResume = !activeSession || resumingId !== null
  const rosters = useSessionRosters(showResume ? resumable : NO_SESSIONS)

  if (!showResume) return null
  if (resumable.length === 0) {
    return endedNotice ? (
      <p role="status" className="rounded-xl border bg-muted px-3 py-2.5 text-sm text-muted-foreground">
        That session has ended.
      </p>
    ) : null
  }
  return (
    <section className="space-y-2">
      <h2 className={sectionTitle}>Resume session</h2>
      {resumable.map((s) => (
        <ResumeRow
          key={s.id}
          session={s}
          text={resumeRowText(s, rosters[s.id], selfId, boardByLayoutId(s.boardLayoutId)?.name ?? 'Session')}
          selfId={selfId}
          pending={resumingId === s.id}
          onResume={() => void onResume(s)}
        />
      ))}
    </section>
  )
}

function ResumeRow({
  session,
  text,
  selfId,
  pending,
  onResume,
}: {
  session: Session
  text: ReturnType<typeof resumeRowText>
  selfId: string | null
  pending: boolean
  onResume: () => void
}) {
  return (
    <button
      type="button"
      disabled={pending}
      onClick={onResume}
      aria-label={`Resume ${text.title}`}
      data-session-id={session.id}
      className="flex min-h-14 w-full items-center gap-3 rounded-xl border px-3.5 py-2.5 text-left outline-none focus-visible:ring-3 focus-visible:ring-ring/50 disabled:opacity-60"
    >
      {text.avatars.length > 0 && (
        <AvatarGroup aria-hidden>
          {text.avatars.map((m) => (
            <MemberAvatar
              key={m.userId}
              initials={memberInitials(m)}
              avatarUrl={m.avatarUrl}
              isSelf={m.userId === selfId}
              opaque
            />
          ))}
          {text.extra > 0 && <AvatarGroupCount className="text-[0.6rem]">+{text.extra}</AvatarGroupCount>}
        </AvatarGroup>
      )}
      <span className="min-w-0 flex-1">
        <span className="block truncate text-sm font-medium">{text.title}</span>
        <span className="block truncate text-xs text-muted-foreground">{text.subtitle}</span>
      </span>
      <span className="shrink-0 text-sm font-semibold text-primary">{pending ? 'Resuming…' : 'Resume'}</span>
    </button>
  )
}

// ── The last session in the logbook ────────────────────────────────────────────

function LastSession({
  board,
  boardAscents,
  otherAngle,
}: {
  board: CatalogBoardDef
  boardAscents: Ascent[]
  /** The climbs at the board's other angle. */
  otherAngle: Ascent[]
}) {
  const navigate = useNavigate()
  const last = useMemo(() => daySessions(boardAscents)[0], [boardAscents])
  // Climbs at the other angle, when they are as recent as the day shown: without a word about
  // them, a climb just logged there would look lost.
  const otherLast = useMemo(() => daySessions(otherAngle)[0], [otherAngle])
  // As in the Logbook: a one-try send of a problem logged on an earlier day is a "Session flash".
  const historyIds = useMemo(() => priorHistoryIds(boardAscents), [boardAscents])
  const rows = useMemo(() => last?.ascents.slice(0, LAST_SESSION_ROWS) ?? [], [last])
  const catalogById = useCatalogEntries(rows)
  if (!last) return null

  return (
    <section className="space-y-2">
      <h2 className={sectionTitle}>Last session · {lastSessionDay(last.date)}</h2>
      {/* The Logbook's rows, without the edit pencil and always without the board thumbnail. */}
      <div className="overflow-hidden rounded-xl border *:last:border-b-0">
        {rows.map((a) => {
          const catalog = a.sourceCatalogId ? catalogById.get(a.sourceCatalogId) : undefined
          // The Logbook opens a `?problem` only when it can resolve it from this device's
          // catalog cache, so the rest go to the plain Logbook (an unresolved id would
          // open nothing and linger in the URL).
          const target =
            catalog && a.sourceCatalogId
              ? { to: '/logbook' as const, search: { problem: a.sourceCatalogId } }
              : { to: '/logbook' as const }
          return (
            <AscentRow
              key={a.id}
              ascent={a}
              catalog={catalog}
              board={board}
              hasPriorHistory={historyIds.has(a.id)}
              onSelect={() => void navigate(target)}
            />
          )
        })}
      </div>
      {otherLast && otherLast.dayKey >= last.dayKey && (
        <p className="px-1 text-xs text-muted-foreground">
          {`${otherLast.ascents.length} more at ${getOtherAngle(board)}° · ${lastSessionDay(otherLast.date)}`}
        </p>
      )}
      <div className="flex justify-center">
        <Button variant="link" size="sm" onClick={() => void navigate({ to: '/logbook' })}>
          View more
        </Button>
      </div>
    </section>
  )
}

/** The rows' problems that this device's catalog cache holds, by catalog id: the setter,
 *  benchmark mark and thumbnail a row shows, and whether it can open its problem. Empty
 *  until the cache answers. */
function useCatalogEntries(rows: Ascent[]): Map<string, CatalogProblem> {
  const [entries, setEntries] = useState<Map<string, CatalogProblem>>(() => new Map())
  useEffect(() => {
    const ids = rows.map((a) => a.sourceCatalogId).filter((x): x is string => x !== null)
    if (ids.length === 0) {
      setEntries(new Map())
      return
    }
    let cancelled = false
    getCatalogProblemsByIds(ids)
      .then((m) => {
        if (!cancelled) setEntries(m)
      })
      .catch(() => {
        /* best-effort: rows show the ascent's own data and open the plain Logbook */
      })
    return () => {
      cancelled = true
    }
  }, [rows])
  return entries
}

// ── Signed out: the logbook's place, as a skeleton, with a sign-in ask ─────────

/** Skeleton rows shaped like Last session's: a name (with a send mark on some) over a
 *  tries line, and a grade chip at the right. Widths vary so the rows don't read as a pattern. */
const SKELETON_ROWS = [
  { name: 'w-32', meta: 'w-20', sent: true },
  { name: 'w-24', meta: 'w-12', sent: false },
  { name: 'w-36', meta: 'w-24', sent: true },
]

/** One skeleton row, static (nothing is loading here). Each bar sits in a line box the
 *  height of the real text. */
function SkeletonRow({ name, meta, sent }: (typeof SKELETON_ROWS)[number]) {
  return (
    <li className="flex items-center gap-3 px-3 py-2.5">
      <span className="min-w-0 flex-1">
        <span className="flex h-5 items-center gap-1.5">
          <Skeleton className={`h-3 rounded-full ${name} animate-none`} />
          {sent && <Skeleton className="size-4 animate-none rounded-full" />}
        </span>
        <span className="mt-0.5 flex h-4 items-center">
          <Skeleton className={`h-2.5 rounded-full ${meta} animate-none`} />
        </span>
      </span>
      <Skeleton className="h-7 w-10 shrink-0 animate-none rounded-md" />
    </li>
  )
}

function LogbookSignInPrompt() {
  const [open, setOpen] = useState(false)
  return (
    <section className="space-y-2">
      <h2 className={sectionTitle}>Last session</h2>
      <div className="relative overflow-hidden rounded-xl border">
        <ul aria-hidden className="divide-y opacity-60">
          {SKELETON_ROWS.map((r, i) => (
            <SkeletonRow key={i} {...r} />
          ))}
        </ul>
        <div className="absolute inset-0 flex flex-col items-center justify-center gap-2.5 bg-background/70 px-6 text-center">
          <p className="text-sm">Your climbs show up here. Sign in to start a logbook.</p>
          <Button size="sm" onClick={() => setOpen(true)}>
            Sign in
          </Button>
        </div>
      </div>
      <SignInDialog open={open} onOpenChange={setOpen} title="Sign in to start a logbook" />
    </section>
  )
}
