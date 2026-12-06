// PROTOTYPE — throwaway. Variant A of the Home tab, second pass: no example data. Every
// row comes from what the app already records for the active board, drawn with the rows
// and cards the catalog and logbook already use. Never merge.

import { useEffect, useMemo, useState } from 'react'
import { useNavigate } from '@tanstack/react-router'
import { useAuth } from '../auth/AuthProvider'
import { defaultAngle, type CatalogBoardDef } from '../board/boards'
import { getAngle, useBoardStore } from '../board/boardStore'
import { gradeIndex } from '../board/grades'
import { ScanQrRow } from '../boards/ScanQrRow'
import { CatalogRow } from '../catalog/CatalogRow'
import { CATALOG_SEARCH_DEFAULTS, filtersToSearch } from '../catalog/catalogSearch'
import { getCatalogProblemsByIds, type CatalogProblem } from '../catalog/catalogSync'
import { useFavorites } from '../catalog/favoritesStore'
import { DEFAULT_FILTERS } from '../catalog/filters'
import { problemCatalogPath } from '../catalog/problemPath'
import { useRecents } from '../catalog/recentsStore'
import { useEnsureAscentsLoaded, type Ascent } from '../logbook/ascents'
import { BenchmarkProgressCard } from '../logbook/BenchmarkProgressCard'
import { sessions } from '../logbook/sessions'
import { Button } from '@/components/ui/button'

const heading = 'px-1 text-base font-semibold'
const sub = 'px-1 text-xs text-muted-foreground'
const group = 'overflow-hidden rounded-lg border border-border'

const dayFmt = new Intl.DateTimeFormat(undefined, { weekday: 'short', day: 'numeric', month: 'short' })

// ── New visitor ──────────────────────────────────────────────────────────────

export function HomeNewVisitor() {
  const navigate = useNavigate()
  return (
    <div className="flex flex-1 flex-col px-1 pt-6">
      <h1 className="text-2xl leading-tight font-bold tracking-tight">Which board do you climb on?</h1>
      <p className="mt-2 text-sm text-muted-foreground">
        Add it and you get every problem set on it, searchable, and you can light them up from
        your phone.
      </p>
      <Button size="lg" className="mt-5 h-12 text-base" onClick={() => void navigate({ to: '/boards/add' })}>
        Add your board
      </Button>
      <div className="mt-3">
        <ScanQrRow />
      </div>
      <p className="mt-6 text-sm text-muted-foreground">
        Used Boardhang before? Sign in (top right) to get your boards and logbook back.
      </p>
    </div>
  )
}

// ── Has a board ──────────────────────────────────────────────────────────────

interface Unsent {
  id: string
  tries: number
  days: number
  last: string
}

/** Problems on this board with logged tries and no send, most recently tried first. */
function unsentProblems(ascents: Ascent[]): Unsent[] {
  const sent = new Set<string>()
  const byId = new Map<string, Unsent>()
  for (const a of ascents) {
    if (!a.sourceCatalogId) continue
    if (a.sent) {
      sent.add(a.sourceCatalogId)
      continue
    }
    const cur = byId.get(a.sourceCatalogId)
    if (cur) {
      cur.tries += a.tries
      cur.days += 1
      if (a.date > cur.last) cur.last = a.date
    } else {
      byId.set(a.sourceCatalogId, { id: a.sourceCatalogId, tries: a.tries, days: 1, last: a.date })
    }
  }
  return [...byId.values()].filter((u) => !sent.has(u.id)).sort((x, y) => (x.last < y.last ? 1 : -1))
}

