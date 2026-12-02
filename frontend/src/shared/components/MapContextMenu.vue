<script setup lang="ts">
// 地圖的右鍵選單與中鍵平移（瀏覽頁，使用者 2026-12-02）：
// 右鍵點的位置 → 第 1 項經緯度、第 2 項當地坐標系統的坐標，點一下複製。中鍵拖曳平移（middlePan.ts）。
// 選單 teleport 到 body（地圖容器有 overflow，浮動面板會被裁掉）。
import { onBeforeUnmount, onMounted, ref } from 'vue'
import type OlMap from 'ol/Map'
import { toLonLat } from 'ol/proj'
import { t } from '@/shared/i18n'
import { formatLonLat, localCoord } from '../map/localCoord'
import { addMiddlePan } from '../map/middlePan'

const props = defineProps<{ getMap: () => OlMap | undefined | null }>()

type Item = { key: string; label: string; text: string }
const menu = ref<{ x: number; y: number; items: Item[] } | null>(null)
const copied = ref('')
const menuEl = ref<HTMLElement>()

let cleanup: (() => void) | null = null
let el: HTMLElement | null = null

function onContextMenu(e: MouseEvent) {
  const map = props.getMap()
  if (!map) return
  e.preventDefault()
  const [lon, lat] = toLonLat(map.getEventCoordinate(e))
  const local = localCoord(lon, lat)
  copied.value = ''
  // 靠近右、下邊緣時往內收（選單約 260×90）
  const x = Math.min(e.clientX, window.innerWidth - 270)
  const y = Math.min(e.clientY, window.innerHeight - 100)
  menu.value = {
    x, y,
    items: [
      { key: 'lonlat', label: t('mapMenu.latLon'), text: formatLonLat(lon, lat) },
      { key: 'local', label: local.name, text: local.text },
    ],
  }
}

async function copy(it: Item) {
  try {
    await navigator.clipboard.writeText(it.text)
    copied.value = it.key
    setTimeout(close, 700)
  } catch {
    copied.value = 'fail'
  }
}

function close() {
  menu.value = null
}
function onDocDown(e: PointerEvent) {
  if (menu.value && !menuEl.value?.contains(e.target as Node)) close()
}
function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape') close()
}

onMounted(() => {
  const map = props.getMap()
  if (!map) return
  el = map.getViewport() as HTMLElement
  el.addEventListener('contextmenu', onContextMenu)
  cleanup = addMiddlePan(map)
  map.on('movestart', close)
  document.addEventListener('pointerdown', onDocDown, true)
  document.addEventListener('keydown', onKey)
})
onBeforeUnmount(() => {
  el?.removeEventListener('contextmenu', onContextMenu)
  props.getMap()?.un('movestart', close)
  cleanup?.()
  document.removeEventListener('pointerdown', onDocDown, true)
  document.removeEventListener('keydown', onKey)
})
</script>

<template>
  <Teleport to="body">
    <div v-if="menu" ref="menuEl" role="menu" data-testid="map-context-menu"
         class="fixed z-[1000] min-w-56 rounded-md border border-base-content/20 bg-base-100 py-1 text-sm text-base-content shadow-lg"
         :style="{ left: menu.x + 'px', top: menu.y + 'px' }" @contextmenu.prevent>
      <button v-for="it in menu.items" :key="it.key" type="button" role="menuitem"
              class="flex w-full flex-col items-start px-3 py-1.5 text-start hover:bg-base-content/10"
              :title="t('mapMenu.clickToCopy')" @click="copy(it)">
        <span class="text-xs text-base-content/60">{{ it.label }}<span v-if="copied === it.key" class="ms-2 text-success">{{ t('mapMenu.copied') }}</span></span>
        <span class="font-mono">{{ it.text }}</span>
      </button>
      <p v-if="copied === 'fail'" class="px-3 py-1 text-xs text-error">{{ t('mapMenu.copyFailed') }}</p>
    </div>
  </Teleport>
</template>
