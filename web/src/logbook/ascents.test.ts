// Store-level guards around the day's tries row and the absorb flow.
//
// Adding tries finds the person's live unsent row for the problem and UTC day, adds to
// it, and otherwise inserts a row under a random id. It never writes by a computed id
// (two people would compute the same one) and never upserts (an upsert writes over
// whatever holds the id). The absorb delete must keep the row when a peer added tries
// after the sheet's snapshot.

import { act, renderHook } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'

type Filter = [method: string, ...args: unknown[]]
type Answer = { data: unknown; error: unknown }
type Row = Record<string, unknown>

const supa = vi.hoisted(() => {
  /** A full server row of the signed-in person: unsent, live, for `cat-1`. */
  const row = (over: Record<string, unknown> = {}): Record<string, unknown> => ({
    id: 'row-1',
    user_id: 'u1',
    date: '2026-07-24T10:00:00.000Z',
    source_catalog_id: 'cat-1',
    user_problem_id: null,
    problem_name: 'P',
    problem_grade: '6A',
    voted_grade: '6A',
    tries: 1,
    stars: 0,
    comment: '',
    sent: false,
    board_layout_id: 7,
    deleted: false,
    ...over,
  })
  return {
    row,
    /** The signed-in person, or null when signed out. */
    userId: 'u1' as string | null,
    /** What a read answers when nothing is queued in `selectAnswers`. */
    maybeSingle: { data: null as unknown, error: null as unknown },
    /** Answers for the next reads, in order. */
    selectAnswers: [] as { data: unknown; error: unknown }[],
    /** Answers for the next inserts, in order. Without one the inserted row comes back. */
    insertAnswers: [] as { data: unknown; error: unknown }[],
    /** Answers for the next updates that ask for the changed rows back. Without one, one
     *  row comes back: `row()` with the update's id and payload. */
    updateAnswers: [] as { data: unknown; error: unknown }[],
    /** The filters of every read, in order. */
    selects: [] as [string, ...unknown[]][][],
    inserts: [] as Record<string, unknown>[],
    upserts: [] as Record<string, unknown>[],
    updates: [] as {
      patch: Record<string, unknown>
      id: unknown
      filters: [string, ...unknown[]][]
    }[],
  }
})

// A chained stand-in for the supabase query builder: every filter returns the builder
// and is recorded, and the request runs when it is awaited (or at maybeSingle/single).
vi.mock('../supabase/client', () => ({
  supabase: {
    auth: {
      getSession: async () => ({
        data: { session: supa.userId ? { user: { id: supa.userId } } : null },
      }),
    },
    from: () => {
      let op: 'select' | 'insert' | 'update' | 'upsert' = 'select'
      let payload: Row = {}
      let returning = false
      const filters: Filter[] = []
      const run = async (): Promise<Answer> => {
        if (op === 'select') {
          supa.selects.push(filters)
          return supa.selectAnswers.shift() ?? supa.maybeSingle
        }
        if (op === 'upsert') {
          supa.upserts.push(payload)
          return { data: payload, error: null }
        }
        if (op === 'insert') {
          supa.inserts.push(payload)
          return supa.insertAnswers.shift() ?? { data: payload, error: null }
        }
        const id = filters.find((f) => f[0] === 'eq' && f[1] === 'id')?.[2]
        supa.updates.push({ patch: payload, id, filters })
        if (!returning) return { data: null, error: null }
        return (
          supa.updateAnswers.shift() ?? { data: [supa.row({ id, ...payload })], error: null }
        )
      }
      const filter =
        (method: string) =>
        (...args: unknown[]) => {
          filters.push([method, ...args])
          return builder
        }
      const write = (kind: 'insert' | 'update' | 'upsert') => (row: Row) => {
        op = kind
        payload = row
        return builder
      }
      const builder = {
        select: () => {
          if (op !== 'select') returning = true
          return builder
        },
        insert: write('insert'),
        update: write('update'),
        upsert: write('upsert'),
        eq: filter('eq'),
        is: filter('is'),
        gte: filter('gte'),
        lt: filter('lt'),
        order: filter('order'),
        maybeSingle: run,
        single: run,
        then: (onDone: (a: Answer) => unknown, onFail?: (e: unknown) => unknown) =>
          run().then(onDone, onFail),
      }
      return builder
    },
  },
}))

import {
  absorbAttemptRow,
  addAttemptTries,
  createAscent,
  getAscentsSnapshot,
  resetAscents,
  useAscents,
} from './ascents'

