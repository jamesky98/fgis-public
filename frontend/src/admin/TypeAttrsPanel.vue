<script setup lang="ts">
// 分類的屬性欄位（決策紀錄第 20 條；0043）：選一個分類，列出它路徑上的全部欄位——上層的唯讀（到上層改），自己的可以增刪改、排序、停用。
// 規則在資料庫：同一條路徑上不能同代碼或同名稱、建立後不能改型別、有值的不能刪（改停用，值保留）。必填先只標示、不擋（使用者 2026-10-18），
// 這裡可以列出「必填沒填」的圖徵。代碼型欄位選用共用的代碼表（「代碼表」分頁管理）。
import { t } from '@/shared/i18n'
import { computed, reactive, ref, watch } from 'vue'
import { DATA_TYPE_NAMES, type DataType } from '@/shared/attrs'
import type { AdminApi, AdminAttrDef, CodeList, MissingRow, TypeRow } from './api'

const props = defineProps<{ api: AdminApi; type: TypeRow }>()
const emit = defineEmits<{ 'select-type': [code: string] }>()

const defs = ref<AdminAttrDef[]>([])
const lists = ref<CodeList[]>([])
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
const confirm = ref<string | null>(null) // 'delete:<id>'
const editing = ref<number | null>(null)
const missing = reactive<{ id: number | null; items: MissingRow[]; total: number; page: number }>({ id: null, items: [], total: 0, page: 0 })

const own = computed(() => defs.value.filter((d) => !d.inherited))
const activeLists = computed(() => lists.value.filter((l) => l.state === 'active'))
const writable = computed(() => props.type.state !== 'retired')
const numeric = (t: DataType) => t === 'number' || t === 'integer'

async function load() {
  try {
    ;[defs.value, lists.value] = await Promise.all([props.api.attrDefs(props.type.code), props.api.codeLists()])
  } catch (e) {
    notice.value = { text: t('admin.attrs.couldNotLoadAttributeFields', { message: (e as Error).message }), error: true }
  }
}
watch(() => props.type.code, () => {
  notice.value = null
  confirm.value = null
  editing.value = null
  missing.id = null
  void load()
}, { immediate: true })

async function run(text: string, fn: () => Promise<unknown>) {
  busy.value = true
  notice.value = null
  try {
    await fn()
    notice.value = { text, error: false }
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
    confirm.value = null
  }
}

function range(d: Pick<AdminAttrDef, 'dataType' | 'unit' | 'minValue' | 'maxValue' | 'maxLength' | 'codeListName' | 'codeList'>) {
  if (d.dataType === 'code') return t('admin.attrs.codeList', { codeList: d.codeListName ?? d.codeList })
  if (d.dataType === 'text') return d.maxLength ? t('admin.attrs.mostCharacters', { maxLength: d.maxLength }) : ''
  if (!numeric(d.dataType)) return ''
  const lo = d.minValue ?? null
  const hi = d.maxValue ?? null
  const r = lo !== null && hi !== null ? t('common.range', { from: lo, to: hi }) : lo !== null ? `≥ ${lo}` : hi !== null ? `≤ ${hi}` : ''
  return [r, d.unit].filter(Boolean).join(' ')
}

// ---------------------------------------------------------------- 新增
// 上下限、字數上限的輸入框是 type="number"：Vue 的 v-model 會把值轉成數字（空白時仍是字串），兩種都要接受
type NumIn = string | number
type DefForm = { code: string; name: string; nameEn: string; dataType: DataType; codeList: string; required: boolean; unit: string; minValue: NumIn; maxValue: NumIn; maxLength: NumIn; note: string }
const blank = (): DefForm => ({ code: '', name: '', nameEn: '', dataType: 'text', codeList: '', required: false, unit: '', minValue: '', maxValue: '', maxLength: '', note: '' })
const add = reactive<DefForm>(blank())
const edit = reactive<DefForm>(blank())
const numOrNull = (s: NumIn) => (String(s).trim() === '' ? null : Number(s))
function payload(f: DefForm) {
  return {
    name: f.name.trim(),
    required: f.required,
    unit: numeric(f.dataType) ? f.unit.trim() || null : null,
    minValue: numeric(f.dataType) ? numOrNull(f.minValue) : null,
    maxValue: numeric(f.dataType) ? numOrNull(f.maxValue) : null,
    maxLength: f.dataType === 'text' ? numOrNull(f.maxLength) : null,
    note: f.note.trim() || null,
    nameEn: f.nameEn.trim(),   // 0109：空白＝沒有（修改時＝清掉）
  }
}
function addDef() {
  const p = { ...payload(add), nameEn: add.nameEn.trim() || null, code: add.code.trim(), dataType: add.dataType, codeList: add.dataType === 'code' ? add.codeList || null : null }
  return run(t('admin.attrs.addedFieldFeaturesSubcategoriesAll', { p: p.name, nameZh: props.type.nameZh }), async () => {
    await props.api.addAttrDef(props.type.code, p)
    Object.assign(add, blank())
  })
}

