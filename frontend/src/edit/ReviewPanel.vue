<script setup lang="ts">
// 審查流程 R3（0137、0138；決策紀錄第 49 條第 7 節）：編輯頁右側邊欄的「審查」頁籤。
// 上半「我的修改」：自己這一批的操作、送審／撤回／放棄、退回原因；地圖上疊草稿（新增綠、修改橘、結束紅虛線、改之前灰虛線）。
// 下半「待審」（有 review 權限才有）：待審清單 → 選一批看每個圖徵的前後對照（屬性逐欄、形狀疊在地圖上）→ 核可或退回（要寫原因）。
// 規則（誰能審、狀態怎麼轉）都在資料庫；這裡只呼叫 API、顯示結果。
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { serverText, t } from '@/shared/i18n'
import { EDIT_BLOCKED_EVENT, EDIT_SAVED_EVENT, typeLabel, type createEditApi, type EditOptions, type ReviewBatch, type ReviewConflict, type ReviewFeatureDiff, type ReviewOp } from '@/shared/edit/api'
import { attrChanges, diffKind, diffSummary, fieldChanges, geomBbox, opLabelText, overlayItems, shapeChanges, valueText, type DiffKind, type FieldKey, type OverlayItem } from './reviewDiff'

const props = defineProps<{ api: ReturnType<typeof createEditApi>; options: EditOptions; canFeatEdit: boolean; canReview: boolean; active: boolean }>()
const emit = defineEmits<{
  /** 地圖上要疊的形狀（null＝拿掉） */
  overlay: [items: OverlayItem[] | null]
  /** 移到這個範圍 [西, 南, 東, 北] */
  locate: [bbox: [number, number, number, number]]
  /** 自己的批次有幾次操作（頁籤上的數字；開關關著是 0） */
  count: [n: number]
  /** 開關是否打開（關著且不是審查者時頁籤收起來） */
  enabled: [on: boolean]
  /** 核可成功：正式資料變了，地圖要重讀 */
  approved: []
  /** 草稿和正式資料衝突（null＝沒有）：地圖上要提示，因為看到的已經是正式資料 */
  conflict: [c: ReviewConflict | null]
  /** 移除或放棄了自己的修改：地圖要重讀，選取中的也要收掉 */
  removed: []
}>()

const enabled = ref<boolean | null>(null)
const mine = ref<{ batch: ReviewBatch; ops: ReviewOp[] } | null>(null)
/** 自己還沒結束的匯入批次（0139：匯入、撤銷匯入、處理差異各自送審） */
const imports = ref<ReviewBatch[]>([])
/** 匯入批次的操作名稱（依 id；列表展開時才讀） */
const importOps = ref<Record<number, string>>({})
const mineDiff = ref<ReviewFeatureDiff[] | null>(null)
const showDraft = ref(true)
const note = ref('')
const queue = ref<ReviewBatch[]>([])
const picked = ref<ReviewBatch | null>(null)
const pickedDiff = ref<ReviewFeatureDiff[] | null>(null)
const truncated = ref(false)
const returnReason = ref('')
const busy = ref(false)
const error = ref<string | null>(null)
const message = ref<string | null>(null)

const STATUS_TEXT: Record<string, string> = {
  draft: t('edit.review.st.draft'), submitted: t('edit.review.st.submitted'), returned: t('edit.review.st.returned'),
  approving: t('edit.review.st.approving'), approved: t('edit.review.st.approved'), discarded: t('edit.review.st.discarded'),
}
const KIND_TEXT: Record<DiffKind, string> = {
  added: t('edit.review.kind.added'), ended: t('edit.review.kind.ended'), merged: t('edit.review.kind.merged'), removed: t('edit.review.kind.removed'),
  modified: t('edit.review.kind.modified'), same: t('edit.review.kind.same'),
}
// 寫死完整的 class 字串（Tailwind 不產生拼出來的 class）
const KIND_CLASS: Record<DiffKind, string> = {
  added: 'border-success text-success', ended: 'border-error text-error', merged: 'border-error text-error', removed: 'border-error text-error',
  modified: 'border-warning text-warning', same: 'border-base-content/30 text-base-content/70',
}
const FIELD_TEXT: Record<FieldKey, string> = {
  name: t('edit.review.f.name'), shortName: t('edit.review.f.shortName'), nameEn: t('edit.review.f.nameEn'), typeCode: t('edit.review.f.typeCode'),
  extraTypes: t('edit.review.f.extraTypes'), status: t('edit.review.f.status'), existFrom: t('edit.review.f.existFrom'), existFromPrec: t('edit.review.f.existFromPrec'),
  existTo: t('edit.review.f.existTo'), existToPrec: t('edit.review.f.existToPrec'), locatedIn: t('edit.review.f.locatedIn'), shapeZoom: t('edit.review.f.shapeZoom'),
}

