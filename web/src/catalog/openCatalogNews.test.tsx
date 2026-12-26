// New benchmarks against a catalog that is already open: the news and the problems come from
// the server at different times.
import 'fake-indexeddb/auto'
import { act, fireEvent, screen, waitFor } from '@testing-library/react'
import { beforeEach, expect, it, vi } from 'vitest'

// Only the server is faked. useSlab, catalogSync, benchmarkNewsStore, CatalogScreen and
// BoardsDrawer are all the real ones.
type Row = Record<string, unknown>
const server = vi.hoisted(() => ({
  tables: { catalog_problems: [], benchmark_events: [] } as Record<string, Row[]>,
  reads: [] as string[],
  failing: null as string | null,
}))
vi.mock('../supabase/client', () => {
  const from = (table: string) => {
    const tests: Array<(r: Row) => boolean> = []
    let size: number | null = null
    const q: Record<string, unknown> = {
      select: () => q, order: () => q, in: () => q,
      limit: (n: number) => ((size = n), q),
      // The catalog sync's next page: the rows after the one it names, at one time by id.
      or: (filter: string) => {
        const m = /^updated_at\.gt\."(.*)",source_catalog_id\.gt\."(.*)"$/.exec(filter)
        if (m) tests.push((r) => Date.parse(String(r.updated_at)) > Date.parse(m[1]) || String(r.source_catalog_id) > m[2])
        return q
      },
      eq: (k: string, v: unknown) => (tests.push((r) => r[k] === v), q),
      is: (k: string, v: unknown) => (tests.push((r) => (r[k] ?? null) === v), q),
      gt: (k: string, v: unknown) => (tests.push((r) => Date.parse(String(r[k])) > Date.parse(String(v))), q),
      gte: (k: string, v: unknown) => (tests.push((r) => Date.parse(String(r[k])) >= Date.parse(String(v))), q),
      then: (ok: (v: unknown) => unknown, no: (e: unknown) => unknown) => {
        server.reads.push(table)
        if (server.failing === table) return Promise.resolve({ data: null, error: new Error('down') }).then(ok, no)
        let rows = (server.tables[table] ?? []).filter((r) => tests.every((t) => t(r)))
        // The sync's order: oldest change first.
        const time = (r: Row) => Date.parse(String(r.updated_at))
        if (table === 'catalog_problems') rows.sort((x, y) => time(x) - time(y))
        if (size !== null) rows = rows.slice(0, size)
        return Promise.resolve({ data: structuredClone(rows), error: null }).then(ok, no)
      },
    }
    return q
  }
  return {
    isConfigured: true,
    supabase: {
      from,
      rpc: async () => ({ data: null, error: null }),
      auth: {
        getSession: async () => ({ data: { session: null }, error: null }),
        onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } }),
      },
    },
  }
})
import { addBoard } from '../board/boardStore'
import { refreshBenchmarkNews } from './benchmarkNewsStore'
import { clearSlab } from './catalogSync'
import { renderWithRouter } from '../test/renderWithRouter'

const WM = 'benchmarkSeen_7_40'
const OLD = '2026-12-01T00:00:00.000Z'
const row = (id: string, name: string) => ({
  source_catalog_id: id, layout_id: 7, angle: 40, name, grade: '6B', user_grade: null, setter: 'A',
  stars: 1, repeats: 0, is_benchmark: false, method: null, holds: [{ c: 0, r: 1, t: 'start' }],
  updated_at: OLD, deleted: false,
})
const promote = (id: string) => {
  const at = new Date().toISOString()
  Object.assign(server.tables.catalog_problems.find((r) => r.source_catalog_id === id)!, { is_benchmark: true, updated_at: at })
  server.tables.benchmark_events.push({ source_catalog_id: id, layout_id: 7, angle: 40, created_at: at, discarded_at: null })
}
const settle = () => act(() => new Promise<void>((r) => setTimeout(r, 400)))

beforeEach(async () => {
  await clearSlab(7, 40)
  localStorage.clear()
  window.dispatchEvent(new StorageEvent('storage'))
  server.tables.catalog_problems = [row('a', 'Alpha'), row('b', 'Beta')]
  server.tables.benchmark_events = []
  server.reads.length = 0
  server.failing = null
  localStorage.setItem(WM, OLD)
  addBoard(7)
})

it('announces a problem promoted before the catalog was opened', async () => {
  promote('a')
  renderWithRouter('/board/7/catalog')
  expect(await screen.findByRole('button', { name: 'View 1 new benchmark' })).toBeInTheDocument()
  expect(localStorage.getItem(WM)).toBe(OLD)
})

const openDrawer = async () => {
  server.reads.length = 0
  fireEvent.click(screen.getByRole('button', { name: /, boards$/ }))
  await waitFor(() => expect(server.reads).toContain('benchmark_events'))
  await settle()
}

const openCatalog = async () => {
  renderWithRouter('/board/7/catalog')
  await screen.findByText('Alpha')
  await settle()
}

it('announces a problem promoted while the catalog was open, once the drawer fetches the news', async () => {
  await openCatalog()
  promote('a')
  await openDrawer()
  expect(screen.getByTestId('new-benchmarks-banner')).toHaveTextContent('1 new benchmark')
  expect(localStorage.getItem(WM)).toBe(OLD)
})

it('counts every new benchmark, not only those the open catalog already knows', async () => {
  promote('a')
  await openCatalog()
  promote('b')
  await openDrawer()
  expect(screen.getByTestId('new-benchmarks-banner')).toHaveTextContent('2 new benchmarks')
})

it('keeps the news when that sync fails, and announces it once a later one works', async () => {
  await openCatalog()
  promote('a')
  server.failing = 'catalog_problems'
  await openDrawer()
  await act(() => new Promise<void>((r) => setTimeout(r, 1000))) // the sync's own retries
  expect(localStorage.getItem(WM)).toBe(OLD)
  server.failing = null
  await act(() => refreshBenchmarkNews([{ layoutId: 7, angle: 40 }]))
  await settle()
  expect(screen.getByTestId('new-benchmarks-banner')).toBeInTheDocument()
})

it('still marks the news as seen, after one sync, when the problem is no longer a benchmark', async () => {
  await openCatalog()
  promote('a')
  server.tables.catalog_problems[0].is_benchmark = false
  await openDrawer()
  expect(screen.queryByTestId('new-benchmarks-banner')).toBeNull()
  expect(localStorage.getItem(WM)).not.toBe(OLD)
  // One sync is two reads: the changed rows, then the empty page that ends it.
  expect(server.reads.filter((t) => t === 'catalog_problems')).toHaveLength(2)
})
