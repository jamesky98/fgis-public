<script setup lang="ts">
// 系統圖徵匯出（開發期程第 12 項；決策紀錄第 43 條「系統圖徵匯出」，使用者 2026-11-25 決定）：範圍是篩選結果或目前畫面內全部，
// 照地圖圖層分開（每個「圖層:點線面」一層）；欄位是基本資料＋分類屬性。打開時先問後端各圖層有幾筆、用到哪些屬性欄位，
// 選格式、坐標系統、編碼、檔名後由後端從資料庫取出、轉檔回傳（同向量檔輸出的版面與轉檔）。
import { computed, onMounted, ref } from 'vue'
import { t } from '@/shared/i18n'
import type { FeatureExportCount } from '@/shared/edit/api'
import type { FilterCond } from '@/shared/map/filterMap'
import { attrFieldNames, BASE_KEYS, baseFieldName, exportLayerName } from './featureExport'
import { byteLengthOf, outputExt, safeName, shpNameProblems, shpNames, type ExportEncoding, type ExportFormat, type ExportSrs } from './vectorExport'
import type { FieldDef } from './vectorWork'

const props = defineProps<{
  scope: 'filter' | 'view'
  cond: FilterCond
  /** 目前畫面（經緯度 [西, 南, 東, 北]；scope＝view） */
  bbox: [number, number, number, number] | null
  /** 只要這些「圖層:點線面」（目前畫面：顯示中的圖層）；null＝全部 */
  layers: string[] | null
  /** 新增圖層的代碼 → 名稱 */
  extraNames: Record<string, string>
  counter: (body: unknown) => Promise<FeatureExportCount>
  exporter: (body: unknown) => Promise<{ blob: Blob; warnings: string[] }>
}>()
const emit = defineEmits<{ close: []; done: [text: string] }>()

const loading = ref(true)
const counted = ref<FeatureExportCount | null>(null)
const checked = ref<Set<string>>(new Set())
const format = ref<ExportFormat>('gpkg')
const srs = ref<ExportSrs>(3826)
const geojsonSrs = ref<4326 | 3826>(4326)
const encoding = ref<ExportEncoding>('utf8')
const overrides = ref<Record<string, string>>({})
const busy = ref(false)
const error = ref('')

const SRS_LIST: { value: ExportSrs; label: string }[] = [
  { value: 3826, label: 'TWD97 TM2' + t('common.paren', { text: 'EPSG:3826' }) },
  { value: 4326, label: t('edit.vexport.srs4326') },
  { value: 3828, label: 'TWD67 TM2' + t('common.paren', { text: 'EPSG:3828' }) },
]

const query = computed(() => ({ scope: props.scope, cond: props.cond, bbox: props.bbox, layers: props.layers }))
onMounted(async () => {
  try {
    const r = await props.counter(query.value)
    counted.value = r
    checked.value = new Set(r.layers.filter((l) => l.count > 0).map((l) => l.key))
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    loading.value = false
  }
})

const items = computed(() => (counted.value?.layers ?? []).map((l) => ({ ...l, name: exportLayerName(l.key, props.extraNames) })))
const chosen = computed(() => items.value.filter((i) => checked.value.has(i.key)))
const total = computed(() => chosen.value.reduce((n, i) => n + i.count, 0))
const TOO_MANY = 50_000
function toggle(key: string, on: boolean) {
  const s = new Set(checked.value)
  if (on) s.add(key)
  else s.delete(key)
  checked.value = s
}

/** 全部欄位（基本＋用到的分類屬性）：鍵、預設名稱 */
const fields = computed<FieldDef[]>(() => {
  const base = BASE_KEYS.map((k) => ({ key: k, name: baseFieldName(k) }))
  const attrs = counted.value?.fields ?? []
  const an = attrFieldNames(attrs, base.map((b) => b.name))
  return [...base, ...attrs.map((a) => ({ key: `a${a.id}`, name: an[`a${a.id}`] }))]
    .map((f) => ({ ...f, type: 'text', width: 0, precision: 0 }) as FieldDef)
})
// Shapefile 的欄位名稱（最多 10 個位元組，自動截短、不撞名，可以改）
const names = computed(() => shpNames(fields.value, encoding.value, overrides.value))
const longNames = computed(() => names.value.filter((n) => n.bytes > 10 || overrides.value[n.key] !== undefined)
  .map((n) => ({ ...n, outBytes: byteLengthOf(n.out, encoding.value) })))
const nameProblems = computed(() => (format.value === 'shp' ? shpNameProblems(names.value, encoding.value) : []))

const defaultName = computed(() => safeName(props.scope === 'filter' ? t('edit.fexport.nameFilter') : t('edit.fexport.nameView')))
const fileName = ref('')
const outName = computed(() => safeName(fileName.value.trim() || defaultName.value))

