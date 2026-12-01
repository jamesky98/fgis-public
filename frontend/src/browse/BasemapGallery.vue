<script setup lang="ts">
// 瀏覽頁的底圖切換選單（使用者 2026-11-19：圖層面板「底圖」旁加 >> 按鈕，像 OpenLayers 有縮圖預覽的底圖切換；底圖同編輯頁 BASEMAPS）。
// 縮圖是地圖中心那一張圖磚（basemap.ts 的 basemapThumbUrl），看到的是「這裡換成這種底圖的樣子」。
// 選了就換、選單關起來；底圖關著時選一種會順便打開。點選單外面或按 Esc 關。
import { onBeforeUnmount, ref, watch } from 'vue'
import { ChevronsRight } from '@lucide/vue'
import { t } from '@/shared/i18n'
import { BASEMAPS, basemapDef, basemapThumbUrl, type BasemapKey } from '@/shared/map/basemap'

const props = defineProps<{
  modelValue: BasemapKey
  /** 地圖中心（經緯度）與縮放：縮圖用 */
  center: [number, number]
  zoom: number
}>()
const emit = defineEmits<{ 'update:modelValue': [key: BasemapKey]; choose: [key: BasemapKey] }>()

const open = ref(false)
const root = ref<HTMLElement>()
/** 載不到的縮圖（對方主機掛了、那一級沒有圖）：顯示文字，不留破圖 */
const broken = ref<Record<string, boolean>>({})

function choose(key: BasemapKey) {
  emit('update:modelValue', key)
  emit('choose', key)
  open.value = false
}
function onDocDown(e: PointerEvent) {
  if (root.value && !root.value.contains(e.target as Node)) open.value = false
}
function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape') open.value = false
}
watch(open, (v) => {
  if (v) {
    broken.value = {}
    document.addEventListener('pointerdown', onDocDown, true)
    document.addEventListener('keydown', onKey)
  } else {
    document.removeEventListener('pointerdown', onDocDown, true)
    document.removeEventListener('keydown', onKey)
  }
})
onBeforeUnmount(() => (open.value = false))
</script>

<template>
  <div ref="root" class="contents">
    <!-- 規格同圖層欄的收合鈕（使用者 2026-11-24：大小一樣）：同樣的框、內距與 16px 的雙箭頭圖示 -->
    <button
      type="button" class="ms-auto inline-flex items-center rounded border border-base-content/30 px-1 text-base-content/80 hover:bg-base-content/10"
      :class="open ? 'bg-primary! text-primary-content! border-primary!' : ''"
      :aria-expanded="open" aria-haspopup="true" :aria-label="t('basemap.switch')" :title="t('basemap.switch')" data-testid="basemap-gallery-toggle"
      @click="open = !open"
    ><ChevronsRight :size="16" aria-hidden="true" /></button>
    <!-- 窄螢幕在圖層面板下面，寬螢幕在左邊（底部對齊「底圖」那一列）；w-max：靠 right-full 定位時可用寬度只剩面板的內距，不給會縮成一條（實測 26 px）；浮動面板 base-100 當底、base-content 當字（CLAUDE.md 第七節） -->
    <div
      v-if="open"
      class="absolute top-full right-0 z-20 mt-2 w-max rounded-lg border border-base-content/20 bg-base-100 p-2 text-base-content shadow-lg sm:top-auto sm:bottom-0 sm:right-full sm:mt-0 sm:me-2"
      role="dialog" :aria-label="t('basemap.choose')" data-testid="basemap-gallery"
    >
      <div class="grid grid-cols-2 gap-2" role="radiogroup" :aria-label="t('basemap.title')">
        <button
          v-for="b in BASEMAPS" :key="b.key" type="button" role="radio" :aria-checked="b.key === props.modelValue"
          class="flex w-28 flex-col items-stretch gap-1 rounded-md border-2 p-1 text-center text-xs"
          :class="b.key === props.modelValue ? 'border-primary font-semibold' : 'border-transparent hover:border-base-content/30'"
          :data-testid="`basemap-pick-${b.key}`" :aria-label="b.title" :title="basemapDef(b.key).attribution"
          @click="choose(b.key)"
        >
          <span class="block h-20 w-full overflow-hidden rounded bg-base-content/10">
            <img
              v-if="!broken[b.key]" :src="basemapThumbUrl(b.key, props.center, props.zoom)" alt="" loading="lazy" draggable="false"
              class="h-full w-full object-cover" :data-testid="`basemap-thumb-${b.key}`" @error="broken = { ...broken, [b.key]: true }"
            />
            <span v-else class="flex h-full items-center justify-center text-base-content/60">{{ t('basemap.noThumb') }}</span>
          </span>
          <span class="leading-tight">{{ b.title }}</span>
        </button>
      </div>
    </div>
  </div>
</template>
