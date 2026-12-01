<script setup lang="ts">
// 對位模式左邊的來源影像窗格（設計稿 3 號畫板；決策紀錄第 35 條「前端組成」：OpenLayers 以像素投影顯示原圖、點來源控制點）。
// 像素坐標照 GDAL（左上角為 0、y 向下）；OpenLayers 的坐標是像素平面 (欄, −列)。
import { t } from '@/shared/i18n'
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'
import OlMap from 'ol/Map'
import View from 'ol/View'
import ImageLayer from 'ol/layer/Image'
import ImageStatic from 'ol/source/ImageStatic'
import VectorLayer from 'ol/layer/Vector'
import VectorSource from 'ol/source/Vector'
import Feature from 'ol/Feature'
import Point from 'ol/geom/Point'
import { defaults as defaultControls } from 'ol/control/defaults'
import { pixelProjection } from './georefLayer'
import { markStyle } from './georefMark'
import { createMarkDrag, GCP_NO } from './georefDrag'
import { createPaneControls } from './georefPaneControls'
import type { GeorefSession } from './georefSession'

const props = defineProps<{ session: GeorefSession }>()
const el = ref<HTMLDivElement>()
const s = props.session
// 影像專用（向量檔的來源窗格是 GeorefVectorSource.vue）
const img = s.image!
let map: OlMap | undefined
let imageLayer: ImageLayer<ImageStatic> | undefined
const marks = new VectorSource()
const proj = pixelProjection(`georef-src:${img.id}`, img.width, img.height)
const extent = [0, -img.height, img.width, 0]
/** 最多放大到 1 個影像像素＝8 個螢幕像素：來源點存到 0.1 像素，四捨五入最多差 0.05 像素＝0.4 個螢幕像素，十字中心和點的位置差不到 1 個螢幕像素 */
const SRC_MIN_RES = 1 / 8

function redraw() {
  marks.clear()
  for (const p of s.points.value) {
    const f = new Feature(new Point([p.col, -p.row]))
    f.set(GCP_NO, p.no)
    f.setStyle(markStyle(p.no, p.enabled ? 'on' : 'off', p.no === s.selected.value))
    marks.addFeature(f)
  }
  const q = s.pending.value
  if (q) {
    const f = new Feature(new Point([q.col, -q.row]))
    f.setStyle(markStyle(q.no, 'pending'))
    marks.addFeature(f)
  }
}

function setImage(url: string | null) {
  if (!map) return
  if (imageLayer) { map.removeLayer(imageLayer); imageLayer.dispose(); imageLayer = undefined }
  if (!url) return
  imageLayer = new ImageLayer({ source: new ImageStatic({ url, imageExtent: extent, projection: proj, interpolate: true }) })
  map.getLayers().insertAt(0, imageLayer)
}

onMounted(() => {
  map = new OlMap({
    target: el.value,
    controls: defaultControls({ attribution: false, rotate: false }),
    layers: [new VectorLayer({ source: marks, zIndex: 10 })],
    view: new View({ projection: proj, extent: [-img.width, -img.height * 2, img.width * 2, img.height], constrainOnlyCenter: true, minResolution: SRC_MIN_RES }),
  })
  map.getView().fit(extent, { padding: [24, 24, 24, 24] })
  // 放大縮小下面的兩顆：縮放到整張、順時針旋轉 90°（使用者 2026-11-22；改窗格大小不自動縮放）
  map.addControl(createPaneControls((m) => m.getView().fit(extent, { padding: [24, 24, 24, 24], duration: 200 })))
  // 拖曳已經放好的來源點（2026-11-22）：放開時寫回；拖到影像外面就照表重畫回原位
  map.addInteraction(createMarkDrag({
    source: marks,
    end: (no, [x, y]) => { if (!s.moveSource(no, x, -y)) redraw() },
    rest: () => (s.picking.value ? 'crosshair' : ''),
  }))
  setImage(s.url.value)
  map.on('singleclick', (e) => {
    if (!s.picking.value) return
    const [x, y] = e.coordinate
    const col = x
    const row = -y
    if (col < 0 || row < 0 || col > img.width || row > img.height) {
      s.message.value = { text: t('edit.georef.outsideImageClickPositionImage'), error: true }
      return
    }
    s.addSource(Math.round(col * 10) / 10, Math.round(row * 10) / 10)
  })
  redraw()
})
watch(s.url, setImage)
// 控制點表選了某一列：這裡只亮顯，不移動（使用者 2026-11-19）
watch([s.points, s.pending, s.selected], redraw, { deep: true })
watch(s.picking, (on) => { if (el.value) el.value.style.cursor = on ? 'crosshair' : '' }, { immediate: true })
onBeforeUnmount(() => { map?.setTarget(undefined); map?.dispose() })

</script>

<template>
  <!-- 寬度由編輯頁照分隔條的比例給（style 的 flex，使用者 2026-11-22）；右邊的分隔條取代原本的粗框線 -->
  <section class="flex min-w-0 flex-1 flex-col" :aria-label="t('edit.georef.sourceImage')" data-testid="georef-source">
    <div class="flex items-center gap-2 border-b border-base-content/15 bg-base-200/60 px-2.5 py-1.5 text-sm">
      <strong>{{ t('edit.georef.sourceImage') }}</strong>
      <span class="min-w-0 truncate text-base-content/70">{{ img.title }}．{{ img.width }} × {{ img.height }} px</span>
    </div>
    <div class="relative min-h-0 flex-1 bg-[#d9dbe0]">
      <div ref="el" class="absolute inset-0" data-testid="georef-source-map" />
      <p v-if="!s.url.value" class="absolute top-2 left-12 rounded border border-base-content/20 bg-base-100 px-2 py-1 text-sm shadow" role="status">{{ t('edit.georef.decodingImage') }}</p>
    </div>
  </section>
</template>
