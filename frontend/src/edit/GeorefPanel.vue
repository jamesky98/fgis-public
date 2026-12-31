<script setup lang="ts">
// 對位模式右邊的控制點側邊欄（設計稿 3 號畫板；決策紀錄第 35 條 2026-11-05 補充「介面」第 5、6 點）。
// 2026-11-22 重新排版（使用者調整的設計稿「對位側邊欄版面」）：按鈕都是圖示（說明在提示文字），區塊的說明改成圓圈驚嘆號的便利貼。
// 由上而下：定位檔；控制點（演算方法、點選與吸附、表格、錯誤點檢查的彙整）；預覽；執行。執行對位的進度與錯誤是 4a、4b 畫板。
// 定位檔（3b2）：［儲存］存進系統（自己的一份）；［匯出…］下載 .georef.json（控制點表上的內容，含還沒儲存的）；
// ［匯入…］讀 .georef.json，三級比對（georefFile.ts 的 matchLevel）後已有控制點時問取代或合併，匯入後按［儲存］才存。
import { t } from '@/shared/i18n'
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import { FileInput, FileOutput } from '@lucide/vue'
import { isComplete, methodName, type AlignMethod, type CheckState } from './georefTable'
import type { GeorefSession, RunResult } from './georefSession'
import type { GeorefRecord } from './refImageLoad'
import { buildExchange, buildVectorExchange, displayTime, exchangeFileName, matchLevel, matchVector, parseExchange, srsName, type MatchLevel, type ParsedExchange } from './georefFile'
import { parseLocal, sridName } from '@/shared/map/localCoord'

const props = defineProps<{ session: GeorefSession; /** 登入者的帳號（交換檔的建立者） */ user: string }>()
const emit = defineEmits<{ close: []; saved: [r: GeorefRecord]; executed: [r: RunResult]; /** ［輸出影像…］：照目前控制點表的結果輸出 */ export: [] }>()
const s = props.session
// 向量檔（3c2）：方法只有分段仿射、來源是平面坐標（顯示到 0.001）、有三角網；定位檔（存進系統、交換檔）3c3 起同影像
const isVec = s.kind === 'vector'
const subjectName = isVec ? t('edit.georef.vectorFile') : t('edit.georef.image')

const methods = computed(() => s.methodOptions)
const a = computed(() => s.analysis.value)
const usedName = computed(() => {
  const m = a.value.methodUsed
  return m === null ? '—' : methodName(m)
})

const f1 = (v: number) => v.toFixed(1)
const f3 = (v: number) => v.toFixed(3)
/** 來源點：影像是像素（0.1），向量檔是平面坐標（0.001） */
const fs = isVec ? f3 : f1

// ---------------------------------------------------------------- 手動輸入坐標（點表格裡的坐標）
type EditCell = { no: number; side: 'src' | 'dst'; a: string; b: string; error: string | null }
const editing = ref<EditCell | null>(null)
function startEdit(no: number, side: 'src' | 'dst') {
  const p = s.points.value.find((x) => x.no === no)
  const q = s.pending.value
  if (p) editing.value = { no, side, a: side === 'src' ? fs(p.col) : p.x === null ? '' : f3(p.x), b: side === 'src' ? fs(p.row) : p.y === null ? '' : f3(p.y), error: null }
  else if (q && q.no === no) s.pickSrid()   // 還沒有目標點：輸入的坐標照地圖中心的坐標系統
  if (!p && q && q.no === no) editing.value = { no, side: 'dst', a: '', b: '', error: null }
  void nextTick(() => (document.querySelector('[data-testid="gcp-edit-a"]') as HTMLInputElement | null)?.focus())
}
function doneEdit() {
  const e = editing.value
  if (!e) return
  const va = Number(e.a.trim())
  const vb = Number(e.b.trim())
  if (e.a.trim() === '' || e.b.trim() === '' || !Number.isFinite(va) || !Number.isFinite(vb)) { e.error = t('edit.georef.bothMustNumbers'); return }
  if (e.side === 'src') {
    if (!s.inSource(va, vb)) {
      const f = s.frame
      e.error = f ? t('edit.georef.sourceCoordinatesMustWithinData', { f: f1(f[0]), f2: f1(f[2]), f3: f1(f[1]), f4: f1(f[3]) })
        : t('edit.georef.pixelsMustWithin00', { width: s.size!.width, height: s.size!.height })
      return
    }
    s.update(e.no, { col: va, row: vb, srcFrom: 'input' })
  } else {
    // 這個坐標系統的大約範圍（擋 X、Y 打反、少一位、打成經緯度）
    const p = parseLocal(e.a, e.b, s.srid.value)
    if ('error' in p) { e.error = p.error; return }
    if (s.pending.value?.no === e.no) s.addTarget(va, vb, 'input')
    else s.update(e.no, { x: va, y: vb, dstFrom: 'input' })
  }
  editing.value = null
}

// ---------------------------------------------------------------- 點一列：選取並把主地圖移到那一點（使用者 2026-11-19；來源影像不動）
function onRowClick(e: MouseEvent, no: number) {
  // 刪除、輸入框、［完成］有自己的動作，不另外移動地圖
  if ((e.target as HTMLElement).closest('input, [data-testid^="gcp-remove-"], [data-testid="gcp-edit-done"]')) return
  s.focus(no)
}

// ---------------------------------------------------------------- 定位檔、結束
async function save(): Promise<boolean> {
  const r = await s.save()
  if (r) emit('saved', r)
  return !!r
}
const askClose = ref(false)
async function saveAndClose() {
  askClose.value = false
  if (await save()) emit('close')
}

/** 匯出：下載 .georef.json（控制點表上的內容，含還沒儲存的變更） */
function exportFile() {
  const x = s.vector ? buildVectorExchange(s.vector, s.method.value, s.points.value, s.srid.value, props.user)
    : s.image ? buildExchange(s.image, s.method.value, s.points.value, s.srid.value, props.user) : null
  if (!x) return
  const name = exchangeFileName(s.title)
  const url = URL.createObjectURL(new Blob([JSON.stringify(x, null, 2)], { type: 'application/json' }))
  const link = document.createElement('a')
  link.href = url
  link.download = name
  document.body.append(link)
  link.click()
  link.remove()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
  s.fileMessage.value = { text: t('edit.georef.exportedPoints', { name, n: x.points.length, dirty: s.dirty.value ? t('edit.includingUnsavedChanges') : '' }), error: false }
}

