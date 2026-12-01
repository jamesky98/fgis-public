<script setup lang="ts">
// 我的定位檔（0105；使用者 2026-11-21「先做 B，刪除和列出自己存過的定位檔」）：列出自己存過的（新的在前），可以刪除。
// 系統只存方法、控制點、檔案資訊（影像本身不上傳，決策紀錄第 35 條），所以清單只認檔名與 SHA-256；這次讀進來的影像標「已載入」。
// 刪除先在對話窗裡確認（不用 window.confirm）；刪掉的整份留在異動紀錄。已經放在主地圖上的影像這次照舊在原位，下次載入同一個檔就是尚未定位。
// 3c3：向量檔的定位檔也列在這裡（種類欄；「大小」欄寫圖層數與筆數，取代像素寬高）
import { t } from '@/shared/i18n'
import { onMounted, ref } from 'vue'
import type { GeorefKind, GeorefSummary } from '@/shared/edit/api'
import { methodName as alignMethodName, type AlignMethod } from './georefTable'
import { displayTime } from './georefFile'

const props = defineProps<{
  /** 影像與向量檔的都要（新的在前） */
  load: () => Promise<GeorefSummary[]>
  /** 沒給＝不能刪（0122：沒有 temp_edit），刪除鈕不出現 */
  remove?: (sha256: string, kind: GeorefKind) => Promise<boolean>
  /** 這次讀進來的影像、向量檔的 SHA-256（標「已載入」；鍵是「種類:SHA-256」） */
  loadedShas: string[]
  /** 每人保留的份數（系統參數 edit.georef_keep，0106）；拿不到是 null */
  keep?: number | null
}>()
const emit = defineEmits<{ close: []; deleted: [sha256: string] }>()

const records = ref<GeorefSummary[] | null>(null)
const error = ref('')
const message = ref('')
/** 正在問「確定刪除？」的那一份 */
const asking = ref<GeorefSummary | null>(null)
const busy = ref(false)

const KNOWN = new Set(['tps', 'affine', 'helmert', 'projective', 'file', 'pwaffine'])
const methodName = (m: string) => (KNOWN.has(m) ? alignMethodName(m as AlignMethod) : m)
const sizeText = (n: number) => (n >= 1024 * 1024 ? `${(n / 1024 / 1024).toFixed(1)} MB` : `${Math.max(1, Math.round(n / 1024))} KB`)
const loaded = (r: Pick<GeorefSummary, 'kind' | 'sha256'>) => props.loadedShas.includes(`${r.kind}:${r.sha256}`)
/** 影像寫像素寬高；向量檔寫圖層數與筆數 */
const extentText = (r: GeorefSummary) => (r.kind === 'vector'
  ? t('edit.georefFiles.layersFeatures', { n: r.vector?.layers.length ?? 0, US: (r.vector?.layers.reduce((n, l) => n + l.count, 0) ?? 0).toLocaleString('en-US') })
  : `${r.width}×${r.height}`)

async function refresh() {
  error.value = ''
  try {
    records.value = await props.load()
  } catch (e) {
    error.value = t('edit.georefFiles.couldNotLoadListGeoreference', { e: e instanceof Error ? e.message : String(e) })
  }
}
onMounted(refresh)

