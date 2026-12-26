import 'fake-indexeddb/auto'
import { IDBFactory } from 'fake-indexeddb'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import {
  clearSlab,
  countSlab,
  fetchCatalogDeltas,
  getCatalogProblemsByIds,
  pullCatalogProblems,
  readSlab,
  rebuildSlab,
  resyncSlab,
  syncSlab,
  syncWholeSlab,
} from './catalogSync'

// The module-level supabase client `syncSlab` uses. One fake, reconfigured per test via
// `h`: `pages` is served window-by-window keyed on the `range()` offset, and any offset in
// `failFrom` errors instead. (`fetchCatalogDeltas` takes its client explicitly, so the
// pagination tests below ignore this.)
const h = vi.hoisted(() => ({
  pages: [] as Record<string, unknown>[][],
  failFrom: [] as number[],
  rangeCalls: [] as number[],
  /** The server's rows by id, for `in()`; null = it cannot be reached. */
  byId: {} as Record<string, Record<string, unknown>> | null,
  inCalls: [] as string[][],
  /** The server's answer to a `count` request; null = it cannot be reached. */
  serverCount: 0 as number | null,
  /** Runs while the request for this offset is under way. */
  during: {} as Record<number, () => Promise<unknown>>,
}))

vi.mock('../supabase/client', () => {
  let cursor = ''
  const builder: Record<string, unknown> = {
    from: () => builder,
    select: (_cols: string, opts?: { head?: boolean }) => {
      if (!opts?.head) return builder
      const { serverCount } = h
      const answer = Promise.resolve(
        serverCount === null ? { count: null, error: { message: 'no count' } } : { count: serverCount, error: null },
      )
      const counting = Object.assign(answer, { eq: () => counting })
      return counting
    },
    eq: () => builder,
    gte: (_col: string, value: string) => {
      cursor = value
      return builder
    },
    order: () => builder,
    in: (_col: string, ids: string[]) => {
      h.inCalls.push(ids)
      const { byId } = h
      return Promise.resolve(
        byId ? { data: ids.flatMap((id) => byId[id] ?? []), error: null } : { data: null, error: { message: 'offline' } },
      )
    },
    range: async (from: number) => {
      h.rangeCalls.push(from)
      const meanwhile = h.during[from]
      delete h.during[from]
      await meanwhile?.()
      if (h.failFrom.includes(from)) {
        return Promise.resolve({ data: null, error: { message: `page ${from} boom` } })
      }
      // Pages are indexed by cumulative offset, matching the caller's `from += page.length`.
      let offset = 0
      const pages = h.pages.map((page) => page.filter((row) => String(row.updated_at) >= cursor))
      for (const page of pages.filter((p) => p.length > 0)) {
        if (offset === from) return Promise.resolve({ data: page, error: null })
        offset += page.length
      }
      return Promise.resolve({ data: [], error: null })
    },
  }
  return { supabase: builder, isConfigured: true }
})

// A minimal chainable stand-in for the supabase query builder: every filter/order
// method returns the builder; range() resolves the next queued page. We only assert on
// pagination behaviour, so page rows can be opaque.
function makeClient(pages: unknown[][], opts: { error?: unknown } = {}) {
  const rangeCalls: Array<[number, number]> = []
  const gteArgs: string[] = []
  let i = 0
  const builder: Record<string, unknown> = {
    from: vi.fn(() => builder),
    select: vi.fn(() => builder),
    eq: vi.fn(() => builder),
    gte: vi.fn((_col: string, val: string) => {
      gteArgs.push(val)
      return builder
    }),
    order: vi.fn(() => builder),
    range: vi.fn((from: number, to: number) => {
      rangeCalls.push([from, to])
      if (opts.error) return Promise.resolve({ data: null, error: opts.error })
      return Promise.resolve({ data: pages[i++] ?? [], error: null })
    }),
  }
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  return { client: builder as any, rangeCalls, gteArgs }
}

const row = (id: string) => ({ source_catalog_id: id })

