<script setup lang="ts">
// 選帳號的群組（0115；使用者 2026-11-25：群組多了放不下，清單只顯示所屬群組的標籤，按［群組…］在這裡勾選）。
// 下方列出勾選的群組直接給的權限（隱含的檢視權限由資料庫展開，存檔後帳號清單顯示有效權限；規則不在前端另寫）。
import { t } from '@/shared/i18n'
import { computed, onMounted, ref } from 'vue'
import { PERMISSIONS, groupName, permName } from '@/shared/auth'
import type { GroupRow } from './api'

const props = withDefaults(defineProps<{ title: string; groups: readonly GroupRow[]; selected: readonly number[]; busy?: boolean; okLabel: string }>(), { busy: false })
const emit = defineEmits<{ ok: [ids: number[]]; close: [] }>()

const sel = ref<number[]>([...props.selected])
const q = ref('')
const search = ref<HTMLInputElement>()

const shown = computed(() => {
  const k = q.value.trim().toLowerCase()
  if (!k) return props.groups
  return props.groups.filter((g) => [g.name, g.nameEn ?? '', g.code].some((s) => s.toLowerCase().includes(k)))
})
const perms = computed(() => {
  const set = new Set(props.groups.filter((g) => sel.value.includes(g.id)).flatMap((g) => g.permissions))
  return PERMISSIONS.filter((p) => set.has(p))
})
function toggle(id: number, on: boolean) {
  if (on && !sel.value.includes(id)) sel.value.push(id)
  if (!on) sel.value = sel.value.filter((x) => x !== id)
}
// 照群組清單的順序送（點的順序不影響）
const ok = () => emit('ok', props.groups.filter((g) => sel.value.includes(g.id)).map((g) => g.id))

onMounted(() => search.value?.focus())
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="group-pick-title"
         data-testid="group-pick-dialog" @keydown.esc="emit('close')">
      <form class="flex max-h-[85dvh] w-full max-w-md flex-col gap-3 rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl" @submit.prevent="ok">
        <div class="flex items-center gap-2">
          <h2 id="group-pick-title" class="text-base font-semibold">{{ title }}</h2>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :aria-label="t('common.close')" @click="emit('close')">✕</button>
        </div>
        <input ref="search" v-model="q" type="search" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" :placeholder="t('admin.users.searchGroups')"
               data-testid="group-pick-search" />
        <div class="min-h-0 flex-1 overflow-auto rounded border border-base-content/15 p-2">
          <label v-for="g in shown" :key="g.id" class="flex items-start gap-2 rounded px-1 py-0.5 hover:bg-base-content/5">
            <input type="checkbox" class="mt-1" :checked="sel.includes(g.id)" :data-testid="`group-pick-${g.code}`"
                   @change="toggle(g.id, ($event.target as HTMLInputElement).checked)" />
            <span>
              {{ groupName(g) }}<span v-if="g.builtin" class="ms-1 text-xs text-base-content/60">{{ t('admin.groups.builtin') }}</span>
              <span class="block text-xs text-base-content/60">{{ g.permissions.length ? g.permissions.map(permName).join(t('common.listSep')) : t('admin.groups.none') }}</span>
            </span>
          </label>
          <p v-if="!shown.length" class="px-1 text-base-content/60">{{ t('admin.users.noGroupMatches') }}</p>
        </div>
        <p class="text-xs text-base-content/80" data-testid="group-pick-perms">
          {{ sel.length ? t('admin.users.selectedGroupsGive', { n: sel.length, list: perms.length ? perms.map(permName).join(t('common.listSep')) : t('admin.groups.none') })
                        : t('admin.users.noGroupSelected') }}
        </p>
        <div class="flex justify-end gap-2">
          <button type="button" class="rounded border border-base-content/30 px-3 py-1" :disabled="busy" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="group-pick-ok">{{ okLabel }}</button>
        </div>
      </form>
    </div>
  </Teleport>
</template>
