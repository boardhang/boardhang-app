// An open sheet on the Logbook must outlive a change of what is behind it: the screen goes
// between loading, empty and list on a reload or a delete. The store, the angle lookup, the
// problem detail and the log sheet are the real ones; only the server, the device's catalog
// cache and unrelated widgets are faked.

import { act, fireEvent, render, screen } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { ReactNode } from 'react'

const h = vi.hoisted(() => ({
  rows: [] as Record<string, unknown>[],
  search: { problem: '' },
  /** Refuse the held write when it is released. */
  failWrite: false,
  releaseWrite: null as null | (() => void),
  cacheGate: null as null | Promise<void>,
}))
const ANGLE: Record<string, number> = { p40: 40, q40: 40, p25: 25 }
const problem = (id: string) => ({
  source_catalog_id: id, name: 'Problem ' + id, grade: '6B', setter: 's', angle: ANGLE[id],
  holds: [], stars: 0, repeats: 0, is_benchmark: false, method: null, board_layout_id: 0,
})

vi.mock('../supabase/client', () => {
  const from = (table: string) => {
    const q: Record<string, unknown> = {}
    for (const m of ['select', 'eq', 'order', 'limit', 'or', 'in', 'abortSignal']) q[m] = () => q
    q.update = () => ({
      eq: async () => {
        await new Promise<void>((r) => (h.releaseWrite = r))
        return { error: h.failWrite ? { message: 'write failed' } : null }
      },
    })
    q.then = (resolve: (v: unknown) => unknown, reject: (e: unknown) => unknown) => {
      const data = table === 'ascents' ? h.rows : []
      return Promise.resolve({ data, error: null, count: data.length }).then(resolve, reject)
    }
    return q
  }
  return {
    isConfigured: true,
    supabase: {
      auth: { getSession: async () => ({ data: { session: { user: { id: 'u' } } }, error: null }) },
      from,
    },
  }
})
vi.mock('../auth/AuthProvider', () => ({ useAuth: () => ({ status: 'signedIn', isRestoring: false }) }))
vi.mock('../auth/SignInDialog', () => ({ SignInDialog: () => null }))
vi.mock('../auth/SignInPanel', () => ({ SignInPanel: () => null }))
vi.mock('../board/boardStore', async (orig) => {
  const { boardByLayoutId } = await import('../board/boards')
  const board = boardByLayoutId(5)
  return { ...(await orig<object>()), useBoardStore: () => ({ addedBoards: [board], activeBoard: board }) }
})
vi.mock('../catalog/catalogSync', async (orig) => ({
  ...(await orig<object>()),
  getCatalogProblemsByIds: async (ids: string[]) => {
    await h.cacheGate
    return new Map(ids.filter((i) => ANGLE[i]).map((i) => [i, problem(i)]))
  },
}))
vi.mock('@tanstack/react-router', () => {
  const navigate = vi.fn()
  return {
    useNavigate: () => navigate,
    useRouter: () => ({ history: { back: vi.fn() } }),
    getRouteApi: () => ({ useSearch: () => h.search, useNavigate: () => navigate }),
    Link: ({ children }: { children: ReactNode }) => <a>{children}</a>,
  }
})
// Unrelated widgets
vi.mock('./BenchmarkProgressCard', () => ({ BenchmarkProgressCard: () => null }))
vi.mock('./loginImport/ImportNoticeCard', () => ({ ImportNoticeCard: () => null }))
vi.mock('./MoonBoardImportBanner', () => ({ MoonBoardImportBanner: () => null }))
vi.mock('../beta/BetaVideos', () => ({ BetaVideos: () => null }))
vi.mock('../board/CatalogBoard', () => ({ CatalogBoard: () => null }))
vi.mock('../lists/useAddToList', () => ({ useAddToList: () => ({ saveToList: () => {}, element: null }) }))
vi.mock('../ble/useLightUp', () => ({ useLightUp: () => ({ busy: null, lit: false, lightUp: async () => {} }) }))
vi.mock('../catalog/ProblemDetailAddToQueue', () => ({ ProblemDetailAddToQueue: () => null }))
vi.mock('../sessions/useActiveQueueProblems', () => ({ useActiveQueueProblems: () => [] }))

const row = (id: string, src: string | null, date = '2026-12-01T10:00:00.000Z') => ({
  id, date, source_catalog_id: src, user_problem_id: null, problem_name: 'Problem ' + (src ?? 'own'),
  problem_grade: '6B', voted_grade: '6B', tries: 2, stars: 0, comment: '', sent: true, board_layout_id: 5,
})
const tick = () => act(async () => { await new Promise((r) => setTimeout(r, 30)) })

/** The Logbook with the board at 25°, on a freshly loaded store. */
async function open(rows: Record<string, unknown>[], problemId = '') {
  h.rows = rows
  h.search.problem = problemId
  const { setAngle } = await import('../board/boardStore')
  setAngle(5, 25)
  const { LogbookScreen } = await import('./LogbookScreen')
  render(<LogbookScreen />)
  await tick()
  return import('./ascents')
}

beforeEach(() => {
  vi.resetModules()
  localStorage.clear()
  h.failWrite = false
  h.releaseWrite = null
  h.cacheGate = null
})

describe('LogbookScreen — a reload while a log is being written', () => {
  const comment = () =>
    (screen.queryByPlaceholderText('Notes (optional)') as HTMLTextAreaElement | null)?.value

  it.each([
    ['nothing at this angle, then a climb whose angle must be looked up', [row('a', 'p40')], row('b', 'q40')],
    ['nothing at this angle, then a climb that is listed at once', [row('a', 'p40')], row('b', null)],
    ['a climb already listed at this angle', [row('a', 'p40'), row('c', 'p25')], row('b', 'q40')],
  ])('keeps the typed comment: %s', async (_name, start, added) => {
    const { reloadAscents } = await open(start, 'p40')
    fireEvent.click(await screen.findByRole('button', { name: 'Log ascent', hidden: true }))
    fireEvent.change(await screen.findByPlaceholderText('Notes (optional)'), {
      target: { value: 'my long note' },
    })

    let release = () => {}
    h.cacheGate = new Promise<void>((r) => (release = r))
    h.rows = [...h.rows, added]
    await act(async () => {
      await reloadAscents()
    })
    expect(comment()).toBe('my long note')

    release()
    await tick()
    expect(comment()).toBe('my long note')
  })
})

describe('LogbookScreen — a delete the server refuses', () => {
  const newest = row('c', 'p25', '2026-12-02T10:00:00.000Z')

  it.each([
    ['the only climb at this angle', [newest, row('a', 'p40')]],
    ['the only climb on the board', [newest]],
    ['one of two climbs at this angle', [newest, row('d', 'p25')]],
  ])('keeps the sheet open and shows the error: %s', async (_name, rows) => {
    await open(rows)
    fireEvent.click(screen.getAllByRole('button', { name: /^Edit log for/ })[0])
    fireEvent.click(await screen.findByRole('button', { name: 'Delete log' }))
    await tick()
    expect(screen.getByRole('button', { name: 'Delete log' })).toBeInTheDocument()

    h.failWrite = true
    await act(async () => h.releaseWrite?.())
    await tick()
    expect(screen.getByText('write failed')).toBeInTheDocument()
  })
})
