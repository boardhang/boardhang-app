import { act, fireEvent, screen, waitFor, within } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { renderWithRouter } from './test/renderWithRouter'
import {
  activateBoard,
  addBoard,
  getActiveBoardId,
  getActiveHoldSetsRaw,
  getAddedBoardIds,
  getAngle,
  removeBoard,
  setAngle,
} from './board/boardStore'
import { BOARDS, boardByLayoutId } from './board/boards'
import { resetAngleEdited } from './boards/angleEdited'
import { navigateToSessionBoard } from './sessions/sessionNav'
import type { Session } from './sessions/sessionsTypes'
import { catalogNavTarget } from './catalog/catalogNav'
import { resetLastOpened } from './catalog/lastOpenedStore'
import { loadSeed } from './catalog/filterSeed'
import type { CatalogProblem } from './catalog/catalogSync'
import { GYMS_SAVED_KEY, resetGymsStore, type Gym } from './gyms/gymsStore'
import { GYM_REPORTS_DEV_KEY } from './gyms/gymReports'

// Keep the slab deterministic and network-free so route behavior is what's tested.
function problem(id: string, name: string): CatalogProblem {
  return {
    source_catalog_id: id,
    layout_id: 7,
    angle: 40,
    name,
    grade: '6B',
    user_grade: null,
    setter: 'Alice',
    stars: 0,
    repeats: 0,
    is_benchmark: false,
    method: null,
    holds: [{ c: 0, r: 1, t: 'start' }],
  }
}
const SLAB = [problem('a', 'Alpha'), problem('b', 'Bravo'), problem('c', 'Charlie')]

vi.mock('./catalog/useSlab', () => ({
  useSlab: () => ({ problems: SLAB, loading: false, degraded: false, resync: async () => true }),
}))

// No Supabase: the gym list is whatever copy a test puts on the device, and nothing here
// reaches a network. Signed out is what every test in this file assumes anyway. One test
// puts a stand-in client here for the length of a single call (`sb.client`).
const sb = vi.hoisted(() => ({ client: null as unknown }))
vi.mock('./supabase/client', () => ({
  get supabase() {
    return sb.client
  },
  isConfigured: false,
}))

// Signed in, as the pages see it, for the one test that sets it: the real provider with its
// status replaced. There is still no client, so nothing is read or written for the account.
const who = vi.hoisted(() => ({ signedIn: false }))
vi.mock('./auth/AuthProvider', async (importOriginal) => {
  const real = await importOriginal<typeof import('./auth/AuthProvider')>()
  const profile = { id: 'user-1', handle: 'ada', displayName: 'Ada', avatarPath: null, avatarUrl: null, createdAt: null }
  // One object per value of the real one, so a consumer sees a new one only when it changed.
  const signedIn = new WeakMap<object, object>()
  return {
    ...real,
    useAuth: () => {
      const auth = real.useAuth()
      if (!who.signedIn) return auth
      if (!signedIn.has(auth)) signedIn.set(auth, { ...auth, status: 'signedInWithProfile', profile })
      return signedIn.get(auth) as typeof auth
    },
  }
})

beforeEach(() => {
  sb.client = null
  who.signedIn = false
  localStorage.clear()
  // A join page visited signed out leaves its token here for after the sign-in, and a test
  // that is signed in would be taken to it.
  sessionStorage.clear()
  resetGymsStore()
  window.dispatchEvent(new StorageEvent('storage')) // reset the boardStore snapshot
  resetLastOpened() // in-memory session singleton; clear so an open doesn't leak the bar
  resetAngleEdited()
})

// `hidden`: while the boards drawer is open the page behind it is hidden from
// assistive tech, the header's board name included.
const boardName = () => screen.getByRole('button', { name: /, boards$/, hidden: true })
const boardsDrawer = () => within(screen.getByRole('dialog', { name: 'Boards' }))
async function openBoardsDrawer() {
  fireEvent.click(boardName())
  await screen.findByRole('dialog', { name: 'Boards' })
}

describe('bare-/ redirect', () => {
  it('lands on the first-run page at /boards when no boards are added', async () => {
    const { router } = renderWithRouter('/')
    expect(await screen.findByText('Add your first board')).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards')
    expect(screen.getByRole('button', { name: 'Search' })).toBeDisabled()
    // No board yet: the header names none, and the page carries the one add button.
    expect(screen.queryByRole('button', { name: /, boards$/ })).toBeNull()
    expect(screen.getAllByRole('button', { name: 'Add a board' })).toHaveLength(1)
    expect(screen.getByRole('button', { name: /Scan a QR code/ })).toBeInTheDocument()
  })

  it('redirects to the active board catalog once a board is added', async () => {
    addBoard(7)
    renderWithRouter('/')
    // The catalog list renders the mocked slab.
    expect(await screen.findByText('Alpha')).toBeInTheDocument()
    expect(screen.getByRole('textbox', { name: 'Search problems' })).toBeInTheDocument()
  })

  it('lands on the active board, not the most recently added one', async () => {
    addBoard(7)
    addBoard(5) // front of the stored order, but 7 stays active
    const { router } = renderWithRouter('/')
    await screen.findByText('Alpha')
    expect(router.state.location.pathname).toBe('/board/7/catalog')
  })
})