function fieldValue(key: FieldKey, v: unknown): string {
  if (v === null || v === undefined) return valueText(v)
  if (key === 'typeCode') return typeLabel(props.options.types, String(v))
  if (key === 'extraTypes' && Array.isArray(v)) return valueText(v.map((c) => typeLabel(props.options.types, String(c))))
  if (key === 'status') return props.options.statuses.find((s) => s.code === v)?.name ?? String(v)
  if (key === 'locatedIn') return `#${v}`
  return valueText(v)
}

const featureName = (d: ReviewFeatureDiff) => String((d.after ?? d.before)?.feature.properties.name ?? '') || t('edit.review.noName')
const visibleDiffs = (ds: ReviewFeatureDiff[] | null) => (ds ?? []).filter((d) => diffKind(d) !== 'same')
const mineSummary = computed(() => (mineDiff.value ? diffSummary(mineDiff.value) : null))
const conflict = computed(() => (enabled.value && mine.value?.batch.conflict) || null)
watch(conflict, (c) => emit('conflict', c))
const canEditBatch = computed(() => !!mine.value && ['draft', 'returned'].includes(mine.value.batch.status))

/** keep：前一個動作的錯誤還要留著給使用者看（送審被擋之後的重讀） */
async function run<T>(fn: () => Promise<T>, keep = false): Promise<T | undefined> {
  busy.value = true
  if (!keep) {
    error.value = null
    message.value = null
  }
  try {
    return await fn()
  } catch (e) {
    error.value = (e as Error).message
    return undefined
  } finally {
    busy.value = false
  }
}

let mineSeq = 0
async function loadMine(keep = false) {
  const seq = ++mineSeq
  let r = await run(() => props.api.reviewMine(), keep)
  if (!r || seq !== mineSeq) return
  // 有衝突時沒有前後對照（後端回 409）。衝突是讀草稿時才發現的：對照讀不到就再讀一次批次，看是不是剛發現
  let features: ReviewFeatureDiff[] | null = null
  if (r.mine?.ops.length && !r.mine.batch.conflict) {
    const id = r.mine.batch.id
    try {
      features = (await props.api.reviewDiff(id)).features
    } catch (e) {
      const again = await props.api.reviewMine().catch(() => null)
      if (again) r = again
      if (!r.mine?.batch.conflict && seq === mineSeq) error.value = (e as Error).message
    }
    if (seq !== mineSeq) return
  }
  enabled.value = r.enabled
  emit('enabled', r.enabled)
  mine.value = r.mine
  imports.value = r.imports ?? []
  for (const b of imports.value) {
    if (importOps.value[b.id] === undefined) {
      const ops = await run(() => props.api.reviewOps(b.id))
      importOps.value = { ...importOps.value, [b.id]: ops?.[0] ? opLabelText(ops[0].label) : '' }
    }
  }
  emit('count', r.enabled && r.mine ? r.mine.ops.length : 0)
  mineDiff.value = features
  drawOverlay()
}

/** 地圖移動後看草稿還套不套得上：只讀批次（不讀對照），和畫面上的不一樣才整個重讀。別人改了同一筆時，地圖會改給正式資料而不報錯 */
async function checkConflict() {
  if (!enabled.value || !mine.value?.ops.length || busy.value) return
  const r = await props.api.reviewMine().catch(() => null)
  if (r && JSON.stringify(r.mine?.batch.conflict ?? null) !== JSON.stringify(conflict.value)) await loadMine()
}

async function loadQueue() {
  if (!props.canReview) return
  queue.value = (await run(() => props.api.reviewQueue())) ?? []
  for (const b of queue.value) {
    if (b.kind === 'import' && importOps.value[b.id] === undefined) {
      const ops = await run(() => props.api.reviewOps(b.id))
      importOps.value = { ...importOps.value, [b.id]: ops?.[0] ? opLabelText(ops[0].label) : '' }
    }
  }
  if (picked.value && !queue.value.some((b) => b.id === picked.value!.id)) closePicked()
}

async function refresh() {
  await loadMine()
  await loadQueue()
}

