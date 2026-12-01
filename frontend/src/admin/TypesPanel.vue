<script setup lang="ts">
// 分類管理（後台第 2 階段；決策紀錄第 19 條補充）。0031 起管整棵分類樹（七個主要分類），上下層只看 parentCode。
// 使用者決定（2026-10-13）：不提供單獨的「停用」。整理分類用四種明確的動作：
//   合併到…（舊名稱變成目的分類的搜尋關鍵字）、拆分（整理中，分批移轉，移空後自動淘汰）、
//   不在地圖上顯示（顯示設定，可還原）、刪除建錯的（沒有任何東西在用時）。
// 規則都在資料庫（0026、0027）；這裡負責顯示與確認。改了會影響地圖的（顯示設定、不顯示、合併、移轉）存檔前先列出影響。
import { t } from '@/shared/i18n'
import { computed, onMounted, reactive, ref, watch } from 'vue'
import {
  ROLE_NAMES, STATE_NAMES, mainsWithoutLayer, styleFitsRole, typeTree,
  type AdminApi, type MergePreview, type StyleRow, type TypeFeature, type TypeRow,
} from './api'
import TypeAttrsPanel from './TypeAttrsPanel.vue'

const props = defineProps<{ api: AdminApi }>()

const types = ref<TypeRow[]>([])
/** 樣式清單（顯示設定選樣式用；0030） */
const styleList = ref<StyleRow[]>([])
const selected = ref<string | null>(null)
const showRetired = ref(false)
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
const confirm = ref<string | null>(null) // 按兩下才執行的動作：'merge' | 'delete' | 'split' | 'move' | 'hide'

// 0072（決策紀錄第 33 條）：還沒有圖層的主要分類，地圖上看不到——樹上與選到時標出來（使用者選「允許但清楚提示」）
const noLayer = ref<Set<string>>(new Set())
const curNoLayer = computed(() => !!cur.value && noLayer.value.has(cur.value.code.split('.')[0]))

const byCode = computed(() => new Map(types.value.map((t) => [t.code, t])))
const cur = computed(() => (selected.value ? byCode.value.get(selected.value) ?? null : null))
const nameOf = (code: string | null) => (code ? byCode.value.get(code)?.nameZh ?? code : '')
const tree = computed(() => typeTree(types.value))
const depth = (code: string) => tree.value.depth(code)
const isLeafLevel = (code: string) => tree.value.isLeafLevel(code)
const isRoot = (code: string) => !byCode.value.get(code)?.parentCode
// 收合（使用者 2026-10-20）：收合的分類底下不列，右邊的數字改成「自己的筆數(含所有下層的合計)」。
// 收合狀態是各人瀏覽器的方便設定（localStorage）；沒存過時全部收合，選到的分類的上層一律展開
const COLLAPSE_KEY = 'fgis.admin.typesCollapsed'
function loadCollapsed(): Set<string> | null {
  try {
    const v = JSON.parse(localStorage.getItem(COLLAPSE_KEY) ?? 'null')
    return Array.isArray(v) ? new Set(v.map(String)) : null
  } catch {
    return null
  }
}
const collapsed = ref<Set<string>>(loadCollapsed() ?? new Set())
let collapseInit = loadCollapsed() === null
function setCollapsed(next: Set<string>) {
  collapsed.value = next
  try {
    localStorage.setItem(COLLAPSE_KEY, JSON.stringify([...next]))
  } catch {
    // 私密視窗等存不了：這次瀏覽照樣能收合
  }
}
function toggleCollapse(code: string) {
  const next = new Set(collapsed.value)
  if (next.has(code)) next.delete(code)
  else next.add(code)
  setCollapsed(next)
}
const collapseAll = () => setCollapsed(new Set(tree.value.ordered.filter((t) => tree.value.hasKids(t.code)).map((t) => t.code)))
const expandAll = () => setCollapsed(new Set())
// 選到的分類（含合併、新增細類後跳過去的）要看得到：上層展開
watch([selected, tree], ([code]) => {
  if (collapseInit && tree.value.ordered.length) {
    collapseInit = false
    collapseAll()
  }
  if (!code) return
  const hidden = tree.value.ancestors(code).filter((a) => collapsed.value.has(a))
  if (hidden.length) setCollapsed(new Set([...collapsed.value].filter((c) => !hidden.includes(c))))
})
const visibleTypes = computed(() => tree.value.shown(collapsed.value).filter((t) => showRetired.value || t.state !== 'retired'))
/** 有沒有（目前會列出來的）下層：已淘汰的不顯示時，只剩淘汰下層的不給收合鈕 */
const hasShownKids = (code: string) => types.value.some((t) => t.parentCode === code && (showRetired.value || t.state !== 'retired'))
const children = (code: string) => types.value.filter((t) => t.parentCode === code && t.state !== 'retired')
/** 可以當目的分類的：使用中、同一個主要分類、不是最上層、不是自己也不是自己的下層 */
const targets = computed(() => {
  const c = cur.value
  if (!c) return []
  const own = tree.value.subtree(c.code)
  const main = c.code.split('.')[0]
  return tree.value.ordered.filter((t) => t.state === 'active' && !own.has(t.code) && t.parentCode && t.code.split('.')[0] === main)
})

