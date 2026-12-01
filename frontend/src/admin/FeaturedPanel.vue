<script setup lang="ts">
// 重要地標（原名精選地標；0009 core.featured_landmark，表名照舊；決策紀錄第 12、19 條）：個別提前出現級與名稱級。
// 0056 起地標、建物（小比例尺畫代表點）、道路、水系都可以設（決策紀錄第 12 條 2026-10-28 補充）。
// 精選可能上千筆（使用者 2026-10-13）：依縣市→鄉鎮市區篩選、名稱搜尋、問題清單、排序、分頁（資料庫只回這一頁，0024）。
// 只能設地圖上看得到的圖徵（資料庫 admin.set_featured 檢查）；改了之後後端約 2 秒內清掉 Martin 的圖磚快取。
import { t } from '@/shared/i18n'
import { computed, onMounted, reactive, ref, watch } from 'vue'
import SearchBox from '@/shared/components/SearchBox.vue'
import FeaturedMap from './FeaturedMap.vue'
import type { SearchHit } from '@/shared/map/search'
import {
  ISSUE_NAMES, zoomField,
  type AdminApi, type Featured, type FeaturedArea, type FeaturedCrowd, type FeaturedIssue, type FeaturedIssueSummary,
  type FeaturedQuery, type LandmarkBrief,
} from './api'

const props = defineProps<{ api: AdminApi }>()
const PAGE = 50

const items = ref<Featured[]>([])
const total = ref(0)
const areas = ref<FeaturedArea[]>([])
const issues = ref<FeaturedIssueSummary[]>([])
/**
 * 右側欄「需要處理」（使用者 2026-11-18）：五種問題各一個可收合的次標題（0 筆也顯示、預設收合），下面是表格。
 * 太擠（0095）是一群一群的（featured_crowded）；其他三種是一筆一筆的重要地標（featured_page 依問題種類查）。
 * crowdAt、issueAt 是剛點的那一列（整列反白）
 */
const crowds = ref<FeaturedCrowd[]>([])
const crowdAt = ref<FeaturedCrowd | null>(null)
const closePairs = computed(() => crowds.value.filter((g) => g.kind === 'crowded_close'))
const fullCells = computed(() => crowds.value.filter((g) => g.kind === 'crowded_cell'))
const ITEM_ISSUES: { kind: FeaturedIssue; title: string; hint: string }[] = [
  { kind: 'hidden', title: t('admin.featured.notVisibleMap'), hint: t('admin.featured.setImportantLandmarkButClosed') },
  { kind: 'later', title: t('admin.featured.laterThanCategorySetting'), hint: t('admin.featured.appearanceNameLevelSetLater') },
  { kind: 'no_effect', title: t('admin.featured.sameCategorySettingNoEffect'), hint: t('admin.featured.levelSetNotEarlierThan') },
]
const issueItems = ref<Record<FeaturedIssue, Featured[]>>({ hidden: [], later: [], no_effect: [] })
const issueAt = ref<number | null>(null)
/** 群裡的每一筆：編號與名稱（featured_crowded 兩個陣列都依編號排） */
const members = (g: FeaturedCrowd) => g.featureIds.map((id, i) => ({ id, name: g.names[i] ?? `#${id}` }))
const filter = reactive({ county: '', town: '', q: '', issue: '' as '' | FeaturedIssue | 'any', sort: 'zoom' as NonNullable<FeaturedQuery['sort']> })
const page = ref(0)
const busy = ref(false)
const loading = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
const confirmRemove = ref<number | null>(null)
/** 編輯中的一筆（新增或修改）。級數欄位：空白＝沿用分類設定 */
const editing = ref<{ id: number; name: string; isNew: boolean; current: string } | null>(null)
const form = reactive({ minZoom: '' as string | number, labelMinZoom: '' as string | number, reason: '' })
/** 清單或地圖（方案 B）；地圖模式存檔、移除後加一讓地圖重查 */
const mode = ref<'list' | 'map'>('list')
const mapRefresh = ref(0)
const mapFocus = ref<{ lon: number; lat: number; zoom?: number } | null>(null)

