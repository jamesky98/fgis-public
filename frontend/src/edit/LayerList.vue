<script setup lang="ts">
// 編輯頁左側的圖層清單（使用者 2026-10-18，參考 ArcGIS、QGIS）：每一層［顯示］［選取］［吸附］。
// 2026-10-19 使用者要求：次圖層做成收合清單（地標 → 地標點、範圍與區塊；交通、水系 → 線、面），開關到子圖層，
// 群組那一列的開關一次設定底下全部（部分開著時半勾）。
// 2026-10-20 使用者要求：由上而下分三個區塊——臨時圖層、主要圖層（加［透明度］［新增］，每一欄上方全選；
// 最下方是「顯示歇業、已消失」）、底圖（切換底圖）。［新增］取代右側編輯操作的新增按鈕。
// 規則在 layerPanel.ts（隱藏的圖層不能選取、不吸附）；設定存在這台瀏覽器（editSettings.ts 的 Prefs）。
// 勾選框、單選鈕包在 label 裡、不用 id（CLAUDE.md 第七節：同 id 會互相切換）。
// 透明度的拉桿放在那一列下面多出來的一列，不用浮動面板（左側欄會捲動，浮動面板會被裁掉）。
import { t } from '@/shared/i18n'
import { computed, nextTick, onBeforeUnmount, onMounted, ref, type Component } from 'vue'
import { Blend, Contrast, Download, Eye, FilePlus2, Hand, History, MapPin, Magnet, MousePointer2, Palette, PencilLine, Type, X } from '@lucide/vue'
import { BASEMAPS, basemapDef } from '@/shared/map/basemap'
import type { RowKey, Prefs } from './editSettings'
import type { TempRow } from './vectorImport'
import type { ImageRow } from './refImage'
import {
  allState, groupOpen, groupState, groupTransparency, MAIN_GROUPS, setAll, setGroup, setTransparency, snapState, TEMP_GROUPS, toggleSnap, transparencyOf,
  type LayerCol, type LayerGroup, type LayerRow,
} from './layerPanel'

const prefs = defineModel<Prefs>({ required: true })
const showInactive = defineModel<boolean>('showInactive', { required: true })
// extraGroups：通用編輯的新圖層（全面整合 U2；layerPanel.ts 的 genericGroups），排在內建的主要圖層之後
// images：載入的參考影像（3a，決策紀錄第 35 條；臨時圖層）
// selectedTemp：選取中的臨時圖層（影像或讀入的向量檔，一次一個；［對位］作用在選取的影像，3b，決策紀錄第 35 條 2026-11-05 補充「介面」；
// 使用者 2026-11-22：清單選取要所有臨時圖層都適用）。影像、向量檔的編號不會重複（img…、tmp…）
// labelFields：選到的向量檔可以拿來標註的欄位（屬性表目前的欄位，含新增、改名的）
/** 0122 一般編輯拆成四種：tempUse＝讀入（temp_edit 或 temp_export）、tempEdit＝新增空圖層、對位、改圖層、tempExport＝輸出、featExport＝匯出系統圖徵 */
export type LayerPerms = { tempUse: boolean; tempEdit: boolean; tempExport: boolean; featExport: boolean; featEdit?: boolean }
const props = withDefaults(defineProps<{ perms?: LayerPerms; temps?: TempRow[]; extraGroups?: LayerGroup[]; images?: ImageRow[]; selectedTemp?: string | null; tableOpen?: string[]; editingTemp?: string | null; tracing?: boolean; traceTransparency?: number; editOverlay?: boolean; basemapAuto?: boolean; labelFields?: { key: string; name: string }[]; mapMode?: 'pan' | 'select' }>(),
  { perms: () => ({ tempUse: true, tempEdit: true, tempExport: true, featExport: true }), temps: () => [], extraGroups: () => [], images: () => [], selectedTemp: null, tableOpen: () => [], editingTemp: null, tracing: false, traceTransparency: 80, editOverlay: true, basemapAuto: false, labelFields: () => [], mapMode: 'pan' })
const mainGroups = computed(() => [...MAIN_GROUPS, ...props.extraGroups])
const emit = defineEmits<{
  close: []
  'temp-update': [id: string, patch: Partial<Pick<TempRow, 'show' | 'snap' | 'transparency' | 'cadColors'>>]
  'temp-remove': [id: string]
  /** 功能按鈕列的［載入影像］［讀入向量檔］：編輯頁開對話窗 */
  'load-image': []
  'load-vector': []
  /** 新增空的臨時圖層（使用者 2026-11-25：從零開始建立向量檔） */
  'new-blank': []
  'image-update': [id: string, patch: Partial<Pick<ImageRow, 'show' | 'transparency'>>]
  'image-remove': [id: string]
  /** 名稱後的紅色定位鈕：平移縮放到這個圖層的範圍（使用者 2026-11-19） */
  'image-zoom': [id: string]
  'temp-zoom': [id: string]
  /** 屬性表、輸出（向量檔的屬性編輯與輸出，決策紀錄第 43 條） */
  'temp-table': [id: string]
  'temp-export': [id: string]
  'temp-import': [id: string]
  /** 標註欄位（一般向量檔；null＝不標註） */
  'temp-label': [id: string, field: string | null]
  /** 描圖：主要圖層一鍵透明（2026-11-24） */
  tracing: []
  /** 描圖時主要圖層統一的透明度（0～100） */
  'trace-transparency': [value: number]
  /** 編輯圖層的顯示開關（2026-11-24） */
  'edit-overlay': []
  /** 匯出畫面內的系統圖徵（開發期程第 12 項） */
  'export-view': []
  /** 地圖的滑鼠模式：平移／選取（2026-11-25） */
  'map-mode': [mode: 'pan' | 'select']
  /** 鉛筆：右側「編輯對象」切到這個臨時圖層（V2 幾何編輯；同一時間只改一個） */
  'temp-edit': [id: string]
  /** 點臨時圖層的名稱：選取它（影像、向量檔都可以；［對位］作用在選取中的影像） */
  'temp-select': [id: string]
  /** ［對位］：進入對位模式 */
  georef: []
  /** 影像資訊的［輸出影像…］：重新取樣輸出成附世界檔的影像 */
  'image-export': [id: string]
}>()
const selected = computed(() => props.images.find((m) => m.id === props.selectedTemp) ?? null)
const selectedVector = computed(() => props.temps.find((t) => t.id === props.selectedTemp) ?? null)
/** 選取的向量檔那個檔有幾個圖層（對位以整個檔為單位，3c2） */
const fileLayers = computed(() => props.temps.filter((t) => t.fileId === selectedVector.value?.fileId).length)
const georefTitle = computed(() => (selected.value
  ? t('edit.layers.georeferenceControlPoints', { title: selected.value.title, located: selected.value.located ? t('edit.layers.alreadyHasPositionControlPoints') : '' })
  : selectedVector.value ? t('edit.layers.georeferenceControlPointsWholeFile', { fileName: selectedVector.value.fileName, fileLayers: fileLayers.value > 1 ? t('edit.layers.sLayers', { fileLayers: fileLayers.value }) : '', located: selectedVector.value.located ? '' : t('edit.layers.noPositionYet') })
    : props.images.length ? t('edit.layers.firstClickImageSName') : t('edit.layers.firstLoadImageLoadImage')))
const isPicked = (id: string) => id === props.selectedTemp
const pickedTitle = computed(() => selected.value?.title ?? selectedVector.value?.title ?? '')
/** 標註欄位的下拉選單開著嗎（換選別的圖層照舊開著） */
const labelOpen = ref(false)

const openTempTr = ref<string | null>(null)
const openImageTr = ref<string | null>(null)