async function load(keep = true) {
  try {
    ;[types.value, styleList.value] = await Promise.all([props.api.types(), props.api.styles()])
    // 圖層讀不到時只是不標示，分類照常能管
    noLayer.value = await props.api.mapLayers().then((r) => mainsWithoutLayer(r.mains)).catch(() => new Set<string>())
    if (!keep || !selected.value || !byCode.value.has(selected.value)) selected.value = tree.value.ordered.find((t) => t.parentCode)?.code ?? null
  } catch (e) {
    notice.value = { text: t('admin.types.couldNotLoadCategories', { message: (e as Error).message }), error: true }
  }
}

async function run(text: string, fn: () => Promise<unknown>) {
  busy.value = true
  notice.value = null
  try {
    const r = await fn()
    notice.value = { text: typeof r === 'string' ? r : text, error: false }
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
    confirm.value = null
  }
}

// ---------------------------------------------------------------- 基本資料
const info = reactive({ nameZh: '', nameEn: '', sortOrder: '' as string | number, note: '' })
const child = reactive({ segment: '', nameZh: '', nameEn: '' })
watch(cur, (t) => {
  confirm.value = null
  merge.to = ''
  merge.preview = null
  feats.items = []
  feats.selected = new Set()
  if (!t) return
  info.nameZh = t.nameZh
  info.nameEn = t.nameEn ?? ''
  info.sortOrder = t.sortOrder ?? ''
  info.note = t.note ?? ''
  for (const d of t.display) disp[d.role] = { minZoom: d.minZoom, maxZoom: d.maxZoom, labelMinZoom: d.labelMinZoom ?? '', sortKey: d.sortKey, impact: null }
  for (const d of t.display) dens[d.role] = { min: d.autoMinZoom ?? '', max: d.autoMaxZoom ?? '', label: d.autoLabelMaxZoom ?? '' }
  if (t.state === 'sorting') void loadFeatures()
})

function saveInfo() {
  const ty = cur.value!
  const so = String(info.sortOrder).trim()
  return run(t('admin.types.updated', { nameZh: info.nameZh.trim() }), () =>
    props.api.setTypeInfo(ty.code, { nameZh: info.nameZh, nameEn: info.nameEn.trim() || null, sortOrder: so === '' ? null : Number(so), note: info.note.trim() || null }))
}

function addChild() {
  const ty = cur.value!
  return run('', async () => {
    const code = await props.api.addType({ parent: ty.code, segment: child.segment.trim().toUpperCase(), nameZh: child.nameZh, nameEn: child.nameEn.trim() || null })
    child.segment = ''
    child.nameZh = ''
    child.nameEn = ''
    selected.value = code
    return t('admin.types.addedSubcategoryDisplaySettingsFollow', { code, nameZh: ty.nameZh })
  })
}

