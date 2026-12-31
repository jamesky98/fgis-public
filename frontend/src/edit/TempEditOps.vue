<script setup lang="ts">
// 右側「編輯操作」分頁：編輯對象是臨時圖層時（開發期程第 11 項 V2；決策紀錄第 43 條「介面」，草圖「向量檔幾何編輯草圖」）。
// 由上到下：選取、形狀（改形狀、＋點／線／面、共用頂點一起動）、移動與複製（先點基準點再點目的點，照 AutoCAD）、
// 多塊與線（拆開、合併、反轉方向、線轉面）、刪除。吸附設定跟系統圖徵同一份（App.vue 接在下面）。
// 對話窗（刪除、合併、拆開、線轉面）蓋在整頁上（Teleport：側邊欄會裁掉浮動的內容）。
import { computed, ref } from 'vue'
import { t } from '@/shared/i18n'
import type { AttrCtl } from './attrCtl'
import type { ClosedLine, OpenLine, TempEdit } from './tempEdit'
import { partsOf, splitGeom, type Family } from './tempGeom'
import { formatValue } from './vectorWork'
import HelpNote from '@/shared/components/HelpNote.vue'

const props = defineProps<{ edit: TempEdit; ctl: AttrCtl }>()
const s = props.edit.state
const info = computed(() => props.edit.info())
const work = computed(() => {
  void s.tick
  return s.target ? props.ctl.workOf(s.target) : null
})

const FAMILY_NAME: Record<Family, string> = { point: t('edit.temp.famPoint'), line: t('edit.temp.famLine'), polygon: t('edit.temp.famPolygon') }
/** 一列的稱呼：#列號＋第一個有值的文字欄 */
function rowLabel(r: number): string {
  const w = work.value
  if (!w) return `#${r + 1}`
  const f = w.fields.find((x) => x.type === 'text' && w.rows[r]?.[x.key])
  return f ? `#${(r + 1).toLocaleString('en-US')} ${formatValue(f, w.rows[r][f.key] ?? null)}` : `#${(r + 1).toLocaleString('en-US')}`
}
const selText = computed(() => {
  const i = info.value
  if (!i || !i.count) return t('edit.temp.noneSelected')
  if (i.count === 1 && i.first !== null) {
    const fam = i.family ? FAMILY_NAME[i.family] : ''
    return t('edit.temp.oneSelected', { label: rowLabel(i.first), fam })
  }
  return t('edit.temp.manySelected', { n: i.count.toLocaleString('en-US') })
})

const drawing = computed(() => s.tool === 'point' || s.tool === 'line' || s.tool === 'area')
const shifting = computed(() => s.tool === 'move' || s.tool === 'copy')

// ---------------------------------------------------------------- 對話窗
type Dialog = { kind: 'delete' } | { kind: 'merge'; keep: number } | { kind: 'split' } | { kind: 'poly'; closed: ClosedLine[]; open: OpenLine[]; few: number; lines: number; scope: 'selected' | 'all'; on: Set<number> }
const dialog = ref<Dialog | null>(null)
function openMerge() {
  const i = info.value
  if (i?.mergeable) dialog.value = { kind: 'merge', keep: i.rows[0] }
}
function openPoly() {
  const r = props.edit.closedLines()
  dialog.value = { kind: 'poly', ...r, on: new Set() }
}
const splitRows = computed(() => {
  const w = work.value
  if (!w || !info.value) return []
  return info.value.rows.flatMap((r) => (splitGeom(w.geom(r)) ? [{ row: r, parts: partsOf(w.geom(r)).length }] : []))
})
const splitAdds = computed(() => splitRows.value.reduce((n, x) => n + x.parts - 1, 0))
function togglePoly(row: number) {
  const d = dialog.value
  if (d?.kind !== 'poly') return
  const on = new Set(d.on)
  if (on.has(row)) on.delete(row)
  else on.add(row)
  d.on = on
}
function polyAll(on: boolean) {
  const d = dialog.value
  if (d?.kind === 'poly') d.on = on ? new Set(d.closed.map((c) => c.row)) : new Set()
}
function confirm() {
  const d = dialog.value
  if (!d) return
  if (d.kind === 'delete') props.edit.removeSelected()
  else if (d.kind === 'merge') props.edit.mergeSelected(d.keep)
  else if (d.kind === 'split') props.edit.splitSelected()
  else if (d.kind === 'poly') props.edit.toPolygons([...d.on])
  dialog.value = null
  props.edit.highlight(null)
}
function closeDialog() {
  dialog.value = null
  props.edit.highlight(null)
}
const area = (m2: number) => `${m2.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })} m²`
const gap = (m: number) => `${m.toLocaleString('en-US', { maximumFractionDigits: 2 })} m`
const tolText = computed(() => props.edit.closeTolText())
</script>

