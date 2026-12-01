<script setup lang="ts">
// 對位模式左邊的來源向量窗格（開發期程第 4 項 3c2；決策紀錄第 35 條「向量檔對位的流程與介面」）：
// 以平面坐標（本地坐標或讀入時轉成的 3826）顯示整個檔的圖層（沒有底圖），點來源控制點時吸附到頂點（比影像點選準）。
// 標記、拖曳同影像的來源窗格（GeorefSource.vue）；另外畫虛擬控制點（空心灰色）與三角網（勾「顯示三角網」時）。
// 來源點的坐標：col＝x、row＝y（y 向上，不是像素），存到 0.001。
import { t } from '@/shared/i18n'
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'
import OlMap from 'ol/Map'
import View from 'ol/View'
import Projection from 'ol/proj/Projection'
import VectorLayer from 'ol/layer/Vector'
import VectorSource from 'ol/source/Vector'
import Feature from 'ol/Feature'
import Point from 'ol/geom/Point'
import Snap from 'ol/interaction/Snap'
import { Circle, Fill, Stroke, Style } from 'ol/style'
import type { FeatureLike } from 'ol/Feature'
import type MapBrowserEvent from 'ol/MapBrowserEvent'
import { defaults as defaultControls } from 'ol/control/defaults'
import { markStyle } from './georefMark'
import { createMarkDrag, GCP_NO } from './georefDrag'
import { createPaneControls } from './georefPaneControls'
import { meshFeatures, meshStyle } from './georefMesh'
import { planeFeatures } from './georefVector'
import type { GeorefSession } from './georefSession'

const props = defineProps<{ session: GeorefSession }>()
const el = ref<HTMLDivElement>()
const s = props.session
const vec = s.vector!
const frame = s.frame!
const mm = (v: number) => Math.round(v * 1000) / 1000
let map: OlMap | undefined

// 資料：檔案的顏色（同主地圖上的臨時圖層）
const dataStyles = new Map<string, Style>()
function dataStyle(f: FeatureLike): Style {
  const c = (f.get('__color') as string | undefined) ?? '#c2255c'
  let st = dataStyles.get(c)
  if (!st) {
    st = new Style({
      stroke: new Stroke({ color: c, width: 1.5 }),
      fill: new Fill({ color: `${c}14` }),
      image: new Circle({ radius: 3.5, fill: new Fill({ color: c }), stroke: new Stroke({ color: '#ffffff', width: 1 }) }),
    })
    dataStyles.set(c, st)
  }
  return st
}
const data = new VectorSource({ features: planeFeatures(vec.layers) })
const marks = new VectorSource()
const mesh = new VectorSource()
const hint = new VectorSource()
const HINT = new Style({ image: new Circle({ radius: 7, stroke: new Stroke({ color: '#0b7285', width: 2.5 }) }) })

// 平面坐標的投影：範圍放大到外框的好幾倍，拖曳、縮小時不會卡在邊上
const w = frame[2] - frame[0]
const h = frame[3] - frame[1]
const proj = new Projection({ code: `georef-vec:${vec.id}`, units: 'm', extent: [frame[0] - 3 * w, frame[1] - 3 * h, frame[2] + 3 * w, frame[3] + 3 * h] })

function redraw() {
  marks.clear()
  for (const p of s.points.value) {
    const f = new Feature(new Point([p.col, p.row]))
    f.set(GCP_NO, p.no)
    f.setStyle(markStyle(p.no, p.enabled ? 'on' : 'off', p.no === s.selected.value))
    marks.addFeature(f)
  }
  const q = s.pending.value
  if (q) {
    const f = new Feature(new Point([q.col, q.row]))
    f.setStyle(markStyle(q.no, 'pending'))
    marks.addFeature(f)
  }
}
function redrawMesh() {
  mesh.clear()
  mesh.addFeatures(meshFeatures(s.analysis.value.mesh, 'src', (p) => p, s.showMesh.value))
}

