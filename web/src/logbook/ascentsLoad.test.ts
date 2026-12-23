// loadAscents must read the WHOLE logbook. Hosted PostgREST caps every read at 1000
// rows and hands back the first 1000 without an error, so a single unpaged select
// silently truncated logbooks past that size (#230). These tests drive a fake
// PostgREST that enforces the cap and answers the "rows after this one" filter the
// load pages with.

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
  /** Requests seen: the id of the row the page starts after (null = the first page)
   *  the order() calls, and whether an exact row count was asked for. */
  requests: [] as { afterId: string | null; orders: [string, boolean][]; counted: boolean }[],
  /** Fail the request with this index (0-based), or -1 for never. */
  failAt: -1,
  /** Fail every request whose index is in here. */
  failRequests: new Set<number>(),
  /** Called before each response; lets a test change the table between pages, or
   *  hold a page open by returning a promise. */
  beforeRespond: null as null | ((requestIndex: number) => void | Promise<void>),
  /** The signed-in user, or null for signed out. */
  userId: 'u1' as string | null,
  /** Called before each write answers; lets a test hold a write open, or fail just
   *  that write by answering 'fail'. */
  beforeWrite: null as null | (() => void | 'fail' | Promise<void | 'fail'>),
  /** Make every write fail. */
  failWrites: false,
  /** Make the session read fail the way an expired token with a failed refresh does:
   *  no session AND an error. */
  sessionError: null as string | null,
}))

const MAX_ROWS = 1000

vi.mock('../supabase/client', () => ({
  supabase: {
    auth: {
      getSession: async () =>
        server.sessionError
          ? { data: { session: null }, error: { message: server.sessionError } }
          : {
              data: { session: server.userId ? { user: { id: server.userId } } : null },
              error: null,
            },
    },
    from: () => {
      const orders: [string, boolean][] = []
      let limit = Infinity
      let after: { date: string; id: string } | null = null
      let counted = false
      const respond = async () => {
        const index = server.requests.length
        server.requests.push({ afterId: after?.id ?? null, orders, counted })
        await server.beforeRespond?.(index)
        if (index === server.failAt || server.failRequests.has(index)) {
          return { data: null, error: { message: 'network down' }, count: null }
        }
        const start = after
        const rows = start
          ? server.rows.filter(
              (r) => r.date < start.date || (r.date === start.date && r.id > start.id),
            )
          : server.rows
        // The cap applies whatever limit was asked for. The count does not: it is
        // every row the filters match.
        return {
          data: rows.slice(0, Math.min(limit, MAX_ROWS)),
          error: null,
          count: counted ? rows.length : null,
        }
      }
      const query = {
        select: (_columns?: string, options?: { count?: string }) => {
          counted = options?.count === 'exact'
          return query
        },
        eq: () => query,
        order: (column: string, opts?: { ascending?: boolean }) => {
          orders.push([column, opts?.ascending ?? true])
          return query
        },
        limit: (count: number) => {
          limit = count
          return query
        },
        // Only the one filter the load sends: older than a row, or the same instant
        // with a later id. Anything else is a bug in the query, so it throws.
        or: (filter: string) => {
          const m = /^date\.lt\."([^"]+)",and\(date\.eq\."([^"]+)",id\.gt\."([^"]+)"\)$/.exec(filter)
          if (!m || m[1] !== m[2]) throw new Error(`unexpected filter: ${filter}`)
          after = { date: m[1], id: m[3] }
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
              const outcome = await server.beforeWrite?.()
              return server.failWrites || outcome === 'fail'
                ? { data: null, error: { message: 'write failed' } }
                : { data: row, error: null }
            },
          }),
        }),
        // The day's-tries save (addAttemptTries): its lookup finds no row, and its
        // insert answers with the row it was given, like the upsert above.
        gte: () => query,
        lt: () => query,
        maybeSingle: async () => ({ data: null, error: null }),
        insert: (row: Record<string, unknown>) => ({
          select: () => ({
            single: async () => {
              const outcome = await server.beforeWrite?.()
              return server.failWrites || outcome === 'fail'
                ? { data: null, error: { message: 'write failed' } }
                : { data: row, error: null }
            },
          }),
        }),
        update: () => ({
          eq: async () => {
            const outcome = await server.beforeWrite?.()
            const failed = server.failWrites || outcome === 'fail'
            return { error: failed ? { message: 'write failed' } : null }
          },
        }),
      }
      return query
    },
  },
}))

