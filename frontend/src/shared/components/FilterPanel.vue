<script setup lang="ts">
// 篩選工具第一期（0091，決策紀錄第 37 條，使用者 2026-11-13）：依分類、行政區、狀態（編輯頁）、屬性（登入）列出清單。
// 瀏覽頁、編輯頁共用；按［篩選］時記下地圖範圍，範圍內的排前面（資料庫排）。一頁 50 筆，這一頁的位置交給上層畫在地圖上。
// 選一筆交給上層：編輯頁移過去選它，瀏覽頁查屬性。
// 第二期（0092，使用者 2026-11-15）：勾「地圖只顯示符合的」時，上層用最後一次按［篩選］的條件把不符合的淡化（applied）。
import { computed, onMounted, ref, shallowRef, watch } from 'vue'
import { X } from '@lucide/vue'
import { joinPlace, locale, t } from '@/shared/i18n'
import type { AttrDef } from '../attrs'
import {
  buildFilterQuery, createFilterApi, emptyAttrInput, emptyFilterForm, itemSubtitle, LEVEL_NAMES, typeChoices,
  type FilterForm, type FilterItem, type FilterOptions, type FilterQuery, type FilterResult,
} from '../map/filter'
import { condOf, type FilterCond } from '../map/filterMap'

const props = withDefaults(defineProps<{
  /** 編輯頁：多狀態條件、可以列出地圖上看不到的 */
  edit: boolean
  /** 可以用屬性條件（瀏覽頁要登入；編輯頁一定可以） */
  canAttrs: boolean
  /** 按［篩選］時的地圖範圍與中心 */
  getView: () => FilterQuery['view']
  /** 地圖只顯示符合的（v-model:map-only；上層持有：關掉面板仍有效） */
  mapOnly: boolean
  /** 地圖只顯示符合的目前的狀況（附近幾筆、太多、錯誤；useMapFilter 的 text） */
  mapStatus?: string
  /** 結果旁放［匯出］（編輯頁；系統圖徵匯出，開發期程第 12 項） */
  exportable?: boolean
}>(), { mapStatus: undefined, exportable: false })
const emit = defineEmits<{
  choose: [item: FilterItem]
  /** 這一頁的結果（地圖上標出，編號從 offset＋1 起，和清單一樣）；active＝選到的那一筆 */
  results: [items: FilterItem[], active: number | null, offset: number]
  close: []
  /** 最後一次篩選成功的條件（地圖只顯示符合的用它）；清除時 null */
  applied: [cond: FilterCond | null]
  'update:mapOnly': [on: boolean]
  /** ［匯出］：匯出最後一次篩選的條件符合的全部（上層用 applied 的條件） */
  export: []
}>()

const api = createFilterApi(props.edit)
const options = shallowRef<FilterOptions | null>(null)
const form = ref<FilterForm>(emptyFilterForm())
const defs = shallowRef<AttrDef[]>([])
const result = shallowRef<FilterResult | null>(null)
const active = ref<number | null>(null)
const busy = ref(false)
const error = ref('')
let lastView: FilterQuery['view'] = null
let seq = 0

onMounted(async () => {
  try {
    options.value = await api.options()
  } catch (e) {
    error.value = e instanceof Error ? e.message : String(e)
  }
})

const types = computed(() => typeChoices(options.value?.types ?? []))
const typeName = (code: string) => types.value.find((t) => t.code === code)?.path ?? code
const towns = computed(() => options.value?.towns ?? [])
const townName = (code: string) => towns.value.find((t) => t.code === code)?.name ?? code
/** 村里只列選了的鄉鎮市區底下的（沒選鄉鎮市區時不列，免得幾百個） */
const villageChoices = computed(() => towns.value.filter((t) => form.value.towns.includes(t.code))
  .flatMap((tw) => tw.villages.map((v) => ({ code: v.code, name: joinPlace(tw.name, v.name ?? v.code) }))))
