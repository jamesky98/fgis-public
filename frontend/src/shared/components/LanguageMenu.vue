<script setup lang="ts">
// 介面語言選單（決策紀錄第 40 條「修改」）：英文名稱與當地文字名稱並列（使用者 2026-11-23）。
// 2026-11-23 使用者第三次修改：改成地球圖示，按下去展開清單；語言依英文名稱的字首排序（sortLanguages）。
// 清單用 Teleport 放到 body、fixed 定位在按鈕下方：標題列或面板的 overflow 裁不到它（CLAUDE.md 第七節）。
// 選了：登入者存到帳號、訪客記在這台瀏覽器，然後整頁重新載入（i18n.ts 的 changeLocale）。
import { nextTick, onBeforeUnmount, ref } from 'vue'
import { Check, Globe } from '@lucide/vue'
import { availableLanguages, changeLocale, languageLabel, locale, sortLanguages, t } from '@/shared/i18n'

const props = defineProps<{ loggedIn: boolean }>()
const busy = ref(false)
const error = ref('')
const open = ref(false)
const langs = sortLanguages(availableLanguages())
const current = locale()
const currentInfo = langs.find((l) => l.code === current)
const title = currentInfo ? t('common.labeled', { label: t('i18n.language'), text: languageLabel(currentInfo) }) : t('i18n.language')

const btn = ref<HTMLButtonElement | null>(null)
const menu = ref<HTMLUListElement | null>(null)
const pos = ref({ top: 0, right: 0 })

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
/** 清單貼在按鈕下方、右邊對齊。視窗改尺寸時重新定位，不關掉（手機捲動時網址列伸縮也會觸發 resize） */
function place() {
  const r = btn.value?.getBoundingClientRect()
  if (r) pos.value = { top: r.bottom + 4, right: Math.max(4, window.innerWidth - r.right) }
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
  menu.value?.querySelector<HTMLButtonElement>('[aria-checked="true"]')?.focus()
}
onBeforeUnmount(close)

async function pick(code: string) {
  close()
  if (code === current) return
  busy.value = true
  error.value = ''
  try {
    await changeLocale(code, props.loggedIn)
  } catch (err) {
    error.value = err instanceof Error ? err.message : String(err)
    busy.value = false
  }
}
</script>

<template>
  <span class="inline-flex items-center gap-1">
    <button ref="btn" type="button" :disabled="busy" aria-haspopup="menu" :aria-expanded="open" :aria-label="title" :title="error || title"
            class="inline-flex size-8 items-center justify-center rounded border border-base-content/30 bg-base-100 text-base-content hover:bg-base-content/10"
            data-testid="language-menu" @click="toggle">
      <Globe :size="18" aria-hidden="true" />
    </button>
    <span v-if="error" class="text-xs text-error" role="alert" data-testid="language-error">{{ error }}</span>
    <Teleport to="body">
      <ul v-if="open" ref="menu" role="menu" :aria-label="t('i18n.language')" data-testid="language-list"
          class="fixed z-[2000] max-h-[70vh] min-w-48 overflow-auto rounded border border-base-content/20 bg-base-100 py-1 text-sm text-base-content shadow-lg"
          :style="{ top: `${pos.top}px`, right: `${pos.right}px` }">
        <li v-for="l in langs" :key="l.code" role="none">
          <button type="button" role="menuitemradio" :aria-checked="l.code === current" :lang="l.code" :data-testid="`language-${l.code}`"
                  class="flex w-full items-center gap-2 px-3 py-1 text-left hover:bg-base-content/10 focus:bg-base-content/10 focus:outline-none"
                  :class="l.code === current ? 'font-semibold' : ''" @click="pick(l.code)">
            <Check v-if="l.code === current" :size="14" aria-hidden="true" class="shrink-0" />
            <span v-else class="inline-block w-3.5 shrink-0" aria-hidden="true" />
            {{ languageLabel(l) }}
          </button>
        </li>
      </ul>
    </Teleport>
  </span>
</template>