// 臨時圖層（參考影像、讀入的向量檔）的資訊視窗（使用者 2026-11-18：名稱後面的圓圈驚嘆號按下才顯示，黃色便利貼）。
// 左側欄會捲動、會裁掉浮動面板，所以 teleport 到 body、用按鈕的位置定位；點視窗外、按 Esc、捲動或改視窗大小就關
const INFO_W = 288
// 區塊標題後的圓圈驚嘆號（使用者 2026-11-22：區塊下方的說明文字太占版面，改成按下才顯示，不是滑鼠移過顯示）也用同一個視窗（kind＝help、id＝區塊）
type InfoKind = 'image' | 'temp' | 'help'
const info = ref<{ kind: InfoKind; id: string; top: number; left: number } | null>(null)
const infoImage = computed(() => (info.value?.kind === 'image' ? props.images.find((m) => m.id === info.value?.id) ?? null : null))
const infoTemp = computed(() => (info.value?.kind === 'temp' ? props.temps.find((m) => m.id === info.value?.id) ?? null : null))
const helpOpen = computed(() => (info.value?.kind === 'help' ? info.value.id : null))
const HELP_TITLE: Record<string, string> = { temp: t('edit.layers.temporaryLayers'), main: t('edit.layers.mainLayers') }
const infoOpen = (kind: InfoKind, id: string) => info.value?.kind === kind && info.value.id === id
function toggleInfo(kind: InfoKind, id: string, e: MouseEvent) {
  if (infoOpen(kind, id)) { info.value = null; return }
  const r = (e.currentTarget as HTMLElement).getBoundingClientRect()
  info.value = {
    kind,
    id,
    top: Math.max(8, Math.min(r.top, window.innerHeight - 220)),
    left: Math.max(8, Math.min(r.right + 6, window.innerWidth - INFO_W - 8)),
  }
}
const closeImageInfo = () => (info.value = null)
/** 影像資訊的［輸出影像…］：先關掉便利貼（它疊在對話窗上面），再開輸出對話窗 */
function exportImage(id: string) {
  closeImageInfo()
  emit('image-export', id)
}
function onDocPointer(e: PointerEvent) {
  if (info.value && !(e.target as Element | null)?.closest?.('[data-image-info]')) closeImageInfo()
}
const onDocKey = (e: KeyboardEvent) => e.key === 'Escape' && closeImageInfo()
onMounted(() => {
  document.addEventListener('pointerdown', onDocPointer, true)
  document.addEventListener('keydown', onDocKey)
  window.addEventListener('scroll', closeImageInfo, true)
  window.addEventListener('resize', closeImageInfo)
})
onBeforeUnmount(() => {
  document.removeEventListener('pointerdown', onDocPointer, true)
  document.removeEventListener('keydown', onDocKey)
  window.removeEventListener('scroll', closeImageInfo, true)
  window.removeEventListener('resize', closeImageInfo)
})
const fmtMb = (n: number) => `${(n / 1024 / 1024).toFixed(1)} MB`

// 移除臨時圖層（影像、讀入的向量檔）前先問（使用者 2026-11-18：按 ✕ 直接就移除了）。兩種都不存在系統裡，移除後要重新讀；
// 不用 window.confirm（樣式不一致，瀏覽器自動化也測不到），預設焦點放在［取消］
const removeAsk = ref<{ kind: 'image' | 'temp'; id: string; title: string } | null>(null)
const removeCancelBtn = ref<HTMLButtonElement | null>(null)
async function askRemove(kind: 'image' | 'temp', id: string, title: string) {
  removeAsk.value = { kind, id, title }
  await nextTick()
  removeCancelBtn.value?.focus()
}
function confirmRemove() {
  const m = removeAsk.value
  removeAsk.value = null
  if (m?.kind === 'image') emit('image-remove', m.id)
  else if (m) emit('temp-remove', m.id)
}

const COLS: { key: LayerCol; title: string }[] = [
  { key: 'show', title: t('edit.layers.show') },
  { key: 'select', title: t('edit.layers.select') },
  { key: 'snap', title: t('edit.layers.snap') },
]
const onSnap = (r: LayerRow, e: Event) => toggleSnap(prefs.value, r, (e.target as HTMLInputElement).checked)
const onGroup = (g: LayerGroup, col: LayerCol, e: Event) => setGroup(prefs.value, g, col, (e.target as HTMLInputElement).checked)
/** 表頭的全選鈕（2026-11-24 改成圖示）：滑鼠提示寫目前是全選、全不選還是部分 */
const COL_ICON: Record<LayerCol, Component> = { show: Eye, select: MousePointer2, snap: Magnet }
function allTitle(c: { key: LayerCol; title: string }): string {
  const st = allState(prefs.value, c.key, mainGroups.value)
  return t('edit.layers.allToggle', { title: c.title, state: st.on ? t('edit.layers.stateAll') : st.mixed ? t('edit.layers.stateSome') : t('edit.layers.stateNone') })
}
const toggleOpen = (g: LayerGroup) => (prefs.value.layerOpen = { ...prefs.value.layerOpen, [g.key]: !groupOpen(prefs.value, g) })

/** 底圖沒設透明度時，用那種底圖的預設不透明度換算 */
const basemapDefault = computed(() => Math.round((1 - basemapDef(prefs.value.basemapKey).opacity) * 100))
/** 正在調透明度的那一列（列的 key，或群組的 `g:<key>`） */
const openTr = ref<string | null>(null)
const toggleTr = (k: string) => (openTr.value = openTr.value === k ? null : k)
const rowTr = (k: RowKey) => transparencyOf(prefs.value, k, basemapDefault.value)
const setTr = (keys: RowKey[], e: Event) => setTransparency(prefs.value, keys, Number((e.target as HTMLInputElement).value))
const groupTr = (g: LayerGroup) => groupTransparency(prefs.value, g)
const trLabel = (v: number | null) => (v === null ? t('edit.layers.mixed') : `${v}%`)

/** 三個區塊可收合到只剩標題（使用者 2026-10-20）；記在 layerOpen（`block:<key>`），沒按過是展開 */
type BlockKey = 'temp' | 'main' | 'base'
const blockOpen = (k: BlockKey) => prefs.value.layerOpen[`block:${k}`] ?? true
const toggleBlock = (k: BlockKey) => (prefs.value.layerOpen = { ...prefs.value.layerOpen, [`block:${k}`]: !blockOpen(k) })

</script>

