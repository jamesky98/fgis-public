<script setup lang="ts">
// 精選地標的地圖模式（決策紀錄第 19 條補充，方案 B）：地圖上看畫面內的精選，點了直接加入或修改。
// - 畫面內的精選畫成一層標記（數字＝精選後的出現級；只提前名稱級的標「名」），有問題的用警告色
// - 點標記 → 修改那一筆；點地圖上其他的地標（圖磚）→ 加入精選；點建物不理會
// - 地圖停下來 0.3 秒後才查（資料庫只回畫面內的，最多 500 筆，附畫面內的總數）
// OpenLayers 的物件放在一般變數（不放進 Vue 的響應式；CLAUDE.md 第七節）。
import { t } from '@/shared/i18n'
import { onBeforeUnmount, onMounted, reactive, ref, shallowRef, watch } from 'vue'
import VectorLayer from 'ol/layer/Vector'
import VectorSource from 'ol/source/Vector'
import Feature from 'ol/Feature'
import Point from 'ol/geom/Point'
import { fromLonLat, transformExtent } from 'ol/proj'
import { Circle as CircleStyle, Fill, Stroke, Style, Text } from 'ol/style'
import type OlMap from 'ol/Map'
import type { MapBrowserEvent } from 'ol'
import MapView from '@/shared/components/MapView.vue'
import { loadMapStyle, type MapStyleConfig } from '@/shared/map/mapStyle'
import { basemapDef, probeCrossOrigin, type BasemapKey } from '@/shared/map/basemap'
import { clampBbox } from '@/shared/map/filterMap'
import { layerVisibility, type LayerKey } from '@/shared/map/layers'
import { ISSUE_NAMES, type AdminApi, type Featured, type LandmarkBrief } from './api'

const props = defineProps<{
  api: AdminApi
  /** 父元件存檔、移除後加一：重查畫面內的精選、重新取圖磚 */
  refreshKey: number
  /** 要移到哪裡（清單裡按「在地圖上看」）；zoom 沒給時放大到 17（太擠的一群給那一群出問題的級數，0095） */
  focus?: { lon: number; lat: number; zoom?: number } | null
}>()
const emit = defineEmits<{ edit: [f: Featured]; add: [b: LandmarkBrief]; notice: [text: string, error: boolean] }>()

/** 點了可以設成重要地標的圖層（0056）：地標點（含重要建物的代表點）、建物、道路與水系的線（中心線、名稱、單線） */
const PICKABLE = new Set<unknown>([
  'landmark_point', 'building', 'transport_line', 'transport_label', 'transport_single', 'water_line', 'water_label', 'water_single',
] satisfies LayerKey[])

const mapStyle = shallowRef<MapStyleConfig | null>(null)
const basemap = reactive<{ crossOrigin: 'anonymous' | undefined; visible: boolean; crossOrigins: Partial<Record<BasemapKey, 'anonymous' | undefined>> }>({ crossOrigin: undefined, visible: true, crossOrigins: {} })
const visible = reactive<Record<LayerKey, boolean>>(layerVisibility({}))
const mapView = ref<InstanceType<typeof MapView>>()
const zoom = ref(0)
const shown = ref(0)
const total = ref(0)
const loading = ref(false)
const tooWide = ref(false)

// 顏色寫死（canvas 不能用 CSS 變數）：一般＝深藍，有問題＝橘
const COLOR = { ok: '#1d4ed8', issue: '#d97706' }
const overlaySource = new VectorSource()
const overlay = new VectorLayer({
  source: overlaySource,
  zIndex: 90,
  properties: { featuredOverlay: true },
  style: (f) => {
    const it = f.get('item') as Featured
    const color = it.issue ? COLOR.issue : COLOR.ok
    return new Style({
      image: new CircleStyle({ radius: 11, fill: new Fill({ color }), stroke: new Stroke({ color: '#ffffff', width: 2 }) }),
      text: new Text({
        text: it.minZoom !== null ? String(it.minZoom) : t('admin.featured.n'),
        fill: new Fill({ color: '#ffffff' }),
        font: 'bold 11px sans-serif',
      }),
    })
  },
})

let map: OlMap | undefined
let timer: ReturnType<typeof setTimeout> | undefined
let seq = 0

async function load() {
  if (!map) return
  const box = clampBbox(transformExtent(map.getView().calculateExtent(map.getSize()), 'EPSG:3857', 'EPSG:4326') as [number, number, number, number])
  // 畫面太大（一邊超過 2 度）不查，請使用者放大
  tooWide.value = box[2] - box[0] > 2 || box[3] - box[1] > 2
  if (tooWide.value || box[0] >= box[2] || box[1] >= box[3]) {
    overlaySource.clear()
    shown.value = 0
    total.value = 0
    return
  }
  const my = ++seq
  loading.value = true
  try {
    const r = await props.api.featuredInView(box)
    if (my !== seq) return
    overlaySource.clear()
    overlaySource.addFeatures(
      r.items.filter((it) => it.lon !== null && it.lat !== null).map((it) => {
        const f = new Feature(new Point(fromLonLat([it.lon!, it.lat!])))
        f.set('item', it)
        return f
      }),
    )
    shown.value = r.items.length
    total.value = r.total
  } catch (e) {
    emit('notice', t('admin.featured.couldNotLoadImportantLandmarks', { message: (e as Error).message }), true)
  } finally {
    if (my === seq) loading.value = false
  }
}