const DATE = '2026-07-24T10:00:00.000Z'
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
const CLASH = { data: null, error: { code: '23505', message: 'duplicate key value' } }
const NONE = { data: null, error: null }

const input = {
  sourceCatalogId: 'cat-1' as string | null,
  problemName: 'P',
  problemGrade: '6A',
  boardLayoutId: 7,
  date: DATE,
  addTries: 2,
}

/** Put a row in the store as an earlier load or save would have, then forget the request. */
async function seedStore(over: {
  id: string
  tries?: number
  sent?: boolean
  date?: string
  sourceCatalogId?: string | null
  userProblemId?: string | null
  stars?: number
  comment?: string
}): Promise<void> {
  await createAscent({
    date: DATE,
    sourceCatalogId: 'cat-1',
    userProblemId: null,
    problemName: 'P',
    problemGrade: '6A',
    votedGrade: '6A',
    tries: 1,
    stars: 0,
    comment: '',
    sent: false,
    boardLayoutId: 7,
    ...over,
  })
  supa.upserts.length = 0
}

/** The store's unsent rows for `cat-1`, as `id:tries`. */
function storeTries(): string[] {
  return getAscentsSnapshot()
    .filter((a) => !a.sent && a.sourceCatalogId === 'cat-1')
    .map((a) => `${a.id}:${a.tries}`)
}

function requestCount(): number {
  return supa.selects.length + supa.inserts.length + supa.updates.length + supa.upserts.length
}

beforeEach(() => {
  resetAscents()
  supa.userId = 'u1'
  supa.maybeSingle = { data: null, error: null }
  supa.selectAnswers.length = 0
  supa.insertAnswers.length = 0
  supa.updateAnswers.length = 0
  supa.selects.length = 0
  supa.inserts.length = 0
  supa.upserts.length = 0
  supa.updates.length = 0
})

describe('addAttemptTries — the lookup', () => {
  it('asks for the person’s live unsent row of the problem and UTC day', async () => {
    await addAttemptTries({ ...input, date: '2026-07-04T23:30:00Z' })
    expect(supa.selects).toHaveLength(1)
    expect(supa.selects[0]).toHaveLength(6)
    expect(supa.selects[0]).toEqual(
      expect.arrayContaining([
        ['eq', 'user_id', 'u1'],
        ['eq', 'source_catalog_id', 'cat-1'],
        ['eq', 'sent', false],
        ['eq', 'deleted', false],
        ['gte', 'date', '2026-07-04T00:00:00.000Z'],
        ['lt', 'date', '2026-07-05T00:00:00.000Z'],
      ]),
    )
  })

  it('finds a user problem by user_problem_id with no catalog id', async () => {
    await addAttemptTries({ ...input, sourceCatalogId: null, userProblemId: 'up-1' })
    expect(supa.selects[0]).toHaveLength(7)
    expect(supa.selects[0]).toEqual(
      expect.arrayContaining([
        ['eq', 'user_id', 'u1'],
        ['eq', 'user_problem_id', 'up-1'],
        ['is', 'source_catalog_id', null],
        ['eq', 'sent', false],
        ['eq', 'deleted', false],
        ['gte', 'date', '2026-07-24T00:00:00.000Z'],
        ['lt', 'date', '2026-07-25T00:00:00.000Z'],
      ]),
    )
    expect(supa.inserts[0]).toMatchObject({ source_catalog_id: null, user_problem_id: 'up-1' })
  })
})

