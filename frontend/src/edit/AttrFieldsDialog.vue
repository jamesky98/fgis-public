<script setup lang="ts">
// 屬性表的「欄位」（決策紀錄第 43 條草圖）：調整順序（拖 ⠿ 或上下鍵）、改名、刪除、新增。都能在屬性表復原。
// 原檔的欄位定義（型別、長度、小數位）保留，輸出照它寫；新增的欄位由這裡定型別與長度。
import { computed, ref } from 'vue'
import { t } from '@/shared/i18n'
import type { AttrCtl } from './attrCtl'
import { MAX_FIELDS, nameProblem, widthProblem, type FieldDef, type FieldType } from './vectorWork'

const props = defineProps<{ ctl: AttrCtl; id: string; title: string }>()
const emit = defineEmits<{ close: [] }>()

const fields = computed<FieldDef[]>(() => {
  void props.ctl.state.tick
  return [...(props.ctl.workOf(props.id)?.fields ?? [])]
})
const origKeys = computed(() => new Set((props.ctl.workOf(props.id)?.origFields ?? []).map((f) => f.key)))

const TYPES: { value: FieldType; label: string }[] = [
  { value: 'text', label: t('edit.attr.typeText') },
  { value: 'int', label: t('edit.attr.typeInt') },
  { value: 'real', label: t('edit.attr.typeReal') },
  { value: 'date', label: t('edit.attr.typeDate') },
  { value: 'bool', label: t('edit.attr.typeBool') },
]
const typeName = (ty: FieldType) => TYPES.find((x) => x.value === ty)?.label ?? ty
const widthText = (f: FieldDef) => (f.type === 'date' || f.type === 'bool' ? '—' : !f.width ? t('edit.attr.widthAuto') : f.type === 'real' ? `${f.width}.${f.precision}` : String(f.width))

// 改名
const renaming = ref<{ key: string; text: string; error: string } | null>(null)
function startRename(f: FieldDef) {
  renaming.value = { key: f.key, text: f.name, error: '' }
  asking.value = null
}
function commitRename() {
  const r = renaming.value
  if (!r) return
  const p = nameProblem(r.text, fields.value, r.key)
  if (p) {
    r.error = p
    return
  }
  props.ctl.renameField(props.id, r.key, r.text)
  renaming.value = null
}

// 刪除（先問一次：值會一起不見，可以在屬性表復原）
const asking = ref<string | null>(null)
function remove(key: string) {
  props.ctl.removeField(props.id, key)
  asking.value = null
}

// 調順序：拖曳或上下鍵
const dragFrom = ref<number | null>(null)
function onDrop(to: number) {
  if (dragFrom.value !== null && dragFrom.value !== to) props.ctl.moveField(props.id, dragFrom.value, to)
  dragFrom.value = null
}
function move(i: number, d: -1 | 1) {
  const to = i + d
  if (to >= 0 && to < fields.value.length) props.ctl.moveField(props.id, i, to)
}