import {
  addAttemptTries,
  createAscent,
  deleteAscent,
  getAscentsSnapshot,
  getAscentsState,
  loadAscents,
  reloadAscents,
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

/** Hold every request open. `answer(n)` lets the n-th request (0-based) answer. */
function holdRequests(): { answer: (n: number) => void } {
  const gates: (() => void)[] = []
  server.beforeRespond = () => new Promise<void>((resolve) => gates.push(resolve))
  return { answer: (n) => gates[n]() }
}

/** Run `body` with the clock moved on by `ms`: long enough ago, a load counts as hung. */
async function later<T>(ms: number, body: () => T | Promise<T>): Promise<T> {
  const clock = vi.spyOn(Date, 'now').mockReturnValue(Date.now() + ms)
  try {
    return await body()
  } finally {
    clock.mockRestore()
  }
}

/** Let everything already queued run (a fake request answers within a few turns). */
async function flush(): Promise<void> {
  for (let i = 0; i < 20; i++) await Promise.resolve()
}

/** Hold every write open. `answer(n, outcome)` lets the n-th write (0-based) answer. */
function holdWrites(): { answer: (n: number, outcome?: 'fail') => void } {
  const gates: ((outcome: void | 'fail') => void)[] = []
  server.beforeWrite = () => new Promise<void | 'fail'>((resolve) => gates.push(resolve))
  return { answer: (n, outcome) => gates[n](outcome) }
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
  server.failRequests.clear()
  server.beforeRespond = null
  server.userId = 'u1'
  server.beforeWrite = null
  server.failWrites = false
  server.sessionError = null
})

