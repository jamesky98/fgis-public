<script setup lang="ts">
// 讀入向量檔對話窗（決策紀錄第 17 條 2026-10-20 補充；2026-11-19 使用者決定照載入影像的對話窗做）：
// 拖曳區（也可以點選、一次選多個）與選資料夾；Shapefile 的 .shp、.shx、.dbf、.prj、.cpg 依主檔名自動配成一組
// （vectorFiles.ts 的 groupVectorFiles），送出前在瀏覽器打包成 zip，不用使用者先壓。
// 一份資料一列；按確定依序送後端轉檔（GDAL），讀好的一份份放進臨時圖層，全部成功就關閉，有失敗的留在對話窗。
import HelpNote from '@/shared/components/HelpNote.vue'
import { t } from '@/shared/i18n'
import { computed, ref } from 'vue'
import type { GeorefSaved, ImportEncoding, ImportResult, ImportSrs } from '@/shared/edit/api'
import { isTopLevel } from './refImage'
import { groupVectorFiles, packShapefile, VECTOR_ACCEPT } from './vectorFiles'
import { ENCODING_OPTIONS, type VectorFileInfo } from './vectorImport'
import { fileSrsOptions, type CrsChoices } from './crsOptions'
import { sha256 } from './sha256'

// lookup：查自己存過的定位檔（3c3；只認 SHA-256）。查不到回 null；查的時候出錯不擋讀入（照常放進臨時圖層，說明沒能比對）
const props = defineProps<{
  crs: CrsChoices
  importer: (file: File, srs: ImportSrs, encoding: ImportEncoding) => Promise<ImportResult>
  lookup?: (sha256: string) => Promise<GeorefSaved | null>
}>()
const emit = defineEmits<{
  close: []
  loaded: [name: string, result: ImportResult, srs: ImportSrs, file: VectorFileInfo, saved: { record: GeorefSaved | null; error: string | null }]
}>()

const key = (name: string) => name.toLowerCase()

/** 放進來的檔（同名的換成新的） */
const files = ref<File[]>([])
/** 每一列勾不勾（鍵：小寫的主檔名，含副檔名） */
const checked = ref<Record<string, boolean>>({})
// hash：在瀏覽器算 SHA-256（3c1；之後定位檔靠它認出同一個檔，3c3）；run：上傳並轉檔
// match：比對存過的定位檔（3c3）
type RowRun = { status: 'hash' | 'run' | 'match' | 'ok' | 'fail'; error?: string; pct?: number }
const runs = ref<Record<string, RowRun>>({})
const srs = ref<ImportSrs>(props.crs.local)
const SRS_OPTIONS: { value: ImportSrs; label: string }[] = [...fileSrsOptions(props.crs), { value: 'local', label: t('edit.georef.noCoordinatesLocalCoordinates') }]
const encoding = ref<ImportEncoding>('auto')
const folderName = ref<string | null>(null)
const dragging = ref(false)
const running = ref(false)

const isMainName = (n: string) => /\.(shp|dgn|dxf|geojson|json|kml|kmz|zip)$/i.test(n)
function addFiles(list: File[], fromFolder: boolean) {
  const byName = new Map(files.value.map((f) => [key(f.name), f]))
  for (const f of list) {
    const k = key(f.name)
    // 資料夾裡的先不勾（可能有很多份），自己挑的勾起來
    if (!(k in checked.value) && isMainName(f.name)) checked.value[k] = !fromFolder
    if (byName.has(k)) delete runs.value[k]
    byName.set(k, f)
  }
  files.value = [...byName.values()]
  // 換了附屬檔的那一組要重讀
  for (const g of groupVectorFiles(files.value).groups) {
    if (g.kind === 'shp' && Object.values(g.parts).some((p) => list.includes(p!))) delete runs.value[key(g.name)]
  }
}

const pairing = computed(() => groupVectorFiles(files.value))
const rows = computed(() => pairing.value.groups.map((g) => {
  const k = key(g.name)
  return { k, g, checked: !!checked.value[k] && !g.error, run: runs.value[k] ?? null }
}))
const toLoad = computed(() => rows.value.filter((r) => r.checked && r.run?.status !== 'ok'))
const selectable = computed(() => rows.value.filter((r) => !r.g.error && r.run?.status !== 'ok'))
const allChecked = computed(() => selectable.value.length > 0 && selectable.value.every((r) => r.checked))
function setAll(v: boolean) {
  for (const r of selectable.value) checked.value[r.k] = v
}

