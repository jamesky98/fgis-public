<script setup lang="ts">
// 臨時圖層整批匯入成系統圖徵（0135；決策紀錄第 48 條第 5 節）：範圍 → 分類（整個圖層一個，或依欄位的值）→ 欄位對應 → 試算 → 匯入（分段送、顯示進度）。
// 下面是匯入紀錄：可以撤銷整批（只刪沒人改過的，改過的列出原因）。規則都在資料庫，這裡只組資料與顯示結果。
// 0136：外部識別碼對到既有的圖徵就更新（人工改過的欄位不動、列為差異），差異在匯入紀錄逐筆決定。
import { computed, onMounted, ref, watch } from 'vue'
import { locale, serverText, t } from '@/shared/i18n'
import type { AttrDef } from '@/shared/attrs'
import {
  typeLabel, typeOrder, type EditOptions, type ImportBatch, type ImportCheckResult, type ImportConflict, type ImportMissing, type ImportProblem,
  type ImportRowResult, type ImportUndo,
} from '@/shared/edit/api'
import type { AttrCtl } from './attrCtl'
import type { TempLayer } from './vectorImport'
import { exportRows } from './vectorExport'
import {
  buildRows, checkSummary, chunks, conflictValue, distinctValues, emptyMapping, extsOf, loadMapping, MAX_BATCH, reasonCounts, saveMapping,
  type ImportMapping, type ImportRow, type Skipped,
} from './featureImport'

export type ImportApi = {
  importCheck: (srid: number, scheme: string | null, rows: ImportRow[]) => Promise<ImportCheckResult[]>
  importBegin: (b: { fileName: string; layerName: string; sha256: string | null; srid: number; scheme: string | null; mapping: unknown; nRows: number }) => Promise<number>
  importRows: (id: number, rows: ImportRow[]) => Promise<ImportRowResult[]>
  importFinish: (id: number) => Promise<ImportBatch>
  importUndo: (id: number) => Promise<ImportUndo>
  importBatches: () => Promise<ImportBatch[]>
  importProblems: (id: number) => Promise<ImportProblem[]>
  importMissing: (scheme: string, exts: string[]) => Promise<ImportMissing>
  importConflicts: (id: number) => Promise<ImportConflict[]>
  importResolve: (id: number, ids: number[], take: boolean) => Promise<{ results: { id: number; ok: boolean; error?: string }[]; review?: { id: number; status: string } }>
  attrDefs: (code: string) => Promise<AttrDef[]>
}

const props = defineProps<{ temps: TempLayer[]; ctl: AttrCtl; initialId: string; options: EditOptions; api: ImportApi; me: string }>()
const emit = defineEmits<{ close: []; done: [text: string] }>()

const layerId = ref(props.temps.find((x) => x.id === props.initialId && x.located)?.id ?? props.temps.find((x) => x.located)?.id ?? '')
const tl = computed(() => props.temps.find((x) => x.id === layerId.value) ?? null)
const work = computed(() => (tl.value ? props.ctl.workOf(tl.value.id) : null))
const scope = ref<'all' | 'selected'>(tl.value?.selected.size ? 'selected' : 'all')
const planeRows = computed(() => (tl.value ? exportRows(tl.value.plane, tl.value.selected, scope.value) : []))
const fields = computed(() => work.value?.fields ?? [])
const fieldNames = computed(() => fields.value.map((f) => f.name))

const m = ref<ImportMapping>(emptyMapping())
function resetMapping() {
  const saved = loadMapping(fieldNames.value)
  m.value = saved ?? { ...emptyMapping(), scheme: tl.value?.fileName ?? '' }
}
watch(layerId, resetMapping, { immediate: true })