const canExport = computed(() => !busy.value && !loading.value && total.value > 0 && total.value <= TOO_MANY && !nameProblems.value.length)
async function doExport() {
  if (!canExport.value) return
  error.value = ''
  busy.value = true
  const fieldNames: Record<string, string> = {}
  for (const n of format.value === 'shp' ? names.value : fields.value.map((f) => ({ key: f.key, out: f.name }))) fieldNames[n.key] = n.out
  const layerNames: Record<string, string> = {}
  for (const i of chosen.value) layerNames[i.key] = i.name
  const outSrs: ExportSrs = format.value === 'geojson' ? geojsonSrs.value : srs.value
  try {
    const r = await props.exporter({
      ...query.value, layers: chosen.value.map((i) => i.key), format: format.value, srs: outSrs, encoding: format.value === 'shp' ? encoding.value : 'utf8',
      name: outName.value, layerNames, fieldNames,
      attrFields: (counted.value?.fields ?? []).map((a) => ({ id: a.id, name: a.name, dataType: a.dataType })),
    })
    const name = `${outName.value}${outputExt(format.value, chosen.value.length)}`
    const url = URL.createObjectURL(r.blob)
    const a = document.createElement('a')
    a.href = url
    a.download = name
    document.body.appendChild(a)
    a.click()
    a.remove()
    setTimeout(() => URL.revokeObjectURL(url), 30_000)
    emit('done', [t('edit.vexport.done', { name, n: total.value.toLocaleString('en-US') }), ...r.warnings].join(t('common.semi')))
    emit('close')
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="fexport-title"
         data-testid="fexport-dialog" @keydown.esc="!busy && emit('close')">
      <div class="flex max-h-full w-full max-w-2xl flex-col overflow-hidden rounded border border-base-content/20 bg-base-100 text-sm text-base-content shadow-xl">
        <div class="flex items-center gap-2 border-b border-base-content/10 px-4 py-3">
          <h2 id="fexport-title" class="text-base font-semibold">{{ t('edit.fexport.title') }}</h2>
          <span class="min-w-0 truncate text-base-content/70">{{ scope === 'filter' ? t('edit.fexport.scopeFilter') : t('edit.fexport.scopeView') }}</span>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :disabled="busy" :aria-label="t('common.close')" data-testid="fexport-close" @click="emit('close')">✕</button>
        </div>

        <div class="flex min-h-0 flex-col gap-4 overflow-y-auto px-4 py-3">
          <p v-if="loading" role="status" data-testid="fexport-loading">{{ t('edit.fexport.counting') }}</p>
          <template v-else-if="counted">
            <fieldset>
              <legend class="mb-1.5 font-semibold">{{ t('edit.vexport.format') }}</legend>
              <div class="grid grid-cols-1 gap-2 sm:grid-cols-3">
                <label v-for="f in (['gpkg', 'shp', 'geojson'] as const)" :key="f" class="flex cursor-pointer gap-2 rounded border p-2"
                       :class="format === f ? 'border-primary bg-primary/10' : 'border-base-content/25'">
                  <input v-model="format" type="radio" :value="f" class="radio radio-xs mt-0.5" :data-testid="`fexport-format-${f}`" />
                  <span><b>{{ { shp: 'Shapefile', geojson: 'GeoJSON', gpkg: 'GeoPackage' }[f] }}</b>
                    <span class="block text-xs text-base-content/70">{{ f === 'shp' ? t('edit.vexport.shpNote') : f === 'geojson' ? t('edit.vexport.geojsonNote') : t('edit.vexport.gpkgNote') }}</span></span>
                </label>
              </div>
            </fieldset>

            <section :aria-label="t('edit.vexport.layers')">
              <h3 class="mb-1.5 font-semibold">{{ t('edit.fexport.layersHint') }}</h3>
              <p v-if="!items.length" class="text-base-content/70" data-testid="fexport-empty">{{ t('edit.fexport.empty') }}</p>
              <table v-else class="w-full border-collapse">
                <thead>
                  <tr class="bg-base-content/5 text-left">
                    <th scope="col" class="w-8 px-2 py-1"><span class="sr-only">{{ t('edit.vexport.include') }}</span></th>
                    <th scope="col" class="px-2 py-1 font-medium">{{ t('edit.vexport.layer') }}</th>
                    <th scope="col" class="px-2 py-1 text-right font-medium">{{ t('edit.vexport.count') }}</th>
                  </tr>
                </thead>
                <tbody>
                  <tr v-for="i in items" :key="i.key" class="border-b border-base-content/10" :data-testid="`fexport-layer-${i.key}`">
                    <td class="px-2 py-1.5"><input type="checkbox" class="checkbox checkbox-xs" :checked="checked.has(i.key)" :aria-label="i.name"
                                                   :data-testid="`fexport-check-${i.key}`" @change="toggle(i.key, ($event.target as HTMLInputElement).checked)" /></td>
                    <td class="px-2 py-1.5">{{ i.name }}</td>
                    <td class="px-2 py-1.5 text-right tabular-nums">{{ i.count.toLocaleString('en-US') }}</td>
                  </tr>
                </tbody>
              </table>
              <p class="mt-1 text-xs text-base-content/70">{{ t('edit.fexport.sameId', { n: counted.features.toLocaleString('en-US') }) }}</p>
              <p v-if="counted.fields.length" class="mt-1 text-xs text-base-content/70" data-testid="fexport-fields">
                {{ t('edit.fexport.attrFields', { names: fields.slice(BASE_KEYS.length).map((f) => f.name).join(t('common.listSep')) }) }}</p>
            </section>

            <div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
              <label v-if="format !== 'geojson'" class="flex flex-col gap-1"><span class="font-semibold">{{ t('edit.vexport.srs') }}</span>
                <select v-model.number="srs" class="select select-sm" data-testid="fexport-srs">
                  <option v-for="o in SRS_LIST" :key="o.value" :value="o.value">{{ o.label }}</option>
                </select>
              </label>
              <fieldset v-else class="flex flex-col gap-1">
                <legend class="mb-1 font-semibold">{{ t('edit.vexport.srs') }}</legend>
                <label class="flex items-center gap-1.5"><input v-model.number="geojsonSrs" type="radio" :value="4326" class="radio radio-xs" />{{ t('edit.vexport.geojson4326') }}</label>
                <label class="flex items-center gap-1.5"><input v-model.number="geojsonSrs" type="radio" :value="3826" class="radio radio-xs" data-testid="fexport-geojson-tm2" />{{ t('edit.vexport.geojson3826') }}</label>
              </fieldset>
              <fieldset v-if="format === 'shp'" class="flex flex-col gap-1">
                <legend class="mb-1 font-semibold">{{ t('edit.vexport.encoding') }}</legend>
                <label class="flex items-center gap-1.5"><input v-model="encoding" type="radio" value="utf8" class="radio radio-xs" />{{ t('edit.vexport.utf8') }}</label>
                <label class="flex items-center gap-1.5"><input v-model="encoding" type="radio" value="big5" class="radio radio-xs" data-testid="fexport-big5" />{{ t('edit.vexport.big5') }}</label>
              </fieldset>
            </div>

            <section v-if="format === 'shp' && longNames.length" class="rounded border border-warning/60 bg-warning/10 p-2.5" :aria-label="t('edit.vexport.longNames')" data-testid="fexport-long-names">
              <h3 class="font-semibold">{{ t('edit.vexport.longNames') }}</h3>
              <p class="mb-2 text-xs text-base-content/80">{{ t('edit.fexport.longNamesNote') }}</p>
              <table class="w-full border-collapse">
                <thead><tr class="text-left text-xs">
                  <th scope="col" class="px-1.5 py-1 font-medium">{{ t('edit.vexport.origName') }}</th>
                  <th scope="col" class="px-1.5 py-1 text-right font-medium">{{ t('edit.vexport.bytes') }}</th>
                  <th scope="col" class="px-1.5 py-1 font-medium">{{ t('edit.vexport.outName') }}</th>
                </tr></thead>
                <tbody>
                  <tr v-for="n in longNames" :key="n.key">
                    <td class="px-1.5 py-1">{{ n.name }}</td>
                    <td class="px-1.5 py-1 text-right tabular-nums">{{ n.bytes }}</td>
                    <td class="px-1.5 py-1"><label class="flex items-center gap-2">
                      <span class="sr-only">{{ t('edit.vexport.outNameOf', { name: n.name }) }}</span>
                      <input type="text" class="input input-xs w-36" :value="n.out" :data-testid="`fexport-name-${n.key}`"
                             @input="overrides = { ...overrides, [n.key]: ($event.target as HTMLInputElement).value }" />
                      <span class="text-xs text-base-content/70">{{ t('edit.vexport.bytesOf', { n: n.outBytes }) }}</span></label></td>
                  </tr>
                </tbody>
              </table>
              <ul v-if="nameProblems.length" class="mt-1.5 list-disc ps-5 text-xs text-error" role="alert" data-testid="fexport-name-problems">
                <li v-for="p in nameProblems" :key="p">{{ p }}</li>
              </ul>
            </section>

            <label class="flex flex-col gap-1"><span class="font-semibold">{{ t('edit.vexport.fileName') }}</span>
              <span class="flex items-center gap-1.5">
                <input v-model="fileName" type="text" class="input input-sm flex-1" :placeholder="defaultName" data-testid="fexport-name" />
                <span class="text-base-content/70">{{ outputExt(format, Math.max(1, chosen.length)) }}</span>
              </span>
            </label>
            <p v-if="total > TOO_MANY" class="text-error" role="alert" data-testid="fexport-too-many">{{ t('edit.fexport.tooMany', { n: TOO_MANY.toLocaleString('en-US') }) }}</p>
          </template>
          <p v-if="error" class="text-error" role="alert" data-testid="fexport-error">{{ error }}</p>
        </div>

        <div class="flex items-center gap-2 border-t border-base-content/10 px-4 py-3">
          <span class="text-base-content/70" data-testid="fexport-summary">{{ t('edit.vexport.summary', { n: total.toLocaleString('en-US'), layers: chosen.length }) }}</span>
          <span class="flex-1"></span>
          <button type="button" class="btn btn-sm" :disabled="busy" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="button" class="btn btn-primary btn-sm" :disabled="!canExport" data-testid="fexport-submit" @click="doExport">
            {{ busy ? t('edit.vexport.working') : t('edit.vexport.submit') }}
          </button>
        </div>
      </div>
    </div>
  </Teleport>
</template>
