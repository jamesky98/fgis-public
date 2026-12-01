<script setup lang="ts">
// 地圖搜尋框（決策紀錄第 16 條）：瀏覽頁用，之後編輯頁找「要改的那一筆」也用它。
// 輸入停 0.25 秒才送出；新的查詢送出時取消上一個（慢的舊回應不會蓋掉新的結果）。
// 鍵盤：↑↓ 選、Enter 定位（沒選時取第一筆）、Esc 關閉清單。
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { t } from '@/shared/i18n'
import { describeHit, searchFeatures, type SearchHit, type SearchOptions } from '../map/search'

const props = defineProps<{
  /** 地圖中心（經緯度）：同一級的結果離畫面近的排前面 */
  getNear?: () => [number, number] | undefined
  /** 換掉查詢的方式（編輯頁：「#編號」改查任何狀態都找得到的編輯 API，0065）；不給就用 /api/search */
  search?: (q: string, opts: SearchOptions) => Promise<SearchHit[]>
}>()
const emit = defineEmits<{ select: [hit: SearchHit] }>()

const DEBOUNCE_MS = 250
const text = ref('')
const results = ref<SearchHit[]>([])
const open = ref(false)
const active = ref(-1)
const loading = ref(false)
const error = ref('')
const searched = ref('') // 目前結果對應的查詢字（顯示「找不到」時用）

let timer: ReturnType<typeof setTimeout> | undefined
let controller: AbortController | undefined

async function run(q: string) {
  controller?.abort()
  const c = new AbortController()
  controller = c
  loading.value = true
  error.value = ''
  try {
    const r = await (props.search ?? searchFeatures)(q, { near: props.getNear?.(), signal: c.signal })
    if (c.signal.aborted) return
    results.value = r
    searched.value = q
    active.value = r.length ? 0 : -1
    open.value = true
  } catch (e) {
    if (c.signal.aborted) return
    results.value = []
    error.value = e instanceof Error ? e.message : String(e)
    open.value = true
  } finally {
    if (controller === c) loading.value = false
  }
}

watch(text, (v) => {
  clearTimeout(timer)
  const q = v.trim()
  if (!q) {
    controller?.abort()
    results.value = []
    searched.value = ''
    error.value = ''
    loading.value = false
    open.value = false
    return
  }
  timer = setTimeout(() => run(q), DEBOUNCE_MS)
})

onBeforeUnmount(() => {
  clearTimeout(timer)
  controller?.abort()
})

function choose(i: number) {
  const hit = results.value[i]
  if (!hit) return
  active.value = i
  open.value = false
  emit('select', hit)
}

function onKeydown(e: KeyboardEvent) {
  if (e.key === 'Escape') {
    open.value = false
    return
  }
  if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
    if (!results.value.length) return
    e.preventDefault()
    open.value = true
    const n = results.value.length
    active.value = e.key === 'ArrowDown' ? (active.value + 1) % n : (active.value - 1 + n) % n
    return
  }
  if (e.key === 'Enter') {
    e.preventDefault()
    // 還在等輸入停頓：立刻查，不等計時
    const q = text.value.trim()
    if (q && q !== searched.value) {
      clearTimeout(timer)
      run(q)
      return
    }
    choose(active.value >= 0 ? active.value : 0)
  }
}

const listId = 'map-search-results'
const activeId = computed(() => (open.value && active.value >= 0 ? `${listId}-${active.value}` : undefined))
</script>

<template>
  <div class="relative w-full max-w-sm" data-testid="search">
    <!-- append 插槽：緊貼在輸入框右邊的按鈕（瀏覽頁的篩選漏斗，使用者 2026-11-24），共用框線、輸入框右邊不圓角 -->
    <div class="flex">
    <input
      v-model="text"
      type="search"
      role="combobox"
      :aria-expanded="open"
      :aria-controls="listId"
      :aria-activedescendant="activeId"
      aria-autocomplete="list"
      :aria-label="t('search.label')"
      :placeholder="t('search.placeholder')"
      maxlength="50"
      class="w-full min-w-0 flex-1 rounded border border-base-content/30 bg-base-100 px-2 py-1 text-sm text-base-content"
      :class="$slots.append ? 'rounded-e-none' : ''"
      data-testid="search-input"
      @keydown="onKeydown"
      @focus="open = results.length > 0 || !!error"
      @blur="open = false"
    />
    <slot name="append" />
    </div>
    <!-- 浮動清單：base-100 當底、base-content 當字（CLAUDE.md 第七節 FlyonUI 主題色）；mousedown 不讓輸入框先失焦 -->
    <div
      v-if="open"
      class="absolute top-full left-0 z-30 mt-1 max-h-96 w-full overflow-auto rounded-lg border border-base-content/20 bg-base-100 text-sm text-base-content shadow-lg"
      @mousedown.prevent
    >
      <p v-if="error" class="px-3 py-2 text-error" role="alert">{{ error }}</p>
      <p v-else-if="!results.length" class="px-3 py-2 text-base-content/70">{{ t('search.notFound', { q: searched }) }}</p>
      <ul v-else :id="listId" role="listbox" :aria-label="t('search.results')" data-testid="search-results">
        <li
          v-for="(hit, i) in results"
          :id="`${listId}-${i}`"
          :key="`${hit.kind}-${hit.id}`"
          role="option"
          :aria-selected="i === active"
          class="cursor-pointer border-b border-base-content/10 px-3 py-1.5 last:border-b-0"
          :class="i === active ? 'bg-primary/15' : ''"
          @mouseenter="active = i"
          @click="choose(i)"
        >
          <div class="font-medium">{{ describeHit(hit).title }}</div>
          <div v-if="describeHit(hit).subtitle" class="text-xs text-base-content/70">{{ describeHit(hit).subtitle }}</div>
          <div v-if="describeHit(hit).note" class="text-xs text-base-content/70">{{ describeHit(hit).note }}</div>
        </li>
      </ul>
    </div>
    <span v-if="loading" class="pointer-events-none absolute top-1/2 right-7 -translate-y-1/2 text-xs text-base-content/60">{{ t('search.busy') }}</span>
  </div>
</template>
