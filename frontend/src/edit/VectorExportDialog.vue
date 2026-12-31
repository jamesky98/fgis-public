<script setup lang="ts">
// 輸出向量檔（開發期程第 11 項 V1；決策紀錄第 43 條草圖）：格式、範圍（全部／只有選到的）、臨時圖層、坐標系統、編碼、
// Shapefile 欄位名稱太長的可在這裡改。後端用 GDAL 轉檔，回來就下載。
import { computed, ref, watch } from 'vue'
import { t } from '@/shared/i18n'
import type { AttrCtl } from './attrCtl'
import { planeCoversMap, sridLabel, sridName } from '@/shared/map/localCoord'
import { fileSrsOptions, geojsonPlanes, type CrsChoices } from './crsOptions'
import type { TempLayer } from './vectorImport'
import {
  byteLengthOf, exportLayerOf, exportRows, layerOutName, outputExt, safeName, shpNameProblems, shpNames, splitByFamily, textWidths, uniqueNames,
  type ExportEncoding, type ExportFormat, type ExportLayer, type ExportRequest, type ExportSrs, type ShpName,
} from './vectorExport'

const props = defineProps<{ crs: CrsChoices; ctl: AttrCtl; temps: TempLayer[]; initialId: string; exporter: (req: ExportRequest) => Promise<{ blob: Blob; warnings: string[] }> }>()
const emit = defineEmits<{ close: []; done: [text: string] }>()

/** 一次送的上限（nginx 與後端都是 50 MB，留一點空間） */
const MAX_BODY = 48 * 1024 * 1024

const format = ref<ExportFormat>('shp')
const initial = props.temps.find((x) => x.id === props.initialId)
const scope = ref<'all' | 'selected'>(initial?.selected.size ? 'selected' : 'all')
const checked = ref<Set<string>>(new Set(initial ? [initial.id] : []))
const srs = ref<ExportSrs>(props.crs.local)
const geojsonSrs = ref<ExportSrs>(4326)
const encoding = ref<ExportEncoding>('utf8')
/** Shapefile 欄位的輸出名稱（「臨時圖層 id:欄位代號」→ 名稱） */
const overrides = ref<Record<string, string>>({})
const busy = ref(false)
const error = ref('')

const SUFFIX = computed(() => ({ point: t('edit.vexport.suffixPoint'), line: t('edit.vexport.suffixLine'), polygon: t('edit.vexport.suffixPolygon') }))
const SRS_LIST = fileSrsOptions(props.crs)

const single = (tl: TempLayer) => props.temps.filter((x) => x.fileId === tl.fileId).length === 1
/** 要輸出的列：選到的或全部；刪除的（V2，只標記）不輸出 */
const rowsOf = (tl: TempLayer): number[] => exportRows(tl.plane, tl.selected, scope.value)

/** 圖層現在有幾筆（原檔＋新增－刪除） */
const liveCount = (tl: TempLayer) => tl.plane.features.filter((f) => !(f as { deleted?: boolean }).deleted).length

type Item = { tl: TempLayer; rows: number[]; enabled: boolean; files: string; note: string }
const items = computed<Item[]>(() => {
  void props.ctl.state.tick
  return props.temps.map((tl) => {
    const rows = rowsOf(tl)
    const enabled = rows.length > 0
    let files = ''
    let note = ''
    if (!enabled) note = t('edit.vexport.noSelection')
    else if (!tl.located) note = t('edit.vexport.unlocated')
    if (enabled && format.value === 'shp') {
      const fams = new Set(rows.map((r) => ((tl.plane.features[r] as { geometry?: { type: string } | null })?.geometry?.type ?? '')))
      const name = layerOutName(tl.fileName, tl.layerName, single(tl))
      const parts: string[] = []
      if ([...fams].some((x) => x === 'Point' || x === 'MultiPoint')) parts.push(`${name}${SUFFIX.value.point}.shp`)
      if ([...fams].some((x) => x === 'LineString' || x === 'MultiLineString')) parts.push(`${name}${SUFFIX.value.line}.shp`)
      if ([...fams].some((x) => x === 'Polygon' || x === 'MultiPolygon')) parts.push(`${name}${SUFFIX.value.polygon}.shp`)
      files = parts.join(t('common.listSep'))
    }
    return { tl, rows, enabled, files, note }
  })
})
const chosen = computed(() => items.value.filter((i) => i.enabled && checked.value.has(i.tl.id)))
const total = computed(() => chosen.value.reduce((n, i) => n + i.rows.length, 0))
// 範圍或格式改了：沒有可輸出的勾掉
watch(items, (list) => {
  for (const i of list) if (!i.enabled) checked.value.delete(i.tl.id)
})
function toggle(id: string, on: boolean) {
  const s = new Set(checked.value)
  if (on) s.add(id)
  else s.delete(id)
  checked.value = s
}

