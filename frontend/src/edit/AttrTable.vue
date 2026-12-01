<script setup lang="ts">
// 臨時圖層的屬性表（開發期程第 11 項 V1；決策紀錄第 43 條草圖）：地圖下方拉出的抽屜，每個打開的圖層一個分頁。
// 勾選＝選取（跟地圖同一份 TempLayer.selected）；點一列只選它、Ctrl＋點加選或取消、Shift＋點選一段；雙擊格子直接改。
// 列很多（讀入上限 5 萬筆）：只畫看得到的列（虛擬捲動，固定列高）。
// V2：「形狀」欄標改過、新增、刪除；刪除的列預設不顯示（「顯示刪除的」打開才看得到，灰字、刪除線）。
import { computed, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import { ListChecks, ListFilter, SquareDashed, ZoomIn } from '@lucide/vue'
import { attrCsv } from './attrCsv'
import { safeName } from './vectorExport'
import { t } from '@/shared/i18n'
import type { AttrCtl } from './attrCtl'
import type { TempRow } from './vectorImport'
import { editText, formatValue, parseInput, visibleRows, type FieldDef, type ShapeState } from './vectorWork'

// 0122：readonly＝沒有 temp_edit（只能看）；noExport＝沒有 temp_export（不能輸出 CSV）
const props = withDefaults(defineProps<{ ctl: AttrCtl; temps: TempRow[]; readonly?: boolean; noExport?: boolean }>(), { readonly: false, noExport: false })
const emit = defineEmits<{ zoom: [id: string]; fields: [id: string]; fill: [id: string]; manage: [] }>()
const height = defineModel<number>('height', { default: 320 })

const ROW_H = 28
const s = props.ctl.state
const activeId = computed(() => s.active)
const tempOf = (id: string) => props.temps.find((x) => x.id === id)
/** 分頁上的筆數：目前的（含新增、不含刪除；同下方的「共 n 筆」），不是原檔的筆數（使用者 2026-11-25：從零建立的圖層畫了之後還是 0） */
function liveCount(id: string): number {
  void s.tick
  const w = props.ctl.workOf(id)
  return w ? w.count - w.shapeCounts().deleted : (tempOf(id)?.count ?? 0)
}
const work = computed(() => {
  void s.tick
  return activeId.value ? props.ctl.workOf(activeId.value) : null
})
const selected = computed<ReadonlySet<number>>(() => {
  void s.tick
  return (activeId.value && props.ctl.selectionOf(activeId.value)) || new Set<number>()
})

// 每個分頁各自的搜尋、排序、只顯示選到的
type View = { q: string; onlySelected: boolean; sortKey: string | null; sortDir: 1 | -1; showDeleted: boolean }
const views = ref<Record<string, View>>({})
const view = computed<View>(() => {
  const id = activeId.value ?? ''
  if (!views.value[id]) views.value[id] = { q: '', onlySelected: false, sortKey: null, sortDir: 1, showDeleted: false }
  return views.value[id]
})
const ids = computed(() => {
  void s.tick
  const w = work.value
  if (!w) return []
  return visibleRows(w, { ...view.value, selected: selected.value })
})
const fields = computed<FieldDef[]>(() => {
  void s.tick
  return work.value ? [...work.value.fields] : []
})
const modified = computed(() => {
  void s.tick
  return work.value?.modifiedCount() ?? 0
})
const shapes = computed(() => {
  void s.tick
  return work.value?.shapeCounts() ?? { changed: 0, added: 0, deleted: 0 }
})
const shapeOf = (row: number): ShapeState => work.value?.shapeState(row) ?? null
const SHAPE_TEXT: Record<Exclude<ShapeState, null>, string> = { changed: t('edit.attr.shapeChanged'), new: t('edit.attr.shapeNew'), deleted: t('edit.attr.shapeDeleted') }
const SHAPE_CLASS: Record<Exclude<ShapeState, null>, string> = {
  changed: 'border-warning/60 bg-warning/20', new: 'border-success/60 bg-success/15', deleted: 'border-error/50 bg-error/10',
}

function sortBy(f: FieldDef) {
  const v = view.value
  if (v.sortKey !== f.key) {
    v.sortKey = f.key
    v.sortDir = 1
  } else if (v.sortDir === 1) v.sortDir = -1
  else v.sortKey = null
}
const sortMark = (f: FieldDef) => (view.value.sortKey !== f.key ? '' : view.value.sortDir === 1 ? '▲' : '▼')
const sortAria = (f: FieldDef): 'ascending' | 'descending' | 'none' => (view.value.sortKey !== f.key ? 'none' : view.value.sortDir === 1 ? 'ascending' : 'descending')

// ---------------------------------------------------------------- 虛擬捲動
const scroller = ref<HTMLElement | null>(null)
const scrollTop = ref(0)
const viewH = ref(300)
let ro: ResizeObserver | null = null
watch(scroller, (el) => {
  ro?.disconnect()
  if (!el) return
  viewH.value = el.clientHeight
  ro = new ResizeObserver(() => (viewH.value = el.clientHeight))
  ro.observe(el)
})
onBeforeUnmount(() => ro?.disconnect())
const start = computed(() => Math.max(0, Math.floor(scrollTop.value / ROW_H) - 8))
const end = computed(() => Math.min(ids.value.length, Math.ceil((scrollTop.value + viewH.value) / ROW_H) + 8))
const slice = computed(() => ids.value.slice(start.value, end.value))
// 換分頁、換篩選：回到最上面
watch([activeId, () => view.value.q, () => view.value.onlySelected, () => view.value.showDeleted], () => {
  if (scroller.value) scroller.value.scrollTop = 0
  scrollTop.value = 0
})

// 地圖上選了：捲到那一列（表頭高約一列半）。immediate：點地圖時屬性表才剛打開（使用者 2026-11-25 不開表也能點選），
// 元件建立前通知就已經發出，不立刻看一次就不會捲過去
watch(() => s.focus, async (f) => {
  if (!f || f.id !== activeId.value) return
  await nextTick()
  const i = ids.value.indexOf(f.row)
  const el = scroller.value
  if (i < 0 || !el) return
  const top = i * ROW_H
  if (top < el.scrollTop || top > el.scrollTop + el.clientHeight - ROW_H * 3) el.scrollTop = Math.max(0, top - ROW_H * 2)
}, { immediate: true })

// ---------------------------------------------------------------- 選取
let anchor: number | null = null
function onRowClick(row: number, e: MouseEvent) {
  const id = activeId.value
  if (!id || editing.value) return
  if (e.ctrlKey || e.metaKey) props.ctl.select(id, [row], 'toggle')
  else if (e.shiftKey && anchor !== null) {
    const a = ids.value.indexOf(anchor)
    const b = ids.value.indexOf(row)
    if (a >= 0 && b >= 0) props.ctl.select(id, ids.value.slice(Math.min(a, b), Math.max(a, b) + 1), 'set')
  } else props.ctl.select(id, [row], 'set')
  if (!e.shiftKey) anchor = row
}
const allChecked = computed(() => ids.value.length > 0 && ids.value.every((r) => selected.value.has(r)))
/** 全選顯示中的列（工具列的圖示按鈕；勾選欄 2026-11-24 拿掉） */
function onCheckAll() {
  const id = activeId.value
  if (!id) return
  props.ctl.select(id, ids.value, 'add')
}

// ---------------------------------------------------------------- 編輯格子
const editing = ref<{ row: number; key: string; text: string; error: string } | null>(null)
const editInput = ref<HTMLInputElement[] | HTMLInputElement | null>(null)
async function startEdit(row: number, f: FieldDef) {
  const w = work.value
  if (!w || props.readonly) return
  editing.value = { row, key: f.key, text: editText(f, w.rows[row][f.key] ?? null), error: '' }
  await nextTick()
  const el = Array.isArray(editInput.value) ? editInput.value[0] : editInput.value
  el?.focus()
  el?.select()
}
/** 存這一格；不合格時留在編輯中、顯示原因（keep＝false 時直接放棄） */
function commitEdit(keep = true) {
  const e = editing.value
  const id = activeId.value
  const f = e && work.value?.field(e.key)
  if (!e || !id || !f) return
  const r = parseInput(f, e.text)
  if ('error' in r) {
    if (keep) e.error = r.error
    else editing.value = null
    return
  }
  props.ctl.edit(id, [{ row: e.row, key: e.key, value: r.value }])
  editing.value = null
  scroller.value?.focus()
}
function cancelEdit() {
  editing.value = null
  scroller.value?.focus()
}
watch(activeId, () => (editing.value = null))

function onKey(e: KeyboardEvent) {
  if (editing.value) return
  if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'z' && activeId.value) {
    e.preventDefault()
    props.ctl.undo(activeId.value)
  }
}