/** 匯入：選檔 → 讀、檢查 → 三級比對 → 問（相似要確認；已有控制點問取代或合併） */
const importInput = ref<HTMLInputElement | null>(null)
const askImport = ref<{ x: ParsedExchange; level: Exclude<MatchLevel, 'different'>; fileName: string } | null>(null)
async function onImportFile(e: Event) {
  const input = e.target as HTMLInputElement
  const f = input.files?.[0]
  input.value = ''
  if (!f) return
  const x = parseExchange(await f.text())
  if ('error' in x) { s.fileMessage.value = { text: t('common.labeled', { label: f.name, text: x.error }), error: true }; return }
  if (x.kind !== s.kind) {
    s.fileMessage.value = { text: t('edit.georef.georeferenceFileCannotUsed', { f: f.name, vector: x.kind === 'vector' ? t('edit.georef.vectorFile') : t('edit.georef.image'), subjectName }), error: true }
    return
  }
  let level: MatchLevel
  if (s.vector) {
    // 向量檔（3c3）：讀入的坐標系統不同就擋（來源坐標整個不一樣）；圖層名稱與筆數相同但 SHA-256 不同要確認
    const v = s.vector
    level = matchVector({ sha256: x.file.sha256, vector: x.vector! }, v)
    if (level === 'different') {
      s.fileMessage.value = {
        text: x.vector!.srs !== v.meta.srs
          ? t('edit.georef.wasReadTimeSourceCoordinates', { f: f.name, srs: srsName(x.vector!.srs), srs2: srsName(v.meta.srs) })
          : t('edit.georef.layerNamesCountsFileRecorded', { f: f.name, file: x.file.name }),
        error: true,
      }
      return
    }
  } else {
    if (!s.image) return
    level = matchLevel(x.file, s.image)
    if (level === 'different') {
      s.fileMessage.value = { text: t('edit.georef.imageButOneNotSame', { f: f.name, width: x.file.width, height: x.file.height, file: x.file.name, width2: s.image.width, height2: s.image.height }), error: true }
      return
    }
  }
  askImport.value = { x, level, fileName: f.name }
}
function doImport(mode: 'replace' | 'merge') {
  if (askImport.value) s.importFrom(askImport.value.x, mode)
  askImport.value = null
}
const importWhen = computed(() => {
  const ts = askImport.value?.x.updatedAt
  return ts && !Number.isNaN(Date.parse(ts)) ? displayTime(new Date(ts)) : t('edit.georef.timeUnknown')
})
function close() {
  if (s.dirty.value) askClose.value = true
  else emit('close')
}

// ---------------------------------------------------------------- 執行對位
const canRun = computed(() => !!a.value.transform && (isVec || !!s.url.value))
const runTitle = computed(() => (!isVec && !s.url.value ? t('edit.georef.sourceImageStillBeingDecoded') : a.value.transform ? '' : a.value.error ?? t('edit.georef.notEnoughControlPoints')))
async function execute() {
  const r = await s.execute((rec) => emit('saved', rec))
  if (r) {
    await new Promise((res) => setTimeout(res, 300))
    s.run.value = null
    emit('executed', r)
  }
}
const runElapsed = computed(() => (s.run.value ? t('edit.georefExport.s', { startedAt: ((Date.now() - s.run.value.startedAt) / 1000).toFixed(1) }) : ''))

// ---------------------------------------------------------------- 錯誤點檢查（彙整）
const sum = computed(() => a.value.summary)
const badge = computed(() => (sum.value.problems ? { text: t('edit.georef.problems', { problems: sum.value.problems }), cls: 'badge-warn' }
  : a.value.transform ? { text: t('edit.georef.noProblems'), cls: 'badge-ok' } : { text: t('edit.georef.noTransformationYet'), cls: 'badge-wait' }))
const STATE_NAME: Record<CheckState, string> = { ok: t('edit.georef.noProblems'), warn: t('edit.georef.problems2'), wait: t('edit.georef.cannotTellYet') }
// 有問題時框是固定的淺橘底（不跟主題換），次要文字也要用固定的深灰；跟著主題的 base-content 在深色主題是淺色字，疊在淺橘底上看不見
const muted = computed(() => (sum.value.problems ? 'text-[#4a505c]' : 'text-base-content/70'))

// ---------------------------------------------------------------- 區塊說明的便利貼（使用者 2026-11-22：說明文字改成圓圈驚嘆號按下才顯示，同圖層清單）
// 側邊欄在畫面右邊，便利貼開在按鈕左邊；teleport 到 body（不被側邊欄裁掉）。一次一張；點外面、按 Esc、捲動或改視窗大小就關
type NoteId = 'file' | 'method' | 'points' | 'check' | 'preview'
const NOTE_W = 300
const NOTE_TITLE: Record<NoteId, string> = { file: t('edit.georef.georeferenceFile'), method: t('edit.georef.method'), points: t('edit.georefFiles.controlPoints'), check: t('edit.georef.errorCheck'), preview: t('edit.georef.preview') }
const note = ref<{ id: NoteId; top: number; left: number } | null>(null)
function toggleNote(id: NoteId, e: MouseEvent) {
  if (note.value?.id === id) { note.value = null; return }
  const btn = e.currentTarget as HTMLElement
  const r = btn.getBoundingClientRect()
  // 從側邊欄的左緣往左開（不是按鈕：錯誤點檢查的按鈕離左緣遠，對齊按鈕會蓋住側邊欄）
  const edge = btn.closest('aside')?.getBoundingClientRect().left ?? r.left
  note.value = {
    id,
    top: Math.max(8, Math.min(r.top - 6, window.innerHeight - 320)),
    left: Math.max(8, edge - NOTE_W - 8),
  }
}
const closeNote = () => (note.value = null)
function onDocPointer(e: PointerEvent) {
  if (note.value && !(e.target as Element | null)?.closest?.('[data-georef-note]')) closeNote()
}
const onDocKey = (e: KeyboardEvent) => { if (e.key === 'Escape') closeNote() }
onMounted(() => {
  document.addEventListener('pointerdown', onDocPointer, true)
  document.addEventListener('keydown', onDocKey)
  window.addEventListener('scroll', closeNote, true)
  window.addEventListener('resize', closeNote)
})
onBeforeUnmount(() => {
  document.removeEventListener('pointerdown', onDocPointer, true)
  document.removeEventListener('keydown', onDocKey)
  window.removeEventListener('scroll', closeNote, true)
  window.removeEventListener('resize', closeNote)
})
</script>

