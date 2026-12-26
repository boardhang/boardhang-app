import { act, renderHook } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import {
  __resetBenchmarkNewsForTests,
  clearBenchmarkNewsCache,
  filterNewsIds,
  getWatermark,
  markSeen,
  clearNewBenchmarks,
  newBenchmarksCutoff,
  newBenchmarksSince,
  reachesBackTo,
  recordNewBenchmarksVisit,
  recentBenchmarks,
  refreshBenchmarkNews,
  refreshRecentBenchmarks,
  syncBenchmarkNewsIdentity,
  unseenCount,
  useHomeVisitor,
  useNewBenchmarksSince,
  useRecentBenchmarksStatus,
} from './benchmarkNewsStore'

// Configurable Supabase whose select→eq→eq→is→gt→order→limit chain resolves to a queued
// response per (layout_id, angle). Missing pairs resolve to an empty page — the "no unseen" case.
interface Row {
  source_catalog_id: string
  created_at: string
}
interface Query {
  layoutId?: number
  angle?: number
  discardedIsNull?: boolean
  gt?: string
}

const h = vi.hoisted(() => ({
  responses: {} as Record<string, { data: Row[] | null; error: unknown }>,
  errorOnce: false,
  calls: [] as Query[],
  // When set, `limit()` returns an unresolved Promise and pushes its resolver here — the test
  // controls when the fetch actually completes so we can exercise the fetch-vs-markSeen race
  // deterministically (finding #1).
  hold: false as boolean,
  pending: [] as Array<{ resolve: (v: { data: Row[] | null; error: unknown }) => void; q: Query }>,
}))

vi.mock('../supabase/client', () => {
  const makeBuilder = () => {
    const q: Query = {}
    const b = {
      select: () => b,
      eq: (col: string, val: number) => {
        if (col === 'layout_id') q.layoutId = val
        if (col === 'angle') q.angle = val
        return b
      },
      is: (_col: string, v: null) => {
        if (v === null) q.discardedIsNull = true
        return b
      },
      gt: (_col: string, v: string) => {
        q.gt = v
        return b
      },
      order: () => b,
      limit: () => {
        h.calls.push(q)
        if (h.hold) {
          return new Promise((resolve) => {
            h.pending.push({ resolve, q })
          })
        }
        if (h.errorOnce) {
          h.errorOnce = false
          return Promise.resolve({ data: null, error: { message: 'boom' } })
        }
        const k = `${q.layoutId}_${q.angle}`
        return Promise.resolve(h.responses[k] ?? { data: [], error: null })
      },
    }
    return b
  }
  return { supabase: { from: () => makeBuilder() }, isConfigured: true }
})

/** Flush all held fetch resolvers with each query's queued response. */
function flushHeldFetches(): void {
  const drained = h.pending.splice(0)
  for (const { resolve, q } of drained) {
    const k = `${q.layoutId}_${q.angle}`
    resolve(h.responses[k] ?? { data: [], error: null })
  }
}

beforeEach(() => {
  localStorage.clear()
  __resetBenchmarkNewsForTests()
  h.responses = {}
  h.errorOnce = false
  h.calls = []
  h.hold = false
  h.pending = []
})

describe('benchmarkNewsStore watermark', () => {
  it('has no watermark before first touch, then seeds a value ≥ now (R4)', async () => {
    expect(getWatermark(7, 40)).toBeNull()
    const before = Date.now()
    await refreshBenchmarkNews([{ layoutId: 7, angle: 40 }])
    const seeded = getWatermark(7, 40)
    expect(seeded).not.toBeNull()
    expect(Date.parse(seeded!)).toBeGreaterThanOrEqual(before)
  })

  it('advances the watermark to now() and clears the slab count on markSeen', async () => {
    h.responses['7_40'] = {
      data: [
        { source_catalog_id: 'p1', created_at: new Date(Date.now() + 60_000).toISOString() },
        { source_catalog_id: 'p2', created_at: new Date(Date.now() + 30_000).toISOString() },
      ],
      error: null,
    }
    await refreshBenchmarkNews([{ layoutId: 7, angle: 40 }])
    expect(unseenCount(7, 40)).toBe(2)
    markSeen(7, 40)
    expect(unseenCount(7, 40)).toBe(0)
    // The watermark now sits at (approximately) now(); a subsequent fetch with the same
    // future-dated rows still returns them because the mock ignores gt, but the STORE would
    // otherwise re-query with a newer watermark. Verified via the "sends gt watermark" test.
  })
})