// ---------------------------------------------------------------- 抽屜高度（拖上緣）
const MIN_H = 140
let drag: { y: number; h: number } | null = null
function onGrip(e: PointerEvent) {
  drag = { y: e.clientY, h: height.value }
  ;(e.target as HTMLElement).setPointerCapture(e.pointerId)
}
function onGripMove(e: PointerEvent) {
  if (!drag) return
  const max = Math.max(MIN_H, window.innerHeight * 0.75)
  height.value = Math.round(Math.min(max, Math.max(MIN_H, drag.h + drag.y - e.clientY)))
}
function onGripUp() {
  drag = null
}
function onGripKey(e: KeyboardEvent) {
  if (e.key === 'ArrowUp') height.value = Math.min(window.innerHeight * 0.75, height.value + 40)
  else if (e.key === 'ArrowDown') height.value = Math.max(MIN_H, height.value - 40)
}

/** 輸出 CSV：表格上看得到的列（搜尋、只顯示選到的、排序照表格；刪除的只在「顯示刪除的」打開時才有） */
function exportCsv() {
  const w = work.value
  const id = activeId.value
  if (!w || !id) return
  const text = attrCsv(w, ids.value, t('edit.attr.rowNo'))
  const name = `${safeName((tempOf(id)?.title ?? 'table').replace(/\.[^.]+$/, ''))}.csv`
  const url = URL.createObjectURL(new Blob([text], { type: 'text/csv;charset=utf-8' }))
  const a = document.createElement('a')
  a.href = url
  a.download = name
  document.body.append(a)
  a.click()
  a.remove()
  setTimeout(() => URL.revokeObjectURL(url), 60_000)
}

