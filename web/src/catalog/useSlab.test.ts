import { act, renderHook, waitFor } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { CatalogProblem, SyncResult } from './catalogSync'
import { readSlab, resyncSlab, syncSlab } from './catalogSync'
import { useSlab } from './useSlab'

vi.mock('./catalogSync', () => ({
  readSlab: vi.fn(),
  syncSlab: vi.fn(),
  resyncSlab: vi.fn(),
}))

const readSlabMock = vi.mocked(readSlab)
const syncSlabMock = vi.mocked(syncSlab)
const resyncSlabMock = vi.mocked(resyncSlab)

function problem(id: string): CatalogProblem {
  return {
    source_catalog_id: id,
    layout_id: 7,
    angle: 40,
    name: `Problem ${id}`,
    grade: '6A',
    user_grade: null,
    setter: 'setter',
    stars: 3,
    repeats: 10,
    is_benchmark: false,
    method: null,
    holds: [],
  }
}

const synced = (problems: CatalogProblem[]): SyncResult => ({ problems, synced: true })

/** A promise whose resolution is controlled by the test, for ordering races. */
function defer<T>() {
  let resolve!: (value: T) => void
  const promise = new Promise<T>((r) => {
    resolve = r
  })
  return { promise, resolve }
}

beforeEach(() => {
  vi.clearAllMocks()
})