describe('addAttemptTries — find, then update or insert', () => {
  it('adds to a live row saved under an old computed id, and inserts nothing (AE2)', async () => {
    const oldId = 'baeadcdc-9923-546e-aa18-6a9a97aa63c1'
    supa.selectAnswers.push({ data: supa.row({ id: oldId, tries: 3 }), error: null })
    await addAttemptTries(input)
    expect(supa.updates).toHaveLength(1)
    expect(supa.updates[0].id).toBe(oldId)
    expect(supa.updates[0].patch.tries).toBe(5)
    expect(supa.inserts).toHaveLength(0)
    expect(supa.upserts).toHaveLength(0)
    expect(storeTries()).toEqual([`${oldId}:5`])
  })

  it('changes tries and date only, and only while the row is live and unsent', async () => {
    supa.selectAnswers.push({ data: supa.row({ id: 'row-9', tries: 3 }), error: null })
    await addAttemptTries(input)
    expect(supa.updates[0].patch).toEqual({ tries: 5, date: DATE })
    expect(supa.updates[0].filters).toHaveLength(3)
    expect(supa.updates[0].filters).toEqual(
      expect.arrayContaining([
        ['eq', 'id', 'row-9'],
        ['eq', 'sent', false],
        ['eq', 'deleted', false],
      ]),
    )
  })

  it('inserts one row under a random id when there is no live row', async () => {
    await addAttemptTries(input)
    expect(supa.updates).toHaveLength(0)
    expect(supa.upserts).toHaveLength(0)
    expect(supa.inserts).toHaveLength(1)
    expect(supa.inserts[0].id).toMatch(UUID)
    expect(supa.inserts[0]).toEqual({
      id: supa.inserts[0].id,
      user_id: 'u1',
      date: DATE,
      source_catalog_id: 'cat-1',
      user_problem_id: null,
      problem_name: 'P',
      problem_grade: '6A',
      voted_grade: '6A',
      tries: 2,
      stars: 0,
      comment: '',
      sent: false,
      board_layout_id: 7,
      deleted: false,
    })
    expect(storeTries()).toEqual([`${supa.inserts[0].id}:2`])
  })

  it('gives two problems two different ids', async () => {
    await addAttemptTries(input)
    await addAttemptTries({ ...input, sourceCatalogId: 'cat-2' })
    expect(supa.inserts).toHaveLength(2)
    expect(supa.inserts[1].id).toMatch(UUID)
    expect(supa.inserts[1].id).not.toBe(supa.inserts[0].id)
  })

  it('trusts the server row over a stale local copy', async () => {
    await seedStore({ id: 'row-1', tries: 5 }) // stale: another tab may have absorbed since
    supa.selectAnswers.push({ data: supa.row({ id: 'row-1', tries: 1 }), error: null })
    await addAttemptTries(input)
    expect(supa.updates[0].patch.tries).toBe(3) // 1 (server) + 2, not 5 (local) + 2
    expect(storeTries()).toEqual(['row-1:3'])
  })

  it('starts a new row beside a tombstone and never writes to the tombstone (AE4)', async () => {
    // The server holds only a tombstone for the key. What keeps it out of the answer is
    // the `deleted = false` filter, pinned here; that the server then skips the tombstone
    // is proven in supabase/migrations/tests/0002_logbook_sync_rls.sql. With no row
    // answered, nothing is updated and the new row starts from the added count.
    await addAttemptTries(input)
    expect(supa.selects[0]).toContainEqual(['eq', 'deleted', false])
    expect(supa.updates).toHaveLength(0)
    expect(supa.inserts).toHaveLength(1)
    expect(supa.inserts[0].tries).toBe(2)
  })

  it('leaves a send of the same problem and day as it is (AE3)', async () => {
    // The person edited today's tries row into a send: it keeps its id, stars and comment.
    await seedStore({ id: 'send-1', sent: true, tries: 4, stars: 3, comment: 'sent it' })
    const send = getAscentsSnapshot()[0]
    await addAttemptTries({ ...input, addTries: 1 })
    expect(supa.selects[0]).toContainEqual(['eq', 'sent', false])
    expect(supa.updates).toHaveLength(0)
    expect(supa.upserts).toHaveLength(0)
    const rows = getAscentsSnapshot()
    expect(rows).toHaveLength(2)
    expect(rows.find((a) => a.id === 'send-1')).toEqual(send)
    const triesRow = rows.find((a) => !a.sent)
    expect(triesRow?.tries).toBe(1)
    expect(triesRow?.id).not.toBe('send-1')
  })

  it('goes on to insert when the update changes no row', async () => {
    // Found, then sent or tombstoned by another tab before the update reached it.
    supa.selectAnswers.push({ data: supa.row({ id: 'row-1', tries: 3 }), error: null })
    supa.updateAnswers.push({ data: [], error: null })
    await addAttemptTries(input)
    expect(supa.updates).toHaveLength(1)
    expect(supa.inserts).toHaveLength(1)
    expect(supa.inserts[0].tries).toBe(2)
    expect(supa.inserts[0].id).not.toBe('row-1')
  })

  it('fails the save when the update is refused, without inserting', async () => {
    supa.selectAnswers.push({ data: supa.row({ id: 'row-1', tries: 3 }), error: null })
    supa.updateAnswers.push({ data: null, error: { message: 'network' } })
    await expect(addAttemptTries(input)).rejects.toThrow('network')
    expect(supa.inserts).toHaveLength(0)
  })

  it('fails the save when the insert is refused for another reason than a clash', async () => {
    supa.insertAnswers.push({ data: null, error: { code: '42501', message: 'refused' } })
    await expect(addAttemptTries(input)).rejects.toThrow('refused')
    expect(supa.selects).toHaveLength(1)
    expect(supa.inserts).toHaveLength(1)
  })
})

