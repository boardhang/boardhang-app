// The map on the "Find a gym" page. Pins are one clustered GeoJSON source drawn with
// circle layers, not DOM markers: there are several hundred, and stacked markers cannot be
// tapped apart. Pins are canvas, so they are not reachable by keyboard or screen reader;
// the card strip in FindGym is that route to every gym.
//
// The parent drives the map through the handle (fly to a gym, fit some gyms) and hears
// back through callbacks. When the library or the style cannot load, `onFailed` fires and
// this renders nothing.

import { useEffect, useImperativeHandle, useRef, useState, type Ref } from 'react'
import type { FilterSpecification, GeoJSONSource, Map as MapLibreMap, MapGeoJSONFeature } from 'maplibre-gl'
import { areaHolds, boundsOf, type LatLng, type MapArea } from './gymSearch'
import { hasBoards, type Gym } from './gymsStore'
import { loadMapLibre, MAP_STYLE_DARK, MAP_STYLE_LIGHT, type MapLibreModule } from './mapLibre'

export interface MapView {
  center: LatLng
  zoom: number
}

function areaOf(map: MapLibreMap): MapArea {
  const c = map.getCenter()
  const b = map.getBounds()
  return {
    center: { lat: c.lat, lng: c.lng },
    west: b.getWest(),
    south: b.getSouth(),
    east: b.getEast(),
    north: b.getNorth(),
  }
}

export interface GymMapHandle {
  flyTo(at: LatLng, zoom: number): void
  /** Bring a gym's pin into sight. A gym in view is not moved to; one outside is centred
   *  at the zoom the map has. If its pin is inside a cluster, zoom in just far enough for
   *  the pin to stand on its own. */
  showGym(gym: Gym): void
  /** Show all of these points; a single point is centred at `maxZoom`. */
  fitTo(points: LatLng[], maxZoom: number): void
}

interface Props {
  ref?: Ref<GymMapHandle>
  /** The gyms to draw: every gym, or the search matches. */
  gyms: Gym[]
  /** The gym whose sheet is open; its pin gets a ring. */
  selectedId: string | null
  /** The user's position after "Near me". */
  me: LatLng | null
  /** Where the map starts. Read once. */
  initialView: MapView
  onSelect: (id: string) => void
  /** The map stopped moving, and once when it first shows. `byUser` is false for a move
   *  this component was asked to make. */
  onMoveEnd?: (area: MapArea, byUser: boolean) => void
  onFailed: () => void
}

const SOURCE = 'gyms'
const ME_SOURCE = 'me'
// The theme's primary and background are CSS variables the canvas cannot read, so the
// pins use the brand blue directly (brand/README.md), as the content site's map does.
const BRAND = '#3b82f6'
const ME_COLOR = '#f97316'
const PIN_LAYERS = ['gym-pins-hollow', 'gym-pins-filled']

/** What a GeoJSON source takes as data. */
type GeoData = Parameters<GeoJSONSource['setData']>[0]

function isDark(): boolean {
  return document.documentElement.classList.contains('dark')
}

function toFeatures(gyms: Gym[]): GeoData {
  return {
    type: 'FeatureCollection',
    features: gyms.map((gym) => ({
      type: 'Feature',
      geometry: { type: 'Point', coordinates: [gym.lng, gym.lat] },
      properties: { id: gym.id, setup: hasBoards(gym) },
    })),
  }
}

function mePoint(me: LatLng | null): GeoData {
  return {
    type: 'FeatureCollection',
    features: me
      ? [{ type: 'Feature', geometry: { type: 'Point', coordinates: [me.lng, me.lat] }, properties: {} }]
      : [],
  }
}