const savedText = computed(() => {
  const st = activeId.value ? s.saved[activeId.value] : undefined
  if (!st || st.ok === null) return t('edit.attr.notChangedYet')
  if (!st.ok) return t('edit.attr.saveFailed')
  return t('edit.attr.savedAt', { time: new Date(st.at!).toLocaleTimeString('zh-TW', { hour: '2-digit', minute: '2-digit', hour12: false, timeZone: 'Asia/Taipei' }) })
})
// 選到的列整列反白（使用者 2026-11-24：跟其他表格一樣，主色壓暗當底、白字；同後台表格的 .row-selected）：改過的格子在選到的列改用底線標示，不疊橘底
const cellClass = (row: number, f: FieldDef) => [
  work.value?.isEdited(row, f.key) ? (selected.value.has(row) ? 'cell-edited-sel' : 'bg-warning/25') : '',
  f.type === 'int' || f.type === 'real' ? 'text-right tabular-nums' : '',
]
const typeText = (f: FieldDef) => {
  const name = { text: t('edit.attr.typeText'), int: t('edit.attr.typeInt'), real: t('edit.attr.typeReal'), date: t('edit.attr.typeDate'), bool: t('edit.attr.typeBool') }[f.type]
  if (f.type === 'real' && f.width) return `${name} ${f.width}.${f.precision}`
  return f.width ? `${name} ${f.width}` : name
}
</script>