describe('refreshBenchmarkNews query shape', () => {
  it('sends layout+angle+is(discarded_at,null)+gt(created_at, watermark) per slab', async () => {
    // Pre-seed a watermark so the gt value is predictable.
    localStorage.setItem('benchmarkSeen_7_40', '2026-07-01T00:00:00.000Z')
    localStorage.setItem('benchmarkSeen_5_25', '2026-06-15T00:00:00.000Z')
    await refreshBenchmarkNews([
      { layoutId: 7, angle: 40 },
      { layoutId: 5, angle: 25 },
    ])
    expect(h.calls).toHaveLength(2)
    const call7 = h.calls.find((c) => c.layoutId === 7 && c.angle === 40)!
    const call5 = h.calls.find((c) => c.layoutId === 5 && c.angle === 25)!
    expect(call7).toMatchObject({
      layoutId: 7,
      angle: 40,
      discardedIsNull: true,
      gt: '2026-07-01T00:00:00.000Z',
    })
    expect(call5).toMatchObject({
      layoutId: 5,
      angle: 25,
      discardedIsNull: true,
      gt: '2026-06-15T00:00:00.000Z',
    })
  })

  it('caches per-slab rows in returned (fresh-first) order', async () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    h.responses['7_40'] = {
      data: [
        { source_catalog_id: 'fresh', created_at: '2026-07-20T00:00:00.000Z' },
        { source_catalog_id: 'older', created_at: '2026-07-10T00:00:00.000Z' },
      ],
      error: null,
    }
    await refreshBenchmarkNews([{ layoutId: 7, angle: 40 }])
    expect(unseenCount(7, 40)).toBe(2)
    expect(filterNewsIds(7, 40, () => true)).toEqual(['fresh', 'older'])
  })

  it('degrades to zero unseen on a server error (boards drawer stays offline-usable)', async () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    h.errorOnce = true
    await refreshBenchmarkNews([{ layoutId: 7, angle: 40 }])
    expect(unseenCount(7, 40)).toBe(0)
  })

  it('respects the caller-supplied climbable / hold-set filter for the counted subset (R1)', async () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    h.responses['7_40'] = {
      data: [
        { source_catalog_id: 'p-climbable-a', created_at: '2026-07-20T00:00:00.000Z' },
        { source_catalog_id: 'p-not', created_at: '2026-07-19T00:00:00.000Z' },
        { source_catalog_id: 'p-climbable-b', created_at: '2026-07-18T00:00:00.000Z' },
      ],
      error: null,
    }
    await refreshBenchmarkNews([{ layoutId: 7, angle: 40 }])
    const climbable = filterNewsIds(7, 40, (id) => id.startsWith('p-climbable'))
    expect(climbable).toEqual(['p-climbable-a', 'p-climbable-b'])
    expect(climbable).toHaveLength(2)
  })
})