/** 地圖上疊哪一份：看著待審的那一批時疊它，否則疊自己的草稿（勾選時） */
function drawOverlay() {
  if (picked.value && pickedDiff.value) emit('overlay', overlayItems(pickedDiff.value))
  else if (showDraft.value && mineDiff.value) emit('overlay', overlayItems(mineDiff.value))
  else emit('overlay', null)
}
watch(showDraft, drawOverlay)

async function act(kind: 'submit' | 'withdraw' | 'discard') {
  if (!mine.value) return
  if (kind === 'discard' && !window.confirm(t('edit.review.confirmDiscard', { n: mine.value.ops.length }))) return
  const r = await run(() => props.api.reviewAct(mine.value!.batch.id, kind, kind === 'submit' ? note.value.trim() || undefined : undefined))
  if (!r) {
    if (kind === 'submit') await loadMine(true)   // 送審前的重做可能剛發現衝突
    return
  }
  if (kind === 'submit') note.value = ''
  if (kind === 'discard') emit('removed')
  await refresh()
  message.value = { submit: t('edit.review.submitted'), withdraw: t('edit.review.withdrawn'), discard: t('edit.review.discarded') }[kind]
}

/** 移除第 seq 次起的修改：後面的可能建立在它上面，所以不能只拿掉中間一次 */
async function dropFrom(seq: number) {
  if (!mine.value) return
  const n = mine.value.ops.filter((o) => o.seq >= seq).length
  if (!window.confirm(t('edit.review.confirmDrop', { seq, n }))) return
  const r = await run(() => props.api.reviewDrop(mine.value!.batch.id, seq))
  if (!r) {
    await loadMine(true)
    return
  }
  emit('removed')
  await refresh()
  message.value = t('edit.review.dropped', { n })
}

/** 匯入批次：退回後重新送審或放棄（撤回成草稿不適用：沒有可以繼續改的東西） */
async function actImport(b: ReviewBatch, kind: 'submit' | 'discard') {
  if (kind === 'discard' && !window.confirm(t('edit.review.confirmDiscardImport', { file: b.note ?? '' }))) return
  const r = await run(() => props.api.reviewAct(b.id, kind))
  if (!r) return
  await refresh()
  message.value = kind === 'submit' ? t('edit.review.submitted') : t('edit.review.discarded')
}

async function pick(b: ReviewBatch) {
  if (b.kind === 'import' && importOps.value[b.id] === undefined) {
    const ops = await run(() => props.api.reviewOps(b.id))
    importOps.value = { ...importOps.value, [b.id]: ops?.[0] ? opLabelText(ops[0].label) : '' }
  }
  picked.value = b
  pickedDiff.value = null
  returnReason.value = ''
  const r = await run(() => props.api.reviewDiff(b.id))
  if (picked.value?.id !== b.id) return
  pickedDiff.value = r?.features ?? []
  truncated.value = !!r?.truncated
  drawOverlay()
  const all = overlayItems(pickedDiff.value).map((o) => o.geometry)
  const bbox = geomBbox(all)
  if (bbox) emit('locate', bbox)
}

function closePicked() {
  picked.value = null
  pickedDiff.value = null
  drawOverlay()
}

function locate(d: ReviewFeatureDiff) {
  const geoms = [...(d.after?.shapes ?? []), ...(d.before?.shapes ?? [])].map((s) => s.geometry).filter((g) => !!g)
  const bbox = geomBbox(geoms as never)
  if (bbox) emit('locate', bbox)
}

async function approve() {
  if (!picked.value) return
  const id = picked.value.id
  const r = await run(() => props.api.reviewApprove(id))
  if (!r) return
  closePicked()
  await refresh()
  if (r.ok) message.value = t('edit.review.approved', { id })
  else error.value = t('edit.review.approveFailed', { error: r.error ?? '' })
  if (r.ok) emit('approved')
}

async function returnBatch() {
  if (!picked.value || !returnReason.value.trim()) return
  const r = await run(() => props.api.reviewReturn(picked.value!.id, returnReason.value.trim()))
  if (!r) return
  closePicked()
  await refresh()
  message.value = t('edit.review.returnedTo', { editor: r.editor })
}

const fmtTime = (s: string | null) => (s ? new Date(s).toLocaleString(undefined, { timeZone: 'Asia/Taipei', dateStyle: 'short', timeStyle: 'short' }) : '')

