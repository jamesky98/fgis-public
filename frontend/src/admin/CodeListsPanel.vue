<script setup lang="ts">
// 代碼表（決策紀錄第 20 條 2026-10-18 補充：使用者選共用的代碼表）：代碼型的屬性欄位選用其中一個，多個分類共用同一組選項，改一次全部生效。
// 規則在資料庫（0043）：有圖徵選了的選項不能刪（改停用：表單不能再選，已填的照舊顯示）；有使用中欄位的代碼表不能停用；有欄位用的不能刪。
import { t } from '@/shared/i18n'
import { computed, reactive, ref } from 'vue'
import type { AdminApi, CodeList } from './api'

const props = defineProps<{ api: AdminApi }>()

const lists = ref<CodeList[]>([])
const selected = ref<string | null>(null)
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
const confirm = ref<string | null>(null)
const cur = computed(() => lists.value.find((l) => l.code === selected.value) ?? null)

async function load() {
  try {
    lists.value = await props.api.codeLists()
    if (!cur.value) selected.value = lists.value[0]?.code ?? null
    if (cur.value) Object.assign(info, { name: cur.value.name, nameEn: cur.value.nameEn ?? '', note: cur.value.note ?? '' })
  } catch (e) {
    notice.value = { text: t('admin.codes.couldNotLoadCodeLists', { message: (e as Error).message }), error: true }
  }
}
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
function pick(code: string) {
  selected.value = code
  confirm.value = null
  const l = lists.value.find((x) => x.code === code)
  if (l) Object.assign(info, { name: l.name, nameEn: l.nameEn ?? '', note: l.note ?? '' })
}

const created = reactive({ code: '', name: '', nameEn: '', note: '' })
function addList() {
  return run(t('admin.codes.addedCodeList', { created: created.name.trim() }), async () => {
    await props.api.addCodeList({ code: created.code.trim(), name: created.name.trim(), nameEn: created.nameEn.trim() || null, note: created.note.trim() || null })
    selected.value = created.code.trim()
    Object.assign(created, { code: '', name: '', nameEn: '', note: '' })
  })
}
const info = reactive({ name: '', nameEn: '', note: '' })
function saveInfo(state?: 'active' | 'retired') {
  const l = cur.value!
  const st = state ?? l.state
  return run(state === 'retired' ? t('admin.codes.retired', { l: l.name }) : state === 'active' ? t('admin.codes.restored', { l: l.name }) : t('admin.codes.updated', { info: info.name.trim() }),
    () => props.api.setCodeList(l.code, { name: info.name.trim(), note: info.note.trim() || null, state: st, ...(state ? {} : { nameEn: info.nameEn.trim() }) }))
}
function removeList() {
  const l = cur.value!
  return run(t('admin.codes.deletedCodeList', { l: l.name }), async () => {
    await props.api.deleteCodeList(l.code)
    selected.value = null
  })
}

// 選項：新增、改名稱與排序、停用、刪除（沒人用的）
const item = reactive({ code: '', name: '', nameEn: '', sortOrder: '' as string | number })
function addItem() {
  const l = cur.value!
  const so = String(item.sortOrder).trim()   // type="number" 的 v-model 會給數字
  return run(t('admin.codes.addedOption', { l: l.name, item: item.name.trim() }), async () => {
    await props.api.setCodeItem(l.code, item.code.trim(), { name: item.name.trim(), nameEn: item.nameEn.trim() || null, sortOrder: so === '' ? null : Number(so), state: 'active' })
    Object.assign(item, { code: '', name: '', nameEn: '', sortOrder: '' })
  })
}
function saveItem(it: CodeList['items'][number], patch: Partial<{ name: string; nameEn: string; sortOrder: number; state: 'active' | 'retired' }>) {
  const l = cur.value!
  const next = { name: patch.name ?? it.name, sortOrder: patch.sortOrder ?? it.sortOrder, state: patch.state ?? it.state,
    ...(patch.nameEn !== undefined ? { nameEn: patch.nameEn } : {}) }
  if (next.name.trim() === '') return
  return run(t('admin.codes.updatedOption', { next: next.name }), () => props.api.setCodeItem(l.code, it.code, next))
}
function removeItem(code: string) {
  const l = cur.value!
  return run(t('admin.codes.deletedOption', { code }), () => props.api.deleteCodeItem(l.code, code))
}

void load()
</script>