describe('fetch-vs-markSeen race (finding #1)', () => {
  // The reviewed bug: an in-flight `refreshBenchmarkNews` resolves AFTER `markSeen`, and
  // repopulates the cache with the pre-clear result set — the banner and dot resurrect for
  // 1-2s until the next refresh. The generation-counter guard drops the stale result.
  it('discards an in-flight refresh whose slab was markSeen while it was pending', async () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    h.responses['7_40'] = {
      data: [{ source_catalog_id: 'stale', created_at: '2026-07-20T00:00:00.000Z' }],
      error: null,
    }
    h.hold = true
    // Fire the slow fetch (leave it pending in h.pending).
    const inFlight = refreshBenchmarkNews([{ layoutId: 7, angle: 40 }])
    expect(unseenCount(7, 40)).toBe(0)  // no snapshot cached yet
    // User taps Dismiss while the fetch is in flight → markSeen bumps the slab generation.
    markSeen(7, 40)
    expect(unseenCount(7, 40)).toBe(0)
    // Fetch resolves LATE with the pre-dismiss row set. Guard must drop it.
    flushHeldFetches()
    await inFlight
    expect(unseenCount(7, 40)).toBe(0)
    expect(filterNewsIds(7, 40, () => true)).toEqual([])
  })

  it('preserves the result when no mutation happened during the fetch', async () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    h.responses['7_40'] = {
      data: [{ source_catalog_id: 'fresh', created_at: '2026-07-20T00:00:00.000Z' }],
      error: null,
    }
    h.hold = true
    const inFlight = refreshBenchmarkNews([{ layoutId: 7, angle: 40 }])
    // No markSeen this time — the generation stays at its captured value.
    flushHeldFetches()
    await inFlight
    expect(unseenCount(7, 40)).toBe(1)
    expect(filterNewsIds(7, 40, () => true)).toEqual(['fresh'])
  })

  it('per-slab generation: an in-flight fetch for slab A is dropped by markSeen(A) but slab B lands', async () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    localStorage.setItem('benchmarkSeen_5_25', '2026-01-01T00:00:00.000Z')
    h.responses['7_40'] = {
      data: [{ source_catalog_id: 'a', created_at: '2026-07-20T00:00:00.000Z' }],
      error: null,
    }
    h.responses['5_25'] = {
      data: [{ source_catalog_id: 'b', created_at: '2026-07-20T00:00:00.000Z' }],
      error: null,
    }
    h.hold = true
    const inFlight = refreshBenchmarkNews([
      { layoutId: 7, angle: 40 },
      { layoutId: 5, angle: 25 },
    ])
    markSeen(7, 40)  // only slab A dismissed
    flushHeldFetches()
    await inFlight
    expect(unseenCount(7, 40)).toBe(0)  // A dropped by guard
    expect(unseenCount(5, 25)).toBe(1)  // B lands
  })
})

describe('syncBenchmarkNewsIdentity (finding #7 — cross-account leak)', () => {
  it('is a no-op on same-user re-resolve (token refresh must not churn state)', async () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    localStorage.setItem('benchmarkNewsLastUser', 'user-a')
    syncBenchmarkNewsIdentity('user-a')
    expect(localStorage.getItem('benchmarkSeen_7_40')).toBe('2026-01-01T00:00:00.000Z')
  })

  it('clears every benchmarkSeen_* watermark + in-memory cache on identity change', async () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    localStorage.setItem('benchmarkSeen_5_25', '2026-02-01T00:00:00.000Z')
    localStorage.setItem('unrelatedKey', 'keep-me')
    h.responses['7_40'] = {
      data: [{ source_catalog_id: 'a', created_at: '2026-07-20T00:00:00.000Z' }],
      error: null,
    }
    await refreshBenchmarkNews([{ layoutId: 7, angle: 40 }])
    expect(unseenCount(7, 40)).toBe(1)
    // User A signs out, user B signs in → identity changes.
    syncBenchmarkNewsIdentity('user-b')
    // Every watermark key wiped; unrelated key untouched.
    expect(localStorage.getItem('benchmarkSeen_7_40')).toBeNull()
    expect(localStorage.getItem('benchmarkSeen_5_25')).toBeNull()
    expect(localStorage.getItem('unrelatedKey')).toBe('keep-me')
    // In-memory cache also cleared.
    expect(unseenCount(7, 40)).toBe(0)
    // Last-user cursor advanced.
    expect(localStorage.getItem('benchmarkNewsLastUser')).toBe('user-b')
  })

  it('sign-out (null userId) clears the same way as a user switch', () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    localStorage.setItem('benchmarkNewsLastUser', 'user-a')
    syncBenchmarkNewsIdentity(null)
    expect(localStorage.getItem('benchmarkSeen_7_40')).toBeNull()
    expect(localStorage.getItem('benchmarkNewsLastUser')).toBe('')
  })

  it('an in-flight refresh started before an identity change is discarded on arrival', async () => {
    localStorage.setItem('benchmarkSeen_7_40', '2026-01-01T00:00:00.000Z')
    localStorage.setItem('benchmarkNewsLastUser', 'user-a')
    h.responses['7_40'] = {
      data: [{ source_catalog_id: 'from-user-a-perspective', created_at: '2026-07-20T00:00:00.000Z' }],
      error: null,
    }
    h.hold = true
    const inFlight = refreshBenchmarkNews([{ layoutId: 7, angle: 40 }])
    // User A signs out mid-fetch; clearBenchmarkNewsCache bumps every slab generation.
    syncBenchmarkNewsIdentity(null)
    flushHeldFetches()
    await inFlight
    // User A's row set does NOT land in the signed-out session.
    expect(unseenCount(7, 40)).toBe(0)
  })

  it('clearBenchmarkNewsCache is idempotent — repeated calls do not throw', () => {
    clearBenchmarkNewsCache()
    clearBenchmarkNewsCache()
    // No assertion beyond "did not throw"; the localStorage scrub tolerates absence.
    expect(true).toBe(true)
  })
})

