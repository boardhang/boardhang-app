// The MapLibre half of gym-map.tsx, in its own module so the library and its stylesheet
// are a separate chunk that loads only when a map scrolls into view.
//
// Pins are one clustered GeoJSON source drawn with circle layers, not DOM markers: the
// front page has several hundred, and stacked markers cannot be tapped apart.

import { Map as MapLibreMap, LngLatBounds, setWorkerUrl, type GeoJSONSource, type MapGeoJSONFeature } from 'maplibre-gl'
import 'maplibre-gl/dist/maplibre-gl.css'
import type { MapPin } from './gym-map'

// MapLibre runs its tile work in a worker that ships as a separate file. It looks for it
// beside its own script, which a bundle does not have, so the bundler is asked for the
// file's address.
setWorkerUrl(new URL('maplibre-gl/dist/maplibre-gl-worker.mjs', import.meta.url).href)

// OpenFreeMap: free vector tiles from OpenStreetMap data, no key. No service guarantee,
// which is why the pages never depend on the map. Tiles must not be bulk-downloaded or
// precached (their terms).
const STYLE_LIGHT = 'https://tiles.openfreemap.org/styles/positron'
const STYLE_DARK = 'https://tiles.openfreemap.org/styles/dark'

const BRAND = '#3b82f6'
const SOURCE = 'gyms'
const SINGLE_PIN_ZOOM = 13

/** Draw the pins on a map inside `container`. Returns the function that removes it. */
export function mountGymMap(container: HTMLElement, pins: MapPin[]): () => void {
  const scheme = window.matchMedia('(prefers-color-scheme: dark)')
  let remove = build(container, pins, scheme.matches)
  const onScheme = () => {
    remove()
    remove = build(container, pins, scheme.matches)
  }
  scheme.addEventListener('change', onScheme)
  return () => {
    scheme.removeEventListener('change', onScheme)
    remove()
  }
}

/** Build one map. Returns the function that removes it; calling it twice is harmless. */
function build(container: HTMLElement, pins: MapPin[], dark: boolean): () => void {
  const map = new MapLibreMap({
    container,
    style: dark ? STYLE_DARK : STYLE_LIGHT,
    center: [pins[0].lng, pins[0].lat],
    zoom: SINGLE_PIN_ZOOM,
    attributionControl: { compact: true },
    // One finger scrolls the page, two move the map; on desktop the wheel needs Ctrl/Cmd.
    cooperativeGestures: true,
    dragRotate: false,
    pitchWithRotate: false,
  })
  map.touchZoomRotate.disableRotation()

  if (pins.length > 1) {
    const bounds = new LngLatBounds()
    for (const pin of pins) bounds.extend([pin.lng, pin.lat])
    map.fitBounds(bounds, { padding: 40, maxZoom: SINGLE_PIN_ZOOM, duration: 0 })
  }

  let removed = false
  const remove = () => {
    if (removed) return
    removed = true
    map.remove()
  }

  // The style did not load: leave the box empty rather than a blank map with controls.
  // An error after that (one tile, a glyph) leaves the map up.
  let styleLoaded = false
  map.once('style.load', () => {
    styleLoaded = true
  })
  map.on('error', () => {
    // Not from inside the map's own event: let it finish firing first.
    if (!styleLoaded) setTimeout(remove, 0)
  })

  map.on('load', () => {
    // Fold the credit line into its (i) button so it does not cover a small map.
    const credit = container.querySelector('.maplibregl-ctrl-attrib')
    credit?.classList.remove('maplibregl-compact-show')
    credit?.removeAttribute('open')

    map.addSource(SOURCE, {
      type: 'geojson',
      cluster: pins.length > 1,
      clusterRadius: 28,
      clusterMaxZoom: 11,
      data: {
        type: 'FeatureCollection',
        features: pins.map((pin) => ({
          type: 'Feature',
          geometry: { type: 'Point', coordinates: [pin.lng, pin.lat] },
          properties: { filled: pin.filled, href: pin.href ?? '' },
        })),
      },
    })
    map.addLayer({
      id: 'clusters',
      type: 'circle',
      source: SOURCE,
      filter: ['has', 'point_count'],
      paint: {
        'circle-color': BRAND,
        'circle-opacity': 0.85,
        'circle-radius': ['step', ['get', 'point_count'], 12, 10, 15, 50, 19],
        'circle-stroke-color': '#ffffff',
        'circle-stroke-width': 2,
      },
    })
    map.addLayer({
      id: 'cluster-count',
      type: 'symbol',
      source: SOURCE,
      filter: ['has', 'point_count'],
      layout: {
        'text-field': ['get', 'point_count_abbreviated'],
        'text-font': ['Noto Sans Bold'],
        'text-size': 12,
        'text-allow-overlap': true,
      },
      paint: { 'text-color': '#ffffff' },
    })
    // Hollow first, filled second, so a gym whose board is known draws above an unconfirmed one.
    const single = pins.length === 1
    map.addLayer({
      id: 'pins-hollow',
      type: 'circle',
      source: SOURCE,
      filter: ['all', ['!', ['has', 'point_count']], ['!', ['get', 'filled']]],
      paint: {
        'circle-color': '#ffffff',
        'circle-radius': single ? 7 : 5,
        'circle-stroke-color': BRAND,
        'circle-stroke-width': 3,
      },
    })
    map.addLayer({
      id: 'pins-filled',
      type: 'circle',
      source: SOURCE,
      filter: ['all', ['!', ['has', 'point_count']], ['get', 'filled']],
      paint: {
        'circle-color': BRAND,
        'circle-radius': single ? 8 : 6,
        'circle-stroke-color': '#ffffff',
        'circle-stroke-width': 2,
      },
    })

    const pinLayers = ['pins-hollow', 'pins-filled']
    const href = (feature: MapGeoJSONFeature | undefined) => String(feature?.properties?.href ?? '')
    for (const layer of pinLayers) {
      map.on('click', layer, (e) => {
        // Some gyms share a pin. A tap on a stack goes to the page that lists them all
        // (their city's page, one level up) instead of to whichever happens to be on top.
        const under = map.queryRenderedFeatures(e.point, { layers: pinLayers }).map(href).filter(Boolean)
        const targets = [...new Set(under)]
        const parents = new Set(targets.map((t) => t.slice(0, t.lastIndexOf('/'))))
        const target = targets.length > 1 && parents.size === 1 ? [...parents][0] : targets[0]
        if (target) window.location.assign(target)
      })
      map.on('mouseenter', layer, (e) => {
        if (href(e.features?.[0])) map.getCanvas().style.cursor = 'pointer'
      })
      map.on('mouseleave', layer, () => {
        map.getCanvas().style.cursor = ''
      })
    }
    map.on('click', 'clusters', (e) => {
      const feature = e.features?.[0]
      const clusterId = feature?.properties?.cluster_id
      if (feature?.geometry.type !== 'Point' || clusterId === undefined) return
      const center = feature.geometry.coordinates as [number, number]
      void (map.getSource(SOURCE) as GeoJSONSource)
        .getClusterExpansionZoom(clusterId)
        .then((zoom) => map.easeTo({ center, zoom }))
    })
    map.on('mouseenter', 'clusters', () => {
      map.getCanvas().style.cursor = 'pointer'
    })
    map.on('mouseleave', 'clusters', () => {
      map.getCanvas().style.cursor = ''
    })
  })
  return remove
}