/** 能選的分類：改走通用編輯的主要分類底下、還能新選的（同新增圖徵的選單） */
const typeChoices = computed(() => {
  const lt = props.options.layerTypes ?? []
  const ok = new Set(lt.filter((x) => x.selectable !== false).map((x) => x.code))
  // types 只有地標的分類樹；建物、交通、水系等的分類只在 layerTypes（2026-12-09 實機發現選不到建物）
  const known = new Set(props.options.types.map((x) => x.code))
  const all = [...props.options.types, ...lt.filter((x) => !known.has(x.code))]
  return typeOrder(all).filter((x) => ok.has(x.code)).map((x) => ({ code: x.code, label: typeLabel(all, x.code) }))
})
const values = computed(() => (work.value && m.value.typeField ? distinctValues(work.value, m.value.typeField, planeRows.value) : []))

const defs = ref<AttrDef[]>([])
watch(() => (m.value.typeMode === 'one' ? m.value.type : ''), async (code) => {
  defs.value = []
  if (!code) return
  try {
    defs.value = await props.api.attrDefs(code)
  } catch {
    defs.value = []
  }
}, { immediate: true })

// ---------------------------------------------------------------- 試算
type Check = { rows: ImportRow[]; planeOf: number[]; skipped: Skipped[]; results: ImportCheckResult[]; missing: ImportMissing | null }
const check = ref<Check | null>(null)
const skipDups = ref(true)
const busy = ref(false)
const progress = ref<{ done: number; total: number; label: string } | null>(null)
const error = ref('')
watch([m, layerId, scope], () => (check.value = null), { deep: true })

const ready = computed(() => !!tl.value && !!work.value && planeRows.value.length > 0 && planeRows.value.length <= MAX_BATCH &&
  (m.value.typeMode === 'one' ? !!m.value.type : !!m.value.typeField && Object.values(m.value.typeMap).some((x) => !!x)) &&
  (!m.value.ext || !!m.value.scheme.trim()))

function build() {
  return buildRows({ mapping: m.value, work: work.value!, plane: tl.value!.plane, planeRows: planeRows.value, forward: tl.value!.forward, srid: tl.value!.srid, defs: defs.value })
}

async function runCheck() {
  if (!ready.value) return
  error.value = ''
  busy.value = true
  try {
    const b = build()
    const results: ImportCheckResult[] = []
    const parts = chunks(b.rows)
    progress.value = { done: 0, total: b.rows.length, label: t('edit.fimport.checking') }
    for (const p of parts) {
      results.push(...await props.api.importCheck(tl.value!.srid, m.value.scheme.trim() || null, p))
      progress.value = { ...progress.value, done: results.length }
    }
    const scheme = m.value.scheme.trim()
    // 0136：同一種外部識別碼、新版裡已經沒有的（不動，列出來）
    const missing = m.value.ext && scheme ? await props.api.importMissing(scheme, extsOf(b.rows)) : null
    check.value = { ...b, results, missing }
    saveMapping(fieldNames.value, m.value)
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    busy.value = false
    progress.value = null
  }
}

const okRows = computed(() => check.value?.results.filter((r) => r.ok) ?? [])
const summary = computed(() => checkSummary(check.value?.results ?? []))
const dupRows = computed(() => okRows.value.filter((r) => r.dups.length > 0))
const toSend = computed(() => {
  if (!check.value) return [] as ImportRow[]
  const ok = new Set((skipDups.value ? okRows.value.filter((r) => r.dups.length === 0) : okRows.value).map((r) => r.row))
  return check.value.rows.filter((r) => ok.has(r.row))
})
const blocked = computed(() => {
  if (!check.value) return []
  return reasonCounts([...check.value.skipped.map((s) => s.reason), ...check.value.results.filter((r) => !r.ok).map((r) => serverText(r.error ?? ''))])
})
const nBlocked = computed(() => (check.value ? check.value.skipped.length + check.value.results.filter((r) => !r.ok).length : 0))
/** 疑似重複的前幾筆：臨時圖層的第幾筆、名稱、和哪幾筆系統圖徵 */
const dupList = computed(() => dupRows.value.slice(0, 20).map((r) => {
  const row = check.value!.rows[r.row]
  return { plane: check.value!.planeOf[r.row] + 1, name: row.name ?? '', with: r.dups.map((d) => `${d.name ?? ''}#${d.id}`).join(t('common.listSep')) }
}))

