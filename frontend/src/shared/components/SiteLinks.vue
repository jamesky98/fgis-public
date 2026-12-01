<script setup lang="ts">
// 標題列最右邊的「關於與原始碼」選單（使用者 2026-12-01：原本在地圖左下角「fGIS・關於・原始碼」，移到帳號選單後面；
// 只用一個圓圈問號按鈕，按下去出現［關於］［公開原始碼］兩項）。
// AGPL-3.0 第 7 條的附加條件（NOTICE.md 第 2 節）：這個按鈕與標題的 fGIS 標示要保留，原始碼要連到實際執行的版本。
// 原始碼網址來自部署的環境變數 SOURCE_CODE_URL（/api/attribution 的 site）；沒設定時選單不列那一項（同原本左下角）。
// 清單用 Teleport 放到 body、fixed 定位在按鈕下方（同 AccountMenu）：標題列的 overflow 裁不到。按 Esc、點外面就關。
import { nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import { CircleHelp, CodeXml, Info } from '@lucide/vue'
import { t } from '@/shared/i18n'
import { ABOUT_URL, loadAttribution } from '@/shared/map/attribution'

const sourceUrl = ref<string | null>(null)
onMounted(() => {
  void loadAttribution().then((a) => (sourceUrl.value = a?.site.sourceUrl ?? null))
})

const open = ref(false)
const btn = ref<HTMLButtonElement | null>(null)
const menu = ref<HTMLDivElement | null>(null)
const pos = ref({ top: 0, right: 0 })
function place() {
  const r = btn.value?.getBoundingClientRect()
  if (r) pos.value = { top: r.bottom + 4, right: Math.max(4, window.innerWidth - r.right) }
}
function onPointerDown(e: PointerEvent) {
  const el = e.target as Node
  if (!menu.value?.contains(el) && !btn.value?.contains(el)) close()
}
function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape') {
    close()
    btn.value?.focus()
  }
}
function close() {
  open.value = false
  document.removeEventListener('pointerdown', onPointerDown, true)
  document.removeEventListener('keydown', onKey)
  window.removeEventListener('resize', place)
}
async function toggle() {
  if (open.value) return close()
  place()
  open.value = true
  document.addEventListener('pointerdown', onPointerDown, true)
  document.addEventListener('keydown', onKey)
  window.addEventListener('resize', place)
  await nextTick()
  menu.value?.querySelector<HTMLElement>('[role="menuitem"]')?.focus()
}
onBeforeUnmount(close)
</script>

<template>
  <span class="inline-flex">
    <button ref="btn" type="button" aria-haspopup="menu" :aria-expanded="open" :aria-label="t('about.menu')" :title="t('about.menu')"
            class="inline-flex size-8 items-center justify-center rounded border border-base-content/30 bg-base-100 text-base-content hover:bg-base-content/10"
            data-testid="site-menu" @click="toggle">
      <CircleHelp :size="18" aria-hidden="true" />
    </button>
    <Teleport to="body">
      <div v-if="open" ref="menu" role="menu" :aria-label="t('about.menu')" data-testid="site-list"
           class="fixed z-[2000] min-w-44 rounded border border-base-content/20 bg-base-100 py-1 text-sm text-base-content shadow-lg"
           :style="{ top: `${pos.top}px`, right: `${pos.right}px` }">
        <a :href="ABOUT_URL" target="_blank" rel="noopener" role="menuitem" class="site-item" data-testid="site-about" @click="close">
          <Info :size="15" aria-hidden="true" />{{ t('about.menuAbout') }}
        </a>
        <a v-if="sourceUrl" :href="sourceUrl" target="_blank" rel="noopener" role="menuitem" class="site-item" data-testid="site-source" @click="close">
          <CodeXml :size="15" aria-hidden="true" />{{ t('about.sourceCode') }}
        </a>
      </div>
    </Teleport>
  </span>
</template>

<style scoped>
.site-item {
  display: flex;
  width: 100%;
  align-items: center;
  gap: 0.5rem;
  padding: 0.35rem 0.75rem;
  text-align: left;
}
.site-item:hover,
.site-item:focus {
  outline: none;
  background: color-mix(in oklab, var(--color-base-content) 10%, transparent);
}
</style>