describe('addAttemptTries — one retry round after a clash', () => {
  it('adds to the row that appeared between the lookup and the insert (AE5)', async () => {
    supa.selectAnswers.push(NONE, { data: supa.row({ id: 'other-tab', tries: 4 }), error: null })
    supa.insertAnswers.push(CLASH)
    await addAttemptTries(input)
    expect(supa.selects).toHaveLength(2)
    expect(supa.selects[1]).toEqual(supa.selects[0])
    expect(supa.inserts).toHaveLength(1)
    expect(supa.updates).toHaveLength(1)
    expect(supa.updates[0].id).toBe('other-tab')
    expect(supa.updates[0].patch).toEqual({ tries: 6, date: DATE })
    expect(storeTries()).toEqual(['other-tab:6'])
  })

  it('looks a user problem up the same way in the second round', async () => {
    const upRow = { source_catalog_id: null, user_problem_id: 'up-1' }
    supa.selectAnswers.push(NONE, {
      data: supa.row({ id: 'other-tab', tries: 4, ...upRow }),
      error: null,
    })
    supa.insertAnswers.push(CLASH)
    supa.updateAnswers.push({
      data: [supa.row({ id: 'other-tab', tries: 6, ...upRow })],
      error: null,
    })
    await addAttemptTries({ ...input, sourceCatalogId: null, userProblemId: 'up-1' })
    expect(supa.selects).toHaveLength(2)
    expect(supa.selects[1]).toEqual(supa.selects[0])
    expect(supa.selects[1]).toEqual(
      expect.arrayContaining([
        ['eq', 'user_problem_id', 'up-1'],
        ['is', 'source_catalog_id', null],
      ]),
    )
    expect(supa.updates[0].id).toBe('other-tab')
    expect(supa.updates[0].patch).toEqual({ tries: 6, date: DATE })
  })

  it('inserts once more when the second lookup finds nothing', async () => {
    supa.selectAnswers.push(NONE, NONE)
    supa.insertAnswers.push(CLASH)
    await addAttemptTries(input)
    expect(supa.updates).toHaveLength(0)
    expect(supa.inserts).toHaveLength(2)
    expect(storeTries()).toEqual([`${supa.inserts[1].id}:2`])
  })

  describe('fails the save and leaves the store as it was', () => {
    async function expectFailedSave(): Promise<void> {
      await seedStore({ id: 'send-1', sent: true, tries: 4 })
      const before = getAscentsSnapshot()
      await expect(addAttemptTries(input)).rejects.toThrow()
      expect(getAscentsSnapshot()).toBe(before)
    }

    it('when the second lookup fails', async () => {
      supa.selectAnswers.push(NONE, { data: null, error: { message: 'network' } })
      supa.insertAnswers.push(CLASH)
      await expectFailedSave()
      expect(supa.inserts).toHaveLength(1)
      expect(supa.updates).toHaveLength(0)
    })

    it('when the second update changes no row', async () => {
      supa.selectAnswers.push(NONE, { data: supa.row({ id: 'other-tab', tries: 4 }), error: null })
      supa.insertAnswers.push(CLASH)
      supa.updateAnswers.push({ data: [], error: null })
      await expectFailedSave()
      expect(supa.inserts).toHaveLength(1)
      expect(supa.updates).toHaveLength(1)
    })

    it('when the second insert is refused', async () => {
      supa.selectAnswers.push(NONE, NONE)
      supa.insertAnswers.push(CLASH, CLASH)
      await expectFailedSave()
      expect(supa.selects).toHaveLength(2)
      expect(supa.inserts).toHaveLength(2)
    })
  })
})