describe('/boards', () => {
  it('redirects to the active board catalog once a board is added', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/boards')
    await screen.findByText('Alpha')
    expect(router.state.location.pathname).toBe('/board/7/catalog')
  })

  it('opens the add flow from the first-run button', async () => {
    const { router } = renderWithRouter('/boards')
    fireEvent.click(await screen.findByRole('button', { name: 'Add a board' }))
    expect(await screen.findByRole('heading', { name: 'Which board?' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/add')
  })
})

describe('the gym map route', () => {
  it('renders at /boards/find with no board added, with the header and bottom bar', async () => {
    const { router } = renderWithRouter('/boards/find')
    expect(await screen.findByRole('heading', { name: 'Find a gym' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/find')
    expect(screen.queryByText('Add your first board')).toBeNull()
    // The shell's bottom bar stays; with no board its Search tab is disabled, as elsewhere.
    expect(screen.getByRole('button', { name: 'Search' })).toBeDisabled()
  })

  it('stays put with a board added too: the /boards redirect does not run for it', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/boards/find')
    expect(await screen.findByRole('heading', { name: 'Find a gym' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/find')
  })

  it('opens from the first-run page\'s link', async () => {
    const { router } = renderWithRouter('/boards')
    fireEvent.click(await screen.findByRole('button', { name: 'Find a gym with a MoonBoard' }))
    expect(await screen.findByRole('heading', { name: 'Find a gym' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/find')
  })
})

describe('bottom bar', () => {
  it('has no Boards tab, on the catalog or off it', async () => {
    addBoard(7)
    renderWithRouter('/board/7/catalog')
    await screen.findByText('Alpha')
    const nav = () => within(screen.getByRole('navigation', { name: 'Primary' }))
    expect(nav().queryByRole('button', { name: 'Boards' })).toBeNull()
    fireEvent.click(nav().getByRole('button', { name: 'Logbook' }))
    await screen.findByRole('heading', { name: 'Logbook' })
    expect(nav().queryByRole('button', { name: 'Boards' })).toBeNull()
    expect(await nav().findByRole('button', { name: 'Search' })).toBeInTheDocument()
  })

  it('on the catalog shows only the tab last visited, Logbook to begin with', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/board/7/catalog')
    await screen.findByText('Alpha')
    const nav = () => within(screen.getByRole('navigation', { name: 'Primary' }))
    const tabs = () =>
      nav()
        .getAllByRole('button')
        .map((b) => b.textContent)
    const path = (p: string) => waitFor(() => expect(router.state.location.pathname).toBe(p))
    expect(tabs()).toEqual(['Logbook'])

    fireEvent.click(nav().getByRole('button', { name: 'Logbook' }))
    await path('/logbook')
    fireEvent.click(await nav().findByRole('button', { name: 'Settings' }))
    await path('/settings')
    fireEvent.click(await nav().findByRole('button', { name: 'Search' }))
    await path('/board/7/catalog')
    await waitFor(() => expect(tabs()).toEqual(['Settings']))
  })

  it.each(['/boards', '/boards/add', '/boards/add/5', '/session/join/abc'])(
    'highlights no tab on %s',
    async (path) => {
      const { router } = renderWithRouter(path)
      await waitFor(() => expect(router.state.status).toBe('idle'))
      const nav = within(screen.getByRole('navigation', { name: 'Primary' }))
      for (const b of nav.getAllByRole('button')) expect(b).not.toHaveAttribute('aria-current')
    },
  )
})

describe('catalog route guards', () => {
  it('bounces an unknown board id to the active board catalog', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/board/999/catalog')
    await screen.findByText('Alpha')
    expect(router.state.location.pathname).toBe('/board/7/catalog')
  })

  it('bounces an unknown board id to the first-run page when no board is added', async () => {
    const { router } = renderWithRouter('/board/999/catalog')
    expect(await screen.findByText('Add your first board')).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards')
  })

  it('previews a registry-valid but un-added board (does not bounce)', async () => {
    addBoard(7) // board 5 is valid but NOT added
    renderWithRouter('/board/5/catalog')
    expect(await screen.findByText('Add this board')).toBeInTheDocument()
    // Still browsable — the slab renders behind the preview banner.
    expect(screen.getByText('Alpha')).toBeInTheDocument()
  })

  it('adds the previewed board from the banner CTA and clears the banner', async () => {
    addBoard(7)
    renderWithRouter('/board/5/catalog')
    fireEvent.click(await screen.findByRole('button', { name: 'Add this board' }))
    await waitFor(() => expect(getAddedBoardIds()).toContain(5))
    expect(screen.queryByText('Add this board')).toBeNull()
  })
})

describe('settings route', () => {
  it('renders the Settings screen with the appearance toggle', async () => {
    renderWithRouter('/settings')
    expect(await screen.findByRole('heading', { name: 'Settings' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'System' })).toBeInTheDocument()
  })
})

describe('URL is the source of truth', () => {
  it('seeds the search field from ?q on a deep link', async () => {
    addBoard(7)
    renderWithRouter('/board/7/catalog?q=crimp')
    const field = await screen.findByRole('textbox', { name: 'Search problems' })
    expect(field).toHaveValue('crimp')
  })

  it('opens a deep-linked problem drawer', async () => {
    addBoard(7)
    renderWithRouter('/board/7/catalog?problem=b')
    // ProblemDetail renders the problem's name as a heading (uppercased via CSS).
    expect(await screen.findByRole('heading', { name: 'Bravo' })).toBeInTheDocument()
  })

  it('writes a filter change to the URL and through to the cold-launch seed', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/board/7/catalog')
    await screen.findByText('Alpha')

    // Open the filter sheet and toggle Benchmarks.
    fireEvent.click(screen.getByRole('button', { name: 'Filters' }))
    fireEvent.click(await screen.findByRole('button', { name: 'Benchmarks' }))

    await waitFor(() => expect(router.state.location.search).toMatchObject({ bench: 1 }))
    // Written through to the seed so a cold launch reproduces it.
    expect(loadSeed(7, 40).benchmarkOnly).toBe(true)
  })

  it('mirrors a deep-linked ?angle back into boardStore', async () => {
    addBoard(5) // board 5 supports [40, 25]
    renderWithRouter('/board/5/catalog?angle=25')
    await screen.findByText('Alpha')
    await waitFor(() => expect(getAngle(boardByLayoutId(5)!)).toBe(25))
  })
})

describe('search field <-> URL sync', () => {
  it('does not strand a half-typed query when switching boards mid-debounce', async () => {
    addBoard(7)
    renderWithRouter('/board/7/catalog')
    await screen.findByText('Alpha')

    // Type without waiting for the 250ms debounce to write ?q.
    const field = screen.getByRole('textbox', { name: 'Search problems' })
    fireEvent.change(field, { target: { value: 'carafes' } })
    expect(field).toHaveValue('carafes')

    // Leave the catalog before the debounce fires, then come back. AppLayout is the
    // persistent root, so its field state survives — it must resync to the URL (empty
    // ?q) rather than showing a query the list isn't actually filtered by.
    fireEvent.click(screen.getByRole('button', { name: 'Logbook' }))
    await screen.findByRole('button', { name: 'Search' })
    fireEvent.click(screen.getByRole('button', { name: 'Search' }))

    const back = await screen.findByRole('textbox', { name: 'Search problems' })
    expect(back).toHaveValue('')
  })
})

describe('drawer history semantics', () => {
  it('Back closes a push-opened drawer without exiting the catalog', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/board/7/catalog')
    await screen.findByText('Alpha')

    // Open a problem (push).
    fireEvent.click(screen.getByText('Bravo'))
    expect(await screen.findByRole('heading', { name: 'Bravo' })).toBeInTheDocument()
    expect(router.state.location.search).toMatchObject({ problem: 'b' })

    // Back closes the drawer (removes ?problem) and stays on the catalog.
    router.history.back()
    await waitFor(() => expect(router.state.location.search).not.toHaveProperty('problem'))
    expect(router.state.location.pathname).toBe('/board/7/catalog')
  })

  it('pages a cold deep-linked problem across the filtered list (no recents session)', async () => {
    addBoard(7)
    renderWithRouter('/board/7/catalog?problem=a')
    // No recents interaction → pagerStack is null → the pager domain is `displayed`.
    expect(await screen.findByRole('heading', { name: 'Alpha' })).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Next problem' }))
    expect(await screen.findByRole('heading', { name: 'Bravo' })).toBeInTheDocument()
  })

  it('pages with replace so a single Back returns to the catalog, not prior problems', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/board/7/catalog')
    await screen.findByText('Alpha')

    // Open the first problem (push), then page forward twice (each a replace).
    fireEvent.click(screen.getByText('Alpha'))
    await screen.findByRole('heading', { name: 'Alpha' })
    fireEvent.click(screen.getByRole('button', { name: 'Next problem' }))
    expect(await screen.findByRole('heading', { name: 'Bravo' })).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Next problem' }))
    expect(await screen.findByRole('heading', { name: 'Charlie' })).toBeInTheDocument()

    // One Back skips the replaced pages and lands on the clean catalog entry.
    router.history.back()
    await waitFor(() => expect(router.state.location.search).not.toHaveProperty('problem'))
    expect(router.state.location.pathname).toBe('/board/7/catalog')
  })
})

describe('lists routes', () => {
  it('renders the lists index at /lists and marks the Lists tab current', async () => {
    renderWithRouter('/lists')
    expect(await screen.findByTestId('lists-screen')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Lists' })).toHaveAttribute('aria-current', 'page')
  })

  it('renders the detail screen for a deep-linked /lists/$listId', async () => {
    renderWithRouter('/lists/abc')
    expect(await screen.findByTestId('list-detail-screen')).toBeInTheDocument()
    // Lists tab stays current on the detail sub-route.
    expect(screen.getByRole('button', { name: 'Lists' })).toHaveAttribute('aria-current', 'page')
  })

  it('routes /lists while signed out (the screen owns the sign-in prompt)', async () => {
    renderWithRouter('/lists')
    expect(await screen.findByTestId('lists-screen')).toBeInTheDocument()
  })
})

// ── Boards: the header name, the drawer, and the add / edit pages ────────────────

const session = (boardLayoutId: number): Session => ({
  id: 'S1',
  name: 'Crew',
  ownerId: 'me',
  boardLayoutId,
  createdAt: '2026-07-20T00:00:00Z',
  updatedAt: '2026-07-20T00:00:00Z',
  expiresAt: '2026-07-21T00:00:00Z',
  deleted: false,
  litProblemId: null,
  litBy: null,
  litAt: null,
})

const tileNames = () =>
  boardsDrawer()
    .getAllByRole('button', { name: /^(Browse|Switch to) / })
    .map((t) => t.getAttribute('aria-label')!.replace(/^(Browse|Switch to) /, ''))

describe('header board name', () => {
  it('names the active board on every screen, add and edit pages included', async () => {
    addBoard(3)
    addBoard(7) // 3 stays active
    const { router } = renderWithRouter('/settings')
    await screen.findByRole('heading', { name: 'Settings' })
    expect(boardName()).toHaveTextContent('MoonBoard 2024')

    await act(() => router.navigate({ to: '/boards/add' }))
    await screen.findByRole('heading', { name: 'Which board?' })
    expect(boardName()).toHaveTextContent('MoonBoard 2024')

    // Editing another board: the header still names the active one.
    await act(() => router.navigate({ to: '/boards/$layoutId/edit', params: { layoutId: '7' } }))
    await screen.findByRole('heading', { name: 'Edit Mini MoonBoard 2025' })
    expect(boardName()).toHaveTextContent('MoonBoard 2024')
  })

  it('keeps naming the active board on the preview of a board that is not added', async () => {
    addBoard(7)
    renderWithRouter('/board/5/catalog')
    await screen.findByText('Add this board')
    expect(boardName()).toHaveTextContent('Mini MoonBoard 2025')
    expect(getActiveBoardId()).toBe(7)
    expect(getAddedBoardIds()).toEqual([7])
  })
})

describe('the catalog and the active board stay in step', () => {
  it('AE1: switching boards from the drawer on a non-catalog screen stays on that screen', async () => {
    addBoard(3)
    addBoard(7) // 3 active
    const { router } = renderWithRouter('/settings')
    await screen.findByRole('heading', { name: 'Settings' })
    await openBoardsDrawer()
    const before = tileNames()

    fireEvent.click(boardsDrawer().getByRole('button', { name: 'Switch to Mini MoonBoard 2025' }))

    expect(
      boardsDrawer().getByRole('button', { name: 'Browse Mini MoonBoard 2025' }),
    ).toHaveAttribute('aria-current', 'true')
    expect(boardName()).toHaveTextContent('Mini MoonBoard 2025')
    expect(tileNames()).toEqual(before)
    await waitFor(() => expect(router.state.status).toBe('idle'))
    expect(router.state.location.pathname).toBe('/settings')
    expect(screen.getByRole('dialog', { name: 'Boards' })).toBeInTheDocument()
  })

  it('AE2: switching boards from the drawer on a catalog swaps the catalog behind it', async () => {
    addBoard(3)
    addBoard(7) // 3 active
    const { router, history } = renderWithRouter('/board/3/catalog')
    await screen.findByText('Alpha')
    const entries = history.length
    await openBoardsDrawer()

    fireEvent.click(boardsDrawer().getByRole('button', { name: 'Switch to Mini MoonBoard 2025' }))

    await waitFor(() => expect(router.state.location.pathname).toBe('/board/7/catalog'))
    expect(history.length).toBe(entries) // the entry was swapped, none added
    expect(screen.getByRole('dialog', { name: 'Boards' })).toBeInTheDocument() // still open
    expect(getActiveBoardId()).toBe(7)
  })

  it('tapping the active tile closes the drawer and shows its catalog', async () => {
    addBoard(3)
    const { router } = renderWithRouter('/settings')
    await screen.findByRole('heading', { name: 'Settings' })
    await openBoardsDrawer()
    fireEvent.click(boardsDrawer().getByRole('button', { name: 'Browse MoonBoard 2024' }))
    await waitFor(() => expect(router.state.location.pathname).toBe('/board/3/catalog'))
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Boards' })).toBeNull())
  })

  it('a catalog URL for an added, inactive board makes that board active', async () => {
    addBoard(7)
    addBoard(5) // 7 active
    const { router } = renderWithRouter('/board/5/catalog?problem=b')
    await screen.findByRole('heading', { name: 'Bravo' })
    await waitFor(() => expect(getActiveBoardId()).toBe(5))
    expect(boardName()).toHaveTextContent('MoonBoard Masters 2019')
    // The link is left as it was: same board, same open problem.
    expect(router.state.location.pathname).toBe('/board/5/catalog')
    expect(router.state.location.search).toMatchObject({ problem: 'b' })
  })

  it('browser Back onto another board’s catalog makes that board active', async () => {
    addBoard(3)
    addBoard(7) // 3 active
    const { router } = renderWithRouter('/board/3/catalog')
    await screen.findByText('Alpha')
    await act(() => router.navigate(catalogNavTarget(boardByLayoutId(7)!)))
    await waitFor(() => expect(getActiveBoardId()).toBe(7))

    act(() => router.history.back())
    await waitFor(() => expect(router.state.location.pathname).toBe('/board/3/catalog'))
    await waitFor(() => expect(getActiveBoardId()).toBe(3))
    expect(boardName()).toHaveTextContent('MoonBoard 2024')
  })

  it('adding the previewed board as the first board keeps the URL’s search params', async () => {
    const { router } = renderWithRouter('/board/5/catalog?q=crimp&problem=b')
    // `hidden`: the open problem drawer hides the page behind it from assistive tech.
    fireEvent.click(await screen.findByRole('button', { name: 'Add this board', hidden: true }))
    await waitFor(() => expect(getActiveBoardId()).toBe(5))
    await waitFor(() => expect(boardName()).toHaveTextContent('MoonBoard Masters 2019'))
    await waitFor(() => expect(router.state.status).toBe('idle'))
    expect(router.state.location.pathname).toBe('/board/5/catalog')
    expect(router.state.location.search).toMatchObject({ q: 'crimp', problem: 'b' })
  })

  it('adding the previewed board beside another makes it active and keeps the params', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/board/5/catalog?q=crimp')
    fireEvent.click(await screen.findByRole('button', { name: 'Add this board' }))
    await waitFor(() => expect(getActiveBoardId()).toBe(5))
    await waitFor(() => expect(router.state.status).toBe('idle'))
    expect(router.state.location.pathname).toBe('/board/5/catalog')
    expect(router.state.location.search).toMatchObject({ q: 'crimp' })
  })

  it('resuming a session from another board’s catalog produces one navigation', async () => {
    addBoard(3)
    addBoard(7) // 3 active
    const { router, history } = renderWithRouter('/board/3/catalog')
    await screen.findByText('Alpha')
    const entries = history.length

    // What a resume does: activate the session's board and navigate to its catalog.
    act(() => navigateToSessionBoard(router.navigate, session(7)))

    await waitFor(() => expect(router.state.location.pathname).toBe('/board/7/catalog'))
    await waitFor(() => expect(router.state.status).toBe('idle'))
    expect(history.length).toBe(entries + 1) // exactly one new entry
    act(() => router.history.back())
    await waitFor(() => expect(router.state.location.pathname).toBe('/board/3/catalog'))
  })

  it('removing the active board while on its catalog moves to the next board’s catalog', async () => {
    addBoard(7)
    addBoard(3)
    activateBoard(3)
    const { router, history } = renderWithRouter('/board/3/catalog')
    await screen.findByText('Alpha')
    const entries = history.length

    act(() => removeBoard(3)) // as another tab would

    await waitFor(() => expect(router.state.location.pathname).toBe('/board/7/catalog'))
    expect(history.length).toBe(entries)
    expect(boardName()).toHaveTextContent('Mini MoonBoard 2025')
  })

  it('switching boards while previewing an un-added board moves to the new active board', async () => {
    addBoard(3)
    addBoard(7) // 3 active
    const { router } = renderWithRouter('/board/5/catalog')
    await screen.findByText('Add this board')
    expect(getActiveBoardId()).toBe(3) // showing a preview activates nothing

    act(() => activateBoard(7))

    await waitFor(() => expect(router.state.location.pathname).toBe('/board/7/catalog'))
    expect(getAddedBoardIds()).not.toContain(5)
  })

  it('starts the catalog screen fresh when the board changes in place', async () => {
    addBoard(3)
    addBoard(7) // 3 active
    renderWithRouter('/board/3/catalog')
    await screen.findByText('Alpha')
    // Screen-local state: the open filter sheet.
    fireEvent.click(screen.getByRole('button', { name: 'Filters' }))
    await screen.findByRole('dialog')

    act(() => activateBoard(7))

    // A remount drops it; a reused screen would carry it (and the old slab) over.
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
  })

  it('does not navigate when the active board changes off the catalog', async () => {
    addBoard(3)
    addBoard(7)
    const { router } = renderWithRouter('/settings')
    await screen.findByRole('heading', { name: 'Settings' })
    act(() => activateBoard(7))
    await waitFor(() => expect(router.state.status).toBe('idle'))
    expect(router.state.location.pathname).toBe('/settings')
  })
})

describe('adding a board', () => {
  it('adds a board end to end and lands on its catalog', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/boards/add')
    fireEvent.click((await screen.findByText('MoonBoard Masters 2019')).closest('button')!)
    expect(await screen.findByRole('heading', { name: 'How is it set up?' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/add/5')

    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    fireEvent.click(screen.getByRole('button', { name: 'Hold Set A' }))
    expect(screen.getByText('25° · 5 of 6 hold sets')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Add board' }))

    await screen.findByText('Alpha')
    expect(router.state.location.pathname).toBe('/board/5/catalog')
    expect(router.state.location.search).toMatchObject({ angle: 25 })
    expect(getAddedBoardIds()).toEqual([5, 7])
    expect(getActiveBoardId()).toBe(5)
    expect(getAngle(boardByLayoutId(5)!)).toBe(25)
    expect(getActiveHoldSetsRaw(5)).toBe('18|19|21|22|23')
    expect(boardName()).toHaveTextContent('MoonBoard Masters 2019')
    // The docked bar belongs to step 2 only.
    expect(screen.queryByRole('button', { name: 'Add board' })).toBeNull()

    // Back from the catalog does not re-enter the finished step 2.
    act(() => router.history.back())
    await waitFor(() => expect(router.state.location.pathname).toBe('/boards/add'))
  })

  it('AE3: tapping an added board in step 1 opens its edit page, adding no second copy', async () => {
    addBoard(3)
    const { router } = renderWithRouter('/boards/add')
    fireEvent.click((await screen.findByText('You have this one')).closest('button')!)
    expect(await screen.findByRole('heading', { name: 'Edit MoonBoard 2024' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/3/edit')
    expect(getAddedBoardIds()).toEqual([3])
  })

  it('AE4: going back from step 2 returns to step 1 and adds nothing', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/boards/add')
    fireEvent.click((await screen.findByText('MoonBoard Masters 2019')).closest('button')!)
    await screen.findByRole('heading', { name: 'How is it set up?' })
    fireEvent.click(screen.getByRole('button', { name: '25°' }))

    fireEvent.click(screen.getByRole('button', { name: 'Back' }))
    expect(await screen.findByRole('heading', { name: 'Which board?' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/add')

    await openBoardsDrawer()
    expect(tileNames()).toEqual(['Mini MoonBoard 2025'])
    expect(getAddedBoardIds()).toEqual([7])
    expect(getAngle(boardByLayoutId(5)!)).toBe(40)
  })

  it('redirects an unknown layout id in the step-2 URL to step 1', async () => {
    const { router } = renderWithRouter('/boards/add/999')
    expect(await screen.findByRole('heading', { name: 'Which board?' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/add')
  })

  it('redirects step 2 for an already-added board to its edit page', async () => {
    addBoard(3)
    const { router } = renderWithRouter('/boards/add/3')
    expect(await screen.findByRole('heading', { name: 'Edit MoonBoard 2024' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/3/edit')
  })

  it('AE6: with every registry board added the drawer has no add tile', async () => {
    for (const b of BOARDS) addBoard(b.layoutId)
    renderWithRouter('/settings')
    await screen.findByRole('heading', { name: 'Settings' })
    await openBoardsDrawer()
    expect(tileNames()).toHaveLength(6)
    expect(boardsDrawer().queryByRole('button', { name: 'Add a board' })).toBeNull()
  })
})

describe('adding a board at a gym', () => {
  const IKSU: Gym = { id: 'gym-0295', name: 'IKSU Sport', city: 'Umeå', country: 'Sweden', lat: 63.818, lng: 20.318 }
  const KARBIN: Gym = {
    id: 'gym-0002',
    name: 'Karbin',
    city: 'Stockholm',
    country: 'Sweden',
    lat: 59.34,
    lng: 18.05,
    boards: [{ layoutId: 3, angle: 25, boardName: 'MoonBoard 2024' }],
  }
  const GYM_ROW = 'Is this board at a gym? (optional)'
  // `hidden`: while a sheet is open the page behind it is hidden from assistive tech.
  const gymRow = () => within(screen.getByRole('group', { name: GYM_ROW, hidden: true }))
  const chosen = (gym: Gym) =>
    gymRow().getByRole('button', { name: `${gym.name}, ${gym.city}, ${gym.country}. Change gym`, hidden: true })

  beforeEach(() => {
    // The gym list, as this device last read it.
    localStorage.setItem(GYMS_SAVED_KEY, JSON.stringify({ v: 2, gyms: [IKSU, KARBIN] }))
    // jsdom's real history traversal is async and would fire stray popstates into later tests.
    const back = vi.spyOn(window.history, 'back').mockImplementation(() => {})
    return () => {
      back.mockRestore()
      window.history.replaceState({}, '')
    }
  })

  it('carries ?gym from step 1 to step 2, where the row starts on that gym', async () => {
    const { router } = renderWithRouter('/boards/add?gym=gym-0295')
    fireEvent.click((await screen.findByText('MoonBoard Masters 2019')).closest('button')!)
    expect(await screen.findByRole('heading', { name: 'How is it set up?' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/add/5')
    expect(router.state.location.search).toEqual({ gym: 'gym-0295' })
    expect(screen.getByText('2 of 2')).toBeInTheDocument()
    expect(chosen(IKSU)).toBeInTheDocument()
    expect(getAddedBoardIds()).toEqual([]) // nothing is saved yet
  })

  it('shows no gym for an id that is not on the list', async () => {
    renderWithRouter('/boards/add/5?gym=gym-9999')
    await screen.findByRole('heading', { name: 'How is it set up?' })
    expect(gymRow().getByRole('button', { name: 'Choose a gym' })).toBeInTheDocument()
  })

  it('keeps the plain add flow’s URLs clean', async () => {
    const { router } = renderWithRouter('/boards/add')
    fireEvent.click((await screen.findByText('MoonBoard Masters 2019')).closest('button')!)
    await screen.findByRole('heading', { name: 'How is it set up?' })
    expect(router.state.location.href).toBe('/boards/add/5')
    expect(gymRow().getByRole('button', { name: 'Choose a gym' })).toBeInTheDocument()
  })

  it('"I climb here" on an unconfirmed gym’s sheet opens step 1 with that gym chosen', async () => {
    const { router } = renderWithRouter('/boards/find?gym=gym-0295')
    await screen.findByRole('dialog', { name: 'IKSU Sport' })
    fireEvent.click(screen.getByRole('button', { name: 'I climb here' }))
    expect(await screen.findByRole('heading', { name: 'Which board?' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/add')
    expect(router.state.location.search).toEqual({ gym: 'gym-0295' })
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'IKSU Sport' })).toBeNull())
  })

  it('a confirmed gym’s sheet has no "I climb here"', async () => {
    renderWithRouter('/boards/find?gym=gym-0002')
    await screen.findByRole('dialog', { name: 'Karbin' })
    expect(screen.getByRole('button', { name: 'Open this board' })).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'I climb here' })).toBeNull()
  })

  it('adds the board and opens its catalog, with no message when the report was not sent', async () => {
    // Off the production host with the developer flag unset, nothing is sent: the report
    // ends as "unavailable".
    const { router } = renderWithRouter('/boards/add/5?gym=gym-0295')
    await screen.findByRole('heading', { name: 'How is it set up?' })
    expect(chosen(IKSU)).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Add board' }))

    await screen.findByText('Alpha')
    expect(router.state.location.pathname).toBe('/board/5/catalog')
    expect(getAddedBoardIds()).toEqual([5])
    expect(getActiveBoardId()).toBe(5)
    // Long enough for the answer, which comes without a network, to have shown a message.
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 50))
    })
    expect(screen.queryByText(/not sent/)).toBeNull()
    expect(screen.queryByRole('button', { name: 'See it' })).toBeNull()
    expect(router.state.location.pathname).toBe('/board/5/catalog')
  })

  it('after a report that was taken, "See it" on the message opens the gym on the map', async () => {
    localStorage.setItem(GYM_REPORTS_DEV_KEY, '1') // sending is off outside production without it
    const calls: { fn: string; args: Record<string, unknown> }[] = []
    const { router } = renderWithRouter('/boards/add/5?gym=gym-0295')
    await screen.findByRole('heading', { name: 'How is it set up?' })
    expect(chosen(IKSU)).toBeInTheDocument()
    // A database that takes the report. It is there for this one call only, so that
    // nothing else on the page finds a client.
    sb.client = {
      rpc: (fn: string, args: Record<string, unknown>) => ({
        abortSignal: async () => {
          calls.push({ fn, args })
          sb.client = null
          return {
            data: {
              result: 'applied',
              state: 'reported',
              boards: [{ layout_id: 5, angle: 40, hold_sets: null, state: 'reported' }],
            },
            error: null,
          }
        },
      }),
    }
    fireEvent.click(screen.getByRole('button', { name: 'Add board' }))

    await screen.findByText('Alpha')
    expect(router.state.location.pathname).toBe('/board/5/catalog')
    await waitFor(() => expect(calls).toHaveLength(1))
    expect(calls[0]).toMatchObject({ fn: 'report_gym_setup', args: { p_gym_id: 'gym-0295', p_layout_id: 5 } })
    expect(await screen.findByText('Thanks. Other climbers can now find this board at IKSU Sport.')).toBeInTheDocument()
    // The message does not move the page by itself.
    expect(router.state.location.pathname).toBe('/board/5/catalog')

    fireEvent.click(screen.getByRole('button', { name: 'See it' }))
    await waitFor(() => expect(router.state.location.pathname).toBe('/boards/find'))
    expect(router.state.location.search).toMatchObject({ gym: 'gym-0295' })
    // The gym's sheet, with the board this device just reported.
    const sheet = await screen.findByRole('dialog', { name: 'IKSU Sport' })
    expect(sheet).toHaveTextContent('MoonBoard Masters 2019')
    expect(sheet).toHaveTextContent('Reported by a climber')
    expect(within(sheet).getByRole('button', { name: 'Open this board' })).toBeInTheDocument()
  })

  it('signed in, a board the gym does not list is added to it, and "See it" shows the gym with both', async () => {
    localStorage.setItem(GYM_REPORTS_DEV_KEY, '1')
    who.signedIn = true
    const calls: { fn: string; args: Record<string, unknown> }[] = []
    const { router } = renderWithRouter('/boards/add/5?gym=gym-0002')
    await screen.findByRole('heading', { name: 'How is it set up?' })
    expect(chosen(KARBIN)).toBeInTheDocument()
    expect(gymRow().getByText('Listed with MoonBoard 2024 at 25°')).toBeInTheDocument()
    expect(gymRow().getByText('Your board will be added to this gym, shown as reported by a climber.')).toBeInTheDocument()
    expect(gymRow().queryByRole('checkbox', { hidden: true })).toBeNull()
    // A database that adds the board, there for this one call only.
    sb.client = {
      rpc: (fn: string, args: Record<string, unknown>) => ({
        abortSignal: async () => {
          calls.push({ fn, args })
          sb.client = null
          return {
            data: {
              result: 'applied',
              state: 'confirmed',
              boards: [
                { layout_id: 3, angle: 25, hold_sets: null, state: 'confirmed' },
                { layout_id: 5, angle: 40, hold_sets: null, state: 'reported' },
              ],
            },
            error: null,
          }
        },
      }),
    }
    fireEvent.click(screen.getByRole('button', { name: 'Add board' }))

    await screen.findByText('Alpha')
    expect(router.state.location.pathname).toBe('/board/5/catalog')
    await waitFor(() => expect(calls).toHaveLength(1))
    expect(calls[0]).toMatchObject({
      fn: 'report_gym_setup',
      args: { p_gym_id: 'gym-0002', p_layout_id: 5, p_angle: 40, p_hold_sets: null },
    })
    expect(await screen.findByText('Thanks. Other climbers can now find this board at Karbin.')).toBeInTheDocument()

    fireEvent.click(screen.getByRole('button', { name: 'See it' }))
    await waitFor(() => expect(router.state.location.pathname).toBe('/boards/find'))
    expect(router.state.location.search).toMatchObject({ gym: 'gym-0002' })
    // The gym's sheet, with the board it had and the one this climber added.
    const sheet = await screen.findByRole('dialog', { name: 'Karbin' })
    expect(within(sheet).getByRole('button', { name: 'Open this board: MoonBoard 2024 at 25°' })).toBeInTheDocument()
    expect(within(sheet).getByRole('button', { name: 'Open this board: MoonBoard Masters 2019 at 40°' })).toBeInTheDocument()
    expect(within(sheet).getAllByText('Reported by a climber')).toHaveLength(1)
  })

  it('signed out, the same gym offers sign-in and a box to tick, which sends a flag and no report', async () => {
    localStorage.setItem(GYM_REPORTS_DEV_KEY, '1')
    const calls: { fn: string; args: Record<string, unknown> }[] = []
    const { router } = renderWithRouter('/boards/add/5?gym=gym-0002')
    await screen.findByRole('heading', { name: 'How is it set up?' })
    expect(gymRow().getByText('Listed with MoonBoard 2024 at 25°')).toBeInTheDocument()
    expect(gymRow().getByRole('button', { name: 'Sign in to add yours' })).toBeInTheDocument()
    expect(gymRow().queryByText(/Your board will be added/)).toBeNull()
    fireEvent.click(gymRow().getByRole('checkbox', { name: 'Tell Boardhang this gym also has this board' }))
    sb.client = {
      rpc: (fn: string, args: Record<string, unknown>) => ({
        abortSignal: async () => {
          calls.push({ fn, args })
          sb.client = null
          return { data: { result: 'sent' }, error: null }
        },
      }),
    }
    fireEvent.click(screen.getByRole('button', { name: 'Add board' }))

    await screen.findByText('Alpha')
    expect(router.state.location.pathname).toBe('/board/5/catalog')
    expect(getAddedBoardIds()).toEqual([5])
    await waitFor(() => expect(calls).toHaveLength(1))
    expect(calls[0]).toMatchObject({
      fn: 'flag_gym_setup',
      args: {
        p_gym_id: 'gym-0002',
        p_layout_id: 5,
        p_angle: 40,
        p_note: 'This gym also has this board.',
        p_about_layout_id: null,
        p_about_angle: null,
      },
    })
    expect(await screen.findByText("Thanks. We'll check Karbin.")).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'See it' })).toBeNull()
  })

  it('"Sign in to add yours" opens the sign-in over step 2, which keeps its gym', async () => {
    renderWithRouter('/boards/add/5?gym=gym-0002')
    await screen.findByRole('heading', { name: 'How is it set up?' })
    fireEvent.click(gymRow().getByRole('button', { name: 'Sign in to add yours' }))
    expect(await screen.findByRole('dialog', { name: 'Sign in to add your board' })).toBeInTheDocument()
    expect(chosen(KARBIN)).toBeInTheDocument()
    expect(getAddedBoardIds()).toEqual([])
  })

  it('Back closes the gym picker and stays on step 2', async () => {
    const { router } = renderWithRouter('/boards/add/5')
    await screen.findByRole('heading', { name: 'How is it set up?' })
    fireEvent.click(gymRow().getByRole('button', { name: 'Choose a gym' }))
    await screen.findByRole('dialog', { name: 'Which gym?' })
    expect(window.history.state?.gymPicker).toBe(true)

    act(() => {
      // jsdom's history traversal is async; replace+dispatch models the browser's Back.
      window.history.replaceState({}, '')
      window.dispatchEvent(new PopStateEvent('popstate'))
    })
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Which gym?' })).toBeNull())
    expect(router.state.location.pathname).toBe('/boards/add/5')
    expect(screen.getByRole('heading', { name: 'How is it set up?' })).toBeInTheDocument()
    await waitFor(() => expect(gymRow().getByRole('button', { name: 'Choose a gym' })).toHaveFocus())
    expect(getAddedBoardIds()).toEqual([])
  })

  it('an unknown board in the step-2 URL goes to step 1 with the gym still chosen', async () => {
    const { router } = renderWithRouter('/boards/add/999?gym=gym-0295')
    expect(await screen.findByRole('heading', { name: 'Which board?' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/add')
    expect(router.state.location.search).toEqual({ gym: 'gym-0295' })
  })

  it('a board the climber already has opens its edit page, which has no gym row', async () => {
    addBoard(3)
    const { router } = renderWithRouter('/boards/add?gym=gym-0295')
    fireEvent.click((await screen.findByText('You have this one')).closest('button')!)
    expect(await screen.findByRole('heading', { name: 'Edit MoonBoard 2024' })).toBeInTheDocument()
    expect(router.state.location.href).toBe('/boards/3/edit')
    expect(screen.queryByText(GYM_ROW)).toBeNull()
  })

  it('drops a ?gym that is not a plain id', async () => {
    const { router } = renderWithRouter(`/boards/add/5?gym=${'x'.repeat(65)}`)
    await screen.findByRole('heading', { name: 'How is it set up?' })
    await waitFor(() => expect(router.state.location.search).toEqual({}))
  })
})

describe('editing and removing a board', () => {
  it('redirects the edit page of a board that is not added to its add step', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/boards/5/edit')
    expect(await screen.findByRole('heading', { name: 'How is it set up?' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/add/5')
  })

  it('redirects the edit page of an unknown board to step 1', async () => {
    const { router } = renderWithRouter('/boards/999/edit')
    expect(await screen.findByRole('heading', { name: 'Which board?' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/add')
  })

  it('AE7: an angle set on the edit page survives browser Back onto the catalog', async () => {
    addBoard(3) // MoonBoard 2024: 40° and 25°
    const { router } = renderWithRouter('/board/3/catalog')
    await screen.findByText('Alpha')
    expect(getAngle(boardByLayoutId(3)!)).toBe(40)

    await openBoardsDrawer()
    fireEvent.click(boardsDrawer().getByRole('button', { name: 'Edit MoonBoard 2024' }))
    await screen.findByRole('heading', { name: 'Edit MoonBoard 2024' })
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Boards' })).toBeNull())
    fireEvent.click(screen.getByRole('button', { name: '25°' }))
    expect(getAngle(boardByLayoutId(3)!)).toBe(25)

    act(() => router.history.back()) // onto the catalog entry that still says 40°
    await waitFor(() => expect(router.state.location.pathname).toBe('/board/3/catalog'))
    await waitFor(() => expect(router.state.location.search).toMatchObject({ angle: 25 }))
    expect(getAngle(boardByLayoutId(3)!)).toBe(25)
    // Back returns to the drawer the edit page was opened from, not the bare catalog.
    expect(await screen.findByRole('dialog', { name: 'Boards' })).toBeInTheDocument()
  })

  it('Back from the add flow reopens the drawer it was opened from, off the catalog too', async () => {
    addBoard(3)
    const { router } = renderWithRouter('/logbook')
    await waitFor(() => expect(router.state.status).toBe('idle'))
    await openBoardsDrawer()
    fireEvent.click(boardsDrawer().getByRole('button', { name: 'Add a board' }))
    await screen.findByRole('heading', { name: 'Which board?' })
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Boards' })).toBeNull())

    act(() => router.history.back())

    expect(await screen.findByRole('dialog', { name: 'Boards' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/logbook')
  })

  it('the drawer\'s "Find a gym" row opens the gym map, and Back reopens the drawer', async () => {
    addBoard(3)
    const { router } = renderWithRouter('/logbook')
    await waitFor(() => expect(router.state.status).toBe('idle'))
    await openBoardsDrawer()
    fireEvent.click(boardsDrawer().getByRole('button', { name: /Find a gym/ }))
    expect(await screen.findByRole('heading', { name: 'Find a gym' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards/find')
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Boards' })).toBeNull())

    act(() => router.history.back())

    expect(await screen.findByRole('dialog', { name: 'Boards' })).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/logbook')
  })

  it('does not reopen the drawer once the add flow ended by adding a board', async () => {
    addBoard(3)
    const { router } = renderWithRouter('/logbook')
    await waitFor(() => expect(router.state.status).toBe('idle'))
    await openBoardsDrawer()
    fireEvent.click(boardsDrawer().getByRole('button', { name: 'Add a board' }))
    await screen.findByRole('heading', { name: 'Which board?' })
    await act(() => router.navigate({ to: '/boards/add/$layoutId', params: { layoutId: '7' } }))
    fireEvent.click(await screen.findByRole('button', { name: 'Add board' }))
    await waitFor(() => expect(router.state.location.pathname).toBe('/board/7/catalog'))

    act(() => router.history.back()) // "Which board?"
    await waitFor(() => expect(router.state.location.pathname).toBe('/boards/add'))
    act(() => router.history.back()) // the Logbook the drawer was opened on
    await waitFor(() => expect(router.state.location.pathname).toBe('/logbook'))
    expect(screen.queryByRole('dialog', { name: 'Boards' })).toBeNull()
  })

  it('an angle set on the edit page survives Back past several older catalog entries', async () => {
    addBoard(3)
    const { router } = renderWithRouter('/board/3/catalog')
    await screen.findByText('Alpha')
    // A second catalog entry for the same board, both at 40°.
    await act(() => router.navigate({ to: '/settings' }))
    await screen.findByRole('heading', { name: 'Settings' })
    await act(() => router.navigate(catalogNavTarget(boardByLayoutId(3)!)))
    await screen.findByText('Alpha')

    await act(() => router.navigate({ to: '/boards/$layoutId/edit', params: { layoutId: '3' } }))
    fireEvent.click(await screen.findByRole('button', { name: '25°' }))

    act(() => router.history.back()) // newest catalog entry
    await waitFor(() => expect(router.state.location.search).toMatchObject({ angle: 25 }))
    act(() => router.history.back()) // settings
    await screen.findByRole('heading', { name: 'Settings' })
    act(() => router.history.back()) // oldest catalog entry, still 40° in its URL
    await waitFor(() => expect(router.state.location.pathname).toBe('/board/3/catalog'))
    await waitFor(() => expect(router.state.location.search).toMatchObject({ angle: 25 }))
    expect(getAngle(boardByLayoutId(3)!)).toBe(25)
  })

  it('an edit back to the default angle survives Back onto an entry with the old angle', async () => {
    addBoard(3)
    setAngle(3, 25)
    const { router } = renderWithRouter('/board/3/catalog?angle=25')
    await screen.findByText('Alpha')

    await act(() => router.navigate({ to: '/boards/$layoutId/edit', params: { layoutId: '3' } }))
    fireEvent.click(await screen.findByRole('button', { name: '40°' }))

    act(() => router.history.back())
    await waitFor(() => expect(router.state.location.pathname).toBe('/board/3/catalog'))
    // 40° is the default, which the URL leaves out.
    await waitFor(() => expect(router.state.location.search).not.toHaveProperty('angle'))
    expect(getAngle(boardByLayoutId(3)!)).toBe(40)
  })

  it('a deep-linked ?angle still wins when the angle was not just edited', async () => {
    addBoard(3)
    setAngle(3, 25)
    const { router } = renderWithRouter('/board/3/catalog?angle=40')
    await screen.findByText('Alpha')
    await waitFor(() => expect(getAngle(boardByLayoutId(3)!)).toBe(40))
    expect(router.state.location.pathname).toBe('/board/3/catalog')
  })

  it('removing one of two boards lands on the other board’s catalog', async () => {
    addBoard(7)
    addBoard(5) // 7 active
    const { router } = renderWithRouter('/boards/5/edit')
    fireEvent.click(await screen.findByRole('button', { name: 'Remove board' }))
    fireEvent.click(screen.getByRole('button', { name: 'Remove board' }))
    await screen.findByText('Alpha')
    expect(router.state.location.pathname).toBe('/board/7/catalog')
    expect(getAddedBoardIds()).toEqual([7])
  })

  it('AE5: removing the last board shows the first-run page', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/boards/7/edit')
    fireEvent.click(await screen.findByRole('button', { name: 'Remove board' }))
    fireEvent.click(screen.getByRole('button', { name: 'Remove board' }))
    expect(await screen.findByText('Add your first board')).toBeInTheDocument()
    expect(router.state.location.pathname).toBe('/boards')
    expect(getAddedBoardIds()).toEqual([])
    expect(screen.queryByRole('button', { name: /, boards$/ })).toBeNull()
  })

  it('the remove confirm resets when the page is opened again', async () => {
    addBoard(7)
    const { router } = renderWithRouter('/boards/7/edit')
    fireEvent.click(await screen.findByRole('button', { name: 'Remove board' }))
    expect(screen.getByRole('button', { name: 'Cancel' })).toBeInTheDocument()

    await act(() => router.navigate({ to: '/settings' }))
    await screen.findByRole('heading', { name: 'Settings' })
    await act(() => router.navigate({ to: '/boards/$layoutId/edit', params: { layoutId: '7' } }))
    await screen.findByRole('heading', { name: 'Edit Mini MoonBoard 2025' })
    expect(screen.queryByRole('button', { name: 'Cancel' })).toBeNull()
    expect(getAddedBoardIds()).toEqual([7])
  })
})
