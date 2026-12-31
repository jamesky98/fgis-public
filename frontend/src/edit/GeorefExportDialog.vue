<script setup lang="ts">
// 輸出對位好的影像（決策紀錄第 35 條「輸出對位好的影像」，使用者 2026-11-19）：重新取樣成正北朝上的影像（坐標系統同對位：臺灣 TWD97 TM2，其他地方 UTM），
// 格式 PNG／JPG／TIFF 附世界檔與 prj，或 GeoTIFF（坐標寫在檔案裡）。入口有兩個：對位側邊欄（目前控制點表的結果）、
// 臨時圖層的影像資訊（主地圖上現在的位置）。全部在瀏覽器處理，影像不上傳。
import { t } from '@/shared/i18n'
import { computed, onBeforeUnmount, ref } from 'vue'
import {
  defaultBaseName, EXPORT_FORMATS, gridProblem, RESAMPLE_METHODS, type ResampleMethod, meanPixelSize, niceRes, outputGrid, outputNames, warpedBounds, type ExportFormat,
} from './georefExport'
import { downloadFiles, runExport, STAGE_NAMES, type ExportStage, type OutFile } from './georefExportRun'
import { sridLabel } from '@/shared/map/localCoord'
import type { Pt } from './georef'
import type { SourceImage } from './georefExport'

const props = defineProps<{
  title: string
  width: number
  height: number
  transform: { forward: (p: Pt) => Pt; inverse: (p: Pt) => Pt }
  /** transform 換到的平面坐標系統 */
  srid: number
  /** 位置從哪裡來（「控制點對位（TPS，6 點）」「檔案坐標」） */
  sourceLabel: string
  /** 原圖的像素（從原檔解碼） */
  getSource: () => Promise<SourceImage>
}>()
const emit = defineEmits<{ close: [] }>()

const bounds = warpedBounds(props.transform.forward, props.width, props.height)
const mean = meanPixelSize(props.transform.forward, props.width, props.height)
const format = ref<ExportFormat>('png')
const resText = ref(String(niceRes(mean)))
const quality = ref(90)
const baseName = ref(defaultBaseName(props.title, props.srid))
const aux = ref(true)
const method = ref<ResampleMethod>('bilinear')

const res = computed(() => Number(resText.value))
const grid = computed(() => (res.value > 0 ? outputGrid(bounds, res.value) : null))
const problem = computed(() => (!grid.value ? t('edit.georefExport.sizePixelMustPositiveNumber') : gridProblem(grid.value, bounds)))
const names = computed(() => outputNames(baseName.value, format.value, aux.value))
const mpx = computed(() => (grid.value ? (grid.value.width * grid.value.height) / 1_000_000 : 0))

const running = ref(false)
const stage = ref<ExportStage | null>(null)
const progress = ref(0)
const error = ref<string | null>(null)
const done = ref<OutFile[] | null>(null)
let ac: AbortController | null = null
const startedAt = ref(0)
const now = ref(0)
let timer: ReturnType<typeof setInterval> | undefined

