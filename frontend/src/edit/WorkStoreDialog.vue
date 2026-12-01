<script setup lang="ts">
// 存在這台瀏覽器的工作檔（決策紀錄第 43 條，方案 A）：
// 1. restore：重新讀入同一個檔時，問要不要接著上次的編輯（列出每個圖層上次改了什麼）。
// 2. manage：列出這台瀏覽器存著的工作檔、刪除。
import { onMounted, ref } from 'vue'
import { t } from '@/shared/i18n'
import { deleteWork, listWorks, type RestoreItem, type WorkSummary } from './workStore'

const props = defineProps<{ mode: 'restore' | 'manage'; items?: RestoreItem[]; fileName?: string }>()
const emit = defineEmits<{ close: []; continue: []; restart: []; manage: [] }>()

const fmt = (iso: string) => new Date(iso).toLocaleString('zh-TW', { timeZone: 'Asia/Taipei', hour12: false, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' })
const mb = (n: number) => (n / 1048576).toFixed(n >= 10485760 ? 0 : 1)

const list = ref<WorkSummary[] | null>(null)
const failed = ref(false)
async function load() {
  const r = await listWorks()
  failed.value = r === null
  list.value = r ?? []
}
onMounted(() => {
  if (props.mode === 'manage') void load()
})
const asking = ref<string | null>(null)
async function remove(key: string | null) {
  const keys = key ? [key] : (list.value ?? []).map((x) => x.key)
  for (const k of keys) await deleteWork(k)
  asking.value = null
  await load()
}
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="work-store-title"
         data-testid="work-store-dialog" @keydown.esc="mode === 'manage' && emit('close')">
      <div class="flex max-h-full w-full max-w-lg flex-col gap-3 overflow-hidden rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl">
        <template v-if="mode === 'restore'">
          <h2 id="work-store-title" class="text-base font-semibold">{{ t('edit.work.restoreTitle') }}</h2>
          <p class="text-base-content/80">{{ t('edit.work.restoreNoteShapes', { name: fileName }) }}</p>
          <ul class="flex flex-col gap-1.5" data-testid="work-restore-list">
            <li v-for="i in items" :key="i.tempId" class="rounded bg-base-content/5 px-2.5 py-1.5">
              <span class="font-medium">{{ i.title }}</span>
              <span class="block text-xs text-base-content/80">{{ t('edit.work.restoreItem', { at: fmt(i.savedAt), cells: i.cells.toLocaleString('en-US'), added: i.added, shapes: i.shapes.toLocaleString('en-US') }) }}</span>
            </li>
          </ul>
          <p class="text-xs text-base-content/70">{{ t('edit.work.restoreHelpShapes') }}</p>
          <div class="flex flex-wrap justify-end gap-2">
            <button type="button" class="btn btn-sm" data-testid="work-restart" @click="emit('restart')">{{ t('edit.work.restart') }}</button>
            <button type="button" class="btn btn-primary btn-sm" data-testid="work-continue" @click="emit('continue')">{{ t('edit.work.continue') }}</button>
          </div>
          <p class="border-t border-base-content/10 pt-2 text-xs text-base-content/70">
            <button type="button" class="underline" data-testid="work-open-manage" @click="emit('manage')">{{ t('edit.work.manageLink') }}</button>
          </p>
        </template>

        <template v-else>
          <div class="flex items-center">
            <h2 id="work-store-title" class="text-base font-semibold">{{ t('edit.work.manageTitle') }}</h2>
            <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :aria-label="t('common.close')" data-testid="work-close" @click="emit('close')">✕</button>
          </div>
          <p class="text-xs text-base-content/80">{{ t('edit.work.manageNote') }}</p>
          <p v-if="failed" class="text-error" role="alert">{{ t('edit.work.cannotRead') }}</p>
          <p v-else-if="list && !list.length" class="text-base-content/70" data-testid="work-empty">{{ t('edit.work.empty') }}</p>
          <ul v-else-if="list" class="flex min-h-0 flex-col gap-1 overflow-y-auto" data-testid="work-list">
            <li v-for="w in list" :key="w.key" class="flex items-center gap-2 rounded bg-base-content/5 px-2.5 py-1.5">
              <span class="min-w-0 flex-1">
                <span class="block truncate font-medium">{{ w.title }}</span>
                <span class="block text-xs text-base-content/80">{{ t('edit.work.manageItem', { at: fmt(w.savedAt), cells: w.cells.toLocaleString('en-US'), mb: mb(w.bytes) }) }}</span>
              </span>
              <template v-if="asking === w.key">
                <button type="button" class="rounded bg-error px-2 py-0.5 text-xs text-error-content" data-testid="work-delete-confirm" @click="remove(w.key)">{{ t('edit.attr.delete') }}</button>
                <button type="button" class="rounded px-1 text-xs hover:bg-base-content/10" @click="asking = null">{{ t('common.cancel') }}</button>
              </template>
              <button v-else type="button" class="rounded px-2 py-0.5 text-xs text-error hover:bg-error/10" :data-testid="`work-delete-${w.title}`" @click="asking = w.key">{{ t('edit.attr.delete') }}</button>
            </li>
          </ul>
          <div class="flex items-center gap-2">
            <span class="text-xs text-base-content/70">{{ t('edit.work.total', { n: list?.length ?? 0, mb: mb((list ?? []).reduce((a, w) => a + w.bytes, 0)) }) }}</span>
            <span class="flex-1"></span>
            <template v-if="asking === '*'">
              <span class="text-xs">{{ t('edit.work.deleteAllAsk') }}</span>
              <button type="button" class="btn btn-error btn-sm" data-testid="work-delete-all-confirm" @click="remove(null)">{{ t('edit.work.deleteAll') }}</button>
              <button type="button" class="btn btn-sm" @click="asking = null">{{ t('common.cancel') }}</button>
            </template>
            <button v-else-if="list?.length" type="button" class="btn btn-sm" data-testid="work-delete-all" @click="asking = '*'">{{ t('edit.work.deleteAll') }}</button>
          </div>
        </template>
      </div>
    </div>
  </Teleport>
</template>