describe('the last 30 days of benchmarks (Home’s section)', () => {
  const rows = [
    { source_catalog_id: 'new', created_at: '2026-12-20T10:00:00+00:00' },
    { source_catalog_id: 'older', created_at: '2026-12-02T10:00:00+00:00' },
  ]

  it('the 30 days start at the UTC midnight 30 days before today, so they hold still through a day', () => {
    expect(newBenchmarksCutoff(new Date('2026-12-22T00:00:01Z'))).toBe('2026-11-22T00:00:00.000Z')
    expect(newBenchmarksCutoff(new Date('2026-12-22T23:59:59Z'))).toBe('2026-11-22T00:00:00.000Z')
    expect(newBenchmarksCutoff(new Date('2027-01-19T12:00:00Z'))).toBe('2026-12-20T00:00:00.000Z')
  })

  const at = (iso: string) => new Date(iso)

  it('a device new to the slab starts 30 days back', () => {
    expect(newBenchmarksSince(3, 40, at('2026-12-22T08:00:00Z'))).toBe('2026-11-22T00:00:00.000Z')
    recordNewBenchmarksVisit(3, 40, at('2026-12-22T08:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2026-12-22T08:00:00Z'))).toBe('2026-11-22T00:00:00.000Z')
    // Those were first seen on 22 Dec: they stay through 21 Jan.
    recordNewBenchmarksVisit(3, 40, at('2027-01-21T08:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2027-01-21T08:00:00Z'))).toBe('2026-11-22T00:00:00.000Z')
    recordNewBenchmarksVisit(3, 40, at('2027-01-22T08:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2027-01-22T08:00:00Z'))).toBe('2026-12-22T08:00:00.000Z')
  })

  it('a regular visitor sees what was added since the last visit that is 30 days old', () => {
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    recordNewBenchmarksVisit(3, 40, at('2026-11-20T18:00:00Z'))
    recordNewBenchmarksVisit(3, 40, at('2026-12-01T18:00:00Z'))
    recordNewBenchmarksVisit(3, 40, at('2026-12-22T08:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2026-12-22T08:00:00Z'))).toBe('2026-11-20T18:00:00.000Z')
  })

  it('back after a long time away: everything since the last visit, for 30 days from the return', () => {
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    recordNewBenchmarksVisit(3, 40, at('2026-12-22T08:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2026-12-22T08:00:00Z'))).toBe('2026-10-01T09:00:00.000Z')
    recordNewBenchmarksVisit(3, 40, at('2027-01-21T20:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2027-01-21T20:00:00Z'))).toBe('2026-10-01T09:00:00.000Z')
    recordNewBenchmarksVisit(3, 40, at('2027-01-22T07:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2027-01-22T07:00:00Z'))).toBe('2026-12-22T08:00:00.000Z')
  })

  it('keeps one visit a day, the last, so one added and seen between two visits that day counts as seen', () => {
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    recordNewBenchmarksVisit(3, 40, at('2026-11-20T07:00:00Z'))
    // A benchmark added at 14:00 shows on this visit, and must not show again as "missed".
    recordNewBenchmarksVisit(3, 40, at('2026-11-20T18:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2027-02-01T08:00:00Z'))).toBe('2026-11-20T18:00:00.000Z')
    expect(JSON.parse(localStorage.getItem('benchmarkHome_anon_3_40')!).visits).toHaveLength(2)
  })

  it('a later visit the same day does not move what the section lists that day', () => {
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    recordNewBenchmarksVisit(3, 40, at('2026-12-22T08:00:00Z'))
    const morning = newBenchmarksSince(3, 40, at('2026-12-22T08:00:00Z'))
    recordNewBenchmarksVisit(3, 40, at('2026-12-22T19:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2026-12-22T19:00:00Z'))).toBe(morning)
  })

  it('keeps each slab’s visits apart', () => {
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    expect(newBenchmarksSince(3, 25, at('2026-12-22T08:00:00Z'))).toBe('2026-11-22T00:00:00.000Z')
  })

  it('a visit the device cannot read back counts as none', () => {
    localStorage.setItem('benchmarkHome_anon_3_40', 'not json')
    expect(newBenchmarksSince(3, 40, at('2026-12-22T08:00:00Z'))).toBe('2026-11-22T00:00:00.000Z')
  })

  it('a refresh asks for the undiscarded events since the last visit, and counts as one once shown', async () => {
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    markSeen(3, 40)
    h.calls = []
    h.responses['3_40'] = { data: rows, error: null }
    await refreshRecentBenchmarks(3, 40, at('2026-12-22T08:00:00Z'))
    expect(h.calls).toEqual([{ layoutId: 3, angle: 40, discardedIsNull: true, gt: '2026-10-01T09:00:00.000Z' }])
    expect(newBenchmarksSince(3, 40, at('2027-01-22T07:00:00Z'))).toBe('2026-10-01T09:00:00.000Z')
    recordNewBenchmarksVisit(3, 40, at('2026-12-22T08:00:00Z'))
    // The visit is on record, for when it was made: 31 days on, that day's benchmarks are the oldest left.
    expect(newBenchmarksSince(3, 40, at('2027-01-22T07:00:00Z'))).toBe('2026-12-22T08:00:00.000Z')
    expect(recentBenchmarks(3, 40)).toEqual([
      { sourceCatalogId: 'new', createdAt: '2026-12-20T10:00:00+00:00' },
      { sourceCatalogId: 'older', createdAt: '2026-12-02T10:00:00+00:00' },
    ])
    expect(recentBenchmarks(3, 25)).toEqual([])
  })

  it('keeps the same list between fetches, so a reader does not re-render for nothing', async () => {
    h.responses['3_40'] = { data: rows, error: null }
    await refreshRecentBenchmarks(3, 40)
    expect(recentBenchmarks(3, 40)).toBe(recentBenchmarks(3, 40))
    expect(recentBenchmarks(3, 25)).toBe(recentBenchmarks(3, 25))
  })

  it('keeps what it had when a later fetch fails', async () => {
    h.responses['3_40'] = { data: rows, error: null }
    await refreshRecentBenchmarks(3, 40)
    h.errorOnce = true
    await refreshRecentBenchmarks(3, 40)
    expect(recentBenchmarks(3, 40)).toHaveLength(2)
  })

  it('clearing leaves out everything listed, and only a newer benchmark is asked for after it', async () => {
    const newest = '2026-12-20T10:00:00.123456+00:00'
    h.responses['3_40'] = { data: [{ source_catalog_id: 'new', created_at: newest }, rows[1]], error: null }
    await refreshRecentBenchmarks(3, 40, at('2026-12-22T08:00:00Z'))
    clearNewBenchmarks(3, 40, newest)
    // The server's own stamp, to the microsecond: a rounded one would ask for the newest again.
    expect(newBenchmarksSince(3, 40, at('2026-12-22T08:00:00Z'))).toBe(newest)
    h.calls = []
    await refreshRecentBenchmarks(3, 40, at('2026-12-23T08:00:00Z'))
    expect(h.calls[0].gt).toBe(newest)
  })

  it('clearing also clears the catalog banner’s unseen events', async () => {
    localStorage.setItem('benchmarkSeen_3_40', '2026-12-01T00:00:00.000Z')
    h.responses['3_40'] = { data: rows, error: null }
    await refreshBenchmarkNews([{ layoutId: 3, angle: 40 }])
    await refreshRecentBenchmarks(3, 40)
    expect(unseenCount(3, 40)).toBeGreaterThan(0)
    clearNewBenchmarks(3, 40, rows[0].created_at)
    expect(unseenCount(3, 40)).toBe(0)
  })

  describe('undoing a clear', () => {
    const now = at('2026-12-22T08:00:00Z')
    async function clearAll() {
      localStorage.setItem('benchmarkSeen_3_40', '2026-12-01T00:00:00.000Z')
      h.responses['3_40'] = { data: rows, error: null }
      await refreshBenchmarkNews([{ layoutId: 3, angle: 40 }])
      await refreshRecentBenchmarks(3, 40, now)
      return clearNewBenchmarks(3, 40, rows[0].created_at)
    }

    it('brings back the list, the start date and the unseen events, without the network', async () => {
      const before = newBenchmarksSince(3, 40, now)
      const undo = await clearAll()
      h.responses['3_40'] = { data: [], error: null }
      await refreshRecentBenchmarks(3, 40, now)
      expect(recentBenchmarks(3, 40)).toEqual([])
      h.calls = []
      undo()
      expect(h.calls).toEqual([])
      expect(newBenchmarksSince(3, 40, now)).toBe(before)
      expect(recentBenchmarks(3, 40).map((e) => e.sourceCatalogId)).toEqual(['new', 'older'])
      expect(unseenCount(3, 40)).toBe(2)
      expect(localStorage.getItem('benchmarkSeen_3_40')).toBe('2026-12-01T00:00:00.000Z')
    })

    it('is not emptied again by a fetch sent while the list was cleared', async () => {
      const undo = await clearAll()
      h.hold = true
      const inFlight = refreshRecentBenchmarks(3, 40, now)
      undo()
      h.pending.splice(0)[0].resolve({ data: [], error: null })
      expect(await inFlight).toBeNull()
      expect(recentBenchmarks(3, 40)).toHaveLength(2)
      // The next one counts again.
      const next = refreshRecentBenchmarks(3, 40, now)
      h.pending.splice(0)[0].resolve({ data: [rows[0]], error: null })
      expect(await next).toHaveLength(1)
    })

    it('keeps a benchmark that was fetched while the list was cleared', async () => {
      const undo = await clearAll()
      const added = { source_catalog_id: 'added', created_at: '2026-12-22T09:00:00.000Z' }
      h.responses['3_40'] = { data: [added], error: null }
      await refreshRecentBenchmarks(3, 40, now)
      await refreshBenchmarkNews([{ layoutId: 3, angle: 40 }])
      h.calls = []
      undo()
      expect(h.calls).toEqual([])
      expect(recentBenchmarks(3, 40).map((e) => e.sourceCatalogId)).toEqual(['added', 'new', 'older'])
      expect(reachesBackTo(recentBenchmarks(3, 40), newBenchmarksSince(3, 40, now))).toBe(true)
      expect(filterNewsIds(3, 40, () => true)).toEqual(['added', 'new', 'older'])
    })

    it('lists each benchmark once when nothing was fetched in between', async () => {
      const undo = await clearAll()
      undo()
      expect(recentBenchmarks(3, 40).map((e) => e.sourceCatalogId)).toEqual(['new', 'older'])
      expect(filterNewsIds(3, 40, () => true)).toEqual(['new', 'older'])
    })

    it('fetches the unseen events when they had not been loaded before the clear', async () => {
      localStorage.setItem('benchmarkSeen_3_40', '2026-12-01T00:00:00.000Z')
      h.responses['3_40'] = { data: rows, error: null }
      await refreshRecentBenchmarks(3, 40, now)
      const undo = clearNewBenchmarks(3, 40, rows[0].created_at)
      // The catalog opens before the Undo, and asks from the later watermark.
      h.responses['3_40'] = { data: [], error: null }
      await refreshBenchmarkNews([{ layoutId: 3, angle: 40 }])
      h.responses['3_40'] = { data: rows, error: null }
      h.calls = []
      undo()
      await vi.waitFor(() => expect(unseenCount(3, 40)).toBe(2))
      expect(h.calls.map((q) => q.gt)).toEqual(['2026-12-01T00:00:00.000Z'])
    })

    it('brings back the unseen events Home listed, also those the catalog had not fetched before the clear', async () => {
      localStorage.setItem('benchmarkSeen_3_40', '2026-12-01T00:00:00.000Z')
      h.responses['3_40'] = { data: [rows[1]], error: null }
      await refreshBenchmarkNews([{ layoutId: 3, angle: 40 }])
      const seenBefore = { source_catalog_id: 'seen', created_at: '2026-11-28T10:00:00+00:00' }
      h.responses['3_40'] = { data: [...rows, seenBefore], error: null }
      await refreshRecentBenchmarks(3, 40, now)
      const undo = clearNewBenchmarks(3, 40, rows[0].created_at)
      h.calls = []
      undo()
      expect(h.calls).toEqual([])
      expect(filterNewsIds(3, 40, () => true)).toEqual(['new', 'older'])
    })

    it('counts one that only Home fetched while the list was cleared among the unseen events', async () => {
      const undo = await clearAll()
      const added = { source_catalog_id: 'added', created_at: '2026-12-22T09:00:00.000Z' }
      h.responses['3_40'] = { data: [added], error: null }
      await refreshRecentBenchmarks(3, 40, now)
      undo()
      expect(filterNewsIds(3, 40, () => true)).toEqual(['added', 'new', 'older'])
    })

    it('keeps a visit recorded in the meantime', async () => {
      const undo = await clearAll()
      recordNewBenchmarksVisit(3, 40, now)
      undo()
      expect(newBenchmarksSince(3, 40, at('2027-01-22T07:00:00Z'))).toBe('2026-12-22T08:00:00.000Z')
    })

    it('does nothing for another account', async () => {
      syncBenchmarkNewsIdentity('user-a')
      const undo = await clearAll()
      syncBenchmarkNewsIdentity('user-b')
      undo()
      expect(localStorage.getItem('benchmarkSeen_3_40')).toBeNull()
      expect(localStorage.getItem('benchmarkHome_user-b_3_40')).toBeNull()
      syncBenchmarkNewsIdentity('user-a')
      expect(newBenchmarksSince(3, 40, now)).toBe(rows[0].created_at)
    })

    it('leaves the unseen events alone when the catalog has marked them as seen since', async () => {
      const undo = await clearAll()
      localStorage.setItem('benchmarkSeen_3_40', '2027-01-01T00:00:00.000Z')
      undo()
      expect(localStorage.getItem('benchmarkSeen_3_40')).toBe('2027-01-01T00:00:00.000Z')
      expect(unseenCount(3, 40)).toBe(0)
      expect(recentBenchmarks(3, 40)).toHaveLength(2)
    })
  })

  it('a clear gives way once the visits have moved past it', async () => {
    h.responses['3_40'] = { data: rows, error: null }
    await refreshRecentBenchmarks(3, 40, at('2026-12-22T08:00:00Z'))
    clearNewBenchmarks(3, 40, rows[0].created_at)
    recordNewBenchmarksVisit(3, 40, at('2027-01-10T08:00:00Z'))
    recordNewBenchmarksVisit(3, 40, at('2027-03-01T08:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2027-03-01T08:00:00Z'))).toBe('2027-01-10T08:00:00.000Z')
  })

  it('a benchmark newer than the ones listed survives a clear', async () => {
    h.responses['3_40'] = { data: rows, error: null }
    await refreshRecentBenchmarks(3, 40, at('2026-12-22T08:00:00Z'))
    clearNewBenchmarks(3, 40, rows[1].created_at)
    expect(newBenchmarksSince(3, 40, at('2026-12-22T08:00:00Z'))).toBe(rows[1].created_at)
    expect(recentBenchmarks(3, 40).map((e) => e.sourceCatalogId)).toContain('new')
  })

  it('a visit that could not reach the server is not on record, so what it missed is not lost', async () => {
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    h.errorOnce = true
    await refreshRecentBenchmarks(3, 40, at('2026-12-01T18:00:00Z'))
    await refreshRecentBenchmarks(3, 40, at('2027-01-05T18:00:00Z'))
    expect(newBenchmarksSince(3, 40, at('2027-01-05T18:00:00Z'))).toBe('2026-10-01T09:00:00.000Z')
  })

  it('drops an answer that a later request has overtaken', async () => {
    h.hold = true
    const first = refreshRecentBenchmarks(3, 40)
    const second = refreshRecentBenchmarks(3, 40)
    const [early, late] = h.pending.splice(0)
    late.resolve({ data: rows, error: null })
    await second
    early.resolve({ data: [rows[0]], error: null })
    await first
    expect(recentBenchmarks(3, 40)).toHaveLength(2)
  })

  it('keeps a good answer when a later request has failed', async () => {
    h.hold = true
    const first = refreshRecentBenchmarks(3, 40)
    const second = refreshRecentBenchmarks(3, 40)
    const [early, late] = h.pending.splice(0)
    late.resolve({ data: null, error: { message: 'offline' } })
    expect(await second).toBeNull()
    early.resolve({ data: rows, error: null })
    expect(await first).toHaveLength(2)
    expect(recentBenchmarks(3, 40)).toHaveLength(2)
  })

  it('tells a list that was never fetched from an empty one, and a failure from both', async () => {
    const { result } = renderHook(() => useRecentBenchmarksStatus(3, 40))
    expect(result.current).toBe('pending')
    h.errorOnce = true
    await act(async () => void (await refreshRecentBenchmarks(3, 40)))
    expect(result.current).toBe('failed')
    await act(async () => void (await refreshRecentBenchmarks(3, 40)))
    expect(result.current).toBe('fetched')
    h.errorOnce = true
    await act(async () => void (await refreshRecentBenchmarks(3, 40)))
    expect(result.current).toBe('fetched')
  })

  it('a failure decides nothing while a later request is out', async () => {
    const { result } = renderHook(() => useRecentBenchmarksStatus(3, 40))
    h.hold = true
    const first = refreshRecentBenchmarks(3, 40)
    const second = refreshRecentBenchmarks(3, 40)
    const [early, late] = h.pending.splice(0)
    await act(async () => {
      early.resolve({ data: null, error: { message: 'boom' } })
      await first
    })
    expect(result.current).toBe('pending')
    await act(async () => {
      late.resolve({ data: rows, error: null })
      await second
    })
    expect(result.current).toBe('fetched')
  })

  it('an answer that lands after the account changed leaves no visit and no list', async () => {
    syncBenchmarkNewsIdentity('user-a')
    h.hold = true
    const inFlight = refreshRecentBenchmarks(3, 40)
    syncBenchmarkNewsIdentity('user-b')
    h.pending.splice(0)[0].resolve({ data: rows, error: null })
    await inFlight
    expect(recentBenchmarks(3, 40)).toEqual([])
    expect(localStorage.getItem('benchmarkHome_user-a_3_40')).toBeNull()
    expect(localStorage.getItem('benchmarkHome_user-b_3_40')).toBeNull()
  })

  it('tells its readers whose visits count, also when both start from the same date', () => {
    const { result } = renderHook(() => ({ visitor: useHomeVisitor(), since: useNewBenchmarksSince(3, 40) }))
    const before = result.current
    act(() => syncBenchmarkNewsIdentity('user-a'))
    expect(result.current.since).toBe(before.since)
    expect(result.current.visitor).not.toBe(before.visitor)
  })

  it('another account starts as a new device', () => {
    syncBenchmarkNewsIdentity('user-a')
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    syncBenchmarkNewsIdentity('user-b')
    expect(newBenchmarksSince(3, 40, at('2026-12-22T08:00:00Z'))).toBe('2026-11-22T00:00:00.000Z')
  })

  it('an account back after a launch that read as signed out finds its visits and its clear', async () => {
    // An offline launch with an expired session reports signed out, then the account again.
    syncBenchmarkNewsIdentity('user-a')
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    h.responses['3_40'] = { data: rows, error: null }
    await refreshRecentBenchmarks(3, 40, at('2026-12-22T08:00:00Z'))
    clearNewBenchmarks(3, 40, rows[0].created_at)
    syncBenchmarkNewsIdentity(null)
    expect(newBenchmarksSince(3, 40, at('2026-12-22T09:00:00Z'))).toBe('2026-11-22T00:00:00.000Z')
    syncBenchmarkNewsIdentity('user-a')
    expect(newBenchmarksSince(3, 40, at('2026-12-22T10:00:00Z'))).toBe('2026-12-20T10:00:00+00:00')
  })

  it('tells its readers when the account changes', () => {
    syncBenchmarkNewsIdentity('user-a')
    recordNewBenchmarksVisit(3, 40, at('2026-10-01T09:00:00Z'))
    const { result } = renderHook(() => useNewBenchmarksSince(3, 40))
    expect(result.current).toBe('2026-10-01T09:00:00.000Z')
    act(() => syncBenchmarkNewsIdentity('user-b'))
    expect(result.current).toBe(newBenchmarksCutoff())
  })
})