const counties = computed(() => {
  const m = new Map<string, { code: string; name: string; n: number }>()
  for (const a of areas.value) {
    const c = m.get(a.countyCode) ?? { code: a.countyCode, name: a.countyName, n: 0 }
    c.n += a.n
    m.set(a.countyCode, c)
  }
  return [...m.values()]
})
const towns = computed(() => areas.value.filter((a) => !filter.county || a.countyCode === filter.county))
const pages = computed(() => Math.max(1, Math.ceil(total.value / PAGE)))

async function loadPage() {
  loading.value = true
  try {
    const r = await props.api.featuredPage({
      county: filter.county || null, town: filter.town || null, q: filter.q.trim() || null,
      issue: filter.issue || null, sort: filter.sort, limit: PAGE, offset: page.value * PAGE,
    })
    items.value = r.items
    total.value = r.total
  } catch (e) {
    notice.value = { text: t('admin.featured.couldNotLoadImportantLandmarks2', { message: (e as Error).message }), error: true }
  } finally {
    loading.value = false
  }
}

async function loadSummary() {
  try {
    ;[areas.value, issues.value, crowds.value] = await Promise.all([props.api.featuredAreas(), props.api.featuredIssues(), props.api.featuredCrowded()])
    // 一筆一筆的問題：有的才查（最多 200 筆）
    const lists = await Promise.all(ITEM_ISSUES.map(async ({ kind }) =>
      issues.value.some((s) => s.kind === kind && s.n > 0) ? (await props.api.featuredPage({ issue: kind, limit: 200 })).items : []))
    issueItems.value = { hidden: lists[0], later: lists[1], no_effect: lists[2] }
  } catch (e) {
    notice.value = { text: t('admin.featured.couldNotLoadAreaStatistics', { message: (e as Error).message }), error: true }
  }
}

// 篩選條件一改就回第一頁；名稱搜尋停 0.3 秒才查
let qTimer: ReturnType<typeof setTimeout> | undefined
watch(() => [filter.county, filter.town, filter.issue, filter.sort], () => {
  page.value = 0
  void loadPage()
})
watch(() => filter.q, () => {
  clearTimeout(qTimer)
  qTimer = setTimeout(() => {
    page.value = 0
    void loadPage()
  }, 300)
})
watch(() => filter.county, () => {
  if (filter.town && !towns.value.some((t) => t.townCode === filter.town)) filter.town = ''
})
watch(page, () => void loadPage())

/** 右側欄一筆一筆的問題：點一列，地圖移過去（沒有位置的不動，只反白） */
function showIssueItem(f: Featured) {
  issueAt.value = f.featureId
  crowdAt.value = null
  showOnMap(f)
}
/** 依編號找這一筆重要地標的設定（太擠的群只有編號與名稱） */
async function findFeatured(id: number, name: string): Promise<Featured | null> {
  const r = await props.api.featuredPage({ q: name, limit: 200 })
  const f = r.items.find((x) => x.featureId === id) ?? null
  if (!f) notice.value = { text: t('admin.featured.importantLandmarkSettingWasNot', { name }), error: true }
  return f
}
/** 地標名稱的連結：打開「修改重要地標」 */
async function editMember(id: number, name: string) {
  try {
    const f = await findFeatured(id, name)
    if (f) startEdit(f)
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  }
}
/** 下箭頭：出現級改晚一級（沒設出現級的從分類設定的出現級算起；名稱級、理由不變） */
async function laterOne(id: number, name: string) {
  if (busy.value) return
  busy.value = true
  notice.value = null
  try {
    const f = await findFeatured(id, name)
    if (!f) return
    const cur = f.minZoom ?? f.defaultMinZoom
    if (cur === null || cur >= 24) {
      notice.value = { text: t('admin.featured.appearanceLevelCannotLater', { name, cur: cur ?? '—' }), error: true }
      return
    }
    await props.api.setFeatured(id, { minZoom: cur + 1, labelMinZoom: f.labelMinZoom, reason: f.reason })
    notice.value = { text: t('admin.featured.madeAppearanceLevelOneLevel', { name, cur, cur2: cur + 1 }), error: false }
    await refreshAll()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
  }
}
/** 太擠的一群：地圖移過去，停在出問題的那一級（放大到 17 就看不出擠） */
function showCrowd(g: FeaturedCrowd) {
  mode.value = 'map'
  issueAt.value = null
  crowdAt.value = g
  mapFocus.value = { lon: g.lon, lat: g.lat, zoom: g.zoom }
}

