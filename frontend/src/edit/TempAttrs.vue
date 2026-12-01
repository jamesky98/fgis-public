<script setup lang="ts">
// 右側「屬性」分頁：編輯對象是臨時圖層時，顯示選到那一筆的欄位（同屬性表那一列；決策紀錄第 43 條「介面」第 1 點）。
// 改值照屬性表的規則（parseInput）、同一條復原；選到好幾筆時請用屬性表的［一次填值］。
// ［欄位…］（使用者 2026-11-29）：和屬性表的同一個對話窗，不用打開屬性表也能新增、修改欄位
import { computed, ref, watch } from 'vue'
import { t } from '@/shared/i18n'
import type { AttrCtl } from './attrCtl'
import type { TempEdit } from './tempEdit'
import { editText, parseInput, type FieldDef, type Geom } from './vectorWork'

const props = defineProps<{ edit: TempEdit; ctl: AttrCtl }>()
const emit = defineEmits<{ fields: [id: string] }>()
const s = props.edit.state
const info = computed(() => props.edit.info())
const work = computed(() => {
  void s.tick
  void props.ctl.state.tick
  return s.target ? props.ctl.workOf(s.target) : null
})
const row = computed(() => (info.value?.count === 1 ? info.value.first : null))

/** 幾何的種類（點、線、面；集合或沒有幾何的叫「形狀」） */
function kindText(g: Geom | null): string {
  const ty = (g?.type ?? '').replace(/^Multi/, '')
  return ty === 'Point' ? t('edit.temp.kindPoint') : ty === 'LineString' ? t('edit.temp.kindLine') : ty === 'Polygon' ? t('edit.temp.kindPolygon') : t('edit.temp.kindShape')
}
/** 形狀的狀態（使用者 2026-11-29：原本的「新增」像按鈕，改成「新畫的點」「點已改」，看得出種類與狀態） */
const SHAPE = computed(() => {
  const w = work.value
  const r = row.value
  const st = w && r !== null ? w.shapeState(r) : null
  if (!w || r === null || (st !== 'new' && st !== 'changed')) return ''
  const kind = kindText(w.geom(r))
  return st === 'new' ? t('edit.temp.shapeNew', { kind }) : t('edit.temp.shapeChanged', { kind })
})

/** 正在打的值與錯誤（欄位代號 → 文字） */
const drafts = ref<Record<string, string>>({})
const errors = ref<Record<string, string>>({})
watch([row, () => props.ctl.state.tick], () => {
  const w = work.value
  const r = row.value
  const next: Record<string, string> = {}
  if (w && r !== null) for (const f of w.fields) next[f.key] = editText(f, w.rows[r]?.[f.key] ?? null)
  drafts.value = next
  errors.value = {}
}, { immediate: true })

function commit(f: FieldDef) {
  const w = work.value
  const r = row.value
  if (!w || r === null || !s.target) return
  const res = parseInput(f, drafts.value[f.key] ?? '')
  if ('error' in res) {
    errors.value = { ...errors.value, [f.key]: res.error }
    return
  }
  errors.value = { ...errors.value, [f.key]: '' }
  props.ctl.edit(s.target, [{ row: r, key: f.key, value: res.value }])
}
</script>

<template>
  <div class="flex flex-col gap-2" data-testid="temp-attrs">
    <div v-if="work && s.target" class="flex justify-end">
      <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5 hover:bg-base-content/10" data-testid="temp-attr-fields"
              @click="emit('fields', s.target)">{{ t('edit.attr.fields') }}</button>
    </div>
    <p v-if="!info?.count" class="text-base-content/70">{{ t('edit.temp.attrsNone') }}</p>
    <p v-else-if="row === null" class="text-base-content/70">{{ t('edit.temp.attrsMany', { n: info.count.toLocaleString('en-US') }) }}</p>
    <template v-else-if="work">
      <p class="font-semibold">#{{ (row + 1).toLocaleString('en-US') }}<span v-if="SHAPE" class="ms-2 rounded border border-base-content/30 px-1 text-xs font-normal" data-testid="temp-attr-shape">{{ SHAPE }}</span></p>
      <p v-if="!work.fields.length" class="text-base-content/70">{{ t('edit.temp.attrsNoFields') }}</p>
      <label v-for="f in work.fields" :key="f.key" class="flex flex-col gap-0.5">
        <span class="text-xs text-base-content/75">{{ f.name }}</span>
        <input v-model="drafts[f.key]" type="text" class="input input-sm" :class="errors[f.key] ? 'input-error' : ''" :aria-invalid="!!errors[f.key]"
               :data-testid="`temp-attr-${f.name}`" @change="commit(f)" @keydown.enter.prevent="commit(f)" />
        <span v-if="errors[f.key]" class="text-xs text-error" role="alert">{{ errors[f.key] }}</span>
      </label>
      <p class="text-xs text-base-content/75">{{ t('edit.temp.attrsHint') }}</p>
    </template>
  </div>
</template>