<template>
  <section class="flex shrink-0 flex-col border-t border-base-content/40 bg-base-100 text-sm text-base-content" :style="s.collapsed ? undefined : { height: `${height}px` }"
           :aria-label="t('edit.attr.title')" data-testid="attr-table">
    <div v-if="!s.collapsed" role="separator" aria-orientation="horizontal" tabindex="0" :aria-label="t('edit.attr.resize')" :title="t('edit.attr.resize')"
         class="flex h-2 shrink-0 cursor-ns-resize touch-none items-center justify-center hover:bg-primary/20 focus-visible:bg-primary/20 focus-visible:outline-none"
         data-testid="attr-grip" @pointerdown="onGrip" @pointermove="onGripMove" @pointerup="onGripUp" @keydown="onGripKey">
      <span class="h-0.5 w-11 rounded bg-base-content/40" aria-hidden="true"></span>
    </div>
    <!-- 分頁 -->
    <div class="flex shrink-0 items-end gap-0.5 border-b border-base-content/20 px-2" role="tablist" :aria-label="t('edit.attr.openTables')">
      <div class="flex min-w-0 flex-1 items-end gap-0.5 overflow-x-auto">
        <div v-for="id in s.tabs" :key="id" class="flex shrink-0 items-center rounded-t border px-2 py-1"
             :class="id === s.active ? '-mb-px border-base-content/20 border-b-base-100 bg-base-100 font-medium' : 'border-transparent bg-base-content/5 text-base-content/80'">
          <button type="button" role="tab" :aria-selected="id === s.active" class="flex items-center gap-1.5" :data-testid="`attr-tab-${id}`"
                  @click="(s.active = id), (s.collapsed = false)">
            <span class="inline-block h-2 w-2.5 rounded-sm" :style="{ background: tempOf(id)?.color }" aria-hidden="true"></span>
            <!-- 名稱最多約 9 個中文字（使用者 2026-11-24：原本太長），完整名稱在滑鼠提示 -->
            <span class="max-w-36 truncate" :title="tempOf(id)?.title">{{ tempOf(id)?.title }}</span>
            <span class="text-base-content/70">{{ t('common.paren', { text: liveCount(id).toLocaleString('en-US') }) }}</span>
          </button>
          <button type="button" class="ms-1 rounded px-1 text-xs text-base-content/70 hover:bg-base-content/10" :aria-label="t('edit.attr.closeTable', { title: tempOf(id)?.title })"
                  :data-testid="`attr-tab-close-${id}`" @click="ctl.close(id)">✕</button>
        </div>
      </div>
      <button type="button" class="mb-1 ms-2 shrink-0 rounded border border-base-content/30 px-2 text-base-content/80 hover:bg-base-content/10"
              :aria-label="s.collapsed ? t('edit.attr.expand') : t('edit.attr.collapse')" :title="s.collapsed ? t('edit.attr.expand') : t('edit.attr.collapse')"
              :aria-expanded="!s.collapsed" data-testid="attr-collapse" @click="s.collapsed = !s.collapsed">{{ s.collapsed ? '▴' : '▾' }}</button>
    </div>

    <template v-if="!s.collapsed && work && activeId">
      <!-- 工具列 -->
      <div class="flex shrink-0 flex-wrap items-center gap-1.5 border-b border-base-content/10 px-2 py-1.5" role="toolbar" :aria-label="t('edit.attr.tools')">
        <input v-model="view.q" type="search" class="input input-sm w-56" :placeholder="t('edit.attr.searchAll')" :aria-label="t('edit.attr.searchAll')" data-testid="attr-search" />
        <!-- 只顯示選到的：圖示按鈕（使用者 2026-11-24），實心＝目前只顯示選到的列、空心＝顯示全部列 -->
        <button type="button" class="tb tb-ic" :class="{ on: view.onlySelected }" :aria-pressed="view.onlySelected" :aria-label="t('edit.attr.onlySelected')"
                :title="t('edit.attr.onlySelectedTip', { state: view.onlySelected ? t('edit.attr.showingSelected') : t('edit.attr.showingAll') })"
                data-testid="attr-only-selected" @click="view.onlySelected = !view.onlySelected"><ListFilter :size="15" aria-hidden="true" /></button>
        <label v-if="shapes.deleted" class="flex items-center gap-1"><input v-model="view.showDeleted" type="checkbox" class="checkbox checkbox-xs" data-testid="attr-show-deleted" />{{ t('edit.attr.showDeleted') }}</label>
        <span class="mx-1 h-5 w-px bg-base-content/20" aria-hidden="true"></span>
        <span class="rounded-full bg-primary/15 px-2 font-medium" data-testid="attr-selected-count">{{ t('edit.attr.selectedCount', { n: selected.size.toLocaleString('en-US') }) }}</span>
        <!-- 全選、清除選取、縮放到選取：圖示按鈕（使用者 2026-11-24）；勾選欄拿掉後全選放在這裡 -->
        <button type="button" class="tb tb-ic" :disabled="!ids.length || allChecked" :aria-label="t('edit.attr.checkAll')" :title="t('edit.attr.checkAll')"
                data-testid="attr-check-all" @click="onCheckAll"><ListChecks :size="15" aria-hidden="true" /></button>
        <button type="button" class="tb tb-ic" :disabled="!selected.size" :aria-label="t('edit.attr.clearSelection')" :title="t('edit.attr.clearSelection')"
                data-testid="attr-clear" @click="ctl.clearSelection(activeId)"><SquareDashed :size="15" aria-hidden="true" /></button>
        <button type="button" class="tb tb-ic" :disabled="!selected.size" :aria-label="t('edit.attr.zoomSelection')" :title="t('edit.attr.zoomSelection')"
                data-testid="attr-zoom" @click="emit('zoom', activeId)"><ZoomIn :size="15" aria-hidden="true" /></button>
        <template v-if="!readonly">
        <button type="button" class="tb" :disabled="!selected.size || !fields.length" data-testid="attr-fill" @click="emit('fill', activeId)">{{ t('edit.attr.fill') }}</button>
        <button type="button" class="tb" data-testid="attr-fields" @click="emit('fields', activeId)">{{ t('edit.attr.fields') }}</button>
        <button type="button" class="tb px-1.5" :disabled="!work.canUndo" :aria-label="t('edit.attr.undo')" :title="t('edit.attr.undo')" data-testid="attr-undo" @click="ctl.undo(activeId)">
          <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 14L4 9l5-5" /><path d="M4 9h11a5 5 0 0 1 0 10h-3" /></svg>
        </button>
        </template>
        <span class="flex-1"></span>
        <button type="button" class="rounded px-1 text-xs text-base-content/70 underline-offset-2 hover:underline" :title="t('edit.attr.manageHint')" data-testid="attr-saved" @click="emit('manage')">{{ savedText }}</button>
        <!-- 輸出屬性表格（CSV；使用者 2026-11-24：這裡不是輸出圖檔，圖檔在圖層清單那一列的輸出鈕） -->
        <button v-if="!noExport" type="button" class="btn btn-primary btn-sm gap-1" :disabled="!ids.length" :title="t('edit.attr.exportCsvTip')" data-testid="attr-export" @click="exportCsv">
          <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3v12M7 10l5 5 5-5" /><path d="M4 17v3h16v-3" /></svg>
          {{ t('edit.attr.exportCsv') }}
        </button>
      </div>

      <!-- 表格（虛擬捲動） -->
      <div ref="scroller" class="min-h-0 flex-1 overflow-auto focus:outline-none" tabindex="0" :aria-label="t('edit.attr.table')"
           data-testid="attr-scroller" @scroll="scrollTop = ($event.target as HTMLElement).scrollTop" @keydown="onKey">
        <table class="attr-grid min-w-max border-collapse">
          <thead class="sticky top-0 z-10">
            <tr>
              <th scope="col" class="w-12 border-b border-base-content/20 bg-base-100 px-2 py-1 text-right font-medium text-base-content/70">#</th>
              <th scope="col" class="w-14 border-b border-s border-base-content/20 bg-base-100 px-2 py-1 text-left font-medium text-base-content/70">{{ t('edit.attr.shape') }}</th>
              <th v-for="f in fields" :key="f.key" scope="col" :aria-sort="sortAria(f)" class="border-b border-s border-base-content/20 bg-base-100 p-0 text-left">
                <button type="button" class="block w-full min-w-24 px-2.5 py-1 text-left hover:bg-base-content/5" :data-testid="`attr-head-${f.name}`" @click="sortBy(f)">
                  <span class="flex items-center gap-1 font-semibold">{{ f.name }}<span class="text-base-content/60" aria-hidden="true">{{ sortMark(f) }}</span></span>
                  <span class="block text-xs font-normal text-base-content/70">{{ typeText(f) }}</span>
                </button>
              </th>
            </tr>
          </thead>
          <tbody>
            <tr v-if="start > 0" aria-hidden="true"><td :colspan="fields.length + 2" :style="{ height: `${start * ROW_H}px`, padding: 0 }"></td></tr>
            <tr v-for="row in slice" :key="row" class="cursor-default"
                :class="[selected.has(row) ? 'row-sel' : 'hover:bg-base-content/5', shapeOf(row) === 'deleted' ? 'row-del line-through' : '']"
                :style="{ height: `${ROW_H}px` }" :data-testid="`attr-row-${row}`" @click="onRowClick(row, $event)">
              <td class="border-b border-base-content/10 px-2 text-right text-base-content/70 tabular-nums">{{ row + 1 }}</td>
              <td class="border-b border-s border-base-content/10 px-2 no-underline" :data-testid="`attr-shape-${row}`">
                <span v-if="shapeOf(row)" class="shape-badge inline-block rounded border px-1 text-xs leading-4 text-base-content" :class="SHAPE_CLASS[shapeOf(row)!]">{{ SHAPE_TEXT[shapeOf(row)!] }}</span>
              </td>
              <td v-for="f in fields" :key="f.key" class="max-w-80 truncate border-b border-s border-base-content/10 px-2.5 whitespace-nowrap"
                  :class="cellClass(row, f)" :data-testid="`attr-cell-${row}-${f.name}`" @dblclick="startEdit(row, f)">
                <template v-if="editing && editing.row === row && editing.key === f.key">
                  <input ref="editInput" v-model="editing.text" type="text" class="input input-xs w-full min-w-32" :class="editing.error ? 'input-error' : 'input-primary'"
                         :aria-label="t('edit.attr.editCell', { name: f.name })" :aria-invalid="!!editing.error" :title="editing.error"
                         data-testid="attr-edit-input" @keydown.enter.prevent="commitEdit()" @keydown.esc.prevent="cancelEdit" @blur="commitEdit(false)" @click.stop />
                </template>
                <template v-else-if="work.rows[row][f.key] === null || work.rows[row][f.key] === undefined"><span class="cell-empty">—</span></template>
                <template v-else>{{ formatValue(f, work.rows[row][f.key] ?? null) }}</template>
              </td>
            </tr>
            <tr v-if="end < ids.length" aria-hidden="true"><td :colspan="fields.length + 2" :style="{ height: `${(ids.length - end) * ROW_H}px`, padding: 0 }"></td></tr>
          </tbody>
        </table>
        <p v-if="!ids.length" class="p-3 text-base-content/70">{{ t('edit.attr.noRows') }}</p>
      </div>
      <div class="flex shrink-0 flex-wrap items-center gap-x-4 border-t border-base-content/10 px-2 py-1 text-xs text-base-content/70" data-testid="attr-footer">
        <span>{{ t('edit.attr.total', { n: (work.count - shapes.deleted).toLocaleString('en-US') }) }}</span>
        <span v-if="ids.length !== work.count - shapes.deleted">{{ t('edit.attr.shown', { n: ids.length.toLocaleString('en-US') }) }}</span>
        <span v-if="modified">{{ t('edit.attr.modified', { n: modified.toLocaleString('en-US') }) }}</span>
        <span v-if="shapes.changed + shapes.added + shapes.deleted" data-testid="attr-shape-counts">{{ t('edit.attr.shapeCounts', { changed: shapes.changed, added: shapes.added, deleted: shapes.deleted }) }}</span>
        <span v-if="editing?.error" class="text-error" role="alert" data-testid="attr-edit-error">{{ editing.error }}</span>
        <span v-else>{{ t('edit.attr.hint') }}</span>
      </div>
    </template>
  </section>
