import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { addBoard, setActiveHoldSetsRaw, setAngle } from '../board/boardStore'
import { boardByLayoutId } from '../board/boards'
import { holdSetContext } from '../board/holdSetMembership'
import { FONT_GRADES } from '../board/grades'
import type { Ascent } from '../logbook/ascents'
import { saveMode, saveRange } from '../logbook/benchmarkProgress'
import type { Session, SessionMember } from '../sessions/sessionsTypes'

const h = vi.hoisted(() => ({
  status: 'signedInWithProfile' as string,
  selfId: 'me' as string | null,
  activeSession: null as unknown,
  /** Subscribers of the fake sessions store, so a change re-renders like the real one. */
  sessionListeners: new Set<() => void>(),
  liveSessions: [] as { id: string }[],
  resumeResult: { live: true } as { live: boolean },
  /** When set, the server check of a resume waits for this before answering. */
  resumeGate: null as Promise<void> | null,
  rosters: {} as Record<string, unknown[]>,
  ascents: [] as unknown[],
  ascentsStatus: 'loaded' as string,
  clearStatusChips: vi.fn(),
  /** The last 30 days' new benchmarks by `layoutId:angle`, newest first. Each array keeps its identity. */
  recent: {} as Record<string, Array<{ sourceCatalogId: string; createdAt: string }>>,
  recentStatus: 'fetched' as 'pending' | 'failed' | 'fetched',
  noRecent: [] as Array<{ sourceCatalogId: string; createdAt: string }>,
  /** Catalog fields of a cached problem, by id, over the bare entry every id gets. */
  problems: {} as Record<string, Record<string, unknown>>,
  /** The benchmarks this device's catalog holds, for the progress half. */
  slabBenchmarks: [] as unknown[],
  pullProblems: vi.fn(),
  refreshRecent: vi.fn(async (_layoutId: number, _angle: number) => {}),
  /** The section lists what was added after this. */
  since: '2026-11-22T00:00:00.000Z',
  clear: vi.fn(),
  /** Whose visits the section counts. */
  visitor: 'me',
  queued: [] as Array<{ sourceCatalogId: string }>,
  /** Problem ids in this device's catalog cache; null = every id resolves. */
  cachedIds: null as Set<string> | null,
  /** Holds the cached catalog entries carry (a row can only draw a thumbnail with some). */
  cachedHolds: undefined as unknown,
  navigate: vi.fn(),
  markSeen: vi.fn(),
  resumeSession: vi.fn(),
  navigateToSessionBoard: vi.fn(),
  importView: { card: null as string | null, pending: false },
  importOpen: false,
  startImport: vi.fn(),
}))
vi.mock('./HomeImport', () => ({ HomeImport: () => null }))
vi.mock('../logbook/loginImport/importTeaser', () => ({
  useImportOpen: () => h.importOpen,
  useSignInToImport: () => ({ start: h.startImport, dialog: null }),
}))
vi.mock('./useHomeImport', () => ({ useHomeImport: () => h.importView }))
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => h.navigate,
}))
vi.mock('../auth/AuthProvider', () => ({
  useAuth: () => ({ status: h.status, profile: h.status === 'signedOut' ? null : { id: 'me' } }),
}))
vi.mock('../sessions/sessionsStore', async () => {
  const { useSyncExternalStore } = await import('react')
  const subscribe = (l: () => void) => {
    h.sessionListeners.add(l)
    return () => h.sessionListeners.delete(l)
  }
  return {
    useSessions: () => ({ activeSession: useSyncExternalStore(subscribe, () => h.activeSession), selfId: h.selfId }),
    listMyLiveSessions: async () => h.liveSessions,
    resumeSession: (...a: unknown[]) => h.resumeSession(...a),
    clearAllMemberStatus: () => h.clearStatusChips(),
  }
})

function setActiveSession(s: unknown) {
  h.activeSession = s
  for (const l of h.sessionListeners) l()
}
vi.mock('../sessions/queueStore', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useSessionQueue: (id: string | null) => ({ activeItems: id ? h.queued : [] }),
}))
vi.mock('../sessions/sessionNav', () => ({
  navigateToSessionBoard: (...a: unknown[]) => h.navigateToSessionBoard(...a),
}))
vi.mock('../sessions/sessionRosters', () => ({ useSessionRosters: () => h.rosters }))
vi.mock('../logbook/ascents', () => ({
  useEnsureAscentsLoaded: () => ({ status: h.ascentsStatus, ascents: h.ascents, error: null, complete: h.ascentsStatus === 'loaded' }),
}))
const cachedProblems = (ids: string[]) =>
  new Map(
    ids
      .filter((id) => h.cachedIds === null || h.cachedIds.has(id))
      .map((id) => [id, { source_catalog_id: id, angle: id.startsWith('p-low') ? 25 : 40, holds: h.cachedHolds, ...h.problems[id] }]),
  )
vi.mock('../catalog/catalogSync', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  getCatalogProblemsByIds: async (ids: string[]) => cachedProblems(ids),
  readSlabBenchmarks: async () => h.slabBenchmarks,
  /** `pullProblems` changes what is cached, and says whether the server answered. */
  pullCatalogProblems: async (ids: string[]) => ((await h.pullProblems(ids)) ? cachedProblems(ids) : null),
}))
vi.mock('../catalog/benchmarkNewsStore', () => ({
  refreshRecentBenchmarks: (layoutId: number, angle: number) => h.refreshRecent(layoutId, angle),
  useRecentBenchmarks: (layoutId: number, angle: number) => h.recent[`${layoutId}:${angle}`] ?? h.noRecent,
  useRecentBenchmarksStatus: () => h.recentStatus,
  markSeen: (...a: unknown[]) => h.markSeen(...a),
  useNewBenchmarksSince: () => h.since,
  useHomeVisitor: () => h.visitor,
  recordNewBenchmarksVisit: () => {},
  clearNewBenchmarks: (...a: unknown[]) => h.clear(...a),
  getWatermark: () => null,
  reachesBackTo: () => true,
}))

vi.mock('../auth/SignInDialog', () => ({
  SignInDialog: ({ open, title }: { open: boolean; title: string }) => (open ? <div role="dialog" aria-label={title} /> : null),
}))

import { toast } from 'sonner'
import { HomeScreen } from './HomeScreen'
import { resolveAngles } from '../logbook/problemAngles'
import { lastSessionDay } from './lastSessionDay'

const MB2024 = 3

const session = (id: string, name = 'Tuesday crew'): Session => ({
  id,
  ownerId: 'me',
  name,
  boardLayoutId: MB2024,
  expiresAt: '2026-12-19T00:00:00Z',
  createdAt: '2026-12-18T19:12:00Z',
  updatedAt: '2026-12-18T19:12:00Z',
  deleted: false,
  litProblemId: null,
  litBy: null,
  litAt: null,
})

const member = (userId: string, displayName: string): SessionMember => ({
  userId,
  joinedAt: '2026-12-18T19:12:00Z',
  handle: null,
  displayName,
  avatarUrl: null,
})

