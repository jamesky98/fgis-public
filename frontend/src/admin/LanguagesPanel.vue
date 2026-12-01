<script setup lang="ts">
// 介面的語言檔（0108；決策紀錄第 40 條「修改」，使用者 2026-11-23）：表格列出每種語言的地區縮寫、英文語言名稱、當地文字的語言名稱、
// 已對應名詞數、檢核狀況、操作（刪除、上傳、下載）；可以新增語言。
// 協作者用 YAML：下載 → 編輯 → 上傳。YAML 在這一頁解析與產生（i18nCatalog.ts），和後端收送 JSON；檢核由後端依索引目錄算，
// 檢核沒過照樣存（使用者選），格式錯、一個索引都對不上才擋。繁體中文、英文不能刪（缺譯文的退路、英文對照的來源）。
// 刪除先在表格裡確認（不用 window.confirm）。
import { computed, reactive, ref } from 'vue'
import { Download, History, Trash2, Upload } from '@lucide/vue'
import type { AdminApi, ChangeCounts, CheckReport, LanguageRow } from './api'
import LanguageChanges from './LanguageChanges.vue'
import { localeYaml, LocaleFormatError, parseLocaleYaml } from '@/shared/i18nCatalog'
import { languageLabel, locale, t } from '@/shared/i18n'

const props = defineProps<{ api: AdminApi }>()

const rows = ref<LanguageRow[]>([])
const catalog = ref<{ rev: string; total: number } | null>(null)
const loaded = ref(false)
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
/** 正在問「確定刪除？」的語言 */
const asking = ref<string | null>(null)
/** 展開檢核明細的語言 */
const openReport = ref<string | null>(null)
/** 看變更紀錄的語言（0110） */
const historyFor = ref<string | null>(null)
const historyRow = computed(() => rows.value.find((r) => r.code === historyFor.value) ?? null)
const form = reactive({ code: '', nameEn: '', nameNative: '' })
const fileInput = ref<HTMLInputElement>()
let uploadFor: LanguageRow | null = null

async function load() {
  try {
    const r = await props.api.languages()
    rows.value = r.languages
    catalog.value = r.catalog
  } catch (e) {
    notice.value = { text: t('admin.lang.loadFailed', { message: (e as Error).message }), error: true }
  } finally {
    loaded.value = true
  }
}
void load()

async function run(fn: () => Promise<string>) {
  busy.value = true
  notice.value = null
  try {
    notice.value = { text: await fn(), error: false }
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
    asking.value = null
  }
}

/** 檢核的摘要：通過，或各種問題幾個 */
function problems(r: CheckReport): string[] {
  const out: string[] = []
  if (r.missing.length) out.push(t('admin.lang.missing', { n: r.missing.length }))
  if (r.extra.length) out.push(t('admin.lang.extra', { n: r.extra.length }))
  if (r.params.length) out.push(t('admin.lang.params', { n: r.params.length }))
  if (r.staleEn.length) out.push(t('admin.lang.staleEn', { n: r.staleEn.length }))
  return out
}
const SHOW = 50
const details = (r: CheckReport) => [
  { title: t('admin.lang.missingTitle'), keys: r.missing },
  { title: t('admin.lang.extraTitle'), keys: r.extra },
  { title: t('admin.lang.paramsTitle'), keys: r.params },
  { title: t('admin.lang.staleEnTitle'), keys: r.staleEn },
].filter((d) => d.keys.length)
const when = (iso: string | null) => (iso ? new Date(iso).toLocaleString(locale(), { timeZone: 'Asia/Taipei', hour12: false }) : '')

const canAdd = computed(() => form.code.trim() && form.nameEn.trim() && form.nameNative.trim())
function add() {
  const l = { code: form.code.trim(), nameEn: form.nameEn.trim(), nameNative: form.nameNative.trim() }
  void run(async () => {
    await props.api.addLanguage(l)
    Object.assign(form, { code: '', nameEn: '', nameNative: '' })
    return t('admin.lang.added', { name: languageLabel(l) })
  })
}

