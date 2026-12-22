import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'

const h = vi.hoisted(() => ({
  activeSession: null as unknown,
  /** Subscribers of the fake sessions store, so a change re-renders like the real one. */
  sessionListeners: new Set<() => void>(),
  status: 'signedInWithProfile' as string,
  liveSessions: [] as { id: string; [k: string]: unknown }[],
  resumeResult: { live: true } as { live: boolean },
  listMyLiveSessions: vi.fn(),
  resumeSession: vi.fn(),
  navigate: vi.fn(),
  navigateToSessionBoard: vi.fn(),
}))
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => h.navigate,
}))
vi.mock('../auth/AuthProvider', () => ({ useAuth: () => ({ status: h.status }) }))
vi.mock('../sessions/sessionsStore', async () => {
  const { useSyncExternalStore } = await import('react')
  const subscribe = (l: () => void) => {
    h.sessionListeners.add(l)
    return () => h.sessionListeners.delete(l)
  }
  return {
    useSessions: () => ({ activeSession: useSyncExternalStore(subscribe, () => h.activeSession) }),
    listMyLiveSessions: (...a: unknown[]) => h.listMyLiveSessions(...a),
    resumeSession: (...a: unknown[]) => h.resumeSession(...a),
  }
})
vi.mock('../sessions/sessionNav', () => ({
  navigateToSessionBoard: (...a: unknown[]) => h.navigateToSessionBoard(...a),
}))
vi.mock('../sessions/ScanToJoin', () => ({
  ScanToJoinButton: (p: { children: React.ReactNode }) => <button>{p.children}</button>,
}))

import { FirstBoard } from './FirstBoard'

function setActiveSession(s: unknown) {
  h.activeSession = s
  for (const l of h.sessionListeners) l()
}

beforeEach(() => {
  h.activeSession = null
  h.status = 'signedInWithProfile'
  h.liveSessions = []
  h.resumeResult = { live: true }
  h.listMyLiveSessions.mockReset().mockImplementation(async () => h.liveSessions)
  // The real resumeSession's order: adopt the session at once, ask the server, and retire it
  // if it turns out to have ended (the server then no longer lists it either).
  h.resumeSession.mockReset().mockImplementation(async (s: { id: string }) => {
    act(() => setActiveSession(s))
    await new Promise((r) => setTimeout(r))
    if (!h.resumeResult.live) {
      h.liveSessions = h.liveSessions.filter((x) => x.id !== s.id)
      act(() => setActiveSession(null))
    }
    return h.resumeResult
  })
  h.navigate.mockClear()
  h.navigateToSessionBoard.mockClear()
})

describe('FirstBoard', () => {
  it('shows one card with one "Add a board" button', () => {
    render(<FirstBoard />)
    expect(screen.getByRole('heading', { name: 'Add your first board' })).toBeInTheDocument()
    expect(screen.getByText('Pick the board you climb on, its angle and its hold sets.')).toBeInTheDocument()
    expect(screen.getAllByRole('button', { name: 'Add a board' })).toHaveLength(1)
  })

  it('opens the add flow from the button', () => {
    render(<FirstBoard />)
    fireEvent.click(screen.getByRole('button', { name: 'Add a board' }))
    expect(h.navigate).toHaveBeenCalledWith({ to: '/boards/add' })
  })

  it('shows the "Join a session" row below the card', () => {
    render(<FirstBoard />)
    const scan = screen.getByRole('button', { name: /Join a session/ })
    expect(scan).toHaveTextContent('Scan a friend\'s QR code or paste their link')
    const add = screen.getByRole('button', { name: 'Add a board' })
    expect(add.compareDocumentPosition(scan) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  })

  it('hides the "Join a session" row while a session is active', () => {
    h.activeSession = { id: 'S1', boardLayoutId: 7 }
    render(<FirstBoard />)
    expect(screen.queryByRole('button', { name: /Join a session/ })).toBeNull()
  })
})

// With no board added the header has no boards drawer, so this page is the only place a
// session started on another device can be picked up.
describe('FirstBoard — resume session', () => {
  it('lists a session started on another device above the card', async () => {
    h.liveSessions = [{ id: 'S9', name: 'Tuesday crew', boardLayoutId: 7 }]
    render(<FirstBoard />)
    const heading = await screen.findByText('Resume session')
    expect(screen.getByText('Tuesday crew')).toBeInTheDocument()
    const add = screen.getByRole('button', { name: 'Add a board' })
    expect(heading.compareDocumentPosition(add) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  })

  it('resumes a live session and lands on its board', async () => {
    h.liveSessions = [{ id: 'S9', name: 'Tuesday crew', boardLayoutId: 7 }]
    render(<FirstBoard />)
    fireEvent.click(await screen.findByRole('button', { name: /Tuesday crew/ }))
    await waitFor(() =>
      expect(h.navigateToSessionBoard).toHaveBeenCalledWith(
        h.navigate,
        expect.objectContaining({ id: 'S9' }),
      ),
    )
  })

  it('shows the ended notice and drops the row for a session that has ended', async () => {
    h.liveSessions = [{ id: 'S9', name: 'Tuesday crew', boardLayoutId: 7 }]
    h.resumeResult = { live: false }
    render(<FirstBoard />)
    fireEvent.click(await screen.findByRole('button', { name: /Tuesday crew/ }))
    expect(await screen.findByText('That session has ended.')).toBeInTheDocument()
    expect(screen.queryByText('Tuesday crew')).toBeNull()
    expect(h.navigateToSessionBoard).not.toHaveBeenCalled()
    // Back to no session: the page offers its usual two ways in again.
    expect(screen.getByRole('button', { name: 'Add a board' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: /Join a session/ })).toBeInTheDocument()
  })

  it('shows no resume section when there is nothing to resume', async () => {
    render(<FirstBoard />)
    await waitFor(() => expect(h.listMyLiveSessions).toHaveBeenCalled())
    expect(screen.queryByText('Resume session')).toBeNull()
  })

  it('does not fetch sessions when signed out', async () => {
    h.status = 'signedOut'
    h.liveSessions = [{ id: 'S9', name: 'Tuesday crew', boardLayoutId: 7 }]
    render(<FirstBoard />)
    await new Promise((r) => setTimeout(r))
    expect(h.listMyLiveSessions).not.toHaveBeenCalled()
    expect(screen.queryByText('Resume session')).toBeNull()
  })
})