</template>

<style scoped>
/* 表格的字小一點（使用者 2026-11-24）：工具列照舊 */
.attr-grid {
  font-size: 0.8125rem;
}
/* 選到的列：整列填滿主色壓暗、白字（同 .btn-solid、後台表格的 .row-selected） */
tr.row-sel > td {
  background-color: var(--color-primary);
  background-color: oklch(from var(--color-primary) min(l, 0.5) c h);
  color: #fff;
}
tr.row-sel .cell-empty {
  color: rgb(255 255 255 / 0.65);
}
tr.row-sel .shape-badge {
  background-color: var(--color-base-100);
}
tr.row-sel .cell-edited-sel {
  text-decoration: underline;
  text-decoration-color: var(--color-warning);
  text-decoration-thickness: 2px;
}
.cell-empty {
  color: color-mix(in oklab, var(--color-base-content) 40%, transparent);
}
tr.row-del:not(.row-sel) > td {
  color: color-mix(in oklab, var(--color-base-content) 60%, transparent);
}
.tb {
  border-radius: 0.25rem;
  border: 1px solid color-mix(in oklab, var(--color-base-content) 30%, transparent);
  background: var(--color-base-100);
  padding: 0.125rem 0.5rem;
  color: var(--color-base-content);
}
.tb:hover:not(:disabled) {
  background: color-mix(in oklab, var(--color-base-content) 8%, var(--color-base-100));
}
.tb:disabled {
  opacity: 0.45;
}
/* 圖示按鈕（2026-11-24）：開著的（只顯示選到的）實心，同 .btn-solid */
.tb-ic {
  display: inline-flex;
  align-items: center;
  padding: 0.25rem 0.375rem;
}
.tb-ic.on,
.tb-ic.on:hover:not(:disabled) {
  border-color: transparent;
  background: var(--color-primary);
  background: oklch(from var(--color-primary) min(l, 0.5) c h);
  color: #fff;
}
</style>