<template>
  <section class="flex flex-col gap-3 lg:flex-row" data-testid="code-lists-panel">
    <div class="flex min-w-64 flex-col gap-2 lg:w-72">
      <ul class="max-h-[60vh] overflow-auto rounded border border-base-content/15 text-sm" data-testid="code-lists">
        <li v-for="l in lists" :key="l.code">
          <button type="button" class="flex w-full items-baseline gap-1 px-2 py-0.5 text-left hover:bg-base-content/10"
                  :class="[selected === l.code ? 'bg-base-content/15 font-semibold' : '', l.state === 'retired' ? 'text-base-content/50' : '']"
                  :data-testid="`list-${l.code}`" @click="pick(l.code)">
            <span class="truncate">{{ l.name }}</span>
            <span v-if="l.state === 'retired'" class="text-xs text-warning">{{ t('admin.codes.retired2') }}</span>
            <span class="ms-auto shrink-0 text-xs text-base-content/60">{{ l.items.length }}</span>
          </button>
        </li>
        <li v-if="!lists.length" class="px-2 py-1 text-base-content/70">{{ t('admin.codes.noCodeListsYet') }}</li>
      </ul>
      <form class="flex flex-col gap-1 rounded border border-base-content/15 p-2 text-sm" data-testid="list-add" @submit.prevent="addList">
        <span class="font-semibold">{{ t('admin.codes.addCodeList') }}</span>
        <label class="flex flex-col">{{ t('query.field.name') }}<input v-model="created.name" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="50" required data-testid="list-add-name" /></label>
        <label class="flex flex-col">{{ t('edit.feature.englishName') }}<input v-model="created.nameEn" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="100" data-testid="list-add-name-en" /></label>
        <label class="flex flex-col">{{ t('admin.codes.codeLowercaseLettersDigitsUnderscores') }}<input v-model="created.code" class="rounded border border-base-content/30 bg-base-100 px-2 py-1 font-mono" maxlength="40" required pattern="[a-z][a-z0-9_]+" data-testid="list-add-code" /></label>
        <label class="flex flex-col">{{ t('admin.codes.description') }}<input v-model="created.note" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="500" /></label>
        <button type="submit" class="btn-solid self-start rounded px-3 py-1" :disabled="busy" data-testid="list-add-save">{{ t('admin.lang.add') }}</button>
      </form>
    </div>

    <div v-if="cur" class="flex min-w-0 flex-1 flex-col gap-3 text-sm" data-testid="list-detail">
      <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="lists-notice">{{ notice.text }}</p>
      <h3 class="text-base font-semibold">{{ cur.name }} <span class="font-mono text-sm font-normal text-base-content/60">{{ cur.code }}</span>
        <span class="ms-2 text-sm font-normal" :class="cur.state === 'active' ? 'text-success' : 'text-warning'">{{ cur.state === 'active' ? t('admin.codes.use') : t('admin.codes.retired2') }}</span></h3>
      <p class="text-base-content/80">
        {{ t('admin.codes.usedFields') }}<template v-if="cur.usedBy.length">{{ cur.usedBy.map((u) => t('admin.codes.of', { typeName: u.typeName, u: u.name, retired: u.state === 'retired' ? t('admin.codes.retired3') : '' })).join(t('common.listSep')) }}</template><template v-else>{{ t('edit.vector.none') }}</template>
      </p>

      <form class="flex flex-wrap items-end gap-2 rounded border border-base-content/15 p-3" @submit.prevent="saveInfo()">
        <label class="flex flex-col">{{ t('query.field.name') }}<input v-model="info.name" class="w-48 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="50" required /></label>
        <label class="flex flex-col">{{ t('edit.feature.englishName') }}<input v-model="info.nameEn" class="w-48 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="100" data-testid="list-name-en" /></label>
        <label class="flex min-w-64 flex-1 flex-col">{{ t('admin.codes.description') }}<input v-model="info.note" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="500" /></label>
        <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy">{{ t('edit.save') }}</button>
        <button v-if="cur.state === 'active'" type="button" class="rounded border border-base-content/30 px-2 py-1" :disabled="busy" @click="saveInfo('retired')">{{ t('admin.codes.retire') }}</button>
        <button v-else type="button" class="rounded border border-base-content/30 px-2 py-1" :disabled="busy" @click="saveInfo('active')">{{ t('admin.codes.restore') }}</button>
        <template v-if="!cur.usedBy.length">
          <button v-if="confirm !== 'delete-list'" type="button" class="px-2 text-error underline" @click="confirm = 'delete-list'">{{ t('edit.feature.delete') }}</button>
          <button v-else type="button" class="rounded border border-error px-2 py-1 text-error" :disabled="busy" data-testid="list-delete" @click="removeList">{{ t('admin.codes.confirmDeletingOptionsDeletedToo', { cur: cur.name }) }}</button>
        </template>
      </form>

      <div class="flex flex-col gap-2 rounded border border-base-content/15 p-3">
        <h4 class="font-semibold">{{ t('admin.codes.options') }}</h4>
        <div class="overflow-x-auto">
          <table class="min-w-max">
            <thead>
              <tr class="border-b border-base-content/20 text-left"><th class="px-2">{{ t('admin.codes.code') }}</th><th class="px-2">{{ t('query.field.name') }}</th><th class="px-2">{{ t('edit.feature.englishName') }}</th><th class="px-2">{{ t('admin.codes.order') }}</th><th class="px-2">{{ t('filter.status') }}</th><th class="px-2"></th></tr>
            </thead>
            <tbody>
              <tr v-for="it in cur.items" :key="it.code" class="border-b border-base-content/10" :class="it.state === 'retired' ? 'text-base-content/60' : ''" :data-testid="`item-${it.code}`">
                <td class="px-2 font-mono">{{ it.code }}</td>
                <td class="px-2"><input :value="it.name" class="w-48 rounded border border-base-content/30 bg-base-100 px-1" maxlength="50"
                                        @change="saveItem(it, { name: ($event.target as HTMLInputElement).value.trim() })" /></td>
                <td class="px-2"><input :value="it.nameEn ?? ''" class="w-48 rounded border border-base-content/30 bg-base-100 px-1" maxlength="100"
                                        :aria-label="t('admin.codes.englishNameOf', { code: it.code })" :data-testid="`item-name-en-${it.code}`"
                                        @change="saveItem(it, { nameEn: ($event.target as HTMLInputElement).value.trim() })" /></td>
                <td class="px-2"><input :value="it.sortOrder" type="number" class="w-20 rounded border border-base-content/30 bg-base-100 px-1"
                                        @change="saveItem(it, { sortOrder: Number(($event.target as HTMLInputElement).value) })" /></td>
                <td class="px-2">{{ it.state === 'active' ? t('admin.codes.use') : t('admin.codes.retired2') }}</td>
                <td class="px-2">
                  <div class="flex items-center gap-1">
                    <button v-if="it.state === 'active'" type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="saveItem(it, { state: 'retired' })">{{ t('admin.codes.retire') }}</button>
                    <button v-else type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="saveItem(it, { state: 'active' })">{{ t('admin.codes.restore') }}</button>
                    <button v-if="confirm !== `item:${it.code}`" type="button" class="px-1 text-error underline" @click="confirm = `item:${it.code}`">{{ t('edit.feature.delete') }}</button>
                    <button v-else type="button" class="rounded border border-error px-2 text-error" :disabled="busy" :data-testid="`item-delete-${it.code}`" @click="removeItem(it.code)">{{ t('admin.codes.confirmDelete') }}</button>
                  </div>
                </td>
              </tr>
              <tr v-if="!cur.items.length"><td colspan="5" class="px-2 text-base-content/70">{{ t('admin.codes.noOptionsYet') }}</td></tr>
            </tbody>
          </table>
        </div>
        <form class="flex flex-wrap items-end gap-2 border-t border-base-content/15 pt-2" data-testid="item-add" @submit.prevent="addItem">
          <label class="flex flex-col">{{ t('admin.codes.codeLettersDigitsUnderscoresDots') }}<input v-model="item.code" class="w-32 rounded border border-base-content/30 bg-base-100 px-2 py-1 font-mono" maxlength="40" required pattern="[A-Za-z0-9_.\-]+" data-testid="item-add-code" /></label>
          <label class="flex flex-col">{{ t('query.field.name') }}<input v-model="item.name" class="w-48 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="50" required data-testid="item-add-name" /></label>
          <label class="flex flex-col">{{ t('edit.feature.englishName') }}<input v-model="item.nameEn" class="w-48 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="100" data-testid="item-add-name-en" /></label>
          <label class="flex flex-col">{{ t('admin.codes.order') }}<input v-model="item.sortOrder" type="number" class="w-20 rounded border border-base-content/30 bg-base-100 px-1 py-1" :placeholder="t('edit.georefExport.auto')" /></label>
          <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="item-add-save">{{ t('admin.codes.addOption') }}</button>
        </form>
        <p class="text-xs text-base-content/70">{{ t('admin.codes.optionsAlreadyChosenFeaturesCannot') }}</p>
      </div>
    </div>
  </section>
</template>