async function onClick(evt: MapBrowserEvent<PointerEvent>) {
  if (!map) return
  let item: Featured | null = null
  let landmarkId: number | null = null
  map.forEachFeatureAtPixel(
    evt.pixel,
    (f, layer) => {
      if (layer === overlay) {
        item = f.get('item') as Featured
        return true
      }
      // 0056：建物、道路、水系也可以設（面的圖層不算：水系只有面時沒有名稱，資料庫也會擋）
      if (landmarkId === null && PICKABLE.has(layer?.get('key'))) {
        const id = f.getId() ?? f.get('id')
        if (id != null) landmarkId = Number(id)
      }
      return false
    },
    { hitTolerance: 4 },
  )
  if (item) {
    emit('edit', item)
    return
  }
  if (landmarkId === null) return
  try {
    // 已精選的（例如超過 500 筆沒畫出標記）由父元件查出那一筆、改開修改表單
    emit('add', await props.api.landmarkBrief(landmarkId))
  } catch (e) {
    emit('notice', (e as Error).message, true)
  }
}

onMounted(async () => {
  try {
    // 臺灣以外自動用 OSM（MapView），是另一台主機，也探測一次
    const [style, cors, osm] = await Promise.all([loadMapStyle(), probeCrossOrigin(), probeCrossOrigin(basemapDef('osm').probeUrl)])
    basemap.crossOrigin = cors
    basemap.crossOrigins = { osm }
    mapStyle.value = style
  } catch (e) {
    emit('notice', t('browse.loadError', { message: (e as Error).message }), true)
  }
})

// MapView 建好之後才拿得到 OpenLayers 的地圖
watch(mapView, (mv) => {
  const m = mv?.getMap()
  if (!m || map === m) return
  map = m
  map.addLayer(overlay)
  map.on('moveend', () => {
    clearTimeout(timer)
    timer = setTimeout(() => void load(), 300)
  })
  map.on('singleclick', (e) => void onClick(e as MapBrowserEvent<PointerEvent>))
  if (props.focus) mv!.focusOn(props.focus.lon, props.focus.lat, props.focus.zoom ?? 17)
  void load()
})

watch(() => props.refreshKey, () => {
  void load()
  // 後端約 2 秒內清掉 Martin 的圖磚快取，之後重新取圖磚（地圖上的出現級才會變）
  setTimeout(() => mapView.value?.refreshTiles(), 3000)
})
watch(() => props.focus, (f) => {
  if (f) mapView.value?.focusOn(f.lon, f.lat, f.zoom ?? 17)
})

onBeforeUnmount(() => {
  clearTimeout(timer)
  map?.removeLayer(overlay)
})

defineExpose({ reload: load })
</script>

<template>
  <div class="flex min-h-0 flex-col gap-2" data-testid="featured-map">
    <!-- 占滿父元件給的高度，下面依序是圖例、編輯區塊；編輯區塊出現時地圖變矮（使用者 2026-11-18） -->
    <div class="min-h-60 flex-1 overflow-hidden rounded border border-base-content/20">
      <p v-if="!mapStyle" class="p-4 text-base-content/70">{{ t('admin.featured.loadingMap') }}</p>
      <MapView v-else ref="mapView" :map-style="mapStyle" :visible="visible" :basemap="basemap" :sync-hash="false" :zoom="13"
               @zoom="(z) => (zoom = z)" />
    </div>
    <p class="flex flex-wrap items-center gap-x-4 gap-y-1 text-sm">
      <span>{{ t('edit.zoom', { zoom: zoom.toFixed(1) }) }}</span>
      <span v-if="tooWide" class="text-warning" data-testid="featured-map-too-wide">{{ t('admin.featured.viewTooLargeZoomList') }}</span>
      <span v-else data-testid="featured-map-count">{{ t('admin.featured.importantLandmarksView', { total }) }}<template v-if="total > shown">{{ t('admin.featured.onlyEarliestAppearanceLevelsDrawn', { shown }) }}</template><template v-if="loading">{{ t('admin.featured.loading') }}</template></span>
      <span class="inline-flex items-center gap-1"><span class="inline-block size-3 rounded-full" :style="{ background: COLOR.ok }" />{{ t('admin.featured.importantLandmarkNumberAppearanceLevel') }}</span>
      <span class="inline-flex items-center gap-1"><span class="inline-block size-3 rounded-full" :style="{ background: COLOR.issue }" />{{ t('admin.featured.problemEtc', { split: ISSUE_NAMES.later.split(/[（(]/)[0].trim() }) }}</span>
      <span class="text-base-content/70">{{ t('admin.featured.clickMarkerEditClickAnother') }}</span>
    </p>
  </div>
</template>
