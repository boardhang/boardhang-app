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
  /** Called before each response; lets a test change the table between pages, or
   *  hold a page open by returning a promise. */
  beforeRespond: null as null | ((requestIndex: number) => void | Promise<void>),
  /** The signed-in user, or null for signed out. */
  userId: 'u1' as string | null,
  /** Called before each write answers; lets a test hold a write open. */
  beforeWrite: null as null | (() => void | Promise<void>),
  /** Make every write fail. */
  failWrites: false,
}))

const MAX_ROWS = 1000

vi.mock('../supabase/client', () => ({
  supabase: {
    auth: {
      getSession: async () => ({
        data: { session: server.userId ? { user: { id: server.userId } } : null },
      }),
    },
    from: () => {
      const orders: [string, boolean][] = []
      let range: [number, number] | null = null
      const respond = async () => {
        const index = server.requests.length
        server.requests.push({ from: range?.[0] ?? 0, to: range?.[1] ?? Infinity, orders })
        await server.beforeRespond?.(index)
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
        // Writes answer without touching the table: a load that read its pages before
        // the write is the case under test, so the pages never show it.
        upsert: (row: Record<string, unknown>) => ({
          select: () => ({
            single: async () => {
              await server.beforeWrite?.()
              return server.failWrites
                ? { data: null, error: { message: 'write failed' } }
                : { data: row, error: null }
            },
          }),
        }),
        update: () => ({
          eq: async () => {
            await server.beforeWrite?.()
            return { error: server.failWrites ? { message: 'write failed' } : null }
          },
        }),
      }
      return query
    },
  },
}))

import {
  createAscent,
  deleteAscent,
  getAscentsSnapshot,
  getAscentsState,
  loadAscents,
  resetAscents,
  settleAscents,
  updateAscent,
  type AscentsState,
  type NewAscent,
} from './ascents'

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

/** Hold the request with this index open. `reached` resolves when the request has
 *  arrived (every earlier page has been answered); `release()` lets it answer. */
function holdRequest(index: number): { reached: Promise<void>; release: () => void } {
  let release = () => {}
  let arrived = () => {}
  const gate = new Promise<void>((resolve) => (release = resolve))
  const reached = new Promise<void>((resolve) => (arrived = resolve))
  server.beforeRespond = async (i) => {
    if (i !== index) return
    arrived()
    await gate
  }
  return { reached, release }
}

function newAscent(id: string, overrides: Partial<NewAscent> = {}): NewAscent {
  return {
    id,
    date: new Date(Date.UTC(2026, 11, 21, 9, 0, 0)).toISOString(),
    sourceCatalogId: 'cat-new',
    problemName: 'New',
    problemGrade: '6A',
    votedGrade: '6A',
    tries: 2,
    stars: 0,
    comment: '',
    sent: false,
    boardLayoutId: 7,
    ...overrides,
  }
}

