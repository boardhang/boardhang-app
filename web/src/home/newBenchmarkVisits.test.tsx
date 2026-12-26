// Which visits to Home go on record, with the real benchmark-news store under the section: a
// benchmark's 30 days must not start before Home could show it.

import { act, render, screen, waitFor } from '@testing-library/react'
import { toast } from 'sonner'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { addBoard, setAngle } from '../board/boardStore'
import { boardByLayoutId } from '../board/boards'

type Answer = { data: Array<{ source_catalog_id: string; created_at: string }> | null; error: unknown }
const h = vi.hoisted(() => ({
  /** The server's answer to a request for the benchmarks. */
  answer: null as unknown,
  cached: new Map<string, unknown>(),
  pullProblems: vi.fn(),
  /** The benchmarks of the slab in this device's catalog cache. */
  slab: [] as unknown[],
  /** Set to replace the read of `slab`. */
  readSlab: null as (() => Promise<unknown[]>) | null,
  auth: 'signedOut',
  /** The logbook read: one gate per request. */
  logbook: [] as Array<(v: unknown) => void>,
}))
vi.mock('../supabase/client', () => {
  const from = (table: string) => {
    const b: Record<string, unknown> = {}
    for (const m of ['select', 'eq', 'is', 'gt', 'gte', 'lt', 'lte', 'or', 'order', 'range']) b[m] = () => b
    b.limit = () => (table === 'ascents' ? b : Promise.resolve(h.answer))
    // A save the server never answers: the climb stays in the list as logged on this device.
    b.upsert = () => b
    b.single = () => new Promise(() => {})
    b.then = (ok: (v: unknown) => void) => void h.logbook.push(ok)
    return b
  }
  return {
    supabase: { from, auth: { getSession: async () => ({ data: { session: { user: { id: 'u' } } }, error: null }) } },
    isConfigured: true,
  }
})
vi.mock('@tanstack/react-router', async (orig) => ({
  ...((await orig()) as Record<string, unknown>),
  useNavigate: () => vi.fn(),
}))
vi.mock('../auth/AuthProvider', () => ({ useAuth: () => ({ status: h.auth, isRestoring: false }) }))
vi.mock('../sessions/sessionsStore', () => ({
  useSessions: () => ({ activeSession: null }),
  clearAllMemberStatus: vi.fn(),
}))
vi.mock('../sessions/queueStore', () => ({ useSessionQueue: () => ({ activeItems: [] }) }))
const cachedProblems = (ids: string[]) => new Map(ids.filter((id) => h.cached.has(id)).map((id) => [id, h.cached.get(id)]))
vi.mock('../catalog/catalogSync', () => ({
  readSlabBenchmarks: async () => (h.readSlab ? h.readSlab() : h.slab),
  getCatalogProblemsByIds: async (ids: string[]) => cachedProblems(ids),
  pullCatalogProblems: async (ids: string[]) => {
    const answer = await h.pullProblems()
    return answer === true ? cachedProblems(ids) : answer || null
  },
}))
vi.mock('../catalog/CatalogRow', () => ({ CatalogRow: ({ problem }: { problem: { name: string } }) => <p>{problem.name}</p> }))

import { __resetBenchmarkNewsForTests, syncBenchmarkNewsIdentity } from '../catalog/benchmarkNewsStore'
import { createAscent, getAscentsState, loadAscents, resetAscents } from '../logbook/ascents'
import { BenchmarksSection } from './BenchmarksSection'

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
  h.slab = []
  h.readSlab = null
  h.pullProblems.mockReset().mockResolvedValue(true)
})

const visibility = (v: string) => Object.defineProperty(document, 'visibilityState', { configurable: true, value: v })
const added = (id: string, iso: string): Answer => ({ data: [{ source_catalog_id: id, created_at: iso }], error: null })
/** Answer the logbook read that is waiting, or the next one. */
const answerLogbook = async (answer: unknown) => {
  await waitFor(() => expect(h.logbook.length).toBeGreaterThan(0))
  await act(async () => h.logbook.splice(0).forEach((ok) => ok(answer)))
  await settle()
}

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['Date'] })
  resetAscents()
  h.auth = 'signedOut'
  h.logbook = []
  visibility('visible')
})
afterEach(() => vi.useRealTimers())