describe('addAttemptTries — when the lookup read fails', () => {
  const FAILED = { data: null, error: { message: 'network' } }

  it('uses the store’s live unsent row for the problem and UTC day, whatever its id', async () => {
    await seedStore({ id: 'any-id', tries: 5 })
    supa.selectAnswers.push(FAILED)
    await addAttemptTries(input)
    expect(supa.updates).toHaveLength(1)
    expect(supa.updates[0].id).toBe('any-id')
    expect(supa.updates[0].patch.tries).toBe(7)
    expect(supa.inserts).toHaveLength(0)
  })

  it('uses the newest of several store rows for the key', async () => {
    await seedStore({ id: 'older', tries: 5, date: '2026-07-24T08:00:00.000Z' })
    await seedStore({ id: 'newer', tries: 1, date: '2026-07-24T09:00:00.000Z' })
    supa.selectAnswers.push(FAILED)
    await addAttemptTries(input)
    expect(supa.updates[0].id).toBe('newer')
    expect(supa.updates[0].patch.tries).toBe(3)
  })

  it('skips store rows of another problem, another UTC day, or already sent', async () => {
    await seedStore({ id: 'other-problem', tries: 5, sourceCatalogId: 'cat-2' })
    await seedStore({ id: 'yesterday', tries: 5, date: '2026-07-23T23:30:00.000Z' })
    await seedStore({ id: 'send-1', tries: 5, sent: true })
    await seedStore({ id: 'user-problem', tries: 5, sourceCatalogId: null, userProblemId: 'up-1' })
    supa.selectAnswers.push(FAILED)
    await addAttemptTries(input)
    expect(supa.updates).toHaveLength(0)
    expect(supa.inserts).toHaveLength(1)
    expect(supa.inserts[0].tries).toBe(2)
  })

  it('uses the store row of a user problem, not a catalog row of the same day', async () => {
    await seedStore({ id: 'up-row', tries: 5, sourceCatalogId: null, userProblemId: 'up-1' })
    await seedStore({ id: 'other-up', tries: 9, sourceCatalogId: null, userProblemId: 'up-2' })
    await seedStore({ id: 'cat-row', tries: 9 })
    supa.selectAnswers.push(FAILED)
    await addAttemptTries({ ...input, sourceCatalogId: null, userProblemId: 'up-1' })
    expect(supa.updates).toHaveLength(1)
    expect(supa.updates[0].id).toBe('up-row')
    expect(supa.updates[0].patch.tries).toBe(7)
  })

  it('goes on to insert when the store row it used is no longer live and unsent', async () => {
    await seedStore({ id: 'stale', tries: 5 }) // absorbed by a send on another device
    supa.selectAnswers.push(FAILED)
    supa.updateAnswers.push({ data: [], error: null })
    await addAttemptTries(input)
    expect(supa.updates).toHaveLength(1)
    expect(supa.updates[0].id).toBe('stale')
    expect(supa.inserts).toHaveLength(1)
    expect(supa.inserts[0].tries).toBe(2)
    expect(storeTries()).toEqual([`${supa.inserts[0].id}:2`])
  })

  it('runs the retry round from the server row, not from the store row again', async () => {
    // Lookup fails, the store row stands in but is stale, the insert then loses a race.
    await seedStore({ id: 'stale', tries: 5 })
    supa.selectAnswers.push(FAILED, { data: supa.row({ id: 'winner', tries: 4 }), error: null })
    supa.updateAnswers.push({ data: [], error: null })
    supa.insertAnswers.push(CLASH)
    await addAttemptTries(input)
    expect(supa.updates.map((u) => `${u.id}:${u.patch.tries}`)).toEqual(['stale:7', 'winner:6'])
    expect(supa.inserts).toHaveLength(1)
    expect(storeTries()).toEqual(['winner:6'])
  })

  it('inserts when the store holds no row for the key', async () => {
    supa.selectAnswers.push(FAILED)
    await addAttemptTries(input)
    expect(supa.updates).toHaveLength(0)
    expect(supa.inserts).toHaveLength(1)
    expect(supa.inserts[0].tries).toBe(2)
  })
})