beforeEach(() => {
  resetAscents()
  server.rows = []
  server.requests.length = 0
  server.failAt = -1
  server.beforeRespond = null
  server.userId = 'u1'
  server.beforeWrite = null
  server.failWrites = false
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

describe('loadAscents — writes made while a load is running', () => {
  it('keeps an ascent logged after its page was read', async () => {
    server.rows = makeRows(2345)
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    await createAscent(newAscent('try-today'))
    page2.release()
    await load

    const state = getAscentsState()
    expect(state.status).toBe('loaded')
    expect(state.ascents).toHaveLength(2346)
    expect(state.ascents[0].id).toBe('try-today')
  })

  it('keeps an edit made after its page was read', async () => {
    server.rows = makeRows(1500)
    await loadAscents()
    server.requests.length = 0
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    const row = getAscentsSnapshot().find((a) => a.id === 'a-00000')!
    await updateAscent('a-00000', {
      date: row.date,
      votedGrade: '6B',
      tries: 5,
      stars: 3,
      comment: 'edited',
      sent: true,
    })
    page2.release()
    await load

    const after = getAscentsState().ascents.find((a) => a.id === 'a-00000')!
    expect(after.tries).toBe(5)
    expect(after.comment).toBe('edited')
    expect(getAscentsState().ascents).toHaveLength(1500)
  })

  it('keeps a delete made after its page was read', async () => {
    server.rows = makeRows(1500)
    await loadAscents()
    server.requests.length = 0
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    await deleteAscent('a-00000')
    page2.release()
    await load

    const ids = getAscentsState().ascents.map((a) => a.id)
    expect(ids).not.toContain('a-00000')
    expect(ids).toHaveLength(1499)
  })

  it('keeps a write that was sent before the load and answered during it', async () => {
    server.rows = makeRows(1500)
    let answerWrite = () => {}
    server.beforeWrite = () => new Promise<void>((resolve) => (answerWrite = resolve))
    const write = createAscent(newAscent('try-today'))
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    answerWrite()
    await write
    page2.release()
    await load

    expect(getAscentsState().ascents.map((a) => a.id)).toContain('try-today')
  })

  it('a failed write puts back only its own row, not the list from before the load', async () => {
    server.rows = makeRows(10)
    server.failWrites = true
    let answerWrite = () => {}
    server.beforeWrite = () => new Promise<void>((resolve) => (answerWrite = resolve))
    const write = createAscent(newAscent('try-today'))
    // Let the write reach the server before the load starts and finishes.
    await new Promise((resolve) => setTimeout(resolve, 0))
    await loadAscents()

    answerWrite()
    await expect(write).rejects.toThrow('write failed')

    const ids = getAscentsState().ascents.map((a) => a.id)
    expect(ids).toHaveLength(10)
    expect(ids).not.toContain('try-today')
  })

  it('a failed write during a load leaves the row as the load read it', async () => {
    server.rows = makeRows(1500)
    await loadAscents()
    server.requests.length = 0
    server.failWrites = true
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    await expect(deleteAscent('a-00000')).rejects.toThrow('write failed')
    page2.release()
    await load

    expect(getAscentsState().ascents.map((a) => a.id)).toContain('a-00000')
    expect(getAscentsState().ascents).toHaveLength(1500)
  })
})

describe('loadAscents — only the latest load publishes', () => {
  it('drops an older load that finishes after a newer one', async () => {
    server.rows = makeRows(1500)
    const page2 = holdRequest(1)
    const older = loadAscents()
    await page2.reached

    server.rows = makeRows(10)
    await loadAscents()
    expect(getAscentsState().ascents).toHaveLength(10)

    page2.release()
    await older

    expect(getAscentsState().status).toBe('loaded')
    expect(getAscentsState().ascents).toHaveLength(10)
  })

  it('publishes nothing when the user signs out mid-load', async () => {
    server.rows = makeRows(2300)
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    // Sign-out: the store is cleared and the next page, read signed out, comes back
    // empty (row-level security), which looks like the last page.
    server.userId = null
    server.rows = []
    resetAscents()
    page2.release()
    await load

    expect(getAscentsState().status).toBe('idle')
    expect(getAscentsState().ascents).toHaveLength(0)
    expect(getAscentsSnapshot()).toHaveLength(0)
  })

  it('starts over when another user is signed in by the end of the load', async () => {
    server.rows = makeRows(2300)
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    // No reset in between: the load itself must notice the session changed.
    server.userId = 'u2'
    server.rows = makeRows(1200).map((r) => ({ ...r, id: `b-${r.id}` }))
    page2.release()
    await load

    // None of the first user's rows, all of the second user's.
    const ids = getAscentsState().ascents.map((a) => a.id)
    expect(getAscentsState().status).toBe('loaded')
    expect(ids).toHaveLength(1200)
    expect(ids.every((id) => id.startsWith('b-'))).toBe(true)
  })

  it('stops asking for pages once the store was reset', async () => {
    server.rows = makeRows(4500)
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    resetAscents()
    page2.release()
    await load

    expect(server.requests).toHaveLength(2)
  })
})

describe('settleAscents — a load that outlasts the cap', () => {
  it('hands the newest page to the history read without publishing a half-loaded logbook', async () => {
    server.rows = makeRows(2345)
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    await settleAscents(10)

    // The sent-today check reads this: today's rows are on the newest page.
    const snapshot = getAscentsSnapshot()
    expect(snapshot).toHaveLength(1000)
    expect(snapshot[0].id).toBe('a-00000')
    // The store itself still holds no part-loaded list.
    expect(getAscentsState().status).toBe('loading')
    expect(getAscentsState().ascents).toHaveLength(0)

    page2.release()
    await load
    expect(getAscentsSnapshot()).toHaveLength(2345)
  })

  it('includes a try logged during the load in that read', async () => {
    server.rows = makeRows(2345)
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    await createAscent(newAscent('try-today'))
    await settleAscents(10)

    expect(getAscentsSnapshot()[0].id).toBe('try-today')
    expect(getAscentsSnapshot()).toHaveLength(1001)

    page2.release()
    await load
  })

  it('lays the newest page over the list already shown on a reload', async () => {
    server.rows = makeRows(1500)
    await loadAscents()
    server.requests.length = 0
    // Another device logged a send; the reload has read it on page 1 and hangs on page 2.
    server.rows = [{ ...makeRows(1)[0], id: 'other-device', date: '2026-12-21T08:00:00.000Z' }, ...server.rows]
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    await settleAscents(10)

    const ids = getAscentsSnapshot().map((a) => a.id)
    expect(ids[0]).toBe('other-device')
    expect(ids).toHaveLength(1501)

    page2.release()
    await load
  })
})