// 新增
const add = ref({ name: '', type: 'text' as FieldType, width: 20, precision: 0 })
const addError = ref('')
const needsWidth = computed(() => add.value.type !== 'date' && add.value.type !== 'bool')
function onTypeChange() {
  const d = { text: [20, 0], int: [9, 0], real: [12, 3], date: [0, 0], bool: [0, 0] }[add.value.type]
  add.value.width = d[0]
  add.value.precision = d[1]
}
function doAdd() {
  if (fields.value.length >= MAX_FIELDS) return void (addError.value = t('edit.attr.tooManyFields', { max: MAX_FIELDS }))
  const a = add.value
  const p = nameProblem(a.name, fields.value) ?? widthProblem(a.type, Number(a.width), Number(a.precision))
  if (p) return void (addError.value = p)
  props.ctl.addField(props.id, { name: a.name, type: a.type, width: needsWidth.value ? Number(a.width) : 0, precision: a.type === 'real' ? Number(a.precision) : 0 })
  add.value = { name: '', type: a.type, width: a.width, precision: a.precision }
  addError.value = ''
}
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="attr-fields-title"
         data-testid="attr-fields-dialog" @keydown.esc="renaming ? (renaming = null) : asking ? (asking = null) : emit('close')">
      <div class="flex max-h-full w-full max-w-xl flex-col gap-3 overflow-hidden rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl">
        <div class="flex items-center gap-2">
          <h2 id="attr-fields-title" class="text-base font-semibold">{{ t('edit.attr.fieldsTitle') }}</h2>
          <span class="min-w-0 truncate text-base-content/70">{{ title }}</span>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :aria-label="t('common.close')" data-testid="attr-fields-close" @click="emit('close')">✕</button>
        </div>

        <div class="min-h-0 overflow-y-auto">
          <div class="grid grid-cols-[1.5rem_minmax(0,1fr)_5rem_4.5rem_6.5rem] gap-2 px-1.5 pb-1 text-xs text-base-content/70">
            <span></span><span>{{ t('edit.attr.colName') }}</span><span>{{ t('edit.attr.colType') }}</span><span>{{ t('edit.attr.colWidth') }}</span><span></span>
          </div>
          <ul class="flex flex-col gap-1" data-testid="attr-fields-list">
            <li v-for="(f, i) in fields" :key="f.key" draggable="true"
                class="grid grid-cols-[1.5rem_minmax(0,1fr)_5rem_4.5rem_6.5rem] items-center gap-2 rounded px-1.5 py-1"
                :class="[origKeys.has(f.key) ? 'bg-base-content/5' : 'bg-warning/15 outline outline-1 outline-warning/60', dragFrom === i ? 'opacity-50' : '']"
                :data-testid="`attr-field-${f.name}`" @dragstart="dragFrom = i" @dragover.prevent @drop="onDrop(i)" @dragend="dragFrom = null">
              <span class="cursor-grab text-base-content/60" :title="t('edit.attr.dragToReorder')" aria-hidden="true">⠿</span>
              <span class="flex min-w-0 items-center gap-1.5">
                <template v-if="renaming?.key === f.key">
                  <input v-model="renaming.text" type="text" class="input input-xs min-w-0 flex-1" :class="renaming.error ? 'input-error' : ''" :aria-label="t('edit.attr.renameField', { name: f.name })"
                         data-testid="attr-rename-input" @keydown.enter.prevent="commitRename" @keydown.esc.stop.prevent="renaming = null" />
                </template>
                <template v-else>
                  <span class="truncate">{{ f.name }}</span>
                  <span v-if="!origKeys.has(f.key)" class="shrink-0 rounded bg-warning/25 px-1 text-xs">{{ t('edit.attr.newField') }}</span>
                </template>
              </span>
              <span>{{ typeName(f.type) }}</span>
              <span class="tabular-nums">{{ widthText(f) }}</span>
              <span class="flex justify-end gap-0.5">
                <template v-if="asking === f.key">
                  <button type="button" class="rounded bg-error px-1.5 text-xs text-error-content" :data-testid="`attr-delete-confirm-${f.name}`" @click="remove(f.key)">{{ t('edit.attr.delete') }}</button>
                  <button type="button" class="rounded px-1 text-xs hover:bg-base-content/10" @click="asking = null">{{ t('common.cancel') }}</button>
                </template>
                <template v-else-if="renaming?.key === f.key">
                  <button type="button" class="rounded px-1.5 text-xs hover:bg-base-content/10" data-testid="attr-rename-ok" @click="commitRename">{{ t('edit.attr.ok') }}</button>
                </template>
                <template v-else>
                  <button type="button" class="ib" :disabled="i === 0" :aria-label="t('edit.attr.moveUp', { name: f.name })" @click="move(i, -1)">↑</button>
                  <button type="button" class="ib" :disabled="i === fields.length - 1" :aria-label="t('edit.attr.moveDown', { name: f.name })" @click="move(i, 1)">↓</button>
                  <button type="button" class="ib" :aria-label="t('edit.attr.renameField', { name: f.name })" :title="t('edit.attr.rename')" :data-testid="`attr-rename-${f.name}`" @click="startRename(f)">
                    <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="M4 20h4L19 9l-4-4L4 16z" /></svg>
                  </button>
                  <button type="button" class="ib text-error" :aria-label="t('edit.attr.deleteField', { name: f.name })" :title="t('edit.attr.delete')" :data-testid="`attr-delete-${f.name}`" @click="(asking = f.key), (renaming = null)">
                    <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13" /></svg>
                  </button>
                </template>
              </span>
              <p v-if="renaming?.key === f.key && renaming.error" class="col-span-5 text-xs text-error" role="alert">{{ renaming.error }}</p>
              <p v-if="asking === f.key" class="col-span-5 text-xs text-base-content/80">{{ t('edit.attr.deleteAsk', { name: f.name }) }}</p>
            </li>
          </ul>
          <p v-if="!fields.length" class="p-2 text-base-content/70">{{ t('edit.attr.noFields') }}</p>
          <p class="mt-2 text-xs text-base-content/70">{{ t('edit.attr.fieldsNote') }}</p>
        </div>

        <form class="flex flex-wrap items-end gap-2 rounded border border-dashed border-base-content/40 p-2.5" data-testid="attr-add-form" @submit.prevent="doAdd">
          <span class="basis-full font-semibold">{{ t('edit.attr.addField') }}</span>
          <label class="flex min-w-36 flex-1 flex-col gap-0.5">{{ t('edit.attr.colName') }}
            <input v-model="add.name" type="text" class="input input-sm" data-testid="attr-add-name" />
          </label>
          <label class="flex flex-col gap-0.5">{{ t('edit.attr.colType') }}
            <select v-model="add.type" class="select select-sm" data-testid="attr-add-type" @change="onTypeChange">
              <option v-for="o in TYPES" :key="o.value" :value="o.value">{{ o.label }}</option>
            </select>
          </label>
          <label class="flex w-20 flex-col gap-0.5">{{ t('edit.attr.colWidth') }}
            <input v-model.number="add.width" type="number" min="1" class="input input-sm" :disabled="!needsWidth" data-testid="attr-add-width" />
          </label>
          <label class="flex w-20 flex-col gap-0.5">{{ t('edit.attr.colPrecision') }}
            <input v-model.number="add.precision" type="number" min="0" class="input input-sm" :disabled="add.type !== 'real'" data-testid="attr-add-precision" />
          </label>
          <button type="submit" class="btn btn-primary btn-sm" data-testid="attr-add-submit">{{ t('edit.attr.add') }}</button>
          <p v-if="addError" class="basis-full text-xs text-error" role="alert" data-testid="attr-add-error">{{ addError }}</p>
        </form>
      </div>
    </div>
  </Teleport>
</template>

<style scoped>
.ib {
  display: inline-flex;
  min-width: 1.35rem;
  justify-content: center;
  border-radius: 0.25rem;
  padding: 0.125rem;
}
.ib:hover:not(:disabled) {
  background: color-mix(in oklab, var(--color-base-content) 10%, transparent);
}
.ib:disabled {
  opacity: 0.35;
}
</style>