function startAdd(hit: SearchHit) {
  notice.value = null
  // 地標、建物、道路、水系都可以設（0056）；地圖上看不到的由資料庫擋下並說明
  editing.value = { id: hit.id, name: hit.name ?? `#${hit.id}`, isNew: true, current: t('admin.featured.currentAppearanceLevelNameLevel', { minZoom: hit.minZoom ?? '—', labelMinZoom: hit.labelMinZoom ?? '—' }) }
  form.minZoom = ''
  form.labelMinZoom = ''
  form.reason = ''
}

/** 地圖上點到的地標：沒精選的開「加入」；已精選的查出那一筆開「修改」 */
async function startFromBrief(b: LandmarkBrief) {
  notice.value = null
  if (!b.featured) {
    editing.value = { id: b.featureId, name: b.name ?? `#${b.featureId}`, isNew: true, current: t('admin.featured.currentAppearanceLevelNameLevel', { minZoom: b.minZoom ?? '—', labelMinZoom: b.labelMinZoom ?? '—' }) }
    form.minZoom = ''
    form.labelMinZoom = ''
    form.reason = ''
    return
  }
  const r = await props.api.featuredPage({ q: b.name, limit: 200 })
  const f = r.items.find((x) => x.featureId === b.featureId)
  if (f) startEdit(f)
  else notice.value = { text: t('admin.featured.importantLandmarkSettingWasNot2', { b: b.name }), error: true }
}

function showOnMap(f: Featured) {
  if (f.lon === null || f.lat === null) return
  mapFocus.value = { lon: f.lon, lat: f.lat }
  mode.value = 'map'
}

function startEdit(f: Featured) {
  notice.value = null
  editing.value = { id: f.featureId, name: f.name ?? `#${f.featureId}`, isNew: false, current: t('admin.featured.categorySettingAppearanceLevelName', { defaultMinZoom: f.defaultMinZoom ?? '—', defaultLabelMinZoom: f.defaultLabelMinZoom ?? '—' }) }
  form.minZoom = f.minZoom ?? ''
  form.labelMinZoom = f.labelMinZoom ?? ''
  form.reason = f.reason
}

async function refreshAll() {
  mapRefresh.value++
  await Promise.all([loadPage(), loadSummary()])
}

async function save() {
  const e = editing.value
  if (!e) return
  const minZoom = zoomField(form.minZoom)
  const labelMinZoom = zoomField(form.labelMinZoom)
  if (minZoom === 'invalid' || labelMinZoom === 'invalid') {
    notice.value = { text: t('admin.featured.appearanceNameLevelsMustIntegers'), error: true }
    return
  }
  busy.value = true
  notice.value = null
  try {
    await props.api.setFeatured(e.id, { minZoom, labelMinZoom, reason: form.reason.trim() })
    notice.value = { text: t('admin.featured.importantLandmarkMapUpdatesFew', { isNew: e.isNew ? t('admin.featured.added') : t('admin.featured.updated'), e: e.name }), error: false }
    editing.value = null
    await refreshAll()
  } catch (err) {
    notice.value = { text: (err as Error).message, error: true }
  } finally {
    busy.value = false
  }
}

async function remove(f: Featured) {
  busy.value = true
  notice.value = null
  try {
    await props.api.removeFeatured(f.featureId)
    notice.value = { text: t('admin.featured.removedImportantLandmarkBackCategory', { f: f.name }), error: false }
    await refreshAll()
  } catch (err) {
    notice.value = { text: (err as Error).message, error: true }
  } finally {
    busy.value = false
    confirmRemove.value = null
  }
}

/** 「11（分類 16）」：精選有填就顯示精選值與分類設定，沒填顯示分類設定 */
/** 打開依密度時（0095）另列分類的最晚級：問題種類和它比 */
const zoomCell = (v: number | null, d: number | null, late?: number | null) =>
  v === null ? t('admin.featured.categoryDefault', { d: d ?? '—' }) : t('admin.featured.category', { v, d: d ?? '—', late: late != null ? t('admin.featured.latestDensity', { late }) : '' })