const ascent = (id: string, date: string, over: Partial<Ascent> = {}): Ascent => ({
  id,
  date,
  sourceCatalogId: `p-${id}`,
  userProblemId: null,
  problemName: `Problem ${id}`,
  problemGrade: '6C+',
  votedGrade: '6C+',
  tries: 1,
  stars: 0,
  comment: '',
  sent: true,
  boardLayoutId: MB2024,
  ...over,
})

/** Makes problems new benchmarks of MoonBoard 2024 at `angle`, a day apart with the first the
 *  newest (20 Dec), and puts each in the catalog cache as "Problem <id>". */
function newBenchmarks(angle: number, ids: string[]) {
  h.recent[`${MB2024}:${angle}`] = ids.map((id, i) => ({
    sourceCatalogId: id,
    createdAt: `2026-12-${20 - i}T10:00:00+00:00`,
  }))
  for (const id of ids) {
    h.problems[id] = {
      layout_id: MB2024,
      angle,
      name: `Problem ${id}`,
      grade: '6B+',
      user_grade: null,
      setter: 'Ilse',
      stars: 0,
      repeats: 0,
      is_benchmark: true,
      method: null,
      holds: [],
    }
  }
}

const newSection = () => screen.findByRole('region', { name: 'New benchmarks' })
const listedNames = (section: HTMLElement) =>
  within(section).getAllByText(/^Problem n\d$/).map((el) => el.textContent)

beforeEach(() => {
  h.status = 'signedInWithProfile'
  h.selfId = 'me'
  h.activeSession = null
  h.liveSessions = []
  h.rosters = {}
  h.ascents = []
  h.ascentsStatus = 'loaded'
  h.cachedIds = null
  h.cachedHolds = undefined
  h.recent = {}
  h.recentStatus = 'fetched'
  h.problems = {}
  h.slabBenchmarks = []
  h.pullProblems.mockReset().mockResolvedValue(true)
  h.importView = { card: null, pending: false }
  h.navigate.mockClear()
  h.refreshRecent.mockClear()
  h.clearStatusChips.mockClear()
  h.markSeen.mockClear()
  h.since = '2026-11-22T00:00:00.000Z'
  h.clear.mockReset()
  h.visitor = 'me'
  h.queued = []
  h.resumeResult = { live: true }
  h.resumeGate = null
  // The real resumeSession's order: adopt the session at once, ask the server, and retire it
  // if it turns out to have ended (the server then no longer lists it either).
  h.resumeSession.mockReset().mockImplementation(async (s: { id: string }) => {
    act(() => setActiveSession(s))
    await (h.resumeGate ?? new Promise((r) => setTimeout(r)))
    if (!h.resumeResult.live) {
      h.liveSessions = h.liveSessions.filter((x) => x.id !== s.id)
      act(() => setActiveSession(null))
    }
    return h.resumeResult
  })
  h.navigateToSessionBoard.mockClear()
  localStorage.clear()
  window.dispatchEvent(new StorageEvent('storage')) // reset the boardStore snapshot
  addBoard(MB2024)
})

describe('HomeScreen — the board card', () => {
  it('names the active board, its angle and hold sets, and the whole card browses its catalog', () => {
    render(<HomeScreen />)
    const card = within(screen.getByRole('region', { name: boardByLayoutId(MB2024)!.name }))
    expect(card.getByRole('heading', { name: boardByLayoutId(MB2024)!.name })).toBeInTheDocument()
    expect(card.getByText('40° · all hold sets')).toBeInTheDocument()
    expect(card.getByText('Browse problems')).toBeInTheDocument()
    fireEvent.click(card.getByRole('button', { name: 'Browse problems' }))
    expect(h.navigate).toHaveBeenCalledWith(
      expect.objectContaining({ to: '/board/$layoutId/catalog', params: { layoutId: String(MB2024) } }),
    )
  })

  it('counts the hold sets on the wall when not all are', () => {
    setActiveHoldSetsRaw(MB2024, String(boardByLayoutId(MB2024)!.holdSets[0].id))
    render(<HomeScreen />)
    expect(screen.getByText(/^40° · 1 of \d+ hold sets$/)).toBeInTheDocument()
  })

  it('always reads "Browse problems", with new benchmarks on the board too', async () => {
    newBenchmarks(40, ['n1'])
    render(<HomeScreen />)
    await newSection()
    const card = within(screen.getByRole('region', { name: boardByLayoutId(MB2024)!.name }))
    expect(card.getByText('Browse problems')).toBeInTheDocument()
    expect(card.queryByRole('button', { name: /new benchmark/ })).toBeNull()
  })
})

