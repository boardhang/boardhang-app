// Which visits to Home go on record, with the real benchmark-news store under the section: a
// benchmark's 30 days must not start before Home could show it.

import { act, render, screen, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { addBoard, setAngle } from '../board/boardStore'
import { boardByLayoutId } from '../board/boards'

type Answer = { data: Array<{ source_catalog_id: string; created_at: string }> | null; error: unknown }
const h = vi.hoisted(() => ({
  /** The server's answer to a request for the benchmarks. */
  answer: null as unknown,
  cached: new Map<string, unknown>(),
  pullSlab: vi.fn(),
}))
vi.mock('../supabase/client', () => {
  const b: Record<string, unknown> = {}
  for (const m of ['from', 'select', 'eq', 'is', 'gt', 'order']) b[m] = () => b
  b.limit = async () => h.answer
  return { supabase: b, isConfigured: true }
})
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => vi.fn(),
}))
vi.mock('../auth/AuthProvider', () => ({ useAuth: () => ({ status: 'signedOut', isRestoring: false }) }))
vi.mock('../sessions/sessionsStore', () => ({
  useSessions: () => ({ activeSession: null }),
  clearAllMemberStatus: vi.fn(),
}))
vi.mock('../sessions/queueStore', () => ({ useSessionQueue: () => ({ activeItems: [] }) }))
vi.mock('../logbook/ascents', () => ({
  useEnsureAscentsLoaded: () => ({ status: 'idle', ascents: [], error: null }),
  loadAscents: vi.fn(),
}))
vi.mock('../catalog/catalogSync', () => ({
  getCatalogProblemsByIds: async (ids: string[]) =>
    new Map(ids.filter((id) => h.cached.has(id)).map((id) => [id, h.cached.get(id)])),
  pullSlab: () => h.pullSlab(),
}))
vi.mock('../catalog/CatalogRow', () => ({ CatalogRow: ({ problem }: { problem: { name: string } }) => <p>{problem.name}</p> }))

import { __resetBenchmarkNewsForTests } from '../catalog/benchmarkNewsStore'
import { NewBenchmarks } from './NewBenchmarks'

const board = boardByLayoutId(3)!
const visits = () => localStorage.getItem('benchmarkHome_anon_3_40')
const events = (...ids: string[]): Answer => ({
  data: ids.map((id) => ({ source_catalog_id: id, created_at: new Date(Date.now() - 86_400_000).toISOString() })),
  error: null,
})
const cache = (id: string) =>
  h.cached.set(id, { source_catalog_id: id, name: id, grade: '6B', repeats: 0, is_benchmark: true, holds: [] })
const settle = () => act(async () => void (await new Promise((r) => setTimeout(r, 20))))

beforeEach(() => {
  __resetBenchmarkNewsForTests()
  localStorage.clear()
  window.dispatchEvent(new StorageEvent('storage'))
  addBoard(3)
  setAngle(3, 40)
  h.cached.clear()
  h.pullSlab.mockReset().mockResolvedValue({ synced: true })
})

describe('visits to Home', () => {
  it('count once the listed benchmarks are in the catalog cache', async () => {
    h.answer = events('v1')
    cache('v1')
    render(<NewBenchmarks board={board} />)
    await screen.findByText('v1')
    await waitFor(() => expect(visits()).not.toBeNull())
  })

  it('count when there is nothing to list', async () => {
    h.answer = events()
    render(<NewBenchmarks board={board} />)
    await waitFor(() => expect(visits()).not.toBeNull())
  })

  it('do not count while a benchmark could not be fetched, and do once it has been', async () => {
    h.answer = events('v2')
    h.pullSlab.mockResolvedValueOnce({ synced: false })
    render(<NewBenchmarks board={board} />)
    await waitFor(() => expect(h.pullSlab).toHaveBeenCalledTimes(1))
    await settle()
    expect(visits()).toBeNull()
    h.pullSlab.mockImplementationOnce(async () => {
      cache('v2')
      return { synced: true }
    })
    act(() => void window.dispatchEvent(new Event('online')))
    await screen.findByText('v2')
    await waitFor(() => expect(visits()).not.toBeNull())
  })

  it('do not count when Home is left before the benchmark arrives', async () => {
    h.answer = events('v3')
    let arrive = () => {}
    h.pullSlab.mockImplementation(() => new Promise((r) => (arrive = () => r({ synced: true }))))
    const { unmount } = render(<NewBenchmarks board={board} />)
    await waitFor(() => expect(h.pullSlab).toHaveBeenCalled())
    unmount()
    cache('v3')
    await act(async () => arrive())
    await settle()
    expect(visits()).toBeNull()
  })
})
