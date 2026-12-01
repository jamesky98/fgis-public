<script setup lang="ts">
// 群組（0115；決策紀錄第 44 條）：權限給群組、帳號加入群組。只有進階管理者（admin_r）能用這一頁。
// 規則在資料庫：內建的四個群組不能改、不能刪；不能給出比自己多的權限；不能拿掉自己的進階管理權限。
// 擋下時把資料庫的原因顯示出來，前端不先猜（mine 只用來把自己沒有的權限標出來，不擋）。
// 刪除按兩下才執行（不用 window.confirm，同帳號分頁）。
import { t } from '@/shared/i18n'
import { onMounted, reactive, ref } from 'vue'
import { PERMISSIONS, groupName, permName, type Permission } from '@/shared/auth'
import { fmtTime, type AdminApi, type GroupInput, type GroupRow } from './api'

const props = defineProps<{ api: AdminApi; mine: readonly string[] }>()

const groups = ref<GroupRow[]>([])
const loading = ref(false)
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
/** 正在修改的群組（id；null＝新增）；undefined＝沒有在改 */
const editing = ref<number | null | undefined>(undefined)
const confirmDelete = ref<number | null>(null)
const form = reactive<GroupInput>({ code: '', name: '', nameEn: null, note: null, permissions: [] })

async function load() {
  loading.value = true
  try {
    groups.value = await props.api.groups()
  } catch (e) {
    notice.value = { text: t('admin.groups.couldNotLoad', { message: (e as Error).message }), error: true }
  } finally {
    loading.value = false
  }
}

function startNew() {
  Object.assign(form, { code: '', name: '', nameEn: null, note: null, permissions: ['view'] })
  editing.value = null
}
function startEdit(g: GroupRow) {
  Object.assign(form, { code: g.code, name: g.name, nameEn: g.nameEn, note: g.note, permissions: [...g.permissions] })
  editing.value = g.id
}
function togglePerm(p: Permission, on: boolean) {
  const i = form.permissions.indexOf(p)
  if (on && i < 0) form.permissions.push(p)
  if (!on && i >= 0) form.permissions.splice(i, 1)
}

async function run(text: string, fn: () => Promise<unknown>) {
  busy.value = true
  notice.value = null
  try {
    await fn()
    notice.value = { text, error: false }
    editing.value = undefined
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
    confirmDelete.value = null
  }
}

function save() {
  const id = editing.value ?? null
  const g: GroupInput = {
    code: form.code.trim(), name: form.name.trim(), nameEn: form.nameEn?.trim() || null, note: form.note?.trim() || null,
    // 照權限的順序送（畫面點的順序不影響）
    permissions: PERMISSIONS.filter((p) => form.permissions.includes(p)),
  }
  return run(id === null ? t('admin.groups.added', { name: g.name }) : t('admin.groups.saved', { name: g.name }), () => props.api.saveGroup(id, g))
}
function remove(g: GroupRow) {
  return run(t('admin.groups.deleted', { name: groupName(g) }), () => props.api.deleteGroup(g.id))
}

onMounted(load)
</script>