// ---------------------------------------------------------------- 匯入
const result = ref<{ id: number; ok: number; failed: number; new: number; update: number; same: number; conflicts: number; review: number | null } | null>(null)
async function runImport() {
  if (!check.value || toSend.value.length === 0 || !tl.value) return
  error.value = ''
  busy.value = true
  // 重新編號：資料庫的列號是這一批的序號（0 起）
  const rows = toSend.value.map((r, i) => ({ ...r, row: i }))
  let id = 0
  let ok = 0
  let failed = 0
  const all: ImportRowResult[] = []
  try {
    id = await props.api.importBegin({
      fileName: tl.value.fileName, layerName: tl.value.layerName, sha256: tl.value.sha256 || null, srid: tl.value.srid,
      scheme: m.value.scheme.trim() || null, mapping: m.value, nRows: rows.length,
    })
    progress.value = { done: 0, total: rows.length, label: t('edit.fimport.importing') }
    for (const p of chunks(rows)) {
      const res = await props.api.importRows(id, p)
      all.push(...res)
      ok += res.filter((r) => r.ok).length
      failed += res.filter((r) => !r.ok).length
      progress.value = { ...progress.value, done: ok + failed }
    }
    const fin = await props.api.importFinish(id)
    const sm = checkSummary(all)
    // 0139：審查開關打開時還沒寫入，整批送審（核可後才寫）
    const review = fin.review?.id ?? null
    result.value = { id, ok, failed, new: sm.new, update: sm.update, same: sm.same, conflicts: sm.conflicts, review }
    // 匯入完就收起試算結果：同一份不能再送一次
    check.value = null
    emit('done', review ? t('edit.fimport.queuedNotice', { n: ok, batch: review }) : t('edit.fimport.doneNotice', { n: ok }))
  } catch (e) {
    // 中斷時已寫入的留在同一批（可以撤銷）
    error.value = id ? t('edit.fimport.interrupted', { id, n: ok, msg: (e as Error).message }) : (e as Error).message
  } finally {
    busy.value = false
    progress.value = null
    await loadBatches()
  }
}

