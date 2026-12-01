<script setup lang="ts">
// 語言檔的名詞變更紀錄（0110；決策紀錄第 40 條「修改」第三次，使用者 2026-11-23）：
// 每次上傳逐一比對譯文，新增、修改、刪除的名詞各一筆（誰、何時、哪個檔）。可依索引或文字、修改者篩選，新的在前，一頁 50 筆。
import { ref, watch } from 'vue'
import type { AdminApi, LanguageRow, MessageChange } from './api'
import { languageLabel, locale, t } from '@/shared/i18n'

const props = defineProps<{ api: AdminApi; lang: LanguageRow }>()
const emit = defineEmits<{ close: [] }>()

const PER = 50
const q = ref('')
const by = ref('')
const page = ref(1)
const items = ref<MessageChange[]>([])
const total = ref(0)
const actors = ref<string[]>([])
const loading = ref(false)
const error = ref('')
let seq = 0

const OP: Record<MessageChange['op'], string> = { I: t('admin.lang.op.I'), U: t('admin.lang.op.U'), D: t('admin.lang.op.D') }
const OP_CLASS: Record<MessageChange['op'], string> = { I: 'text-success', U: 'text-info', D: 'text-error' }
const when = (iso: string) => new Date(iso).toLocaleString(locale(), { timeZone: 'Asia/Taipei', hour12: false })
const pages = () => Math.max(1, Math.ceil(total.value / PER))

async function load() {
  const my = ++seq
  loading.value = true
  error.value = ''
  try {
    const r = await props.api.languageChanges(props.lang.code, { q: q.value.trim(), by: by.value, page: page.value })
    if (my !== seq) return
    items.value = r.items
    total.value = r.total
    actors.value = r.actors
  } catch (e) {
    if (my === seq) error.value = (e as Error).message
  } finally {
    if (my === seq) loading.value = false
  }
}
function search() {
  page.value = 1
  void load()
}
function go(p: number) {
  page.value = p
  void load()
}
watch(() => props.lang.code, () => {
  q.value = ''
  by.value = ''
  search()
}, { immediate: true })
/** 上傳之後（版本變了）重查第一頁 */
watch(() => props.lang.version, search)
</script>

<template>
  <section class="flex flex-col gap-2 rounded border border-base-content/15 p-2" :data-testid="`lang-changes-${lang.code}`">
    <div class="flex flex-wrap items-baseline gap-2">
      <h3 class="font-semibold">{{ t('admin.lang.historyTitle', { name: languageLabel(lang) }) }}</h3>
      <button type="button" class="ms-auto rounded border border-base-content/30 px-2" data-testid="lang-changes-close" @click="emit('close')">{{ t('common.close') }}</button>
      <p class="w-full text-xs text-base-content/70">{{ t('admin.lang.historyIntro') }}</p>
    </div>
    <form class="flex flex-wrap items-end gap-2" @submit.prevent="search">
      <label class="flex flex-col gap-0.5">
        <span class="text-xs text-base-content/70">{{ t('admin.lang.historySearch') }}</span>
        <input v-model="q" type="search" class="w-56 rounded border border-base-content/30 bg-base-100 px-1 py-0.5" maxlength="100" data-testid="lang-changes-q" />
      </label>
      <label class="flex flex-col gap-0.5">
        <span class="text-xs text-base-content/70">{{ t('admin.lang.historyBy') }}</span>
        <select v-model="by" class="rounded border border-base-content/30 bg-base-100 px-1 py-0.5" data-testid="lang-changes-by" @change="search">
          <option value="">{{ t('admin.lang.historyAnyone') }}</option>
          <option v-for="a in actors" :key="a" :value="a">{{ a }}</option>
        </select>
      </label>
      <button type="submit" class="btn-solid rounded px-3 py-0.5" :disabled="loading" data-testid="lang-changes-search">{{ t('admin.lang.historyFind') }}</button>
      <span class="text-xs text-base-content/70" data-testid="lang-changes-total">{{ t('admin.lang.historyTotal', { n: total.toLocaleString(locale()) }) }}</span>
    </form>
    <p v-if="error" class="text-error" role="alert">{{ error }}</p>
    <p v-else-if="!loading && !items.length" class="text-base-content/70" data-testid="lang-changes-empty">{{ t('admin.lang.historyEmpty') }}</p>
    <div v-if="items.length" class="max-h-[60vh] overflow-auto rounded border border-base-content/15">
      <table class="w-full min-w-max border-collapse text-xs" data-testid="lang-changes-table">
        <thead>
          <tr class="sticky top-0 z-[1] bg-base-200 text-base-content/80">
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.historyWhen') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.historyBy') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.historyFile') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.historyOp') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.historyKey') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.historyOld') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.historyNew') }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="c in items" :key="c.id" class="border-t border-base-content/10 align-top" :data-testid="`lang-change-${c.id}`">
            <td class="px-2 py-1 whitespace-nowrap tabular-nums">{{ when(c.changedAt) }}</td>
            <td class="px-2 py-1">{{ c.changedBy ?? '—' }}</td>
            <td class="px-2 py-1">{{ t('admin.lang.historyFileVersion', { file: c.fileName ?? '—', version: c.version }) }}</td>
            <td class="px-2 py-1 font-semibold" :class="OP_CLASS[c.op]">{{ OP[c.op] }}</td>
            <td class="px-2 py-1 font-mono">{{ c.key }}</td>
            <td class="max-w-80 px-2 py-1 break-words whitespace-pre-wrap" :lang="lang.code">{{ c.oldText ?? '—' }}</td>
            <td class="max-w-80 px-2 py-1 break-words whitespace-pre-wrap" :lang="lang.code">{{ c.newText ?? '—' }}</td>
          </tr>
        </tbody>
      </table>
    </div>
    <div v-if="total > PER" class="flex items-center gap-2">
      <button type="button" class="rounded border border-base-content/30 px-2" :disabled="loading || page <= 1" @click="go(page - 1)">{{ t('admin.lang.prev') }}</button>
      <span>{{ t('common.fraction', { a: page, b: pages() }) }}</span>
      <button type="button" class="rounded border border-base-content/30 px-2" :disabled="loading || page >= pages()" @click="go(page + 1)">{{ t('admin.lang.next') }}</button>
    </div>
  </section>
</template>
