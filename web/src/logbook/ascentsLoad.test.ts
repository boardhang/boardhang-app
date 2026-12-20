// loadAscents must read the WHOLE logbook. Hosted PostgREST caps every read at 1000
// rows and hands back the first 1000 without an error, so a single unpaged select
// silently truncated logbooks past that size (#230). These tests drive a fake
// PostgREST that enforces the cap and pages by `range()`.

import { beforeEach, describe, expect, it, vi } from 'vitest'

interface FakeRow {
  id: string
  date: string
  source_catalog_id: string | null
  user_problem_id: string | null
  problem_name: string
  problem_grade: string
  voted_grade: string
  tries: number
  stars: number
  comment: string
  sent: boolean
  board_layout_id: number
}

const server = vi.hoisted(() => ({
  /** The table, already in the order the query asks for (newest first). */
  rows: [] as FakeRow[],
  /** Requests seen: the range asked for and the order() calls. */
  requests: [] as { from: number; to: number; orders: [string, boolean][] }[],
  /** Fail the request with this index (0-based), or -1 for never. */
  failAt: -1,
  /** Called before each response; lets a test change the table between pages. */
  beforeRespond: null as null | ((requestIndex: number) => void),
}))

const MAX_ROWS = 1000

vi.mock('../supabase/client', () => ({
  supabase: {
    auth: { getSession: async () => ({ data: { session: { user: { id: 'u1' } } } }) },
    from: () => {
      const orders: [string, boolean][] = []
      let range: [number, number] | null = null
      const respond = async () => {
        const index = server.requests.length
        server.requests.push({ from: range?.[0] ?? 0, to: range?.[1] ?? Infinity, orders })
        server.beforeRespond?.(index)
        if (index === server.failAt) return { data: null, error: { message: 'network down' } }
        const [from, to] = range ?? [0, Infinity]
        // The cap applies whatever range was asked for.
        const end = Math.min(to + 1, from + MAX_ROWS)
        return { data: server.rows.slice(from, end), error: null }
      }
      const query = {
        select: () => query,
        eq: () => query,
        order: (column: string, opts?: { ascending?: boolean }) => {
          orders.push([column, opts?.ascending ?? true])
          return query
        },
        range: (from: number, to: number) => {
          range = [from, to]
          return query
        },
        then: (
          resolve: (value: unknown) => unknown,
          reject?: (reason: unknown) => unknown,
        ) => respond().then(resolve, reject),
      }
      return query
    },
  },
}))

import { getAscentsSnapshot, getAscentsState, loadAscents, resetAscents, type AscentsState } from './ascents'

function makeRows(count: number): FakeRow[] {
  // Newest first, one minute apart, so the expected order is easy to check.
  const start = Date.UTC(2026, 11, 20, 12, 0, 0)
  return Array.from({ length: count }, (_, i) => ({
    id: `a-${String(i).padStart(5, '0')}`,
    date: new Date(start - i * 60_000).toISOString(),
    source_catalog_id: `cat-${i}`,
    user_problem_id: null,
    problem_name: `P${i}`,
    problem_grade: '6A',
    voted_grade: '6A',
    tries: 1,
    stars: 0,
    comment: '',
    sent: true,
    board_layout_id: 7,
  }))
}

async function loadAndReadState(): Promise<AscentsState> {
  await loadAscents()
  return getAscentsState()
}

beforeEach(() => {
  resetAscents()
  server.rows = []
  server.requests.length = 0
  server.failAt = -1
  server.beforeRespond = null
})

describe('loadAscents — reads past the 1000-row cap', () => {
  it('loads every row of a logbook larger than one page', async () => {
    server.rows = makeRows(2345)

    const state = await loadAndReadState()

    expect(state.status).toBe('loaded')
    expect(state.ascents).toHaveLength(2345)
    expect(state.ascents[0].id).toBe('a-00000')
    expect(state.ascents[2344].id).toBe('a-02344')
    expect(server.requests.map((r) => [r.from, r.to])).toEqual([
      [0, 999],
      [1000, 1999],
      [2000, 2999],
    ])
  })

  it('makes one request when the logbook fits in one page', async () => {
    server.rows = makeRows(42)

    const state = await loadAndReadState()

    expect(state.ascents).toHaveLength(42)
    expect(server.requests).toHaveLength(1)
  })

  it('asks once more after an exactly full page and stops on the empty one', async () => {
    server.rows = makeRows(1000)

    const state = await loadAndReadState()

    expect(state.ascents).toHaveLength(1000)
    expect(server.requests).toHaveLength(2)
  })

  it('orders every page by date and then id, so pages never overlap or skip', async () => {
    server.rows = makeRows(1500)

    await loadAndReadState()

    for (const request of server.requests) {
      expect(request.orders).toEqual([
        ['date', false],
        ['id', true],
      ])
    }
  })

  it('keeps one copy of a row that shifts onto the next page between requests', async () => {
    server.rows = makeRows(1500)
    // A send logged on another device between page 1 and page 2 pushes every row down
    // one place, so row 999 comes back again at the top of page 2.
    server.beforeRespond = (index) => {
      if (index === 1) server.rows = [...makeRows(1).map((r) => ({ ...r, id: 'new' })), ...server.rows]
    }

    const state = await loadAndReadState()

    const ids = state.ascents.map((a) => a.id)
    expect(new Set(ids).size).toBe(ids.length)
    expect(ids).toContain('a-00999')
  })

  it('fails the whole load when a later page fails, keeping what was shown before', async () => {
    server.rows = makeRows(10)
    await loadAndReadState()
    expect(getAscentsSnapshot()).toHaveLength(10)

    server.rows = makeRows(1500)
    server.requests.length = 0
    server.failAt = 1

    const state = await loadAndReadState()

    expect(state.status).toBe('error')
    expect(state.error).toBe('network down')
    // Not a half-loaded logbook: the earlier, complete list stays.
    expect(state.ascents).toHaveLength(10)
  })
})