function remove(r: LanguageRow) {
  void run(async () => {
    await props.api.deleteLanguage(r.code)
    return t('admin.lang.deleted', { name: languageLabel(r) })
  })
}

function pickFile(r: LanguageRow) {
  uploadFor = r
  if (fileInput.value) {
    fileInput.value.value = ''
    fileInput.value.click()
  }
}
/** 語言檔格式錯誤的說明（i18nCatalog 的 code 與 params 換成目前的語言） */
function formatErrorText(e: LocaleFormatError): string {
  switch (e.code) {
    case 'yaml': return t('admin.lang.fmtYaml', e.params)
    case 'notMap': return t('admin.lang.fmtNotMap')
    case 'badKey': return t('admin.lang.fmtBadKey', e.params)
    case 'notEntry': return t('admin.lang.fmtNotEntry', e.params)
    case 'extraFields': return t('admin.lang.fmtExtraFields', e.params)
    case 'textNotString': return t('admin.lang.fmtTextNotString', e.params)
    case 'enNotString': return t('admin.lang.fmtEnNotString', e.params)
  }
}

async function onFile(e: Event) {
  const file = (e.target as HTMLInputElement).files?.[0]
  const r = uploadFor
  if (!file || !r) return
  let messages
  try {
    messages = parseLocaleYaml(await file.text())
  } catch (err) {
    notice.value = { text: t('admin.lang.badFile', { file: file.name, message: err instanceof LocaleFormatError ? formatErrorText(err) : String(err) }), error: true }
    return
  }
  void run(async () => {
    const res = await props.api.uploadLanguage(r.code, file.name, messages, r.version)
    openReport.value = res.report && problems(res.report).length ? r.code : null
    const counts = res.counts ? t('common.semi') + countsText(res.counts) : ''
    if (!res.report) return t('admin.lang.uploadedNoCheck', { name: languageLabel(r) }) + counts
    const p = problems(res.report)
    return (p.length ? t('admin.lang.uploadedProblems', { name: languageLabel(r), problems: p.join(t('common.listSep')) })
      : t('admin.lang.uploadedOk', { name: languageLabel(r) })) + counts
  })
}

/** 這次上傳新增、修改、刪除了幾個名詞（0110） */
function countsText(c: ChangeCounts): string {
  return c.added + c.changed + c.removed ? t('admin.lang.counts', { added: c.added, changed: c.changed, removed: c.removed }) : t('admin.lang.countsNone')
}

async function download(r: LanguageRow) {
  try {
    const f = await props.api.downloadLanguage(r.code)
    const notes = {
      title: t('admin.lang.yamlTitle', { nameNative: f.nameNative, nameEn: f.nameEn, code: f.code }),
      entries: t('admin.lang.yamlEntries'),
      params: t('admin.lang.yamlParams'),
      rev: t('admin.lang.yamlRev', { rev: f.catalogRev ?? t('admin.lang.yamlRevUnknown') }),
      extra: t('admin.lang.yamlExtra'),
    }
    const blob = new Blob([localeYaml(f.entries, notes)], { type: 'application/yaml' })
    const a = document.createElement('a')
    a.href = URL.createObjectURL(blob)
    a.download = `${r.code}.yaml`
    a.click()
    setTimeout(() => URL.revokeObjectURL(a.href), 1000)
  } catch (e) {
    notice.value = { text: t('admin.lang.downloadFailed', { message: (e as Error).message }), error: true }
  }
}
</script>

