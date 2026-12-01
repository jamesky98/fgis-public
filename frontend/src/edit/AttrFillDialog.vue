<script setup lang="ts">
// 屬性表的「一次填值」（決策紀錄第 43 條草圖）：選到的每一筆的某個欄位改成同一個值或清空；整批是一步，可以復原。
// 會蓋掉原本有值的幾筆先寫出來
import { computed, ref } from 'vue'
import { t } from '@/shared/i18n'
import type { AttrCtl } from './attrCtl'
import { parseInput, type FieldDef } from './vectorWork'

const props = defineProps<{ ctl: AttrCtl; id: string }>()
const emit = defineEmits<{ close: []; done: [n: number] }>()

const work = computed(() => {
  void props.ctl.state.tick
  return props.ctl.workOf(props.id)
})
const rows = computed(() => {
  void props.ctl.state.tick
  return [...(props.ctl.selectionOf(props.id) ?? [])]
})
const fields = computed<FieldDef[]>(() => work.value?.fields ?? [])
const key = ref(fields.value[0]?.key ?? '')
const mode = ref<'value' | 'clear'>('value')
const text = ref('')
const field = computed(() => fields.value.find((f) => f.key === key.value))
const parsed = computed(() => (mode.value === 'clear' || !field.value ? { value: null } : parseInput(field.value, text.value)))
const error = computed(() => ('error' in parsed.value ? parsed.value.error : ''))
/** 原本有值、會被蓋掉的筆數（值一樣的不算） */
const overwrite = computed(() => {
  const w = work.value
  if (!w || !field.value || 'error' in parsed.value) return 0
  const v = parsed.value.value
  return rows.value.filter((r) => {
    const old = w.rows[r][key.value] ?? null
    return old !== null && old !== v
  }).length
})
const typeText = (f: FieldDef) => ({ text: t('edit.attr.typeText'), int: t('edit.attr.typeInt'), real: t('edit.attr.typeReal'), date: t('edit.attr.typeDate'), bool: t('edit.attr.typeBool') }[f.type])

function apply() {
  if (!field.value || 'error' in parsed.value) return
  const value = parsed.value.value
  const n = props.ctl.edit(props.id, rows.value.map((row) => ({ row, key: key.value, value })))
  emit('done', n)
  emit('close')
}
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="attr-fill-title"
         data-testid="attr-fill-dialog" @keydown.esc="emit('close')">
      <form class="flex w-full max-w-sm flex-col gap-3 rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl" @submit.prevent="apply">
        <div class="flex items-center gap-2">
          <h2 id="attr-fill-title" class="text-base font-semibold">{{ t('edit.attr.fillTitle') }}</h2>
          <span class="rounded-full bg-primary/15 px-2">{{ t('edit.attr.selectedCount', { n: rows.length.toLocaleString('en-US') }) }}</span>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :aria-label="t('common.close')" @click="emit('close')">✕</button>
        </div>
        <label class="flex flex-col gap-1">{{ t('edit.attr.fillField') }}
          <select v-model="key" class="select select-sm" data-testid="attr-fill-field">
            <option v-for="f in fields" :key="f.key" :value="f.key">{{ f.name }}{{ t('common.paren', { text: typeText(f) }) }}</option>
          </select>
        </label>
        <fieldset class="flex flex-col gap-1.5">
          <legend class="mb-1">{{ t('edit.attr.fillWith') }}</legend>
          <label class="flex items-center gap-2"><input v-model="mode" type="radio" value="value" class="radio radio-xs" />{{ t('edit.attr.fillValue') }}</label>
          <input v-model="text" type="text" class="input input-sm ms-6" :disabled="mode !== 'value'" :aria-label="t('edit.attr.fillValueInput')" data-testid="attr-fill-value" />
          <label class="flex items-center gap-2"><input v-model="mode" type="radio" value="clear" class="radio radio-xs" data-testid="attr-fill-clear" />{{ t('edit.attr.fillClear') }}</label>
        </fieldset>
        <p v-if="error && text.trim()" class="text-xs text-error" role="alert" data-testid="attr-fill-error">{{ error }}</p>
        <p v-else-if="field" class="rounded bg-base-content/5 px-2.5 py-2 text-base-content/90" data-testid="attr-fill-preview">
          {{ t('edit.attr.fillPreview', { n: rows.length.toLocaleString('en-US'), name: field.name }) }}
          <template v-if="overwrite">{{ t('edit.attr.fillOverwrite', { n: overwrite.toLocaleString('en-US') }) }}</template>
          {{ t('edit.attr.fillUndo') }}
        </p>
        <div class="flex justify-end gap-2">
          <button type="button" class="btn btn-sm" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="submit" class="btn btn-primary btn-sm" :disabled="!field || !!error || !rows.length" data-testid="attr-fill-submit">
            {{ t('edit.attr.fillSubmit', { n: rows.length.toLocaleString('en-US') }) }}
          </button>
        </div>
      </form>
    </div>
  </Teleport>
</template>