<template>
  <!-- 高度不夠時整欄捲動（控制點區留最小高度），不會再疊在一起（2026-11-22 跑版：說明文字把控制點表擠到 0、預覽區疊上去） -->
  <aside class="flex w-96 shrink-0 flex-col overflow-y-auto border-s border-base-content/15 bg-base-100 text-sm" :aria-label="t('edit.georef.controlPointGeoreferencing')" data-testid="georef-panel">
    <div class="flex items-center gap-2 px-3 pt-2.5 pb-2">
      <div class="flex min-w-0 flex-1 flex-col">
        <h2 class="font-semibold">{{ t('edit.georef.controlPointGeoreferencing') }}</h2>
        <span class="truncate text-xs text-base-content/70" :title="t('common.labeled', { label: subjectName, text: s.title })" data-testid="georef-subject">{{ t('common.labeled', { label: subjectName, text: s.title }) }}</span>
      </div>
      <button type="button" class="flex size-8 shrink-0 items-center justify-center rounded text-base-content/70 hover:bg-base-content/10"
              :aria-label="t('edit.georef.leaveGeoreferencingMode')" :title="t('edit.georef.leaveGeoreferencingModeWithoutApplying')" data-testid="georef-close" @click="close">
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18" /></svg>
      </button>
    </div>

    <!-- 定位檔：標題列右邊三顆圖示 -->
    <section class="flex flex-col gap-1 border-t border-base-content/15 px-3 py-2" :aria-label="t('edit.georef.georeferenceFile')">
      <div class="flex items-center gap-1.5">
        <strong>{{ t('edit.georef.georeferenceFile') }}</strong>
        <button type="button" class="info-btn" data-georef-note :aria-label="t('edit.georef.aboutGeoreferenceFiles')" :title="t('edit.georef.help')" :aria-expanded="note?.id === 'file'" data-testid="georef-note-file" @click="toggleNote('file', $event)">
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 7.5v5.5M12 16.6v.1" /></svg>
        </button>
        <span class="flex-1" />
        <button type="button" class="ib relative" :class="{ 'ib-solid': s.dirty.value }" :disabled="s.saving.value" :aria-busy="s.saving.value"
                :title="s.saving.value ? t('common.saving') : t('edit.georef.saveStoreSystemYourOwn', { dirty: s.dirty.value ? t('edit.georef.thereUnsavedChanges') : '' })" :aria-label="t('edit.save')" data-testid="georef-save" @click="save">
          <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M5 4h11l3 3v13H5z" /><path d="M8 4v5h7V4M8 20v-6h8v6" /></svg>
          <span v-if="s.dirty.value" class="absolute -top-1 -right-1 size-2.5 rounded-full border-2 border-base-100 bg-[#c2410c]" aria-hidden="true" />
        </button>
        <button type="button" class="ib" :title="t('edit.georef.exportGeorefJsonDownloadOther')" :aria-label="t('edit.georef.exportGeoreferenceFile')" data-testid="georef-export" @click="exportFile">
          <!-- lucide 的 file-output、file-input（使用者 2026-11-23 指定） -->
          <FileOutput :size="17" aria-hidden="true" />
        </button>
        <button type="button" class="ib" :title="t('edit.georef.importGeorefJsonReadGeoreference')" :aria-label="t('edit.georef.importGeoreferenceFile')" data-testid="georef-import" @click="importInput?.click()">
          <FileInput :size="17" aria-hidden="true" />
        </button>
        <input ref="importInput" type="file" class="hidden" accept=".json,application/json" data-testid="georef-import-file" @change="onImportFile" />
      </div>
      <span v-if="s.dirty.value" class="text-xs [color:#9a3412]" data-testid="georef-save-note">{{ t('edit.georef.unsavedChanges', { savedAt: s.savedAt.value ? t('edit.georef.lastSaved', { savedAt: s.savedAt.value }) : '' }) }}</span>
      <span v-else-if="s.savedAt.value" class="text-xs [color:#1f7a45]" data-testid="georef-save-note">{{ t('edit.georef.saved', { savedAt: s.savedAt.value }) }}</span>
      <p v-if="s.fileMessage.value" class="text-xs" :class="s.fileMessage.value.error ? 'text-error' : ''" role="status" data-testid="georef-file-message">{{ s.fileMessage.value.text }}</p>
    </section>

    <!-- 控制點（使用者 2026-11-22 的版面）：演算方法、標題列（點選、吸附）、表格、錯誤點檢查；表格佔掉剩下的高度 -->
    <!-- 最小高度＝內容（min-h-min），表格不算在內（[contain:size]）：窗口矮時表格先縮到 3rem、在表格裡捲動；再矮就整欄捲動，錯誤點檢查不會蓋到預覽區
         （2026-11-22 實測 1400×560：min-h-[16rem] 時錯誤點檢查超出控制點區 36 px） -->
    <section class="flex min-h-min flex-1 flex-col gap-1.5 border-t border-base-content/15 px-3 py-2" :aria-label="t('edit.georefFiles.controlPoints')">
      <div class="flex items-center gap-1.5">
        <label for="georef-method" class="font-semibold whitespace-nowrap">{{ t('edit.georef.method') }}</label>
        <button type="button" class="info-btn" data-georef-note :aria-label="t('edit.georef.aboutMethods')" :title="t('edit.georef.help')" :aria-expanded="note?.id === 'method'" data-testid="georef-note-method" @click="toggleNote('method', $event)">
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 7.5v5.5M12 16.6v.1" /></svg>
        </button>
        <select id="georef-method" v-model="s.method.value" class="select select-sm min-w-0 flex-1" data-testid="georef-method">
          <option v-for="m in methods" :key="m.value" :value="m.value as AlignMethod">{{ m.label }}</option>
        </select>
      </div>

      <div class="mt-0.5 flex items-center gap-1.5">
        <strong>{{ t('edit.georefFiles.controlPoints') }}</strong>
        <button type="button" class="info-btn" data-georef-note :aria-label="t('edit.georef.aboutControlPoints')" :title="t('edit.georef.help')" :aria-expanded="note?.id === 'points'" data-testid="georef-note-points" @click="toggleNote('points', $event)">
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 7.5v5.5M12 16.6v.1" /></svg>
        </button>
        <span class="flex-1" />
        <button type="button" class="ib" :class="{ 'ib-solid': s.picking.value }" :aria-pressed="s.picking.value" :aria-label="t('edit.georef.pickControlPoints')"
                :title="s.picking.value ? t('edit.georef.pickControlPointsPressAgain') : t('edit.georef.pickControlPointsOffPress')" data-testid="georef-picking" @click="s.picking.value = !s.picking.value">
          <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="7" /><path d="M12 2v4M12 18v4M2 12h4M18 12h4" /></svg>
        </button>
        <button v-if="s.canSnap" type="button" class="ib" :class="{ 'ib-solid': s.snapOn.value }" :aria-pressed="s.snapOn.value" :aria-label="t('edit.georef.mainMapSnapsFeatureVertices')"
                :title="t('edit.georef.mainMapSnapsFeatureVertices2', { snapOn: s.snapOn.value ? t('edit.georef.on') : t('edit.georef.off') })" data-testid="georef-snap" @click="s.snapOn.value = !s.snapOn.value">
          <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M5 4h4v7a3 3 0 0 0 6 0V4h4v7a7 7 0 0 1-14 0z" /><path d="M5 8h4M15 8h4" /></svg>
        </button>
      </div>

      <div class="min-h-12 flex-1 overflow-auto rounded border border-base-content/15 [contain:size]">
        <table class="w-full border-collapse text-xs tabular-nums">
          <thead>
            <tr class="sticky top-0 bg-base-200 text-base-content/80">
              <th class="w-10 px-0.5 py-1 font-normal">{{ t('edit.georef.use') }}</th>
              <th class="px-1 py-1 text-left font-normal">{{ isVec ? t('edit.georef.sourcePoint') : t('edit.georef.sourcePointPx') }}</th>
              <th class="px-1 py-1 text-left font-normal">{{ t('edit.georef.targetPointM') }}<span class="block text-[11px] text-base-content/70" data-testid="georef-crs">{{ sridName(s.srid.value) }}</span></th>
              <th class="px-1 py-1 text-right font-normal">{{ t('edit.georef.residual') }}</th>
              <th class="px-1 py-1 text-right font-normal" :title="t('edit.georef.howManyMetersDeviatesOverall')">{{ t('edit.georef.deviation') }}</th>
              <th class="w-8 px-0.5 py-1 font-normal"><span class="sr-only">{{ t('admin.lang.deleteOk') }}</span></th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="p in s.points.value" :key="p.no" class="cursor-pointer border-t border-base-content/10" :title="t('edit.georef.clickMainMapMovesPoint', { isVec: isVec ? t('edit.georef.vectors') : t('edit.georef.image') })"
                :class="[a.over.includes(p.no) ? 'bg-[#fff7ed] text-[#1f2328]' : s.selected.value === p.no ? 'bg-primary/10' : '', s.selected.value === p.no ? 'outline-2 -outline-offset-2 outline-primary' : '', p.enabled ? '' : 'text-base-content/60']"
                :aria-selected="s.selected.value === p.no" :data-testid="`gcp-${p.no}`" @click="onRowClick($event, p.no)">
              <td class="px-0.5 py-1 text-center whitespace-nowrap">
                <input type="checkbox" class="checkbox checkbox-xs align-middle" :checked="p.enabled" :aria-label="t('edit.georef.useControlPoint', { no: p.no })" :title="t('edit.georef.useControlPoint', { no: p.no })"
                       :data-testid="`gcp-on-${p.no}`" @change="s.update(p.no, { enabled: ($event.target as HTMLInputElement).checked })" />
                <strong class="ms-0.5 text-[#b42318]">{{ p.no }}</strong>
              </td>
              <td class="px-1 py-1 align-top">
                <template v-if="editing?.no === p.no && editing.side === 'src'">
                  <span class="flex flex-col gap-0.5">
                    <input v-model="editing.a" class="rounded border border-primary px-1" :class="isVec ? 'w-24' : 'w-20'" :aria-label="isVec ? t('edit.georef.sourceX') : t('edit.georef.sourceColumnX')" data-testid="gcp-edit-a" @keydown.enter="doneEdit" />
                    <input v-model="editing.b" class="rounded border border-primary px-1" :class="isVec ? 'w-24' : 'w-20'" :aria-label="isVec ? t('edit.georef.sourceY') : t('edit.georef.sourceRowY')" data-testid="gcp-edit-b" @keydown.enter="doneEdit" />
                  </span>
                </template>
                <button v-else type="button" class="cursor-text text-left whitespace-pre-line" :title="t('edit.georef.clickEnterManually')" :data-testid="`gcp-src-${p.no}`" @click="startEdit(p.no, 'src')">{{ fs(p.col) }}<br>{{ fs(p.row) }}</button>
                <span v-if="p.srcFrom === 'input'" class="ms-0.5 rounded bg-primary/15 px-1 text-[11px]">{{ t('edit.georef.enter') }}</span>
              </td>
              <td class="px-1 py-1 align-top">
                <template v-if="editing?.no === p.no && editing.side === 'dst'">
                  <span class="flex flex-col gap-0.5">
                    <input v-model="editing.a" class="w-24 rounded border border-primary px-1" :aria-label="t('edit.georef.controlPointTargetX', { no: p.no })" data-testid="gcp-edit-a" @keydown.enter="doneEdit" />
                    <input v-model="editing.b" class="w-24 rounded border border-primary px-1" :aria-label="t('edit.georef.controlPointTargetY', { no: p.no })" data-testid="gcp-edit-b" @keydown.enter="doneEdit" />
                  </span>
                </template>
                <button v-else-if="isComplete(p)" type="button" class="cursor-text text-left" :title="t('edit.georef.clickEnterManually')" :data-testid="`gcp-dst-${p.no}`" @click="startEdit(p.no, 'dst')">{{ f3(p.x) }}<br>{{ f3(p.y) }}</button>
                <span v-if="p.dstFrom === 'input'" class="ms-0.5 rounded bg-primary/15 px-1 text-[11px]">{{ t('edit.georef.enter') }}</span>
              </td>
              <td class="px-1 py-1 text-right align-top" :data-testid="`gcp-res-${p.no}`">{{ a.res[p.no] === null ? '—' : f3(a.res[p.no]!) }}</td>
              <td class="px-1 py-1 text-right align-top whitespace-nowrap" :class="a.over.includes(p.no) ? 'font-bold text-[#9a3412]' : ''" :data-testid="`gcp-dev-${p.no}`">
                {{ a.dev[p.no] === null ? '—' : `${a.over.includes(p.no) ? '⚠ ' : ''}${a.dev[p.no]!.toFixed(2)}` }}
              </td>
              <td class="p-0.5 text-center align-top">
                <button v-if="editing?.no === p.no" type="button" class="ib ib-sm ib-solid" :title="t('edit.georef.done')" :aria-label="t('edit.georef.done')" data-testid="gcp-edit-done" @click="doneEdit">
                  <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12l5 5L20 7" /></svg>
                </button>
                <button v-else type="button" class="ib ib-sm text-base-content/70" :title="t('edit.georef.deleteControlPoint', { no: p.no })" :aria-label="t('edit.georef.deleteControlPoint', { no: p.no })"
                        :data-testid="`gcp-remove-${p.no}`" @click="s.remove(p.no)">
                  <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 7h16M10 11v6M14 11v6M6 7l1 13h10l1-13M9 7V4h6v3" /></svg>
                </button>
              </td>
            </tr>
            <tr v-if="editing?.error" class="text-error"><td colspan="6" class="px-1 py-0.5" role="alert" data-testid="gcp-edit-error">{{ editing.error }}</td></tr>
            <tr v-if="s.pending.value" class="border-t border-base-content/10 bg-[#fff7ed] text-[#1f2328]" data-testid="gcp-pending">
              <td class="px-0.5 py-1 text-center"><strong class="text-[#9a3412]">{{ s.pending.value.no }}</strong></td>
              <td class="px-1 py-1 align-top">{{ fs(s.pending.value.col) }}<br>{{ fs(s.pending.value.row) }}</td>
              <td colspan="3" class="px-1 py-1 align-middle text-[#9a3412]">
                <template v-if="editing?.no === s.pending.value.no">
                  <span class="flex items-end gap-1">
                    <span class="flex flex-col gap-0.5">
                      <input v-model="editing.a" class="w-24 rounded border border-primary bg-white px-1" :aria-label="t('edit.georef.targetXCrs', { crs: sridName(s.srid.value) })" :placeholder="t('edit.xEast')" data-testid="gcp-edit-a" @keydown.enter="doneEdit" />
                      <input v-model="editing.b" class="w-24 rounded border border-primary bg-white px-1" :aria-label="t('edit.georef.targetYCrs', { crs: sridName(s.srid.value) })" :placeholder="t('edit.yNorth')" data-testid="gcp-edit-b" @keydown.enter="doneEdit" />
                    </span>
                    <button type="button" class="ib ib-sm ib-solid" :title="t('edit.georef.done')" :aria-label="t('edit.georef.done')" data-testid="gcp-edit-done" @click="doneEdit">
                      <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12l5 5L20 7" /></svg>
                    </button>
                  </span>
                </template>
                <span v-else class="flex items-center gap-1.5">{{ t('edit.georef.clickMainMap') }}
                  <button type="button" class="ib ib-sm border-[#c2410c]! bg-white! text-[#9a3412]!" :title="t('edit.georef.enterTargetCrs', { crs: sridName(s.srid.value) })" :aria-label="t('edit.enterCoordinates')" data-testid="gcp-pending-input" @click="startEdit(s.pending.value.no, 'dst')">
                    <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 6h18v12H3z" /><path d="M7 10h.01M11 10h.01M15 10h.01M7 14h10" /></svg>
                  </button>
                </span>
              </td>
              <td class="p-0.5 text-center align-top">
                <button type="button" class="ib ib-sm bg-white! text-[#4a505c]!" :title="t('edit.georef.cancelControlPoint', { no: s.pending.value.no })" :aria-label="t('edit.georef.cancelControlPoint', { no: s.pending.value.no })"
                        data-testid="gcp-pending-cancel" @click="s.cancelPending(); editing = null">
                  <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18" /></svg>
                </button>
              </td>
            </tr>
            <tr v-if="!s.points.value.length && !s.pending.value">
              <td colspan="6" class="px-2 py-3 text-center text-base-content/60">{{ t('edit.georef.noControlPointsYet') }}</td>
            </tr>
          </tbody>
        </table>
      </div>

      <!-- 錯誤點檢查（彙整；使用者 2026-11-22 把方法、點數的說明併進來）：操作訊息、點數、偏離、翻摺（翻面）、方法提醒 -->
      <div role="status" class="flex flex-col gap-1 rounded border px-2 py-1.5 text-xs"
           :class="sum.problems ? 'border-[#c2410c] bg-[#fff7ed] text-[#1f2328]' : 'border-base-content/20 bg-base-200/50'" data-testid="georef-check">
        <div class="flex items-center gap-1.5">
          <span class="font-semibold">{{ t('edit.georef.errorCheck') }}</span>
          <button type="button" class="info-btn size-5!" data-georef-note :aria-label="t('edit.georef.aboutErrorCheck')" :title="t('edit.georef.help')" :aria-expanded="note?.id === 'check'" data-testid="georef-note-check" @click="toggleNote('check', $event)">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 7.5v5.5M12 16.6v.1" /></svg>
          </button>
          <span class="flex-1" />
          <span class="rounded-full px-2 py-px font-semibold" :class="badge.cls" data-testid="georef-check-badge">{{ badge.text }}</span>
        </div>
        <p v-if="s.message.value" class="flex items-center gap-1.5 rounded px-1.5 py-0.5" :class="s.message.value.error ? 'bg-[#fdecea] text-[#b42318]' : 'bg-primary/10'" role="status" data-testid="georef-message">
          <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" class="shrink-0" aria-hidden="true"><circle cx="12" cy="12" r="7" /><path d="M12 2v4M12 18v4M2 12h4M18 12h4" /></svg>
          <span>{{ s.message.value.text }}</span>
        </p>
        <div class="grid grid-cols-[1rem_auto_minmax(0,1fr)] items-start gap-x-1.5 gap-y-0.5 leading-snug">
          <template v-for="row in [{ key: 'count', label: t('edit.georef.points'), line: sum.count }, { key: 'dev-note', label: t('edit.georef.deviation'), line: sum.dev }, { key: 'fold-note', label: sum.foldLabel, line: sum.fold }]" :key="row.key">
            <svg v-if="row.line.state === 'ok'" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="#1f7a45" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round" class="mt-0.5" role="img" :aria-label="STATE_NAME.ok"><path d="M5 12l5 5L20 7" /></svg>
            <svg v-else-if="row.line.state === 'warn'" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="#b93d0b" stroke-width="2.4" stroke-linejoin="round" class="mt-0.5" role="img" :aria-label="STATE_NAME.warn"><path d="M12 3l10 18H2z" /><path d="M12 10v5M12 18v.1" /></svg>
            <svg v-else width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" class="mt-0.5" :class="muted" role="img" :aria-label="STATE_NAME.wait"><circle cx="12" cy="12" r="8" /><path d="M12 8v4l2.5 2" /></svg>
            <span :class="row.line.state === 'warn' ? 'font-semibold text-[#9a3412]' : muted">{{ row.label }}</span>
            <span :class="row.line.state === 'warn' ? 'text-[#9a3412]' : ''" :data-state="row.line.state" :data-testid="`georef-${row.key}`">{{ row.line.text }}</span>
          </template>
        </div>
        <span v-if="sum.tip" class="border-t border-dashed pt-1" :class="[muted, sum.problems ? 'border-[#c2410c]/40' : 'border-base-content/20']" data-testid="georef-tip">{{ sum.tip }}</span>
      </div>
    </section>

    <!-- 預覽（使用者 2026-11-22 選方案 B＋D）：一列；眼睛開關、按住反過來（也可以按住空白鍵）、三角網（向量檔）、透明度 -->
    <section class="flex items-center gap-1.5 border-t border-base-content/15 px-3 py-2" :aria-label="t('edit.georef.preview')">
      <strong>{{ t('edit.georef.preview') }}</strong>
      <button type="button" class="info-btn" data-georef-note :aria-label="t('edit.georef.aboutPreview')" :title="t('edit.georef.help')" :aria-expanded="note?.id === 'preview'" data-testid="georef-note-preview" @click="toggleNote('preview', $event)">
        <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 7.5v5.5M12 16.6v.1" /></svg>
      </button>
      <button type="button" class="ib" :class="{ 'ib-solid': s.preview.value }" :aria-pressed="s.preview.value" :aria-label="t('edit.georef.previewGeoreferencingMainMap')"
              :title="t('edit.georef.previewGeoreferencingMainMap2', { preview: s.preview.value ? t('edit.georef.on') : t('edit.georef.off') })" data-testid="georef-preview" @click="s.preview.value = !s.preview.value">
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12z" /><circle cx="12" cy="12" r="3" /></svg>
      </button>
      <button type="button" class="ib touch-none select-none" :class="{ 'ib-solid': s.peek.value }" :aria-pressed="s.peek.value" :aria-label="t('edit.georef.holdTogglePreviewTemporarily')"
              :title="t('edit.georef.whileHeldPreviewTemporarilyReleased', { preview: s.preview.value ? t('edit.georef.hidden') : t('edit.georef.shown'), isVec: isVec ? '' : t('edit.georef.image') })" data-testid="georef-peek"
              @pointerdown.prevent="s.peek.value = true" @pointerup="s.peek.value = false" @pointerleave="s.peek.value = false" @pointercancel="s.peek.value = false">
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M4 5h16v14H4zM12 3v18" /><path d="M4 5h8v14H4z" fill="currentColor" fill-opacity="0.25" stroke="none" /></svg>
      </button>
      <button v-if="isVec" type="button" class="ib" :class="{ 'ib-solid': s.showMesh.value }" :aria-pressed="s.showMesh.value" :aria-label="t('edit.georef.showTriangleMesh')"
              :title="t('edit.georef.showTriangleMeshEdgesVirtual', { showMesh: s.showMesh.value ? t('edit.georef.on') : t('edit.georef.off') })" data-testid="georef-mesh" @click="s.showMesh.value = !s.showMesh.value">
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M3 19L12 4l9 15zM3 19l9-6 9 6M12 4v9" /></svg>
      </button>
      <label class="flex min-w-0 flex-1 items-center gap-1.5 text-xs" :class="{ 'text-base-content/50': !s.preview.value }" :title="isVec ? t('edit.georef.previewTransparency') : t('edit.georef.previewImageTransparency')">
        <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" class="shrink-0" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 3a9 9 0 0 1 0 18z" fill="currentColor" stroke="none" /></svg>
        <input v-model.number="s.previewTransparency.value" type="range" min="0" max="100" step="5" class="range range-xs min-w-0 flex-1"
               :aria-label="isVec ? t('edit.georef.previewTransparency') : t('edit.georef.previewImageTransparency')" data-testid="georef-preview-tr" />
        <span class="w-9 text-end">{{ s.previewTransparency.value }}%</span>
      </label>
    </section>

    <section class="flex items-center gap-2 border-t border-base-content/15 px-3 py-2.5" :aria-label="t('edit.georef.run')">
      <span class="flex-1"></span>
      <button v-if="!isVec" type="button" class="ib size-9!" :disabled="!canRun" :aria-label="t('edit.georef.exportImage')"
              :title="canRun ? t('edit.georef.exportImageResampleCurrentControl') : runTitle" data-testid="georef-export-image" @click="emit('export')">
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 5h11M4 5v14h16v-6M4 16l5-5 4 4 2-2 5 5M18 3v7M15 7l3 3 3-3" /></svg>
      </button>
      <!-- 唯一保留文字的按鈕：會結束對位模式、把影像（圖層）放到新位置（使用者 2026-11-22 同意） -->
      <button type="button" class="btn-solid flex min-h-9 items-center gap-1.5 rounded px-4 font-semibold disabled:opacity-50" :disabled="!canRun"
              :title="runTitle || t('edit.georef.moveNewPositionUsingCurrent', { isVec: isVec ? t('edit.georefFiles.layers') : t('edit.georef.image') })" data-testid="georef-run" @click="execute">
        <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12l5 5L20 7" /></svg>
        {{ t('edit.georef.runGeoreferencing') }}
      </button>
    </section>

    <!-- 區塊說明的便利貼 -->
    <Teleport to="body">
      <div v-if="note" data-georef-note role="dialog" :aria-label="t('edit.georef.about', { id: NOTE_TITLE[note.id] })" data-testid="georef-note-pop"
           class="sticky-note fixed z-[900] flex max-h-[70vh] flex-col gap-1 overflow-auto p-2.5 pt-3 text-xs leading-relaxed"
           :style="{ top: `${note.top}px`, left: `${note.left}px`, width: `${NOTE_W}px` }">
        <div class="flex items-start gap-1">
          <span class="min-w-0 flex-1 font-semibold">{{ NOTE_TITLE[note.id] }}</span>
          <button type="button" class="note-close" :aria-label="t('edit.georef.closeHelp')" :title="t('common.close')" data-testid="georef-note-close" @click="closeNote">X</button>
        </div>
        <ul class="list-disc ps-4">
          <template v-if="note.id === 'file'">
            <li>{{ t('edit.georef.saveStoresSystemYourOwn', { isVec: isVec ? t('edit.georef.read') : t('edit.georef.load') }) }}</li>
            <li>{{ t('edit.georef.exportDownloadGeorefJsonOther') }}</li>
            <li>{{ t('edit.georef.importReadGeorefJsonSomeone') }}</li>
            <li>{{ t('edit.georef.filledSaveButtonOrangeDot') }}</li>
          </template>
          <template v-else-if="note.id === 'method'">
            <li v-if="isVec">{{ t('edit.georef.vectorFilesUsePiecewiseAffine') }}</li>
            <li v-else>{{ t('edit.georef.eachMethodNeedsDifferentMinimum') }}</li>
            <li>{{ t('edit.georef.currentNumberPointsWhatWatch') }}</li>
          </template>
          <template v-else-if="note.id === 'points'">
            <li>{{ t('edit.georef.pressCrosshairStartPickingFirst', { isVec: isVec ? t('edit.georef.vectorsSnapsVertices') : t('edit.georef.image2') }) }}</li>
            <li>{{ t('edit.georef.youCanAlsoClickCoordinates') }}</li>
            <li>{{ t('edit.georef.placedControlPointsCanDragged') }}</li>
            <li v-if="s.canSnap">{{ t('edit.georef.magnetWhenPickingDraggingTarget') }}</li>
            <li>{{ t('edit.georef.clickRowTableMainMap', { isVec: isVec ? t('edit.georef.vectors') : t('edit.georef.image') }) }}</li>
            <li v-if="isVec">{{ t('edit.georef.thereAlso8VirtualControl') }}</li>
          </template>
          <template v-else-if="note.id === 'check'">
            <li>{{ t('edit.georef.pointsHowManyUseHow') }}</li>
            <li>{{ t('edit.georef.deviationHowManyMetersEach') }}</li>
            <li v-if="isVec">{{ t('edit.georef.flippedTriangleMainMapSide') }}</li>
            <li v-else>{{ t('edit.georef.foldingWhetherTransformedImageFolds') }}</li>
            <li>{{ t('edit.georef.greenTickNoProblemOrange') }}</li>
            <li>{{ t('edit.georef.whilePickingTypingTopLine') }}</li>
          </template>
          <template v-else>
            <li>{{ t('edit.georef.eyePreviewGeoreferencingMainMap', { isVec: isVec ? t('edit.georef.dashed') : t('edit.georef.image') }) }}</li>
            <li>{{ t('edit.georef.halfSquareHoldHidePreview') }}</li>
            <li v-if="isVec">{{ t('edit.georef.triangleMeshDrawnBothSides') }}</li>
            <li>{{ t('edit.georef.sliderPreviewSTransparency') }}</li>
          </template>
        </ul>
      </div>
    </Teleport>

    <!-- 結束對位模式：有未儲存的變更時先問（使用者 2026-11-19 同意照建議） -->
    <Teleport to="body">
      <div v-if="askClose" class="fixed inset-0 z-[60] flex items-center justify-center bg-base-content/30 p-4" role="alertdialog" aria-labelledby="georef-ask-title" data-testid="georef-ask-close">
        <div class="w-full max-w-sm rounded-lg border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-lg">
          <h2 id="georef-ask-title" class="mb-2 font-semibold">{{ t('edit.georef.discardUnsavedChanges') }}</h2>
          <p class="mb-3">{{ t('edit.georef.controlPointsMethodWereChanged', { isVec: isVec ? t('edit.georefFiles.layers') : t('edit.georef.image') }) }}</p>
          <div class="flex justify-end gap-2">
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" data-testid="georef-ask-stay" @click="askClose = false">{{ t('edit.georef.keepGeoreferencing') }}</button>
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" data-testid="georef-ask-save" @click="saveAndClose">{{ t('edit.georef.saveLeave') }}</button>
            <button type="button" class="note-close-btn rounded px-3 py-1" data-testid="georef-ask-discard" @click="askClose = false; emit('close')">{{ t('edit.georef.discardLeave') }}</button>
          </div>
        </div>
      </div>

      <!-- 匯入定位檔：寬高相同但 SHA-256 不同要確認；已有控制點問取代或合併（決策紀錄第 35 條「存檔與交換檔」） -->
      <div v-if="askImport" class="fixed inset-0 z-[60] flex items-center justify-center bg-base-content/30 p-4" role="alertdialog" aria-labelledby="georef-import-title" data-testid="georef-ask-import">
        <div class="flex w-full max-w-md flex-col gap-2.5 rounded-lg border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-lg">
          <h2 id="georef-import-title" class="font-semibold">{{ t('edit.georef.importGeoreferenceFile2', { fileName: askImport.fileName }) }}</h2>
          <p class="text-[13px] text-base-content/80">
            {{ t('edit.georef.controlPointsMethodCreated', { n: askImport.x.points.length, method: methodName(askImport.x.method), createdBy: askImport.x.createdBy || t('edit.georef.unknown'), importWhen }) }}
          </p>
          <p v-if="askImport.level === 'similar'" class="rounded border border-warning/60 px-2.5 py-1.5 [color:#9a3412]" data-testid="georef-import-similar">
            <template v-if="isVec">
              {{ t('edit.georef.fileRecordedGeoreferenceFileHas', { file: askImport.x.file.name, n: s.vector?.meta.layers.length }) }}
            </template>
            <template v-else>
              {{ t('edit.georef.imageRecordedGeoreferenceFileHas', { file: askImport.x.file.name, width: s.image?.width, height: s.image?.height }) }}
            </template>
          </p>
          <p v-if="s.points.value.length">{{ t('edit.georef.alreadyHasControlPointsReplace', { isVec: isVec ? t('edit.georef.file') : t('edit.georef.image3'), n: s.points.value.length }) }}</p>
          <p class="text-xs text-base-content/70">{{ t('edit.georef.afterImportingPressSaveKeep') }}</p>
          <div class="flex justify-end gap-2">
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" data-testid="georef-import-cancel" @click="askImport = null">{{ t('common.cancel') }}</button>
            <template v-if="s.points.value.length">
              <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" data-testid="georef-import-merge" @click="doImport('merge')">{{ t('edit.georef.merge') }}</button>
              <button type="button" class="btn-solid rounded px-3 py-1" data-testid="georef-import-replace" @click="doImport('replace')">{{ t('edit.georef.replace') }}</button>
            </template>
            <button v-else type="button" class="btn-solid rounded px-3 py-1" data-testid="georef-import-replace" @click="doImport('replace')">{{ t('edit.georef.import') }}</button>
          </div>
        </div>
      </div>

      <!-- 執行對位的進度與錯誤（設計稿 4a、4b） -->
      <div v-if="s.run.value" class="fixed inset-0 z-[60] flex items-center justify-center bg-base-content/30 p-4" role="dialog" :aria-label="t('edit.georef.runGeoreferencing')" data-testid="georef-run-dialog">
        <div class="flex w-full max-w-lg flex-col gap-3.5 rounded-lg border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-lg">
          <h2 class="text-base font-semibold">{{ t('edit.georef.runGeoreferencing') }}</h2>
          <div class="flex flex-col gap-0.5 rounded bg-base-200/60 px-2.5 py-2 text-[13px]">
            <span>{{ t('common.labeled', { label: subjectName, text: s.title }) }}</span>
            <span class="text-base-content/70">{{ t('edit.georef.methodControlPointsUse', { usedName, n: s.points.value.length, used: a.used.length }) }}</span>
          </div>
          <ol class="flex flex-col gap-2.5" :aria-label="t('edit.georef.progress')">
            <li v-for="(st, i) in s.runSteps" :key="st.key" class="flex items-start gap-2.5" :data-testid="`georef-step-${st.key}`"
                :data-state="s.run.value.failedAt === i ? 'failed' : i < s.run.value.step ? 'done' : i === s.run.value.step && s.run.value.failedAt === null ? 'running' : 'waiting'">
              <span v-if="s.run.value.failedAt === i" class="flex size-5 shrink-0 items-center justify-center rounded-full bg-[#b42318] text-xs text-white" aria-hidden="true">✕</span>
              <span v-else-if="i < s.run.value.step" class="flex size-5 shrink-0 items-center justify-center rounded-full bg-[#1f7a45] text-xs text-white" aria-hidden="true">✓</span>
              <span v-else-if="i === s.run.value.step && s.run.value.failedAt === null" class="size-5 shrink-0 rounded-full border-2 border-primary" aria-hidden="true" />
              <span v-else class="size-5 shrink-0 rounded-full border-2 border-base-content/40" aria-hidden="true" />
              <span class="flex-1" :class="[s.run.value.failedAt === i ? 'font-semibold text-[#b42318]' : '', i > s.run.value.step || (s.run.value.failedAt !== null && i > s.run.value.failedAt) ? 'text-base-content/60' : '']">
                {{ st.name }}{{ s.run.value.failedAt !== null && i > s.run.value.failedAt ? t('edit.georef.notRun') : '' }}
                <span v-if="st.detail" class="block text-xs text-base-content/70">{{ st.detail }}</span>
              </span>
            </li>
          </ol>
          <div v-if="s.run.value.error" role="alert" class="flex gap-2.5 rounded-lg border border-[#b42318] bg-[#fff5f4] p-3 text-[#1f2328]" data-testid="georef-run-error">
            <div class="flex flex-col gap-1.5">
              <strong class="text-[#b42318]">{{ s.run.value.error.title }}</strong>
              <span>{{ s.run.value.error.detail }}</span>
              <span class="text-xs text-[#4a505c]">{{ s.run.value.error.note }}</span>
            </div>
          </div>
          <p v-else class="text-xs text-base-content/70">{{ t('edit.georef.whenDoneClosesAutomaticallyLeaves', { isVec: isVec ? t('edit.georefFiles.layers') : t('edit.georef.image'), runElapsed }) }}</p>
          <div v-if="s.run.value.error" class="flex justify-end">
            <button type="button" class="btn-solid rounded px-4 py-1.5 font-semibold" data-testid="georef-run-close" @click="s.run.value = null">{{ t('common.close') }}</button>
          </div>
        </div>
      </div>
    </Teleport>
  </aside>
</template>

<style scoped>
/* 圖示按鈕 .ib、.ib-sm、.ib-solid 在 styles/main.css（圖層側欄也用；2026-11-23 搬過去） */
/* 區塊標題後的圓圈驚嘆號；打開便利貼時是黃底 */
.info-btn {
  display: inline-flex;
  flex-shrink: 0;
  align-items: center;
  justify-content: center;
  width: 1.375rem;
  height: 1.375rem;
  border-radius: 9999px;
  color: color-mix(in oklab, var(--color-base-content) 70%, transparent);
}
.info-btn:hover {
  background: color-mix(in oklab, var(--color-base-content) 10%, transparent);
}
.info-btn[aria-expanded='true'] {
  background: #fff176;
  color: #5c5630;
}
.badge-warn {
  background: #b93d0b;
  color: #fff;
}
.badge-ok {
  background: #e6f4ea;
  color: #1f7a45;
}
.badge-wait {
  background: color-mix(in oklab, var(--color-base-content) 10%, transparent);
  color: color-mix(in oklab, var(--color-base-content) 75%, transparent);
}
</style>