// ---------------------------------------------------------------- 修改、排序、停用、刪除
function startEdit(d: AdminAttrDef) {
  editing.value = d.id
  Object.assign(edit, {
    code: d.code, name: d.name, nameEn: d.nameEn ?? '', dataType: d.dataType, codeList: d.codeList ?? '', required: d.required, unit: d.unit ?? '',
    minValue: d.minValue === null ? '' : String(d.minValue), maxValue: d.maxValue === null ? '' : String(d.maxValue),
    maxLength: d.maxLength === null ? '' : String(d.maxLength), note: d.note ?? '',
  })
}
function saveEdit(d: AdminAttrDef) {
  return run(t('admin.attrs.updatedFieldWhenRangeNarrowed', { edit: edit.name.trim() }), async () => {
    await props.api.setAttrDef(d.id, { ...payload(edit), dataType: d.dataType })
    editing.value = null
  })
}
function move(d: AdminAttrDef, step: -1 | 1) {
  const ids = own.value.map((x) => x.id)
  const i = ids.indexOf(d.id)
  const j = i + step
  if (j < 0 || j >= ids.length) return
  ;[ids[i], ids[j]] = [ids[j], ids[i]]
  return run(t('admin.attrs.fieldOrderAdjusted'), () => props.api.setAttrDefOrder(props.type.code, ids))
}
function setState(d: AdminAttrDef, state: 'active' | 'retired') {
  return run(state === 'retired' ? t('admin.attrs.retiredFormsQueriesNoLonger', { d: d.name, nValues: d.nValues }) : t('admin.attrs.restored', { d: d.name }),
    () => props.api.setAttrDefState(d.id, state))
}
function remove(d: AdminAttrDef) {
  return run(t('admin.attrs.deletedField', { d: d.name }), () => props.api.deleteAttrDef(d.id))
}
async function showMissing(d: AdminAttrDef, page = 0) {
  try {
    const r = await props.api.attrMissing(d.id, 50, page * 50)
    Object.assign(missing, { id: d.id, items: r.items, total: r.total, page })
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  }
}
</script>

