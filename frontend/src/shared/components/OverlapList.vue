<script setup lang="ts">
/**
 * 點到的地方疊著好幾筆圖徵時的清單（開發期程第 12 項；使用者 2026-11-01 決定）：浮在點的位置旁邊。
 * 滑過（或鍵盤移到）一筆就送 hover，由頁面畫那一筆的外框；離開清單送 hover(null)；點一筆送 choose。
 * 父元素要是地圖外層的 relative 容器：位置以它為準，靠右、靠下時往內縮，不超出地圖
 */
import { computed, onBeforeUnmount, onMounted, ref, useTemplateRef } from 'vue'
import { t } from '@/shared/i18n'

const props = defineProps<{
  items: { key: string; title: string; sub: string }[]
  /** 點的位置（地圖容器內的 px） */
  x: number
  y: number
  /** 目前選到的那一筆 */
  activeKey: string | null
}>()
const emit = defineEmits<{ hover: [key: string | null]; choose: [key: string]; close: [] }>()

const el = useTemplateRef<HTMLElement>('el')
const box = ref({ w: 0, h: 0, pw: 0, ph: 0 })
const GAP = 12
const style = computed(() => {
  const { w, h, pw, ph } = box.value
  // 預設在點的右下方；放不下時改到左邊、上面
  const left = pw && props.x + GAP + w > pw ? Math.max(4, props.x - GAP - w) : props.x + GAP
  const top = ph && props.y + GAP + h > ph ? Math.max(4, props.y - GAP - h) : props.y + GAP
  return { left: `${left}px`, top: `${top}px` }
})
function measure() {
  const e = el.value
  const p = e?.parentElement
  if (!e || !p) return
  box.value = { w: e.offsetWidth, h: e.offsetHeight, pw: p.clientWidth, ph: p.clientHeight }
}
function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape') emit('close')
}
onMounted(() => {
  measure()
  window.addEventListener('keydown', onKey)
})
onBeforeUnmount(() => window.removeEventListener('keydown', onKey))
</script>

<template>
  <div
    ref="el"
    class="absolute z-20 w-64 rounded-lg border border-base-content/20 bg-base-100 text-sm text-base-content shadow-lg"
    :style="style"
    data-testid="overlap-list"
    @mouseleave="emit('hover', null)"
  >
    <div class="flex items-center border-b border-base-content/15 px-3 py-1.5">
      <span class="font-semibold">{{ t('overlap.title', { n: items.length }) }}</span>
      <button type="button" class="ml-auto px-1 text-base-content/70 hover:text-base-content" :aria-label="t('overlap.close')" @click="emit('close')">✕</button>
    </div>
    <ul class="max-h-64 overflow-auto py-1" role="listbox" :aria-label="t('overlap.list')">
      <li v-for="it in items" :key="it.key" role="option" :aria-selected="it.key === activeKey">
        <button
          type="button"
          class="block w-full border-l-4 px-3 py-1 text-left hover:bg-base-content/10 focus:bg-base-content/10 focus:outline-none"
          :class="it.key === activeKey ? 'border-primary font-semibold' : 'border-transparent'"
          :data-key="it.key"
          @mouseenter="emit('hover', it.key)"
          @focus="emit('hover', it.key)"
          @click="emit('choose', it.key)"
        >
          <span class="block truncate">{{ it.title }}</span>
          <span class="block truncate text-xs text-base-content/70">{{ it.sub }}</span>
        </button>
      </li>
    </ul>
  </div>
</template>