async function confirmDelete() {
  const r = asking.value
  if (!r || !props.remove) return
  busy.value = true
  error.value = ''
  try {
    const ok = await props.remove(r.sha256, r.kind)
    message.value = ok ? t('edit.georefFiles.deletedGeoreferenceFile', { fileName: r.fileName }) : t('edit.georefFiles.georeferenceFileNoLongerExists', { fileName: r.fileName })
    if (ok) emit('deleted', r.sha256)
    asking.value = null
    await refresh()
  } catch (e) {
    // 後端找不到（別的分頁已經刪了）回 404：清單重讀，訊息留著
    asking.value = null
    await refresh()
    error.value = t('edit.georefFiles.deleteFailed', { e: e instanceof Error ? e.message : String(e) })
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="georef-files-title"
         data-testid="georef-files-dialog" @keydown.esc="!busy && (asking ? (asking = null) : emit('close'))">
      <div class="flex max-h-full w-full max-w-2xl flex-col gap-3 overflow-hidden rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl">
        <div class="flex items-center">
          <h2 id="georef-files-title" class="text-base font-semibold">{{ t('edit.georefFiles.myGeoreferenceFiles') }}</h2>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :disabled="busy" :aria-label="t('common.close')"
                  data-testid="georef-files-close" @click="emit('close')">✕</button>
        </div>
        <p class="text-xs text-base-content/70">{{ t('edit.georefFiles.georeferenceFilesYouSavedSystem') }}
          <span data-testid="georef-files-keep">{{ t('edit.georefFiles.eachPersonKeepsImagesVector', { keep: props.keep ? t('edit.georefFiles.newest', { keep: props.keep }) : t('edit.georefFiles.limitedNumber') }) }}</span></p>

        <p v-if="error" class="text-error" role="alert" data-testid="georef-files-error">{{ error }}</p>
        <p v-if="message" class="text-success" role="status" data-testid="georef-files-message">{{ message }}</p>
        <p v-if="records === null && !error" class="text-base-content/70">{{ t('edit.class.loading') }}</p>
        <p v-else-if="records && records.length === 0" class="text-base-content/70" data-testid="georef-files-empty">{{ t('edit.georefFiles.noGeoreferenceFilesSavedYet') }}</p>

        <!-- 表格樣式同對位側欄的控制點表（使用者 2026-11-23）：外框、淡灰表頭固定在上方、小字；份數多時只有表格區捲動
             （min-h-0：在直欄 flex 裡才縮得下；對話窗本身 max-h-full，上下的說明與刪除確認不跟著捲） -->
        <div v-if="records && records.length" class="min-h-0 flex-1 overflow-auto rounded border border-base-content/15" data-testid="georef-files-scroll">
          <table class="w-full min-w-max border-collapse text-xs tabular-nums" data-testid="georef-files-table">
            <thead>
              <tr class="sticky top-0 z-[1] bg-base-200 text-base-content/80">
                <!-- 序號（使用者 2026-11-23）：照清單順序（新的在上面）1、2、3…，不是存檔的編號 -->
                <th class="w-8 px-1 py-1 text-right font-normal">#</th>
                <th class="px-1 py-1 text-left font-normal">{{ t('edit.georefExport.fileName') }}</th>
                <th class="px-1 py-1 text-left font-normal">{{ t('edit.georefFiles.type') }}</th>
                <th class="px-1 py-1 text-left font-normal">{{ t('edit.georefFiles.pixelsLayers') }}</th>
                <th class="px-1 py-1 text-left font-normal">{{ t('edit.georefFiles.method') }}</th>
                <th class="px-1 py-1 text-right font-normal">{{ t('edit.georefFiles.controlPoints') }}</th>
                <th class="px-1 py-1 text-left font-normal">{{ t('edit.georefFiles.saved') }}</th>
                <th class="w-8 px-0.5 py-1 font-normal"><span class="sr-only">{{ t('admin.lang.deleteOk') }}</span></th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="(r, i) in records" :key="`${r.kind}:${r.sha256}`" class="border-t border-base-content/10 align-top" :data-testid="`georef-file-${r.sha256}`">
                <td class="px-1 py-1 text-right text-base-content/80" data-testid="georef-file-no">{{ i + 1 }}</td>
                <td class="px-1 py-1">
                  <div class="max-w-56 break-all">{{ r.fileName }}</div>
                  <div class="text-base-content/60">{{ sizeText(r.fileSize) }}<span v-if="loaded(r)" class="ms-1 rounded bg-primary/15 px-1 text-[11px] text-base-content" data-testid="georef-file-loaded">{{ t('edit.georefFiles.loaded') }}</span></div>
                </td>
                <td class="px-1 py-1 whitespace-nowrap" :data-testid="`georef-file-kind-${r.sha256}`">{{ r.kind === 'vector' ? t('edit.georefFiles.vectorFile') : t('edit.georefFiles.image') }}</td>
                <td class="px-1 py-1 whitespace-nowrap">{{ extentText(r) }}</td>
                <td class="px-1 py-1 whitespace-nowrap">{{ methodName(r.method) }}</td>
                <td class="px-1 py-1 text-right whitespace-nowrap">{{ t('edit.georefFiles.points', { pointCount: r.pointCount }) }}<span v-if="r.enabledCount !== r.pointCount" class="text-base-content/60">{{ t('edit.georefFiles.enabled', { enabledCount: r.enabledCount }) }}</span></td>
                <td class="px-1 py-1 whitespace-nowrap">{{ displayTime(new Date(r.updatedAt)) }}</td>
                <td class="px-0.5 py-1 text-center">
                  <!-- 刪除同控制點表：垃圾桶圖示，名稱在提示文字 -->
                  <button v-if="remove" type="button" class="ib ib-sm text-base-content/70" :disabled="busy" :title="t('edit.georefFiles.deleteGeoreferenceFile', { fileName: r.fileName })" :aria-label="t('edit.georefFiles.deleteGeoreferenceFile', { fileName: r.fileName })"
                          :data-testid="`georef-file-delete-${r.sha256}`" @click="(asking = r), (message = '')">
                    <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 7h16M10 11v6M14 11v6M6 7l1 13h10l1-13M9 7V4h6v3" /></svg>
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <!-- 確認刪除（在對話窗裡，不用 window.confirm） -->
        <div v-if="asking" class="flex flex-col gap-2 rounded border border-error/50 p-3" role="alertdialog" aria-labelledby="georef-files-ask-title" data-testid="georef-files-ask">
          <p id="georef-files-ask-title" class="font-semibold">{{ t('edit.georefFiles.deleteGeoreferenceFile2', { fileName: asking.fileName }) }}</p>
          <p class="text-xs text-base-content/70">
            {{ t('edit.georefFiles.methodControlPointsDeletedSystem', { pointCount: asking.pointCount }) }}
            <template v-if="loaded(asking)">{{ t('edit.georefFiles.alreadyPlacedMainMapTime', { vector: asking.kind === 'vector' ? t('edit.georefFiles.layers') : t('edit.georef.image') }) }}</template>{{ t('edit.georefFiles.nextTimeFileLoadedWill') }}
          </p>
          <div class="flex justify-end gap-2">
            <button type="button" class="rounded border border-base-content/30 px-3 py-0.5" :disabled="busy" data-testid="georef-files-ask-cancel" @click="asking = null">{{ t('common.cancel') }}</button>
            <button type="button" class="rounded border border-error px-3 py-0.5 font-semibold text-error hover:bg-error/10" :disabled="busy" data-testid="georef-files-ask-ok" @click="confirmDelete">{{ t('admin.lang.deleteOk') }}</button>
          </div>
        </div>
      </div>
    </div>
  </Teleport>
</template>
