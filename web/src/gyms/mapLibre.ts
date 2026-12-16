// The one place the map library is imported, and only ever dynamically: MapLibre GL is
// about 300 kB gzipped and most sessions never open the map. The build names its chunk,
// stylesheet and worker `maplibre-gl-*`, and vite.config.ts keeps files with that prefix
// out of the service worker's precache. Nothing caches them at runtime either, so offline
// this import rejects and the page shows its "map needs a connection" message.

import type * as MapLibre from 'maplibre-gl'

export type MapLibreModule = typeof MapLibre

let loading: Promise<MapLibreModule> | null = null

export function loadMapLibre(): Promise<MapLibreModule> {
  if (loading) return loading
  loading = (async () => {
    const [lib, worker] = await Promise.all([
      import('maplibre-gl'),
      // MapLibre runs its tile work in a worker that ships as a separate file. It looks
      // for it beside its own script, which a bundle does not have, so Vite is asked for
      // the built file's address.
      import('maplibre-gl/dist/maplibre-gl-worker.mjs?url'),
      import('maplibre-gl/dist/maplibre-gl.css'),
    ])
    lib.setWorkerUrl(worker.default)
    return lib
  })()
  // A failed load (offline) must not be remembered: the next visit tries again.
  loading.catch(() => {
    loading = null
  })
  return loading
}

// OpenFreeMap: free vector tiles from OpenStreetMap data, no key and no service guarantee.
// Its terms forbid bulk download, so tiles are never precached.
export const MAP_STYLE_LIGHT = 'https://tiles.openfreemap.org/styles/positron'
export const MAP_STYLE_DARK = 'https://tiles.openfreemap.org/styles/dark'