describe('fetchCatalogDeltas', () => {
  it('accumulates every page and stops on the first empty page', async () => {
    const { client, rangeCalls } = makeClient([
      [row('a'), row('b')],
      [row('c')],
      [], // empty -> terminate
    ])
    const rows = await fetchCatalogDeltas(client, 7, 40, '1970-01-01T00:00:00+00:00')
    expect(rows.map((r) => (r as { source_catalog_id: string }).source_catalog_id)).toEqual(['a', 'b', 'c'])
    // Advances by the rows actually returned, not a fixed stride: 0 -> 2 -> 3.
    expect(rangeCalls.map(([from]) => from)).toEqual([0, 2, 3])
  })

  it('keeps paging when the server caps pages BELOW the requested size (the truncation bug)', async () => {
    // Every page is shorter than PAGE_SIZE (1000) yet non-empty: the old `length < PAGE_SIZE`
    // break would have stopped after page 1 and silently truncated the slab.
    const { client } = makeClient([[row('a'), row('b')], [row('c'), row('d')], []])
    const rows = await fetchCatalogDeltas(client, 7, 40, '1970-01-01T00:00:00+00:00')
    expect(rows).toHaveLength(4)
  })

  it('filters with >= cursor so a row sharing the cursor timestamp is not skipped', async () => {
    const { client, gteArgs } = makeClient([[]])
    await fetchCatalogDeltas(client, 7, 40, '2026-01-01T00:00:00+00:00')
    expect(gteArgs).toEqual(['2026-01-01T00:00:00+00:00'])
  })

  it('propagates a query error instead of returning a partial slab', async () => {
    const { client, rangeCalls } = makeClient([], { error: { message: 'boom' } })
    await expect(fetchCatalogDeltas(client, 7, 40, '1970-01-01T00:00:00+00:00')).rejects.toBeDefined()
    // Retried before giving up: one flaky page must not discard the pages already fetched.
    expect(rangeCalls).toHaveLength(3)
  })

  it('retries a transient page failure and completes the pull', async () => {
    const pages = [[row('a')], [row('b')], []]
    let i = 0
    let failedOnce = false
    const builder: Record<string, unknown> = {
      from: () => builder,
      select: () => builder,
      eq: () => builder,
      gte: () => builder,
      order: () => builder,
      range: () => {
        if (i === 1 && !failedOnce) {
          failedOnce = true
          return Promise.resolve({ data: null, error: { message: 'flaky' } })
        }
        return Promise.resolve({ data: pages[i++] ?? [], error: null })
      },
    }
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const rows = await fetchCatalogDeltas(builder as any, 7, 40, '1970-01-01T00:00:00+00:00')
    expect(rows).toHaveLength(2)
  })
})

// ─── syncSlab / cache maintenance (IndexedDB-backed) ──────────────────────────

const catalogRow = (id: string, updatedAt: string, over: Record<string, unknown> = {}) => ({
  source_catalog_id: id,
  layout_id: 7,
  angle: 40,
  name: `Problem ${id}`,
  grade: '6B',
  user_grade: null,
  setter: 'setter',
  stars: 3,
  repeats: 10,
  is_benchmark: false,
  method: null,
  holds: [],
  updated_at: updatedAt,
  deleted: false,
  ...over,
})

const CURSOR_KEY = 'catalogCursor.7_40'