<template>
  <!-- 版面（使用者 2026-11-23）：上方標題＋功能按鈕固定，只有下面的圖層清單捲動（外層 aside 不捲） -->
  <div class="flex min-h-0 flex-1 flex-col text-sm" data-testid="layer-list">
    <!-- 功能按鈕列（決策紀錄第 35 條 2026-11-05 補充「介面」第 1 點）：［對位］作用在臨時圖層裡選取中的影像（3b）。
         2026-11-23 改成圖示按鈕，功能說明在提示文字（同對位側欄），和標題、收起鈕排在同一列 -->
    <!-- 標題與收起鈕一列、功能按鈕換到下一列（使用者 2026-11-25：多了［新增空圖層］後擠在一起，「圖層」被擠成一字一行） -->
    <div class="flex shrink-0 flex-col gap-1.5 border-b border-base-content/15 px-3 py-2" data-testid="layer-head">
      <div class="flex items-center">
        <h2 class="whitespace-nowrap font-semibold">{{ t('browse.layers') }}</h2>
        <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :aria-label="t('edit.layers.collapseLayerList')" :title="t('edit.layers.collapseLayerList')" data-testid="layers-close" @click="emit('close')">«</button>
      </div>
      <div class="flex flex-wrap gap-1" role="toolbar" :aria-label="t('edit.layers.tools')" data-testid="layer-tools">
        <button v-if="perms.tempUse" type="button" class="ib" :title="t('edit.layers.loadImageReferenceImageYou')" :aria-label="t('edit.layers.loadImage')"
                data-testid="tool-load-image" @click="emit('load-image')">
          <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="4" width="18" height="16" rx="2" /><circle cx="8.5" cy="9.5" r="1.5" /><path d="M21 15.5l-5-5L6 20" /></svg>
        </button>
        <!-- 讀入向量檔（使用者 2026-11-19：照載入影像改成按鈕＋對話窗；原本在臨時圖層清單下方的表單收進對話窗） -->
        <button v-if="perms.tempUse" type="button" class="ib" :title="t('edit.layers.readVectorFileShapefileDxf')" :aria-label="t('edit.layers.readVectorFile')"
                data-testid="tool-load-vector" @click="emit('load-vector')">
          <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 18l5-10 5 6 4-8" /><rect x="3" y="16" width="4" height="4" fill="currentColor" stroke="none" /><rect x="8" y="6" width="4" height="4" fill="currentColor" stroke="none" /><rect x="13" y="12" width="4" height="4" fill="currentColor" stroke="none" /><rect x="17" y="4" width="4" height="4" fill="currentColor" stroke="none" /></svg>
        </button>
        <button v-if="perms.tempEdit" type="button" class="ib" :title="t('edit.blank.toolTip')" :aria-label="t('edit.blank.title')" data-testid="tool-new-blank" @click="emit('new-blank')">
          <FilePlus2 :size="17" aria-hidden="true" />
        </button>
        <!-- 從零建立的空圖層本來就是 TWD97 TM2，沒有要對位的原檔 -->
        <button v-if="perms.tempEdit" type="button" class="ib" :disabled="(!selected && !selectedVector) || !!(!selected && selectedVector?.blank)" :title="t('edit.layers.georeference', { georefTitle })" :aria-label="t('edit.layers.georeference2')"
                data-testid="tool-georef" @click="emit('georef')">
          <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 21s-6.5-5.6-6.5-11a6.5 6.5 0 0 1 13 0c0 5.4-6.5 11-6.5 11z" /><circle cx="12" cy="10" r="2.2" /></svg>
        </button>
        <!-- 我的定位檔（0105）2026-11-24 搬到頁首的帳號選單（使用者要求） -->
        <span class="mx-0.5 w-px self-stretch bg-base-content/20" aria-hidden="true"></span>
        <!-- 地圖的滑鼠模式（使用者 2026-11-25）：手抓＝平移（預設）、箭頭＝選取（直接拖曳是框選臨時圖層）；單點兩種模式都照樣選圖徵。
             描圖搬到臨時圖層的功能列、編輯圖層搬到主要圖層的功能列 -->
        <div class="flex gap-0.5" role="radiogroup" :aria-label="t('edit.layers.mapMode')">
          <button type="button" role="radio" class="ib" :class="{ 'ib-solid': mapMode === 'pan' }" :aria-checked="mapMode === 'pan'"
                  :title="t('edit.layers.panModeTip')" :aria-label="t('edit.layers.panMode')" data-testid="tool-pan" @click="emit('map-mode', 'pan')"><Hand :size="17" aria-hidden="true" /></button>
          <button type="button" role="radio" class="ib" :class="{ 'ib-solid': mapMode === 'select' }" :aria-checked="mapMode === 'select'"
                  :title="t('edit.layers.selectModeTip')" :aria-label="t('edit.layers.selectMode')" data-testid="tool-select" @click="emit('map-mode', 'select')"><MousePointer2 :size="17" aria-hidden="true" /></button>
        </div>
      </div>
    </div>

    <!-- 圖層清單：只有這一區捲動（min-h-0：在直欄 flex 裡才縮得下、出現捲軸） -->
    <div class="flex min-h-0 flex-1 flex-col gap-3 overflow-y-auto p-3 [scrollbar-gutter:stable]" data-testid="layer-scroll">

    <!-- 第 1 區塊：臨時圖層（只在這次編輯） -->
    <section class="flex flex-col gap-1" :aria-label="t('edit.layers.temporaryLayers')" data-testid="block-temp">
      <!-- 區塊標題（使用者 2026-11-22：原本 text-xs 太小）＋說明鈕 -->
      <div class="flex items-center gap-1">
        <h3 class="block-title">
          <button type="button" class="flex items-center gap-1" :aria-expanded="blockOpen('temp')" data-testid="block-toggle-temp" @click="toggleBlock('temp')">
            <span aria-hidden="true" class="w-3">{{ blockOpen('temp') ? '▾' : '▸' }}</span>{{ t('edit.layers.temporaryLayers') }}</button>
        </h3>
        <!-- 說明（使用者 2026-11-22：區塊下方的說明太占版面，改成按下才顯示） -->
        <button type="button" data-image-info class="rounded p-0.5 text-base-content/70 hover:bg-base-content/10 hover:text-base-content"
                :class="{ 'bg-base-content/10 text-base-content': infoOpen('help', 'temp') }" :aria-label="t('edit.layers.aboutTemporaryLayers')" :title="t('edit.georef.help')"
                :aria-expanded="infoOpen('help', 'temp')" data-testid="help-temp" @click="toggleInfo('help', 'temp', $event)">
          <svg viewBox="0 0 16 16" class="size-3.5" aria-hidden="true">
            <circle cx="8" cy="8" r="6.8" fill="none" stroke="currentColor" stroke-width="1.4" />
            <path d="M8 4.4v4.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" />
            <circle cx="8" cy="11.6" r="0.95" fill="currentColor" />
          </svg>
        </button>
      </div>
      <div v-if="blockOpen('temp')" class="block-body">
      <!-- 功能列（使用者 2026-11-25「在臨時圖層這個標題下一行，統一放所有的功能按鈕列，選到哪個圖層，功能列的功能就對該圖層作用」）：
           取代每一列名稱下的按鈕。按鈕隨選到的圖層變化（影像、向量檔不同）；沒選的時候提示先點圖層名稱 -->
      <div class="temp-tools" role="toolbar" :aria-label="pickedTitle ? t('edit.layers.tempToolsFor', { title: pickedTitle }) : t('edit.layers.tempTools')" data-testid="temp-tools">
        <!-- 描圖（使用者 2026-11-24；2026-11-25 從圖層標題列搬來）：不看選到哪一層，一律在最前面。開著＝實心，主要圖層統一調成很透明 -->
        <button type="button" class="tb" :class="{ on: tracing }" :aria-pressed="tracing" :title="t('edit.layers.tracingTip')" :aria-label="t('edit.layers.tracing')"
                data-testid="tool-tracing" @click="emit('tracing')"><Contrast :size="15" aria-hidden="true" /></button>
        <span class="mx-0.5 h-4 w-px bg-base-content/20" aria-hidden="true"></span>
        <template v-if="selected">
          <button type="button" data-image-info class="tb" :class="{ on: infoOpen('image', selected.id) }"
                  :aria-label="t('edit.layers.imageInfo', { title: selected.title })" :aria-expanded="infoOpen('image', selected.id)" :title="t('edit.layers.imageInfo2')"
                  :data-testid="`image-info-${selected.id}`" @click="toggleInfo('image', selected.id, $event)">
            <svg viewBox="0 0 16 16" class="size-3.5" aria-hidden="true">
              <circle cx="8" cy="8" r="6.8" fill="none" stroke="currentColor" stroke-width="1.4" />
              <path d="M8 4.4v4.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" />
              <circle cx="8" cy="11.6" r="0.95" fill="currentColor" />
            </svg>
          </button>
          <button v-if="selected.located" type="button" class="tb text-red-600!" :aria-label="t('edit.layers.zoomLayer', { title: selected.title })" :title="t('edit.layers.panZoomImage')"
                  :data-testid="`image-zoom-${selected.id}`" @click="emit('image-zoom', selected.id)"><MapPin :size="15" aria-hidden="true" /></button>
          <button type="button" class="tb" :aria-label="t('edit.layers.remove', { title: selected.title })" :title="t('edit.layers.removeImageOnlySessionLoad')"
                  :data-testid="`image-remove-${selected.id}`" @click="askRemove('image', selected.id, selected.title)"><X :size="15" aria-hidden="true" /></button>
        </template>
        <template v-else-if="selectedVector">
          <button type="button" data-image-info class="tb" :class="{ on: infoOpen('temp', selectedVector.id) }"
                  :aria-label="t('edit.layers.layerInfo', { title: selectedVector.title })" :aria-expanded="infoOpen('temp', selectedVector.id)" :title="t('edit.layers.layerInfo2')"
                  :data-testid="`temp-info-${selectedVector.id}`" @click="toggleInfo('temp', selectedVector.id, $event)">
            <svg viewBox="0 0 16 16" class="size-3.5" aria-hidden="true">
              <circle cx="8" cy="8" r="6.8" fill="none" stroke="currentColor" stroke-width="1.4" />
              <path d="M8 4.4v4.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" />
              <circle cx="8" cy="11.6" r="0.95" fill="currentColor" />
            </svg>
          </button>
          <!-- 定位鈕：0 筆、尚未定位的圖層沒有範圍，不能按 -->
          <button type="button" class="tb text-red-600!" :disabled="!(selectedVector.count > 0 && selectedVector.located)"
                  :aria-label="t('edit.layers.zoomLayer', { title: selectedVector.title })" :title="t('edit.layers.panZoomLayer')"
                  :data-testid="`temp-zoom-${selectedVector.id}`" @click="emit('temp-zoom', selectedVector.id)"><MapPin :size="15" aria-hidden="true" /></button>
          <!-- 鉛筆（V2）：編輯這個圖層的幾何（右側「編輯對象」的捷徑）。還沒對位的不能改（先對位） -->
          <button v-if="perms.tempEdit" type="button" class="tb" :class="{ on: editingTemp === selectedVector.id }" :disabled="!selectedVector.located"
                  :aria-label="t('edit.layers.editLayer', { title: selectedVector.title })" :title="t('edit.layers.editLayerHint')" :aria-pressed="editingTemp === selectedVector.id"
                  :data-testid="`temp-edit-${selectedVector.id}`" @click="emit('temp-edit', selectedVector.id)">
            <svg viewBox="0 0 24 24" class="size-3.5" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 20h4L19 9l-4-4L4 16v4Z" /><path d="M13.5 6.5l4 4" /></svg>
          </button>
          <!-- CAD 顏色（V3）：有 CAD 顏色的檔才有；開著（實心）照每筆的 CAD 顏色畫，關掉整個檔一種顏色 -->
          <button v-if="selectedVector.cadColors !== null" type="button" class="tb" :class="{ on: selectedVector.cadColors }" :aria-pressed="!!selectedVector.cadColors"
                  :aria-label="t('edit.layers.cadColors', { title: selectedVector.title })" :title="t('edit.layers.cadColorsHint')"
                  :data-testid="`temp-cad-${selectedVector.id}`" @click="emit('temp-update', selectedVector.id, { cadColors: !selectedVector.cadColors })"><Palette :size="15" aria-hidden="true" /></button>
          <!-- 標註（使用者 2026-11-25）：一般向量檔選欄位；CAD 檔只標文字的 Text，沒有這顆 -->
          <button v-if="!selectedVector.cad && selectedVector.located" type="button" class="tb" :class="{ on: selectedVector.labelField !== null }" :aria-expanded="labelOpen"
                  :aria-label="t('edit.layers.labelField', { title: selectedVector.title })" :title="t('edit.layers.labelFieldHint')"
                  :data-testid="`temp-label-${selectedVector.id}`" @click="labelOpen = !labelOpen"><Type :size="15" aria-hidden="true" /></button>
          <!-- 屬性表、輸出（決策紀錄第 43 條草圖）：還沒對位的也能看屬性、照原值輸出 -->
          <button type="button" class="tb" :class="{ on: tableOpen.includes(selectedVector.id) }"
                  :aria-label="t('edit.layers.attrTable', { title: selectedVector.title })" :title="t('edit.layers.attrTableHint')" :aria-pressed="tableOpen.includes(selectedVector.id)"
                  :data-testid="`temp-table-${selectedVector.id}`" @click="emit('temp-table', selectedVector.id)">
            <svg viewBox="0 0 24 24" class="size-3.5" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2"><rect x="3" y="4" width="18" height="16" rx="1.5" /><path d="M3 9h18M3 14.5h18M9 9v11" /></svg>
          </button>
          <button v-if="perms.tempExport" type="button" class="tb" :aria-label="t('edit.layers.exportLayer', { title: selectedVector.title })" :title="t('edit.layers.exportHint')"
                  :data-testid="`temp-export-${selectedVector.id}`" @click="emit('temp-export', selectedVector.id)">
            <svg viewBox="0 0 24 24" class="size-3.5" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3v12M7 10l5 5 5-5" /><path d="M4 17v3h16v-3" /></svg>
          </button>
          <!-- 匯入成系統圖徵（0135；決策紀錄第 48 條）：能編輯系統圖徵、有位置的才能匯入 -->
          <button v-if="perms.featEdit && selectedVector.located" type="button" class="tb" :aria-label="t('edit.fimport.button', { title: selectedVector.title })"
                  :title="t('edit.fimport.buttonHint')" :data-testid="`temp-import-${selectedVector.id}`" @click="emit('temp-import', selectedVector.id)">
            <svg viewBox="0 0 24 24" class="size-3.5" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 15V3M7 8l5-5 5 5" /><ellipse cx="12" cy="18" rx="8" ry="3" /></svg>
          </button>
          <button type="button" class="tb" :aria-label="t('edit.layers.remove', { title: selectedVector.title })" :title="t('edit.layers.removeLayerOnlySessionRead')"
                  :data-testid="`temp-remove-${selectedVector.id}`" @click="askRemove('temp', selectedVector.id, selectedVector.title)"><X :size="15" aria-hidden="true" /></button>
        </template>
        <!-- 沒選圖層時不放說明文字（使用者 2026-11-25「這邊不要說明文字」） -->
      </div>
      <!-- 描圖開著：主要圖層統一的透明度（使用者 2026-11-24：「有時候 80% 太淡了，請使用者可以調整」）；記在這台瀏覽器 -->
      <label v-if="tracing" class="flex items-center gap-2 px-1 text-xs" data-testid="trace-row">
        {{ t('edit.layers.traceTransparency') }}
        <input type="range" min="0" max="100" step="5" :value="traceTransparency" class="range range-xs min-w-0 flex-1" :aria-label="t('edit.layers.traceTransparency')"
               data-testid="trace-range" @input="emit('trace-transparency', Number(($event.target as HTMLInputElement).value))" />
        <span class="w-9 text-end tabular-nums">{{ traceTransparency }}%</span>
      </label>
      <!-- 標註欄位（原生下拉選單：不會被捲動區裁掉） -->
      <label v-if="labelOpen && selectedVector && !selectedVector.cad && selectedVector.located" class="flex items-center gap-2 px-1 text-xs" data-testid="temp-label-row">
        {{ t('edit.layers.labelBy') }}
        <select class="select select-xs min-w-0 flex-1" :value="selectedVector.labelField ?? ''" :aria-label="t('edit.layers.labelField', { title: selectedVector.title })"
                :data-testid="`temp-label-select-${selectedVector.id}`" @change="emit('temp-label', selectedVector.id, ($event.target as HTMLSelectElement).value || null)">
          <option value="">{{ t('edit.layers.noLabel') }}</option>
          <option v-for="f in labelFields" :key="f.key" :value="f.key">{{ f.name }}</option>
        </select>
      </label>
      <table class="w-full">
        <thead>
          <tr class="border-b border-base-content/20 text-xs text-base-content/70">
            <th class="py-1 text-start font-normal"><span class="sr-only">{{ t('browse.layer') }}</span></th>
            <!-- 欄名改成圖示（使用者 2026-11-24：縮小圖層欄的寬度）；說明在滑鼠提示 -->
            <th class="w-7 px-0.5 font-normal"><span class="hd-icon" :title="t('edit.layers.show')"><Eye :size="15" aria-hidden="true" /><span class="sr-only">{{ t('edit.layers.show') }}</span></span></th>
            <th class="w-7 px-0.5 font-normal"><span class="hd-icon" :title="t('edit.layers.snap')"><Magnet :size="15" aria-hidden="true" /><span class="sr-only">{{ t('edit.layers.snap') }}</span></span></th>
            <th class="w-11 px-0.5 font-normal"><span class="hd-icon" :title="t('edit.layers.transparency')"><Blend :size="15" aria-hidden="true" /><span class="sr-only">{{ t('edit.layers.transparency') }}</span></span></th>
          </tr>
        </thead>
        <tbody>
          <template v-for="g in TEMP_GROUPS" :key="g.key">
            <template v-for="r in g.rows" :key="r.key">
              <tr class="border-b border-base-content/10" :data-testid="`layer-${r.key}`">
                <td class="py-1 pe-1">{{ r.title }}</td>
                <td class="w-7 px-0.5 text-center">
                  <label class="inline-flex"><input v-model="prefs.layerShow[r.key]" type="checkbox" class="checkbox checkbox-xs" :aria-label="t('edit.layers.show2', { title: r.title })" :data-testid="`show-${r.key}`" /></label>
                </td>
                <td class="w-7 px-0.5 text-center">
                  <label v-if="r.canSnap" class="inline-flex">
                    <input type="checkbox" class="checkbox checkbox-xs" :checked="snapState(prefs, r).on" :disabled="!snapState(prefs, r).enabled"
                           :aria-label="t('edit.layers.snap2', { title: r.title })" :data-testid="`snap-${r.key}`" @change="onSnap(r, $event)" />
                  </label>
                </td>
                <td class="w-11 px-0.5 text-center">
                  <button type="button" class="rounded border border-base-content/30 px-1 text-xs" :aria-expanded="openTr === r.key" :aria-label="t('edit.layers.transparency2', { title: r.title })"
                          :data-testid="`tr-${r.key}`" @click="toggleTr(r.key)">{{ trLabel(rowTr(r.key)) }}</button>
                </td>
              </tr>
              <tr v-if="openTr === r.key" :data-testid="`tr-row-${r.key}`">
                <td colspan="4" class="py-1">
                  <label class="flex items-center gap-2 text-xs">{{ t('edit.layers.transparency') }}
                    <input type="range" min="0" max="100" step="5" :value="rowTr(r.key)" class="range range-xs flex-1" :aria-label="t('edit.layers.transparency2', { title: r.title })"
                           :data-testid="`tr-range-${r.key}`" @input="setTr([r.key], $event)" />
                    <span class="w-9 text-end">{{ rowTr(r.key) }}%</span>
                  </label>
                </td>
              </tr>
            </template>
          </template>
          <!-- 參考影像（3a）：顯示、透明度、移除；沒有坐標的標「尚未定位」（不在主地圖上，等［對位］） -->
          <template v-for="m in props.images" :key="m.id">
            <!-- 選取中的那一列（使用者 2026-11-22：要看得出［對位］會作用在哪一張）：左邊一條主色、底色（名稱字型和其他列一樣；不另放單選鈕） -->
            <tr class="border-b border-base-content/10" :class="{ 'temp-picked': isPicked(m.id) }" :data-testid="`image-${m.id}`">
              <!-- 名稱太長以 … 省略、滑鼠提示完整檔名；影像資訊收在圓圈驚嘆號（使用者 2026-11-18）。
                   max-w-0＋w-full 讓這一格在自動欄寬的表格裡也能截斷 -->
              <td class="w-full max-w-0 py-1 pe-1">
                <!-- 一行名稱（圖示、名稱、⚠）；功能按鈕在區塊標題下的功能列（使用者 2026-11-25） -->
                <div class="flex items-center gap-1">
                  <span class="w-3 shrink-0 text-xs" aria-hidden="true">🖼</span>
                  <span class="flex min-w-0 flex-1 items-center gap-1">
                    <!-- 點名稱選取（［對位］用；使用者 2026-11-19 同意照建議；2026-11-22：不用單選鈕，看選取樣式就好） -->
                    <button type="button" class="min-w-0 truncate text-left"
                            :title="t('edit.layers.clickSelectGeoreferenceWorksSelected', { title: m.title })" :aria-pressed="isPicked(m.id)"
                            :data-testid="`image-title-${m.id}`" @click="emit('temp-select', m.id)">{{ m.title }}</button>
                    <span v-if="!m.located" class="shrink-0 text-warning" :title="t('edit.layers.notGeoreferenced')" :aria-label="t('edit.layers.notGeoreferenced')" :data-testid="`image-unlocated-${m.id}`">⚠</span>
                  </span>
                </div>
              </td>
              <td class="w-7 px-0.5 text-center">
                <label v-if="m.located" class="inline-flex"><input type="checkbox" class="checkbox checkbox-xs" :checked="m.show" :aria-label="t('edit.layers.show2', { title: m.title })" :data-testid="`image-show-${m.id}`"
                                                                   @change="emit('image-update', m.id, { show: ($event.target as HTMLInputElement).checked })" /></label>
                <span v-else class="text-base-content/30" aria-hidden="true">—</span>
              </td>
              <td class="w-7 px-0.5 text-center"><span class="text-base-content/30" aria-hidden="true">—</span></td>
              <td class="w-11 px-0.5 text-center">
                <button v-if="m.located" type="button" class="rounded border border-base-content/30 px-1 text-xs" :aria-expanded="openImageTr === m.id" :aria-label="t('edit.layers.transparency2', { title: m.title })"
                        :data-testid="`image-tr-${m.id}`" @click="openImageTr = openImageTr === m.id ? null : m.id">{{ m.transparency }}%</button>
              </td>
            </tr>
            <tr v-if="openImageTr === m.id">
              <td colspan="4" class="py-1">
                <label class="flex items-center gap-2 text-xs">{{ t('edit.layers.transparency') }}
                  <input type="range" min="0" max="100" step="5" :value="m.transparency" class="range range-xs flex-1" :aria-label="t('edit.layers.transparency2', { title: m.title })"
                         @input="emit('image-update', m.id, { transparency: Number(($event.target as HTMLInputElement).value) })" />
                  <span class="w-9 text-end">{{ m.transparency }}%</span>
                </label>
              </td>
            </tr>
          </template>
          <!-- 讀進來的向量圖層：顯示、吸附（頂點、邊，沿邊描繪也描得到）、透明度、移除 -->
          <template v-for="tl in props.temps" :key="tl.id">
            <tr class="border-b border-base-content/10" :class="{ 'temp-picked': isPicked(tl.id) }" :data-testid="`temp-${tl.id}`">
              <!-- 跟影像一樣（使用者 2026-11-18）：名稱太長以 … 省略、滑鼠提示完整名稱；筆數、坐標系統收在圓圈驚嘆號的便利貼 -->
              <td class="w-full max-w-0 py-1 pe-1">
                <!-- 一行名稱（顏色、名稱、⚠）；功能按鈕在區塊標題下的功能列（使用者 2026-11-25） -->
                <div class="flex items-center gap-1">
                  <!-- 向量檔也可以選取（使用者 2026-11-22：所有臨時圖層都適用）：點名稱，和影像一次只選一個 -->
                  <span class="inline-block h-2 w-3 shrink-0 rounded-sm" :style="{ background: tl.color }" aria-hidden="true"></span>
                  <span class="flex min-w-0 flex-1 items-center gap-1">
                    <button type="button" class="min-w-0 truncate text-left" :title="t('edit.layers.clickSelect', { title: tl.title })" :aria-pressed="isPicked(tl.id)"
                            :data-testid="`temp-title-${tl.id}`" @click="emit('temp-select', tl.id)">{{ tl.title }}</button>
                    <!-- 本地坐標（3c1）：還沒有位置，不在主地圖上，等向量檔對位 -->
                    <span v-if="!tl.located" class="shrink-0 text-warning" :title="t('edit.layers.notGeoreferenced')" :aria-label="t('edit.layers.notGeoreferenced')" :data-testid="`temp-unlocated-${tl.id}`">⚠</span>
                  </span>
                </div>
              </td>
              <!-- 尚未定位的（本地坐標）不在主地圖上：顯示、吸附、透明度都沒有作用，畫成 — -->
              <td class="w-7 px-0.5 text-center">
                <label v-if="tl.located" class="inline-flex"><input type="checkbox" class="checkbox checkbox-xs" :checked="tl.show" :aria-label="t('edit.layers.show2', { title: tl.title })" :data-testid="`temp-show-${tl.id}`"
                                                  @change="emit('temp-update', tl.id, { show: ($event.target as HTMLInputElement).checked })" /></label>
                <span v-else class="text-base-content/30" aria-hidden="true">—</span>
              </td>
              <td class="w-7 px-0.5 text-center">
                <label v-if="tl.located" class="inline-flex"><input type="checkbox" class="checkbox checkbox-xs" :checked="tl.snap && tl.show" :disabled="!tl.show" :aria-label="t('edit.layers.snap2', { title: tl.title })" :data-testid="`temp-snap-${tl.id}`"
                                                  @change="emit('temp-update', tl.id, { snap: ($event.target as HTMLInputElement).checked })" /></label>
                <span v-else class="text-base-content/30" aria-hidden="true">—</span>
              </td>
              <td class="w-11 px-0.5 text-center">
                <button v-if="tl.located" type="button" class="rounded border border-base-content/30 px-1 text-xs" :aria-expanded="openTempTr === tl.id" :aria-label="t('edit.layers.transparency2', { title: tl.title })"
                        :data-testid="`temp-tr-${tl.id}`" @click="openTempTr = openTempTr === tl.id ? null : tl.id">{{ tl.transparency }}%</button>
              </td>
            </tr>
            <tr v-if="openTempTr === tl.id">
              <td colspan="4" class="py-1">
                <label class="flex items-center gap-2 text-xs">{{ t('edit.layers.transparency') }}
                  <input type="range" min="0" max="100" step="5" :value="tl.transparency" class="range range-xs flex-1" :aria-label="t('edit.layers.transparency2', { title: tl.title })"
                         @input="emit('temp-update', tl.id, { transparency: Number(($event.target as HTMLInputElement).value) })" />
                  <span class="w-9 text-end">{{ tl.transparency }}%</span>
                </label>
              </td>
            </tr>
          </template>
        </tbody>
      </table>
      </div>
    </section>

    <!-- 第 2 區塊：主要圖層（圖臺的向量圖磚） -->
    <section class="flex flex-col gap-1" :aria-label="t('edit.layers.mainLayers')" data-testid="block-main">
      <div class="flex items-center gap-1">
        <h3 class="block-title">
          <button type="button" class="flex items-center gap-1" :aria-expanded="blockOpen('main')" data-testid="block-toggle-main" @click="toggleBlock('main')">
            <span aria-hidden="true" class="w-3">{{ blockOpen('main') ? '▾' : '▸' }}</span>{{ t('edit.layers.mainLayers') }}</button>
        </h3>
        <!-- 說明（使用者 2026-11-22：區塊下方的說明太占版面，改成按下才顯示） -->
        <button type="button" data-image-info class="rounded p-0.5 text-base-content/70 hover:bg-base-content/10 hover:text-base-content"
                :class="{ 'bg-base-content/10 text-base-content': infoOpen('help', 'main') }" :aria-label="t('edit.layers.aboutMainLayers')" :title="t('edit.georef.help')"
                :aria-expanded="infoOpen('help', 'main')" data-testid="help-main" @click="toggleInfo('help', 'main', $event)">
          <svg viewBox="0 0 16 16" class="size-3.5" aria-hidden="true">
            <circle cx="8" cy="8" r="6.8" fill="none" stroke="currentColor" stroke-width="1.4" />
            <path d="M8 4.4v4.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" />
            <circle cx="8" cy="11.6" r="0.95" fill="currentColor" />
          </svg>
        </button>
      </div>
      <div v-if="blockOpen('main')" class="block-body">
      <!-- 功能列（使用者 2026-11-25，同臨時圖層）：編輯圖層（從圖層標題列搬來）、顯示歇業與已消失（原本是標題後面的勾選框，改成圖示按鈕）。開著＝實心 -->
      <div class="temp-tools" role="toolbar" :aria-label="t('edit.layers.mainTools')" data-testid="main-tools">
        <button type="button" class="tb" :class="{ on: editOverlay }" :aria-pressed="editOverlay" :title="t('edit.layers.editOverlayTip')" :aria-label="t('edit.layers.editOverlay')"
                data-testid="tool-edit-overlay" @click="emit('edit-overlay')"><PencilLine :size="15" aria-hidden="true" /></button>
        <button type="button" class="tb" :class="{ on: showInactive }" :aria-pressed="showInactive" :title="t('edit.layers.showClosedGoneTip')" :aria-label="t('edit.layers.showClosedGone')"
                data-testid="show-inactive" @click="showInactive = !showInactive"><History :size="15" aria-hidden="true" /></button>
        <!-- 匯出畫面內的系統圖徵（開發期程第 12 項，使用者 2026-11-25）：顯示中的圖層、目前畫面範圍 -->
        <span v-if="perms.featExport" class="mx-0.5 h-4 w-px bg-base-content/20" aria-hidden="true"></span>
        <button v-if="perms.featExport" type="button" class="tb" :title="t('edit.fexport.viewTip')" :aria-label="t('edit.fexport.view')"
                data-testid="export-view" @click="emit('export-view')"><Download :size="15" aria-hidden="true" /></button>
      </div>
      <table class="main-table w-full">
        <thead>
          <tr class="border-b border-base-content/20 text-xs text-base-content/70">
            <th class="py-1 text-start font-normal"><span class="sr-only">{{ t('browse.layer') }}</span></th>
            <!-- 全選／全不選（使用者 2026-10-20；範圍是所有主要圖層）。2026-11-24 使用者：欄名改成圖示，
                 全選、全不選看圖示按鈕的樣式（全選＝實心、全不選＝空心、部分＝淡色），按一下切換 -->
            <th v-for="c in COLS" :key="c.key" class="w-7 px-0.5 font-normal">
              <button type="button" class="hd-tog" :class="allState(prefs, c.key, mainGroups).on ? 'on' : allState(prefs, c.key, mainGroups).mixed ? 'mixed' : ''"
                      :aria-pressed="allState(prefs, c.key, mainGroups).on ? 'true' : allState(prefs, c.key, mainGroups).mixed ? 'mixed' : 'false'"
                      :disabled="!allState(prefs, c.key, mainGroups).enabled" :title="allTitle(c)" :aria-label="t('edit.layers.allMainLayers', { title: c.title })"
                      :data-testid="`all-${c.key}`" @click="setAll(prefs, c.key, !allState(prefs, c.key, mainGroups).on, mainGroups)">
                <component :is="COL_ICON[c.key]" :size="15" aria-hidden="true" />
              </button>
            </th>
            <th class="w-11 px-0.5 font-normal"><span class="hd-icon" :title="t('edit.layers.transparency')"><Blend :size="15" aria-hidden="true" /><span class="sr-only">{{ t('edit.layers.transparency') }}</span></span></th>
          </tr>
        </thead>
        <tbody>
          <template v-for="g in mainGroups" :key="g.key">
            <!-- 群組列（有子圖層的）：▸／▾ 收合；開關、透明度一次設定底下全部 -->
            <template v-if="g.rows.length > 1">
              <tr class="border-b border-base-content/10" :data-testid="`group-${g.key}`" :title="g.pending">
                <td class="py-1 pe-1">
                  <button type="button" class="flex w-full items-center gap-1 text-start" :aria-expanded="groupOpen(prefs, g)" :data-testid="`group-toggle-${g.key}`" @click="toggleOpen(g)">
                    <span aria-hidden="true" class="w-3 text-xs text-base-content/70">{{ groupOpen(prefs, g) ? '▾' : '▸' }}</span>
                    <span>{{ g.title }}</span>
                  </button>
                  <span v-if="g.pending" class="block ps-4 text-xs text-base-content/50">{{ g.pending }}</span>
                </td>
                <td v-for="c in COLS" :key="c.key" class="px-1 text-center">
                  <label v-if="groupState(prefs, g, c.key).applicable" class="inline-flex">
                    <input type="checkbox" class="checkbox checkbox-xs" :checked="groupState(prefs, g, c.key).on" :indeterminate="groupState(prefs, g, c.key).mixed"
                           :disabled="!groupState(prefs, g, c.key).enabled" :aria-label="t('edit.layers.all', { title: g.title, title2: c.title })" :data-testid="`group-${c.key}-${g.key}`"
                           @change="onGroup(g, c.key, $event)" />
                  </label>
                  <span v-else class="text-base-content/30" aria-hidden="true">—</span>
                </td>
                <td class="px-1 text-center">
                  <button type="button" class="rounded border border-base-content/30 px-1 text-xs" :aria-expanded="openTr === `g:${g.key}`" :aria-label="t('edit.layers.allTransparency', { title: g.title })"
                          :data-testid="`tr-group-${g.key}`" @click="toggleTr(`g:${g.key}`)">{{ trLabel(groupTr(g)) }}</button>
                </td>
              </tr>
              <tr v-if="openTr === `g:${g.key}`" :data-testid="`tr-row-group-${g.key}`">
                <td colspan="5" class="py-1">
                  <label class="flex items-center gap-2 text-xs">{{ t('edit.layers.all2', { title: g.title }) }}
                    <input type="range" min="0" max="100" step="5" :value="groupTr(g) ?? 0" class="range range-xs flex-1" :aria-label="t('edit.layers.allTransparency', { title: g.title })"
                           :data-testid="`tr-range-group-${g.key}`" @input="setTr(g.rows.map((r) => r.key), $event)" />
                    <span class="w-9 text-end">{{ trLabel(groupTr(g)) }}</span>
                  </label>
                </td>
              </tr>
            </template>
            <template v-if="g.rows.length === 1 || groupOpen(prefs, g)">
              <template v-for="r in g.rows" :key="r.key">
                <tr class="border-b border-base-content/10" :data-testid="`layer-${r.key}`" :title="r.pending ?? g.pending">
                  <!-- 名稱和群組那一列對齊（使用者 2026-11-22：建物和其他圖層的樣式不搭）：單獨一列的前面空出 ▸ 的寬度 -->
                  <td class="py-1 pe-1" :class="g.rows.length > 1 ? 'ps-5' : ''">
                    <span class="flex items-center gap-1"><span v-if="g.rows.length === 1" class="w-3 shrink-0" aria-hidden="true"></span>{{ r.title }}</span>
                    <!-- 備註換到下一排、小字灰色（使用者 2026-11-22：「形狀（面、單線）」擠成三行） -->
                    <span v-if="r.note" class="block text-xs text-base-content/50" :class="g.rows.length === 1 ? 'ps-4' : ''" :data-testid="`note-${r.key}`">{{ r.note }}</span>
                    <span v-if="r.pending" class="block text-xs text-base-content/50" :class="g.rows.length === 1 ? 'ps-4' : ''">{{ r.pending }}</span>
                  </td>
                  <td class="px-1 text-center">
                    <label class="inline-flex"><input v-model="prefs.layerShow[r.key]" type="checkbox" class="checkbox checkbox-xs" :aria-label="t('edit.layers.show2', { title: r.title })" :data-testid="`show-${r.key}`" /></label>
                  </td>
                  <td class="px-1 text-center">
                    <label v-if="r.edit" class="inline-flex">
                      <input v-model="prefs.layerSelect[r.edit]" type="checkbox" class="checkbox checkbox-xs" :disabled="!prefs.layerShow[r.key]"
                             :aria-label="t('edit.layers.select2', { title: r.title })" :data-testid="`select-${r.key}`" />
                    </label>
                    <span v-else class="text-base-content/30" aria-hidden="true">—</span>
                  </td>
                  <td class="px-1 text-center">
                    <label v-if="r.canSnap" class="inline-flex">
                      <input type="checkbox" class="checkbox checkbox-xs" :checked="snapState(prefs, r).on" :disabled="!snapState(prefs, r).enabled"
                             :aria-label="t('edit.layers.snap2', { title: r.title })" :data-testid="`snap-${r.key}`" @change="onSnap(r, $event)" />
                    </label>
                    <span v-else class="text-base-content/30" aria-hidden="true">—</span>
                  </td>
                  <td class="px-1 text-center">
                    <button type="button" class="rounded border border-base-content/30 px-1 text-xs" :aria-expanded="openTr === r.key" :aria-label="t('edit.layers.transparency2', { title: r.title })"
                            :data-testid="`tr-${r.key}`" @click="toggleTr(r.key)">{{ trLabel(rowTr(r.key)) }}</button>
                  </td>
                </tr>
                <tr v-if="openTr === r.key" :data-testid="`tr-row-${r.key}`">
                  <td colspan="5" class="py-1">
                    <label class="flex items-center gap-2 text-xs" :class="g.rows.length > 1 ? 'ps-5' : ''">{{ t('edit.layers.transparency') }}
                      <input type="range" min="0" max="100" step="5" :value="rowTr(r.key)" class="range range-xs flex-1" :aria-label="t('edit.layers.transparency2', { title: r.title })"
                             :data-testid="`tr-range-${r.key}`" @input="setTr([r.key], $event)" />
                      <span class="w-9 text-end">{{ rowTr(r.key) }}%</span>
                    </label>
                  </td>
                </tr>
              </template>
            </template>
          </template>
        </tbody>
      </table>
      </div>
    </section>

    <!-- 第 3 區塊：底圖 -->
    <section class="flex flex-col gap-1" :aria-label="t('basemap.title')" data-testid="block-base">
      <div class="flex items-center gap-2">
        <h3 class="block-title">
          <button type="button" class="flex items-center gap-1" :aria-expanded="blockOpen('base')" data-testid="block-toggle-base" @click="toggleBlock('base')">
            <span aria-hidden="true" class="w-3">{{ blockOpen('base') ? '▾' : '▸' }}</span>{{ t('basemap.title') }}</button>
        </h3>
        <template v-if="blockOpen('base')">
        <label class="ms-auto inline-flex items-center gap-1 text-xs">
          <input v-model="prefs.layerShow.basemap" type="checkbox" class="checkbox checkbox-xs" :aria-label="t('edit.layers.basemapShow')" data-testid="show-basemap" />{{ t('edit.layers.show') }}
        </label>
        <button type="button" class="rounded border border-base-content/30 px-1 text-xs" :aria-expanded="openTr === 'basemap'" :aria-label="t('edit.layers.basemapTransparency')"
                data-testid="tr-basemap" @click="toggleTr('basemap')">{{ trLabel(rowTr('basemap')) }}</button>
        </template>
      </div>
      <div v-if="blockOpen('base')" class="block-body">
      <label v-if="openTr === 'basemap'" class="flex items-center gap-2 text-xs" data-testid="tr-row-basemap">{{ t('edit.layers.transparency') }}
        <input type="range" min="0" max="100" step="5" :value="rowTr('basemap')" class="range range-xs flex-1" :aria-label="t('edit.layers.basemapTransparency')"
               data-testid="tr-range-basemap" @input="setTr(['basemap'], $event)" />
        <span class="w-9 text-end">{{ rowTr('basemap') }}%</span>
      </label>
      <div class="flex flex-col gap-0.5" role="radiogroup" :aria-label="t('basemap.title')">
        <label v-for="b in BASEMAPS" :key="b.key" class="flex items-center gap-2" :class="prefs.layerShow.basemap ? '' : 'text-base-content/50'">
          <input v-model="prefs.basemapKey" type="radio" name="fgis-basemap" class="radio radio-xs" :value="b.key" :data-testid="`basemap-${b.key}`" />{{ b.title }}
        </label>
      </div>
      <p v-if="basemapAuto && prefs.layerShow.basemap" class="text-xs text-base-content/70" data-testid="basemap-auto">{{ t('basemap.autoOsm') }}</p>
      </div>
    </section>
    </div>

    <!-- 臨時圖層的資訊視窗（teleport 出左側欄，不會被捲動區裁掉） -->
    <Teleport to="body">
      <!-- 黃色便利貼樣式（使用者 2026-11-18）：明亮、深色主題都用同一種黃底深字；關閉是紅底白字的方塊 X -->
      <div v-if="info && infoImage" data-image-info role="dialog" :aria-label="t('edit.layers.imageInfo', { title: infoImage.title })" data-testid="image-info-pop"
           class="sticky-note fixed z-[900] flex max-h-[60vh] flex-col gap-1 overflow-auto p-2 pt-3 text-xs"
           :style="{ top: `${info.top}px`, left: `${info.left}px`, width: `${INFO_W}px` }">
        <div class="flex items-start gap-1">
          <span class="min-w-0 flex-1 break-all font-semibold">{{ infoImage.title }}</span>
          <button type="button" class="note-close" :aria-label="t('edit.layers.closeImageInfo')" :title="t('common.close')" data-testid="image-info-close" @click="closeImageInfo">X</button>
        </div>
        <p v-if="!infoImage.located" class="note-warn">{{ t('edit.layers.notGeoreferenced2') }}</p>
        <p class="break-all">{{ infoImage.note }}</p>
        <dl class="grid grid-cols-[auto_1fr] gap-x-2 gap-y-0.5">
          <dt>{{ t('edit.layers.size') }}</dt><dd>{{ fmtMb(infoImage.size) }}</dd>
          <dt>SHA-256</dt><dd class="break-all font-mono">{{ infoImage.sha256 }}</dd>
        </dl>
        <!-- 輸出對位好的影像（決策紀錄第 35 條「輸出對位好的影像」）：放上地圖的影像才能輸出 -->
        <button v-if="infoImage.located && perms.tempExport" type="button" class="mt-1 self-start rounded border border-black/40 bg-white/70 px-2 py-0.5 text-[#3b2f00] hover:bg-white"
                :title="t('edit.layers.resampleNorthUp')" :data-testid="`image-export-${infoImage.id}`" @click="exportImage(infoImage.id)">{{ t('edit.layers.exportImage') }}</button>
      </div>
      <!-- 區塊說明（原本寫在區塊下方；使用者 2026-11-22 改成按下才顯示） -->
      <div v-else-if="info && helpOpen" data-image-info role="dialog" :aria-label="t('edit.layers.about', { helpOpen: HELP_TITLE[helpOpen] })" data-testid="help-pop"
           class="sticky-note fixed z-[900] flex max-h-[60vh] flex-col gap-1 overflow-auto p-2 pt-3 text-xs"
           :style="{ top: `${info.top}px`, left: `${info.left}px`, width: `${INFO_W}px` }">
        <div class="flex items-start gap-1">
          <span class="min-w-0 flex-1 font-semibold">{{ HELP_TITLE[helpOpen] }}</span>
          <button type="button" class="note-close" :aria-label="t('edit.georef.closeHelp')" :title="t('common.close')" data-testid="help-close" @click="closeImageInfo">X</button>
        </div>
        <template v-if="helpOpen === 'temp'">
          <p>{{ t('edit.layers.referenceImagesVectorFilesRead') }}</p>
          <p>{{ t('edit.layers.clickNameSelectTemporaryLayer') }}</p>
          <p>{{ t('edit.layers.imagesWithoutCoordinatesMarkedNot') }}</p>
          <p>{{ t('edit.layers.vectorFilesReadNoCoordinates') }}</p>
        </template>
        <template v-else-if="helpOpen === 'main'">
          <p>{{ t('edit.layers.hiddenLayersCannotSelectedSnapped') }}</p>
          <p>{{ t('edit.layers.checkboxesFrontShowSelectSnap') }}</p>
          <p>{{ t('edit.layers.whenShowClosedGoneAfter') }}</p>
          <p>{{ t('edit.layers.transparency0OpaqueSnappingDetails') }}</p>
        </template>
      </div>
      <div v-else-if="info && infoTemp" data-image-info role="dialog" :aria-label="t('edit.layers.layerInfo', { title: infoTemp.title })" data-testid="temp-info-pop"
           class="sticky-note fixed z-[900] flex max-h-[60vh] flex-col gap-1 overflow-auto p-2 pt-3 text-xs"
           :style="{ top: `${info.top}px`, left: `${info.left}px`, width: `${INFO_W}px` }">
        <div class="flex items-start gap-1">
          <span class="min-w-0 flex-1 break-all font-semibold">{{ infoTemp.title }}</span>
          <button type="button" class="note-close" :aria-label="t('edit.layers.closeLayerInfo')" :title="t('common.close')" data-testid="temp-info-close" @click="closeImageInfo">X</button>
        </div>
        <p v-if="!infoTemp.located" class="note-warn">{{ t('edit.layers.notGeoreferencedNotMainMap') }}</p>
        <dl class="grid grid-cols-[auto_1fr] gap-x-2 gap-y-0.5">
          <dt>{{ t('edit.layers.features') }}</dt><dd>{{ t('edit.layers.features2', { US: infoTemp.count.toLocaleString('en-US') }) }}</dd>
          <dt>{{ t('edit.layers.coordinateSystem') }}</dt><dd class="break-all">{{ infoTemp.srsNote.replace(/^坐標系統：?/, '') }}</dd>
          <template v-if="infoTemp.aligned"><dt>{{ t('edit.layers.georeferencing') }}</dt><dd class="break-all" :data-testid="`temp-aligned-${infoTemp.id}`">{{ infoTemp.aligned }}</dd></template>
          <template v-if="infoTemp.blank"><dt>{{ t('edit.blank.source') }}</dt><dd :data-testid="`temp-blank-${infoTemp.id}`">{{ t('edit.blank.sourceBlank') }}</dd></template>
          <template v-else>
            <dt>{{ t('edit.layers.size') }}</dt><dd>{{ fmtMb(infoTemp.size) }}</dd>
            <dt>SHA-256</dt><dd class="break-all font-mono" :data-testid="`temp-sha-${infoTemp.id}`">{{ infoTemp.sha256 }}</dd>
          </template>
          <dt>{{ t('edit.layers.color') }}</dt><dd><span class="inline-block h-2.5 w-4 rounded-sm align-middle ring-1 ring-black/30" :style="{ background: infoTemp.color }"></span></dd>
        </dl>
      </div>
    </Teleport>

    <!-- 移除臨時圖層（影像、向量檔）的確認 -->
    <Teleport to="body">
      <div v-if="removeAsk" class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="alertdialog" aria-modal="true"
           aria-labelledby="image-remove-title" data-testid="image-remove-ask" @keydown.esc="removeAsk = null" @click.self="removeAsk = null">
        <div class="flex w-full max-w-sm flex-col gap-3 rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl">
          <h2 id="image-remove-title" class="font-semibold">{{ removeAsk.kind === 'image' ? t('edit.layers.removeImage') : t('edit.layers.removeVectorLayer') }}</h2>
          <p class="break-all">{{ removeAsk.title }}</p>
          <p class="text-xs text-base-content/80">
            <template v-if="removeAsk.kind === 'image'">{{ t('edit.layers.imageWasReadOnlySession') }}</template>
            <template v-else>{{ t('edit.layers.vectorFileWasReadOnly') }}</template>
          </p>
          <div class="flex justify-end gap-2">
            <button ref="removeCancelBtn" type="button" class="rounded border border-base-content/30 px-3 py-1" data-testid="image-remove-cancel" @click="removeAsk = null">{{ t('common.cancel') }}</button>
            <button type="button" class="note-close-btn rounded px-3 py-1" data-testid="image-remove-ok" @click="confirmRemove">{{ t('edit.layers.remove2') }}</button>
          </div>
        </div>
      </div>
    </Teleport>
  </div>