// 吸附到頂點：Snap 掛上去但不啟用（只用它的索引），點擊、拖曳時直接呼叫 snapTo（同主地圖，App.vue 的 georefSnapOn）
let snap: Snap | undefined
function snapped(pixel: number[], c: number[]): { c: number[]; hit: boolean } {
  const r = map && snap ? snap.snapTo(pixel, c, map) : null
  return r?.vertex ? { c: r.vertex.slice(0, 2), hit: true } : { c, hit: false }
}
function showHint(c: number[] | null) {
  hint.clear()
  if (c) hint.addFeature(new Feature(new Point(c)))
}

onMounted(() => {
  map = new OlMap({
    target: el.value,
    controls: defaultControls({ attribution: false, rotate: false }),
    layers: [
      new VectorLayer({ source: data, style: dataStyle }),
      new VectorLayer({ source: mesh, style: meshStyle, zIndex: 5 }),
      new VectorLayer({ source: marks, zIndex: 10 }),
      new VectorLayer({ source: hint, style: HINT, zIndex: 11 }),
    ],
    view: new View({ projection: proj }),
  })
  map.getView().fit(frame, { padding: [24, 24, 24, 24] })
  // 放大縮小下面的兩顆：縮放到整個檔（資料外框往外 10%）、順時針旋轉 90°（使用者 2026-11-22）
  map.addControl(createPaneControls((m) => m.getView().fit(frame, { padding: [24, 24, 24, 24], duration: 200 })))
  snap = new Snap({ source: data, pixelTolerance: 12, edge: false })
  snap.setActive(false)
  map.addInteraction(snap)
  // 拖曳已經放好的來源點：拖曳中吸附，放開時寫回；拖到範圍外面就照表重畫回原位
  map.addInteraction(createMarkDrag({
    source: marks,
    moving: (c, pixel) => { const r = snapped(pixel, c); showHint(r.hit ? r.c : null); return r.c },
    end: (no, c, pixel) => {
      showHint(null)
      const [x, y] = snapped(pixel, c).c
      if (!s.moveSource(no, x, y)) redraw()
    },
    rest: () => (s.picking.value ? 'crosshair' : ''),
  }))
  map.on('pointermove', (e: MapBrowserEvent) => {
    if (e.dragging || !s.picking.value) return showHint(null)
    const r = snapped(e.pixel, e.coordinate)
    showHint(r.hit ? r.c : null)
  })
  map.on('singleclick', (e) => {
    if (!s.picking.value) return
    const [x, y] = snapped(e.pixel, e.coordinate).c
    showHint(null)
    if (!s.inSource(x, y)) {
      s.message.value = { text: t('edit.georef.outsideDataExtentClickNear'), error: true }
      return
    }
    s.addSource(mm(x), mm(y))
  })
  redraw()
  redrawMesh()
})
watch([s.points, s.pending, s.selected], redraw, { deep: true })
watch([s.analysis, s.showMesh], redrawMesh)
watch(s.picking, (on) => { if (el.value) el.value.style.cursor = on ? 'crosshair' : ''; if (!on) showHint(null) }, { immediate: true })
onBeforeUnmount(() => { map?.setTarget(undefined); map?.dispose() })
</script>

<template>
  <!-- 寬度由編輯頁照分隔條的比例給（同 GeorefSource.vue） -->
  <section class="flex min-w-0 flex-1 flex-col" :aria-label="t('edit.georef.sourceVectors')" data-testid="georef-source">
    <div class="flex items-center gap-2 border-b border-base-content/15 bg-base-200/60 px-2.5 py-1.5 text-sm">
      <strong>{{ t('edit.georef.sourceVectors') }}</strong>
      <span class="min-w-0 truncate text-base-content/70" :title="t('edit.georef.layersFeatures', { title: vec.title, n: vec.layers.length, count: vec.count, srsNote: vec.srsNote })">
        {{ t('edit.georef.layersFeatures2', { title: vec.title, n: vec.layers.length, US: vec.count.toLocaleString('en-US'), srsNote: vec.srsNote }) }}
      </span>
    </div>
    <div class="relative min-h-0 flex-1 bg-base-100">
      <div ref="el" class="absolute inset-0" data-testid="georef-source-map" />
    </div>
  </section>
</template>