function removeRow(k: string) {
  const r = rows.value.find((x) => x.k === k)
  if (!r) return
  const drop = new Set<File>([r.g.main, ...(r.g.kind === 'shp' ? Object.values(r.g.parts) as File[] : [])])
  files.value = files.value.filter((f) => !drop.has(f))
  delete checked.value[k]
  delete runs.value[k]
}

// ------------------------------------------------ 放檔：點選、拖曳、選資料夾（同載入影像）
function onPick(e: Event) {
  const input = e.target as HTMLInputElement
  const list = [...(input.files ?? [])]
  input.value = ''
  if (list.length) addFiles(list, false)
}

function onFolderInput(e: Event) {
  const input = e.target as HTMLInputElement
  const list = [...(input.files ?? [])].filter((f) => isTopLevel(f.webkitRelativePath || f.name))
  folderName.value = input.files?.[0]?.webkitRelativePath.split('/')[0] ?? null
  input.value = ''
  if (list.length) addFiles(list, true)
}

const folderInput = ref<HTMLInputElement | null>(null)
type DirHandle = { name: string; entries: () => AsyncIterable<[string, { kind: string; getFile?: () => Promise<File> }]> }
async function pickFolder() {
  const w = window as unknown as { showDirectoryPicker?: (o: { mode: string }) => Promise<DirHandle> }
  if (!w.showDirectoryPicker) { folderInput.value?.click(); return }
  let dir: DirHandle
  try {
    dir = await w.showDirectoryPicker({ mode: 'read' })
  } catch {
    return // 使用者取消
  }
  const list: File[] = []
  for await (const [, h] of dir.entries()) if (h.kind === 'file' && h.getFile) list.push(await h.getFile())
  folderName.value = dir.name
  addFiles(list, true)
}

/** 拖進來的資料夾：只讀第一層 */
function readDirEntry(dir: FileSystemDirectoryEntry): Promise<File[]> {
  const reader = dir.createReader()
  const all: FileSystemEntry[] = []
  return new Promise((resolve, reject) => {
    const next = () => reader.readEntries((batch) => {
      if (!batch.length) {
        Promise.all(all.filter((x) => x.isFile).map((x) => new Promise<File>((ok, ng) => (x as FileSystemFileEntry).file(ok, ng)))).then(resolve, reject)
        return
      }
      all.push(...batch)
      next()
    }, reject)
    next()
  })
}

async function onDrop(e: DragEvent) {
  dragging.value = false
  if (running.value || !e.dataTransfer) return
  // DataTransfer 的項目只在事件當下有效：先同步取出
  const entries = [...e.dataTransfer.items].map((it) => (it.kind === 'file' ? it.webkitGetAsEntry?.() ?? null : null))
  const plain = [...e.dataTransfer.files]
  const dirs = entries.filter((x): x is FileSystemDirectoryEntry => !!x?.isDirectory)
  if (dirs.length) {
    for (const d of dirs) {
      folderName.value = d.name
      addFiles(await readDirEntry(d), true)
    }
    const fileNames = new Set(entries.filter((x) => x?.isFile).map((x) => x!.name))
    const loose = plain.filter((f) => fileNames.has(f.name))
    if (loose.length) addFiles(loose, false)
  } else if (plain.length) {
    addFiles(plain, false)
  }
}

// ------------------------------------------------ 讀入
async function run() {
  if (running.value || !toLoad.value.length) return
  running.value = true
  const list = [...toLoad.value]
  let failed = 0
  try {
    for (const r of list) {
      runs.value[r.k] = { status: 'hash', pct: 0 }
      try {
        const file = r.g.kind === 'shp' ? await packShapefile({ main: r.g.main, parts: r.g.parts as Partial<Record<'shx' | 'dbf' | 'prj' | 'cpg', File>> }) : r.g.main
        const hash = await sha256(file, (p) => (runs.value[r.k] = { status: 'hash', pct: Math.round(p * 100) }))
        runs.value[r.k] = { status: 'run' }
        const res = await props.importer(file, srs.value, encoding.value)
        let saved: { record: GeorefSaved | null; error: string | null } = { record: null, error: null }
        if (props.lookup) {
          runs.value[r.k] = { status: 'match' }
          try {
            saved = { record: await props.lookup(hash), error: null }
          } catch (e) {
            saved = { record: null, error: (e as Error).message }
          }
        }
        runs.value[r.k] = { status: 'ok' }
        checked.value[r.k] = false
        emit('loaded', r.g.name, res, srs.value, { size: file.size, sha256: hash, encoding: encoding.value }, saved)
      } catch (e) {
        runs.value[r.k] = { status: 'fail', error: (e as Error).message }
        failed++
      }
    }
  } finally {
    running.value = false
  }
  if (!failed) emit('close')
}