// ---------------------------------------------------------------- 顯示設定
type DispForm = { minZoom: number | string; maxZoom: number | string; labelMinZoom: number | string; sortKey: number | string; impact: number | null }
const disp = reactive<Record<string, DispForm>>({})
const num = (v: number | string) => (String(v).trim() === '' ? null : Number(v))
function dispDirty(role: string) {
  const d = cur.value?.display.find((x) => x.role === role)
  const f = disp[role]
  return !!d && !!f && (num(f.minZoom) !== d.minZoom || num(f.maxZoom) !== d.maxZoom || num(f.labelMinZoom) !== d.labelMinZoom || num(f.sortKey) !== d.sortKey)
}
const impactLoading = new Set<string>()
async function previewImpact(role: string) {
  const code = cur.value!.code
  impactLoading.add(`${code}:${role}`)
  try {
    const n = await props.api.displayImpact(code, role)
    if (cur.value?.code === code && disp[role]) disp[role].impact = n
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    impactLoading.delete(`${code}:${role}`)
  }
}
// 改了數字就自動算影響筆數、直接出現儲存鈕（使用者 2026-10-19：原本要先按「看影響幾筆」才出現儲存鈕，以為沒有儲存鈕）。
// 筆數只看這一層管到哪些圖徵，跟改成多少無關，算一次就好
watch(() => (cur.value?.display ?? []).filter((d) => dispDirty(d.role)).map((d) => d.role), (roles) => {
  for (const r of roles) if (disp[r].impact === null && !impactLoading.has(`${cur.value!.code}:${r}`)) void previewImpact(r)
})
function saveDisplay(role: string) {
  if (busy.value || !dispDirty(role)) return
  const f = disp[role]
  return run(t('admin.types.updatedDisplaySettingsMapUpdates', { nameZh: cur.value!.nameZh, role: ROLE_NAMES[role] ?? role }), () =>
    props.api.setTypeDisplay(cur.value!.code, role, { minZoom: Number(f.minZoom), maxZoom: Number(f.maxZoom), labelMinZoom: num(f.labelMinZoom), sortKey: Number(f.sortKey) }))
}
function resetDisplay(role: string) {
  return run(t('admin.types.displaySettingsFollowUpperCategory', { nameZh: cur.value!.nameZh, role: ROLE_NAMES[role] ?? role }), () => props.api.resetTypeDisplay(cur.value!.code, role))
}
// ---------------------------------------------------------------- 依密度的範圍（0095；決策紀錄第 38 條 D2）
type DensForm = { min: number | string; max: number | string; label: number | string }
const dens = reactive<Record<string, DensForm>>({})
const densRows = computed(() => (cur.value?.display ?? []).filter((d) => d.autoMaxZoom != null))
function densDirty(role: string) {
  const d = cur.value?.display.find((x) => x.role === role)
  const f = dens[role]
  return !!d && !!f && (num(f.min) !== (d.autoMinZoom ?? null) || num(f.max) !== (d.autoMaxZoom ?? null) || num(f.label) !== (d.autoLabelMaxZoom ?? null))
}
const densValid = (role: string) => {
  const f = dens[role]
  const v = [num(f.min), num(f.max), num(f.label)]
  return v.every((x) => x !== null && Number.isInteger(x) && x >= 11 && x <= 17) && v[0]! <= v[1]! && v[1]! <= v[2]!
}
function saveDensity(role: string) {
  if (busy.value || !densDirty(role) || !densValid(role)) return
  const f = dens[role]
  return run(t('admin.types.updatedDensityRangeMapUses', { nameZh: cur.value!.nameZh }), () =>
    props.api.setTypeDensity(cur.value!.code, role, { autoMinZoom: num(f.min), autoMaxZoom: num(f.max), autoLabelMaxZoom: num(f.label) }))
}
function resetDensity(role: string) {
  return run(t('admin.types.densityRangeBackDefaultAppearance', { nameZh: cur.value!.nameZh }), () =>
    props.api.setTypeDensity(cur.value!.code, role, { autoMinZoom: null, autoMaxZoom: null, autoLabelMaxZoom: null }))
}

function setStyle(role: string, styleKey: string) {
  if (!styleKey) return
  return run(t('admin.types.nowUsesStyleUsersSee', { nameZh: cur.value!.nameZh, role: ROLE_NAMES[role] ?? role, styleKey }),
    () => props.api.setTypeStyle(cur.value!.code, role, styleKey))
}
function setHidden(hidden: boolean) {
  return run(hidden ? t('admin.types.noLongerShownMapAll', { nameZh: cur.value!.nameZh }) : t('admin.types.shownMapAgain', { nameZh: cur.value!.nameZh }),
    () => props.api.setTypeHidden(cur.value!.code, hidden))
}

// ---------------------------------------------------------------- 合併
const merge = reactive<{ to: string; preview: MergePreview | null }>({ to: '', preview: null })
watch(() => merge.to, async (to) => {
  merge.preview = null
  confirm.value = null
  if (!to || !cur.value) return
  try {
    merge.preview = await props.api.mergePreview(cur.value.code, to)
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  }
})
function doMerge() {
  const from = cur.value!
  const to = merge.to
  return run('', async () => {
    const n = await props.api.mergeType(from.code, to)
    selected.value = to
    return t('admin.types.mergedIntoFeaturesMovedBecame', { nameZh: from.nameZh, to: nameOf(to), n })
  })
}

// ---------------------------------------------------------------- 拆分與移轉
const feats = reactive({ items: [] as TypeFeature[], total: 0, q: '', page: 0, to: '', selected: new Set<number>() })
async function loadFeatures() {
  if (!cur.value) return
  try {
    const r = await props.api.typeFeatures(cur.value.code, { q: feats.q.trim() || null, limit: 50, offset: feats.page * 50 })
    feats.items = r.items
    feats.total = r.total
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  }
}
function toggleFeat(id: number, on: boolean) {
  const s = new Set(feats.selected)
  if (on) s.add(id)
  else s.delete(id)
  feats.selected = s
}
function selectPage(on: boolean) {
  feats.selected = on ? new Set(feats.items.map((f) => f.featureId)) : new Set()
}
function startSplit() {
  return run(t('admin.types.startedSplittingCanNoLonger', { nameZh: cur.value!.nameZh }), async () => {
    await props.api.startSplit(cur.value!.code)
    await loadFeatures()
  })
}
function cancelSplit() {
  return run(t('admin.types.splittingCancelledBackUse', { nameZh: cur.value!.nameZh }), () => props.api.cancelSplit(cur.value!.code))
}
function moveSelected() {
  const from = cur.value!
  const ids = [...feats.selected]
  return run('', async () => {
    const r = await props.api.moveFeatures(from.code, feats.to, ids)
    feats.selected = new Set()
    await loadFeatures()
    return t('admin.types.movedHasLeft', { moved: r.moved, to: nameOf(feats.to), nameZh: from.nameZh, remaining: r.remaining, retired: r.retired ? t('admin.types.nowEmptyRetiredAutomatically') : '' })
  })
}