<template>
  <div class="flex max-w-5xl flex-col gap-3 text-sm" data-testid="languages-panel">
    <div>
      <h2 class="text-base font-semibold">{{ t('admin.lang.title') }}</h2>
      <p class="text-base-content/70">{{ t('admin.lang.intro') }}</p>
      <p class="text-xs text-base-content/70" data-testid="lang-catalog">
        {{ catalog ? t('admin.lang.catalog', { rev: catalog.rev, n: catalog.total }) : t('admin.lang.noCatalog') }}
      </p>
    </div>

    <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" :role="notice.error ? 'alert' : 'status'" data-testid="lang-notice">{{ notice.text }}</p>
    <p v-if="!loaded" class="text-base-content/70">{{ t('common.loading') }}</p>

    <!-- 表格樣式同對位側欄的控制點表：外框、淡灰表頭固定在上方、小字 -->
    <div v-if="rows.length" class="overflow-auto rounded border border-base-content/15">
      <table class="w-full min-w-max border-collapse text-xs" data-testid="lang-table">
        <thead>
          <tr class="sticky top-0 z-[1] bg-base-200 text-base-content/80">
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.code') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.nameEn') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.nameNative') }}</th>
            <th class="px-2 py-1 text-right font-normal">{{ t('admin.lang.translated') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.check') }}</th>
            <th class="px-2 py-1 text-left font-normal">{{ t('admin.lang.actions') }}</th>
          </tr>
        </thead>
        <tbody>
          <template v-for="r in rows" :key="r.code">
            <tr class="border-t border-base-content/10 align-top" :data-testid="`lang-row-${r.code}`">
              <td class="px-2 py-1 font-mono">{{ r.code }}</td>
              <td class="px-2 py-1">{{ r.nameEn }}</td>
              <td class="px-2 py-1" :lang="r.code">{{ r.nameNative }}</td>
              <td class="px-2 py-1 text-right tabular-nums" :data-testid="`lang-count-${r.code}`">
                <template v-if="r.report">{{ t('common.fraction', { a: r.report.translated.toLocaleString(locale()), b: r.report.total.toLocaleString(locale()) }) }}</template>
                <template v-else>{{ r.keys.toLocaleString(locale()) }}</template>
              </td>
              <td class="px-2 py-1" :data-testid="`lang-check-${r.code}`">
                <span v-if="!r.report" class="text-base-content/70">{{ t('admin.lang.cannotCheck') }}</span>
                <span v-else-if="!problems(r.report).length" class="font-semibold text-success">{{ t('admin.lang.ok') }}</span>
                <button v-else type="button" class="text-left underline decoration-dotted"
                        :aria-expanded="openReport === r.code" :data-testid="`lang-problems-${r.code}`"
                        @click="openReport = openReport === r.code ? null : r.code">{{ problems(r.report).join(t('common.listSep')) }}</button>
                <div class="text-base-content/60">
                  {{ r.fileName ?? t('admin.lang.noFile') }}<template v-if="r.uploadedAt">{{ t('common.sep') }}{{ when(r.uploadedAt) }}</template><template v-if="r.uploadedBy">{{ t('common.sep') }}{{ r.uploadedBy }}</template>
                </div>
              </td>
              <td class="px-2 py-1 whitespace-nowrap">
                <button type="button" class="ib ib-sm" :disabled="busy" :title="t('admin.lang.upload', { name: r.nameNative })" :aria-label="t('admin.lang.upload', { name: r.nameNative })"
                        :data-testid="`lang-upload-${r.code}`" @click="pickFile(r)"><Upload :size="14" aria-hidden="true" /></button>
                <button type="button" class="ib ib-sm" :disabled="busy" :title="t('admin.lang.download', { name: r.nameNative })" :aria-label="t('admin.lang.download', { name: r.nameNative })"
                        :data-testid="`lang-download-${r.code}`" @click="download(r)"><Download :size="14" aria-hidden="true" /></button>
                <button type="button" class="ib ib-sm" :class="historyFor === r.code ? 'bg-base-content/15' : ''" :aria-pressed="historyFor === r.code"
                        :title="t('admin.lang.history', { name: r.nameNative })" :aria-label="t('admin.lang.history', { name: r.nameNative })"
                        :data-testid="`lang-history-${r.code}`" @click="historyFor = historyFor === r.code ? null : r.code"><History :size="14" aria-hidden="true" /></button>
                <button type="button" class="ib ib-sm text-base-content/70" :disabled="busy || r.base"
                        :title="r.base ? t('admin.lang.cannotDelete') : t('admin.lang.delete', { name: r.nameNative })"
                        :aria-label="t('admin.lang.delete', { name: r.nameNative })" :data-testid="`lang-delete-${r.code}`"
                        @click="asking = r.code"><Trash2 :size="14" aria-hidden="true" /></button>
              </td>
            </tr>
            <tr v-if="asking === r.code" class="bg-error/5">
              <td colspan="6" class="px-2 py-2" role="alertdialog" :data-testid="`lang-ask-${r.code}`">
                <span class="font-semibold">{{ t('admin.lang.askDelete', { name: languageLabel(r) }) }}</span>
                <span class="ms-1 text-base-content/70">{{ t('admin.lang.askDeleteHint') }}</span>
                <span class="ms-2 inline-flex gap-2">
                  <button type="button" class="rounded border border-base-content/30 px-3 py-0.5" :disabled="busy" @click="asking = null">{{ t('common.cancel') }}</button>
                  <button type="button" class="rounded border border-error px-3 py-0.5 font-semibold text-error hover:bg-error/10" :disabled="busy"
                          :data-testid="`lang-ask-ok-${r.code}`" @click="remove(r)">{{ t('admin.lang.deleteOk') }}</button>
                </span>
              </td>
            </tr>
            <tr v-if="openReport === r.code && r.report">
              <td colspan="6" class="px-2 py-2" :data-testid="`lang-details-${r.code}`">
                <div v-for="d in details(r.report)" :key="d.title" class="mb-1">
                  <div class="font-semibold">{{ d.title }}{{ t('common.paren', { text: d.keys.length }) }}</div>
                  <div class="font-mono break-all text-base-content/80">{{ d.keys.slice(0, SHOW).join(t('common.listSep')) }}<template v-if="d.keys.length > SHOW">{{ t('admin.lang.more', { n: d.keys.length - SHOW }) }}</template></div>
                </div>
              </td>
            </tr>
          </template>
        </tbody>
      </table>
    </div>
    <input ref="fileInput" type="file" accept=".yaml,.yml,text/yaml,application/yaml" class="hidden" data-testid="lang-file" @change="onFile" />

    <LanguageChanges v-if="historyRow" :api="api" :lang="historyRow" @close="historyFor = null" />

    <!-- 新增語言：先填代碼與兩個名稱，再上傳語言檔 -->
    <form class="flex flex-wrap items-end gap-2 rounded border border-base-content/15 p-2" data-testid="lang-add" @submit.prevent="canAdd && add()">
      <span class="w-full font-semibold">{{ t('admin.lang.addTitle') }}</span>
      <label class="flex flex-col gap-0.5">
        <span class="text-xs text-base-content/70">{{ t('admin.lang.code') }}</span>
        <input v-model="form.code" class="w-28 rounded border border-base-content/30 bg-base-100 px-1 py-0.5 font-mono" maxlength="20" placeholder="ja" data-testid="lang-add-code" />
      </label>
      <label class="flex flex-col gap-0.5">
        <span class="text-xs text-base-content/70">{{ t('admin.lang.nameEn') }}</span>
        <input v-model="form.nameEn" class="w-44 rounded border border-base-content/30 bg-base-100 px-1 py-0.5" maxlength="60" placeholder="Japanese" data-testid="lang-add-name-en" />
      </label>
      <label class="flex flex-col gap-0.5">
        <span class="text-xs text-base-content/70">{{ t('admin.lang.nameNative') }}</span>
        <input v-model="form.nameNative" class="w-44 rounded border border-base-content/30 bg-base-100 px-1 py-0.5" maxlength="60" placeholder="日本語" data-testid="lang-add-name-native" />
      </label>
      <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy || !canAdd" data-testid="lang-add-ok">{{ t('admin.lang.add') }}</button>
      <span class="w-full text-xs text-base-content/70">{{ t('admin.lang.addHint') }}</span>
    </form>
  </div>
</template>
