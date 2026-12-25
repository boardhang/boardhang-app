// React binding for the catalog sync/cache layer. Reads the cached slab
// immediately for a fast first paint, then refreshes it via the best-effort
// delta sync. Surfaces loading and a `degraded` flag so the UI can show cached
// results with an offline banner (see the catalog list, U8).

import { useCallback, useEffect, useRef, useState } from 'react'
import { readSlab, resyncSlab, syncSlab, type CatalogProblem, type SyncResult } from './catalogSync'

export interface SlabState {
  /** The slab's problems (cached, then refreshed). */
  problems: CatalogProblem[]
  /** True until the first sync attempt for this slab resolves. */
  loading: boolean
  /** True when the slab is being served from cache because the sync couldn't
   *  reach the server (offline or a transient failure). */
  degraded: boolean
  /** Force a full re-pull of this slab (pull-to-refresh). Resolves to whether the
   *  network pull succeeded, so the caller can toast success vs. offline, or to null
   *  when a later full pull took over, which reports for itself. */
  resync: () => Promise<boolean | null>
  /** Pull only what changed since the last sync. Resolves like `resync`. */
  refresh: () => Promise<boolean | null>
}

type SlabData = Omit<SlabState, 'resync' | 'refresh'>

const INITIAL: SlabData = { problems: [], loading: true, degraded: false }

/**
 * Load and keep the given board+angle slab. Lazy per slab: changing `layoutId`
 * or `angle` reloads. Browsing works offline after a slab's first sync.
 */
export function useSlab(layoutId: number, angle: number): SlabState {
  const [state, setState] = useState<SlabData>(INITIAL)
  // Guard resync and refresh results against a slab switch mid-refresh (same cancel discipline
  // as the load effect): a resync resolving after the user changed board/angle must
  // not overwrite the new slab's rows.
  const slabRef = useRef({ layoutId, angle })
  slabRef.current = { layoutId, angle }

  // The newest pull of this hook; closing it or changing the slab retires that one as well.
  const newestPull = useRef(0)
  const retirePulls = useCallback(() => void newestPull.current++, [])
  // Run a pull. One overtaken by a full pull from elsewhere (Settings, a screen just closed)
  // goes on from where that one is, as nothing else reports back here. One overtaken by this
  // hook's own leaves the result to it, and stays `superseded`.
  const run = useCallback(async (sync: typeof syncSlab): Promise<SyncResult> => {
    const mine = ++newestPull.current
    let result = await sync(layoutId, angle)
    while (result.superseded && newestPull.current === mine) result = await syncSlab(layoutId, angle)
    return result
  }, [layoutId, angle])

  const pull = useCallback(async (sync: typeof syncSlab): Promise<boolean | null> => {
    const isShown = () => slabRef.current.layoutId === layoutId && slabRef.current.angle === angle
    let result: SyncResult
    try {
      result = await run(sync)
    } catch {
      // The cache could not be read. Keep what is shown, but do not leave it loading: a load
      // that this pull overtook has left that to it.
      if (isShown()) setState((s) => ({ ...s, loading: false, degraded: true }))
      return false
    }
    const { problems, synced, superseded } = result
    // The pull that overtook this one shows its own result.
    if (superseded) return null
    if (isShown()) {
      setState({ problems, loading: false, degraded: !synced })
    }
    return synced
  }, [run, layoutId, angle])
  const resync = useCallback(() => pull(resyncSlab), [pull])
  const refresh = useCallback(() => pull(syncSlab), [pull])

  useEffect(() => {
    let cancelled = false
    // Reset problems too, so a slab switch never briefly shows the previous
    // board's rows while the new slab loads.
    setState({ problems: [], loading: true, degraded: false })

    async function load() {
      // Fast path: show whatever is cached before the network round-trip.
      try {
        const cached = await readSlab(layoutId, angle)
        if (!cancelled) setState({ problems: cached, loading: true, degraded: false })
      } catch {
        // A cache read failure is non-fatal; the sync below still runs.
      }

      // Refresh via best-effort delta sync. syncSlab reports whether the network
      // pull actually succeeded; degraded reflects that real outcome (offline OR a
      // same-network 5xx/CORS/timeout), not a navigator.onLine guess. A throw here
      // means the final cache read failed — fall back defensively.
      try {
        const { problems, synced, superseded } = await run(syncSlab)
        if (!cancelled && !superseded) setState({ problems, loading: false, degraded: !synced })
      } catch {
        const cached = await readSlab(layoutId, angle).catch(() => [] as CatalogProblem[])
        if (!cancelled) setState({ problems: cached, loading: false, degraded: true })
      }
    }

    void load()
    return () => {
      cancelled = true
      retirePulls()
    }
  }, [run, retirePulls, layoutId, angle])

  return { ...state, resync, refresh }
}