describe('HomeScreen — the Benchmarks section', () => {
  const benchmark = (id: string) => ({
    source_catalog_id: id,
    layout_id: MB2024,
    angle: 40,
    name: id,
    grade: '6C',
    is_benchmark: true,
    holds: [],
  })
  const section = () => screen.findByRole('region', { name: 'Benchmarks' })
  const sentOne = () => [ascent('a', '2026-12-17T20:00:00Z', { sourceCatalogId: 'b1' })]

  it('shows the progress above the new ones, in one card', async () => {
    h.slabBenchmarks = [benchmark('b1'), benchmark('b2'), benchmark('n1')]
    h.ascents = sentOne()
    newBenchmarks(40, ['n1'])
    render(<HomeScreen />)
    const progress = within(await section()).getByText('1 of 3 sent')
    expect(within(await section()).getByText('2 left at 40°')).toBeInTheDocument()
    const news = await newSection()
    expect(within(news).getByRole('heading', { name: '1 new' })).toBeInTheDocument()
    expect(await section()).toContainElement(news)
    expect(progress.compareDocumentPosition(news) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  })

  describe('with grades picked', () => {
    const ord = (grade: string) => FONT_GRADES.indexOf(grade)
    const fold = (name: RegExp) => screen.findByRole('button', { name })
    /** b1 is a sent 6C, and the new ones have the given grades; b2 and b3 widen the span. */
    function withPicked(range: [string, string], news: Record<string, string>) {
      h.slabBenchmarks = [benchmark('b1'), { ...benchmark('b2'), grade: '6B+' }, { ...benchmark('b3'), grade: '7B' }]
      h.ascents = sentOne()
      newBenchmarks(40, Object.keys(news))
      for (const [id, grade] of Object.entries(news)) h.problems[id].grade = grade
      saveMode('custom')
      saveRange(MB2024, [ord(range[0]), ord(range[1])])
      render(<HomeScreen />)
    }

    it('folds away the new ones in other grades, and can mark them as seen all the same', async () => {
      withPicked(['6C', '6C+'], { n1: '7A', n2: '6C', n3: '7B', n4: '6C+' })
      const news = await newSection()
      expect(within(news).getByRole('heading', { name: '4 new' })).toBeInTheDocument()
      expect(within(news).getByRole('button', { name: 'Show all 4 new benchmarks' })).toBeInTheDocument()
      expect(listedNames(news)).toEqual(['Problem n2', 'Problem n4'])
      expect(within(news).getByRole('button', { name: 'Mark as seen' })).toBeInTheDocument()

      const row = await fold(/^2 more in other grades$/)
      expect(row).toHaveAttribute('aria-expanded', 'false')
      fireEvent.click(row)
      expect(row).toHaveAttribute('aria-expanded', 'true')
      expect(listedNames(news).sort()).toEqual(['Problem n1', 'Problem n2', 'Problem n3', 'Problem n4'])
      expect(within(news).getByRole('button', { name: 'Mark as seen' })).toBeInTheDocument()
    })

    it('folds away the ones past the first three in them, apart from the other grades', async () => {
      withPicked(['6C', '6C'], { n1: '6C', n2: '6C', n3: '6C', n4: '6C', n5: '6C', n6: '7A' })
      const news = await newSection()
      expect(listedNames(news)).toHaveLength(3)
      expect(await fold(/^1 more in another grade$/)).toHaveAttribute('aria-expanded', 'false')
      fireEvent.click(await fold(/^2 more in 6C$/))
      expect(listedNames(news).sort()).toEqual(['Problem n1', 'Problem n2', 'Problem n3', 'Problem n4', 'Problem n5'])
      expect(await fold(/^1 more in another grade$/)).toHaveAttribute('aria-expanded', 'false')
    })

    it('leaves the ones past the first three to "Show all" when none is in another grade', async () => {
      withPicked(['6C', '6C'], { n1: '6C', n2: '6C', n3: '6C', n4: '6C' })
      const news = await newSection()
      expect(within(news).getByRole('button', { name: 'Show all 4 new benchmarks' })).toBeInTheDocument()
      expect(screen.queryByRole('button', { name: /more in/ })).toBeNull()
    })

    it('says so when none is in them', async () => {
      withPicked(['6B+', '6B+'], { n1: '7A' })
      const news = await newSection()
      expect(within(news).getByRole('heading', { name: '1 new' })).toBeInTheDocument()
      expect(within(news).queryByText('Problem n1')).toBeNull()
      fireEvent.click(await fold(/^None in 6B\+\. 1 in another grade$/))
      expect(listedNames(news)).toEqual(['Problem n1'])
    })

    it('has no fold when all of them are, and none with All grades', async () => {
      withPicked(['6C', '6C'], { n1: '6C', n2: '6C' })
      const news = await newSection()
      expect(listedNames(news)).toEqual(['Problem n1', 'Problem n2'])
      expect(screen.queryByRole('button', { name: /other grade/ })).toBeNull()
      expect(within(news).getByRole('button', { name: 'Mark as seen' })).toBeInTheDocument()
    })

    it('follows a change of the choice at once, and folds again', async () => {
      withPicked(['6B+', '6B+'], { n1: '7A', n2: '6C' })
      const news = await newSection()
      fireEvent.click(await fold(/^None in 6B\+/))
      fireEvent.click(screen.getByRole('button', { name: 'Show grades' }))
      fireEvent.click(within(screen.getByRole('group', { name: 'Grade range' })).getByRole('button', { name: '6C' }))
      expect(listedNames(news)).toEqual(['Problem n2'])
      expect(await fold(/^1 more in another grade$/)).toHaveAttribute('aria-expanded', 'false')
      fireEvent.click(screen.getByRole('button', { name: 'All grades' }))
      expect(listedNames(news)).toHaveLength(2)
      expect(screen.queryByRole('button', { name: /another grade/ })).toBeNull()
    })
  })

  it('shows only the progress with nothing new', async () => {
    h.slabBenchmarks = [benchmark('b1'), benchmark('b2')]
    h.ascents = sentOne()
    render(<HomeScreen />)
    expect(within(await section()).getByText('1 of 2 sent')).toBeInTheDocument()
    expect(screen.queryByRole('region', { name: 'New benchmarks' })).toBeNull()
  })

  it.each([
    ['signed out', () => void (h.status = 'signedOut')],
    ['with nothing logged on this board', () => void (h.ascents = [ascent('a', '2026-12-17T20:00:00Z', { boardLayoutId: 7 })])],
    ['without the board’s catalog on this device', () => void (h.slabBenchmarks = [])],
  ])('shows only the new ones %s', async (_, change) => {
    h.slabBenchmarks = [benchmark('b1')]
    h.ascents = sentOne()
    newBenchmarks(40, ['n1'])
    change()
    render(<HomeScreen />)
    await newSection()
    expect(screen.queryByText(/ of \d+ sent/)).toBeNull()
  })

  it('counts nothing until the logbook is known', async () => {
    h.slabBenchmarks = [benchmark('b1')]
    h.ascents = sentOne()
    h.ascentsStatus = 'loading'
    render(<HomeScreen />)
    await act(async () => {})
    expect(screen.queryByRole('region', { name: 'Benchmarks' })).toBeNull()
  })

  const skeleton = () => screen.queryByRole('status', { name: 'Loading benchmarks' })

  it('shows a skeleton until the logbook and the catalog cache have answered', async () => {
    h.slabBenchmarks = [benchmark('b1'), benchmark('b2')]
    h.ascents = sentOne()
    h.ascentsStatus = 'loading'
    const { rerender } = render(<HomeScreen />)
    expect(skeleton()).toBeInTheDocument()
    h.ascentsStatus = 'loaded'
    rerender(<HomeScreen />)
    expect(within(await section()).getByText('1 of 2 sent')).toBeInTheDocument()
    expect(skeleton()).toBeNull()
  })

  it('makes room in the skeleton for the new ones it showed last time, at the same angle', async () => {
    newBenchmarks(40, ['n1', 'n2'])
    const first = render(<HomeScreen />)
    await newSection()
    first.unmount()

    h.ascentsStatus = 'loading'
    const rows = () => skeleton()!.querySelectorAll('li')
    const second = render(<HomeScreen />)
    expect(rows()).toHaveLength(2)
    second.unmount()
    setAngle(MB2024, 25)
    render(<HomeScreen />)
    expect(rows()).toHaveLength(0)
  })

  it('makes no room for them once they are gone', async () => {
    newBenchmarks(40, ['n1'])
    const first = render(<HomeScreen />)
    await newSection()
    h.recent = {}
    first.rerender(<HomeScreen />)
    await act(async () => {})
    first.unmount()
    h.ascentsStatus = 'loading'
    render(<HomeScreen />)
    expect(skeleton()!.querySelectorAll('li')).toHaveLength(0)
  })

  const newRoom = () => screen.queryByRole('status', { name: 'Loading new benchmarks' })

  it.each(['signedOut', 'signedInWithProfile'])('keeps room for the new ones until they have answered (%s)', async (status) => {
    localStorage.setItem(`home.newBenchmarksShown_${MB2024}_40`, '2')
    h.status = status
    h.slabBenchmarks = [benchmark('b1'), benchmark('b2')]
    h.ascents = sentOne()
    h.recentStatus = 'pending'
    const { rerender } = render(<HomeScreen />)
    await section()
    expect(newRoom()!.querySelectorAll('li')).toHaveLength(2)
    if (status !== 'signedOut') expect(screen.getByText('1 of 2 sent')).toBeInTheDocument()
    newBenchmarks(40, ['n1', 'n2'])
    h.recentStatus = 'fetched'
    rerender(<HomeScreen />)
    await newSection()
    expect(newRoom()).toBeNull()
  })

  it('gives up the room when the new ones cannot be fetched, and still remembers how many there were', async () => {
    localStorage.setItem(`home.newBenchmarksShown_${MB2024}_40`, '2')
    h.recentStatus = 'pending'
    const { rerender } = render(<HomeScreen />)
    await act(async () => {})
    expect(newRoom()).toBeInTheDocument()
    h.recentStatus = 'failed'
    rerender(<HomeScreen />)
    await act(async () => {})
    expect(newRoom()).toBeNull()
    expect(localStorage.getItem(`home.newBenchmarksShown_${MB2024}_40`)).toBe('2')
  })

  it('gives up the room when their problems cannot be fetched, and does not bring it back on a retry', async () => {
    localStorage.setItem(`home.newBenchmarksShown_${MB2024}_40`, '1')
    newBenchmarks(40, ['n1'])
    h.cachedIds = new Set()
    let answer = (_: boolean) => {}
    h.pullProblems.mockImplementation(() => new Promise<boolean>((r) => (answer = r)))
    const { rerender } = render(<HomeScreen />)
    await act(async () => {})
    expect(newRoom()).toBeInTheDocument()
    await act(async () => answer(false))
    expect(newRoom()).toBeNull()
    newBenchmarks(40, ['n1'])
    rerender(<HomeScreen />)
    await act(async () => {})
    expect(newRoom()).toBeNull()
    expect(localStorage.getItem(`home.newBenchmarksShown_${MB2024}_40`)).toBe('1')
  })

  it('takes the skeleton away when there turns out to be nothing to show', async () => {
    h.ascentsStatus = 'loading'
    const { rerender } = render(<HomeScreen />)
    expect(skeleton()).toBeInTheDocument()
    h.ascentsStatus = 'loaded'
    rerender(<HomeScreen />)
    await act(async () => {})
    expect(skeleton()).toBeNull()
  })

  it.each(['signedOut', 'signedInWithProfile'])('has no skeleton with nothing to wait for (%s)', async (status) => {
    h.status = status
    render(<HomeScreen />)
    expect(skeleton()).toBeNull()
    await act(async () => {})
  })
})

describe('HomeScreen — new benchmarks', () => {
  /** The same benchmarks delivered again, as a fetch does: a new array. */
  const refetch = (angle: number) => {
    h.recent[`${MB2024}:${angle}`] = [...h.recent[`${MB2024}:${angle}`]]
  }

  it('shows no section with nothing new', async () => {
    render(<HomeScreen />)
    await act(async () => {})
    expect(screen.queryByRole('region', { name: 'New benchmarks' })).toBeNull()
  })

  it('asks for the last 30 days of the board at its angle', async () => {
    setAngle(MB2024, 25)
    render(<HomeScreen />)
    await act(async () => {})
    expect(h.refreshRecent).toHaveBeenCalledWith(MB2024, 25)
  })

  it('lists three at the board’s angle, between the board card and Last session', async () => {
    setAngle(MB2024, 25)
    newBenchmarks(25, ['n1', 'n2', 'n3', 'n4'])
    newBenchmarks(40, ['n9'])
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z')]
    render(<HomeScreen />)
    const section = await newSection()
    expect(listedNames(section)).toEqual(['Problem n1', 'Problem n2', 'Problem n3'])
    expect(within(section).getAllByRole('img', { name: 'Newly added benchmark' })).toHaveLength(3)
    expect(within(section).getByRole('button', { name: 'Show all 4 new benchmarks' })).toHaveTextContent('Show all 4')
    const card = screen.getByRole('button', { name: 'Browse problems' })
    const last = screen.getByRole('heading', { name: /^Last session/ })
    expect(card.compareDocumentPosition(section) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    expect(section.compareDocumentPosition(last) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  })

  it('a row opens its problem among the listed benchmarks, and the section stays', async () => {
    newBenchmarks(40, ['n1', 'n2'])
    const { rerender } = render(<HomeScreen />)
    fireEvent.click(within(await newSection()).getByText('Problem n2'))
    expect(h.navigate).toHaveBeenCalledWith(
      expect.objectContaining({
        to: '/board/$layoutId/catalog',
        params: { layoutId: String(MB2024) },
        search: expect.objectContaining({ newSince: h.since, newUnsent: 1, problem: 'n2' }),
      }),
    )
    expect(h.markSeen).not.toHaveBeenCalled()
    rerender(<HomeScreen />)
    expect(listedNames(await newSection())).toEqual(['Problem n1', 'Problem n2'])
  })

  it('"Show all N" opens the listed benchmarks and clears the catalog banner; the section stays', async () => {
    setAngle(MB2024, 25)
    newBenchmarks(25, ['n1', 'n2', 'n3', 'n4'])
    const { rerender } = render(<HomeScreen />)
    fireEvent.click(within(await newSection()).getByRole('button', { name: 'Show all 4 new benchmarks' }))
    expect(h.navigate).toHaveBeenCalledWith(
      expect.objectContaining({
        to: '/board/$layoutId/catalog',
        search: expect.objectContaining({ newSince: h.since, newUnsent: 1, problem: '' }),
      }),
    )
    expect(h.markSeen).toHaveBeenCalledWith(MB2024, 25)
    rerender(<HomeScreen />)
    expect(listedNames(await newSection())).toEqual(['Problem n1', 'Problem n2', 'Problem n3'])
  })

  it('opens them without the status chips of a session on this board, and leaves another board’s alone', async () => {
    newBenchmarks(40, ['n1', 'n2', 'n3', 'n4'])
    h.activeSession = { ...session('s1'), boardLayoutId: 7 }
    render(<HomeScreen />)
    const all = within(await newSection()).getByRole('button', { name: 'Show all 4 new benchmarks' })
    fireEvent.click(all)
    expect(h.clearStatusChips).not.toHaveBeenCalled()
    act(() => setActiveSession(session('s1')))
    fireEvent.click(all)
    expect(h.clearStatusChips).toHaveBeenCalledTimes(1)
  })

  it('with three or fewer there is no link: the rows are all of them', async () => {
    newBenchmarks(40, ['n1', 'n2', 'n3'])
    render(<HomeScreen />)
    const section = await newSection()
    expect(listedNames(section)).toEqual(['Problem n1', 'Problem n2', 'Problem n3'])
    expect(within(section).queryByRole('button', { name: /^Show all/ })).toBeNull()
    expect(within(section).getByRole('button', { name: 'Mark as seen' })).toBeInTheDocument()
  })

  it('leaves out a benchmark from before the section counts', async () => {
    // First is 20 Dec, then a day apart going back.
    newBenchmarks(40, ['n1', 'n2', 'n3'])
    h.since = '2026-12-19T12:00:00.000Z'
    render(<HomeScreen />)
    expect(listedNames(await newSection())).toEqual(['Problem n1'])
  })

  it('lists one from more than 30 days back when the section counts from before it', async () => {
    newBenchmarks(40, ['n9'])
    h.recent[`${MB2024}:40`] = [{ sourceCatalogId: 'n9', createdAt: '2026-10-15T10:00:00+00:00' }]
    h.since = '2026-10-01T09:00:00.000Z'
    render(<HomeScreen />)
    expect(listedNames(await newSection())).toEqual(['Problem n9'])
  })

  it('"Mark as seen" clears the section, opens nothing and offers an Undo', async () => {
    const success = vi.spyOn(toast, 'success')
    const undo = vi.fn()
    newBenchmarks(40, ['n1', 'n2', 'n3', 'n4'])
    h.clear.mockImplementation(() => {
      h.since = '2026-12-20T10:00:00+00:00'
      return undo
    })
    const { rerender } = render(<HomeScreen />)
    fireEvent.click(within(await newSection()).getByRole('button', { name: 'Mark as seen' }))
    expect(h.clear).toHaveBeenCalledWith(MB2024, 40, '2026-12-20T10:00:00+00:00')
    expect(h.navigate).not.toHaveBeenCalled()
    expect(success).toHaveBeenCalledWith(
      '4 benchmarks marked as seen',
      expect.objectContaining({ action: { label: 'Undo', onClick: undo } }),
    )
    rerender(<HomeScreen />)
    expect(screen.queryByRole('region', { name: 'New benchmarks' })).toBeNull()
  })

  it('leaves out the ones you have sent, and counts without them', async () => {
    newBenchmarks(40, ['n1', 'n2', 'n3', 'n4', 'n5'])
    h.ascents = [
      ascent('a', '2026-12-21T20:00:00Z', { sourceCatalogId: 'n2' }),
      ascent('b', '2026-12-21T20:05:00Z', { sourceCatalogId: 'n3', sent: false }),
    ]
    render(<HomeScreen />)
    const section = await newSection()
    expect(listedNames(section)).toEqual(['Problem n1', 'Problem n3', 'Problem n4'])
    expect(within(section).getByRole('button', { name: 'Show all 4 new benchmarks' })).toBeInTheDocument()
  })

  it('shows no section when you have sent them all', async () => {
    newBenchmarks(40, ['n1'])
    h.ascents = [ascent('a', '2026-12-21T20:00:00Z', { sourceCatalogId: 'n1' })]
    render(<HomeScreen />)
    await act(async () => {})
    expect(screen.queryByRole('region', { name: 'New benchmarks' })).toBeNull()
  })

  it('puts the ones near your top grade first', async () => {
    newBenchmarks(40, ['n1', 'n2', 'n3'])
    h.problems.n1.grade = '6B'
    h.problems.n2.grade = '6B+'
    h.problems.n3.grade = '7A'
    h.ascents = [ascent('a', '2026-12-01T20:00:00Z', { problemGrade: '7A' })]
    render(<HomeScreen />)
    expect(listedNames(await newSection())).toEqual(['Problem n3', 'Problem n2', 'Problem n1'])
  })

  it('waits for the logbook before listing, so sent ones never flash by', async () => {
    newBenchmarks(40, ['n1'])
    h.ascentsStatus = 'loading'
    const { rerender } = render(<HomeScreen />)
    await act(async () => {})
    expect(screen.queryByRole('region', { name: 'New benchmarks' })).toBeNull()
    h.ascentsStatus = 'loaded'
    rerender(<HomeScreen />)
    expect(listedNames(await newSection())).toEqual(['Problem n1'])
  })

  it('lists them signed out too, newest first', async () => {
    h.status = 'signedOut'
    h.ascentsStatus = 'idle'
    newBenchmarks(40, ['n1', 'n2'])
    render(<HomeScreen />)
    expect(listedNames(await newSection())).toEqual(['Problem n1', 'Problem n2'])
  })

  it('is there at once on the way back to Home', async () => {
    newBenchmarks(40, ['n1'])
    const first = render(<HomeScreen />)
    await newSection()
    first.unmount()
    render(<HomeScreen />)
    expect(listedNames(screen.getByRole('region', { name: 'New benchmarks' }))).toEqual(['Problem n1'])
  })

  it('leaves out a benchmark on a hold set that is not on the wall', async () => {
    const { membership } = holdSetContext(boardByLayoutId(MB2024)!.membershipResource, '')
    const spots = Object.entries(membership.membership)
    const [onWall, setId] = spots[0]
    const [offWall] = spots.find(([, id]) => id !== setId)!
    const hold = (spot: string) => ({ c: Number(spot.split('-')[0]), r: Number(spot.split('-')[1]), t: 'hand' })
    setActiveHoldSetsRaw(MB2024, String(setId))
    newBenchmarks(40, ['n1', 'n2'])
    h.problems.n1.holds = [hold(offWall)]
    h.problems.n2.holds = [hold(onWall)]
    render(<HomeScreen />)
    expect(listedNames(await newSection())).toEqual(['Problem n2'])
  })

  it('shows no section when every new benchmark is off the wall, and comes back with the hold set', async () => {
    const { membership } = holdSetContext(boardByLayoutId(MB2024)!.membershipResource, '')
    const spots = Object.entries(membership.membership)
    const [, setId] = spots[0]
    const [offWall, offSetId] = spots.find(([, id]) => id !== setId)!
    setActiveHoldSetsRaw(MB2024, String(setId))
    newBenchmarks(40, ['n1'])
    h.problems.n1.holds = [{ c: Number(offWall.split('-')[0]), r: Number(offWall.split('-')[1]), t: 'hand' }]
    render(<HomeScreen />)
    await act(async () => {})
    expect(screen.queryByRole('region', { name: 'New benchmarks' })).toBeNull()
    act(() => setActiveHoldSetsRaw(MB2024, `${setId},${offSetId}`))
    expect(listedNames(await newSection())).toEqual(['Problem n1'])
  })

  it('fetches a benchmark this device’s catalog does not hold yet, once', async () => {
    newBenchmarks(40, ['n1', 'n2'])
    h.cachedIds = new Set(['n1'])
    h.pullProblems.mockImplementation(async () => {
      h.cachedIds!.add('n2')
      return true
    })
    render(<HomeScreen />)
    const section = await newSection()
    await waitFor(() => expect(listedNames(section)).toEqual(['Problem n1', 'Problem n2']))
    expect(h.pullProblems).toHaveBeenCalledTimes(1)
    expect(h.pullProblems).toHaveBeenCalledWith(['n1', 'n2'])
  })

  it('still lists it when the benchmarks are fetched again while that fetch runs', async () => {
    newBenchmarks(40, ['n1', 'n2'])
    h.cachedIds = new Set(['n1'])
    let arrive = () => {}
    h.pullProblems.mockImplementation(
      () =>
        new Promise((resolve) => {
          arrive = () => {
            h.cachedIds!.add('n2')
            resolve(true)
          }
        }),
    )
    const { rerender } = render(<HomeScreen />)
    const section = await newSection()
    await waitFor(() => expect(h.pullProblems).toHaveBeenCalledTimes(1))
    refetch(40)
    rerender(<HomeScreen />)
    await act(async () => {})
    await act(async () => arrive())
    await waitFor(() => expect(listedNames(section)).toEqual(['Problem n1', 'Problem n2']))
  })

  it('fetches again a problem the catalog holds from before it became a benchmark', async () => {
    newBenchmarks(40, ['n1'])
    h.problems.n1.is_benchmark = false
    h.pullProblems.mockImplementation(async () => {
      h.problems.n1.is_benchmark = true
      return true
    })
    render(<HomeScreen />)
    const section = await newSection()
    expect(await within(section).findByRole('img', { name: 'Benchmark' })).toBeTruthy()
    expect(h.pullProblems).toHaveBeenCalledTimes(1)
  })

  it('offers no "Mark as seen" while one is still on its way, and clears through the newest listed', async () => {
    newBenchmarks(40, ['n1', 'n2'])
    h.cachedIds = new Set(['n1'])
    let arrive = () => {}
    h.pullProblems.mockImplementation(
      () =>
        new Promise((resolve) => {
          arrive = () => resolve(true)
        }),
    )
    render(<HomeScreen />)
    const section = await newSection()
    await waitFor(() => expect(h.pullProblems).toHaveBeenCalled())
    expect(within(section).queryByRole('button', { name: 'Mark as seen' })).toBeNull()
    h.cachedIds.add('n2')
    await act(async () => arrive())
    expect(await within(section).findByRole('button', { name: 'Mark as seen' })).toBeInTheDocument()
  })

  it('leaves out one that is no longer a benchmark, and asks about it once for each fetch', async () => {
    newBenchmarks(40, ['n1', 'n2'])
    h.recent[`${MB2024}:40`][0].createdAt = '2026-12-20T11:11:11+00:00' // an event no other test uses
    h.problems.n1.is_benchmark = false
    const first = render(<HomeScreen />)
    const section = await newSection()
    expect(listedNames(section)).toEqual(['Problem n2'])
    // Asked and answered: the button is there.
    await within(section).findByRole('button', { name: 'Mark as seen' })
    first.unmount()
    render(<HomeScreen />)
    expect(listedNames(await newSection())).toEqual(['Problem n2'])
    await act(async () => {})
    expect(h.pullProblems).toHaveBeenCalledTimes(1)
  })

  it('asks again when the app comes back to the front, when the connection returns, and for another account', async () => {
    const { rerender } = render(<HomeScreen />)
    await act(async () => {})
    expect(h.refreshRecent).toHaveBeenCalledTimes(1)
    act(() => void document.dispatchEvent(new Event('visibilitychange')))
    expect(h.refreshRecent).toHaveBeenCalledTimes(2)
    act(() => void window.dispatchEvent(new Event('online')))
    expect(h.refreshRecent).toHaveBeenCalledTimes(3)
    h.visitor = 'someone-else'
    rerender(<HomeScreen />)
    await act(async () => {})
    expect(h.refreshRecent).toHaveBeenCalledTimes(4)
  })

  it('marks the ones in the active session’s queue', async () => {
    newBenchmarks(40, ['n1', 'n2'])
    h.activeSession = session('s1')
    h.queued = [{ sourceCatalogId: 'n2' }]
    render(<HomeScreen />)
    const section = await newSection()
    expect(within(section).getAllByText('In queue')).toHaveLength(1)
    expect(within(section).getByText('Problem n2').parentElement).toHaveTextContent('In queue')
  })

  it('tries the fetch again after one that could not reach the server', async () => {
    newBenchmarks(40, ['n1', 'n2'])
    h.cachedIds = new Set(['n1'])
    h.pullProblems.mockResolvedValueOnce(false)
    h.pullProblems.mockImplementationOnce(async () => {
      h.cachedIds!.add('n2')
      return true
    })
    const { rerender } = render(<HomeScreen />)
    const section = await newSection()
    await waitFor(() => expect(h.pullProblems).toHaveBeenCalledTimes(1))
    await act(async () => {})
    expect(listedNames(section)).toEqual(['Problem n1'])
    refetch(40)
    rerender(<HomeScreen />)
    await waitFor(() => expect(listedNames(section)).toEqual(['Problem n1', 'Problem n2']))
    expect(h.pullProblems).toHaveBeenCalledTimes(2)
  })

  it('leaves out one the catalog still does not hold after that', async () => {
    newBenchmarks(40, ['n1', 'n2'])
    h.cachedIds = new Set(['n1'])
    render(<HomeScreen />)
    const section = await newSection()
    await waitFor(() => expect(h.pullProblems).toHaveBeenCalledTimes(1))
    await act(async () => {})
    expect(listedNames(section)).toEqual(['Problem n1'])
  })

  it('lists what the catalog holds at once, and drops one the server says is no longer a benchmark', async () => {
    newBenchmarks(40, ['n1', 'n2', 'n3'])
    let arrive = () => {}
    h.pullProblems.mockImplementation(
      () =>
        new Promise((resolve) => {
          arrive = () => {
            h.problems.n1.is_benchmark = false
            h.cachedIds = new Set(['n1', 'n2']) // n3 was retired
            resolve(true)
          }
        }),
    )
    render(<HomeScreen />)
    const section = await newSection()
    expect(listedNames(section)).toEqual(['Problem n1', 'Problem n2', 'Problem n3'])
    await waitFor(() => expect(h.pullProblems).toHaveBeenCalled())
    await act(async () => arrive())
    await waitFor(() => expect(listedNames(section)).toEqual(['Problem n2']))
  })
})

describe('HomeScreen — resume session', () => {
  it('lists sessions to resume with their members’ names', async () => {
    h.liveSessions = [session('s1')]
    h.rosters = { s1: [member('me', 'Paul'), member('a', 'Anna'), member('l', 'Leo')] }
    render(<HomeScreen />)
    expect(await screen.findByRole('heading', { name: 'Resume session' })).toBeInTheDocument()
    const row = screen.getByRole('button', { name: 'Resume Anna, Leo and you' })
    expect(within(row).getByText(boardByLayoutId(MB2024)!.name)).toBeInTheDocument()
  })

  it('names the user "you" on a cold launch, before the sessions store knows their id', async () => {
    h.selfId = null
    h.liveSessions = [session('s1')]
    h.rosters = { s1: [member('me', 'Paul'), member('a', 'Anna')] }
    render(<HomeScreen />)
    expect(await screen.findByRole('button', { name: 'Resume Anna and you' })).toBeInTheDocument()
  })

  it('a busy session shows its name, the climber count and +N', async () => {
    h.liveSessions = [session('s1')]
    h.rosters = { s1: ['me', 'a', 'b', 'c', 'd', 'e', 'f'].map((id) => member(id, id)) }
    render(<HomeScreen />)
    const row = await screen.findByRole('button', { name: 'Resume Tuesday crew' })
    expect(within(row).getByText(`7 climbers · ${boardByLayoutId(MB2024)!.name}`)).toBeInTheDocument()
    expect(within(row).getByText('+4')).toBeInTheDocument()
  })

  it('resumes the tapped session', async () => {
    h.liveSessions = [session('s1')]
    render(<HomeScreen />)
    fireEvent.click(await screen.findByRole('button', { name: 'Resume Tuesday crew' }))
    await waitFor(() => expect(h.navigateToSessionBoard).toHaveBeenCalled())
    expect(h.resumeSession).toHaveBeenCalledWith(h.liveSessions[0])
  })

  it('keeps the row while the tap is checked, reading "Resuming…", then goes to the session', async () => {
    h.liveSessions = [session('s1')]
    let answer!: () => void
    h.resumeGate = new Promise((r) => (answer = r))
    render(<HomeScreen />)
    fireEvent.click(await screen.findByRole('button', { name: 'Resume Tuesday crew' }))
    // The store already holds the session (adopted before the server answers), and Home
    // still shows the row, now pending.
    await waitFor(() => expect(h.activeSession).not.toBeNull())
    expect(screen.getByRole('heading', { name: 'Resume session' })).toBeInTheDocument()
    expect(screen.getByText('Resuming…')).toBeInTheDocument()

    await act(async () => answer())
    expect(h.navigateToSessionBoard).toHaveBeenCalledWith(h.navigate, expect.objectContaining({ id: 's1' }))
    expect(screen.queryByRole('heading', { name: 'Resume session' })).toBeNull()
  })

  it('a session that has ended gives way to "That session has ended."', async () => {
    h.liveSessions = [session('s1')]
    h.resumeResult = { live: false }
    let answer!: () => void
    h.resumeGate = new Promise((r) => (answer = r))
    render(<HomeScreen />)
    fireEvent.click(await screen.findByRole('button', { name: 'Resume Tuesday crew' }))
    await waitFor(() => expect(h.activeSession).not.toBeNull())
    expect(screen.getByText('Resuming…')).toBeInTheDocument()

    await act(async () => answer())
    expect(await screen.findByText('That session has ended.')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Resume Tuesday crew' })).toBeNull()
    expect(h.navigateToSessionBoard).not.toHaveBeenCalled()
  })

  it('hides while a session is active', async () => {
    h.activeSession = session('s0')
    h.liveSessions = [session('s1')]
    render(<HomeScreen />)
    expect(screen.queryByRole('heading', { name: 'Resume session' })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Resume / })).toBeNull()
  })
})

describe('HomeScreen — join a session', () => {
  it('shows the "Join a session" row first, above the board card', async () => {
    render(<HomeScreen />)
    await act(async () => {})
    const join = screen.getByRole('button', { name: /Join a session/ })
    const card = screen.getByRole('button', { name: 'Browse problems' })
    expect(join.compareDocumentPosition(card) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  })

  it('shows it signed out too', () => {
    h.status = 'signedOut'
    render(<HomeScreen />)
    expect(screen.getByRole('button', { name: /Join a session/ })).toBeInTheDocument()
  })

  it('hides it while a session is active', () => {
    h.activeSession = session('s0')
    render(<HomeScreen />)
    expect(screen.queryByRole('button', { name: /Join a session/ })).toBeNull()
  })
})

describe('HomeScreen — last session', () => {
  // Known up front, so the rows are there on the first render.
  beforeEach(() => resolveAngles(['a', 'b', 'c', 'd', 'x', 'old'].map((id) => `p-${id}`)))

  it('leaves out climbs at the board’s other angle', async () => {
    h.ascents = [ascent('low', '2026-12-18T20:00:00Z'), ascent('a', '2026-12-17T20:00:00Z')]
    render(<HomeScreen />)
    await act(async () => {})
    expect(screen.getByRole('button', { name: 'Open Problem a' })).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Open Problem low' })).toBeNull()
  })

  it('says when the other angle has climbs from that day or later, and only then', async () => {
    h.ascents = [
      ascent('low', '2026-12-18T20:00:00Z'),
      ascent('low2', '2026-12-18T19:00:00Z'),
      ascent('low3', '2026-12-01T19:00:00Z'),
      ascent('a', '2026-12-17T20:00:00Z'),
    ]
    const { unmount } = render(<HomeScreen />)
    await act(async () => {})
    expect(screen.getByText(`2 more at 25° · ${lastSessionDay(new Date('2026-12-18T20:00:00Z'))}`)).toBeInTheDocument()
    unmount()
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z'), ascent('low3', '2026-12-01T19:00:00Z')]
    render(<HomeScreen />)
    await act(async () => {})
    expect(screen.getByRole('button', { name: 'Open Problem a' })).toBeInTheDocument()
    expect(screen.queryByText(/more at 25°/)).toBeNull()
  })

  it('names no last session until the angles are known', async () => {
    h.ascents = [
      ascent('late', '2026-12-17T20:00:00Z'),
      ascent('own', '2026-10-01T20:00:00Z', { sourceCatalogId: null }),
    ]
    render(<HomeScreen />)
    expect(screen.queryByRole('heading', { name: /^Last session/ })).toBeNull()
    await act(async () => {})
    expect(screen.getByRole('button', { name: 'Open Problem late' })).toBeInTheDocument()
  })

  it('lists the newest day on this board, at most three climbs', () => {
    h.ascents = [
      ascent('a', '2026-12-17T20:00:00Z', { tries: 1 }),
      ascent('b', '2026-12-17T19:30:00Z', { tries: 3, sent: false }),
      ascent('c', '2026-12-17T19:00:00Z', { tries: 2 }),
      ascent('d', '2026-12-17T18:30:00Z'),
      ascent('old', '2026-12-10T18:00:00Z'),
      ascent('other', '2026-12-18T10:00:00Z', { boardLayoutId: 7 }),
    ]
    render(<HomeScreen />)
    expect(screen.getByRole('heading', { name: /^Last session · / })).toBeInTheDocument()
    const rows = screen.getAllByRole('button', { name: /^Open Problem / })
    expect(rows.map((r) => r.getAttribute('aria-label'))).toEqual([
      'Open Problem a',
      'Open Problem b',
      'Open Problem c',
    ])
    expect(within(rows[0]).getByText('Flash')).toBeInTheDocument()
    expect(within(rows[0]).getByRole('img', { name: 'Sent' })).toBeInTheDocument()
    expect(within(rows[1]).getByText('3 tries')).toBeInTheDocument()
    expect(within(rows[1]).getByText('Attempt')).toBeInTheDocument()
    expect(within(rows[2]).getByText('2 tries')).toBeInTheDocument()
  })

  it('shows the Logbook’s rows without the edit pencil', async () => {
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z')]
    render(<HomeScreen />)
    await act(async () => {})
    expect(screen.getByRole('button', { name: 'Open Problem a' })).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: /^Edit log for / })).toBeNull()
  })

  it('shows no board thumbnail, even with the Logbook’s previews on', async () => {
    localStorage.setItem('showClimbPreviews.logbook', 'true')
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z')]
    h.cachedHolds = []
    render(<HomeScreen />)
    await act(async () => {})
    expect(screen.getByRole('button', { name: 'Open Problem a' }).querySelector('img')).toBeNull()
    localStorage.removeItem('showClimbPreviews.logbook')
  })

  it('"View more" under the rows opens the Logbook', async () => {
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z')]
    render(<HomeScreen />)
    await act(async () => {})
    fireEvent.click(screen.getByRole('button', { name: 'View more' }))
    expect(h.navigate).toHaveBeenLastCalledWith({ to: '/logbook' })
  })

  it('a one-try send of a problem logged on an earlier day reads "Session flash", as in the Logbook', () => {
    h.ascents = [
      ascent('a', '2026-12-17T20:00:00Z', { sourceCatalogId: 'p-x' }),
      ascent('b', '2026-12-10T18:00:00Z', { sourceCatalogId: 'p-x', tries: 4, sent: false }),
    ]
    render(<HomeScreen />)
    expect(within(screen.getByRole('button', { name: 'Open Problem a' })).getByText('Session flash')).toBeInTheDocument()
  })

  it('a climb opens its problem in the Logbook', async () => {
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z')]
    render(<HomeScreen />)
    await act(async () => {})
    fireEvent.click(screen.getByRole('button', { name: 'Open Problem a' }))
    expect(h.navigate).toHaveBeenCalledWith({ to: '/logbook', search: { problem: 'p-a' } })
  })

  it('a climb whose problem is not in this device’s catalog opens the plain Logbook', async () => {
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z'), ascent('b', '2026-12-17T19:00:00Z')]
    h.cachedIds = new Set(['p-b'])
    render(<HomeScreen />)
    await act(async () => {})
    fireEvent.click(screen.getByRole('button', { name: 'Open Problem a' }))
    expect(h.navigate).toHaveBeenLastCalledWith({ to: '/logbook' })
    fireEvent.click(screen.getByRole('button', { name: 'Open Problem b' }))
    expect(h.navigate).toHaveBeenLastCalledWith({ to: '/logbook', search: { problem: 'p-b' } })
  })

  it('before the catalog cache answers, a climb opens the plain Logbook', () => {
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z')]
    render(<HomeScreen />)
    fireEvent.click(screen.getByRole('button', { name: 'Open Problem a' }))
    expect(h.navigate).toHaveBeenLastCalledWith({ to: '/logbook' })
  })

  it('with nothing logged, shows the Logbook’s empty state, which offers the MoonBoard import', () => {
    render(<HomeScreen />)
    expect(screen.getByRole('heading', { name: 'Last session' })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'No logged ascents yet' })).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Import from MoonBoard' }))
    expect(h.navigate).toHaveBeenCalledWith({ to: '/logbook/import' })
  })

  it.each([
    ['the banner shows', { card: 'banner', pending: false }],
    ['a request is open', { card: 'status', pending: false }],
    ['an ending shows', { card: 'ending', pending: false }],
    ['we do not know yet whether a card comes', { card: null, pending: true }],
  ])('leaves the empty state out while %s, but never the climbs', (_name, view) => {
    h.importView = view
    const { unmount } = render(<HomeScreen />)
    expect(screen.queryByRole('heading', { name: 'Last session' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Import from MoonBoard' })).toBeNull()
    unmount()
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z')]
    render(<HomeScreen />)
    expect(screen.getByRole('button', { name: 'Open Problem a' })).toBeInTheDocument()
  })

  it('with climbs only at the other angle, says so under an import card, without a second import button', async () => {
    h.importView = { card: 'ending', pending: false }
    h.ascents = [ascent('low', '2026-12-18T20:00:00Z')]
    render(<HomeScreen />)
    await act(async () => {})
    expect(screen.getByText('You have 1 logged at 25°. Change the board’s angle to see it.')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Import from MoonBoard' })).toBeNull()
  })

  it('with climbs only at the other angle, says so when Home opens and the reload fails', async () => {
    h.ascents = [ascent('low', '2026-12-18T20:00:00Z')]
    h.ascentsStatus = 'loading'
    const { rerender } = render(<HomeScreen />)
    await act(async () => {})
    h.ascentsStatus = 'error'
    rerender(<HomeScreen />)
    expect(screen.getByText('You have 1 logged at 25°. Change the board’s angle to see it.')).toBeInTheDocument()
  })

  it('with climbs only on other boards, the empty state names this board', () => {
    h.ascents = [ascent('other', '2026-12-18T10:00:00Z', { boardLayoutId: 7 })]
    render(<HomeScreen />)
    expect(screen.getByRole('heading', { name: `No ascents on ${boardByLayoutId(MB2024)!.name} at 40°` })).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: /^Open Problem / })).toBeNull()
  })

  it('shows a skeleton while the logbook first loads, then the climbs', () => {
    h.ascentsStatus = 'loading'
    const { rerender } = render(<HomeScreen />)
    expect(screen.getByRole('status', { name: 'Loading last session' })).toBeInTheDocument()
    expect(screen.queryByRole('heading', { name: /^Last session/ })).toBeNull()
    expect(screen.queryByText('No logged ascents yet')).toBeNull()
    h.ascentsStatus = 'loaded'
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z', { sourceCatalogId: null })]
    rerender(<HomeScreen />)
    expect(screen.getByRole('heading', { name: /^Last session/ })).toBeInTheDocument()
    expect(screen.queryByRole('status', { name: 'Loading last session' })).toBeNull()
  })

  it('keeps the empty state while the logbook reloads (every visit to Home reloads it)', () => {
    const { rerender } = render(<HomeScreen />)
    h.ascentsStatus = 'loading'
    rerender(<HomeScreen />)
    expect(screen.getByRole('heading', { name: 'No logged ascents yet' })).toBeInTheDocument()
  })

  it('shows nothing when the logbook fails to load', () => {
    h.ascentsStatus = 'error'
    render(<HomeScreen />)
    expect(screen.queryByText('No logged ascents yet')).toBeNull()
    expect(screen.queryByRole('status', { name: /^Loading/ })).toBeNull()
  })
})