// Shapefile 的欄位名稱與文字寬度
type NameRow = ShpName & { id: string; title: string; outBytes: number }
const names = computed(() => {
  void props.ctl.state.tick
  const out: Record<string, ShpName[]> = {}
  for (const i of chosen.value) {
    const w = props.ctl.workOf(i.tl.id)
    if (!w) continue
    const ov: Record<string, string> = {}
    for (const f of w.fields) { const v = overrides.value[`${i.tl.id}:${f.key}`]; if (v !== undefined) ov[f.key] = v }
    out[i.tl.id] = shpNames(w.fields, encoding.value, ov)
  }
  return out
})
const longNames = computed<NameRow[]>(() => chosen.value.flatMap((i) => (names.value[i.tl.id] ?? [])
  .filter((n) => n.bytes > 10 || overrides.value[`${i.tl.id}:${n.key}`] !== undefined)
  .map((n) => ({ ...n, id: i.tl.id, title: i.tl.title, outBytes: byteLengthOf(n.out, encoding.value) }))))
const nameProblems = computed(() => (format.value !== 'shp' ? [] : chosen.value.flatMap((i) => shpNameProblems(names.value[i.tl.id] ?? [], encoding.value))))
const overText = computed(() => {
  if (format.value !== 'shp') return []
  return chosen.value.flatMap((i) => {
    const w = props.ctl.workOf(i.tl.id)
    return w ? textWidths(w, i.rows, 'shp').over.map((o) => t('edit.vexport.textOver', { title: i.tl.title, name: o.name, n: o.bytes })) : []
  })
})

const defaultName = computed(() => {
  const first = chosen.value[0]?.tl ?? initial
  if (!first) return 'export'
  const base = chosen.value.length > 1 ? first.fileName.replace(/\.[^.]+$/, '') : layerOutName(first.fileName, first.layerName, single(first))
  return safeName(scope.value === 'selected' ? `${base}${t('edit.vexport.selectedSuffix')}` : base)
})
const fileName = ref('')
const outName = computed(() => safeName(fileName.value.trim() || defaultName.value))

/** 要送後端的內容 */
function buildRequest(): { req: ExportRequest; skipped: number } {
  const enc = format.value === 'shp' ? encoding.value : 'utf8'
  const outSrs: ExportSrs = format.value === 'geojson' ? geojsonSrs.value : srs.value
  let layers: ExportLayer[] = []
  let skipped = 0
  for (const i of chosen.value) {
    const w = props.ctl.workOf(i.tl.id)
    if (!w) continue
    const nm: Record<string, string> = {}
    if (format.value === 'shp') for (const n of names.value[i.tl.id] ?? []) nm[n.key] = n.out
    const layer = exportLayerOf({
      name: layerOutName(i.tl.fileName, i.tl.layerName, single(i.tl)), work: w, plane: i.tl.plane, rows: i.rows,
      located: i.tl.located, forward: i.tl.forward, srid: i.tl.srid, outSrs, names: nm, widths: textWidths(w, i.rows, format.value).widths,
    })
    if (format.value === 'shp') {
      const sp = splitByFamily(layer, SUFFIX.value)
      layers.push(...sp.layers)
      skipped += sp.skipped
    } else layers.push(layer)
  }
  layers = uniqueNames(layers)
  return { req: { format: format.value, srs: outSrs, encoding: enc, name: outName.value, layers }, skipped }
}