describe('addAttemptTries — the store after a save', () => {
  it('holds a row found on the server that it had not loaded', async () => {
    expect(getAscentsSnapshot()).toHaveLength(0)
    supa.selectAnswers.push({ data: supa.row({ id: 'unloaded', tries: 3 }), error: null })
    await addAttemptTries(input)
    expect(storeTries()).toEqual(['unloaded:5'])
  })

  it('holds one tries row for the key when a stale row had another id', async () => {
    await seedStore({ id: 'stale', tries: 5 })
    await seedStore({ id: 'other-problem', tries: 1, sourceCatalogId: 'cat-2' })
    await seedStore({ id: 'yesterday', tries: 1, date: '2026-07-23T10:00:00.000Z' })
    supa.selectAnswers.push({ data: supa.row({ id: 'saved', tries: 1 }), error: null })
    await addAttemptTries(input)
    expect(storeTries()).toEqual(['saved:3', 'yesterday:1'])
    expect(getAscentsSnapshot().map((a) => a.id)).toContain('other-problem')
  })

  it('replaces a stale row of a user problem and leaves other problems alone', async () => {
    const upRow = { source_catalog_id: null, user_problem_id: 'up-1' }
    await seedStore({ id: 'stale-up', tries: 5, sourceCatalogId: null, userProblemId: 'up-1' })
    await seedStore({ id: 'other-up', tries: 1, sourceCatalogId: null, userProblemId: 'up-2' })
    await seedStore({ id: 'cat-row', tries: 1 })
    supa.selectAnswers.push({ data: supa.row({ id: 'saved-up', tries: 1, ...upRow }), error: null })
    supa.updateAnswers.push({
      data: [supa.row({ id: 'saved-up', tries: 3, ...upRow })],
      error: null,
    })
    await addAttemptTries({ ...input, sourceCatalogId: null, userProblemId: 'up-1' })
    expect(
      getAscentsSnapshot()
        .map((a) => `${a.id}:${a.tries}`)
        .sort(),
    ).toEqual(['cat-row:1', 'other-up:1', 'saved-up:3'])
  })

  it('holds the saved row once when the store had its id as something else', async () => {
    // Another device turned the send back into tries; this store still shows the send.
    await seedStore({ id: 'row-1', sent: true, tries: 4 })
    supa.selectAnswers.push({ data: supa.row({ id: 'row-1', tries: 4 }), error: null })
    await addAttemptTries(input)
    const rows = getAscentsSnapshot()
    expect(rows).toHaveLength(1)
    expect(rows[0]).toMatchObject({ id: 'row-1', sent: false, tries: 6 })
  })

  it('shows a mounted subscriber one tries row for the key', async () => {
    await seedStore({ id: 'stale', tries: 5 })
    const { result } = renderHook(() => useAscents())
    expect(result.current.ascents.map((a) => a.id)).toEqual(['stale'])
    supa.selectAnswers.push({ data: supa.row({ id: 'saved', tries: 1 }), error: null })
    await act(() => addAttemptTries(input))
    expect(result.current.ascents.map((a) => `${a.id}:${a.tries}`)).toEqual(['saved:3'])
  })
})

describe('addAttemptTries — refusals', () => {
  it('throws the sign-in error when signed out, and writes nothing', async () => {
    supa.userId = null
    await expect(addAttemptTries(input)).rejects.toThrow(
      'You need to be signed in to log an ascent.',
    )
    expect(requestCount()).toBe(0)
    expect(getAscentsSnapshot()).toHaveLength(0)
  })

  it('makes no request for zero or fewer tries', async () => {
    await addAttemptTries({ ...input, addTries: 0 })
    await addAttemptTries({ ...input, addTries: -1 })
    expect(requestCount()).toBe(0)
  })

  it('refuses an input with neither a catalog id nor a user-problem id', async () => {
    await expect(addAttemptTries({ ...input, sourceCatalogId: null })).rejects.toThrow()
    await expect(
      addAttemptTries({ ...input, sourceCatalogId: null, userProblemId: null }),
    ).rejects.toThrow()
    expect(requestCount()).toBe(0)
  })
})

describe('absorbAttemptRow — guarded soft delete', () => {
  it('deletes when the row still holds exactly the folded tries', async () => {
    supa.maybeSingle = { data: { tries: 3, deleted: false }, error: null }
    await absorbAttemptRow('att-1', 3)
    expect(supa.updates).toHaveLength(1)
    expect(supa.updates[0].patch).toEqual({ deleted: true })
    expect(supa.updates[0].id).toBe('att-1')
  })

  it('keeps the row when a peer added tries after the snapshot', async () => {
    supa.maybeSingle = { data: { tries: 5, deleted: false }, error: null }
    await absorbAttemptRow('att-1', 3)
    expect(supa.updates).toHaveLength(0)
  })

  it('keeps the row when the verification read fails or finds nothing', async () => {
    supa.maybeSingle = { data: null, error: { message: 'network' } }
    await absorbAttemptRow('att-1', 3)
    supa.maybeSingle = { data: null, error: null }
    await absorbAttemptRow('att-1', 3)
    expect(supa.updates).toHaveLength(0)
  })
})