const villageName = (code: string) => towns.value.flatMap((tw) => tw.villages.map((v) => [v.code, joinPlace(tw.name, v.name)] as const))
  .find(([c]) => c === code)?.[1] ?? code

function add(list: 'types' | 'towns' | 'villages', e: Event) {
  const el = e.target as HTMLSelectElement
  if (el.value && !form.value[list].includes(el.value)) form.value[list] = [...form.value[list], el.value]
  el.value = ''
}
function drop(list: 'types' | 'towns' | 'villages', code: string) {
  form.value[list] = form.value[list].filter((c) => c !== code)
  // 拿掉鄉鎮市區時，它底下的村里一起拿掉
  if (list === 'towns') form.value.villages = form.value.villages.filter((v) => !v.startsWith(code))
}

// 屬性：選一個分類，讀它路徑上的欄位
let defSeq = 0
watch(() => form.value.attrType, async (code) => {
  const s = ++defSeq
  defs.value = []
  form.value.attrs = {}
  if (!code) return
  try {
    const d = await api.attrDefs(code)
    if (s !== defSeq) return
    defs.value = d
    form.value.attrs = Object.fromEntries(d.map((x) => [String(x.id), emptyAttrInput()]))
  } catch (e) {
    if (s === defSeq) error.value = e instanceof Error ? e.message : String(e)
  }
})
function toggleCode(id: number, code: string) {
  const a = form.value.attrs[String(id)]
  a.values = a.values.includes(code) ? a.values.filter((c) => c !== code) : [...a.values, code]
}

async function run(page: number, freshView: boolean) {
  if (freshView) lastView = props.getView()
  const q = buildFilterQuery(form.value, defs.value, lastView, page)
  if ('error' in q) {
    error.value = q.error
    return
  }
  const s = ++seq
  busy.value = true
  error.value = ''
  try {
    const r = await api.filter(q)
    if (s !== seq) return
    result.value = r
    active.value = null
    emit('results', r.items, null, (r.page - 1) * r.perPage)
    emit('applied', condOf(q))
  } catch (e) {
    if (s === seq) error.value = e instanceof Error ? e.message : String(e)
  } finally {
    if (s === seq) busy.value = false
  }
}
function clearAll() {
  seq++
  form.value = emptyFilterForm()
  result.value = null
  active.value = null
  error.value = ''
  emit('results', [], null, 0)
  emit('applied', null)
}
/** 面板關掉再打開（上層用 v-show 留著表單與結果）：這一頁的編號圈再畫一次 */
function reshow() {
  if (result.value) emit('results', result.value.items, active.value, firstNo.value)
}
defineExpose({ reshow })
function choose(i: FilterItem) {
  active.value = i.id
  emit('results', result.value?.items ?? [], i.id, firstNo.value)
  emit('choose', i)
}
const pages = computed(() => (result.value ? Math.max(1, Math.ceil(result.value.total / result.value.perPage)) : 0))
const firstNo = computed(() => (result.value ? (result.value.page - 1) * result.value.perPage : 0))
const hasCond = computed(() => {
  const f = form.value
  return f.types.length + f.towns.length + f.villages.length + f.statuses.length + f.levels.length > 0
    || Object.values(f.attrs).some((a) => a.contains || String(a.min).trim() !== '' || String(a.max).trim() !== '' || a.from || a.to || a.value || a.values.length)
})
</script>