describe('visits to Home', () => {
  it('count once the listed benchmarks are in the catalog cache', async () => {
    h.answer = events('v1')
    cache('v1')
    render(<BenchmarksSection board={board} />)
    await screen.findByText('v1')
    await waitFor(() => expect(visits()).not.toBeNull())
  })

  it('count when there is nothing to list', async () => {
    h.answer = events()
    render(<BenchmarksSection board={board} />)
    await waitFor(() => expect(visits()).not.toBeNull())
  })

  it('do not count while a benchmark could not be fetched, and do once it has been', async () => {
    h.answer = events('v2')
    h.pullProblems.mockResolvedValueOnce(false)
    render(<BenchmarksSection board={board} />)
    await waitFor(() => expect(h.pullProblems).toHaveBeenCalledTimes(1))
    await settle()
    expect(visits()).toBeNull()
    h.pullProblems.mockImplementationOnce(async () => {
      cache('v2')
      return true
    })
    act(() => void window.dispatchEvent(new Event('online')))
    await screen.findByText('v2')
    await waitFor(() => expect(visits()).not.toBeNull())
  })

  it('do not count when Home is left before the benchmark arrives', async () => {
    h.answer = events('v3')
    let arrive = () => {}
    h.pullProblems.mockImplementation(() => new Promise((r) => (arrive = () => r(true))))
    const { unmount } = render(<BenchmarksSection board={board} />)
    await waitFor(() => expect(h.pullProblems).toHaveBeenCalled())
    unmount()
    cache('v3')
    await act(async () => arrive())
    await settle()
    expect(visits()).toBeNull()
  })

  it('do not count in a hidden tab whose connection returns, so nothing added there runs out unseen', async () => {
    vi.setSystemTime(new Date('2026-12-20T10:00:00Z'))
    h.answer = events()
    const { unmount } = render(<BenchmarksSection board={board} />)
    await waitFor(() => expect(visits()).not.toBeNull())
    cache('v4')
    h.answer = added('v4', '2026-12-31T12:00:00+00:00')
    visibility('hidden')
    vi.setSystemTime(new Date('2027-01-01T10:00:00Z'))
    act(() => void window.dispatchEvent(new Event('online')))
    await settle()
    unmount()
    visibility('visible')
    vi.setSystemTime(new Date('2027-02-05T10:00:00Z'))
    render(<BenchmarksSection board={board} />)
    expect(await screen.findByText('v4')).toBeInTheDocument()
  })

  it('count signed in only once the logbook has answered and the section shows', async () => {
    h.auth = 'signedInWithProfile'
    h.answer = events('v5')
    cache('v5')
    render(<BenchmarksSection board={board} />)
    await waitFor(() => expect(h.logbook).toHaveLength(1))
    await settle()
    expect(screen.queryByText('v5')).toBeNull()
    expect(visits()).toBeNull()
    await answerLogbook({ data: [], count: 0, error: null })
    expect(await screen.findByText('v5')).toBeInTheDocument()
    await waitFor(() => expect(visits()).not.toBeNull())
  })

  it('do not count when the server cannot be reached, though the list fetched before shows', async () => {
    h.answer = events('v6')
    cache('v6')
    const first = render(<BenchmarksSection board={board} />)
    await waitFor(() => expect(visits()).not.toBeNull())
    first.unmount()
    const before = visits()
    h.answer = { data: null, error: { message: 'offline' } }
    vi.setSystemTime(Date.now() + 5 * 86_400_000)
    render(<BenchmarksSection board={board} />)
    await screen.findByText('v6')
    await settle()
    expect(visits()).toBe(before)
  })
})

describe('a cache that was not brought up to date', () => {
  it('does not undo what the server said when the benchmarks are fetched again', async () => {
    const row = (id: string, at: string, is_benchmark: boolean) => ({
      source_catalog_id: id, name: id, grade: '6B', repeats: 0, is_benchmark, holds: [], updated_at: at,
    })
    h.answer = events('w1', 'w2', 'w3')
    h.cached.set('w1', row('w1', '2026-01-01', false)) // from before it became a benchmark
    h.cached.set('w2', row('w2', '2026-01-01', true)) // retired since
    h.cached.set('w3', row('w3', '2026-01-01', true))
    h.pullProblems.mockResolvedValueOnce(
      new Map([['w1', row('w1', '2026-02-01', true)], ['w3', row('w3', '2026-02-01', true)]]),
    )
    render(<BenchmarksSection board={board} />)
    await screen.findByText('w1')
    await waitFor(() => expect(screen.queryByText('w2')).toBeNull())
    // Then the catalog synced and found that w3 has lost its status; Home's own check fails.
    h.cached.set('w3', row('w3', '2026-03-01', false))
    h.pullProblems.mockResolvedValue(false)
    h.answer = events('w1', 'w2', 'w3')
    act(() => void window.dispatchEvent(new Event('online')))
    await waitFor(() => expect(screen.queryByText('w3')).toBeNull())
    await settle()
    expect(screen.getByText('w1')).toBeInTheDocument()
    expect(screen.queryByText('w2')).toBeNull()
  })
})