</template>

<style scoped>
/* 表頭的圖示（2026-11-24：欄名改成圖示，縮小圖層欄的寬度） */
.hd-icon {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  color: color-mix(in oklab, var(--color-base-content) 75%, transparent);
}
/* 主要圖層表頭的全選鈕：全選＝實心（同 .btn-solid）、全不選＝空心、部分＝淡色 */
.hd-tog {
  display: inline-flex;
  width: 1.5rem;
  height: 1.5rem;
  align-items: center;
  justify-content: center;
  border-radius: 0.25rem;
  border: 1px solid color-mix(in oklab, var(--color-base-content) 30%, transparent);
  background: var(--color-base-100);
  color: var(--color-base-content);
}
.hd-tog:hover:not(:disabled) {
  background: color-mix(in oklab, var(--color-base-content) 8%, var(--color-base-100));
}
.hd-tog.on,
.hd-tog.on:hover:not(:disabled) {
  border-color: transparent;
  background: var(--color-primary);
  background: oklch(from var(--color-primary) min(l, 0.5) c h);
  color: #fff;
}
.hd-tog.mixed,
.hd-tog.mixed:hover:not(:disabled) {
  border-color: var(--color-primary);
  background: color-mix(in oklab, var(--color-primary) 22%, var(--color-base-100));
}
.hd-tog:disabled {
  opacity: 0.45;
}
/* 臨時圖層的功能列（使用者 2026-11-25：統一放在區塊標題下一行，作用在選到的圖層） */
.temp-tools {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 0.0625rem;
  min-height: 1.75rem;
  padding: 0.125rem 0.25rem;
  border-radius: 0.375rem;
  background: color-mix(in oklab, var(--color-base-content) 5%, var(--color-base-100));
}
.temp-tools .tb {
  display: inline-flex;
  width: 1.375rem;
  height: 1.5rem;
  align-items: center;
  justify-content: center;
  border-radius: 0.25rem;
  color: color-mix(in oklab, var(--color-base-content) 85%, transparent);
}
.temp-tools .tb:hover:not(:disabled) {
  background: color-mix(in oklab, var(--color-base-content) 10%, transparent);
}
.temp-tools .tb.on,
.temp-tools .tb.on:hover:not(:disabled) {
  background: var(--color-primary);
  background: oklch(from var(--color-primary) min(l, 0.5) c h);
  color: #fff;
}
.temp-tools .tb:disabled {
  opacity: 0.35;
}
/* 區塊標題（臨時圖層、主要圖層、底圖；使用者 2026-11-22：原本 text-xs 太小） */
.block-title {
  font-size: 0.9375rem;
  font-weight: 700;
  color: var(--color-base-content);
}
/* 區塊標題下的內容（使用者 2026-11-22：內縮一點、圖層名稱小一點）：縮到和標題文字對齊（▸ 12 px＋間距 4 px），字 13 px。
   標頭列、透明度鈕原本就是 text-xs，不受影響 */
.block-body {
  display: flex;
  flex-direction: column;
  gap: 0.25rem;
  padding-inline-start: 1rem;
  font-size: 0.8125rem;
}
/* 主要圖層的顯示、選取、吸附三欄（第 2～4 欄）：表頭是「勾選框＋欄名」，底下每一列的勾選框靠左，和表頭的勾選框對齊 */
.main-table :is(th, td):nth-child(n + 2):nth-child(-n + 4) {
  text-align: start;
  padding-inline: 0.125rem;
}
/* 選取中的臨時圖層那一列：左邊一條主色＋淡淡的主色底（明亮主題的 base-200 疊在白底上看不出來，踩過的坑；用主色調透明） */
/* 2026-11-22 使用者：14% 太淡，要整條有顏色的底色比較明顯 → 30% */
.temp-picked {
  background: color-mix(in oklab, var(--color-primary) 30%, transparent);
  box-shadow: inset 3px 0 0 var(--color-primary);
}
</style>