/** Add the sources and layers. Runs on every style load: a new style starts empty. */
function draw(map: MapLibreMap, gyms: Gym[], selectedId: string | null, me: LatLng | null): void {
  map.addSource(SOURCE, {
    type: 'geojson',
    data: toFeatures(gyms),
    cluster: true,
    clusterRadius: 32,
    clusterMaxZoom: 12,
  })
  map.addSource(ME_SOURCE, { type: 'geojson', data: mePoint(me) })
  map.addLayer({
    id: 'gym-clusters',
    type: 'circle',
    source: SOURCE,
    filter: ['has', 'point_count'],
    paint: {
      'circle-color': BRAND,
      'circle-opacity': 0.85,
      'circle-radius': ['step', ['get', 'point_count'], 14, 10, 17, 50, 21],
      'circle-stroke-color': '#ffffff',
      'circle-stroke-width': 2,
    },
  })
  map.addLayer({
    id: 'gym-cluster-count',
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
  // Hollow first, filled second: a gym with a known board draws above one without.
  map.addLayer({
    id: 'gym-pins-hollow',
    type: 'circle',
    source: SOURCE,
    filter: ['all', ['!', ['has', 'point_count']], ['!', ['get', 'setup']]],
    paint: {
      'circle-color': '#ffffff',
      'circle-radius': 6,
      'circle-stroke-color': BRAND,
      'circle-stroke-width': 3,
    },
  })
  map.addLayer({
    id: 'gym-pins-filled',
    type: 'circle',
    source: SOURCE,
    filter: ['all', ['!', ['has', 'point_count']], ['get', 'setup']],
    paint: {
      'circle-color': BRAND,
      'circle-radius': 7,
      'circle-stroke-color': '#ffffff',
      'circle-stroke-width': 2,
    },
  })
  map.addLayer({
    id: 'gym-selected',
    type: 'circle',
    source: SOURCE,
    filter: selectedFilter(selectedId),
    paint: {
      'circle-color': 'rgba(0,0,0,0)',
      'circle-radius': 13,
      'circle-stroke-color': isDark() ? '#ffffff' : '#111827',
      'circle-stroke-width': 3,
    },
  })
  // The user's own position: another colour than the gyms, in a soft halo, so it is not
  // taken for a gym.
  map.addLayer({
    id: 'me-halo',
    type: 'circle',
    source: ME_SOURCE,
    paint: {
      'circle-color': ME_COLOR,
      'circle-opacity': 0.22,
      'circle-radius': 20,
    },
  })
  map.addLayer({
    id: 'me-dot',
    type: 'circle',
    source: ME_SOURCE,
    paint: {
      'circle-color': ME_COLOR,
      'circle-radius': 6,
      'circle-stroke-color': '#ffffff',
      'circle-stroke-width': 2.5,
    },
  })
}

/** The ring layer's filter. With no gym selected it matches an id no gym has. */
function selectedFilter(selectedId: string | null): FilterSpecification {
  return ['all', ['!', ['has', 'point_count']], ['==', ['get', 'id'], selectedId ?? '']]
}

/**
 * The zoom at which this gym's pin stops being part of a cluster, or null when it is not in
 * one (or its cluster is not in the tiles loaded now).
 */
async function zoomToUncluster(map: MapLibreMap, gymId: string): Promise<number | null> {
  const source = map.getSource(SOURCE) as GeoJSONSource | undefined
  if (!source) return null
  try {
    const holds = async (clusterId: number) =>
      (await source.getClusterLeaves(clusterId, Infinity, 0)).some((leaf) => leaf.properties?.id === gymId)
    const seen = new Set<number>()
    let clusterId: number | null = null
    for (const feature of map.querySourceFeatures(SOURCE, { filter: ['has', 'point_count'] })) {
      const id = feature.properties?.cluster_id as number | undefined
      if (id === undefined || seen.has(id)) continue
      seen.add(id)
      if (await holds(id)) {
        clusterId = id
        break
      }
    }
    if (clusterId === null) return null
    // Walk down: the cluster may split into smaller clusters that still hold the gym.
    for (;;) {
      const zoom = await source.getClusterExpansionZoom(clusterId)
      const children = await source.getClusterChildren(clusterId)
      if (children.some((child) => child.properties?.id === gymId)) return zoom
      let next: number | null = null
      for (const child of children) {
        const id = child.properties?.cluster_id as number | undefined
        if (id !== undefined && (await holds(id))) {
          next = id
          break
        }
      }
      if (next === null) return zoom
      clusterId = next
    }
  } catch {
    return null
  }
}

export function GymMap({ ref, gyms, selectedId, me, initialView, onSelect, onMoveEnd, onFailed }: Props) {
  const container = useRef<HTMLDivElement>(null)
  const mapRef = useRef<MapLibreMap | null>(null)
  const libRef = useRef<MapLibreModule | null>(null)
  const [styled, setStyled] = useState(0)
  const [failed, setFailed] = useState(false)

  // The latest props, for handlers and for redrawing after a style change.
  // Which showGym call is the newest: an older one must not move the map after it.
  const showTurn = useRef(0)
  const latest = useRef({ gyms, selectedId, me, onSelect, onMoveEnd, onFailed })
  latest.current = { gyms, selectedId, me, onSelect, onMoveEnd, onFailed }
  const firstView = useRef(initialView)

  useEffect(() => {
    let dead = false
    let map: MapLibreMap | null = null
    const fail = () => {
      if (dead) return
      dead = true
      map?.remove()
      mapRef.current = null
      setFailed(true)
      latest.current.onFailed()
    }

    loadMapLibre()
      .then((lib) => {
        if (dead || !container.current) return
        libRef.current = lib
        const { center, zoom } = firstView.current
        map = new lib.Map({
          container: container.current,
          style: isDark() ? MAP_STYLE_DARK : MAP_STYLE_LIGHT,
          center: [center.lng, center.lat],
          zoom,
          attributionControl: { compact: true },
          dragRotate: false,
          pitchWithRotate: false,
        })
        map.touchZoomRotate.disableRotation()
        mapRef.current = map
        const current = map

        let everStyled = false
        current.on('style.load', () => {
          if (dead) return
          everStyled = true
          const now = latest.current
          draw(current, now.gyms, now.selectedId, now.me)
          // Fold the credit line into its (i) button so it does not cover the cards.
          const credit = container.current?.querySelector('.maplibregl-ctrl-attrib')
          credit?.classList.remove('maplibregl-compact-show')
          credit?.removeAttribute('open')
          setStyled((n) => n + 1)
        })
        current.once('load', () => {
          if (!dead) latest.current.onMoveEnd?.(areaOf(current), false)
        })
        // The style did not load: no map. An error after that (one tile) leaves it up.
        current.on('error', () => {
          if (!everStyled) setTimeout(fail, 0)
        })
        current.on('moveend', (e) => {
          latest.current.onMoveEnd?.(areaOf(current), 'originalEvent' in e && !!e.originalEvent)
        })

        const idOf = (feature: MapGeoJSONFeature | undefined) => String(feature?.properties?.id ?? '')
        for (const layer of PIN_LAYERS) {
          current.on('click', layer, (e) => {
            const id = idOf(e.features?.[0])
            if (id) latest.current.onSelect(id)
          })
          current.on('mouseenter', layer, () => {
            current.getCanvas().style.cursor = 'pointer'
          })
          current.on('mouseleave', layer, () => {
            current.getCanvas().style.cursor = ''
          })
        }
        current.on('click', 'gym-clusters', (e) => {
          const feature = e.features?.[0]
          const clusterId = feature?.properties?.cluster_id
          if (feature?.geometry.type !== 'Point' || clusterId === undefined) return
          const at = feature.geometry.coordinates as [number, number]
          void (current.getSource(SOURCE) as GeoJSONSource)
            .getClusterExpansionZoom(clusterId)
            .then((zoom) => current.easeTo({ center: at, zoom }))
        })
      })
      .catch(fail)

    // The app theme is a class on <html>; swap the map style when it changes.
    const observer = new MutationObserver(() => {
      mapRef.current?.setStyle(isDark() ? MAP_STYLE_DARK : MAP_STYLE_LIGHT)
    })
    observer.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] })

    return () => {
      observer.disconnect()
      if (!dead) {
        dead = true
        map?.remove()
      }
      mapRef.current = null
    }
  }, [])

  // Keep the drawn data in step with the props once a style is up.
  useEffect(() => {
    const source = mapRef.current?.getSource(SOURCE) as GeoJSONSource | undefined
    source?.setData(toFeatures(gyms))
  }, [gyms, styled])

  useEffect(() => {
    const map = mapRef.current
    if (map?.getLayer('gym-selected')) map.setFilter('gym-selected', selectedFilter(selectedId))
  }, [selectedId, styled])

  useEffect(() => {
    const source = mapRef.current?.getSource(ME_SOURCE) as GeoJSONSource | undefined
    source?.setData(mePoint(me))
  }, [me, styled])

  useImperativeHandle(ref, () => ({
    flyTo(at, zoom) {
      mapRef.current?.flyTo({ center: [at.lng, at.lat], zoom, duration: 700 })
    },
    showGym(gym) {
      const map = mapRef.current
      if (!map) return
      const turn = ++showTurn.current
      const center: [number, number] = [gym.lng, gym.lat]
      const mine = () => turn === showTurn.current && mapRef.current === map
      void zoomToUncluster(map, gym.id).then((zoom) => {
        if (!mine()) return
        const closer = zoom !== null && zoom > map.getZoom()
        const inView = areaHolds(areaOf(map), gym)
        if (closer || !inView) map.easeTo({ center, ...(closer ? { zoom } : {}), duration: 500 })
        // The gym may have been outside the loaded tiles, so its cluster was not known:
        // look once more where the map has come to rest.
        if (zoom !== null) return
        void map.once('idle').then(() => {
          if (!mine()) return
          void zoomToUncluster(map, gym.id).then((later) => {
            if (mine() && later !== null && later > map.getZoom()) map.easeTo({ center, zoom: later, duration: 500 })
          })
        })
      })
    },
    fitTo(points, maxZoom) {
      const map = mapRef.current
      const box = boundsOf(points)
      if (!map || !box) return
      const [sw, ne] = box
      map.fitBounds(
        [
          [sw.lng, sw.lat],
          [ne.lng, ne.lat],
        ],
        // Room for the search box above and the card strip below.
        { padding: { top: 110, bottom: 150, left: 40, right: 40 }, maxZoom, duration: 700 },
      )
    },
  }))

  if (failed) return null
  return (
    <div
      ref={container}
      role="region"
      aria-label="Map of gyms. Every gym on it is also in the list below."
      className="size-full bg-muted"
    />
  )
}