<template>
  <div class="flex flex-col gap-2 rounded border border-base-content/15 p-3 text-sm" data-testid="type-attrs">
    <h4 class="font-semibold">{{ t('admin.attrs.attributeFields') }}</h4>
    <p class="text-xs text-base-content/70">
      {{ t('admin.attrs.featuresSubcategoriesAllHaveThese', { nameZh: type.nameZh }) }}
    </p>
    <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="attrs-notice">{{ notice.text }}</p>

    <div v-if="defs.length" class="overflow-x-auto">
      <table class="min-w-max">
        <thead>
          <tr class="border-b border-base-content/20 text-left">
            <th class="px-2">{{ t('admin.attrs.field') }}</th><th class="px-2">{{ t('admin.codes.code') }}</th><th class="px-2">{{ t('admin.attrs.type') }}</th><th class="px-2">{{ t('admin.attrs.rangeUnit') }}</th><th class="px-2">{{ t('admin.attrs.required') }}</th>
            <th class="px-2">{{ t('admin.attrs.belongs') }}</th><th class="px-2">{{ t('admin.attrs.filled') }}</th><th class="px-2">{{ t('filter.status') }}</th><th class="px-2"></th>
          </tr>
        </thead>
        <tbody>
          <template v-for="d in defs" :key="d.id">
            <tr class="border-b border-base-content/10" :class="d.inherited || d.state === 'retired' ? 'text-base-content/60' : ''" :data-testid="`attr-${d.code}`">
              <td class="px-2">{{ d.name }}<span v-if="d.note" class="ms-1 text-xs text-base-content/60" :title="d.note">ⓘ</span></td>
              <td class="px-2 font-mono">{{ d.code }}</td>
              <td class="px-2">{{ DATA_TYPE_NAMES[d.dataType] }}</td>
              <td class="px-2">{{ range(d) }}</td>
              <td class="px-2">{{ d.required ? t('admin.attrs.required') : '' }}</td>
              <td class="px-2">
                <button v-if="d.inherited" type="button" class="underline" @click="emit('select-type', d.ownerCode)">{{ d.ownerName }}</button>
                <template v-else>{{ t('admin.attrs.own') }}</template>
              </td>
              <td class="px-2">{{ d.nValues }}<span v-if="d.nKept" class="text-xs text-base-content/60">{{ t('admin.attrs.kept', { nKept: d.nKept }) }}</span></td>
              <td class="px-2">{{ d.state === 'active' ? t('admin.codes.use') : t('admin.codes.retired2') }}</td>
              <td class="px-2">
                <div v-if="!d.inherited && writable" class="flex flex-wrap items-center gap-1">
                  <button type="button" class="rounded border border-base-content/30 px-1" :disabled="busy" :aria-label="t('admin.attrs.moveUp')" @click="move(d, -1)">↑</button>
                  <button type="button" class="rounded border border-base-content/30 px-1" :disabled="busy" :aria-label="t('admin.attrs.moveDown')" @click="move(d, 1)">↓</button>
                  <button type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" :data-testid="`attr-edit-${d.code}`" @click="startEdit(d)">{{ t('admin.featured.edit') }}</button>
                  <button v-if="d.state === 'active'" type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="setState(d, 'retired')">{{ t('admin.codes.retire') }}</button>
                  <button v-else type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="setState(d, 'active')">{{ t('admin.codes.restore') }}</button>
                  <template v-if="d.nValues + d.nKept === 0">
                    <button v-if="confirm !== `delete:${d.id}`" type="button" class="px-1 text-error underline" @click="confirm = `delete:${d.id}`">{{ t('edit.feature.delete') }}</button>
                    <button v-else type="button" class="rounded border border-error px-2 text-error" :disabled="busy" :data-testid="`attr-delete-${d.code}`" @click="remove(d)">{{ t('admin.codes.confirmDelete') }}</button>
                  </template>
                  <button v-if="d.required && d.state === 'active'" type="button" class="px-1 underline" @click="showMissing(d)">{{ t('admin.attrs.missingRequired') }}</button>
                </div>
                <button v-else-if="d.required && d.state === 'active'" type="button" class="px-1 underline" @click="showMissing(d)">{{ t('admin.attrs.missingRequired') }}</button>
              </td>
            </tr>
            <!-- 修改（型別、代碼、代碼表建立後不能改：會改變既有值的意思） -->
            <tr v-if="editing === d.id">
              <td colspan="9" class="px-2 py-2">
                <form class="flex flex-wrap items-end gap-2" @submit.prevent="saveEdit(d)">
                  <label class="flex flex-col">{{ t('query.field.name') }}<input v-model="edit.name" class="w-40 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="30" required data-testid="attr-edit-name" /></label>
                  <label class="flex flex-col">{{ t('edit.feature.englishName') }}<input v-model="edit.nameEn" class="w-36 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="100" data-testid="attr-edit-name-en" /></label>
                  <template v-if="numeric(d.dataType)">
                    <label class="flex flex-col">{{ t('admin.attrs.minimum') }}<input v-model="edit.minValue" type="number" step="any" class="w-24 rounded border border-base-content/30 bg-base-100 px-1 py-1" /></label>
                    <label class="flex flex-col">{{ t('admin.attrs.maximum') }}<input v-model="edit.maxValue" type="number" step="any" class="w-24 rounded border border-base-content/30 bg-base-100 px-1 py-1" /></label>
                    <label class="flex flex-col">{{ t('admin.attrs.unit') }}<input v-model="edit.unit" class="w-20 rounded border border-base-content/30 bg-base-100 px-1 py-1" maxlength="10" /></label>
                  </template>
                  <label v-if="d.dataType === 'text'" class="flex flex-col">{{ t('admin.attrs.maximumLength') }}<input v-model="edit.maxLength" type="number" min="1" max="2000" class="w-24 rounded border border-base-content/30 bg-base-100 px-1 py-1" /></label>
                  <label class="flex items-center gap-1"><input v-model="edit.required" type="checkbox" class="checkbox checkbox-xs" />{{ t('admin.attrs.requiredMarkedOnlyNow') }}</label>
                  <label class="flex min-w-48 flex-1 flex-col">{{ t('admin.codes.description') }}<input v-model="edit.note" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="500" /></label>
                  <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="attr-edit-save">{{ t('edit.save') }}</button>
                  <button type="button" class="px-2 underline" @click="editing = null">{{ t('common.cancel') }}</button>
                </form>
              </td>
            </tr>
            <!-- 必填沒填的圖徵（地圖上看得到的） -->
            <tr v-if="missing.id === d.id">
              <td colspan="9" class="px-2 py-2" data-testid="attr-missing">
                <p>{{ t('admin.attrs.featuresNotFilledTotal', { d: d.name, total: missing.total }) }}<button type="button" class="ms-2 underline" @click="missing.id = null">{{ t('admin.attrs.collapse') }}</button></p>
                <ul class="ms-4 list-disc">
                  <li v-for="m in missing.items" :key="`${m.featureId}-${m.typeCode}`">{{ m.name ?? `#${m.featureId}` }}{{ t('common.paren', { text: m.townName ? `${m.typeName}${t('common.comma')}${m.townName}` : m.typeName }) }}</li>
                </ul>
                <div v-if="missing.total > 50" class="flex items-center gap-2">
                  <button type="button" class="rounded border border-base-content/30 px-2" :disabled="missing.page === 0" @click="showMissing(d, missing.page - 1)">{{ t('filter.prev') }}</button>
                  <span>{{ t('common.fraction', { a: missing.page + 1, b: Math.ceil(missing.total / 50) }) }}</span>
                  <button type="button" class="rounded border border-base-content/30 px-2" :disabled="(missing.page + 1) * 50 >= missing.total" @click="showMissing(d, missing.page + 1)">{{ t('filter.next') }}</button>
                </div>
              </td>
            </tr>
          </template>
        </tbody>
      </table>
    </div>
    <p v-else class="text-base-content/70">{{ t('admin.attrs.categoryIncludingUpperOnesHas') }}</p>

    <!-- 新增欄位 -->
    <form v-if="writable" class="flex flex-wrap items-end gap-2 border-t border-base-content/15 pt-2" data-testid="attr-add" @submit.prevent="addDef">
      <span class="basis-full font-semibold">{{ t('admin.attrs.addField', { nameZh: type.nameZh }) }}</span>
      <label class="flex flex-col">{{ t('query.field.name') }}<input v-model="add.name" class="w-36 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="30" required data-testid="attr-add-name" /></label>
      <label class="flex flex-col">{{ t('edit.feature.englishName') }}<input v-model="add.nameEn" class="w-36 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="100" data-testid="attr-add-name-en" /></label>
      <label class="flex flex-col">{{ t('admin.codes.codeLowercaseLettersDigitsUnderscores') }}<input v-model="add.code" class="w-36 rounded border border-base-content/30 bg-base-100 px-2 py-1 font-mono" maxlength="40" required pattern="[a-z][a-z0-9_]*" data-testid="attr-add-code" /></label>
      <label class="flex flex-col">{{ t('admin.attrs.type') }}
        <select v-model="add.dataType" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="attr-add-type">
          <option v-for="(label, k) in DATA_TYPE_NAMES" :key="k" :value="k">{{ label }}</option>
        </select>
      </label>
      <label v-if="add.dataType === 'code'" class="flex flex-col">{{ t('attrs.codeList') }}
        <select v-model="add.codeList" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" required data-testid="attr-add-list">
          <option value="" disabled>{{ t('admin.attrs.chooseCodeList') }}</option>
          <option v-for="l in activeLists" :key="l.code" :value="l.code">{{ t('admin.attrs.options', { l: l.name, n: l.items.filter((i) => i.state === 'active').length }) }}</option>
        </select>
      </label>
      <template v-if="numeric(add.dataType)">
        <label class="flex flex-col">{{ t('admin.attrs.minimum') }}<input v-model="add.minValue" type="number" step="any" class="w-24 rounded border border-base-content/30 bg-base-100 px-1 py-1" /></label>
        <label class="flex flex-col">{{ t('admin.attrs.maximum') }}<input v-model="add.maxValue" type="number" step="any" class="w-24 rounded border border-base-content/30 bg-base-100 px-1 py-1" /></label>
        <label class="flex flex-col">{{ t('admin.attrs.unit') }}<input v-model="add.unit" class="w-20 rounded border border-base-content/30 bg-base-100 px-1 py-1" maxlength="10" /></label>
      </template>
      <label v-if="add.dataType === 'text'" class="flex flex-col">{{ t('admin.attrs.maximumLength') }}<input v-model="add.maxLength" type="number" min="1" max="2000" class="w-24 rounded border border-base-content/30 bg-base-100 px-1 py-1" placeholder="500" /></label>
      <label class="flex items-center gap-1"><input v-model="add.required" type="checkbox" class="checkbox checkbox-xs" />{{ t('admin.attrs.requiredMarkedOnlyNow') }}</label>
      <label class="flex min-w-48 flex-1 flex-col">{{ t('admin.codes.description') }}<input v-model="add.note" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="500" /></label>
      <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="attr-add-save">{{ t('admin.lang.add') }}</button>
      <p class="basis-full text-xs text-base-content/70">
        {{ t('admin.attrs.codeTypeCodeListCannot') }}
        <template v-if="add.dataType === 'code' && !activeLists.length">{{ t('admin.attrs.thereNoCodeListsUse') }}</template>
      </p>
    </form>
  </div>
</template>
