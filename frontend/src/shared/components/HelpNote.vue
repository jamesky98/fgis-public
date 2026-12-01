<script lang="ts">
// 同一時間只開一張說明（開新的先關舊的）
let closeCurrent: (() => void) | null = null
</script>

<script setup lang="ts">
// 標題後面的說明鈕（使用者 2026-11-24：「這種後面有說明文字的，都在標題後面做驚嘆號按鈕」）：圓圈驚嘆號，按下才顯示黃色便利貼
// （同圖層欄的區塊說明、對位面板的說明）。便利貼用 Teleport 放到 body、fixed 定位在按鈕旁邊（側邊欄的 overflow 裁不到）；
// 右邊放不下就放左邊。再按一次、按 X、點外面、按 Esc、捲動或改視窗大小就關。內容放在預設的 slot。
// z-index 1500：要蓋在對話窗（1000）上面（對話窗裡也有說明鈕），選單（2000）之下。
import { onBeforeUnmount, ref } from 'vue'
import { t } from '@/shared/i18n'

const props = defineProps<{
  /** 便利貼的標題（也是按鈕的說明） */
  title: string
  /** data-testid 的後半：按鈕 help-<testid>、便利貼 help-pop-<testid> */
  testid?: string
}>()

const W = 288
const open = ref(false)
const pos = ref({ top: 0, left: 0 })
const btn = ref<HTMLButtonElement | null>(null)
const pop = ref<HTMLDivElement | null>(null)

function onPointer(e: PointerEvent) {
  const el = e.target as Node
  if (!pop.value?.contains(el) && !btn.value?.contains(el)) close()
}
function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape') close()
}
function close() {
  if (!open.value) return
  open.value = false
  if (closeCurrent === close) closeCurrent = null
  document.removeEventListener('pointerdown', onPointer, true)
  document.removeEventListener('keydown', onKey)
  window.removeEventListener('scroll', close, true)
  window.removeEventListener('resize', close)
}
function toggle() {
  if (open.value) return close()
  closeCurrent?.()
  const r = btn.value?.getBoundingClientRect()
  if (!r) return
  const right = r.right + 6
  const left = right + W + 8 <= window.innerWidth ? right : Math.max(8, r.left - W - 6)
  pos.value = { top: Math.max(8, Math.min(r.top, window.innerHeight - 220)), left }
  open.value = true
  closeCurrent = close
  document.addEventListener('pointerdown', onPointer, true)
  document.addEventListener('keydown', onKey)
  window.addEventListener('scroll', close, true)
  window.addEventListener('resize', close)
}
onBeforeUnmount(close)
</script>

<template>
  <span class="inline-flex align-middle">
    <button ref="btn" type="button" class="rounded p-0.5 text-base-content/70 hover:bg-base-content/10 hover:text-base-content"
            :class="{ 'bg-base-content/10 text-base-content': open }" :aria-label="t('edit.helpAbout', { title: props.title })" :title="t('edit.georef.help')"
            :aria-expanded="open" :data-testid="props.testid ? `help-${props.testid}` : undefined" @click.stop.prevent="toggle">
      <svg viewBox="0 0 16 16" class="size-3.5" aria-hidden="true">
        <circle cx="8" cy="8" r="6.8" fill="none" stroke="currentColor" stroke-width="1.4" />
        <path d="M8 4.4v4.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" />
        <circle cx="8" cy="11.6" r="0.95" fill="currentColor" />
      </svg>
    </button>
    <Teleport to="body">
      <div v-if="open" ref="pop" role="dialog" :aria-label="props.title" :data-testid="props.testid ? `help-pop-${props.testid}` : 'help-pop'"
           class="sticky-note fixed z-[1500] flex max-h-[60vh] flex-col gap-1 overflow-auto p-2 pt-3 text-xs font-normal"
           :style="{ top: `${pos.top}px`, left: `${pos.left}px`, width: `${W}px` }">
        <div class="flex items-start gap-1">
          <span class="min-w-0 flex-1 font-semibold">{{ props.title }}</span>
          <button type="button" class="note-close" :aria-label="t('edit.georef.closeHelp')" :title="t('common.close')" @click="close">X</button>
        </div>
        <slot />
      </div>
    </Teleport>
  </span>
</template>
