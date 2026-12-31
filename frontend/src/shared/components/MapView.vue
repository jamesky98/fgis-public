<script setup lang="ts">
// 共用地圖元件：三個入口都用它。
// OpenLayers 的 Map、Layer 不放進 Vue 的 ref／reactive（深層 Proxy 會包住大量內部物件），放在一般變數。
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { hitToleranceFor, nearestFirst, pointDistance } from '@/shared/map/pickTouch'
import OlMap from 'ol/Map'
import View from 'ol/View'
import { fromLonLat, get as getProjection, toLonLat, transformExtent } from 'ol/proj'
import { Circle as CircleStyle, Fill, Stroke, Style, Text } from 'ol/style'
import VectorLayer from 'ol/layer/Vector'
import VectorSource from 'ol/source/Vector'
import Feature, { type FeatureLike } from 'ol/Feature'
import Point from 'ol/geom/Point'
import { defaults as defaultControls, ScaleLine } from 'ol/control'
import { createExtraLayers, createTileLayers, setSensitiveTiles, type LayerKey, type QueryLayer, type TileLayers } from '../map/layers'
import type VectorTileLayer from 'ol/layer/VectorTile'
import { DEFAULT_HOME, type MapStyleConfig } from '../map/mapStyle'
import { basemapDef, createBasemapLayer, createBasemapSource, effectiveBasemap, type BasemapKey } from '../map/basemap'
import { formatViewHash, parseViewHash } from '../map/viewState'
import type TileLayer from 'ol/layer/Tile'
import { createOutlineStyle, outlineFeatures, type Outline } from '../map/outline'
import { clampBbox, isDimmed, MATCH_DOT_STYLE, type MapMatch } from '../map/filterMap'
import { applyAttribution, loadAttribution } from '../map/attribution'

/**
 * layer：查詢用的圖層（後台新增的圖層都是 extra_feature，0072）；title：圖層名稱；zIndex：點到的那個圖層的疊放順序
 * （疊在一起時取最上層，0072 起順序由後台決定，不再是固定的清單）
 */
export type PickedFeature = {
  layer: QueryLayer; id: number | null; props: Record<string, unknown>; title: string; zIndex: number
  /** 點到的形狀是點、線還是面（疊在一起時點、線優先：layers.ts 的 pickRank） */
  geom: 'point' | 'line' | 'area'
  /** 點離點擊處幾個像素（線、面沒有）：同一層好幾個點時最近的先選（pickTouch.ts） */
  dist?: number | null
}

const props = withDefaults(defineProps<{
  mapStyle: MapStyleConfig
  visible: Record<LayerKey, boolean>
  /** 底圖：false 或不給＝沒有底圖；給物件＝有底圖，crossOrigin 為建立地圖前探測到的值（見 map/basemap.ts） */
  basemap?: {
    crossOrigin: 'anonymous' | undefined
    visible: boolean
    /** 編輯頁可切換底圖（basemap.ts 的 BASEMAPS）；不給＝灰階 */
    key?: BasemapKey
    /** 不透明度 0～1；不給＝那種底圖的預設 */
    opacity?: number
    /** 各底圖主機的探測結果（國土測繪中心、OSM 是不同主機）；沒有的用 crossOrigin */
    crossOrigins?: Partial<Record<BasemapKey, 'anonymous' | undefined>>
  } | false
  /** 後台新增的圖層（0072）各自開不開（圖層代碼 → 開關）；沒列的不顯示（編輯頁 e2 才有開關） */
  extraVisible?: Record<string, boolean>
  /** 圖磚圖層的不透明度 0～1（編輯頁圖層清單的透明度）；沒給的是 1 */
  opacity?: Partial<Record<LayerKey, number>>
  center?: [number, number] // 經緯度
  zoom?: number
  /** 開頁時至少放大到這一級（編輯頁：從瀏覽頁帶來的畫面太遠時放大到能編輯的級數，中心不變） */
  minInitialZoom?: number
  /**
   * 最大縮放等級（預設 20）。圖磚來源只到 z20（layers.ts、basemap.ts 的 maxZoom），超過時 OpenLayers 把 z20 的圖磚放大顯示，
   * 不會多要圖磚；編輯頁開到 23 讓編輯者看細節（使用者要求）
   */
  maxZoom?: number
  /**
   * 畫面位置要不要讀寫網址的 #map=…（預設要：瀏覽、編輯頁換頁或重新整理後停在同一處）。
   * 後台的 # 記的是分頁（#featured），地圖模式要關掉，否則移動地圖就把分頁蓋掉。
   * 預設值一定要寫在 withDefaults：Vue 把沒傳的 boolean prop 當成 false（不是 undefined），
   * 2026-10-13 起瀏覽、編輯頁因此都不讀寫網址，互換時回到預設畫面（2026-10-18 使用者回報；踩過的坑第七節）
   */
  syncHash?: boolean
  /**
   * 搜尋定位（focusOn、focusOnExtent）時在代表點畫圈（預設要）。編輯頁關掉：選到之後用編輯的選取樣式，不再疊一個圈
   * （使用者 2026-11-01）；showOutline 不受影響
   */
  marker?: boolean
  /** 有進階檢視（view_r）：圖磚另外取機敏的併進來（0118；layers.ts 的 setSensitiveTiles）。登入狀態變了就切換 */
  sensitive?: boolean
}>(), { syncHash: true, marker: true, sensitive: false })