async function start() {
  if (running.value || problem.value || !grid.value) return
  running.value = true
  error.value = null
  done.value = null
  ac = new AbortController()
  startedAt.value = performance.now()
  now.value = startedAt.value
  timer = setInterval(() => (now.value = performance.now()), 500)
  try {
    const files = await runExport({
      getSource: props.getSource, inverse: props.transform.inverse, srid: props.srid, grid: grid.value, format: format.value, method: method.value,
      quality: quality.value / 100, baseName: baseName.value, aux: aux.value, signal: ac.signal,
      onProgress: (s, p) => { stage.value = s; progress.value = p },
    })
    await downloadFiles(files)
    done.value = files
  } catch (e) {
    error.value = (e as Error).name === 'AbortError' ? t('edit.georefExport.cancelledNoFileWasExported') : t('edit.georefExport.exportFailed', { message: (e as Error).message })
  } finally {
    clearInterval(timer)
    running.value = false
    stage.value = null
    ac = null
  }
}
function cancel() { ac?.abort() }
onBeforeUnmount(() => { ac?.abort(); clearInterval(timer) })
const elapsed = computed(() => t('edit.georefExport.s', { startedAt: ((now.value - startedAt.value) / 1000).toFixed(1) }))
const fmtSize = (b: number) => (b >= 1_048_576 ? `${(b / 1_048_576).toFixed(1)} MB` : `${Math.max(1, Math.round(b / 1024))} KB`)
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[60] flex items-center justify-center bg-base-content/30 p-4" role="dialog" aria-labelledby="georef-export-title"
         data-testid="georef-export-dialog" @keydown.esc="!running && emit('close')">
      <div class="flex max-h-[90vh] w-full max-w-lg flex-col gap-3 overflow-auto rounded-lg border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-lg">
        <div class="flex items-start gap-2">
          <h2 id="georef-export-title" class="flex-1 text-base font-semibold">{{ t('edit.georefExport.exportGeoreferencedImage') }}</h2>
          <button type="button" class="rounded px-2 text-base-content/70 hover:bg-base-content/10 disabled:opacity-40" :disabled="running" :aria-label="t('common.close')"
                  data-testid="georef-export-close" @click="emit('close')">✕</button>
        </div>
        <div class="flex flex-col gap-0.5 rounded bg-base-content/5 px-2.5 py-2 text-[13px]">
          <span class="break-all">{{ t('edit.georefExport.image', { title, width, height }) }}</span>
          <span class="text-base-content/70">{{ t('edit.georefExport.position', { sourceLabel }) }}</span>
          <span class="text-base-content/70">{{ t('edit.georefExport.outputCrs', { crs: sridLabel(props.srid) }) }}</span>
        </div>

        <fieldset class="flex flex-col gap-1" :disabled="running">
          <legend class="mb-1 font-semibold">{{ t('edit.georefExport.format') }}</legend>
          <label v-for="f in EXPORT_FORMATS" :key="f.value" class="flex items-start gap-2">
            <input v-model="format" type="radio" name="georef-export-format" class="mt-0.5" :value="f.value" :data-testid="`georef-export-format-${f.value}`" />
            <span>{{ f.label }}<span class="text-xs text-base-content/60">　{{ f.note }}</span></span>
          </label>
          <label v-if="format === 'jpg'" class="ms-6 flex items-center gap-2 text-xs">
            {{ t('edit.georefExport.quality') }} <input v-model.number="quality" type="number" min="50" max="100" step="5" class="w-16 rounded border border-base-content/30 bg-base-100 px-1.5 py-0.5" data-testid="georef-export-quality" />
          </label>
          <label v-if="format !== 'geotiff'" class="mt-1 flex items-start gap-2 text-xs">
            <input v-model="aux" type="checkbox" class="mt-0.5" data-testid="georef-export-aux" />
            <span>{{ t('edit.georefExport.alsoIncludeAuxXmlQgis') }}</span>
          </label>
        </fieldset>

        <fieldset class="flex flex-col gap-1" :disabled="running">
          <legend class="mb-1 font-semibold">{{ t('edit.georefExport.resampling') }}</legend>
          <label v-for="m in RESAMPLE_METHODS" :key="m.value" class="flex items-start gap-2">
            <input v-model="method" type="radio" name="georef-export-method" class="mt-0.5" :value="m.value" :data-testid="`georef-export-method-${m.value}`" />
            <span>{{ m.label }}<span class="text-xs text-base-content/60">　{{ m.note }}</span></span>
          </label>
        </fieldset>

        <div class="flex flex-col gap-1">
          <label class="flex items-center gap-2">
            <span class="font-semibold">{{ t('edit.georefExport.pixelSize') }}</span>
            <input v-model="resText" type="number" min="0" step="any" class="w-24 rounded border border-base-content/30 bg-base-100 px-1.5 py-0.5" :disabled="running" data-testid="georef-export-res" />
            <span>{{ t('edit.georefExport.m') }}</span>
            <button type="button" class="rounded border border-base-content/30 px-2 py-0.5 text-xs" :disabled="running" data-testid="georef-export-res-auto" @click="resText = String(niceRes(mean))">{{ t('edit.georefExport.auto') }}</button>
          </label>
          <span class="text-xs text-base-content/70">{{ t('edit.georefExport.afterGeoreferencingOriginalAveragesAbout', { mean: mean.toFixed(3) }) }}</span>
          <span v-if="grid && !problem" class="text-xs" data-testid="georef-export-size">{{ t('edit.georefExport.outputPixelsMegapixels', { width: grid.width.toLocaleString(), height: grid.height.toLocaleString(), mpx: mpx.toFixed(1) }) }}</span>
          <span v-if="problem" class="text-xs text-error" role="alert" data-testid="georef-export-problem">{{ problem }}</span>
        </div>

        <label class="flex flex-col gap-1">
          <span class="font-semibold">{{ t('edit.georefExport.fileName') }}</span>
          <input v-model="baseName" type="text" class="rounded border border-base-content/30 bg-base-100 px-1.5 py-0.5" :disabled="running" data-testid="georef-export-name" />
          <span class="break-all text-xs text-base-content/70" data-testid="georef-export-files">{{ t('edit.georefExport.willDownload', { names: names.join(t('common.listSep')) }) }}</span>
          <span v-if="names.length > 1" class="text-xs text-base-content/60">{{ t('edit.georefExport.ifBrowserAsksWhetherAllow') }}</span>
        </label>

        <div v-if="running" class="flex flex-col gap-1" data-testid="georef-export-progress">
          <span>{{ stage ? STAGE_NAMES[stage] : t('edit.georefExport.preparing') }}… {{ Math.round(progress * 100) }}%{{ t('common.paren', { text: elapsed }) }}</span>
          <div class="h-1.5 overflow-hidden rounded bg-base-content/15"><div class="h-full bg-primary" :style="{ width: `${Math.round(progress * 100)}%` }"></div></div>
        </div>
        <p v-if="error" class="text-error" role="alert" data-testid="georef-export-error">{{ error }}</p>
        <p v-if="done" class="[color:#1f7a45]" data-testid="georef-export-done">
          {{ t('edit.georefExport.exported', { blob: done.map((f) => `${f.name}${t('common.paren', { text: fmtSize(f.blob.size) })}`).join(t('common.listSep')) }) }}
        </p>

        <div class="flex justify-end gap-2">
          <button v-if="running" type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" data-testid="georef-export-cancel" @click="cancel">{{ t('edit.georefExport.cancelExport') }}</button>
          <button v-else type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" @click="emit('close')">{{ done ? t('common.close') : t('common.cancel') }}</button>
          <button type="button" class="btn-solid rounded px-4 py-1 font-semibold disabled:opacity-50" :disabled="running || !!problem" data-testid="georef-export-run" @click="start">{{ t('edit.georefExport.export') }}</button>
        </div>
      </div>
    </div>
  </Teleport>
</template>