// ---------------------------------------------------------------- 匯入紀錄
const batches = ref<ImportBatch[]>([])
const confirmUndo = ref<number | null>(null)
const problems = ref<{ id: number; list: ImportProblem[] } | null>(null)
async function loadBatches() {
  try {
    batches.value = await props.api.importBatches()
  } catch {
    batches.value = []
  }
}
onMounted(loadBatches)
async function undo(id: number) {
  confirmUndo.value = null
  error.value = ''
  busy.value = true
  try {
    const u = await props.api.importUndo(id)
    if (u.review) {   // 0139：審查開關打開時撤銷也要送審
      emit('done', t('edit.fimport.undoQueued', { batch: u.review.id }))
      return
    }
    const base = t('edit.fimport.undone2', { n: u.deleted, restored: u.restored ?? 0 })
    emit('done', u.kept.length ? base + t('common.semi') + t('edit.fimport.undoneKept2', { kept: u.kept.length }) : base)
    if (u.kept.length) problems.value = { id, list: u.kept.map((k) => ({ row: k.row, status: 'kept', id: k.id, error: k.error })) }
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    busy.value = false
    await loadBatches()
  }
}
async function showProblems(id: number) {
  try {
    problems.value = { id, list: await props.api.importProblems(id) }
  } catch (e) {
    error.value = (e as Error).message
  }
}
// ---------------------------------------------------------------- 差異（0136）：逐筆採用新值或保留現值
const conflicts = ref<{ id: number; list: ImportConflict[]; errors: Record<number, string> } | null>(null)
const typeName = (code: string) => {
  const all = [...props.options.types, ...(props.options.layerTypes ?? [])]
  return all.some((x) => x.code === code) ? typeLabel(all, code) : code
}
async function showConflicts(id: number) {
  error.value = ''
  try {
    conflicts.value = { id, list: await props.api.importConflicts(id), errors: {} }
  } catch (e) {
    error.value = (e as Error).message
  }
}
const openConflicts = computed(() => conflicts.value?.list.filter((c) => c.status === 'open') ?? [])
async function resolve(ids: number[], take: boolean) {
  if (!conflicts.value || !ids.length) return
  const id = conflicts.value.id
  busy.value = true
  error.value = ''
  try {
    const { results: res, review } = await props.api.importResolve(id, ids, take)
    if (review) emit('done', t('edit.fimport.resolveQueued', { batch: review.id }))   // 0139：審查開關打開時送審
    const errors: Record<number, string> = {}
    for (const r of res) if (!r.ok) errors[r.id] = serverText(r.error ?? '')
    conflicts.value = { id, list: await props.api.importConflicts(id), errors }
    const okN = res.filter((r) => r.ok).length
    if (okN) emit('done', t(take ? 'edit.fimport.tookN' : 'edit.fimport.keptN', { n: okN }))
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    busy.value = false
    await loadBatches()
  }
}
const PATH_LABEL: Record<string, string> = {
  name: t('edit.fimport.fName'), name_en: t('edit.fimport.fNameEn'), exist_from: t('edit.fimport.fExistFrom'),
  type: t('edit.fimport.typeTitle'), geom: t('edit.fimport.pShape'),
}
const pathLabel = (c: ImportConflict) => PATH_LABEL[c.path] ?? (c.path.startsWith('attrs.') ? (c.attrName ?? t('edit.fimport.pAttr', { id: c.path.slice(6) })) : c.path)
const conflictStatus = (s: ImportConflict['status']) =>
  ({ open: '', take_incoming: t('edit.fimport.cTook'), keep_current: t('edit.fimport.cKept'), obsolete: t('edit.fimport.cObsolete') })[s]

const statusName = (s: ImportBatch['status']) =>
  ({ running: t('edit.fimport.stRunning'), done: t('edit.fimport.stDone'), undone: t('edit.fimport.stUndone'), partly_undone: t('edit.fimport.stPartly'),
     staged: t('edit.fimport.stStaged'), pending: t('edit.fimport.stPending'), rejected: t('edit.fimport.stRejected') })[s]
