// Home's section on a board whose catalog this device has never downloaded, with the real
// catalog cache: only the server is faked.
import 'fake-indexeddb/auto'
import { act, render, screen, waitFor } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

const row = {
  source_catalog_id: 'a', layout_id: 3, angle: 40, name: 'Alpha', grade: '6B', user_grade: null, setter: 'A', stars: 1,
  repeats: 0, is_benchmark: true, method: null, holds: [], updated_at: '2026-12-01T00:00:00+00:00', deleted: false,
}
vi.mock('../supabase/client', () => {
  const from = (table: string) => {
    let served = false
    const b: Record<string, unknown> = {}
    for (const m of ['select', 'eq', 'is', 'gt', 'gte', 'order']) b[m] = () => b
    b.limit = async () =>
      table === 'benchmark_events'
        ? { data: [{ source_catalog_id: 'a', created_at: new Date(Date.now() - 86_400_000).toISOString() }], error: null }
        : { data: [], error: null }
    b.in = async () => ({ data: [row], error: null })
    b.range = async (start: number) => {
      const data = start === 0 && !served ? [row, { ...row, source_catalog_id: 'b', name: 'Beta', is_benchmark: false }] : []
      served = true
      return { data, error: null }
    }
    return b
  }
  return { supabase: { from }, isConfigured: true }
})
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => vi.fn(),
}))
vi.mock('../auth/AuthProvider', () => ({ useAuth: () => ({ status: 'signedOut', isRestoring: false }) }))
vi.mock('../sessions/sessionsStore', () => ({ useSessions: () => ({ activeSession: null }), clearAllMemberStatus: vi.fn() }))
vi.mock('../sessions/queueStore', () => ({ useSessionQueue: () => ({ activeItems: [] }) }))
vi.mock('../catalog/CatalogRow', () => ({ CatalogRow: ({ problem }: { problem: { name: string } }) => <p>{problem.name}</p> }))

import { addBoard, setAngle } from '../board/boardStore'
import { boardByLayoutId } from '../board/boards'
import { countSlab, readSlab, syncSlab } from '../catalog/catalogSync'
import { BenchmarksSection } from './BenchmarksSection'

it('lists its benchmarks without leaving a catalog of only those behind', async () => {
  addBoard(3)
  setAngle(3, 40)
  const { unmount } = render(<BenchmarksSection board={boardByLayoutId(3)!} />)
  expect(await screen.findByText('Alpha')).toBeInTheDocument()
  // The Logbook's progress card and the catalog's first load take any cached row as the board's.
  expect(await readSlab(3, 40)).toEqual([])
  expect(await countSlab(3, 40)).toBe(0)
  unmount()
  // Back on Home they are there at once.
  render(<BenchmarksSection board={boardByLayoutId(3)!} />)
  expect(screen.getByText('Alpha')).toBeInTheDocument()
  // And stay while the benchmarks are fetched again: the cache still has none of them.
  let gone = false
  const watch = new MutationObserver(() => (gone ||= screen.queryByText('Alpha') === null))
  watch.observe(document.body, { childList: true, subtree: true })
  act(() => void window.dispatchEvent(new Event('online')))
  await act(() => new Promise<void>((r) => setTimeout(r, 100)))
  watch.disconnect()
  expect(gone).toBe(false)
  await syncSlab(3, 40)
  await waitFor(async () => expect(await countSlab(3, 40)).toBe(2))
})