<template>
  <section class="flex flex-col gap-4" data-testid="groups-panel">
    <p class="text-sm text-base-content/80">{{ t('admin.groups.intro') }}</p>
    <p class="text-xs text-base-content/70">{{ t('admin.groups.laterPhases') }}</p>
    <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="groups-notice">{{ notice.text }}</p>

    <div class="overflow-x-auto">
      <table class="min-w-max text-sm" data-testid="groups-table">
        <thead>
          <tr class="border-b border-base-content/20 text-left">
            <th class="px-2 py-1">{{ t('admin.groups.name') }}</th><th class="px-2 py-1">{{ t('admin.groups.code') }}</th>
            <th class="px-2 py-1">{{ t('admin.groups.permissions') }}</th><th class="px-2 py-1">{{ t('admin.groups.members') }}</th>
            <th class="px-2 py-1">{{ t('admin.layers.lastChanged') }}</th><th class="px-2 py-1">{{ t('admin.lang.actions') }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="g in groups" :key="g.id" class="border-b border-base-content/10 align-top" :data-testid="`group-${g.code}`">
            <td class="px-2 py-1">
              {{ groupName(g) }}<span v-if="g.builtin" class="ms-1 text-xs text-base-content/60">{{ t('admin.groups.builtin') }}</span>
              <div v-if="g.note" class="max-w-72 text-xs text-base-content/70">{{ g.note }}</div>
            </td>
            <td class="px-2 py-1 font-mono">{{ g.code }}</td>
            <td class="px-2 py-1">
              <span class="block max-w-80">{{ g.permissions.length ? g.permissions.map(permName).join(t('common.listSep')) : t('admin.groups.none') }}</span>
            </td>
            <td class="px-2 py-1 text-end">{{ g.members }}</td>
            <td class="px-2 py-1">{{ fmtTime(g.updatedAt) }}<span v-if="g.updatedBy" class="text-base-content/60">{{ t('common.sep') }}{{ g.updatedBy }}</span></td>
            <td class="px-2 py-1">
              <div v-if="!g.builtin" class="flex flex-wrap gap-1">
                <button type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" :data-testid="`group-edit-${g.code}`" @click="startEdit(g)">{{ t('admin.groups.edit') }}</button>
                <button v-if="confirmDelete !== g.id" type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="confirmDelete = g.id">{{ t('admin.groups.delete') }}</button>
                <button v-else type="button" class="rounded border border-error px-2 text-error" :disabled="busy" :data-testid="`group-delete-${g.code}`" @click="remove(g)">
                  {{ t('admin.groups.confirmDelete', { members: g.members }) }}
                </button>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
      <p v-if="loading" class="p-2 text-base-content/70">{{ t('common.loading') }}</p>
    </div>

    <button v-if="editing === undefined" type="button" class="btn-solid self-start rounded px-3 py-1" :disabled="busy" data-testid="group-new" @click="startNew">{{ t('admin.groups.add') }}</button>

    <!-- 新增或修改 -->
    <form v-else class="flex flex-col gap-2 rounded border border-base-content/15 p-3" data-testid="group-form" @submit.prevent="save">
      <h3 class="font-semibold">{{ editing === null ? t('admin.groups.add') : t('admin.groups.editing', { name: form.name }) }}</h3>
      <div class="flex flex-wrap items-end gap-2">
        <label class="flex flex-col text-sm">{{ t('admin.groups.codeHint') }}
          <input v-model="form.code" class="rounded border border-base-content/30 bg-base-100 px-2 py-1 font-mono" maxlength="30" required
                 :disabled="editing !== null" data-testid="group-code" />
        </label>
        <label class="flex flex-col text-sm">{{ t('admin.groups.name') }}
          <input v-model="form.name" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="50" required data-testid="group-name" />
        </label>
        <label class="flex flex-col text-sm">{{ t('admin.groups.nameEn') }}
          <input v-model="form.nameEn" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="80" />
        </label>
      </div>
      <label class="flex flex-col text-sm">{{ t('admin.groups.note') }}
        <input v-model="form.note" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="500" />
      </label>
      <fieldset class="text-sm">
        <legend>{{ t('admin.groups.permissions') }}</legend>
        <div class="grid grid-cols-2 gap-x-4 gap-y-1 py-1 sm:grid-cols-4">
          <label v-for="p in PERMISSIONS" :key="p" class="inline-flex items-center gap-1" :title="mine.includes(p) ? '' : t('admin.groups.notMine')">
            <input type="checkbox" :checked="form.permissions.includes(p)" :data-testid="`group-perm-${p}`"
                   @change="togglePerm(p, ($event.target as HTMLInputElement).checked)" />
            <span :class="mine.includes(p) ? '' : 'text-base-content/50'">{{ permName(p) }}</span>
          </label>
        </div>
      </fieldset>
      <div class="flex gap-2">
        <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="group-save">{{ t('edit.save') }}</button>
        <button type="button" class="rounded border border-base-content/30 px-3 py-1" :disabled="busy" @click="editing = undefined">{{ t('common.cancel') }}</button>
      </div>
    </form>
  </section>
</template>