/** 選的坐標系統用不到資料所在的地方（例如東京的資料選 TWD97 TM2）：回說明；可以就 null */
function crsMisfit(): string | null {
  const out: ExportSrs = format.value === 'geojson' ? geojsonSrs.value : srs.value
  if (out === 4326) return null
  for (const i of chosen.value) {
    if (!i.tl.located || out === i.tl.srid) continue
    const want = new Set(i.rows)
    const bad = i.tl.source.getFeatures().some((f) => {
      const e = want.has(f.get('__row') as number) ? f.getGeometry()?.getExtent() : undefined
      return !!e && ![[e[0], e[1]], [e[2], e[3]]].every((c) => planeCoversMap(out === 3828 ? 3826 : out, c))
    })
    if (bad) return t('edit.vexport.crsMisfit', { title: i.tl.title, crs: sridLabel(out) })
  }
  return null
}

const canExport = computed(() => !busy.value && total.value > 0 && !nameProblems.value.length)
async function doExport() {
  if (!canExport.value) return
  error.value = ''
  const far = crsMisfit()
  if (far) return void (error.value = far)
  const { req, skipped } = buildRequest()
  if (!req.layers.length) return void (error.value = t('edit.vexport.nothing'))
  const body = JSON.stringify(req)
  if (body.length > MAX_BODY) return void (error.value = t('edit.vexport.tooBig', { mb: Math.round(body.length / 1048576) }))
  busy.value = true
  try {
    const r = await props.exporter(req)
    const name = `${req.name}${outputExt(req.format, req.layers.length)}`
    const url = URL.createObjectURL(r.blob)
    const a = document.createElement('a')
    a.href = url
    a.download = name
    document.body.appendChild(a)
    a.click()
    a.remove()
    setTimeout(() => URL.revokeObjectURL(url), 30_000)
    const notes = [t('edit.vexport.done', { name, n: total.value.toLocaleString('en-US') })]
    if (skipped) notes.push(t('edit.vexport.skippedCollections', { n: skipped }))
    notes.push(...r.warnings)
    emit('done', notes.join(t('common.semi')))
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
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="vexport-title"
         data-testid="vexport-dialog" @keydown.esc="!busy && emit('close')">
      <div class="flex max-h-full w-full max-w-2xl flex-col overflow-hidden rounded border border-base-content/20 bg-base-100 text-sm text-base-content shadow-xl">
        <div class="flex items-center gap-2 border-b border-base-content/10 px-4 py-3">
          <h2 id="vexport-title" class="text-base font-semibold">{{ t('edit.vexport.title') }}</h2>
          <span v-if="initial" class="min-w-0 truncate text-base-content/70">{{ t('edit.vexport.openedFrom', { title: initial.title }) }}</span>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :disabled="busy" :aria-label="t('common.close')" data-testid="vexport-close" @click="emit('close')">✕</button>
        </div>

        <div class="flex min-h-0 flex-col gap-4 overflow-y-auto px-4 py-3">
          <fieldset>
            <legend class="mb-1.5 font-semibold">{{ t('edit.vexport.format') }}</legend>
            <div class="grid grid-cols-1 gap-2 sm:grid-cols-3">
              <label v-for="f in (['shp', 'geojson', 'gpkg'] as const)" :key="f" class="flex cursor-pointer gap-2 rounded border p-2"
                     :class="format === f ? 'border-primary bg-primary/10' : 'border-base-content/25'">
                <input v-model="format" type="radio" :value="f" class="radio radio-xs mt-0.5" :data-testid="`vexport-format-${f}`" />
                <span><b>{{ { shp: 'Shapefile', geojson: 'GeoJSON', gpkg: 'GeoPackage' }[f] }}</b>
                  <span class="block text-xs text-base-content/70">{{ f === 'shp' ? t('edit.vexport.shpNote') : f === 'geojson' ? t('edit.vexport.geojsonNote') : t('edit.vexport.gpkgNote') }}</span></span>
              </label>
            </div>
          </fieldset>

          <fieldset>
            <legend class="mb-1.5 font-semibold">{{ t('edit.vexport.scope') }}</legend>
            <div class="flex flex-wrap gap-x-5 gap-y-1">
              <label class="flex items-center gap-1.5"><input v-model="scope" type="radio" value="all" class="radio radio-xs" data-testid="vexport-scope-all" />{{ t('edit.vexport.scopeAll') }}</label>
              <label class="flex items-center gap-1.5"><input v-model="scope" type="radio" value="selected" class="radio radio-xs" data-testid="vexport-scope-selected" />{{ t('edit.vexport.scopeSelected') }}</label>
            </div>
          </fieldset>

          <section :aria-label="t('edit.vexport.layers')">
            <h3 class="mb-1.5 font-semibold">{{ t('edit.vexport.layersHint') }}</h3>
            <table class="w-full border-collapse">
              <thead>
                <tr class="bg-base-content/5 text-left">
                  <th scope="col" class="w-8 px-2 py-1"><span class="sr-only">{{ t('edit.vexport.include') }}</span></th>
                  <th scope="col" class="px-2 py-1 font-medium">{{ t('edit.vexport.layer') }}</th>
                  <th scope="col" class="px-2 py-1 text-right font-medium">{{ t('edit.vexport.count') }}</th>
                  <th v-if="format === 'shp'" scope="col" class="px-2 py-1 font-medium">{{ t('edit.vexport.files') }}</th>
                </tr>
              </thead>
              <tbody>
                <tr v-for="i in items" :key="i.tl.id" class="border-b border-base-content/10" :class="i.enabled ? '' : 'text-base-content/60'" :data-testid="`vexport-layer-${i.tl.id}`">
                  <td class="px-2 py-1.5"><input type="checkbox" class="checkbox checkbox-xs" :checked="checked.has(i.tl.id)" :disabled="!i.enabled" :aria-label="i.tl.title"
                                                 :data-testid="`vexport-check-${i.tl.id}`" @change="toggle(i.tl.id, ($event.target as HTMLInputElement).checked)" /></td>
                  <td class="px-2 py-1.5"><span class="flex items-center gap-1.5"><span class="inline-block h-2 w-2.5 shrink-0 rounded-sm" :style="{ background: i.tl.color }" aria-hidden="true"></span>{{ i.tl.title }}</span>
                    <span v-if="i.note" class="block text-xs text-base-content/70">{{ i.note }}</span></td>
                  <td class="px-2 py-1.5 text-right tabular-nums">{{ i.rows.length.toLocaleString('en-US') }} ／ {{ liveCount(i.tl).toLocaleString('en-US') }}</td>
                  <td v-if="format === 'shp'" class="px-2 py-1.5 text-xs">{{ i.files }}</td>
                </tr>
              </tbody>
            </table>
          </section>

          <div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
            <label v-if="format !== 'geojson'" class="flex flex-col gap-1"><span class="font-semibold">{{ t('edit.vexport.srs') }}</span>
              <select v-model.number="srs" class="select select-sm" data-testid="vexport-srs">
                <option v-for="o in SRS_LIST" :key="o.value" :value="o.value">{{ o.label }}</option>
              </select>
            </label>
            <fieldset v-else class="flex flex-col gap-1">
              <legend class="mb-1 font-semibold">{{ t('edit.vexport.srs') }}</legend>
              <label class="flex items-center gap-1.5"><input v-model.number="geojsonSrs" type="radio" :value="4326" class="radio radio-xs" />{{ t('edit.vexport.geojson4326') }}</label>
              <label v-for="n in geojsonPlanes(crs)" :key="n" class="flex items-center gap-1.5"><input v-model.number="geojsonSrs" type="radio" :value="n" class="radio radio-xs" :data-testid="`vexport-geojson-${n}`" />{{ t('edit.vexport.geojsonPlane', { crs: sridName(n) }) }}</label>
            </fieldset>
            <fieldset v-if="format === 'shp'" class="flex flex-col gap-1">
              <legend class="mb-1 font-semibold">{{ t('edit.vexport.encoding') }}</legend>
              <label class="flex items-center gap-1.5"><input v-model="encoding" type="radio" value="utf8" class="radio radio-xs" />{{ t('edit.vexport.utf8') }}</label>
              <label class="flex items-center gap-1.5"><input v-model="encoding" type="radio" value="big5" class="radio radio-xs" data-testid="vexport-big5" />{{ t('edit.vexport.big5') }}</label>
            </fieldset>
          </div>
          <p v-if="chosen.some((i) => !i.tl.located)" class="text-xs text-base-content/80">{{ t('edit.vexport.unlocatedNote') }}</p>

          <section v-if="format === 'shp' && longNames.length" class="rounded border border-warning/60 bg-warning/10 p-2.5" :aria-label="t('edit.vexport.longNames')" data-testid="vexport-long-names">
            <h3 class="font-semibold">{{ t('edit.vexport.longNames') }}</h3>
            <p class="mb-2 text-xs text-base-content/80">{{ t('edit.vexport.longNamesNote') }}</p>
            <table class="w-full border-collapse">
              <thead><tr class="text-left text-xs">
                <th scope="col" class="px-1.5 py-1 font-medium">{{ t('edit.vexport.origName') }}</th>
                <th scope="col" class="px-1.5 py-1 text-right font-medium">{{ t('edit.vexport.bytes') }}</th>
                <th scope="col" class="px-1.5 py-1 font-medium">{{ t('edit.vexport.outName') }}</th>
              </tr></thead>
              <tbody>
                <tr v-for="n in longNames" :key="`${n.id}:${n.key}`">
                  <td class="px-1.5 py-1">{{ n.name }}<span v-if="chosen.length > 1" class="block text-xs text-base-content/60">{{ n.title }}</span></td>
                  <td class="px-1.5 py-1 text-right tabular-nums">{{ n.bytes }}</td>
                  <td class="px-1.5 py-1"><label class="flex items-center gap-2">
                    <span class="sr-only">{{ t('edit.vexport.outNameOf', { name: n.name }) }}</span>
                    <input type="text" class="input input-xs w-36" :value="n.out" :data-testid="`vexport-name-${n.name}`"
                           @input="overrides = { ...overrides, [`${n.id}:${n.key}`]: ($event.target as HTMLInputElement).value }" />
                    <span class="text-xs text-base-content/70">{{ t('edit.vexport.bytesOf', { n: n.outBytes }) }}</span></label></td>
                </tr>
              </tbody>
            </table>
            <ul v-if="nameProblems.length" class="mt-1.5 list-disc ps-5 text-xs text-error" role="alert" data-testid="vexport-name-problems">
              <li v-for="p in nameProblems" :key="p">{{ p }}</li>
            </ul>
          </section>
          <ul v-if="overText.length" class="list-disc ps-5 text-xs" role="status" data-testid="vexport-text-over">
            <li v-for="o in overText" :key="o">{{ o }}</li>
          </ul>

          <label class="flex flex-col gap-1"><span class="font-semibold">{{ t('edit.vexport.fileName') }}</span>
            <span class="flex items-center gap-1.5">
              <input v-model="fileName" type="text" class="input input-sm flex-1" :placeholder="defaultName" data-testid="vexport-name" />
              <span class="text-base-content/70">{{ outputExt(format, Math.max(1, chosen.length)) }}</span>
            </span>
          </label>
          <p v-if="error" class="text-error" role="alert" data-testid="vexport-error">{{ error }}</p>
        </div>

        <div class="flex items-center gap-2 border-t border-base-content/10 px-4 py-3">
          <span class="text-base-content/70" data-testid="vexport-summary">{{ t('edit.vexport.summary', { n: total.toLocaleString('en-US'), layers: chosen.length }) }}</span>
          <span class="flex-1"></span>
          <button type="button" class="btn btn-sm" :disabled="busy" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="button" class="btn btn-primary btn-sm" :disabled="!canExport" data-testid="vexport-submit" @click="doExport">
            {{ busy ? t('edit.vexport.working') : t('edit.vexport.submit') }}
          </button>
        </div>
      </div>
    </div>
  </Teleport>
</template>