const emit = defineEmits<{
  /** pixel：點的位置（地圖容器內的 px；重疊清單浮在旁邊） */
  pick: [features: PickedFeature[], pixel: [number, number]]
  zoom: [zoom: number]
  /** 畫面移動後的網址 hash（#map=縮放/緯度/經度）；頁面之間的連結帶著它，換頁後地圖停在同一處 */
  view: [hash: string]
  /** 點到篩選的小圓點（0092），而且那裡沒有點到同一筆的圖磚圖徵（還沒到出現級）：上層定位到那一筆 */
  matchPick: [id: number]
  /** 實際用的底圖（0133）：畫面在臺灣以外時自動換成 OpenStreetMap，和使用者選的不同 */
  basemapShown: [key: BasemapKey]
}>()

const target = ref<HTMLDivElement>()
let map: OlMap | undefined
let layers: TileLayers | undefined
let extraLayers: Record<string, VectorTileLayer> = {}
let basemapLayer: TileLayer | undefined
let shownBasemap: BasemapKey = 'emap_gray'
let resizeObserver: ResizeObserver | undefined

// 搜尋定位的標記與選到的圖徵外框（0066）：自己一個圖層、在最上面、不參與標註避讓（不會擠掉地標名稱，也不會被擠掉）。
// 樣式是後台的系統樣式 sys.select、sys.select_group（map/outline.ts）：點畫圈，線、面畫外框
const markerSource = new VectorSource()
const markerLayer = new VectorLayer({ source: markerSource, zIndex: 100, style: createOutlineStyle(props.mapStyle) })
// 篩選結果這一頁的位置（0091，決策紀錄第 37 條）：編號的圈，選到的那一筆放大；在外框之下
const filterSource = new VectorSource()
const filterStyle = (f: FeatureLike) => {
  const active = !!f.get('active')
  return new Style({
    image: new CircleStyle({ radius: active ? 11 : 8, fill: new Fill({ color: active ? '#d9480f' : 'rgba(217, 72, 15, 0.75)' }),
      stroke: new Stroke({ color: '#ffffff', width: 2 }) }),
    text: new Text({ text: String(f.get('n')), font: '600 11px sans-serif', fill: new Fill({ color: '#ffffff' }) }),
    zIndex: active ? 2 : 1,
  })
}
const filterLayer = new VectorLayer({ source: filterSource, zIndex: 99, style: filterStyle })
// 篩選第二期「地圖只顯示符合的」（0092，決策紀錄第 37 條）：不符合的淡化（圖磚的樣式函式依 match 判斷），符合的在代表點畫小圓點。
// 小圓點在地標點圖層底下（zIndex 建立圖層後才知道）：到了出現級，地標圖示蓋住它
let match: MapMatch | null = null
const dimTest = (f: FeatureLike) => isDimmed(match, f)
const matchSource = new VectorSource()
const matchLayer = new VectorLayer({ source: matchSource, style: MATCH_DOT_STYLE })