onMounted(refreshAll)
</script>

<template>
  <!-- 占滿內容區（使用者 2026-11-18）：
       左邊由上而下：清單｜地圖切換 → 地圖（占滿剩下的高度）→ 圖例 → 訊息 → 加入／修改重要地標（出現時地圖變矮）；清單模式是篩選與清單。
       右側欄由上而下：需要處理 → 其他問題的連結 → 重要地標太擠（表格）→ 一格被占滿（表格）；沒有任何問題時不顯示。窄螢幕右側欄排在上面 -->
  <section class="flex h-full min-h-0 flex-col gap-3 lg:flex-row" data-testid="featured-panel">
  <div class="flex min-h-0 min-w-0 flex-1 flex-col gap-3 overflow-auto">
    <div class="flex shrink-0 gap-1 text-sm" role="group" :aria-label="t('admin.featured.view')">
      <button type="button" class="rounded border px-3 py-1" :class="mode === 'list' ? 'border-primary font-semibold' : 'border-base-content/30'"
              data-testid="featured-mode-list" @click="mode = 'list'">{{ t('admin.featured.list') }}</button>
      <button type="button" class="rounded border px-3 py-1" :class="mode === 'map' ? 'border-primary font-semibold' : 'border-base-content/30'"
              data-testid="featured-mode-map" @click="mode = 'map'">{{ t('admin.featured.map') }}</button>
    </div>

    <!-- 地圖模式：地圖占滿剩下的高度，圖例在地圖下面 -->
    <FeaturedMap v-if="mode === 'map'" class="flex-1" :api="api" :refresh-key="mapRefresh" :focus="mapFocus"
                 @edit="startEdit" @add="(b) => void startFromBrief(b)" @notice="(text, error) => (notice = { text, error })" />

    <p v-if="notice" class="shrink-0" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="featured-notice">{{ notice.text }}</p>
    <p v-if="mode === 'list' && !issues.length" class="text-sm text-success" data-testid="featured-no-issues">{{ t('admin.featured.noImportantLandmarksNeedAttention') }}</p>
    <!-- 篩選（清單模式） -->
    <div v-if="mode === 'list'" class="flex flex-wrap items-end gap-2 text-sm">
      <label class="flex flex-col">{{ t('admin.featured.countyCity') }}
        <select v-model="filter.county" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="filter-county">
          <option value="">{{ t('admin.featured.all', { a: areas.reduce((s, a) => s + a.n, 0) }) }}</option>
          <option v-for="c in counties" :key="c.code" :value="c.code">{{ c.name }}{{ t('common.paren', { text: c.n }) }}</option>
        </select>
      </label>
      <label class="flex flex-col">{{ t('admin.density.township') }}
        <select v-model="filter.town" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="filter-town">
          <option value="">{{ t('edit.layers.all3') }}</option>
          <option v-for="tw in towns" :key="tw.townCode" :value="tw.townCode">
            {{ tw.townName }}{{ t('common.paren', { text: `${tw.n}${tw.nIssues ? t('admin.featured.problems', { nIssues: tw.nIssues }) : ''}${tw.crowded ? t('admin.featured.tooCrowded') : ''}` }) }}
          </option>
        </select>
      </label>
      <label class="flex flex-col">{{ t('query.field.name') }}
        <input v-model="filter.q" class="w-40 rounded border border-base-content/30 bg-base-100 px-2 py-1" :placeholder="t('admin.featured.partName')" data-testid="filter-q" />
      </label>
      <label class="flex flex-col">{{ t('admin.featured.problem') }}
        <select v-model="filter.issue" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="filter-issue">
          <option value="">{{ t('filter.any') }}</option>
          <option value="any">{{ t('admin.featured.anyProblem') }}</option>
          <option value="hidden">{{ ISSUE_NAMES.hidden }}</option>
          <option value="later">{{ ISSUE_NAMES.later }}</option>
          <option value="no_effect">{{ ISSUE_NAMES.no_effect }}</option>
        </select>
      </label>
      <label class="flex flex-col">{{ t('admin.featured.sort') }}
        <select v-model="filter.sort" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="filter-sort">
          <option value="zoom">{{ t('admin.featured.appearanceLevelEarliestFirst') }}</option>
          <option value="name">{{ t('query.field.name') }}</option>
          <option value="area">{{ t('admin.featured.area') }}</option>
        </select>
      </label>
    </div>

    <!-- 加入重要地標（地圖模式直接點地圖上的地標、建物、道路、水系） -->
    <details v-if="mode === 'list'" class="rounded border border-base-content/15 p-2">
      <summary class="cursor-pointer font-semibold">{{ t('admin.featured.addImportantLandmark') }}</summary>
      <p class="my-1 text-sm text-base-content/70">{{ t('admin.featured.searchLandmarkBuildingRoadWater') }}</p>
      <div class="max-w-md"><SearchBox @select="startAdd" /></div>
    </details>

    <form v-if="editing" class="flex shrink-0 flex-wrap items-end gap-2 rounded border-2 border-primary p-3" data-testid="featured-form" @submit.prevent="save">
      <h3 class="basis-full font-semibold">{{ t('common.labeled', { label: editing.isNew ? t('admin.featured.addImportantLandmark') : t('admin.featured.editImportantLandmark'), text: editing.name }) }}
        <span v-if="editing.current" class="ms-2 text-sm font-normal text-base-content/70">{{ t('common.paren', { text: editing.current }) }}</span></h3>
      <label class="flex flex-col text-sm">{{ t('admin.featured.appearanceLevelEmptyCategoryDefault') }}
        <input v-model="form.minZoom" type="number" min="0" max="24" class="w-24 rounded border border-base-content/30 bg-base-100 px-1" data-testid="featured-min-zoom" />
      </label>
      <label class="flex flex-col text-sm">{{ t('admin.featured.nameLevelEmptyCategoryDefault') }}
        <input v-model="form.labelMinZoom" type="number" min="0" max="24" class="w-24 rounded border border-base-content/30 bg-base-100 px-1" data-testid="featured-label-zoom" />
      </label>
      <label class="flex min-w-64 flex-1 flex-col text-sm">{{ t('admin.featured.reasonEGTaichungS') }}
        <input v-model="form.reason" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="200" required data-testid="featured-reason" />
      </label>
      <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="featured-save">{{ t('edit.save') }}</button>
      <button type="button" class="rounded border border-base-content/30 px-3 py-1" @click="editing = null">{{ t('common.cancel') }}</button>
    </form>

    <!-- 清單 -->
    <template v-if="mode === 'list'">
    <p class="text-sm text-base-content/70" data-testid="featured-count">
      {{ t('admin.featured.matches', { total }) }}<template v-if="total > PAGE">{{ t('admin.featured.page', { page: page + 1, pages }) }}</template><template v-if="loading">{{ t('admin.featured.loading') }}</template>
    </p>
    <div class="overflow-x-auto">
      <table class="min-w-max text-sm" data-testid="featured-table">
        <thead>
          <tr class="border-b border-base-content/20 text-left">
            <th class="px-2 py-1">{{ t('query.field.name') }}</th><th class="px-2 py-1">{{ t('admin.featured.area') }}</th><th class="px-2 py-1">{{ t('filter.type') }}</th><th class="px-2 py-1">{{ t('admin.density.appearanceLevel') }}</th>
            <th class="px-2 py-1">{{ t('admin.density.nameLevel') }}</th><th class="px-2 py-1">{{ t('admin.featured.reason') }}</th><th class="px-2 py-1">{{ t('admin.lang.actions') }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="f in items" :key="f.featureId" class="border-b border-base-content/10 align-top" :data-testid="`featured-${f.featureId}`">
            <td class="px-2 py-1">
              {{ f.name ?? `#${f.featureId}` }}
              <span v-if="f.issue" class="ms-1 text-xs text-warning" :data-testid="`featured-issue-${f.featureId}`">⚠ {{ ISSUE_NAMES[f.issue] }}</span>
            </td>
            <td class="px-2 py-1">{{ f.countyName }}{{ f.townName }}</td>
            <td class="px-2 py-1">{{ f.typeName ?? f.typeCode }}</td>
            <td class="px-2 py-1">{{ zoomCell(f.minZoom, f.defaultMinZoom, f.densityMaxZoom) }}</td>
            <td class="px-2 py-1">{{ zoomCell(f.labelMinZoom, f.defaultLabelMinZoom, f.densityLabelMaxZoom) }}</td>
            <td class="max-w-sm px-2 py-1">{{ f.reason }}</td>
            <td class="px-2 py-1">
              <div class="flex flex-wrap gap-1">
                <button type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="startEdit(f)">{{ t('admin.featured.edit') }}</button>
                <button v-if="confirmRemove !== f.featureId" type="button" class="rounded border border-base-content/30 px-2" :disabled="busy"
                        @click="confirmRemove = f.featureId">{{ t('admin.featured.remove') }}</button>
                <button v-else type="button" class="rounded border border-error px-2 text-error" :disabled="busy"
                        :data-testid="`featured-remove-${f.featureId}`" @click="remove(f)">{{ t('admin.featured.confirmRemove') }}</button>
                <button v-if="f.lon !== null" type="button" class="px-1 underline" @click="showOnMap(f)">{{ t('admin.featured.showMap') }}</button>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
      <p v-if="!items.length && !loading" class="p-2 text-base-content/70">{{ t('admin.featured.noMatchingImportantLandmarks') }}</p>
    </div>
    <div v-if="pages > 1" class="flex items-center gap-2 text-sm" data-testid="featured-pager">
      <button type="button" class="rounded border border-base-content/30 px-2" :disabled="page === 0" @click="page--">{{ t('filter.prev') }}</button>
      <span>{{ t('common.fraction', { a: page + 1, b: pages }) }}</span>
      <button type="button" class="rounded border border-base-content/30 px-2" :disabled="page + 1 >= pages" @click="page++">{{ t('filter.next') }}</button>
    </div>
    </template>
  </div>

  <aside class="order-first flex max-h-80 shrink-0 flex-col gap-2 overflow-auto rounded border-2 border-primary p-2 text-sm lg:order-none lg:max-h-none lg:w-96"
         data-testid="featured-side">
    <h3 class="text-base font-semibold">{{ t('admin.featured.needsAttention') }}</h3>

    <!-- 重要地標太擠（兩個貼太近）：點序號或整列，地圖移過去；名稱打開修改；下箭頭改晚一級。
         每一種的次標題可以收合下面的表格（使用者 2026-11-18：五種都顯示、0 筆也顯示、預設收合） -->
    <details class="flex flex-col" data-testid="crowd-close">
      <summary class="mb-1 cursor-pointer font-semibold" data-testid="crowd-close-title">{{ t('admin.featured.importantLandmarksTooCloseTotal', { n: closePairs.length }) }}</summary>
      <p class="mb-1 rounded bg-base-content/15 px-2 py-1 text-xs text-base-content" data-testid="crowd-close-hint">{{ t('admin.featured.firstLevelWhereBothImportant') }}</p>
      <p v-if="!closePairs.length" class="px-1 text-base-content/70">{{ t('admin.featured.none') }}</p>
      <table v-else class="grid-table w-full table-fixed" data-testid="crowd-close-table">
        <thead>
          <tr>
            <th class="w-10">{{ t('admin.featured.no') }}</th><th class="w-[4.75rem] whitespace-nowrap">{{ t('admin.featured.zoomLevel') }}</th><th>{{ t('admin.featured.landmark1') }}</th><th>{{ t('admin.featured.landmark2') }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="(g, i) in closePairs" :key="`close-${i}`" class="cursor-pointer"
              :class="crowdAt === g ? 'row-selected font-semibold' : ''" :aria-selected="crowdAt === g" :data-testid="`crowd-${i}`" @click="showCrowd(g)">
            <td class="seq"><button type="button" :title="t('admin.featured.moveMapItem', { i: i + 1 })" @click.stop="showCrowd(g)">{{ i + 1 }}</button></td>
            <td>z{{ g.zoom }}</td>
            <td v-for="m in members(g).slice(0, 2)" :key="m.id">
              <span class="flex min-w-0 items-center justify-center gap-1">
                  <a href="#" class="min-w-0 truncate text-primary underline" :title="m.name" :data-testid="`crowd-edit-${m.id}`"
                     @click.stop.prevent="editMember(m.id, m.name)">{{ m.name }}</a>
                  <button type="button" class="shrink-0 rounded p-0.5 hover:bg-base-content/10" :disabled="busy"
                          :title="t('admin.featured.makeAppearanceLevelOneLevel', { m: m.name })" :aria-label="t('admin.featured.makeAppearanceLevelOneLevel', { m: m.name })" :data-testid="`crowd-later-${m.id}`"
                          @click.stop="laterOne(m.id, m.name)"><svg viewBox="0 0 24 24" class="size-4" aria-hidden="true"><g fill="#f59e0b"><rect x="7" y="1" width="10" height="2.4" /><rect x="7" y="5" width="10" height="2.4" /><path d="M7 9h10v5.5h5L12 23 2 14.5h5z" /></g></svg></button>
                </span>
            </td>
          </tr>
        </tbody>
      </table>
    </details>

    <!-- 一格被重要地標占滿：一群可能有 10 個以上，名稱一個接一個 -->
    <details class="flex flex-col" data-testid="crowd-cell">
      <summary class="mb-1 cursor-pointer font-semibold" data-testid="crowd-cell-title">{{ t('admin.featured.cellFullImportantLandmarksGroups', { n: fullCells.length }) }}</summary>
      <p class="mb-1 rounded bg-base-content/15 px-2 py-1 text-xs text-base-content" data-testid="crowd-cell-hint">{{ t('admin.featured.levelImportantLandmarksAlreadyFill') }}</p>
      <p v-if="!fullCells.length" class="px-1 text-base-content/70">{{ t('admin.featured.none') }}</p>
      <table v-else class="grid-table w-full table-fixed" data-testid="crowd-cell-table">
        <thead>
          <tr>
            <th class="w-10">{{ t('admin.featured.no') }}</th><th class="w-[4.75rem] whitespace-nowrap">{{ t('admin.featured.zoomLevel') }}</th><th>{{ t('layers.landmarkPoint') }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="(g, i) in fullCells" :key="`cell-${i}`" class="cursor-pointer align-top"
              :class="crowdAt === g ? 'row-selected font-semibold' : ''" :aria-selected="crowdAt === g" :data-testid="`cell-${i}`" @click="showCrowd(g)">
            <td class="seq"><button type="button" :title="t('admin.featured.moveMapGroup', { i: i + 1 })" @click.stop="showCrowd(g)">{{ i + 1 }}</button></td>
            <td>z{{ g.zoom }}</td>
            <td>
              <div class="flex flex-col items-center">
                <template v-for="m in members(g)" :key="m.id">
              <span class="flex min-w-0 items-center justify-center gap-1">
                  <a href="#" class="min-w-0 truncate text-primary underline" :title="m.name" :data-testid="`crowd-edit-${m.id}`"
                     @click.stop.prevent="editMember(m.id, m.name)">{{ m.name }}</a>
                  <button type="button" class="shrink-0 rounded p-0.5 hover:bg-base-content/10" :disabled="busy"
                          :title="t('admin.featured.makeAppearanceLevelOneLevel', { m: m.name })" :aria-label="t('admin.featured.makeAppearanceLevelOneLevel', { m: m.name })" :data-testid="`crowd-later-${m.id}`"
                          @click.stop="laterOne(m.id, m.name)"><svg viewBox="0 0 24 24" class="size-4" aria-hidden="true"><g fill="#f59e0b"><rect x="7" y="1" width="10" height="2.4" /><rect x="7" y="5" width="10" height="2.4" /><path d="M7 9h10v5.5h5L12 23 2 14.5h5z" /></g></svg></button>
                </span>
                </template>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </details>

    <!-- 一筆一筆的問題（看不到、延後、沒有作用）：點序號或整列，地圖移過去；名稱打開修改 -->
    <details v-for="it in ITEM_ISSUES" :key="it.kind" class="flex flex-col" :data-testid="`issue-${it.kind}`">
      <summary class="mb-1 cursor-pointer font-semibold" :data-testid="`issue-${it.kind}-title`">
        {{ t('admin.featured.total', { title: it.title, kind: issues.find((s) => s.kind === it.kind)?.n ?? 0 }) }}</summary>
      <p class="mb-1 rounded bg-base-content/15 px-2 py-1 text-xs text-base-content" :data-testid="`issue-${it.kind}-hint`">{{ it.hint }}</p>
      <p v-if="!issueItems[it.kind].length" class="px-1 text-base-content/70">{{ t('admin.featured.none') }}</p>
      <table v-else class="grid-table w-full table-fixed" :data-testid="`issue-${it.kind}-table`">
        <thead>
          <tr>
            <th class="w-10">{{ t('admin.featured.no') }}</th><th>{{ t('admin.featured.landmark') }}</th><th class="w-[4.75rem] whitespace-nowrap">{{ t('admin.density.appearanceLevel') }}</th><th class="w-[4.75rem] whitespace-nowrap">{{ t('admin.density.nameLevel') }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="(f, i) in issueItems[it.kind]" :key="f.featureId" class="cursor-pointer"
              :class="issueAt === f.featureId ? 'row-selected font-semibold' : ''" :aria-selected="issueAt === f.featureId"
              :data-testid="`issue-${it.kind}-${i}`" @click="showIssueItem(f)">
            <td class="seq"><button type="button" :title="t('admin.featured.moveMapItem', { i: i + 1 })" @click.stop="showIssueItem(f)">{{ i + 1 }}</button></td>
            <td>
              <span class="flex min-w-0 items-center justify-center">
                <a href="#" class="min-w-0 truncate text-primary underline" :title="f.name ?? `#${f.featureId}`" @click.stop.prevent="startEdit(f)">{{ f.name ?? `#${f.featureId}` }}</a>
              </span>
            </td>
            <td :title="t('admin.featured.setCategory', { minZoom: f.minZoom ?? t('admin.featured.default'), defaultMinZoom: f.defaultMinZoom ?? '—', densityMaxZoom: f.densityMaxZoom != null ? t('admin.featured.latestDensity2', { densityMaxZoom: f.densityMaxZoom }) : '' })">z{{ f.minZoom ?? f.defaultMinZoom ?? '—' }}</td>
            <td :title="t('admin.featured.setCategory2', { labelMinZoom: f.labelMinZoom ?? t('admin.featured.default'), defaultLabelMinZoom: f.defaultLabelMinZoom ?? '—', densityLabelMaxZoom: f.densityLabelMaxZoom != null ? t('admin.featured.latestDensity3', { densityLabelMaxZoom: f.densityLabelMaxZoom }) : '' })">z{{ f.labelMinZoom ?? f.defaultLabelMinZoom ?? '—' }}</td>
          </tr>
        </tbody>
      </table>
    </details>
  </aside>
  </section>
</template>

<style scoped>
/* 右側欄的表格（使用者 2026-11-18 給的參考圖）：格線、內容置中、標題列藍底白字、序號欄淺藍底。
   標題列的藍比參考圖稍深，白字對比才夠（WCAG 4.5） */
.grid-table {
  border-collapse: collapse;
}
.grid-table th,
.grid-table td {
  border: 1px solid #c5d5e8;
  padding: 0.2rem 0.3rem;
  text-align: center;
}
.grid-table th {
  background-color: #2f6fb7;
  border-color: #2a62a3;
  color: #fff;
  font-weight: 600;
}
.grid-table td.seq {
  background-color: #dbe8f7;
}
/* 選中的列不套移過的底色（否則淡底配白字，內容全看不到） */
.grid-table tbody tr:not(.row-selected):hover > td:not(.seq) {
  background-color: #eef4fb;
}
/* 選中的列（整列填滿、對比強一點）：同 .btn-solid，主色壓暗當底、白字；序號欄、列裡的連結也一樣 */
.grid-table tr.row-selected > td {
  background-color: var(--color-primary);
  background-color: oklch(from var(--color-primary) min(l, 0.5) c h);
  color: #fff;
}
.row-selected a {
  color: inherit;
}
</style>