<template>
  <div class="flex flex-col gap-2" data-testid="temp-ops">
    <!-- 選取 -->
    <section class="flex flex-col gap-1 rounded border border-base-content/20 px-2 py-1.5" :aria-label="t('edit.temp.selection')">
      <!-- 刪除選到的（使用者 2026-11-24：從另外一區搬到選取這一區） -->
      <div class="flex items-center gap-2">
        <!-- 說明文字收進標題後面的說明鈕（使用者 2026-11-24） -->
        <h3 class="flex flex-1 items-center gap-0.5 font-semibold">{{ t('edit.temp.selection') }}
          <HelpNote :title="t('edit.temp.selection')" testid="temp-select"><p>{{ t('edit.temp.selectHint') }}</p></HelpNote></h3>
        <button type="button" class="ob text-error" :disabled="!info?.count" data-testid="temp-delete" @click="dialog = { kind: 'delete' }">
          {{ t('edit.temp.deleteBtn', { n: (info?.count ?? 0).toLocaleString('en-US') }) }}</button>
      </div>
      <p data-testid="temp-sel">{{ selText }}</p>
    </section>

    <!-- 形狀 -->
    <section class="flex flex-col gap-1.5 rounded border border-base-content/20 px-2 py-1.5" :aria-label="t('edit.temp.shape')">
      <h3 class="font-semibold">{{ t('edit.temp.shape') }}</h3>
      <div class="flex flex-wrap gap-1.5">
        <button type="button" class="ob" :class="{ on: s.tool === 'reshape' }" :aria-pressed="s.tool === 'reshape'" :disabled="!info?.count" data-testid="temp-reshape"
                @click="s.tool === 'reshape' ? edit.cancel() : edit.startReshape()">{{ t('edit.temp.reshapeBtn') }}</button>
        <button v-for="fam in (['point', 'line', 'polygon'] as const)" :key="fam" type="button" class="ob"
                :class="{ on: (fam === 'point' && s.tool === 'point') || (fam === 'line' && s.tool === 'line') || (fam === 'polygon' && s.tool === 'area') }"
                :disabled="!info?.addable.includes(fam)" :title="info?.addable.includes(fam) ? t('edit.temp.addTip') : t('edit.temp.addOtherType')"
                :data-testid="`temp-add-${fam}`" @click="edit.startDraw(fam)">{{ t('edit.temp.add', { fam: FAMILY_NAME[fam] }) }}</button>
      </div>
      <p v-if="s.tool === 'reshape'" class="rounded bg-info/10 px-2 py-1 text-xs">{{ t('edit.temp.reshapeHint') }}</p>
      <div v-if="drawing" class="flex flex-wrap gap-1.5">
        <button type="button" class="ob text-error" data-testid="temp-draw-cancel" @click="edit.cancel()">{{ t('edit.temp.endDraw') }}</button>
        <button v-if="s.tool !== 'point'" type="button" class="ob" data-testid="temp-draw-undo" @click="edit.undoLastPoint()">{{ t('edit.undoLastPoint') }}<kbd class="font-mono text-xs">Backspace</kbd>{{ t('common.rparen') }}</button>
      </div>
      <div class="flex items-center gap-1">
        <label class="flex items-center gap-1">
          <input v-model="s.share" type="checkbox" class="checkbox checkbox-xs" data-testid="temp-share" />{{ t('edit.temp.share') }}
        </label>
        <HelpNote :title="t('edit.temp.share')" testid="temp-share"><p>{{ t('edit.temp.shareHint') }}</p></HelpNote>
      </div>
      <!-- 這個圖層的吸附關著：不會同步（狀態的提醒，照舊寫出來） -->
      <p v-if="info?.shareOn === false && s.share" class="text-xs text-warning" data-testid="temp-share-off">{{ t('edit.temp.shareSnapOff') }}</p>
      <p v-if="s.tool === 'reshape' && s.neighbours" class="text-xs" data-testid="temp-neighbours">{{ t('edit.temp.neighbours', { n: s.neighbours }) }}</p>
    </section>

    <!-- 移動、複製 -->
    <section class="flex flex-col gap-1.5 rounded border border-base-content/20 px-2 py-1.5" :aria-label="t('edit.temp.moveCopy')">
      <h3 class="flex items-center gap-0.5 font-semibold">{{ t('edit.temp.moveCopy') }}
        <HelpNote :title="t('edit.temp.moveCopy')" testid="temp-move"><p>{{ t('edit.temp.moveCopyHint') }}</p><p>{{ t('edit.temp.dynHintCrs', { crs: edit.crsName() }) }}</p></HelpNote></h3>
      <div class="flex flex-wrap gap-1.5">
        <button type="button" class="ob" :class="{ on: s.tool === 'move' }" :aria-pressed="s.tool === 'move'" :disabled="!info?.count" data-testid="temp-move"
                @click="s.tool === 'move' ? edit.cancel() : edit.startShift('move')">{{ t('edit.temp.move') }}</button>
        <button type="button" class="ob" :class="{ on: s.tool === 'copy' }" :aria-pressed="s.tool === 'copy'" :disabled="!info?.count" data-testid="temp-copy"
                @click="s.tool === 'copy' ? edit.cancel() : edit.startShift('copy')">{{ t('edit.temp.copy') }}</button>
      </div>
      <ol v-if="shifting" class="list-decimal rounded border border-base-content/20 bg-base-content/5 py-1 ps-6 pe-2 text-sm" data-testid="temp-steps">
        <li class="text-base-content/75">{{ t('edit.temp.stepSelect', { n: info?.count ?? 0 }) }} ✓</li>
        <li :class="s.base ? 'text-base-content/75' : 'font-semibold'">{{ t('edit.temp.stepBase') }}<template v-if="s.base"> ✓（{{ s.base }}）</template></li>
        <li :class="s.base ? 'font-semibold' : 'text-base-content/75'">{{ s.tool === 'copy' ? t('edit.temp.stepDestCopy') : t('edit.temp.stepDest') }}</li>
      </ol>
      <p v-if="s.tool === 'copy' && s.placed" class="text-xs" data-testid="temp-placed">{{ t('edit.temp.placed', { n: s.placed }) }}</p>
    </section>

    <!-- 多塊、線 -->
    <section class="flex flex-col gap-1.5 rounded border border-base-content/20 px-2 py-1.5" :aria-label="t('edit.temp.partsLines')">
      <h3 class="flex items-center gap-0.5 font-semibold">{{ t('edit.temp.partsLines') }}
        <HelpNote :title="t('edit.temp.partsLines')" testid="temp-parts"><p>{{ t('edit.temp.splitTip') }}</p><p>{{ t('edit.temp.mergeTip') }}</p><p>{{ t('edit.temp.toPolyCadOnly') }}</p></HelpNote></h3>
      <div class="flex flex-wrap gap-1.5">
        <button type="button" class="ob" :disabled="!info?.splittable" :title="t('edit.temp.splitTip')" data-testid="temp-split" @click="dialog = { kind: 'split' }">{{ t('edit.temp.splitBtn') }}</button>
        <button type="button" class="ob" :disabled="!info?.mergeable" :title="t('edit.temp.mergeTip')" data-testid="temp-merge" @click="openMerge">{{ t('edit.temp.mergeBtn') }}</button>
        <button type="button" class="ob" :disabled="!info?.lines" :title="t('edit.temp.reverseTip')" data-testid="temp-reverse" @click="edit.reverseSelected()">{{ t('edit.reverseDirection') }}</button>
        <button v-if="info?.cad" type="button" class="ob" :title="t('edit.temp.toPolyTip')" data-testid="temp-to-poly" @click="openPoly">{{ t('edit.temp.toPolyBtn') }}</button>
      </div>
    </section>


    <Teleport to="body">
      <div v-if="dialog" class="fixed inset-0 z-50 flex items-start justify-center overflow-auto bg-base-content/30 p-6" @click.self="closeDialog">
        <div role="dialog" aria-modal="true" class="flex w-full max-w-xl flex-col rounded-lg border border-base-content/20 bg-base-100 text-sm text-base-content shadow-lg"
             :aria-label="dialog.kind === 'delete' ? t('edit.temp.deleteTitle', { n: info?.count ?? 0 }) : dialog.kind === 'merge' ? t('edit.temp.mergeTitle') : dialog.kind === 'split' ? t('edit.temp.splitTitle') : t('edit.temp.toPolyTitle')"
             data-testid="temp-dialog" @keydown.esc="closeDialog">
          <div class="flex items-center border-b border-base-content/15 px-4 py-3">
            <h2 class="flex-1 text-base font-semibold">
              {{ dialog.kind === 'delete' ? t('edit.temp.deleteTitle', { n: info?.count ?? 0 }) : dialog.kind === 'merge' ? t('edit.temp.mergeTitle') : dialog.kind === 'split' ? t('edit.temp.splitTitle') : t('edit.temp.toPolyTitle') }}
            </h2>
            <button type="button" class="rounded px-1.5 text-base-content/70 hover:bg-base-content/10" :aria-label="t('common.close')" @click="closeDialog">✕</button>
          </div>

          <div class="flex flex-col gap-3 px-4 py-3">
            <!-- 刪除 -->
            <p v-if="dialog.kind === 'delete'">{{ t('edit.temp.deleteBody') }}</p>

            <!-- 合併 -->
            <template v-else-if="dialog.kind === 'merge'">
              <p>{{ t('edit.temp.mergeBody', { n: info?.count ?? 0, fam: info?.family ? FAMILY_NAME[info.family] : '' }) }}</p>
              <fieldset class="rounded border border-base-content/20 px-3 py-2">
                <legend class="px-1 font-medium">{{ t('edit.temp.mergeKeep') }}</legend>
                <label v-for="r in info?.rows ?? []" :key="r" class="flex items-center gap-1.5 py-0.5">
                  <input v-model="dialog.keep" type="radio" name="temp-keep" class="radio radio-xs" :value="r" :data-testid="`temp-keep-${r}`" />
                  {{ rowLabel(r) }}<span v-if="r === info?.rows[0]" class="text-base-content/70">{{ t('edit.temp.mergeDefault') }}</span>
                </label>
              </fieldset>
              <p class="text-xs text-base-content/75">{{ t('edit.temp.mergeNote', { n: (info?.count ?? 1) - 1 }) }}</p>
            </template>

            <!-- 拆開 -->
            <template v-else-if="dialog.kind === 'split'">
              <ul class="list-disc ps-5">
                <li v-for="x in splitRows.slice(0, 8)" :key="x.row">{{ t('edit.temp.splitItem', { label: rowLabel(x.row), n: x.parts }) }}</li>
                <li v-if="splitRows.length > 8">{{ t('edit.temp.splitMore', { n: splitRows.length - 8 }) }}</li>
              </ul>
              <p class="text-xs text-base-content/75">{{ t('edit.temp.splitNote') }}</p>
            </template>

            <!-- 線轉面（只有 DXF、DGN） -->
            <template v-else-if="dialog.kind === 'poly'">
              <p>{{ dialog.scope === 'selected' ? t('edit.temp.toPolyBodySelected', { lines: dialog.lines, n: dialog.closed.length, tol: tolText }) : t('edit.temp.toPolyBodyAll', { lines: dialog.lines, n: dialog.closed.length, tol: tolText }) }}</p>
              <p class="rounded bg-info/10 px-2 py-1 text-xs">{{ t('edit.temp.toPolyAsk') }}</p>
              <div v-if="dialog.closed.length">
                <div class="mb-1 flex items-center gap-2">
                  <h3 class="flex-1 font-medium">{{ t('edit.temp.toPolyList') }}</h3>
                  <button type="button" class="ob text-xs" data-testid="temp-poly-all" @click="polyAll(true)">{{ t('edit.temp.checkAll') }}</button>
                  <button type="button" class="ob text-xs" data-testid="temp-poly-none" @click="polyAll(false)">{{ t('edit.temp.checkNone') }}</button>
                </div>
                <div class="max-h-60 overflow-auto rounded border border-base-content/20">
                  <table class="w-full border-collapse">
                    <thead class="sticky top-0 bg-base-100">
                      <tr class="text-base-content/75">
                        <th scope="col" class="w-8 px-2 py-1"><span class="sr-only">{{ t('edit.temp.toPolyConvert') }}</span></th>
                        <th scope="col" class="w-16 px-2 py-1 text-right font-medium">#</th>
                        <th scope="col" class="px-2 py-1 text-left font-medium">{{ t('edit.temp.cadLayer') }}</th>
                        <th scope="col" class="px-2 py-1 text-right font-medium">{{ t('edit.temp.polyArea') }}</th>
                      </tr>
                    </thead>
                    <tbody>
                      <tr v-for="c in dialog.closed" :key="c.row" class="border-t border-base-content/10 hover:bg-primary/10"
                          @mouseenter="edit.highlight(c.row)" @mouseleave="edit.highlight(null)">
                        <td class="px-2 py-1"><input type="checkbox" class="checkbox checkbox-xs" :checked="dialog.on.has(c.row)" :aria-label="t('edit.temp.convertRow', { n: c.row + 1 })"
                                                     :data-testid="`temp-poly-${c.row}`" @change="togglePoly(c.row)" /></td>
                        <td class="px-2 py-1 text-right tabular-nums">{{ (c.row + 1).toLocaleString('en-US') }}</td>
                        <td class="px-2 py-1">{{ c.layer || '—' }}</td>
                        <td class="px-2 py-1 text-right tabular-nums">{{ area(c.area) }}</td>
                      </tr>
                    </tbody>
                  </table>
                </div>
                <p class="mt-1 text-xs text-base-content/75">{{ t('edit.temp.toPolyNoneChecked') }}</p>
              </div>
              <details v-if="dialog.open.length" class="rounded border border-warning/50 bg-warning/10 px-2 py-1">
                <summary class="cursor-pointer">{{ t('edit.temp.openLines', { n: dialog.open.length }) }}</summary>
                <p class="mt-1 text-xs">{{ dialog.open.slice(0, 20).map((o) => t('edit.temp.openItem', { n: (o.row + 1).toLocaleString('en-US'), gap: gap(o.gap) })).join(t('common.listSep')) }}{{ dialog.open.length > 20 ? t('edit.temp.andMore') : '' }}</p>
                <p class="mt-1 text-xs">{{ t('edit.temp.openFix') }}</p>
              </details>
              <p v-if="dialog.few" class="text-xs" data-testid="temp-poly-few">{{ t('edit.temp.toPolyFew', { n: dialog.few.toLocaleString('en-US') }) }}</p>
              <p class="text-xs text-base-content/75">{{ t('edit.temp.toPolyNote') }}</p>
            </template>
          </div>

          <div class="flex items-center gap-2 border-t border-base-content/15 px-4 py-2.5">
            <span v-if="dialog.kind === 'poly'" class="flex-1 text-base-content/75">{{ t('edit.temp.checked', { n: dialog.on.size }) }}</span>
            <span v-else class="flex-1"></span>
            <button type="button" class="ob" @click="closeDialog">{{ t('common.cancel') }}</button>
            <button type="button" class="btn-solid rounded px-3 py-1" :class="{ 'bg-error! border-error!': dialog.kind === 'delete' }" data-testid="temp-dialog-ok"
                    :disabled="dialog.kind === 'poly' && !dialog.on.size" @click="confirm">
              {{ dialog.kind === 'delete' ? t('edit.temp.deleteBtn', { n: info?.count ?? 0 })
                : dialog.kind === 'merge' ? t('edit.temp.mergeOk', { n: info?.count ?? 0 })
                  : dialog.kind === 'split' ? t('edit.temp.splitOk', { n: splitRows.length + splitAdds })
                    : t('edit.temp.toPolyOk', { n: dialog.on.size }) }}
            </button>
          </div>
        </div>
      </div>
    </Teleport>
  </div>
</template>

<style scoped>
.ob {
  border-radius: 0.25rem;
  border: 1px solid color-mix(in oklab, var(--color-base-content) 30%, transparent);
  background: var(--color-base-100);
  padding: 0.125rem 0.5rem;
}
.ob:hover:not(:disabled) {
  background: color-mix(in oklab, var(--color-base-content) 8%, var(--color-base-100));
}
.ob:disabled {
  opacity: 0.45;
}
.ob.on {
  border-color: transparent;
  background: var(--color-primary);
  background: oklch(from var(--color-primary) min(l, 0.5) c h);
  color: #fff;
}
</style>