describe('loadAscents — reads past the 1000-row cap', () => {
  it('loads every row of a logbook larger than one page', async () => {
    server.rows = makeRows(2345)

    const state = await loadAndReadState()

    expect(state.status).toBe('loaded')
    expect(state.ascents).toHaveLength(2345)
    expect(state.ascents[0].id).toBe('a-00000')
    expect(state.ascents[2344].id).toBe('a-02344')
    // Each page starts after the last row of the one before.
    expect(server.requests.map((r) => r.afterId)).toEqual([null, 'a-00999', 'a-01999'])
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

  it('reads rows that share one timestamp across a page boundary once each', async () => {
    server.rows = makeRows(1500)
    // An imported day: rows 990–1010 carry the same instant, so the id breaks the tie.
    const sharedDate = server.rows[990].date
    for (let i = 990; i <= 1010; i++) server.rows[i] = { ...server.rows[i], date: sharedDate }

    const state = await loadAndReadState()

    const ids = state.ascents.map((a) => a.id)
    expect(ids).toHaveLength(1500)
    expect(new Set(ids).size).toBe(1500)
  })

  it('keeps one copy of a row that comes back on a later page', async () => {
    server.rows = makeRows(1500)
    // Another device moves a row already read to an older date between page 1 and
    // page 2, so page 2 holds it again.
    server.beforeRespond = (index) => {
      if (index !== 1) return
      const moved = { ...server.rows[5], date: server.rows[1200].date }
      server.rows = server.rows.filter((r) => r.id !== moved.id)
      server.rows.splice(1199, 0, moved)
    }

    const state = await loadAndReadState()

    const ids = state.ascents.map((a) => a.id)
    expect(ids).toHaveLength(1500)
    expect(new Set(ids).size).toBe(1500)
    expect(state.ascents.find((a) => a.id === 'a-00005')?.date).toBe(server.rows[1200].date)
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

  // The tries save changes the store only once the server has answered, so it is not
  // an optimistic write: the load has to be told of it all the same.
  it('keeps tries saved after their page was read', async () => {
    server.rows = makeRows(2345)
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    await addAttemptTries({
      sourceCatalogId: 'cat-new',
      problemName: 'New',
      problemGrade: '6A',
      boardLayoutId: 7,
      date: new Date(Date.UTC(2026, 11, 21, 9, 0, 0)).toISOString(),
      addTries: 3,
    })
    // A tap that cannot wait for the load sees the tries already.
    expect(getAscentsSnapshot()[0]).toMatchObject({ sourceCatalogId: 'cat-new', tries: 3 })
    page2.release()
    await load

    const state = getAscentsState()
    expect(state.status).toBe('loaded')
    expect(state.ascents).toHaveLength(2346)
    expect(state.ascents[0]).toMatchObject({ sourceCatalogId: 'cat-new', tries: 3, sent: false })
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

  it('keeps an edit that was sent before the load and answered during it', async () => {
    server.rows = makeRows(1500)
    await loadAscents()
    server.requests.length = 0
    const writes = holdWrites()
    const row = getAscentsSnapshot().find((a) => a.id === 'a-00000')!
    const write = updateAscent('a-00000', {
      date: row.date,
      votedGrade: '6A',
      tries: 9,
      stars: 0,
      comment: '',
      sent: true,
    })
    // The reload reads page 1 (with the row as it was) before the server takes the edit.
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    writes.answer(0)
    await write
    page2.release()
    await load

    expect(getAscentsState().ascents.find((a) => a.id === 'a-00000')?.tries).toBe(9)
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

describe('loadAscents — a read whose load has ended publishes nothing', () => {
  it('reads again beside a load that has hung, and drops the hung read if it answers later', async () => {
    server.rows = makeRows(1500)
    const page2 = holdRequest(1)
    const hung = loadAscents()
    await page2.reached

    // No page for longer than a load is given: the next call starts a second read.
    const now = Date.now()
    const clock = vi.spyOn(Date, 'now').mockReturnValue(now + 11_000)
    server.rows = makeRows(10)
    await loadAscents()
    clock.mockRestore()
    expect(getAscentsState().ascents).toHaveLength(10)

    page2.release()
    await hung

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

describe('loadAscents — a second call while a load is running', () => {
  it('joins the running load instead of starting over', async () => {
    server.rows = makeRows(2345)
    const page2 = holdRequest(1)
    const first = loadAscents()
    await page2.reached

    // Another screen mounts and asks for the logbook too.
    const second = loadAscents()
    page2.release()
    await Promise.all([first, second])

    expect(getAscentsState().status).toBe('loaded')
    expect(getAscentsState().ascents).toHaveLength(2345)
    expect(server.requests).toHaveLength(3)
  })

  it('a tap that started the load waits for the logbook, not for the first call to end', async () => {
    server.rows = makeRows(10)
    const gates: (() => void)[] = []
    server.beforeRespond = () => new Promise<void>((resolve) => gates.push(resolve))

    // Cold start: the tap kicks the load, then a screen asks for the logbook as well.
    const rowsSeenByTheTap = settleAscents(1000).then(() => getAscentsSnapshot().length)
    await flush()
    void loadAscents()
    await flush()
    // Answer the requests one at a time, oldest first.
    for (let i = 0; i < gates.length; i++) {
      gates[i]()
      await flush()
    }

    expect(await rowsSeenByTheTap).toBe(10)
  })
})

describe('reloadAscents — a change made on the server while a load is running', () => {
  it.each([
    ['a first load', false],
    ['a reload behind the list shown', true],
  ])('reads again after %s', async (_name, shown) => {
    server.rows = makeRows(1500)
    if (shown) await loadAscents()
    server.requests.length = 0
    const page2 = holdRequest(1)
    const running = loadAscents()
    await page2.reached

    // The newest row, which the running load has read already, goes.
    server.rows = server.rows.slice(1)
    const reload = reloadAscents()
    page2.release()
    await Promise.all([running, reload])

    expect(getAscentsState().ascents.map((a) => a.id)).not.toContain('a-00000')
    expect(getAscentsState().ascents).toHaveLength(1499)
  })

  it('reads once when nothing is running', async () => {
    server.rows = makeRows(10)
    await reloadAscents()
    expect(server.requests).toHaveLength(1)
  })

  it('leaves the store cleared when the user signs out while it waits', async () => {
    server.rows = makeRows(1500)
    const page2 = holdRequest(1)
    const running = loadAscents()
    await page2.reached
    const reload = reloadAscents()
    resetAscents()
    page2.release()
    await Promise.all([running, reload])
    expect(getAscentsState()).toMatchObject({ status: 'idle', ascents: [] })
  })
})

describe('loadAscents — a row that leaves the list between two pages', () => {
  it('still reads every other row when the user deletes one mid-load', async () => {
    server.rows = makeRows(2300)
    await loadAscents()
    server.requests.length = 0
    // Page 1 is read; the delete of a page-1 row reaches the server before page 2 is asked for.
    server.beforeRespond = (index) => {
      if (index === 1) server.rows = server.rows.filter((r) => r.id !== 'a-00005')
    }
    const page1 = loadAscents()
    await flush()
    await deleteAscent('a-00005')
    await page1

    const ids = getAscentsState().ascents.map((a) => a.id)
    expect(ids).not.toContain('a-00005')
    expect(ids).toContain('a-01000')
    expect(ids).toHaveLength(2299)
  })
})

describe('loadAscents — a write that fails after the load published', () => {
  it('puts back the row the load read, not the empty store from before a first load', async () => {
    // Today's attempt row is on the server with 3 tries; the store is still empty.
    server.rows = makeRows(1500)
    server.rows[0] = { ...server.rows[0], id: 'attempt-today', tries: 3, sent: false }
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    const writes = holdWrites()
    const write = createAscent(newAscent('attempt-today', { date: server.rows[0].date, tries: 5 }))
    await flush()
    page2.release()
    await load
    expect(getAscentsState().ascents.find((a) => a.id === 'attempt-today')?.tries).toBe(5)

    writes.answer(0, 'fail')
    await expect(write).rejects.toThrow('write failed')

    const row = getAscentsState().ascents.find((a) => a.id === 'attempt-today')
    expect(row?.tries).toBe(3)
    expect(getAscentsState().ascents).toHaveLength(1500)
  })

  it('puts a row back when its delete fails after a first load published', async () => {
    server.rows = makeRows(1500)
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    const writes = holdWrites()
    const write = deleteAscent('a-00000')
    await flush()
    page2.release()
    await load
    expect(getAscentsState().ascents.map((a) => a.id)).not.toContain('a-00000')

    writes.answer(0, 'fail')
    await expect(write).rejects.toThrow('write failed')

    expect(getAscentsState().ascents.map((a) => a.id)).toContain('a-00000')
    expect(getAscentsState().ascents).toHaveLength(1500)
  })
})

describe('loadAscents — two writes to one row while a load is running', () => {
  it('keeps the second write when the first one fails', async () => {
    server.rows = makeRows(1500)
    await loadAscents()
    server.requests.length = 0
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    const row = getAscentsSnapshot().find((a) => a.id === 'a-00000')!
    const patch = { date: row.date, votedGrade: '6A', stars: 0, comment: '', sent: true }
    const writes = holdWrites()
    const first = updateAscent('a-00000', { ...patch, tries: 5 })
    const second = updateAscent('a-00000', { ...patch, tries: 7 })
    await flush()
    writes.answer(0, 'fail')
    await expect(first).rejects.toThrow('write failed')
    writes.answer(1)
    await second
    page2.release()
    await load

    expect(getAscentsState().ascents.find((a) => a.id === 'a-00000')?.tries).toBe(7)
  })
})

describe('loadAscents — the session cannot be read', () => {
  it('reports an error and keeps the rows shown when the load cannot start', async () => {
    server.rows = makeRows(10)
    await loadAscents()

    server.sessionError = 'Failed to fetch'
    const state = await loadAndReadState()

    expect(state.status).toBe('error')
    expect(state.ascents).toHaveLength(10)
  })

  it('reports an error and keeps the rows shown when the session is lost mid-load', async () => {
    server.rows = makeRows(2300)
    await loadAscents()
    server.requests.length = 0
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached

    // The access token expired and the refresh failed: no session, an error, and the
    // next page, read with the public key, comes back empty.
    server.sessionError = 'Failed to fetch'
    server.rows = []
    page2.release()
    await load

    expect(getAscentsState().status).toBe('error')
    expect(getAscentsState().ascents).toHaveLength(2300)
  })
})

describe('loadAscents — a slow load is not thrown away', () => {
  it('publishes a slow read that answers after another read was started beside it', async () => {
    server.rows = makeRows(800)
    const requests = holdRequests()
    const first = loadAscents()
    await flush()

    // No page for longer than a load is given, and another screen asks: a second
    // read starts, but the first one is still on its way.
    const second = later(11_000, () => loadAscents())
    await flush()
    expect(server.requests).toHaveLength(2)

    requests.answer(0)
    await Promise.all([first, second])

    expect(getAscentsState().status).toBe('loaded')
    expect(getAscentsState().ascents).toHaveLength(800)
  })

  it('publishes once: the read that answers second is dropped', async () => {
    server.rows = makeRows(800)
    const requests = holdRequests()
    const first = loadAscents()
    await flush()
    void later(11_000, () => loadAscents())
    await flush()
    requests.answer(0)
    await first
    const published = getAscentsState().ascents

    requests.answer(1)
    await flush()

    expect(getAscentsState().ascents).toBe(published)
    expect(server.requests).toHaveLength(2)
  })

  it('a third call inside the wait joins instead of starting a third read', async () => {
    server.rows = makeRows(800)
    const requests = holdRequests()
    void loadAscents()
    await flush()
    // Both calls come 11 s after the load started; the second read has only just begun.
    const clock = vi.spyOn(Date, 'now').mockReturnValue(Date.now() + 11_000)
    void loadAscents()
    await flush()
    const third = loadAscents()
    await flush()
    clock.mockRestore()

    expect(server.requests).toHaveLength(2)
    requests.answer(1)
    await third
    expect(getAscentsState().ascents).toHaveLength(800)
  })

  it('ignores a failure of the older read while the newer one is still reading', async () => {
    server.rows = makeRows(800)
    server.failRequests.add(0)
    const requests = holdRequests()
    const first = loadAscents()
    await flush()
    void later(11_000, () => loadAscents())
    await flush()

    requests.answer(0)
    await flush()
    expect(getAscentsState().status).toBe('loading')

    requests.answer(1)
    await first
    expect(getAscentsState().status).toBe('loaded')
    expect(getAscentsState().ascents).toHaveLength(800)
  })

  it('fails the load when the newest read fails, and drops the older one', async () => {
    server.rows = makeRows(800)
    server.failRequests.add(1)
    const requests = holdRequests()
    const first = loadAscents()
    await flush()
    void later(11_000, () => loadAscents())
    await flush()

    requests.answer(1)
    await first
    expect(getAscentsState().status).toBe('error')

    requests.answer(0)
    await flush()
    expect(getAscentsState().status).toBe('error')
    expect(getAscentsState().ascents).toHaveLength(0)
  })
})

describe('loadAscents — a reload behind a list already shown', () => {
  it("keeps the status 'loaded' while it reads, then shows what it read", async () => {
    server.rows = makeRows(2345)
    await loadAscents()
    const statuses: string[] = []
    server.rows = [{ ...makeRows(1)[0], id: 'other-device', date: '2026-12-21T08:00:00.000Z' }, ...server.rows]
    server.beforeRespond = () => void statuses.push(getAscentsState().status)

    await loadAscents()

    expect(statuses).toEqual(['loaded', 'loaded', 'loaded'])
    expect(getAscentsState().status).toBe('loaded')
    expect(getAscentsState().ascents).toHaveLength(2346)
    expect(getAscentsState().ascents[0].id).toBe('other-device')
  })

  it("is 'loading' again when the list shown is another user's", async () => {
    server.rows = makeRows(10)
    await loadAscents()
    // No reset in between (no screen saw the sign-out): the next user's load must
    // not leave the first user's list marked as loaded.
    server.userId = 'u2'
    server.rows = makeRows(20).map((r) => ({ ...r, id: `b-${r.id}` }))
    const page1 = holdRequest(0)
    server.requests.length = 0
    const load = loadAscents()
    await page1.reached

    expect(getAscentsState().status).toBe('loading')

    page1.release()
    await load
    expect(getAscentsState().ascents).toHaveLength(20)
  })

  it("is 'loading' on a retry after a failed load", async () => {
    server.rows = makeRows(10)
    await loadAscents()
    server.requests.length = 0
    server.failAt = 0
    await loadAscents()
    expect(getAscentsState().status).toBe('error')

    server.failAt = -1
    const retry = holdRequest(1)
    const load = loadAscents()
    await retry.reached
    expect(getAscentsState().status).toBe('loading')
    retry.release()
    await load
    expect(getAscentsState().status).toBe('loaded')
  })

  it('a tap still waits for that reload, up to its cap', async () => {
    server.rows = makeRows(10)
    await loadAscents()
    server.requests.length = 0
    const page1 = holdRequest(0)
    const load = loadAscents()
    await page1.reached

    let settled = false
    const tap = settleAscents(1000).then(() => (settled = true))
    await flush()
    expect(settled).toBe(false)

    page1.release()
    await load
    await tap
    expect(settled).toBe(true)
  })
})

describe('loadAscents — the row count guard', () => {
  it('asks for the row count with the first page only', async () => {
    server.rows = makeRows(2345)

    await loadAscents()

    expect(server.requests.map((r) => r.counted)).toEqual([true, false, false])
  })

  it('fails the load when the pages hold fewer rows than the first page counted', async () => {
    server.rows = makeRows(2300)
    // Page 2 is read signed out (row-level security answers with nothing) although
    // the session reads fine again by the end of the load.
    server.beforeRespond = (index) => {
      if (index === 1) server.rows = []
    }

    const state = await loadAndReadState()

    expect(state.status).toBe('error')
    expect(state.error).toMatch(/1000 of 2300/)
    expect(state.ascents).toHaveLength(0)
  })

  it('keeps the complete list shown when a reload comes back short', async () => {
    server.rows = makeRows(2300)
    await loadAscents()
    server.requests.length = 0
    server.beforeRespond = (index) => {
      if (index === 1) server.rows = []
    }

    const state = await loadAndReadState()

    expect(state.status).toBe('error')
    expect(state.ascents).toHaveLength(2300)
  })

  it('does not count a row this device deleted before its page was read', async () => {
    server.rows = makeRows(2300)
    await loadAscents()
    server.requests.length = 0
    // The delete of a page-3 row reaches the server after page 1 counted it and
    // before page 3 is read.
    const page2 = holdRequest(1)
    const load = loadAscents()
    await page2.reached
    server.rows = server.rows.filter((r) => r.id !== 'a-02100')
    await deleteAscent('a-02100')
    page2.release()
    await load

    expect(getAscentsState().status).toBe('loaded')
    expect(getAscentsState().ascents).toHaveLength(2299)
  })

  it('accepts more rows than were counted: one logged elsewhere mid-load', async () => {
    server.rows = makeRows(1500)
    server.beforeRespond = (index) => {
      if (index !== 1) return
      const oldest = server.rows[server.rows.length - 1]
      server.rows = [...server.rows, { ...oldest, id: 'z-backdated', date: '2020-01-01T00:00:00.000Z' }]
    }

    const state = await loadAndReadState()

    expect(state.status).toBe('loaded')
    expect(state.ascents).toHaveLength(1501)
  })
})