export function HomeWithBoard() {
  const { status, isRestoring } = useAuth()
  const signedIn = status !== 'signedOut'
  const { addedBoards, activeBoard } = useBoardStore()
  const navigate = useNavigate()
  const board = activeBoard
  const angle = getAngle(board)
  const { ascents } = useEnsureAscentsLoaded()
  const { favoriteIds } = useFavorites()
  const recentIds = useRecents(board.layoutId, angle)

  const boardAscents = useMemo(
    () => ascents.filter((a) => a.boardLayoutId === board.layoutId),
    [ascents, board.layoutId],
  )
  const sentIds = useMemo(
    () => new Set(boardAscents.filter((a) => a.sent && a.sourceCatalogId).map((a) => a.sourceCatalogId as string)),
    [boardAscents],
  )
  const unsent = useMemo(() => unsentProblems(boardAscents), [boardAscents])
  const lastDay = useMemo(() => sessions(boardAscents)[0], [boardAscents])

  // Resolve every id this screen shows against the cached catalog.
  const [byId, setById] = useState<Map<string, CatalogProblem>>(new Map())
  const wanted = useMemo(
    () => [
      ...new Set([
        ...recentIds,
        ...unsent.map((u) => u.id),
        ...(lastDay?.ascents.map((a) => a.sourceCatalogId).filter((x): x is string => x !== null) ?? []),
      ]),
    ],
    [recentIds, unsent, lastDay],
  )
  useEffect(() => {
    let cancelled = false
    getCatalogProblemsByIds(wanted)
      .then((m) => !cancelled && setById(m))
      .catch(() => {})
    return () => {
      cancelled = true
    }
  }, [wanted])

  if (!addedBoards.some((b) => b.layoutId === board.layoutId)) return <HomeNewVisitor />

  const open = (p: CatalogProblem) => void navigate({ href: problemCatalogPath(p) })
  const row = (p: CatalogProblem) => (
    <CatalogRow
      problem={p}
      board={board}
      isFavorite={favoriteIds.has(p.source_catalog_id)}
      isSent={sentIds.has(p.source_catalog_id)}
      showThumbnail
      onSelect={open}
    />
  )

  // Unsent problems at the angle the board is set to now (others can't be climbed as logged).
  const unsentHere = unsent
    .map((u) => ({ u, p: byId.get(u.id) }))
    .filter((x): x is { u: Unsent; p: CatalogProblem } => x.p !== undefined && x.p.angle === angle)
  const recents = recentIds
    .map((id) => byId.get(id))
    .filter((p): p is CatalogProblem => p !== undefined && !unsentHere.some((x) => x.p === p))

  const lastSends = lastDay?.ascents.filter((a) => a.sent) ?? []
  const lastTries = lastDay?.ascents.reduce((n, a) => n + a.tries, 0) ?? 0
  const hardest = lastSends.reduce<string | null>(
    (best, a) => (best === null || gradeIndex(a.problemGrade) > gradeIndex(best) ? a.problemGrade : best),
    null,
  )
  const lastProblems = [
    ...new Set(lastSends.map((a) => a.sourceCatalogId).filter((x): x is string => x !== null)),
  ]
    .map((id) => byId.get(id))
    .filter((p): p is CatalogProblem => p !== undefined)

  const openTried = () =>
    void navigate({
      to: '/board/$layoutId/catalog',
      params: { layoutId: String(board.layoutId) },
      search: {
        ...CATALOG_SEARCH_DEFAULTS,
        ...filtersToSearch({ ...DEFAULT_FILTERS, statusFilters: ['attempted'] }),
        angle: angle === defaultAngle(board) ? 0 : angle,
      },
    })

  const nothing = unsentHere.length === 0 && recents.length === 0 && !lastDay

  return (
    <div className="flex flex-1 flex-col gap-6 pt-2">
      {unsentHere.length > 0 && (
        <section className="space-y-2">
          <div>
            <h2 className={heading}>Unfinished business</h2>
            <p className={sub}>Problems you have tried at {angle}° and not sent yet</p>
          </div>
          <div className={group}>
            {unsentHere.slice(0, 4).map(({ u, p }) => (
              <div key={u.id} className="border-b border-border last:border-b-0">
                {row(p)}
                <div className="-mt-1 px-3 pb-2 text-xs text-muted-foreground">
                  {u.tries} {u.tries === 1 ? 'try' : 'tries'}
                  {u.days > 1 ? ` over ${u.days} days` : ''} · last {dayFmt.format(new Date(u.last))}
                </div>
              </div>
            ))}
          </div>
          {unsentHere.length > 4 && (
            <Button variant="ghost" size="sm" className="w-full" onClick={openTried}>
              All {unsentHere.length} in the catalog
            </Button>
          )}
        </section>
      )}

      {recents.length > 0 && (
        <section className="space-y-2">
          <div>
            <h2 className={heading}>Recently opened</h2>
            <p className={sub}>The last problems you looked at on this board</p>
          </div>
          <div className={group}>
            {recents.map((p) => (
              <div key={p.source_catalog_id}>{row(p)}</div>
            ))}
          </div>
        </section>
      )}

      {lastDay && (
        <section className="space-y-2">
          <div>
            <h2 className={heading}>Last time · {dayFmt.format(lastDay.date)}</h2>
            <p className={sub}>
              {lastSends.length} {lastSends.length === 1 ? 'send' : 'sends'}
              {hardest ? `, hardest ${hardest}` : ''} · {lastTries} tries in total
            </p>
          </div>
          {lastProblems.length > 0 && (
            <div className={group}>
              {lastProblems.slice(0, 5).map((p) => (
                <div key={p.source_catalog_id}>{row(p)}</div>
              ))}
            </div>
          )}
          <Button variant="ghost" size="sm" className="w-full" onClick={() => void navigate({ to: '/logbook' })}>
            Open logbook
          </Button>
        </section>
      )}

      <BoardBenchmarks board={board} sentIds={sentIds} />

      {nothing && (
        <div className="rounded-lg border border-dashed border-border p-6 text-center">
          <h2 className="text-sm font-semibold">Nothing here yet</h2>
          <p className="mx-auto mt-1 max-w-xs text-sm text-muted-foreground">
            Open a problem and it shows up here next time.
          </p>
          <Button
            className="mt-4"
            onClick={() =>
              void navigate({
                to: '/board/$layoutId/catalog',
                params: { layoutId: String(board.layoutId) },
                search: CATALOG_SEARCH_DEFAULTS,
              })
            }
          >
            Find problems
          </Button>
        </div>
      )}

      {!isRestoring && !signedIn && (
        <p className="px-1 text-sm text-muted-foreground">
          Sign in to log tries and sends. Problems you have not sent yet then show up here.
        </p>
      )}
    </div>
  )
}

function BoardBenchmarks({ board, sentIds }: { board: CatalogBoardDef; sentIds: Set<string> }) {
  return <BenchmarkProgressCard key={board.layoutId} board={board} sentIds={sentIds} />
}