describe('useSlab', () => {
  it('returns the cached slab and resolves without error', async () => {
    const cached = [problem('a')]
    readSlabMock.mockResolvedValue(cached)
    syncSlabMock.mockResolvedValue(synced(cached))

    const { result } = renderHook(() => useSlab(7, 40))

    await waitFor(() => expect(result.current.loading).toBe(false))
    expect(result.current.problems).toEqual(cached)
    expect(result.current.degraded).toBe(false)
    expect(readSlabMock).toHaveBeenCalledWith(7, 40)
  })

  it('flags degraded when the sync could not reach the server but cache is served', async () => {
    // The real degraded path: syncSlab resolves (never throws) with synced:false
    // because the network pull failed while the browser still reports online.
    const cached = [problem('b')]
    readSlabMock.mockResolvedValue(cached)
    syncSlabMock.mockResolvedValue({ problems: cached, synced: false })

    const { result } = renderHook(() => useSlab(7, 40))

    await waitFor(() => expect(result.current.loading).toBe(false))
    expect(result.current.problems).toEqual(cached)
    expect(result.current.degraded).toBe(true)
  })

  it('falls back to cache and flags degraded if syncSlab itself throws', async () => {
    const cached = [problem('c')]
    readSlabMock.mockResolvedValue(cached)
    syncSlabMock.mockRejectedValue(new Error('indexeddb read failed'))

    const { result } = renderHook(() => useSlab(7, 40))

    await waitFor(() => expect(result.current.loading).toBe(false))
    expect(result.current.problems).toEqual(cached)
    expect(result.current.degraded).toBe(true)
  })

  it('yields an empty list with no error and not degraded when unconfigured', async () => {
    readSlabMock.mockResolvedValue([])
    syncSlabMock.mockResolvedValue(synced([]))

    const { result } = renderHook(() => useSlab(7, 40))

    await waitFor(() => expect(result.current.loading).toBe(false))
    expect(result.current.problems).toEqual([])
    expect(result.current.degraded).toBe(false)
  })

  it('reloads when the slab changes', async () => {
    readSlabMock.mockResolvedValue([])
    syncSlabMock.mockResolvedValue(synced([problem('d1')]))

    const { result, rerender } = renderHook(({ l, a }) => useSlab(l, a), {
      initialProps: { l: 7, a: 40 },
    })
    await waitFor(() => expect(result.current.loading).toBe(false))

    syncSlabMock.mockResolvedValue(synced([problem('d2')]))
    rerender({ l: 5, a: 25 })

    await waitFor(() => expect(syncSlabMock).toHaveBeenCalledWith(5, 25))
    await waitFor(() => expect(result.current.problems).toEqual([problem('d2')]))
  })

  it('resync() re-pulls the slab and swaps in the fresh problems', async () => {
    readSlabMock.mockResolvedValue([problem('old')])
    syncSlabMock.mockResolvedValue(synced([problem('old')]))
    resyncSlabMock.mockResolvedValue(synced([problem('old'), problem('fresh')]))

    const { result } = renderHook(() => useSlab(7, 40))
    await waitFor(() => expect(result.current.loading).toBe(false))

    await act(async () => {
      const ok = await result.current.resync()
      expect(ok).toBe(true)
    })
    expect(resyncSlabMock).toHaveBeenCalledWith(7, 40)
    expect(result.current.problems).toEqual([problem('old'), problem('fresh')])
    expect(result.current.degraded).toBe(false)
  })

  it('resync() reports the offline outcome and flags degraded', async () => {
    readSlabMock.mockResolvedValue([problem('cached')])
    syncSlabMock.mockResolvedValue(synced([problem('cached')]))
    resyncSlabMock.mockResolvedValue({ problems: [problem('cached')], synced: false })

    const { result } = renderHook(() => useSlab(7, 40))
    await waitFor(() => expect(result.current.loading).toBe(false))

    await act(async () => {
      const ok = await result.current.resync()
      expect(ok).toBe(false)
    })
    expect(result.current.degraded).toBe(true)
  })

  it('discards a stale slab response that resolves after a newer one', async () => {
    const first = defer<SyncResult>()
    const second = defer<SyncResult>()
    readSlabMock.mockResolvedValue([])
    syncSlabMock.mockReturnValueOnce(first.promise).mockReturnValueOnce(second.promise)

    const { result, rerender } = renderHook(({ l, a }) => useSlab(l, a), {
      initialProps: { l: 7, a: 40 },
    })
    rerender({ l: 5, a: 25 })

    // The newer slab (second) resolves first.
    second.resolve(synced([problem('new')]))
    await waitFor(() => expect(result.current.problems).toEqual([problem('new')]))

    // The stale first-slab response arrives late and must be ignored.
    first.resolve(synced([problem('stale')]))
    await Promise.resolve()
    expect(result.current.problems).toEqual([problem('new')])
  })

  it('does not read a sync overtaken by a full pull as offline', async () => {
    readSlabMock.mockResolvedValue([])
    syncSlabMock.mockResolvedValue({ problems: [problem('a')], synced: true })
    const { result } = renderHook(() => useSlab(7, 40))
    await waitFor(() => expect(result.current.loading).toBe(false))
    syncSlabMock.mockResolvedValue({ problems: [], synced: false, superseded: true })
    resyncSlabMock.mockReturnValue(new Promise(() => {}))
    await act(async () => {
      const refreshed = result.current.refresh()
      void result.current.resync()
      expect(await refreshed).toBeNull()
    })
    expect(result.current.degraded).toBe(false)
    expect(result.current.problems).toHaveLength(1)
  })

  it('stops loading when the full pull that overtook the first load cannot read the cache', async () => {
    readSlabMock.mockResolvedValue([problem('a')])
    let overtaken = (_: SyncResult) => {}
    syncSlabMock.mockReturnValue(new Promise((r) => (overtaken = r)))
    resyncSlabMock.mockRejectedValue(new Error('connection lost'))
    const { result } = renderHook(() => useSlab(7, 40))
    await waitFor(() => expect(result.current.problems).toHaveLength(1))
    await act(async () => {
      const pulled = result.current.resync().catch(() => 'threw')
      overtaken({ problems: [], synced: false, superseded: true })
      expect(await pulled).toBe(false)
    })
    expect(result.current).toMatchObject({ loading: false, degraded: true })
    expect(result.current.problems).toHaveLength(1)
  })

  it('goes on by itself when a full pull from elsewhere overtakes the first load', async () => {
    readSlabMock.mockResolvedValue([])
    syncSlabMock
      .mockResolvedValueOnce({ problems: [], synced: false, superseded: true })
      .mockResolvedValueOnce({ problems: [problem('a')], synced: true })
    const { result } = renderHook(() => useSlab(7, 40))
    await waitFor(() => expect(result.current).toMatchObject({ loading: false, degraded: false }))
    expect(result.current.problems).toHaveLength(1)
  })
})