<template>
  <section class="flex max-h-full min-h-0 flex-col rounded-lg border border-base-content/20 bg-base-100 text-sm text-base-content shadow-lg"
           :aria-label="t('filter.title')" data-testid="filter-panel">
    <header class="flex items-center gap-2 border-b border-base-content/15 px-3 py-2">
      <h2 class="shrink-0 font-semibold">{{ t('filter.title') }}</h2>
      <span class="min-w-0 text-xs text-base-content/70">{{ t('filter.hint') }}</span>
      <button type="button" class="ms-auto rounded p-1 hover:bg-base-content/10" :aria-label="t('filter.close')" data-testid="filter-close" @click="emit('close')">
        <X :size="16" aria-hidden="true" />
      </button>
    </header>

    <div class="min-h-0 flex-1 overflow-y-auto px-3 py-2">
      <p v-if="!options && !error" class="text-base-content/70">{{ t('filter.loadingOptions') }}</p>
      <template v-if="options">
        <!-- 分類 -->
        <div class="mb-2">
          <label class="mb-1 block font-semibold" for="flt-type">{{ t('filter.type') }}<span class="ms-1 text-xs font-normal text-base-content/70">{{ t('filter.typeHint') }}</span></label>
          <select id="flt-type" class="w-full rounded border border-base-content/25 bg-base-100 px-1 py-0.5" data-testid="filter-type" @change="add('types', $event)">
            <option value="">{{ t('filter.addType') }}</option>
            <option v-for="t in types" :key="t.code" :value="t.code">{{ '　'.repeat(t.depth) }}{{ t.name }}</option>
          </select>
          <div class="mt-1 flex flex-wrap gap-1">
            <span v-for="c in form.types" :key="c" class="flt-chip" :data-testid="`filter-type-${c}`">{{ typeName(c) }}
              <button type="button" :aria-label="t('filter.removeType', { name: typeName(c) })" @click="drop('types', c)"><X :size="12" aria-hidden="true" /></button></span>
          </div>
        </div>

        <!-- 行政區 -->
        <div class="mb-2">
          <label class="mb-1 block font-semibold" for="flt-town">{{ t('filter.area') }}</label>
          <select id="flt-town" class="w-full rounded border border-base-content/25 bg-base-100 px-1 py-0.5" data-testid="filter-town" @change="add('towns', $event)">
            <option value="">{{ t('filter.addTown') }}</option>
            <option v-for="t in towns" :key="t.code" :value="t.code">{{ t.name }}</option>
          </select>
          <select v-if="villageChoices.length" class="mt-1 w-full rounded border border-base-content/25 bg-base-100 px-1 py-0.5" :aria-label="t('filter.addVillageLabel')"
                  data-testid="filter-village" @change="add('villages', $event)">
            <option value="">{{ t('filter.addVillage') }}</option>
            <option v-for="v in villageChoices" :key="v.code" :value="v.code">{{ v.name }}</option>
          </select>
          <div class="mt-1 flex flex-wrap gap-1">
            <span v-for="c in form.towns" :key="c" class="flt-chip">{{ townName(c) }}
              <button type="button" :aria-label="t('filter.remove', { name: townName(c) })" @click="drop('towns', c)"><X :size="12" aria-hidden="true" /></button></span>
            <span v-for="c in form.villages" :key="c" class="flt-chip">{{ villageName(c) }}
              <button type="button" :aria-label="t('filter.remove', { name: villageName(c) })" @click="drop('villages', c)"><X :size="12" aria-hidden="true" /></button></span>
          </div>
          <p v-if="form.villages.length && form.towns.length" class="mt-1 text-xs text-base-content/70">{{ t('filter.villageHint') }}</p>
        </div>

        <!-- 狀態（編輯頁） -->
        <fieldset v-if="edit && options.statuses" class="mb-2">
          <legend class="mb-1 font-semibold">{{ t('filter.status') }}<span class="ms-1 text-xs font-normal text-base-content/70">{{ t('filter.statusHint') }}</span></legend>
          <label v-for="s in options.statuses" :key="s.code" class="me-3 inline-flex items-center gap-1">
            <input v-model="form.statuses" type="checkbox" class="checkbox checkbox-xs" :value="s.code" :data-testid="`filter-status-${s.code}`" />{{ s.name }}
          </label>
        </fieldset>

        <!-- 屬性（登入） -->
        <div v-if="canAttrs" class="mb-2" data-testid="filter-attrs">
          <label class="mb-1 block font-semibold" for="flt-attr-type">{{ t('filter.attrs') }}<span class="ms-1 text-xs font-normal text-base-content/70">{{ t('filter.attrsHint') }}</span></label>
          <select id="flt-attr-type" v-model="form.attrType" class="w-full rounded border border-base-content/25 bg-base-100 px-1 py-0.5" data-testid="filter-attr-type">
            <option value="">{{ t('filter.noAttrs') }}</option>
            <option v-for="t in types" :key="t.code" :value="t.code">{{ '　'.repeat(t.depth) }}{{ t.name }}</option>
          </select>
          <p v-if="form.attrType && !defs.length" class="mt-1 text-xs text-base-content/70">{{ t('filter.noAttrFields') }}</p>
          <div v-for="d in defs" :key="d.id" class="mt-1 flex flex-wrap items-center gap-1" :data-testid="`filter-attr-${d.code}`">
            <span class="w-24 shrink-0 truncate" :title="t('filter.attrTitle', { owner: d.ownerName, name: d.name })">{{ d.name }}</span>
            <input v-if="d.dataType === 'text'" v-model="form.attrs[String(d.id)].contains" class="flt-in min-w-0 flex-1" :placeholder="t('filter.contains')" />
            <template v-else-if="d.dataType === 'number' || d.dataType === 'integer'">
              <input v-model="form.attrs[String(d.id)].min" type="number" step="any" class="flt-in w-20" :placeholder="t('filter.min')" :aria-label="t('filter.minOf', { name: d.name })" />
              <span>～</span>
              <input v-model="form.attrs[String(d.id)].max" type="number" step="any" class="flt-in w-20" :placeholder="t('filter.max')" :aria-label="t('filter.maxOf', { name: d.name })" />
              <span v-if="d.unit" class="text-xs text-base-content/70">{{ d.unit }}</span>
            </template>
            <template v-else-if="d.dataType === 'date'">
              <input v-model="form.attrs[String(d.id)].from" type="date" class="flt-in" :aria-label="t('filter.fromOf', { name: d.name })" />
              <span>～</span>
              <input v-model="form.attrs[String(d.id)].to" type="date" class="flt-in" :aria-label="t('filter.toOf', { name: d.name })" />
            </template>
            <select v-else-if="d.dataType === 'bool'" v-model="form.attrs[String(d.id)].value" class="flt-in">
              <option value="">{{ t('filter.any') }}</option><option value="true">{{ t('common.yes') }}</option><option value="false">{{ t('common.no') }}</option>
            </select>
            <span v-else-if="d.dataType === 'code'" class="flex flex-wrap gap-x-2">
              <label v-for="it in d.items ?? []" :key="it.code" class="inline-flex items-center gap-1">
                <input type="checkbox" class="checkbox checkbox-xs" :checked="form.attrs[String(d.id)].values.includes(it.code)"
                       @change="toggleCode(d.id, it.code)" />{{ it.name }}
              </label>
            </span>
          </div>
          <fieldset class="mt-2">
            <legend class="text-xs text-base-content/70">{{ t('filter.levels') }}</legend>
            <label v-for="(nm, code) in LEVEL_NAMES" :key="code" class="me-3 inline-flex items-center gap-1">
              <input v-model="form.levels" type="checkbox" class="checkbox checkbox-xs" :value="code" :data-testid="`filter-level-${code}`" />{{ nm }}
            </label>
          </fieldset>
        </div>
        <p v-else class="mb-2 text-xs text-base-content/70" data-testid="filter-login-hint">{{ t('filter.loginForAttrs') }}</p>

        <div class="flex items-center gap-2">
          <button type="button" class="btn-solid rounded px-3 py-1" :disabled="busy || !hasCond" data-testid="filter-run" @click="run(1, true)">{{ t('filter.title') }}</button>
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" @click="clearAll">{{ t('filter.clear') }}</button>
          <span v-if="busy" class="text-base-content/70">{{ t('filter.busy') }}</span>
        </div>
        <label class="mt-2 flex items-start gap-1">
          <input type="checkbox" class="checkbox checkbox-xs mt-0.5" :checked="mapOnly" data-testid="filter-map-only"
                 @change="emit('update:mapOnly', ($event.target as HTMLInputElement).checked)" />
          <span>{{ t('filter.mapOnly') }}<span class="ms-1 text-xs text-base-content/70">{{ t('filter.mapOnlyHint') }}</span></span>
        </label>
        <p v-if="mapOnly && !result" class="mt-1 text-xs text-base-content/70">{{ t('filter.applyHint') }}</p>
        <p v-else-if="mapOnly && mapStatus" class="mt-1 text-xs text-base-content/70" data-testid="filter-map-status">{{ mapStatus }}</p>
      </template>
      <p v-if="error" class="mt-2 text-error" role="alert" data-testid="filter-error">{{ error }}</p>

      <!-- 結果 -->
      <div v-if="result" class="mt-3 border-t border-base-content/15 pt-2" data-testid="filter-result">
        <p class="mb-1 flex flex-wrap items-baseline gap-x-1" data-testid="filter-total">
          <span>{{ t('filter.total', { n: result.total.toLocaleString(locale()) }) }}<template v-if="pages > 1">{{ t('filter.page', { page: result.page, pages }) }}</template></span>
          <span class="text-xs text-base-content/70">{{ t('filter.inViewFirst') }}</span>
          <button v-if="exportable && result.total > 0" type="button" class="ms-auto rounded border border-base-content/30 px-2 py-0.5 text-xs hover:bg-base-content/10"
                  :title="t('filter.exportTip')" data-testid="filter-export" @click="emit('export')">{{ t('filter.export') }}</button>
        </p>
        <ol class="flex flex-col">
          <li v-for="(i, k) in result.items" :key="i.id">
            <button type="button" class="flex w-full items-start gap-2 rounded px-1 py-1 text-start hover:bg-base-content/10"
                    :class="active === i.id ? 'bg-primary/15' : ''" :data-testid="`filter-item-${i.id}`" @click="choose(i)">
              <span class="mt-0.5 inline-flex h-5 min-w-5 items-center justify-center rounded-full bg-[#d9480f] px-1 text-xs text-white">{{ firstNo + k + 1 }}</span>
              <span class="min-w-0 flex-1">
                <span class="block truncate">{{ i.name ?? t('common.noName') }}<span v-if="i.inView" class="ms-1 text-xs text-success">{{ t('filter.inView') }}</span></span>
                <span class="block truncate text-xs text-base-content/70">{{ itemSubtitle(i, edit) }}{{ t('common.sep') }}#{{ i.id }}</span>
              </span>
            </button>
          </li>
        </ol>
        <p v-if="!result.items.length" class="text-base-content/70">{{ t('filter.noMatch') }}</p>
        <div v-if="pages > 1" class="mt-1 flex items-center gap-2">
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :disabled="busy || result.page <= 1"
                  data-testid="filter-prev" @click="run(result.page - 1, false)">{{ t('filter.prev') }}</button>
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :disabled="busy || result.page >= pages"
                  data-testid="filter-next" @click="run(result.page + 1, false)">{{ t('filter.next') }}</button>
        </div>
      </div>
    </div>
  </section>
</template>

<style scoped>
.flt-chip {
  /* 分類的路徑長時會折行：行距放鬆、圓角改小，折成兩行也讀得清楚 */
  display: inline-flex; align-items: center; gap: 2px; padding: 1px 4px 1px 6px; border-radius: 10px; font-size: 12px; line-height: 1.35;
  background: color-mix(in oklab, var(--color-primary) 15%, var(--color-base-100)); color: var(--color-base-content);
}
.flt-in { padding: 1px 4px; border: 1px solid color-mix(in oklab, var(--color-base-content) 25%, transparent); border-radius: 4px; background: var(--color-base-100); }
</style>