const fmtTime = (s: string) => new Intl.DateTimeFormat(locale(), { timeZone: 'Asia/Taipei', dateStyle: 'short', timeStyle: 'short' }).format(new Date(s))
const n = (x: number) => x.toLocaleString('en-US')
const FIELD_LABEL = { name: t('edit.fimport.fName'), nameEn: t('edit.fimport.fNameEn'), existFrom: t('edit.fimport.fExistFrom'), ext: t('edit.fimport.fExt') }
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="fimport-title"
         data-testid="fimport-dialog" @keydown.esc="!busy && emit('close')">
      <div class="flex max-h-full w-full max-w-2xl flex-col overflow-hidden rounded border border-base-content/20 bg-base-100 text-sm text-base-content shadow-xl">
        <div class="flex items-center gap-2 border-b border-base-content/10 px-4 py-3">
          <h2 id="fimport-title" class="text-base font-semibold">{{ t('edit.fimport.title') }}</h2>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :disabled="busy" :aria-label="t('common.close')"
                  data-testid="fimport-close" @click="emit('close')">✕</button>
        </div>

        <div class="flex min-h-0 flex-col gap-4 overflow-y-auto px-4 py-3">
          <p class="text-xs text-base-content/70">{{ t('edit.fimport.intro') }}</p>

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <label class="flex flex-col gap-1"><span class="font-semibold">{{ t('edit.fimport.layer') }}</span>
              <select v-model="layerId" class="select select-sm" data-testid="fimport-layer">
                <option v-for="x in temps" :key="x.id" :value="x.id" :disabled="!x.located">{{ x.title }}{{ x.located ? '' : t('edit.fimport.unlocated') }}</option>
              </select>
            </label>
            <fieldset class="flex flex-col gap-1"><legend class="mb-1 font-semibold">{{ t('edit.fimport.scope') }}</legend>
              <div class="flex flex-wrap gap-x-4">
                <label class="flex items-center gap-1.5"><input v-model="scope" type="radio" value="all" class="radio radio-xs" data-testid="fimport-scope-all" />{{ t('edit.vexport.scopeAll') }}</label>
                <label class="flex items-center gap-1.5"><input v-model="scope" type="radio" value="selected" class="radio radio-xs" :disabled="!tl?.selected.size" data-testid="fimport-scope-selected" />{{ t('edit.vexport.scopeSelected') }}</label>
              </div>
              <span class="text-xs text-base-content/70" data-testid="fimport-count">{{ t('edit.fimport.count', { n: n(planeRows.length) }) }}</span>
              <span v-if="planeRows.length > MAX_BATCH" class="text-xs text-error">{{ t('edit.fimport.tooMany', { max: n(MAX_BATCH) }) }}</span>
            </fieldset>
          </div>

          <fieldset>
            <legend class="mb-1.5 font-semibold">{{ t('edit.fimport.typeTitle') }}</legend>
            <div class="flex flex-wrap gap-x-4">
              <label class="flex items-center gap-1.5"><input v-model="m.typeMode" type="radio" value="one" class="radio radio-xs" data-testid="fimport-type-one" />{{ t('edit.fimport.typeOne') }}</label>
              <label class="flex items-center gap-1.5"><input v-model="m.typeMode" type="radio" value="field" class="radio radio-xs" data-testid="fimport-type-field" />{{ t('edit.fimport.typeByField') }}</label>
            </div>
            <select v-if="m.typeMode === 'one'" v-model="m.type" class="select select-sm mt-1.5 w-full" data-testid="fimport-type">
              <option value="">{{ t('edit.fimport.pickType') }}</option>
              <option v-for="c in typeChoices" :key="c.code" :value="c.code">{{ c.label }}</option>
            </select>
            <template v-else>
              <select v-model="m.typeField" class="select select-sm mt-1.5 w-full" data-testid="fimport-type-field-key">
                <option :value="null">{{ t('edit.fimport.pickField') }}</option>
                <option v-for="f in fields" :key="f.key" :value="f.key">{{ f.name }}</option>
              </select>
              <table v-if="values.length" class="mt-1.5 w-full border-collapse">
                <tbody>
                  <tr v-for="v in values" :key="v.value" class="border-b border-base-content/10">
                    <td class="px-2 py-1">{{ v.value || t('edit.fimport.blank') }}<span class="text-xs text-base-content/60">{{ t('common.paren', { text: n(v.n) }) }}</span></td>
                    <td class="px-2 py-1"><select v-model="m.typeMap[v.value]" class="select select-xs w-full" :aria-label="v.value" :data-testid="`fimport-map-${v.value}`">
                      <option value="">{{ t('edit.fimport.skipValue') }}</option>
                      <option v-for="c in typeChoices" :key="c.code" :value="c.code">{{ c.label }}</option>
                    </select></td>
                  </tr>
                </tbody>
              </table>
            </template>
          </fieldset>

          <fieldset>
            <legend class="mb-1.5 font-semibold">{{ t('edit.fimport.fieldsTitle') }}</legend>
            <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
              <label v-for="k in (['name', 'nameEn', 'existFrom', 'ext'] as const)" :key="k" class="flex flex-col gap-0.5">
                <span>{{ FIELD_LABEL[k] }}</span>
                <select v-model="m[k]" class="select select-sm" :data-testid="`fimport-f-${k}`">
                  <option :value="null">{{ t('edit.fimport.none') }}</option>
                  <option v-for="f in fields" :key="f.key" :value="f.key">{{ f.name }}</option>
                </select>
              </label>
              <label v-if="m.ext" class="flex flex-col gap-0.5"><span>{{ t('edit.fimport.scheme') }}</span>
                <input v-model="m.scheme" class="input input-sm" maxlength="60" data-testid="fimport-scheme" /></label>
            </div>
            <template v-if="m.typeMode === 'one' && defs.length">
              <h3 class="mt-3 mb-1 text-xs font-semibold">{{ t('edit.fimport.attrsTitle') }}</h3>
              <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
                <label v-for="d in defs" :key="d.id" class="flex flex-col gap-0.5"><span>{{ d.name }}<span v-if="d.unit" class="text-base-content/60">{{ t('common.paren', { text: d.unit }) }}</span></span>
                  <select v-model="m.attrs[String(d.id)]" class="select select-sm" :data-testid="`fimport-attr-${d.id}`">
                    <option :value="undefined">{{ t('edit.fimport.none') }}</option>
                    <option v-for="f in fields" :key="f.key" :value="f.key">{{ f.name }}</option>
                  </select>
                </label>
              </div>
            </template>
            <p v-else-if="m.typeMode === 'field'" class="mt-2 text-xs text-base-content/70">{{ t('edit.fimport.attrsOneOnly') }}</p>
          </fieldset>

          <div v-if="progress" class="flex flex-col gap-1" data-testid="fimport-progress">
            <span>{{ progress.label }} {{ n(progress.done) }} ／ {{ n(progress.total) }}</span>
            <progress class="progress progress-primary w-full" :value="progress.done" :max="progress.total"></progress>
          </div>

          <section v-if="check" class="rounded border border-base-content/20 p-3" data-testid="fimport-check">
            <h3 class="mb-1 font-semibold">{{ t('edit.fimport.checkTitle') }}</h3>
            <ul class="list-disc ps-5">
              <li data-testid="fimport-ok">{{ t('edit.fimport.okN', { n: n(okRows.length) }) }}
                <ul v-if="summary.update || summary.same" class="list-[circle] ps-5 text-xs" data-testid="fimport-actions">
                  <li>{{ t('edit.fimport.newN', { n: n(summary.new) }) }}</li>
                  <li>{{ t('edit.fimport.updateN', { n: n(summary.update) }) }}</li>
                  <li>{{ t('edit.fimport.sameN', { n: n(summary.same) }) }}</li>
                </ul>
              </li>
              <li v-if="summary.conflicts" data-testid="fimport-conflicts">{{ t('edit.fimport.conflictN', { rows: n(summary.conflictRows), n: n(summary.conflicts) }) }}</li>
              <li v-if="check.missing" data-testid="fimport-missing">{{ t('edit.fimport.missingN', { n: n(check.missing.n) }) }}
                <ul v-if="check.missing.items.length" class="list-[circle] ps-5 text-xs">
                  <li v-for="x in check.missing.items.slice(0, 10)" :key="x.id">{{ x.ext }}{{ t('common.sep') }}{{ x.name ?? '' }}#{{ x.id }}</li>
                </ul>
              </li>
              <li data-testid="fimport-blocked">{{ t('edit.fimport.blockedN', { n: n(nBlocked) }) }}
                <ul v-if="blocked.length" class="list-[circle] ps-5 text-xs">
                  <li v-for="b in blocked.slice(0, 10)" :key="b.reason">{{ b.reason }}{{ t('common.paren', { text: n(b.n) }) }}</li>
                </ul>
              </li>
              <li data-testid="fimport-dups">{{ t('edit.fimport.dupN', { n: n(dupRows.length) }) }}
                <ul v-if="dupList.length" class="list-[circle] ps-5 text-xs">
                  <li v-for="d in dupList" :key="d.plane">{{ t('edit.fimport.dupItem', { row: d.plane, name: d.name, with: d.with }) }}</li>
                </ul>
              </li>
            </ul>
            <label v-if="dupRows.length" class="mt-2 flex items-center gap-1.5"><input v-model="skipDups" type="checkbox" class="checkbox checkbox-xs" data-testid="fimport-skip-dups" />{{ t('edit.fimport.skipDups') }}</label>
          </section>

          <p v-if="result" class="rounded bg-success/15 px-2 py-1" data-testid="fimport-result">{{ t('edit.fimport.result2', {
            id: result.id, new: n(result.new), update: n(result.update), same: n(result.same), failed: n(result.failed), conflicts: n(result.conflicts) }) }}
            <span v-if="result.review" class="block" data-testid="fimport-queued">{{ t('edit.fimport.queued', { batch: result.review }) }}</span></p>
          <p v-if="error" class="whitespace-pre-line text-error" role="alert" data-testid="fimport-error">{{ error }}</p>

          <div class="flex flex-wrap justify-end gap-2">
            <button type="button" class="btn btn-sm" :disabled="!ready || busy" data-testid="fimport-check-btn" @click="runCheck">{{ t('edit.fimport.checkBtn') }}</button>
            <button type="button" class="btn btn-sm btn-primary" :disabled="!check || busy || toSend.length === 0" data-testid="fimport-go"
                    @click="runImport">{{ t('edit.fimport.go', { n: n(toSend.length) }) }}</button>
          </div>

          <section class="border-t border-base-content/10 pt-3" :aria-label="t('edit.fimport.history')">
            <h3 class="mb-1.5 font-semibold">{{ t('edit.fimport.history') }}</h3>
            <p v-if="!batches.length" class="text-xs text-base-content/70">{{ t('edit.fimport.noHistory') }}</p>
            <table v-else class="w-full border-collapse text-xs">
              <tbody>
                <tr v-for="b in batches" :key="b.id" class="border-b border-base-content/10" :data-testid="`fimport-batch-${b.id}`">
                  <td class="px-1 py-1 tabular-nums">#{{ b.id }}</td>
                  <td class="px-1 py-1">{{ b.fileName }}<span v-if="b.layerName"> › {{ b.layerName }}</span>
                    <span class="block text-base-content/60">{{ fmtTime(b.createdAt) }}<span v-if="b.createdBy !== me"> · {{ b.createdBy }}</span></span></td>
                  <td class="px-1 py-1">{{ statusName(b.status) }}
                    <span class="block text-base-content/60">{{ t('edit.fimport.batchCounts', { ok: n(b.nOk), failed: n(b.nFailed), undone: n(b.nUndone), kept: n(b.nKept) }) }}</span>
                    <span v-if="b.nUpdated || b.nSame" class="block text-base-content/60">{{ t('edit.fimport.batchActions', { new: n(b.nNew ?? 0), update: n(b.nUpdated ?? 0), same: n(b.nSame ?? 0) }) }}</span></td>
                  <td class="px-1 py-1 text-right whitespace-nowrap">
                    <button v-if="b.nConflicts" type="button" class="btn btn-xs btn-warning me-1" :data-testid="`fimport-conflicts-${b.id}`"
                            @click="showConflicts(b.id)">{{ t('edit.fimport.conflictsBtn', { n: n(b.nConflicts) }) }}</button>
                    <button v-if="b.nFailed || b.nKept" type="button" class="btn btn-xs" :data-testid="`fimport-problems-${b.id}`" @click="showProblems(b.id)">{{ t('edit.fimport.problems') }}</button>
                    <template v-if="b.status === 'running' || b.status === 'done' || b.status === 'partly_undone'">
                      <button v-if="confirmUndo !== b.id" type="button" class="btn btn-xs ms-1" :disabled="busy" :data-testid="`fimport-undo-${b.id}`"
                              @click="confirmUndo = b.id">{{ t('edit.fimport.undo') }}</button>
                      <button v-else type="button" class="btn btn-xs btn-error ms-1" :disabled="busy" :data-testid="`fimport-undo-sure-${b.id}`"
                              @click="undo(b.id)">{{ t('edit.fimport.undoSure', { n: n(b.nOk + b.nKept) }) }}</button>
                    </template>
                  </td>
                </tr>
              </tbody>
            </table>
            <div v-if="conflicts" class="mt-2 rounded border border-base-content/20 p-2 text-xs" data-testid="fimport-conflict-list">
              <div class="mb-1 flex flex-wrap items-center gap-1"><b>{{ t('edit.fimport.conflictsOf', { id: conflicts.id }) }}</b>
                <span class="text-base-content/70">{{ t('edit.fimport.conflictsHint') }}</span>
                <button type="button" class="ms-auto px-1" :aria-label="t('common.close')" @click="conflicts = null">✕</button></div>
              <div v-if="openConflicts.length > 1" class="mb-1 flex gap-1">
                <button type="button" class="btn btn-xs" :disabled="busy" data-testid="fimport-take-all" @click="resolve(openConflicts.map((c) => c.id), true)">{{ t('edit.fimport.takeAll') }}</button>
                <button type="button" class="btn btn-xs" :disabled="busy" data-testid="fimport-keep-all" @click="resolve(openConflicts.map((c) => c.id), false)">{{ t('edit.fimport.keepAll') }}</button>
              </div>
              <table class="w-full border-collapse">
                <tbody class="max-h-60">
                  <tr v-for="c in conflicts.list" :key="c.id" class="border-b border-base-content/10 align-top" :data-testid="`fimport-conflict-${c.id}`">
                    <td class="px-1 py-1">{{ c.name ?? '' }}<span class="text-base-content/60">#{{ c.featureId }}</span></td>
                    <td class="px-1 py-1 font-semibold">{{ pathLabel(c) }}</td>
                    <td class="px-1 py-1">
                      <template v-if="c.path === 'geom'">{{ c.kindDiffers ? t('edit.fimport.geomKind') : c.shared ? t('edit.fimport.geomShared') : t('edit.fimport.geomDiff') }}</template>
                      <template v-else>{{ conflictValue(c.path, c.current, typeName) }} → <b>{{ conflictValue(c.path, c.incoming, typeName) }}</b></template>
                      <span v-if="conflicts.errors[c.id]" class="block text-error">{{ conflicts.errors[c.id] }}</span>
                    </td>
                    <td class="px-1 py-1 text-right whitespace-nowrap">
                      <template v-if="c.status === 'open'">
                        <button type="button" class="btn btn-xs" :disabled="busy" :data-testid="`fimport-take-${c.id}`" @click="resolve([c.id], true)">{{ t('edit.fimport.take') }}</button>
                        <button type="button" class="btn btn-xs ms-1" :disabled="busy" :data-testid="`fimport-keep-${c.id}`" @click="resolve([c.id], false)">{{ t('edit.fimport.keep') }}</button>
                      </template>
                      <span v-else class="text-base-content/60">{{ conflictStatus(c.status) }}</span>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
            <div v-if="problems" class="mt-2 rounded border border-base-content/20 p-2 text-xs" data-testid="fimport-problem-list">
              <div class="mb-1 flex"><b>{{ t('edit.fimport.problemsOf', { id: problems.id }) }}</b>
                <button type="button" class="ms-auto px-1" :aria-label="t('common.close')" @click="problems = null">✕</button></div>
              <ul class="max-h-40 overflow-y-auto">
                <li v-for="p in problems.list" :key="p.row">{{ t('edit.fimport.problemItem', { row: p.row + 1, id: p.id ?? '-', error: serverText(p.error) }) }}</li>
              </ul>
            </div>
          </section>
        </div>
      </div>
    </div>
  </Teleport>
</template>
