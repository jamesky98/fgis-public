<script setup lang="ts">
// 地圖轉回正北／跟隨使用者面向轉動的切換（瀏覽頁；使用者 2026-11-25「在右側圖層按鈕上方增加一個按鈕，
// 功能是將地圖轉回正北／地圖跟隨使用者面相轉動的切換開關」）。
// 開著：用手機的羅盤（裝置方向，同 GPS 的方位扇形）把地圖轉成「面向的方向朝上」；關掉：地圖轉回正北。
// 拿不到羅盤（桌機、沒授權「動作與方向」）時 3 秒後說明並關掉。手勢轉過地圖（兩指旋轉）時按鈕上的指北針跟著轉，按一下也是轉回正北。
import { onBeforeUnmount, onMounted, ref } from 'vue'
import { Compass } from '@lucide/vue'
import type OlMap from 'ol/Map'
import { listenCompass, requestCompassPermission, smoothAngle } from '@/shared/map/geolocate'
import { t } from '@/shared/i18n'

const props = defineProps<{ getMap: () => OlMap | null | undefined }>()

const headingUp = ref(false)
const error = ref('')
/** 地圖目前轉了幾度（順時針為正，按鈕上的指北針跟著轉） */
const rotationDeg = ref(0)
let stop: (() => void) | null = null
let smoothed: number | null = null
let waitTimer: ReturnType<typeof setTimeout> | null = null
let gotOne = false

/** 收不到羅盤多久就放棄（毫秒） */
const NO_COMPASS_MS = 3000

function apply(deg: number) {
  const view = props.getMap()?.getView()
  if (!view) return
  smoothed = smoothAngle(smoothed, deg)
  // 面向的方向朝上：地圖逆時針轉面向的角度
  view.setRotation((-smoothed * Math.PI) / 180)
}

function turnOff(resetNorth = true) {
  headingUp.value = false
  stop?.()
  stop = null
  smoothed = null
  if (waitTimer) clearTimeout(waitTimer)
  waitTimer = null
  if (resetNorth) props.getMap()?.getView().animate({ rotation: 0, duration: 300 })
}

function toggle() {
  error.value = ''
  if (headingUp.value) return turnOff()
  // 地圖被手勢轉過（不是跟隨面向）：先轉回正北，不直接進入跟隨
  if (Math.abs(rotationDeg.value) > 0.5) return void props.getMap()?.getView().animate({ rotation: 0, duration: 300 })
  // iPhone 要在按下按鈕的當下（同步）問「動作與方向」的權限；結果不等，收不到事件就是沒授權（同 GeoLocate）
  void requestCompassPermission()
  headingUp.value = true
  gotOne = false
  stop = listenCompass((deg) => {
    gotOne = true
    if (headingUp.value) apply(deg)
  })
  waitTimer = setTimeout(() => {
    if (!gotOne && headingUp.value) {
      turnOff()
      error.value = t('browse.geo.noCompass')
    }
  }, NO_COMPASS_MS)
}

let unRot: (() => void) | null = null
onMounted(() => {
  let tries = 0
  const hook = () => {
    const view = props.getMap()?.getView()
    if (!view) {
      if (++tries < 40) setTimeout(hook, 250)   // 地圖還沒建好（樣式讀進來之後才建）
      return
    }
    const h = () => (rotationDeg.value = (view.getRotation() * 180) / Math.PI)
    view.on('change:rotation', h)
    unRot = () => view.un('change:rotation', h)
    h()
  }
  hook()
})
onBeforeUnmount(() => {
  turnOff(false)
  unRot?.()
})
</script>

<template>
  <div class="flex flex-col items-end gap-1" data-testid="map-rotate">
    <button type="button" class="rot-btn" :class="headingUp ? 'rot-on' : ''" :aria-pressed="headingUp"
            :aria-label="headingUp ? t('browse.geo.headingUpOn') : t('browse.geo.headingUpOff')"
            :title="headingUp ? t('browse.geo.headingUpOn') : Math.abs(rotationDeg) > 0.5 ? t('browse.geo.northUp') : t('browse.geo.headingUpOff')"
            data-testid="map-rotate-toggle" @click="toggle">
      <!-- 指北針跟著地圖轉（lucide 的 Compass 指針朝右上，先轉回朝上） -->
      <Compass :size="18" aria-hidden="true" :style="{ transform: `rotate(${rotationDeg - 45}deg)` }" />
    </button>
    <p v-if="error" class="max-w-60 rounded border border-error/40 bg-base-100 px-2 py-1 text-xs text-error shadow" role="alert" data-testid="map-rotate-error">
      {{ error }}
      <button type="button" class="ms-1 underline" @click="error = ''">{{ t('common.close') }}</button>
    </p>
  </div>
</template>

<style scoped>
/* 跟圖層按鈕一樣的浮動樣式（base-100 底；CLAUDE.md 第七節）。觸控裝置沒有真的滑鼠移入，:hover 會黏住：只在有滑鼠的裝置加 */
.rot-btn {
  display: inline-flex;
  width: 2.25rem;
  height: 2.25rem;
  align-items: center;
  justify-content: center;
  border-radius: 0.5rem;
  border: 1px solid color-mix(in oklab, var(--color-base-content) 20%, transparent);
  background: var(--color-base-100);
  color: var(--color-base-content);
  box-shadow: 0 1px 3px rgb(0 0 0 / 0.15);
}
@media (hover: hover) {
  .rot-btn:hover {
    background: color-mix(in oklab, var(--color-base-content) 10%, var(--color-base-100));
  }
}
.rot-btn.rot-on,
.rot-btn.rot-on:hover {
  background: var(--color-primary);
  background: oklch(from var(--color-primary) min(l, 0.5) c h);
  color: var(--color-primary-content);
  border-color: transparent;
}
</style>
