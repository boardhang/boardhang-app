import { act, renderHook, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { boardByLayoutId } from '../board/boards'
import { setAngle } from '../board/boardStore'
import type { Ascent } from './ascents'

const h = vi.hoisted(() => ({
  cached: {} as Record<string, number>,
  server: {} as Record<string, number>,
  offline: false,
  /** The device's database never answers. */
  cacheStuck: false,
  /** When set, a request waits for its own release before answering. */
  held: null as null | ((offline: boolean) => void)[],
  asked: [] as string[][],
}))
vi.mock('../catalog/catalogSync', () => ({
  getCatalogProblemsByIds: async (ids: string[]) => {
    if (h.cacheStuck) await new Promise(() => {})
    return new Map(ids.filter((id) => id in h.cached).map((id) => [id, { angle: h.cached[id] }]))
  },
}))
vi.mock('../supabase/client', () => ({
  supabase: {
    from: () => ({
      select: () => ({
        in: (_col: string, ids: string[]) => ({
          abortSignal: async () => {
            h.asked.push(ids)
            const held = h.held
            const offline = held ? await new Promise<boolean>((r) => held.push(r)) : h.offline
            if (offline) return { data: null, error: { message: 'offline' } }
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
let resolveAngles: typeof import('./problemAngles').resolveAngles
beforeEach(async () => {
  Object.assign(h, { cached: {}, server: {}, offline: false, cacheStuck: false, held: null, asked: [] })
  localStorage.clear()
  vi.resetModules()
  ;({ useAngleAscents, resolveAngles } = await import('./problemAngles'))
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
    expect(result.current.otherAngle).toHaveLength(1)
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
    expect(result.current).toMatchObject({ ready: true, otherAngle: [] })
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

  it('keeps an angle one lookup found when an overlapping one fails', async () => {
    h.server = { slab: 25 }
    h.held = []
    const both = [resolveAngles(['slab']), resolveAngles(['slab'])] // Home, then Logbook
    await waitFor(() => expect(h.held).toHaveLength(2))
    h.held[0](false)
    await both[0]
    h.held[1](true)
    await both[1]
    const all = [climb('slab')]
    const { result } = renderHook(() => useAngleAscents(all, board))
    expect(shown(result.current)).toEqual([])
    expect(result.current.otherAngle).toHaveLength(1)
  })

  it('is not ready until the first lookup is done, then stays ready as climbs are added', async () => {
    h.server = { a: 40, b: 40 }
    h.held = []
    const first = [climb(null), climb('a')]
    const { result, rerender } = renderHook(({ all }) => useAngleAscents(all, board), {
      initialProps: { all: [] as Ascent[] },
    })
    rerender({ all: first })
    expect(result.current.ready).toBe(false) // the user's own problem is known, 'a' is not
    await waitFor(() => expect(h.held).toHaveLength(1))
    await act(async () => h.held![0](false))
    await waitFor(() => expect(result.current.ready).toBe(true))
    rerender({ all: [...first, climb('b')] })
    expect(result.current.ready).toBe(true)
  })

  it('goes on to the server when the device’s database never answers', async () => {
    vi.useFakeTimers()
    try {
      h.cacheStuck = true
      h.server = { a: 40, b: 25 }
      const all = [climb('a'), climb('b')]
      const { result } = renderHook(() => useAngleAscents(all, board))
      await act(() => vi.advanceTimersByTimeAsync(10_000))
      expect(result.current.ready).toBe(true)
      expect(shown(result.current)).toEqual(['a'])
    } finally {
      vi.useRealTimers()
    }
  })

  it('goes back to not ready when a load brings many climbs at once', async () => {
    h.cached = { a: 40 }
    h.server = { b: 40, c: 25, d: 40 }
    const { result, rerender } = renderHook(({ all }) => useAngleAscents(all, board), {
      initialProps: { all: [climb('a')] },
    })
    await waitFor(() => expect(result.current.ready).toBe(true))
    rerender({ all: ['a', 'b', 'c', 'd'].map((id) => climb(id)) }) // an import just finished
    expect(result.current.ready).toBe(false)
    await waitFor(() => expect(result.current.ready).toBe(true))
    expect(shown(result.current)).toEqual(['a', 'b', 'd'])
    expect(result.current.otherAngle).toHaveLength(1)
  })

  it.each(['after a while', 'when the connection returns'])('asks again %s if a request failed', async (when) => {
    vi.useFakeTimers()
    try {
      h.offline = true
      h.server = { slab: 25 }
      const all = [climb('slab')]
      const { result, unmount } = renderHook(() => useAngleAscents(all, board))
      await act(() => vi.advanceTimersByTimeAsync(0))
      expect(shown(result.current)).toEqual(['slab'])
      h.offline = false
      if (when === 'after a while') await act(() => vi.advanceTimersByTimeAsync(20_000))
      else {
        window.dispatchEvent(new Event('online'))
        await act(() => vi.advanceTimersByTimeAsync(0))
      }
      expect(shown(result.current)).toEqual([])
      expect(result.current.otherAngle).toHaveLength(1)
      // Answered: nothing more to ask.
      const asked = h.asked.length
      window.dispatchEvent(new Event('online'))
      await act(() => vi.advanceTimersByTimeAsync(60_000))
      expect(h.asked).toHaveLength(asked)
      unmount()
    } finally {
      vi.useRealTimers()
    }
  })

  it('does not keep asking for a problem the server does not have', async () => {
    vi.useFakeTimers()
    try {
      const all = [climb('gone')]
      renderHook(() => useAngleAscents(all, board))
      await act(() => vi.advanceTimersByTimeAsync(60_000))
      expect(h.asked).toHaveLength(1)
    } finally {
      vi.useRealTimers()
    }
  })

  it('stops waiting when the server call never settles, and asks again', async () => {
    vi.useFakeTimers()
    try {
      // supabase-js refreshes an expired token before the request, out of the abort's reach.
      h.held = []
      h.server = { slab: 25 }
      const all = [climb('slab')]
      const { result } = renderHook(() => useAngleAscents(all, board))
      await act(() => vi.advanceTimersByTimeAsync(6000))
      expect(result.current.ready).toBe(true)
      expect(shown(result.current)).toEqual(['slab'])
      h.held = null
      await act(() => vi.advanceTimersByTimeAsync(20_000))
      expect(shown(result.current)).toEqual([])
      expect(result.current.otherAngle).toHaveLength(1)
    } finally {
      vi.useRealTimers()
    }
  })
})
