// A stand-in for MapLibre's Map, for the suites of the pages that show a GymMap: jsdom has
// no WebGL. A suite mocks `gyms/mapLibre` so that `loadMapLibre()` resolves `{ Map: FakeMap }`,
// then drives the newest map through `FakeMap.last`: `fire('style.load')` and `fire('load')`
// as MapLibre would, `fire('click:gym-pins-filled', …)` for a tap on a pin. The map does
// not move when asked to (`flyTo`, `easeTo` and `fitBounds` are spies); a suite moves it by
// setting `center` and `zoom` and firing `moveend`.

import { vi } from 'vitest'

type Handler = (event: Record<string, unknown>) => void

export type Feature = { properties: Record<string, unknown> }
export interface FakeSource {
  data: { features: Feature[] }
  setData: ReturnType<typeof vi.fn>
  getClusterLeaves: ReturnType<typeof vi.fn>
  getClusterChildren: ReturnType<typeof vi.fn>
  getClusterExpansionZoom: ReturnType<typeof vi.fn>
}

export class FakeMap {
  static last: FakeMap | null = null
  options: { center: [number, number]; zoom: number; style: string }
  handlers = new Map<string, Handler[]>()
  sources = new Map<string, FakeSource>()
  layers = new Map<string, unknown>()
  center = { lat: 0, lng: 0 }
  zoom = 0
  /** The clusters drawn now, as `querySourceFeatures` gives them. None unless a test says so. */
  clusters: Feature[] = []
  /** Resolvers of `once(type)` promises still waiting. */
  waiting = new Map<string, (() => void)[]>()
  onceHandlers = new Map<string, Handler[]>()
  flyTo = vi.fn()
  fitBounds = vi.fn()
  easeTo = vi.fn()
  setStyle = vi.fn()
  setFilter = vi.fn()
  remove = vi.fn()
  touchZoomRotate = { disableRotation: () => {} }

  constructor(options: FakeMap['options']) {
    this.options = options
    this.center = { lat: options.center[1], lng: options.center[0] }
    this.zoom = options.zoom
    FakeMap.last = this
  }
  on(type: string, a: unknown, b?: unknown) {
    const key = typeof a === 'string' ? `${type}:${a}` : type
    const handler = (typeof a === 'function' ? a : b) as Handler
    this.handlers.set(key, [...(this.handlers.get(key) ?? []), handler])
  }
  once(type: string, handler?: Handler) {
    if (!handler) {
      return new Promise<void>((resolve) => this.waiting.set(type, [...(this.waiting.get(type) ?? []), resolve]))
    }
    this.onceHandlers.set(type, [...(this.onceHandlers.get(type) ?? []), handler])
    return this
  }
  fire(key: string, event: Record<string, unknown> = {}) {
    for (const handler of this.handlers.get(key) ?? []) handler(event)
    const once = this.onceHandlers.get(key) ?? []
    this.onceHandlers.delete(key)
    for (const handler of once) handler(event)
    for (const resolve of this.waiting.get(key) ?? []) resolve()
    this.waiting.delete(key)
  }
  addSource(id: string, spec: { data: never }) {
    const source: FakeSource = {
      data: spec.data,
      setData: vi.fn((data: never) => void (source.data = data)),
      getClusterLeaves: vi.fn(async () => []),
      getClusterChildren: vi.fn(async () => []),
      getClusterExpansionZoom: vi.fn(async () => 0),
    }
    this.sources.set(id, source)
  }
  querySourceFeatures = vi.fn(() => this.clusters)
  /** What the map shows: a box around the centre that halves with each zoom level. At the
   *  default view (zoom 3.3) it is about 20° up and down and 30° to each side. */
  getBounds() {
    const lat = 200 / 2 ** this.zoom
    const lng = 300 / 2 ** this.zoom
    const at = this.center
    return {
      getWest: () => at.lng - lng,
      getEast: () => at.lng + lng,
      getSouth: () => at.lat - lat,
      getNorth: () => at.lat + lat,
    }
  }
  getZoom() {
    return this.zoom
  }
  getSource(id: string) {
    return this.sources.get(id)
  }
  addLayer(layer: { id: string }) {
    this.layers.set(layer.id, layer)
  }
  getLayer(id: string) {
    return this.layers.get(id)
  }
  getCenter() {
    return this.center
  }
  getCanvas() {
    return { style: {} }
  }
}