describe('syncSlab cache maintenance', () => {
  beforeEach(() => {
    // Fresh IndexedDB + localStorage per test so slabs and cursors can't leak between them.
    globalThis.indexedDB = new IDBFactory()
    localStorage.clear()
    h.pages = []
    h.failFrom = []
    h.rangeCalls = []
  })

  it('keeps the pages that landed when a later page fails, and resumes from there', async () => {
    h.pages = [
      [catalogRow('a', '2026-01-01T00:00:00+00:00'), catalogRow('b', '2026-01-02T00:00:00+00:00')],
      [catalogRow('c', '2026-01-03T00:00:00+00:00')],
    ]
    h.failFrom = [2] // second window dies, after page one committed

    const first = await syncSlab(7, 40)
    expect(first.synced).toBe(false)
    expect(first.error).toContain('boom')
    // The all-or-nothing version discarded these; they must be cached and the cursor
    // parked on the last committed page.
    expect(first.problems.map((p) => p.source_catalog_id)).toEqual(['a', 'b'])
    expect(localStorage.getItem(CURSOR_KEY)).toBe('2026-01-02T00:00:00+00:00')

    // Retry: the network recovers and the pull picks up where it stopped.
    h.failFrom = []
    h.pages = [[catalogRow('c', '2026-01-03T00:00:00+00:00')]]
    const second = await syncSlab(7, 40)
    expect(second.synced).toBe(true)
    expect(second.problems.map((p) => p.source_catalog_id)).toEqual(['a', 'b', 'c'])
    expect(localStorage.getItem(CURSOR_KEY)).toBe('2026-01-03T00:00:00+00:00')
  })

  it('applies deletions and counts only the requested slab', async () => {
    h.pages = [
      [
        catalogRow('a', '2026-01-01T00:00:00+00:00'),
        catalogRow('b', '2026-01-01T00:00:00+00:00'),
        catalogRow('other', '2026-01-01T00:00:00+00:00', { layout_id: 5, angle: 25 }),
        catalogRow('a', '2026-01-02T00:00:00+00:00', { deleted: true }),
      ],
    ]
    await syncSlab(7, 40)
    expect(await countSlab(7, 40)).toBe(1)
    expect(await countSlab(5, 25)).toBe(1)
  })

  it('clearSlab drops that slab and its cursor, leaving other boards cached', async () => {
    h.pages = [
      [
        catalogRow('a', '2026-01-01T00:00:00+00:00'),
        catalogRow('other', '2026-01-01T00:00:00+00:00', { layout_id: 5, angle: 25 }),
      ],
    ]
    await syncSlab(7, 40)
    expect(localStorage.getItem(CURSOR_KEY)).not.toBeNull()

    await clearSlab(7, 40)
    expect(await countSlab(7, 40)).toBe(0)
    expect(await countSlab(5, 25)).toBe(1)
    expect(localStorage.getItem(CURSOR_KEY)).toBeNull()
  })

  it('rebuildSlab re-downloads from scratch and prunes rows the server no longer has', async () => {
    h.pages = [[catalogRow('stale', '2026-01-01T00:00:00+00:00'), catalogRow('a', '2026-01-01T00:00:00+00:00')]]
    await syncSlab(7, 40)
    expect(await countSlab(7, 40)).toBe(2)

    // The server dropped `stale` without a tombstone (a re-import) — only a rebuild,
    // which wipes first, can notice.
    h.pages = [[catalogRow('a', '2026-01-01T00:00:00+00:00')]]
    h.rangeCalls = []
    const result = await rebuildSlab(7, 40)
    expect(result.synced).toBe(true)
    expect(result.problems.map((p) => p.source_catalog_id)).toEqual(['a'])
    // Re-pulled from the epoch, not from the cursor the earlier sync parked.
    expect(h.rangeCalls[0]).toBe(0)
    expect(await readSlab(7, 40)).toHaveLength(1)
  })

  it('leaves the slab empty but recoverable when a rebuild cannot reach the server', async () => {
    h.pages = [[catalogRow('a', '2026-01-01T00:00:00+00:00')]]
    await syncSlab(7, 40)

    h.failFrom = [0]
    const failed = await rebuildSlab(7, 40)
    expect(failed.synced).toBe(false)
    expect(failed.problems).toEqual([])

    h.failFrom = []
    const recovered = await syncSlab(7, 40)
    expect(recovered.synced).toBe(true)
    expect(recovered.problems).toHaveLength(1)
  })

  it('a rebuild started while a sync writes a page still gets every row', async () => {
    h.pages = ['a', 'b', 'c'].map((id, i) => [catalogRow(id, `2026-01-0${i + 1}T00:00:00+00:00`)])
    const put = IDBObjectStore.prototype.put
    let rebuild: Promise<unknown> | null = null
    const spy = vi.spyOn(IDBObjectStore.prototype, 'put').mockImplementation(function (this: IDBObjectStore, row) {
      if ((row as { source_catalog_id: string }).source_catalog_id === 'b') rebuild ??= rebuildSlab(7, 40)
      return put.call(this, row)
    })
    await syncSlab(7, 40)
    await rebuild
    spy.mockRestore()
    expect(rebuild).not.toBeNull()
    expect((await readSlab(7, 40)).map((p) => p.source_catalog_id)).toEqual(['a', 'b', 'c'])
  })
})

describe('resyncSlab over a running sync', () => {
  it('keeps its place when it fails partway, so the next sync goes on from there', async () => {
    const row = (id: string, i: number) => catalogRow(id, `2026-01-0${i}T00:00:00+00:00`)
    await clearSlab(7, 40)
    // A cache that lacks the older rows, with its cursor past them.
    h.pages = [[row('c', 3)]]
    await syncSlab(7, 40)
    h.pages = [[row('a', 1)], [row('b', 2)], [row('c', 3)]]
    h.failFrom = [1]
    const put = IDBObjectStore.prototype.put
    let resync: ReturnType<typeof resyncSlab> | null = null
    const spy = vi.spyOn(IDBObjectStore.prototype, 'put').mockImplementation(function (this: IDBObjectStore, value) {
      resync ??= resyncSlab(7, 40)
      return put.call(this, value)
    })
    const overtaken = await syncSlab(7, 40)
    expect((await resync!).synced).toBe(false)
    spy.mockRestore()
    expect(overtaken).toMatchObject({ synced: false, superseded: true })
    h.failFrom = []
    await syncSlab(7, 40)
    expect((await readSlab(7, 40)).map((p) => p.source_catalog_id)).toEqual(['a', 'b', 'c'])
  })
})

