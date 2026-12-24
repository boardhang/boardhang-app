import { act, renderHook, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { boardByLayoutId } from '../board/boards'
import { setAngle } from '../board/boardStore'
import type { Ascent } from './ascents'

const h = vi.hoisted(() => ({
  cached: {} as Record<string, number>,
  server: {} as Record<string, number>,
  offline: false,
  asked: [] as string[][],
}))
vi.mock('../catalog/catalogSync', () => ({
  getCatalogProblemsByIds: async (ids: string[]) =>
    new Map(ids.filter((id) => id in h.cached).map((id) => [id, { angle: h.cached[id] }])),
}))
vi.mock('../supabase/client', () => ({
  supabase: {
    from: () => ({
      select: () => ({
        in: (_col: string, ids: string[]) => ({
          abortSignal: async () => {
            h.asked.push(ids)
            if (h.offline) return { data: null, error: { message: 'offline' } }
            return {
              data: ids.filter((id) => id in h.server).map((id) => ({ source_catalog_id: id, angle: h.server[id] })),
              error: null,
            }
          },
        }),
      }),
    }),
  },
}))

const board = boardByLayoutId(5)! // 40° and 25°
const climb = (id: string | null, layoutId = board.layoutId) =>
  ({ id: `row-${id}`, sourceCatalogId: id, boardLayoutId: layoutId }) as Ascent

// The angles live in the module: a fresh copy per test.
let useAngleAscents: typeof import('./problemAngles').useAngleAscents
beforeEach(async () => {
  Object.assign(h, { cached: {}, server: {}, offline: false, asked: [] })
  localStorage.clear()
  vi.resetModules()
  ;({ useAngleAscents } = await import('./problemAngles'))
})
const shown = (r: { ascents: Ascent[] }) => r.ascents.map((a) => a.sourceCatalogId)

describe('useAngleAscents', () => {
  it('asks the server only for problems this device has not cached', async () => {
    h.cached = { a: 40 }
    h.server = { b: 25 }
    const all = [climb('a'), climb('b'), climb('elsewhere', 7)]
    const { result } = renderHook(() => useAngleAscents(all, board))
    expect(result.current.ready).toBe(false)
    await waitFor(() => expect(result.current.ready).toBe(true))
    expect(h.asked).toEqual([['b']])
    expect(shown(result.current)).toEqual(['a'])
    expect(result.current.otherAngleCount).toBe(1)
    expect(JSON.parse(localStorage.getItem('problemAngles')!)).toEqual({ b: 25 })
  })

  it('keeps climbs whose angle cannot be found, and user problems', async () => {
    h.offline = true
    const all = [climb('gone'), climb(null)]
    const { result } = renderHook(() => useAngleAscents(all, board))
    await waitFor(() => expect(result.current.ready).toBe(true))
    expect(shown(result.current)).toEqual(['gone', null])
  })

  it('splits a long logbook into several requests', async () => {
    const ids = Array.from({ length: 250 }, (_, i) => `p${i}`)
    h.server = Object.fromEntries(ids.map((id) => [id, 40]))
    const all = ids.map((id) => climb(id))
    const { result } = renderHook(() => useAngleAscents(all, board))
    await waitFor(() => expect(result.current.ready).toBe(true))
    expect(h.asked.map((b) => b.length)).toEqual([100, 100, 50])
    expect(result.current.ascents).toHaveLength(250)
  })

  it('looks nothing up on a board with one angle', async () => {
    const mini = boardByLayoutId(7)!
    const all = [climb('m', 7)]
    const { result } = renderHook(() => useAngleAscents(all, mini))
    await act(async () => {})
    expect(result.current).toMatchObject({ ready: true, otherAngleCount: 0 })
    expect(h.asked).toEqual([])
  })

  it('follows the angle', async () => {
    h.cached = { a: 40, b: 25 }
    const all = [climb('a'), climb('b')]
    const { result, rerender } = renderHook(() => useAngleAscents(all, board))
    await waitFor(() => expect(shown(result.current)).toEqual(['a']))
    act(() => setAngle(board.layoutId, 25))
    rerender()
    expect(shown(result.current)).toEqual(['b'])
  })
})