describe('HomeScreen — signed out', () => {
  it('shows a skeleton last session that asks to sign in, and never the logbook', () => {
    h.status = 'signedOut'
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z')]
    render(<HomeScreen />)
    expect(screen.getByRole('heading', { name: 'Last session' })).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Open Problem a' })).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'Sign in' }))
    expect(screen.getByRole('dialog', { name: 'Sign in to start a logbook' })).toBeInTheDocument()
  })

  it('while the import is open to all, one card offers it first and a new logbook second', () => {
    h.status = 'signedOut'
    h.importOpen = true
    render(<HomeScreen />)
    h.importOpen = false
    expect(screen.queryByRole('heading', { name: 'Last session' })).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'Sign in to import' }))
    expect(h.startImport).toHaveBeenCalledTimes(1)
    fireEvent.click(screen.getByRole('button', { name: 'Start a new logbook' }))
    expect(screen.getByRole('dialog', { name: 'Sign in to start a logbook' })).toBeInTheDocument()
  })

  it('signed in, there is no sign-in ask', () => {
    render(<HomeScreen />)
    expect(screen.queryByRole('button', { name: 'Sign in' })).toBeNull()
  })
})

describe('lastSessionDay', () => {
  const now = new Date(2026, 11, 18, 21, 0)
  it('reads today, yesterday, else the date', () => {
    expect(lastSessionDay(new Date(2026, 11, 18, 9, 0), now)).toBe('today')
    expect(lastSessionDay(new Date(2026, 11, 17, 23, 0), now)).toBe('yesterday')
    expect(lastSessionDay(new Date(2026, 11, 10, 18, 0), now)).not.toMatch(/today|yesterday/)
  })
})