onMounted(() => {
  const initial = props.syncHash === false ? null : parseViewHash(window.location.hash)
  const home = props.mapStyle?.home ?? DEFAULT_HOME
  layers = createTileLayers(props.mapStyle, dimTest)
  extraLayers = createExtraLayers(props.mapStyle, dimTest)
  matchLayer.setZIndex((layers.landmark_point.getZIndex() ?? 29) - 0.05)
  if (props.sensitive) setSensitiveTiles([...Object.values(layers), ...Object.values(extraLayers)], true)
  // crossOrigin 在建立地圖前就決定（父元件先探測），之後不再更動：canvas 一旦被污染就無法恢復
  const center = initial?.center ?? props.center ?? home.center
  const startZoom = Math.max(initial?.zoom ?? props.zoom ?? home.zoom, props.minInitialZoom ?? 0)
  if (props.basemap) {
    shownBasemap = effectiveBasemap(props.basemap.key, center, startZoom)
    basemapLayer = createBasemapLayer(basemapCors(shownBasemap), shownBasemap)
    emit('basemapShown', shownBasemap)
  }
  map = new OlMap({
    target: target.value!,
    layers: [...(basemapLayer ? [basemapLayer] : []), ...Object.values(layers), ...Object.values(extraLayers), matchLayer, filterLayer, markerLayer],
    // 右下角：底圖與自家圖層的來源（自家圖層依資料算、只列顯示中的，0128）；左下角：比例尺（fGIS 標示與原始碼連結 2026-12-01 移到標題列，SiteLinks.vue）
    controls: defaultControls({ attribution: true, attributionOptions: { collapsible: false } }).extend([new ScaleLine()]),
    view: new View({
      // 網址帶著畫面（#map=…，從另一頁過來或重新整理）就用它；否則用系統參數的起始位置（0129，後台「系統參數」；預設臺灣全島）
      center: fromLonLat(center),
      // 超過 maxZoom 的初始縮放由 OpenLayers 夾回（2026-10-11 實測：zoom 23、maxZoom 20 → 20）：編輯頁 z23 的網址帶回瀏覽頁時停在 z20
      zoom: startZoom,
      maxZoom: props.maxZoom ?? 20,
      // 只有一個世界（0133）：不限制時往東西一直拖會到另一份世界，那裡點到、畫出來的經度超過 180。跨 180 度經線的範圍不支援
      extent: getProjection('EPSG:3857')!.getExtent(),
    }),
  })
  // 畫面停下來就更新網址（不加歷史紀錄）：換頁、重新整理後回到同一處
  map.on('moveend', () => {
    const v = map!.getView()
    const c = v.getCenter()
    if (!c) return
    const hash = formatViewHash({ center: toLonLat(c) as [number, number], zoom: v.getZoom() ?? 0 })
    if (props.syncHash !== false) window.history.replaceState(window.history.state, '', window.location.pathname + window.location.search + hash)
    emit('view', hash)
    updateBasemap()
  })
  applyVisibility()
  // 資料來源（0128；決策紀錄第 47 條）：讀到才設，讀不到時地圖照常
  void loadAttribution().then((a) => {
    if (!a || !map) return
    applyAttribution([...Object.values(layers ?? {}), ...Object.values(extraLayers)], a)
  })
  // 開發模式：讓瀏覽器主控台與自動化測試可以檢查地圖（正式打包不含）
  if (import.meta.env.DEV) (window as unknown as { __fgisMap?: OlMap }).__fgisMap = map

  map.getView().on('change:resolution', () => emit('zoom', map!.getView().getZoom() ?? 0))
  emit('zoom', map.getView().getZoom() ?? 0)

  map.on('singleclick', (evt) => {
    let picked: PickedFeature[] = []
    // 手指點的容許範圍比滑鼠大（使用者 2026-11-25：手機很難點中地標）
    const tol = hitToleranceFor((evt.originalEvent as PointerEvent | undefined)?.pointerType)
    const click: [number, number] = [evt.pixel[0], evt.pixel[1]]
    map!.forEachFeatureAtPixel(
      evt.pixel,
      (feature, layer) => {
        const key = layer?.get('key') as QueryLayer | undefined
        if (!key) return
        const p = feature.getProperties()
        delete p.geometry
        // 地標面圖磚沒有 feature id（主鍵是 id＋geom_id），id 在屬性裡
        const fid = feature.getId() ?? p.id
        const t = feature.getGeometry()?.getType() ?? ''
        const geom = t.endsWith('Point') ? 'point' : t.endsWith('LineString') ? 'line' : 'area'
        const g = feature.getGeometry() as { getFlatCoordinates?: () => number[]; getStride?: () => number } | undefined
        const dist = geom === 'point' && g?.getFlatCoordinates
          ? pointDistance(g.getFlatCoordinates(), g.getStride?.() ?? 2, click, (c) => map!.getPixelFromCoordinate(c)) : null
        picked.push({ layer: key, id: fid == null ? null : Number(fid), props: p, title: String(layer?.get('title') ?? key), zIndex: layer?.getZIndex() ?? 0, geom, dist })
      },
      { hitTolerance: tol },
    )
    picked = nearestFirst(picked)
    // 點到小圓點、那裡卻沒有點到同一筆的圖徵（還沒到出現級）：交給上層定位那一筆
    const dot = map!.forEachFeatureAtPixel(evt.pixel, (f) => Number(f.get('fid')), { hitTolerance: tol, layerFilter: (l) => l === matchLayer })
    if (dot !== undefined && !picked.some((p) => Number(p.props.id ?? p.id) === dot)) {
      emit('matchPick', dot)
      return
    }
    emit('pick', picked, [evt.pixel[0], evt.pixel[1]])
  })

  // 容器尺寸改變（側欄開合、視窗縮放）後要通知 OpenLayers 重算
  resizeObserver = new ResizeObserver(() => map?.updateSize())
  resizeObserver.observe(target.value!)
})