const mb = (n: number) => (n < 1024 * 1024 ? `${Math.max(1, Math.round(n / 1024))} KB` : `${(n / 1024 / 1024).toFixed(1)} MB`)
const partNames = (g: (typeof rows.value)[number]['g']) => (g.kind === 'shp' ? Object.values(g.parts).map((p) => p!.name) : [])
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="vector-import-title"
         data-testid="vector-dialog" @keydown.esc="!running && emit('close')">
      <div class="flex max-h-full w-full max-w-2xl flex-col gap-3 overflow-hidden rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl">
        <div class="flex items-center">
          <h2 id="vector-import-title" class="text-base font-semibold">{{ t('edit.layers.readVectorFile') }}</h2>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :disabled="running" :aria-label="t('common.close')"
                  data-testid="vector-close" @click="emit('close')">✕</button>
        </div>

        <!-- 拖曳區：Shapefile 的幾個檔一起放；也可以點選或選資料夾 -->
        <div class="flex flex-col items-center gap-2 rounded border-2 border-dashed px-3 py-4 text-center"
             :class="dragging ? 'border-primary bg-primary/10' : 'border-base-content/30'" data-testid="vector-drop"
             @dragenter.prevent="dragging = true" @dragover.prevent="dragging = true" @dragleave.self="dragging = false" @drop.prevent="onDrop">
          <p>{{ t('edit.vector.dragVectorFilesHereDrag') }} <b>{{ t('edit.vector.together') }}</b>{{ t('edit.vector.youCanAlsoDragWhole') }}</p>
          <div class="flex flex-wrap justify-center gap-2">
            <label class="inline-flex cursor-pointer items-center rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :class="{ 'pointer-events-none opacity-40': running }">
              {{ t('edit.refImage.chooseFiles') }}<input type="file" class="hidden" multiple :accept="VECTOR_ACCEPT" :disabled="running" data-testid="vector-file" @change="onPick" />
            </label>
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :disabled="running" data-testid="vector-folder" @click="pickFolder">{{ t('edit.refImage.chooseFolder') }}</button>
            <input ref="folderInput" type="file" class="hidden" webkitdirectory data-testid="vector-folder-input" @change="onFolderInput" />
          </div>
          <!-- 說明改成條列、實心圓點（使用者 2026-11-24） -->
          <ul class="list-disc ps-5 text-start text-xs text-base-content/70" data-testid="vector-tips">
            <li>{{ t('edit.vector.tipCtrl') }}</li>
            <li>{{ t('edit.vector.tipShapefile') }}</li>
            <li>{{ t('edit.vector.tipFormats') }}</li>
            <li>{{ t('edit.vector.tipSession') }}</li>
          </ul>
        </div>

        <!-- 清單：一份資料一列 -->
        <div v-if="rows.length || pairing.leftovers.length || pairing.ignored.length" class="flex min-h-0 flex-1 flex-col gap-2 overflow-auto" data-testid="vector-list">
          <div v-if="rows.length" class="flex items-center gap-2 text-xs">
            <label class="flex items-center gap-1"><input type="checkbox" class="checkbox checkbox-xs" :checked="allChecked" :disabled="running || !selectable.length"
                                                          data-testid="vector-all" @change="setAll(($event.target as HTMLInputElement).checked)" />{{ t('edit.refImage.selectAll') }}</label>
            <span class="text-base-content/60">{{ t('edit.vector.files', { n: rows.length }) }}<template v-if="folderName">{{ t('edit.refImage.folder', { folderName }) }}</template>{{ t('edit.vector.ticked', { n: toLoad.length }) }}</span>
          </div>
          <ul class="flex flex-col gap-2">
            <li v-for="r in rows" :key="r.k" class="rounded border p-2"
                :class="r.run?.status === 'fail' || r.g.error ? 'border-error' : r.run?.status === 'ok' ? 'border-success/60' : 'border-base-content/15'" :data-testid="`vector-row-${r.g.name}`">
              <div class="flex items-start gap-2">
                <input v-if="r.run?.status !== 'ok'" type="checkbox" class="checkbox checkbox-xs mt-0.5" :checked="r.checked" :disabled="running || !!r.g.error" :aria-label="t('edit.vector.read', { g: r.g.name })"
                       :data-testid="`vector-check-${r.g.name}`" @change="checked[r.k] = ($event.target as HTMLInputElement).checked" />
                <span v-else class="w-4 text-success" :aria-label="t('edit.vector.read2')">✓</span>
                <span class="min-w-0 flex-1 break-all font-semibold">{{ r.g.name }}<span class="ms-1 font-normal text-base-content/60">{{ t('common.paren', { text: mb(r.g.size) }) }}</span></span>
                <button type="button" class="rounded px-1 text-xs text-base-content/60 hover:bg-base-content/10" :disabled="running" :aria-label="t('edit.vector.removeList', { g: r.g.name })"
                        @click="removeRow(r.k)">✕</button>
              </div>
              <p v-if="r.g.kind === 'shp'" class="ms-6 mt-1 break-all text-xs" :data-testid="`vector-parts-${r.g.name}`">
                <span class="text-base-content/60">{{ t('edit.vector.sentTogether') }}</span>{{ partNames(r.g).join(t('common.listSep')) || t('edit.vector.none') }}<span
                  v-if="!r.g.parts.prj" class="text-base-content/70">{{ t('edit.vector.noPrjUsingCoordinateSystem') }}</span>
              </p>
              <p v-if="r.g.error" class="ms-6 mt-1 text-xs text-error" :data-testid="`vector-error-${r.g.name}`">{{ r.g.error }}</p>
              <p v-if="r.run?.status === 'hash'" class="ms-6 mt-1 text-xs font-semibold" data-testid="vector-progress">{{ t('edit.vector.computingSha256', { pct: r.run.pct ?? 0 }) }}</p>
              <p v-if="r.run?.status === 'run'" class="ms-6 mt-1 text-xs font-semibold" data-testid="vector-progress">{{ t('edit.vector.uploadingConverting') }}</p>
              <p v-if="r.run?.status === 'match'" class="ms-6 mt-1 text-xs font-semibold" data-testid="vector-progress">{{ t('edit.vector.checkingSavedGeoreferenceFiles') }}</p>
              <p v-if="r.run?.status === 'fail'" class="ms-6 mt-1 text-xs text-error" role="alert" :data-testid="`vector-fail-${r.g.name}`">{{ r.run.error }}</p>
            </li>
          </ul>
          <p v-if="pairing.leftovers.length" class="text-xs text-base-content/70" data-testid="vector-leftovers">
            {{ t('edit.vector.filesNotMatchedShpBase', { f: pairing.leftovers.map((f) => f.name).join(t('common.listSep')) }) }}
          </p>
          <p v-if="pairing.ignored.length" class="text-xs text-base-content/70" data-testid="vector-ignored">
            {{ t('edit.vector.notRead') }}<template v-for="(x, i) in pairing.ignored" :key="x.file.name">{{ i ? t('common.listSep') : '' }}{{ x.file.name }}{{ t('common.paren', { text: x.reason }) }}</template>
          </p>
        </div>

        <div class="flex flex-col gap-1 text-xs">
          <div class="flex flex-wrap items-center gap-x-4 gap-y-1">
            <label class="flex items-center gap-1">{{ t('edit.vector.coordinateSystemWhenFileDoes') }}
              <select v-model.number="srs" class="rounded border border-base-content/30 bg-base-100 px-1" :disabled="running" data-testid="vector-srs">
                <option v-for="o in SRS_OPTIONS" :key="o.value" :value="o.value">{{ o.label }}</option>
              </select>
            </label>
            <span class="flex items-center gap-1">
              <label class="flex items-center gap-1">{{ t('edit.vector.textEncoding') }}
                <select v-model="encoding" class="rounded border border-base-content/30 bg-base-100 px-1" :disabled="running" data-testid="vector-encoding">
                  <option v-for="o in ENCODING_OPTIONS" :key="o.value" :value="o.value">{{ o.label }}</option>
                </select>
              </label>
              <!-- 坐標系統與編碼的說明收進說明鈕（使用者 2026-11-24） -->
              <HelpNote :title="t('edit.vector.srsEncodingHelp')" testid="vector-srs">
                <p>{{ t('edit.vector.helpSrs') }}</p>
                <p>{{ t('edit.vector.helpEncoding') }}</p>
                <p>{{ t('edit.vector.helpLocal') }}</p>
              </HelpNote>
            </span>
          </div>
        </div>

        <div class="flex justify-end gap-2">
          <button type="button" class="rounded border border-base-content/30 px-3 py-1" :disabled="running" @click="emit('close')">
            {{ rows.some((r) => r.run) ? t('common.close') : t('common.cancel') }}
          </button>
          <button type="button" class="btn-solid rounded px-3 py-1" :disabled="!toLoad.length || running" data-testid="vector-ok" @click="run">
            {{ toLoad.length > 1 ? t('edit.vector.readFiles', { n: toLoad.length }) : t('edit.refImage.ok') }}
          </button>
        </div>
      </div>
    </div>
  </Teleport>
</template>