// ---------------------------------------------------------------- 刪除
const deletable = computed(() => {
  const ty = cur.value
  return !!ty && isLeafLevel(ty.code) && ty.nPrimary + ty.nSecondary === 0 && ty.nMappings === 0 && !children(ty.code).length && !ty.aliases.length
})
function doDelete() {
  const ty = cur.value!
  return run(t('admin.types.deletedCategory', { nameZh: ty.nameZh, code: ty.code }), async () => {
    await props.api.deleteType(ty.code)
    selected.value = ty.parentCode
  })
}

onMounted(() => load(false))
</script>

<template>
  <section class="flex flex-col gap-3 lg:flex-row" data-testid="types-panel">
    <!-- 分類樹 -->
    <div class="flex min-w-72 flex-col gap-1 lg:w-80">
      <div class="flex flex-wrap items-center gap-2 text-sm">
        <label class="flex items-center gap-2"><input v-model="showRetired" type="checkbox" class="checkbox checkbox-xs" />{{ t('admin.types.showRetired') }}</label>
        <span class="ms-auto flex gap-1">
          <button type="button" class="rounded border border-base-content/30 px-2 text-xs" data-testid="types-expand-all" @click="expandAll">{{ t('admin.types.expandAll') }}</button>
          <button type="button" class="rounded border border-base-content/30 px-2 text-xs" data-testid="types-collapse-all" @click="collapseAll">{{ t('admin.types.collapseAll') }}</button>
        </span>
      </div>
      <ul class="max-h-[70vh] overflow-auto rounded border border-base-content/15 text-sm" data-testid="types-tree">
        <li v-for="ty in visibleTypes" :key="ty.code" class="flex items-stretch hover:bg-base-content/10"
            :class="[selected === ty.code ? 'bg-base-content/15 font-semibold' : '', ty.state === 'retired' ? 'text-base-content/50' : '']"
            :style="{ paddingLeft: `${depth(ty.code) * 1}em` }">
          <button v-if="hasShownKids(ty.code)" type="button" class="w-5 shrink-0 text-base-content/70" :aria-expanded="!collapsed.has(ty.code)"
                  :aria-label="`${collapsed.has(ty.code) ? t('admin.types.expand') : t('admin.types.collapse')}${t('common.quoted', { text: ty.nameZh })}`" :data-testid="`type-toggle-${ty.code}`" @click="toggleCollapse(ty.code)">
            {{ collapsed.has(ty.code) ? '▸' : '▾' }}</button>
          <span v-else class="w-5 shrink-0" />
          <button type="button" class="flex min-w-0 flex-1 items-baseline gap-1 py-0.5 pe-2 text-left" :data-testid="`type-${ty.code}`" @click="selected = ty.code">
            <span class="truncate">{{ ty.nameZh }}</span>
            <span v-if="ty.state !== 'active'" class="text-xs text-warning">{{ STATE_NAMES[ty.state] }}</span>
            <span v-if="ty.mapHidden || ty.hiddenBy" class="text-xs text-base-content/60">{{ t('admin.types.hidden') }}</span>
            <span v-if="!ty.parentCode && noLayer.has(ty.code)" class="text-xs text-warning" :data-testid="`type-nolayer-${ty.code}`">{{ t('admin.types.noLayer') }}</span>
            <span class="ms-auto shrink-0 text-xs text-base-content/60" :data-testid="`type-count-${ty.code}`">
              {{ collapsed.has(ty.code) && hasShownKids(ty.code) ? `${ty.nPrimary}(${tree.total(ty.code)})` : ty.nPrimary }}</span>
          </button>
        </li>
      </ul>
      <p class="text-xs text-base-content/60">{{ t('admin.types.numbersRightFeaturesPrimaryCategory') }}</p>
    </div>

    <!-- 選到的分類 -->
    <div v-if="cur" class="flex min-w-0 flex-1 flex-col gap-3" data-testid="type-detail">
      <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="types-notice">{{ notice.text }}</p>
      <h3 class="text-base font-semibold">
        {{ cur.nameZh }} <span class="font-mono text-sm font-normal text-base-content/60">{{ cur.code }}</span>
        <span class="ms-2 text-sm font-normal" :class="cur.state === 'active' ? 'text-success' : 'text-warning'">{{ STATE_NAMES[cur.state] }}</span>
      </h3>
      <p class="text-sm text-base-content/80">
        {{ t('admin.types.primaryCategorySecondaryExternalMappings', { nPrimary: cur.nPrimary, nSecondary: cur.nSecondary, nMappings: cur.nMappings }) }}
        <template v-if="cur.aliases.length">{{ t('admin.types.formerNamesSearchKeywords', { aliases: cur.aliases.join(t('common.listSep')) }) }}</template>
      </p>
      <p v-if="curNoLayer" class="text-sm text-warning" role="note" data-testid="type-nolayer-note">
        {{ t('admin.types.hasNoLayerYetSo', { split: nameOf(cur.code.split('.')[0]) }) }}<a href="#layers" class="underline">{{ t('admin.types.layersTab') }}</a>{{ t('admin.types.addLayerAssign') }}
      </p>

      <!-- 基本資料 -->
      <form v-if="cur.state !== 'retired'" class="flex flex-wrap items-end gap-2 rounded border border-base-content/15 p-3 text-sm" @submit.prevent="saveInfo">
        <h4 class="basis-full font-semibold">{{ t('admin.types.basicDataCodeCannotChanged') }}</h4>
        <label class="flex flex-col">{{ t('query.field.name') }}<input v-model="info.nameZh" class="w-48 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="50" required data-testid="type-name" /></label>
        <label class="flex flex-col">{{ t('edit.feature.englishName') }}<input v-model="info.nameEn" class="w-48 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="100" /></label>
        <label class="flex flex-col">{{ t('admin.codes.order') }}<input v-model="info.sortOrder" type="number" class="w-24 rounded border border-base-content/30 bg-base-100 px-1 py-1" /></label>
        <label class="flex min-w-64 flex-1 flex-col">{{ t('admin.codes.description') }}<input v-model="info.note" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="500" /></label>
        <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="type-info-save">{{ t('edit.save') }}</button>
      </form>

      <!-- 新增細類 -->
      <form v-if="cur.state === 'active'" class="flex flex-wrap items-end gap-2 rounded border border-base-content/15 p-3 text-sm" @submit.prevent="addChild">
        <h4 class="basis-full font-semibold">{{ t('admin.types.addSubcategoryUnder', { nameZh: cur.nameZh }) }}</h4>
        <label class="flex flex-col">{{ t('admin.types.lastPartCodeUppercaseLetters') }}
          <span class="flex items-center gap-1"><span class="font-mono text-base-content/60">{{ cur.code }}.</span>
            <input v-model="child.segment" class="w-28 rounded border border-base-content/30 bg-base-100 px-2 py-1 font-mono uppercase" maxlength="20" required data-testid="child-segment" /></span>
        </label>
        <label class="flex flex-col">{{ t('query.field.name') }}<input v-model="child.nameZh" class="w-48 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="50" required data-testid="child-name" /></label>
        <label class="flex flex-col">{{ t('edit.feature.englishName') }}<input v-model="child.nameEn" class="w-40 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="100" /></label>
        <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="child-add">{{ t('admin.lang.add') }}</button>
        <p class="basis-full text-xs text-base-content/70">{{ t('admin.types.newSubcategoryFollowsDisplaySettings', { nameZh: cur.nameZh }) }}</p>
      </form>

      <!-- 顯示設定 -->
      <div v-if="cur.state !== 'retired'" class="flex flex-col gap-2 rounded border border-base-content/15 p-3 text-sm" data-testid="type-display">
        <h4 class="font-semibold">{{ t('admin.types.displaySettingsMapFollowsChanges') }}</h4>
        <div class="overflow-x-auto">
          <table class="min-w-max">
            <thead>
              <tr class="border-b border-base-content/20 text-left">
                <th class="px-2">{{ t('admin.types.shape') }}</th><th class="px-2">{{ t('admin.density.appearanceLevel') }}</th><th class="px-2">{{ t('admin.types.maximumLevel') }}</th><th class="px-2">{{ t('admin.density.nameLevel') }}</th><th class="px-2">{{ t('admin.types.crowdingOrder') }}</th>
                <th class="px-2">{{ t('admin.types.style') }}</th><th class="px-2">{{ t('admin.density.source') }}</th><th class="px-2"></th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="d in cur.display" :key="d.role" class="border-b border-base-content/10" :data-testid="`display-${d.role}`">
                <td class="px-2">{{ ROLE_NAMES[d.role] ?? d.role }}</td>
                <td class="px-2"><input v-model="disp[d.role].minZoom" type="number" min="0" max="24" class="w-16 rounded border border-base-content/30 bg-base-100 px-1" :data-testid="`disp-min-${d.role}`" @keydown.enter="saveDisplay(d.role)" /></td>
                <td class="px-2"><input v-model="disp[d.role].maxZoom" type="number" min="0" max="24" class="w-16 rounded border border-base-content/30 bg-base-100 px-1" @keydown.enter="saveDisplay(d.role)" /></td>
                <td class="px-2"><input v-model="disp[d.role].labelMinZoom" type="number" min="0" max="24" class="w-16 rounded border border-base-content/30 bg-base-100 px-1" @keydown.enter="saveDisplay(d.role)" /></td>
                <td class="px-2"><input v-model="disp[d.role].sortKey" type="number" class="w-20 rounded border border-base-content/30 bg-base-100 px-1" @keydown.enter="saveDisplay(d.role)" /></td>
                <td class="px-2">
                  <select :value="d.styleKey ?? ''" class="rounded border border-base-content/30 bg-base-100 px-1" :disabled="busy"
                          :data-testid="`style-${d.role}`" @change="setStyle(d.role, ($event.target as HTMLSelectElement).value)">
                    <option v-for="st in styleList.filter((x) => styleFitsRole(x.kind, d.role))" :key="st.styleKey" :value="st.styleKey">{{ st.styleKey }}</option>
                  </select>
                </td>
                <td class="px-2">{{ d.own ? t('admin.types.ownSetting') : t('admin.types.follows', { definedAt: nameOf(d.definedAt) }) }}</td>
                <td class="px-2">
                  <div class="flex flex-wrap items-center gap-1">
                    <template v-if="dispDirty(d.role)">
                      <button type="button" class="btn-solid rounded px-2" :disabled="busy" :data-testid="`disp-save-${d.role}`" @click="saveDisplay(d.role)">
                        {{ d.own ? t('edit.save') : t('admin.types.makeOwnSettingSave') }}</button>
                      <span class="text-xs" :data-testid="`impact-${d.role}`">{{ disp[d.role].impact === null ? t('admin.types.countingAffectedFeatures') : t('admin.types.affectsMap', { impact: disp[d.role].impact }) }}</span>
                    </template>
                    <button v-if="d.own && !isRoot(cur.code)" type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="resetDisplay(d.role)">{{ t('admin.types.followUpperCategoryAgain') }}</button>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <p class="text-xs text-base-content/70">{{ t('admin.types.whenNumberChangedSaveAppears') }}</p>
        <div v-if="densRows.length" class="flex flex-col gap-1 border-t border-base-content/15 pt-2" data-testid="type-density">
          <h5 class="font-semibold">{{ t('admin.types.densityRangeUsedWhenDensity') }}</h5>
          <p class="text-xs text-base-content/70">
            {{ t('admin.types.outlyingAreasCanAppearEarly') }}
          </p>
          <table class="min-w-max">
            <thead>
              <tr class="border-b border-base-content/20 text-left">
                <th class="px-2">{{ t('admin.types.shape') }}</th><th class="px-2">{{ t('admin.types.earliestLevel') }}</th><th class="px-2">{{ t('admin.types.latestLevel') }}</th><th class="px-2">{{ t('admin.types.latestNameLevel') }}</th><th class="px-2"></th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="d in densRows" :key="d.role" class="border-b border-base-content/10" :data-testid="`density-${d.role}`">
                <td class="px-2">{{ ROLE_NAMES[d.role] ?? d.role }}</td>
                <td class="px-2"><input v-model="dens[d.role].min" type="number" min="11" max="17" class="w-16 rounded border border-base-content/30 bg-base-100 px-1" :data-testid="`dens-min-${d.role}`" @keydown.enter="saveDensity(d.role)" /></td>
                <td class="px-2"><input v-model="dens[d.role].max" type="number" min="11" max="17" class="w-16 rounded border border-base-content/30 bg-base-100 px-1" :data-testid="`dens-max-${d.role}`" @keydown.enter="saveDensity(d.role)" /></td>
                <td class="px-2"><input v-model="dens[d.role].label" type="number" min="11" max="17" class="w-16 rounded border border-base-content/30 bg-base-100 px-1" :data-testid="`dens-label-${d.role}`" @keydown.enter="saveDensity(d.role)" /></td>
                <td class="px-2">
                  <div class="flex flex-wrap items-center gap-1">
                    <template v-if="densDirty(d.role)">
                      <button type="button" class="btn-solid rounded px-2" :disabled="busy || !densValid(d.role)" :data-testid="`dens-save-${d.role}`" @click="saveDensity(d.role)">
                        {{ d.own ? t('edit.save') : t('admin.types.makeOwnSettingSave') }}</button>
                      <span v-if="!densValid(d.role)" class="text-xs text-error">{{ t('admin.types.must1117EarliestLatest') }}</span>
                    </template>
                    <button type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" :data-testid="`dens-reset-${d.role}`"
                            @click="resetDensity(d.role)">{{ t('admin.types.backDefault') }}</button>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
          <p class="text-xs text-base-content/70">{{ t('admin.types.afterChangingPreviewRecomputeFull') }}</p>
        </div>
        <div class="flex flex-wrap items-center gap-2" data-testid="type-hidden">
          <template v-if="cur.hiddenBy">{{ t('admin.types.upperCategorySetNotShown', { hiddenBy: nameOf(cur.hiddenBy) }) }}</template>
          <template v-else-if="cur.mapHidden">
            <span class="text-warning">{{ t('admin.types.categoryIncludingSubcategoriesCurrentlyN') }}</span>{{ t('admin.types.dataStatusHistoryAllKept') }}
            <button type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" data-testid="type-show" @click="setHidden(false)">{{ t('admin.types.showAgain') }}</button>
          </template>
          <template v-else-if="!isRoot(cur.code)">
            <button v-if="confirm !== 'hide'" type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="confirm = 'hide'">{{ t('admin.types.hideMap') }}</button>
            <template v-else>
              <span>{{ t('admin.types.categorySubcategoriesPrimaryCategoryWill', { nPrimary: cur.nPrimary }) }}</span>
              <button type="button" class="rounded border border-warning px-2" :disabled="busy" data-testid="type-hide" @click="setHidden(true)">{{ t('admin.types.confirmHide') }}</button>
              <button type="button" class="px-2 underline" @click="confirm = null">{{ t('common.cancel') }}</button>
            </template>
          </template>
        </div>
      </div>

      <!-- 屬性欄位（0043；決策紀錄第 20 條）：路徑上的欄位，自己的可以增刪改 -->
      <TypeAttrsPanel :api="api" :type="cur" @select-type="(c) => (selected = c)" />

      <!-- 整理分類：合併、拆分、刪除（最上層與大類不行） -->
      <div v-if="cur.state !== 'retired' && isLeafLevel(cur.code)" class="flex flex-col gap-3 rounded border border-base-content/15 p-3 text-sm" data-testid="type-tidy">
        <h4 class="font-semibold">{{ t('admin.types.reorganizeCategories') }}</h4>

        <div v-if="cur.state === 'active'" class="flex flex-col gap-1">
          <span class="font-semibold">{{ t('admin.types.mergeIntoAnotherCategory') }}</span>
          <span class="text-xs text-base-content/70">{{ t('admin.types.eGMergingInternetCaf', { nameZh: cur.nameZh }) }}</span>
          <div class="flex flex-wrap items-center gap-2">
            <select v-model="merge.to" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="merge-to">
              <option value="">{{ t('admin.types.chooseTargetCategory') }}</option>
              <option v-for="ty in targets" :key="ty.code" :value="ty.code">{{ '　'.repeat(depth(ty.code) - 1) }}{{ ty.nameZh }}</option>
            </select>
          </div>
          <div v-if="merge.preview" class="rounded bg-base-content/5 p-2" data-testid="merge-preview">
            {{ t('admin.types.willMovePrimaryCategorySecondary', { primary: merge.preview.primary, secondary: merge.preview.secondary, both: merge.preview.both, mappings: merge.preview.mappings }) }}
            <p v-if="merge.preview.geomConflicts" class="text-error">{{ t('admin.types.haveShapesTargetCategoryDoes', { geomConflicts: merge.preview.geomConflicts }) }}</p>
            <p v-for="p in merge.preview.problems" :key="p" class="text-error">{{ p }}</p>
            <template v-if="!merge.preview.problems.length && !merge.preview.geomConflicts">
              <button v-if="confirm !== 'merge'" type="button" class="mt-1 rounded border border-base-content/30 px-2" @click="confirm = 'merge'">{{ t('admin.types.merge') }}</button>
              <button v-else type="button" class="mt-1 rounded border border-error px-2 text-error" :disabled="busy" data-testid="merge-do" @click="doMerge">
                {{ t('admin.types.confirmMergingInto', { nameZh: cur.nameZh, to: nameOf(merge.to) }) }}</button>
            </template>
          </div>
        </div>

        <div class="flex flex-col gap-1">
          <span class="font-semibold">{{ cur.state === 'sorting' ? t('admin.types.splittingMoveFeaturesNewSubcategories') : t('admin.types.splitMoveSomeFeaturesAnother') }}</span>
          <template v-if="cur.state === 'active'">
            <span class="text-xs text-base-content/70">{{ t('admin.types.eGSplittingHospitalsInto') }}</span>
            <div class="flex gap-2">
              <button v-if="confirm !== 'split'" type="button" class="rounded border border-base-content/30 px-2" @click="confirm = 'split'">{{ t('admin.types.startSplitting') }}</button>
              <button v-else type="button" class="rounded border border-warning px-2" :disabled="busy" data-testid="split-start" @click="startSplit">{{ t('admin.types.confirmStartSplittingCategoryCan') }}</button>
              <button type="button" class="rounded border border-base-content/30 px-2" @click="loadFeatures">{{ t('admin.types.listFeaturesOnlyMoveSome') }}</button>
            </div>
          </template>
          <button v-else type="button" class="self-start rounded border border-base-content/30 px-2" :disabled="busy" @click="cancelSplit">{{ t('admin.types.cancelSplittingBackUse') }}</button>

          <div v-if="feats.items.length || cur.state === 'sorting'" class="flex flex-col gap-2" data-testid="type-features">
            <div class="flex flex-wrap items-center gap-2">
              <input v-model="feats.q" class="w-40 rounded border border-base-content/30 bg-base-100 px-2 py-1" :placeholder="t('admin.featured.partName')" @change="feats.page = 0; loadFeatures()" />
              <span>{{ t('admin.types.totalSelected', { total: feats.total, selected: feats.selected.size }) }}</span>
              <select v-model="feats.to" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="move-to">
                <option value="">{{ t('admin.types.move') }}</option>
                <option v-for="ty in targets" :key="ty.code" :value="ty.code">{{ '　'.repeat(depth(ty.code) - 1) }}{{ ty.nameZh }}</option>
              </select>
              <button type="button" class="btn-solid rounded px-2" :disabled="busy || !feats.to || !feats.selected.size" data-testid="move-do" @click="moveSelected">
                {{ t('admin.types.moveSelected', { selected: feats.selected.size }) }}</button>
            </div>
            <table class="min-w-max">
              <thead>
                <tr class="border-b border-base-content/20 text-left">
                  <th class="px-2"><input type="checkbox" class="checkbox checkbox-xs" @change="selectPage(($event.target as HTMLInputElement).checked)" /></th>
                  <th class="px-2">{{ t('query.field.name') }}</th><th class="px-2">{{ t('admin.featured.area') }}</th><th class="px-2">{{ t('admin.types.category') }}</th><th class="px-2">{{ t('admin.types.otherCategoriesReference') }}</th><th class="px-2">{{ t('filter.status') }}</th>
                </tr>
              </thead>
              <tbody>
                <tr v-for="f in feats.items" :key="f.featureId" class="border-b border-base-content/10" :data-testid="`tf-${f.featureId}`">
                  <td class="px-2"><input type="checkbox" class="checkbox checkbox-xs" :checked="feats.selected.has(f.featureId)"
                         @change="toggleFeat(f.featureId, ($event.target as HTMLInputElement).checked)" /></td>
                  <td class="px-2">{{ f.name ?? `#${f.featureId}` }}</td>
                  <td class="px-2">{{ f.townName }}</td>
                  <td class="px-2">{{ f.isPrimary ? t('edit.class.primaryCategory') : t('edit.class.secondaryCategory') }}</td>
                  <td class="px-2">{{ f.otherTypes.join(t('common.listSep')) || '—' }}</td>
                  <td class="px-2">{{ f.status }}</td>
                </tr>
              </tbody>
            </table>
            <div v-if="feats.total > 50" class="flex items-center gap-2">
              <button type="button" class="rounded border border-base-content/30 px-2" :disabled="feats.page === 0" @click="feats.page--; loadFeatures()">{{ t('filter.prev') }}</button>
              <span>{{ t('common.fraction', { a: feats.page + 1, b: Math.ceil(feats.total / 50) }) }}</span>
              <button type="button" class="rounded border border-base-content/30 px-2" :disabled="(feats.page + 1) * 50 >= feats.total" @click="feats.page++; loadFeatures()">{{ t('filter.next') }}</button>
            </div>
          </div>
        </div>
      </div>
      <p v-else-if="cur.state !== 'retired'" class="text-xs text-base-content/70">{{ t('admin.types.topLevelMajorCategoriesCannot') }}</p>

      <!-- 刪除：建錯的，或淘汰後已經沒有任何東西在用的 -->
      <div v-if="isLeafLevel(cur.code)" class="flex flex-col gap-1 rounded border border-base-content/15 p-3 text-sm">
        <span class="font-semibold">{{ t('admin.types.deleteCategory') }}</span>
        <template v-if="deletable">
          <button v-if="confirm !== 'delete'" type="button" class="self-start rounded border border-base-content/30 px-2" @click="confirm = 'delete'">{{ t('edit.feature.delete') }}</button>
          <button v-else type="button" class="self-start rounded border border-error px-2 text-error" :disabled="busy" data-testid="type-delete" @click="doDelete">{{ t('admin.types.confirmDeleting', { nameZh: cur.nameZh }) }}</button>
        </template>
        <span v-else class="text-xs text-base-content/70">{{ t('admin.types.onlyCategoriesNotUsedAny') }}</span>
      </div>
    </div>
  </section>
</template>