function basemapCors(key: BasemapKey | undefined): 'anonymous' | undefined {
  if (!props.basemap) return undefined
  const k = key ?? 'emap_gray'
  return props.basemap.crossOrigins && k in props.basemap.crossOrigins ? props.basemap.crossOrigins[k] : props.basemap.crossOrigin
}

function applyVisibility() {
  if (!layers) return
  for (const key of Object.keys(layers) as LayerKey[]) {
    layers[key].setVisible(props.visible[key])
    layers[key].setOpacity(props.opacity?.[key] ?? 1)
  }
  for (const [code, l] of Object.entries(extraLayers)) l.setVisible(props.extraVisible?.[code] ?? false)
  if (basemapLayer && props.basemap) {
    basemapLayer.setVisible(props.basemap.visible)
    // 自動換成 OSM 時最多用 OSM 的預設（正射影像設 100% 不透明，換成 OSM 會蓋過圖徵）
    const o = props.basemap.opacity ?? basemapDef(props.basemap.key).opacity
    basemapLayer.setOpacity(shownBasemap === (props.basemap.key ?? 'emap_gray') ? o : Math.min(o, basemapDef(shownBasemap).opacity))
  }
}
watch(() => ({ ...props.visible, ...Object.fromEntries(Object.entries(props.opacity ?? {}).map(([k, v]) => [`o_${k}`, v])),
  ...Object.fromEntries(Object.entries(props.extraVisible ?? {}).map(([k, v]) => [`x_${k}`, v])),
  basemap: props.basemap && props.basemap.visible, bo: props.basemap && props.basemap.opacity, bk: props.basemap && props.basemap.key }), applyVisibility)
// 機敏圖磚（0118）：登入、登出、權限變了就切換（已建好的圖層才有；建立時在 onMounted 依當時的值）
watch(() => props.sensitive, (on) => {
  if (layers) setSensitiveTiles([...Object.values(layers), ...Object.values(extraLayers)], on)
})
// 換底圖：換圖磚來源（crossOrigin 照那一台主機的探測結果，探測在建立地圖前做完）
// 換了選擇、或地圖停下來時看實際要用哪一種（臺灣以外自動用 OSM，effectiveBasemap）
function updateBasemap() {
  if (!basemapLayer || !props.basemap || !map) return
  const v = map.getView()
  const c = v.getCenter()
  const k = effectiveBasemap(props.basemap.key, c && toLonLat(c), v.getZoom() ?? 0)
  if (k !== shownBasemap) {
    shownBasemap = k
    basemapLayer.setSource(createBasemapSource(k, basemapCors(k)))
    emit('basemapShown', k)
  }
  applyVisibility()
}
watch(() => (props.basemap ? props.basemap.key : undefined), updateBasemap)

onBeforeUnmount(() => {
  resizeObserver?.disconnect()
  map?.setTarget(undefined)
  map = undefined
})

/** 移到某個位置（經緯度）並標記；搜尋定位用 */
function focusOn(lon: number, lat: number, zoom: number) {
  const center = fromLonLat([lon, lat])
  markerSource.clear()
  if (props.marker) markerSource.addFeature(new Feature(new Point(center)))
  map?.getView().animate({ center, zoom, duration: 500 })
}

