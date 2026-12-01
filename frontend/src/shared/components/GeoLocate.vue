<script setup lang="ts">
// 瀏覽頁的 GPS 定位按鈕（開發期程第 10 項；使用者 2026-11-23）：地圖左上縮放按鈕下面。
// 定位按鈕：開始／停止；開始後下面多一個跟隨切換（預設持續跟隨）。拖曳地圖時自動關掉跟隨（不然一拖就被拉回來），再按跟隨移回目前位置。
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { Footprints, Locate, LocateFixed } from '@lucide/vue'
import type OlMap from 'ol/Map'
import { createGeoTracker, listenCompass, requestCompassPermission, type GeoFix, type GeoState } from '@/shared/map/geolocate'
import { t } from '@/shared/i18n'

const props = defineProps<{ getMap: () => OlMap | null | undefined }>()

const state = ref<GeoState>('off')
const follow = ref(true)
const error = ref('')
const fix = ref<GeoFix | null>(null)
let tracker: ReturnType<typeof createGeoTracker> | null = null
let dragKey: (() => void) | null = null

function ensure(): ReturnType<typeof createGeoTracker> | null {
  if (tracker) return tracker
  const map = props.getMap()
  if (!map) return null
  tracker = createGeoTracker(map, {
    onState: (s) => (state.value = s),
    onFix: (f) => (fix.value = f),
    onError: (m) => (error.value = m),
  })
  // 使用者拖曳地圖：關掉跟隨
  const h = () => {
    if (state.value !== 'off' && follow.value) follow.value = false
  }
  map.on('pointerdrag', h)
  dragKey = () => map.un('pointerdrag', h)
  return tracker
}

let stopCompass: (() => void) | null = null
function toggle() {
  error.value = ''
  const tr = ensure()
  if (!tr) return
  if (state.value === 'off') {
    // 方位扇形的羅盤：iPhone 要在按下按鈕的當下（同步）問「動作與方向」的權限。
    // 不管結果都先開始聽：沒授權就收不到事件（只用 GPS 的行進方向），不會出錯；
    // 新版 Chromium 也有 requestPermission，沒有真的使用者手勢時回 denied（2026-11-24 實測），等結果才聽會白白關掉羅盤
    void requestCompassPermission()
    stopCompass ??= listenCompass((deg) => tracker?.setCompass(deg))
    follow.value = true
    tr.setFollow(true)
    tr.start()
  } else {
    stopCompass?.()
    stopCompass = null
    tr.stop()
    fix.value = null
  }
}

watch(follow, (on) => tracker?.setFollow(on))
// 定位停了（按停止，或沒權限、拿不到位置而自己停）：羅盤也不聽
watch(state, (s) => {
  if (s === 'off') {
    stopCompass?.()
    stopCompass = null
  }
})

onBeforeUnmount(() => {
  stopCompass?.()
  tracker?.stop()
  dragKey?.()
})

// 位置與大小跟著 OpenLayers 的縮放按鈕（.ol-zoom）：觸控裝置上它的按鈕比較大（手機實測 35px 見方），寫死位置會疊在一起。
// 量縮放按鈕在地圖裡的位置：放在它正下方 6px、左邊對齊、一樣大；地圖改尺寸時重量
const pos = ref({ top: 62, left: 9, size: 22 })
let ro: ResizeObserver | null = null
function place(): boolean {
  const el = props.getMap()?.getTargetElement()
  const zoom = el?.querySelector('.ol-zoom')
  const btn = zoom?.querySelector('button')
  if (!el || !zoom || !btn) return false
  const er = el.getBoundingClientRect()
  const zr = zoom.getBoundingClientRect()
  const br = btn.getBoundingClientRect()
  if (!br.width) return false
  pos.value = { top: Math.round(zr.bottom - er.top + 6), left: Math.round(br.left - er.left), size: Math.round(br.width) }
  return true
}
onMounted(() => {
  let tries = 0
  const tryPlace = () => {
    if (place()) {
      const el = props.getMap()?.getTargetElement()
      if (el && typeof ResizeObserver !== 'undefined') {
        ro = new ResizeObserver(() => place())
        ro.observe(el)
      }
    } else if (++tries < 40) setTimeout(tryPlace, 250)   // 地圖還沒建好（樣式讀進來之後才建）
  }
  tryPlace()
})
onBeforeUnmount(() => ro?.disconnect())

const accuracyText = () => (fix.value ? t('browse.geo.accuracy', { m: Math.round(fix.value.accuracy) }) : '')
</script>

<template>
  <div class="pointer-events-none absolute z-10 flex flex-col items-start gap-1" :style="{ top: `${pos.top}px`, left: `${pos.left}px`, '--geo-size': `${pos.size}px` }"
       data-testid="geo-locate">
    <button type="button" class="geo-btn pointer-events-auto" :class="state !== 'off' ? 'geo-on' : ''"
            :aria-pressed="state !== 'off'" :aria-label="state === 'off' ? t('browse.geo.locate') : t('browse.geo.stop')"
            :title="state === 'off' ? t('browse.geo.locate') : state === 'waiting' ? t('browse.geo.waiting') : `${t('browse.geo.stop')}${t('common.paren', { text: accuracyText() })}`"
            data-testid="geo-toggle" @click="toggle">
      <LocateFixed v-if="state === 'on'" :size="16" aria-hidden="true" />
      <Locate v-else :size="16" aria-hidden="true" :class="state === 'waiting' ? 'animate-pulse' : ''" />
    </button>
    <button v-if="state !== 'off'" type="button" class="geo-btn pointer-events-auto" :class="follow ? 'geo-on' : ''"
            :aria-pressed="follow" :aria-label="follow ? t('browse.geo.following') : t('browse.geo.notFollowing')"
            :title="follow ? t('browse.geo.following') : t('browse.geo.notFollowing')" data-testid="geo-follow" @click="follow = !follow">
      <!-- 跟隨：腳印（使用者 2026-11-25：原本的導航箭頭太像指北針）；開關看按鈕的底色 -->
      <Footprints :size="15" aria-hidden="true" />
    </button>
    <p v-if="error" class="pointer-events-auto mt-1 max-w-60 rounded border border-error/40 bg-base-100 px-2 py-1 text-xs text-error shadow" role="alert" data-testid="geo-error">
      {{ error }}
      <button type="button" class="ms-1 underline" @click="error = ''">{{ t('common.close') }}</button>
    </p>
  </div>
</template>

<style scoped>
/* 樣子跟縮放按鈕一樣大小；明亮主題用 base-100 底（CLAUDE.md 第七節：浮動在地圖上的按鈕不用 btn 預設值） */
.geo-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: var(--geo-size, 22px);
  height: var(--geo-size, 22px);
  border-radius: 2px;
  border: 1px solid color-mix(in oklab, var(--color-base-content) 30%, transparent);
  background: var(--color-base-100);
  color: var(--color-base-content);
}
/* 只在有滑鼠的裝置加移入的底色：手機點過按鈕後 :hover 會一直黏著，原本寫在 .geo-on 前面、權重又比較高，
   開著的按鈕底色被蓋成淺色、圖示是白的，整顆看起來變白色（使用者 2026-11-25 回報） */
@media (hover: hover) {
  .geo-btn:hover {
    background: color-mix(in oklab, var(--color-base-content) 10%, var(--color-base-100));
  }
}
.geo-on,
.geo-on:hover {
  background: var(--color-primary);
  background: oklch(from var(--color-primary) min(l, 0.5) c h);
  color: var(--color-primary-content);
  border-color: transparent;
}
</style>