const onSaved = () => void loadMine()
onMounted(() => {
  window.addEventListener(EDIT_SAVED_EVENT, onSaved)
  window.addEventListener(EDIT_BLOCKED_EVENT, onSaved)
  void refresh()
})
onBeforeUnmount(() => {
  window.removeEventListener(EDIT_SAVED_EVENT, onSaved)
  window.removeEventListener(EDIT_BLOCKED_EVENT, onSaved)
  emit('overlay', null)
})
// 切到這個頁籤時重讀（別人送審、核可的變化）
watch(() => props.active, (a) => { if (a) void refresh() })
defineExpose({ refresh, checkConflict })
</script>

<template>
  <div class="flex flex-col gap-3" data-testid="review-panel">
    <p v-if="error" class="rounded border border-error/60 px-2 py-1 text-error" role="alert" data-testid="review-error">{{ error }}</p>
    <p v-if="message" class="rounded border border-success/60 px-2 py-1" role="status" data-testid="review-message">{{ message }}</p>
    <p v-if="enabled === false" class="text-base-content/70" data-testid="review-off">{{ t('edit.review.off') }}</p>

    <!-- 我的修改 -->
    <section v-if="enabled && (canFeatEdit || mine)" class="flex flex-col gap-2" data-testid="review-mine">
      <h3 class="font-semibold">{{ t('edit.review.mine') }}</h3>
      <p v-if="!mine" class="text-base-content/70">{{ t('edit.review.mineEmpty') }}</p>
      <template v-else>
        <p>
          <span class="rounded border border-base-content/30 px-1.5" data-testid="review-mine-status">{{ STATUS_TEXT[mine.batch.status] ?? mine.batch.status }}</span>
          <span class="ms-2 text-base-content/70">{{ t('edit.review.nOps', { n: mine.ops.length }) }}</span>
          <span v-if="mineSummary" class="ms-2 text-base-content/70" data-testid="review-mine-summary">
            {{ t('edit.review.summary', { added: mineSummary.added, modified: mineSummary.modified, ended: mineSummary.ended + mineSummary.merged + mineSummary.removed }) }}
          </span>
        </p>
        <div v-if="mine.batch.status === 'returned'" class="rounded border border-warning/60 px-2 py-1" data-testid="review-return-reason">
          <p class="font-semibold">{{ t('edit.review.returnedBy', { who: mine.batch.reviewedBy ?? '' }) }}</p>
          <p class="whitespace-pre-wrap">{{ mine.batch.returnReason }}</p>
        </div>
        <div v-if="conflict" class="flex flex-col gap-1 rounded border border-error/60 px-2 py-1" role="alert" data-testid="review-conflict">
          <p class="font-semibold">{{ conflict.seq ? t('edit.review.conflictAt', { seq: conflict.seq }) : t('edit.review.conflict') }}</p>
          <p class="whitespace-pre-wrap" data-testid="review-conflict-reason">{{ serverText(conflict.error) }}</p>
          <p class="text-base-content/70">{{ t('edit.review.conflictHint') }}</p>
          <p v-if="!canEditBatch" class="text-base-content/70">{{ t('edit.review.conflictWithdraw') }}</p>
          <button v-else-if="canFeatEdit && conflict.seq" type="button" class="btn-solid self-start rounded px-3 py-0.5" :disabled="busy" data-testid="review-conflict-drop"
                  @click="dropFrom(conflict.seq)">{{ t('edit.review.dropFrom', { seq: conflict.seq }) }}</button>
        </div>
        <ol class="flex max-h-48 flex-col gap-0.5 overflow-auto" data-testid="review-ops">
          <li v-for="o in mine.ops" :key="o.seq" class="flex gap-2" :class="conflict?.seq && o.seq >= conflict.seq ? 'text-error' : ''" :data-testid="`review-op-${o.seq}`">
            <span class="text-base-content/70">{{ o.seq }}.</span>
            <span class="min-w-0 flex-1">{{ opLabelText(o.label) }}</span>
            <span class="text-base-content/70">{{ o.features.map((f) => `#${f}`).join(t('common.listSep')) }}</span>
            <button v-if="canFeatEdit && canEditBatch" type="button" class="shrink-0 underline" :disabled="busy" :title="t('edit.review.dropFrom', { seq: o.seq })"
                    :aria-label="t('edit.review.dropFrom', { seq: o.seq })" :data-testid="`review-drop-${o.seq}`" @click="dropFrom(o.seq)">{{ t('edit.review.drop') }}</button>
          </li>
        </ol>
        <label class="flex items-center gap-2"><input v-model="showDraft" type="checkbox" class="checkbox checkbox-xs" data-testid="review-show-draft">{{ t('edit.review.showDraft') }}</label>
        <ul v-if="showDraft && mineDiff" class="flex flex-col gap-0.5" data-testid="review-mine-features">
          <li v-for="d in visibleDiffs(mineDiff)" :key="d.id">
            <button type="button" class="flex w-full gap-2 rounded px-1 text-start hover:bg-base-content/10" @click="locate(d)">
              <span class="rounded border px-1 text-xs" :class="KIND_CLASS[diffKind(d)]">{{ KIND_TEXT[diffKind(d)] }}</span>
              <span class="min-w-0 flex-1 truncate">#{{ d.id }} {{ featureName(d) }}</span>
            </button>
          </li>
        </ul>
        <template v-if="canFeatEdit">
          <template v-if="canEditBatch">
            <textarea v-model="note" class="textarea textarea-sm" rows="2" maxlength="2000" :placeholder="t('edit.review.notePlaceholder')" :aria-label="t('edit.review.note')" data-testid="review-note" />
            <div class="flex gap-2">
              <button type="button" class="btn-solid rounded px-3 py-0.5" :disabled="busy || !mine.ops.length" data-testid="review-submit" @click="act('submit')">{{ t('edit.review.submit') }}</button>
              <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-0.5" :disabled="busy" data-testid="review-discard" @click="act('discard')">{{ t('edit.review.discard') }}</button>
            </div>
          </template>
          <div v-else-if="mine.batch.status === 'submitted'" class="flex items-center gap-2">
            <span class="min-w-0 flex-1 text-base-content/70">{{ t('edit.review.waiting') }}</span>
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-0.5" :disabled="busy" data-testid="review-withdraw" @click="act('withdraw')">{{ t('edit.review.withdraw') }}</button>
          </div>
        </template>
      </template>
    </section>

    <!-- 我的匯入（0139）：自成一批送審的匯入、撤銷、差異 -->
    <section v-if="enabled && imports.length" class="flex flex-col gap-2 border-t border-base-content/20 pt-2" data-testid="review-imports">
      <h3 class="font-semibold">{{ t('edit.review.myImports') }}</h3>
      <ul class="flex flex-col gap-1">
        <li v-for="b in imports" :key="b.id" class="flex flex-col gap-1 rounded border border-base-content/20 px-2 py-1" :data-testid="`review-import-${b.id}`">
          <p>
            <span class="rounded border border-base-content/30 px-1.5">{{ STATUS_TEXT[b.status] ?? b.status }}</span>
            <span class="ms-2">{{ t('edit.review.batchNo', { id: b.id }) }}</span>
            <span class="ms-2">{{ importOps[b.id] }}</span>
          </p>
          <p class="text-base-content/70">{{ b.note }}</p>
          <div v-if="b.status === 'returned'" class="rounded border border-warning/60 px-2 py-1">
            <p class="font-semibold">{{ t('edit.review.returnedBy', { who: b.reviewedBy ?? '' }) }}</p>
            <p class="whitespace-pre-wrap">{{ b.returnReason }}</p>
          </div>
          <div v-if="canFeatEdit" class="flex gap-2">
            <button v-if="b.status === 'returned'" type="button" class="btn-solid rounded px-3 py-0.5" :disabled="busy" :data-testid="`review-import-submit-${b.id}`"
                    @click="actImport(b, 'submit')">{{ t('edit.review.resubmit') }}</button>
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-0.5" :disabled="busy" :data-testid="`review-import-discard-${b.id}`"
                    @click="actImport(b, 'discard')">{{ t('edit.review.discard') }}</button>
          </div>
        </li>
      </ul>
    </section>

    <!-- 待審（審查者） -->
    <section v-if="canReview && enabled !== null" class="flex flex-col gap-2 border-t border-base-content/20 pt-2" data-testid="review-queue">
      <div class="flex items-center gap-2">
        <h3 class="min-w-0 flex-1 font-semibold">{{ t('edit.review.queue') }}</h3>
        <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :disabled="busy" data-testid="review-refresh" @click="refresh">{{ t('edit.review.refresh') }}</button>
      </div>
      <p v-if="!queue.length" class="text-base-content/70">{{ t('edit.review.queueEmpty') }}</p>
      <ul class="flex flex-col gap-1">
        <li v-for="b in queue" :key="b.id">
          <button
            type="button" class="flex w-full flex-col rounded border px-2 py-1 text-start"
            :class="picked?.id === b.id ? 'border-base-content' : 'border-base-content/20 hover:bg-base-content/10'" :data-testid="`review-batch-${b.id}`"
            @click="picked?.id === b.id ? closePicked() : pick(b)"
          >
            <span>{{ t('edit.review.batchTitle', { id: b.id, editor: b.editor, n: b.nOps }) }}<span v-if="b.kind === 'import'" class="ms-1 rounded border border-base-content/30 px-1 text-xs">{{ t('edit.review.importKind') }}</span><span v-if="b.sensitive" class="ms-1 text-warning">{{ t('edit.review.sensitive') }}</span></span>
            <span v-if="b.kind === 'import' && importOps[b.id]">{{ importOps[b.id] }}</span>
            <span class="text-base-content/70">{{ fmtTime(b.submittedAt) }}</span>
            <span v-if="b.note" class="whitespace-pre-wrap">{{ b.note }}</span>
          </button>
        </li>
      </ul>

      <div v-if="picked" class="flex flex-col gap-2" data-testid="review-picked">
        <p v-if="!pickedDiff" class="text-base-content/70">{{ t('edit.review.loading') }}</p>
        <template v-else>
          <p v-if="truncated" class="text-warning">{{ t('edit.review.truncated') }}</p>
          <p class="text-base-content/70">{{ t('edit.review.legend') }}</p>
          <article
            v-for="d in visibleDiffs(pickedDiff)" :key="d.id" class="flex flex-col gap-1 rounded border border-base-content/20 px-2 py-1" :data-testid="`review-diff-${d.id}`"
          >
            <button type="button" class="flex gap-2 text-start" @click="locate(d)">
              <span class="rounded border px-1 text-xs" :class="KIND_CLASS[diffKind(d)]">{{ KIND_TEXT[diffKind(d)] }}</span>
              <span class="min-w-0 flex-1 font-semibold">#{{ d.id }} {{ featureName(d) }}</span>
            </button>
            <p v-if="d.mergedInto" data-testid="review-merged-into">{{ t('edit.review.mergedInto', { name: `#${d.mergedInto.id}${d.mergedInto.name ? ` ${d.mergedInto.name}` : ''}` }) }}</p>
            <table v-if="fieldChanges(d).length || attrChanges(d).length" class="w-full text-sm">
              <tbody>
                <tr v-for="c in fieldChanges(d)" :key="c.key">
                  <th class="pe-2 text-start font-normal text-base-content/70">{{ FIELD_TEXT[c.key] }}</th>
                  <td class="text-base-content/70 line-through">{{ d.before ? fieldValue(c.key, c.before) : '' }}</td>
                  <td>{{ fieldValue(c.key, c.after) }}</td>
                </tr>
                <tr v-for="c in attrChanges(d)" :key="c.key">
                  <th class="pe-2 text-start font-normal text-base-content/70">{{ c.name }}</th>
                  <td class="text-base-content/70 line-through">{{ valueText(c.before) }}</td>
                  <td>{{ valueText(c.after) }}</td>
                </tr>
              </tbody>
            </table>
            <p v-if="shapeChanges(d).length" class="text-base-content/70">
              {{ t('edit.review.shapes', { added: shapeChanges(d).filter((c) => c.change === 'added').length, changed: shapeChanges(d).filter((c) => c.change === 'changed').length, removed: shapeChanges(d).filter((c) => c.change === 'removed').length }) }}
            </p>
          </article>
          <p v-if="!visibleDiffs(pickedDiff).length" class="text-base-content/70">{{ t('edit.review.noDiff') }}</p>
          <div class="flex flex-col gap-2 border-t border-base-content/20 pt-2">
            <button type="button" class="btn-solid rounded px-3 py-0.5" :disabled="busy" data-testid="review-approve" @click="approve">{{ t('edit.review.approve') }}</button>
            <textarea v-model="returnReason" class="textarea textarea-sm" rows="2" maxlength="2000" :placeholder="t('edit.review.reasonPlaceholder')" :aria-label="t('edit.review.reason')" data-testid="review-reason" />
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-0.5" :disabled="busy || !returnReason.trim()" data-testid="review-return" @click="returnBatch">{{ t('edit.review.return') }}</button>
          </div>
        </template>
      </div>
    </section>
  </div>
</template>