describe('syncWholeSlab', () => {
  const ids = (problems: { source_catalog_id: string }[]) => problems.map((p) => p.source_catalog_id)
  beforeEach(() => {
    globalThis.indexedDB = new IDBFactory()
    localStorage.clear()
    h.pages = ['a', 'b', 'c'].map((id, i) => [catalogRow(id, `2026-01-0${i + 1}T00:00:00+00:00`)])
    h.failFrom = []
    h.rangeCalls = []
    h.serverCount = 3
    h.during = {}
  })

  it('refills a cache whose rows were evicted below a cursor that survived', async () => {
    await syncSlab(7, 40)
    globalThis.indexedDB = new IDBFactory()
    // The plain sync calls this a success with one row of three.
    expect(await syncSlab(7, 40)).toMatchObject({ synced: true, problems: [{ source_catalog_id: 'c' }] })

    const whole = await syncWholeSlab(7, 40)
    expect(whole.synced).toBe(true)
    expect(ids(whole.problems)).toEqual(['a', 'b', 'c'])
  })

  it('does not pull a whole slab again', async () => {
    h.serverCount = 2 // a row removed without a tombstone stays cached: more is fine
    expect((await syncWholeSlab(7, 40)).synced).toBe(true)
    expect(h.rangeCalls).toEqual([0, 1, 2, 3])
  })

  it('is not synced when still short after a full pull, or when the count fails', async () => {
    h.serverCount = 4
    expect(await syncWholeSlab(7, 40)).toMatchObject({ synced: false, error: expect.stringContaining('3 of 4') })
    h.serverCount = null
    expect(await syncWholeSlab(7, 40)).toMatchObject({ synced: false, error: 'no count' })
  })

  it('a slab emptied during the last, empty page is not passed off as synced', async () => {
    h.during = { 3: () => clearSlab(7, 40) }
    expect(await syncSlab(7, 40)).toMatchObject({ synced: false, superseded: true })
  })
})

describe('pullCatalogProblems', () => {
  const ids = async (...wanted: string[]) => [...(await getCatalogProblemsByIds(wanted)).keys()]
  beforeEach(() => {
    h.inCalls = []
    h.byId = {}
  })

  it('brings missing rows, updates held ones and drops retired ones, and leaves the cursor', async () => {
    h.pages = [[catalogRow('a', '2026-01-01T00:00:00+00:00', { is_benchmark: true }), catalogRow('b', '2026-01-01T00:00:00+00:00')]]
    await syncSlab(7, 40)
    const cursor = localStorage.getItem(CURSOR_KEY)
    h.byId = {
      a: catalogRow('a', '2026-02-01T00:00:00+00:00', { is_benchmark: false }),
      b: catalogRow('b', '2026-02-01T00:00:00+00:00', { deleted: true }),
      c: catalogRow('c', '2026-02-01T00:00:00+00:00'),
    }
    expect([...(await pullCatalogProblems(['a', 'b', 'c']))!.keys()]).toEqual(['a', 'c'])
    expect(await ids('a', 'b', 'c')).toEqual(['a', 'c'])
    expect((await getCatalogProblemsByIds(['a'])).get('a')?.is_benchmark).toBe(false)
    expect(localStorage.getItem(CURSOR_KEY)).toBe(cursor)
  })

  it('keeps a held row that is newer than the answer', async () => {
    h.pages = [[catalogRow('a', '2026-03-01T00:00:00+00:00', { deleted: false, name: 'new' })]]
    await syncSlab(7, 40)
    h.byId = { a: catalogRow('a', '2026-02-01T00:00:00+00:00', { name: 'old' }) }
    await pullCatalogProblems(['a'])
    expect((await getCatalogProblemsByIds(['a'])).get('a')?.name).toBe('new')
  })

  it('does not bring back one that a sync has removed meanwhile', async () => {
    h.pages = [[catalogRow('a', '2026-01-01T00:00:00+00:00')]]
    await syncSlab(7, 40)
    // Retired after the server read it for this answer, and the catalog has synced past that.
    h.pages = [[catalogRow('a', '2026-03-01T00:00:00+00:00', { deleted: true }), catalogRow('z', '2026-03-02T00:00:00+00:00')]]
    await syncSlab(7, 40)
    h.byId = { a: catalogRow('a', '2026-01-01T00:00:00+00:00') }
    await pullCatalogProblems(['a'])
    expect(await ids('a', 'z')).toEqual(['z'])
  })

  it('asks in short requests, and says when the server cannot be reached', async () => {
    await pullCatalogProblems(Array.from({ length: 250 }, (_, i) => `p${i}`))
    expect(h.inCalls.map((c) => c.length)).toEqual([100, 100, 50])
    h.byId = null
    expect(await pullCatalogProblems(['a'])).toBeNull()
  })
})