/**
 * 縮放到外接範圍（經緯度 [西, 南, 東, 北]；搜尋到的道路、河川，0041）：四周留邊、最多 maxZoom。
 * 縮放後會低於 minZoom（出現級，圖徵還沒畫出來）時——很長的路、河——改以代表點為中心、縮到 minZoom。
 */
function focusOnExtent(bbox: [number, number, number, number], lon: number, lat: number, minZoom: number, maxZoom = 18) {
  const view = map?.getView()
  const size = map?.getSize()
  if (!map || !view || !size) return
  const [w, s, e, n] = bbox
  const extent = [...fromLonLat([w, s]), ...fromLonLat([e, n])]
  const pad = 60
  markerSource.clear()
  if (props.marker) markerSource.addFeature(new Feature(new Point(fromLonLat([lon, lat]))))
  const res = view.getResolutionForExtent(extent, [Math.max(size[0] - 2 * pad, 1), Math.max(size[1] - 2 * pad, 1)])
  const z = view.getZoomForResolution(res) ?? minZoom
  if (z < minZoom) view.animate({ center: fromLonLat([lon, lat]), zoom: minZoom, duration: 500 })
  else view.fit(extent, { padding: [pad, pad, pad, pad], maxZoom, duration: 500 })
}

defineExpose({
  /** 測試與除錯用：目前縮放等級 */
  getZoom: () => map?.getView().getZoom(),
  /** 地圖中心（經緯度）；搜尋時讓畫面附近的結果排前面 */
  getCenterLonLat: (): [number, number] | undefined => {
    const c = map?.getView().getCenter()
    return c ? (toLonLat(c) as [number, number]) : undefined
  },
  focusOn,
  focusOnExtent,
  clearMarker: () => markerSource.clear(),
  /** 目前地圖範圍（經緯度 [西, 南, 東, 北]）；篩選時範圍內的排前面（0091） */
  getViewBox: (): [number, number, number, number] | undefined => {
    const size = map?.getSize()
    if (!map || !size) return undefined
    return clampBbox(transformExtent(map.getView().calculateExtent(size), 'EPSG:3857', 'EPSG:4326') as [number, number, number, number])
  },
  /** 篩選結果這一頁的位置（編號從 1 起）；active＝選到的那一筆；空陣列＝清掉 */
  showFilterPoints: (pts: { lon: number; lat: number; n: number; active?: boolean }[]) => {
    filterSource.clear()
    filterSource.addFeatures(pts.map((p) => new Feature({ geometry: new Point(fromLonLat([p.lon, p.lat])), n: p.n, active: !!p.active })))
  },
  /**
   * 地圖只顯示符合的（0092）：不符合的淡化、符合的畫小圓點；null＝恢復原狀。
   * 圖磚圖層重畫（樣式函式依 match 判斷）；編輯頁自己的圖層另外處理（useMapFilter 的 dim）
   */
  setFilterMatch: (m: MapMatch | null) => {
    match = m
    if (layers) for (const l of Object.values(layers)) l.changed()
    for (const l of Object.values(extraLayers)) l.changed()
    matchSource.clear()
    if (m) matchSource.addFeatures(m.points.map((p) => new Feature({ geometry: new Point(fromLonLat([p.lon, p.lat])), fid: p.id })))
  },
  /** 畫選到的圖徵的形狀外框（0066；取代代表點上的圈）；null＝清掉 */
  showOutline: (o: Outline | null) => {
    markerSource.clear()
    if (o) markerSource.addFeatures(outlineFeatures(o))
  },
  /** 編輯頁要在地圖上加自己的圖層與互動（OpenLayers 物件，不放進 Vue 的響應式） */
  getMap: () => map,
  /** 資料改了之後重新取圖磚（後端清掉 Martin 快取之後呼叫） */
  refreshTiles: () => {
    if (layers) for (const l of Object.values(layers)) l.getSource()?.refresh()
    // 新圖層共用一個來源，refresh 一次就夠（重複呼叫也只是重抓）
    Object.values(extraLayers)[0]?.getSource()?.refresh()
  },
})
</script>

<template>
  <div ref="target" class="h-full w-full bg-[#f4f1ec]" data-testid="map"></div>
</template>
