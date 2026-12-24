import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { addBoard, setActiveHoldSetsRaw, setAngle } from '../board/boardStore'
import { boardByLayoutId } from '../board/boards'
import type { Ascent } from '../logbook/ascents'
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
  unseen: {} as Record<string, number>,
  /** Problem ids in this device's catalog cache; null = every id resolves. */
  cachedIds: null as Set<string> | null,
  /** Holds the cached catalog entries carry (a row can only draw a thumbnail with some). */
  cachedHolds: undefined as unknown,
  navigate: vi.fn(),
  markSeen: vi.fn(),
  resumeSession: vi.fn(),
  navigateToSessionBoard: vi.fn(),
  importView: { card: null as string | null, pending: false },
}))
vi.mock('./HomeImport', () => ({ HomeImport: () => null }))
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
  }
})

function setActiveSession(s: unknown) {
  h.activeSession = s
  for (const l of h.sessionListeners) l()
}
vi.mock('../sessions/sessionNav', () => ({
  navigateToSessionBoard: (...a: unknown[]) => h.navigateToSessionBoard(...a),
}))
vi.mock('../sessions/sessionRosters', () => ({ useSessionRosters: () => h.rosters }))
vi.mock('../logbook/ascents', () => ({
  useEnsureAscentsLoaded: () => ({ status: h.ascentsStatus, ascents: h.ascents, error: null }),
}))
vi.mock('../catalog/catalogSync', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  getCatalogProblemsByIds: async (ids: string[]) =>
    new Map(ids.filter((id) => h.cachedIds === null || h.cachedIds.has(id)).map((id) => [id, { source_catalog_id: id, angle: id.startsWith('p-low') ? 25 : 40, holds: h.cachedHolds }])),
}))
vi.mock('../catalog/benchmarkNewsStore', () => ({
  refreshBenchmarkNews: async () => {},
  unseenCount: (layoutId: number, angle: number) => h.unseen[`${layoutId}:${angle}`] ?? 0,
  useBenchmarkNewsVersion: () => 0,
  getWatermark: () => '2026-12-01T00:00:00.000Z',
  markSeen: (...a: unknown[]) => h.markSeen(...a),
}))

vi.mock('../auth/SignInDialog', () => ({
  SignInDialog: ({ open, title }: { open: boolean; title: string }) => (open ? <div role="dialog" aria-label={title} /> : null),
}))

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
  h.unseen = {}
  h.importView = { card: null, pending: false }
  h.navigate.mockClear()
  h.markSeen.mockClear()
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

  it('shows no chip without unseen new benchmarks', () => {
    render(<HomeScreen />)
    expect(screen.queryByRole('button', { name: /new benchmark/ })).toBeNull()
  })

  it('the chip counts the unseen benchmarks at the board’s angle and opens them', () => {
    setAngle(MB2024, 25)
    h.unseen[`${MB2024}:25`] = 3
    render(<HomeScreen />)
    // The chip takes the place of the "Browse problems" line; the card still browses.
    expect(screen.queryByText('Browse problems')).toBeNull()
    expect(screen.getByRole('button', { name: 'Browse problems' })).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'View 3 new benchmarks' }))
    expect(h.navigate).toHaveBeenCalledWith(
      expect.objectContaining({
        to: '/board/$layoutId/catalog',
        search: expect.objectContaining({ newSince: '2026-12-01T00:00:00.000Z', problem: '' }),
      }),
    )
    expect(h.markSeen).toHaveBeenCalledWith(MB2024, 25)
  })

  it('says "1 new benchmark" for one', () => {
    h.unseen[`${MB2024}:40`] = 1
    render(<HomeScreen />)
    expect(screen.getByRole('button', { name: 'View 1 new benchmark' })).toBeInTheDocument()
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
  it('shows the "Join a session" row between the board card and Last session', async () => {
    h.ascents = [ascent('a', '2026-12-17T20:00:00Z')]
    render(<HomeScreen />)
    await act(async () => {})
    const join = screen.getByRole('button', { name: /Join a session/ })
    const card = screen.getByRole('button', { name: 'Browse problems' })
    const last = screen.getByRole('heading', { name: /^Last session/ })
    expect(card.compareDocumentPosition(join) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    expect(join.compareDocumentPosition(last) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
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

  it('shows nothing while the logbook first loads', () => {
    h.ascentsStatus = 'loading'
    render(<HomeScreen />)
    expect(screen.queryByRole('heading', { name: /^Last session/ })).toBeNull()
    expect(screen.queryByText('No logged ascents yet')).toBeNull()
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