describe('"Mark as seen" after signing in', () => {
  it('waits for a list that reaches back as far as this account’s does', async () => {
    h.answer = events('v9')
    cache('v9')
    // This account was last here 60 days ago, so its list starts then; signed out it is 30 days.
    const last = new Date(Date.now() - 60 * 86_400_000).toISOString()
    localStorage.setItem('benchmarkHome_u_3_40', JSON.stringify({ visits: [last], clearedAt: null }))
    render(<BenchmarksSection board={board} />)
    await screen.findByRole('button', { name: 'Mark as seen' })
    h.answer = { data: null, error: { message: 'offline' } }
    act(() => syncBenchmarkNewsIdentity('u'))
    await settle()
    expect(screen.getByText('v9')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Mark as seen' })).toBeNull()
    h.answer = events('v9')
    act(() => void window.dispatchEvent(new Event('online')))
    expect(await screen.findByRole('button', { name: 'Mark as seen' })).toBeInTheDocument()
  })
})

describe('Undo without a connection, on a board whose catalog was never downloaded', () => {
  const problem = (id: string) => ({ source_catalog_id: id, name: id, grade: '6B', repeats: 0, is_benchmark: true, holds: [] })
  const offline = { data: null, error: { message: 'offline' } }
  /** Lists `id`, marks it as seen with `answer` as what the server has after it, and loses the
   *  connection. Returns the message's Undo. */
  async function markSeenThenOffline(id: string, answer: Answer) {
    const message = vi.spyOn(toast, 'success').mockReturnValue(1)
    h.answer = events(id)
    h.pullProblems.mockResolvedValueOnce(new Map([[id, problem(id)]]))
    render(<BenchmarksSection board={board} />)
    const button = await screen.findByRole('button', { name: 'Mark as seen' })
    h.answer = answer
    act(() => button.click())
    await settle()
    expect(screen.queryByText(id)).toBeNull()
    h.answer = offline
    h.pullProblems.mockResolvedValue(false)
    const { action } = message.mock.calls[0][1] as unknown as { action: { onClick: () => void } }
    message.mockRestore()
    return action.onClick
  }

  it('brings the list back', async () => {
    const undo = await markSeenThenOffline('u1', events())
    act(() => undo())
    await settle()
    expect(screen.getByText('u1')).toBeInTheDocument()
  })

  it('brings the list back beside a benchmark that arrived in the meantime', async () => {
    h.pullProblems.mockResolvedValue(new Map([['u3', problem('u3')]]))
    const undo = await markSeenThenOffline('u2', added('u3', new Date().toISOString()))
    expect(screen.getByText('u3')).toBeInTheDocument()
    act(() => undo())
    await settle()
    expect(screen.getByText('u2')).toBeInTheDocument()
    expect(screen.getByText('u3')).toBeInTheDocument()
  })
})

describe('marking as seen twice', () => {
  it('takes away the first message, whose Undo no longer does anything', async () => {
    let sent = 0
    const message = vi.spyOn(toast, 'success').mockImplementation(() => ++sent)
    const dismiss = vi.spyOn(toast, 'dismiss')
    h.answer = events('t1')
    cache('t1')
    cache('t2')
    render(<BenchmarksSection board={board} />)
    const first = await screen.findByRole('button', { name: 'Mark as seen' })
    h.answer = added('t2', new Date().toISOString())
    act(() => first.click())
    await screen.findByText('t2')
    dismiss.mockClear()
    const second = await screen.findByRole('button', { name: 'Mark as seen' })
    act(() => second.click())
    expect(message).toHaveBeenCalledTimes(2)
    expect(dismiss.mock.calls).toEqual([[1]])
    message.mockRestore()
    dismiss.mockRestore()
  })
})

describe('the section with a logbook that failed to load', () => {
  it('stays while the logbook is loaded again', async () => {
    h.auth = 'signedInWithProfile'
    h.answer = events('v7')
    cache('v7')
    render(<BenchmarksSection board={board} />)
    const failure = { data: null, count: null, error: { message: 'offline' } }
    await answerLogbook(failure)
    expect(await screen.findByText('v7')).toBeInTheDocument()
    act(() => void window.dispatchEvent(new Event('online')))
    await waitFor(() => expect(h.logbook).toHaveLength(1))
    expect(screen.getByText('v7')).toBeInTheDocument()
    await answerLogbook(failure)
    expect(screen.getByText('v7')).toBeInTheDocument()
  })
})

const logClimb = (sourceCatalogId: string) =>
  act(async () => {
    void createAscent({
      id: 'new', date: new Date().toISOString(), sourceCatalogId, problemName: 'Logged', problemGrade: '6B',
      votedGrade: '6B', tries: 1, stars: 0, comment: '', sent: true, boardLayoutId: 3,
    })
  })
const benchmark = (id: string, grade = '6B') => ({ source_catalog_id: id, name: id, grade, is_benchmark: true, holds: [] })
const ascentRow = (id: string) => ({
  id: `row-${id}`, date: '2026-12-01T10:00:00+00:00', source_catalog_id: id, user_problem_id: null, problem_name: id,
  problem_grade: '6B', voted_grade: '6B', tries: 1, stars: 0, comment: '', sent: true, board_layout_id: 3,
})

describe('the progress', () => {
  beforeEach(() => {
    h.auth = 'signedInWithProfile'
    h.answer = events()
    h.slab = [benchmark('s1'), benchmark('s2'), benchmark('s3')]
  })

  it('does not take a climb logged after the logbook failed to load for all of it', async () => {
    render(<BenchmarksSection board={board} />)
    await answerLogbook({ data: null, count: null, error: { message: 'offline' } })
    await logClimb('s1')
    await settle()
    expect(screen.queryByText(/ of 3 sent/)).toBeNull()
    act(() => void window.dispatchEvent(new Event('online')))
    await answerLogbook({ data: [ascentRow('s2')], count: 1, error: null })
    expect(await screen.findByText('2 of 3 sent')).toBeInTheDocument()
  })

  it('stays when a later load of the logbook fails', async () => {
    render(<BenchmarksSection board={board} />)
    await answerLogbook({ data: [ascentRow('s1')], count: 1, error: null })
    expect(await screen.findByText('1 of 3 sent')).toBeInTheDocument()
    act(() => void loadAscents())
    await answerLogbook({ data: null, count: null, error: { message: 'offline' } })
    expect(getAscentsState().status).toBe('error')
    expect(screen.getByText('1 of 3 sent')).toBeInTheDocument()
  })

  it('is waited for after the catalog arrives, though Home was seen without it', async () => {
    const slab = h.slab
    h.slab = []
    h.answer = events('s5')
    cache('s5')
    const first = render(<BenchmarksSection board={board} />)
    await answerLogbook({ data: [ascentRow('s1')], count: 1, error: null })
    expect(await screen.findByText('s5')).toBeInTheDocument()
    first.unmount()
    h.slab = slab
    render(<BenchmarksSection board={board} />)
    // Drawn now, the new ones would be pushed down by the progress.
    expect(screen.queryByText('s5')).toBeNull()
    expect(await screen.findByText('1 of 3 sent')).toBeInTheDocument()
    expect(screen.getByText('s5')).toBeInTheDocument()
  })

  it('does not take the new ones away while it arrives after a logbook retry', async () => {
    setAngle(3, 25) // a slab no test before this one has read
    h.answer = events('s6')
    cache('s6')
    render(<BenchmarksSection board={board} />)
    await answerLogbook({ data: null, count: null, error: { message: 'offline' } })
    expect(await screen.findByText('s6')).toBeInTheDocument()
    // A read of the catalog cache that starts only now does not answer.
    h.readSlab = () => new Promise(() => {})
    act(() => void window.dispatchEvent(new Event('online')))
    await answerLogbook({ data: [ascentRow('s1')], count: 1, error: null })
    expect(screen.getByText('s6')).toBeInTheDocument()
    expect(screen.getByText('1 of 3 sent')).toBeInTheDocument()
  })

  it('counts the new benchmarks this visit brought to the device', async () => {
    h.answer = events('s4')
    let arrive = () => {}
    h.pullProblems.mockImplementation(() => new Promise((r) => (arrive = () => r(true))))
    render(<BenchmarksSection board={board} />)
    await answerLogbook({ data: [ascentRow('s1')], count: 1, error: null })
    expect(await screen.findByText('1 of 3 sent')).toBeInTheDocument()
    cache('s4')
    h.slab = [...h.slab, benchmark('s4')]
    await act(async () => arrive())
    expect(await screen.findByText('s4')).toBeInTheDocument()
    expect(await screen.findByText('1 of 4 sent')).toBeInTheDocument()
  })
})

describe('a climb logged while the logbook first loads', () => {
  it('does not stand for the whole logbook: sent benchmarks stay out, and no visit counts', async () => {
    h.auth = 'signedInWithProfile'
    h.answer = events('v8')
    cache('v8')
    render(<BenchmarksSection board={board} />)
    await waitFor(() => expect(h.logbook).toHaveLength(1))
    await act(async () => {
      void createAscent({
        id: 'new', date: new Date().toISOString(), sourceCatalogId: 'other', problemName: 'Other', problemGrade: '6B',
        votedGrade: '6B', tries: 1, stars: 0, comment: '', sent: true, boardLayoutId: 3,
      })
    })
    await settle()
    expect(screen.queryByText('v8')).toBeNull()
    expect(localStorage.getItem('benchmarkHome_anon_3_40')).toBeNull()
  })
})
