<script setup lang="ts">
// 樣式預覽：用地圖同一支樣式函式（shared/map/featureStyle.ts 的 createStyleFunction）畫在小畫布上，
// 預覽看到的就是地圖上會畫出來的樣子（點：一般與精選各一個，含名稱；面：一個方塊；線：一條折線，看得到線型與流向箭頭）。
import { t } from '@/shared/i18n'
import { onMounted, ref, watch } from 'vue'
import { toContext } from 'ol/render'
import Feature from 'ol/Feature'
import Point from 'ol/geom/Point'
import Polygon from 'ol/geom/Polygon'
import LineString from 'ol/geom/LineString'
import type { Style } from 'ol/style'
import ImageState from 'ol/ImageState'
import { createStyleFunction } from '@/shared/map/featureStyle'
import type { MapStyleEntry } from '@/shared/map/mapStyle'

/** icons：上傳的圖示（0048；點樣式用 svg:<代碼> 時要有） */
const props = defineProps<{ styleKey: string; entry: MapStyleEntry; icons?: Record<string, string>; width?: number; height?: number }>()
const canvas = ref<HTMLCanvasElement>()
const W = props.width ?? 240
const H = props.height ?? 72

function draw() {
  const c = canvas.value
  if (!c) return
  const ratio = window.devicePixelRatio || 1
  c.width = W * ratio
  c.height = H * ratio
  const ctx = c.getContext('2d')
  if (!ctx) return
  ctx.clearRect(0, 0, c.width, c.height)
  const vc = toContext(ctx, { size: [W, H], pixelRatio: ratio })
  // 每次重建：樣式函式內部有快取，改了樣式要用新的
  const fn = createStyleFunction({ styles: { [props.styleKey]: props.entry }, icons: props.icons ?? {} })
  const feats: Feature[] = []
  if (props.entry.kind === 'symbol') {
    feats.push(new Feature({ geometry: new Point([W * 0.25, H * 0.7]), style_key: props.styleKey, label: t('admin.styles.sampleLandmark'), is_featured: false }))
    feats.push(new Feature({ geometry: new Point([W * 0.72, H * 0.7]), style_key: props.styleKey, label: t('query.field.isFeatured'), is_featured: true }))
  } else if (props.entry.kind === 'line') {
    feats.push(new Feature({
      geometry: new LineString([[12, H * 0.7], [W * 0.4, H * 0.3], [W * 0.65, H * 0.65], [W - 12, H * 0.3]]),
      style_key: props.styleKey, label: t('admin.styles.sampleLine'), is_featured: false,
    }))
  } else {
    feats.push(new Feature({
      geometry: new Polygon([[[12, 10], [W - 12, 10], [W - 12, H - 10], [12, H - 10], [12, 10]]]),
      style_key: props.styleKey, label: t('admin.styles.sampleExtent'), is_featured: false,
    }))
  }
  let pending = false
  for (const f of feats) {
    for (const s of fn(f) as Style[]) {
      // 上傳的圖示（0048）是圖片：地圖會自己載入，這個小畫布不會；還沒載好就叫它載入，載好再畫一次
      const img = s.getImage() as unknown as { getImageState?(): number; load?(): void; listenImageChange?(fn: () => void): void } | null
      if (img?.getImageState && img.getImageState() !== ImageState.LOADED) {
        pending = true
        if (img.getImageState() === ImageState.IDLE) {
          img.listenImageChange?.(redraw)
          img.load?.()
        }
      }
      vc.setStyle(s)
      vc.drawGeometry(f.getGeometry()!)
    }
  }
  if (!pending) tries = 0
}
// 圖片載入的通知可能早於畫布準備好；最多再畫幾次
let tries = 0
function redraw() {
  if (tries++ < 5) setTimeout(draw, 50)
}

onMounted(draw)
watch(() => [props.styleKey, JSON.stringify(props.entry), JSON.stringify(props.icons ?? {})], draw)

</script>

<template>
  <canvas ref="canvas" :style="{ width: `${W}px`, height: `${H}px` }" class="rounded border border-base-content/15 bg-[#f4f1ec]" data-testid="style-preview" />
</template>
