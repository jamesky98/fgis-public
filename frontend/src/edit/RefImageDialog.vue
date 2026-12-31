<script setup lang="ts">
// 載入影像對話窗（開發期程第 4 項 3a；決策紀錄第 35 條 2026-11-18 補充「一次選齊、自動配對」）：
// 拖曳區（也可以點選、一次選多個）與選資料夾；影像、世界檔、prj 依主檔名自動配對（refImage.ts 的 pairFiles），
// 一張影像一列，可補選世界檔、prj；按確定依序讀勾選的，讀好的一張張放進臨時圖層，全部成功就關閉，有失敗的留在對話窗。
// 建立金字塔要等實際檔案實測後開放（第 35 條「開工前要實測的項目」）。
import { t } from '@/shared/i18n'
import { computed, ref } from 'vue'
import {
  expectedWorldNames, IMAGE_ACCEPT, isTiffName, isTopLevel, pairFiles, PRJ_ACCEPT, sideMatches, STEP_NAMES, WORLD_ACCEPT,
  checkSideFile, type ImageSrs, type LoadStep,
} from './refImage'
import { fileSrsOptions, type CrsChoices } from './crsOptions'
import { isFailure, loadRefImage, type GeorefRecord, type LoadFailure, type RefImage } from './refImageLoad'

/** lookup：查自己存過的定位檔（3b2；依 SHA-256，查到就照它放上主地圖） */
const props = defineProps<{ crs: CrsChoices; lookup?: (sha256: string) => Promise<GeorefRecord | null> }>()
const emit = defineEmits<{ close: []; loaded: [img: RefImage] }>()

const ALL_ACCEPT = [IMAGE_ACCEPT, WORLD_ACCEPT, PRJ_ACCEPT].join(',')
const key = (name: string) => name.toLowerCase()

/** 放進來的檔（同名的換成新的） */
const files = ref<File[]>([])
/** 每張影像勾不勾（鍵：小寫檔名） */
const checked = ref<Record<string, boolean>>({})
/** 在那一列［補選］的世界檔、prj（null＝使用者拿掉；沒有鍵＝用自動配對） */
const overrides = ref<Record<string, { world?: File | null; prj?: File | null }>>({})
type RowRun = { status: 'run' | 'ok' | 'fail'; step: LoadStep | null; progress: number | null; startedAt: number; failure?: LoadFailure }
const runs = ref<Record<string, RowRun>>({})
const srs = ref<ImageSrs>(props.crs.local)
const SRS_OPTIONS = fileSrsOptions(props.crs)
const folderName = ref<string | null>(null)
const dragging = ref(false)
const running = ref(false)
const now = ref(0)
const copied = ref<string | null>(null)
const pickNote = ref<string | null>(null)

function addFiles(list: File[], fromFolder: boolean) {
  const byName = new Map(files.value.map((f) => [key(f.name), f]))
  for (const f of list) {
    const k = key(f.name)
    if (!(k in checked.value) && isImageName(f.name)) checked.value[k] = !fromFolder
    if (byName.has(k)) delete runs.value[k]
    byName.set(k, f)
  }
  files.value = [...byName.values()]
}
const isImageName = (n: string) => IMAGE_ACCEPT.split(',').some((e) => n.toLowerCase().endsWith(e))

const pairing = computed(() => pairFiles(files.value))
const rows = computed(() => pairing.value.groups.map((g) => {
  const k = key(g.image.name)
  const o = overrides.value[k] ?? {}
  const world = o.world !== undefined ? o.world : g.world
  const prj = o.prj !== undefined ? o.prj : g.prj
  const worldWarn = world && ((o.world !== undefined && !sideMatches(g.image.name, world.name)) || (o.world === undefined && g.worldGuess))
  const prjWarn = prj && ((o.prj !== undefined && !sideMatches(g.image.name, prj.name)) || (o.prj === undefined && g.prjGuess))
  return { k, image: g.image, world, prj, worldWarn: !!worldWarn, prjWarn: !!prjWarn, checked: !!checked.value[k], run: runs.value[k] ?? null }
}))
const toLoad = computed(() => rows.value.filter((r) => r.checked && r.run?.status !== 'ok'))
const allChecked = computed(() => rows.value.length > 0 && rows.value.every((r) => r.checked || r.run?.status === 'ok'))
function setAll(v: boolean) {
  for (const r of rows.value) if (r.run?.status !== 'ok') checked.value[r.k] = v
}

function removeRow(k: string) {
  const r = rows.value.find((x) => x.k === k)
  if (!r) return
  // 這一列的世界檔、prj 沒有別張用時一起拿掉
  const others = rows.value.filter((x) => x.k !== k)
  const drop = new Set<File>([r.image])
  for (const s of [r.world, r.prj]) if (s && !others.some((x) => x.world === s || x.prj === s)) drop.add(s)
  files.value = files.value.filter((f) => !drop.has(f))
  delete checked.value[k]
  delete overrides.value[k]
  delete runs.value[k]
}

// ------------------------------------------------ 放檔：點選、拖曳、選資料夾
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

// ------------------------------------------------ 在某一列補選世界檔、prj
const sideInput = ref<HTMLInputElement | null>(null)
const sideTarget = ref<{ k: string; kind: 'world' | 'prj' } | null>(null)
function chooseSide(k: string, kind: 'world' | 'prj') {
  sideTarget.value = { k, kind }
  pickNote.value = null
  if (sideInput.value) {
    sideInput.value.accept = kind === 'world' ? WORLD_ACCEPT : PRJ_ACCEPT
    sideInput.value.click()
  }
}
function onSide(e: Event) {
  const input = e.target as HTMLInputElement
  const f = input.files?.[0]
  input.value = ''
  const side = sideTarget.value
  if (!f || !side) return
  const err = checkSideFile(f, side.kind)
  if (err) { pickNote.value = t('common.labeled', { label: f.name, text: err }); return }
  overrides.value[side.k] = { ...overrides.value[side.k], [side.kind]: f }
  delete runs.value[side.k]
}
function clearSide(k: string, kind: 'world' | 'prj') {
  overrides.value[k] = { ...overrides.value[k], [kind]: null }
  delete runs.value[k]
}

// ------------------------------------------------ 載入
const fmtSec = (s: number) => (s < 60 ? t('edit.refImage.s', { s: Math.round(s) }) : t('edit.refImage.minS', { s: Math.floor(s / 60), s2: Math.round(s % 60) }))
const STEPS = computed<LoadStep[]>(() => (props.lookup ? ['header', 'hash', 'match', 'layer'] : ['header', 'hash', 'layer']))
function etaOf(r: RowRun): string {
  const el = (now.value - r.startedAt) / 1000
  const p = r.progress
  const tail = p && p > 0.02 ? t('edit.refImage.aboutLeft', { p: fmtSec((el * (1 - p)) / p) }) : ''
  return p !== null ? t('edit.refImage.elapsed', { p: Math.round(p * 100), el: fmtSec(el), tail }) : ''
}

async function run() {
  if (running.value || !toLoad.value.length) return
  running.value = true
  now.value = performance.now()
  const timer = setInterval(() => (now.value = performance.now()), 500)
  const list = [...toLoad.value]
  let failed = 0
  try {
    for (const r of list) {
      const state: RowRun = { status: 'run', step: null, progress: null, startedAt: performance.now() }
      runs.value[r.k] = state
      try {
        const res = await loadRefImage({ image: r.image, world: r.world, prj: r.prj, srs: srs.value, lookup: props.lookup }, (s, p) => {
          const cur = runs.value[r.k]
          if (s !== cur.step) cur.startedAt = performance.now()
          cur.step = s
          cur.progress = p ?? null
        })
        if (isFailure(res)) {
          runs.value[r.k] = { ...runs.value[r.k], status: 'fail', failure: res }
          failed++
        } else {
          runs.value[r.k] = { ...runs.value[r.k], status: 'ok', step: null, progress: null }
          checked.value[r.k] = false
          emit('loaded', res)
        }
      } catch (e) {
        runs.value[r.k] = { ...runs.value[r.k], status: 'fail', failure: { error: (e as Error).message } }
        failed++
      }
    }
  } finally {
    clearInterval(timer)
    running.value = false
  }
  if (!failed) emit('close')
}

async function copy(k: string, text: string) {
  try {
    await navigator.clipboard.writeText(text)
    copied.value = k
    setTimeout(() => (copied.value = null), 1500)
  } catch {
    copied.value = null
  }
}
const mb = (n: number) => `${(n / 1024 / 1024).toFixed(1)} MB`
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="ref-image-title"
         data-testid="ref-image-dialog" @keydown.esc="!running && emit('close')">
      <div class="flex max-h-full w-full max-w-2xl flex-col gap-3 overflow-hidden rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl">
        <div class="flex items-center">
          <h2 id="ref-image-title" class="text-base font-semibold">{{ t('edit.layers.loadImage') }}</h2>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :disabled="running" :aria-label="t('common.close')"
                  data-testid="ref-image-close" @click="emit('close')">✕</button>
        </div>

        <!-- 拖曳區：影像、世界檔、prj 一起放；也可以點選或選資料夾 -->
        <div class="flex flex-col items-center gap-2 rounded border-2 border-dashed px-3 py-4 text-center"
             :class="dragging ? 'border-primary bg-primary/10' : 'border-base-content/30'" data-testid="ref-image-drop"
             @dragenter.prevent="dragging = true" @dragover.prevent="dragging = true" @dragleave.self="dragging = false" @drop.prevent="onDrop">
          <p>{{ t('edit.refImage.dragImageTogetherWorldFile') }} <b>{{ t('edit.refImage.allOnce') }}</b>{{ t('edit.refImage.intoHereYouCanAlso') }}</p>
          <div class="flex flex-wrap justify-center gap-2">
            <label class="inline-flex cursor-pointer items-center rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :class="{ 'pointer-events-none opacity-40': running }">
              {{ t('edit.refImage.chooseFiles') }}<input type="file" class="hidden" multiple :accept="ALL_ACCEPT" :disabled="running" data-testid="ref-image-file" @change="onPick" />
            </label>
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :disabled="running" data-testid="ref-image-folder" @click="pickFolder">{{ t('edit.refImage.chooseFolder') }}</button>
            <input ref="folderInput" type="file" class="hidden" webkitdirectory data-testid="ref-image-folder-input" @change="onFolderInput" />
          </div>
          <!-- 說明改成條列、實心圓點（使用者 2026-11-24，同讀入向量檔） -->
          <ul class="list-disc ps-5 text-start text-xs text-base-content/70" data-testid="ref-image-tips">
            <li>{{ t('edit.vector.tipCtrl') }}</li>
            <li>{{ t('edit.refImage.tipPair') }}</li>
            <li>{{ t('edit.refImage.tipFormats') }}</li>
          </ul>
        </div>
        <input ref="sideInput" type="file" class="hidden" data-testid="ref-side-file" @change="onSide" />

        <!-- 清單：一張影像一列 -->
        <div v-if="rows.length || pairing.leftovers.length || pairing.ignored.length" class="flex min-h-0 flex-1 flex-col gap-2 overflow-auto" data-testid="ref-image-list">
          <div v-if="rows.length" class="flex items-center gap-2 text-xs">
            <label class="flex items-center gap-1"><input type="checkbox" class="checkbox checkbox-xs" :checked="allChecked" :disabled="running"
                                                          data-testid="ref-image-all" @change="setAll(($event.target as HTMLInputElement).checked)" />{{ t('edit.refImage.selectAll') }}</label>
            <span class="text-base-content/60">{{ t('edit.refImage.images', { n: rows.length }) }}<template v-if="folderName">{{ t('edit.refImage.folder', { folderName }) }}</template>{{ t('edit.refImage.ticked', { n: toLoad.length }) }}</span>
          </div>
          <ul class="flex flex-col gap-2">
            <li v-for="r in rows" :key="r.k" class="rounded border p-2"
                :class="r.run?.status === 'fail' ? 'border-error' : r.run?.status === 'ok' ? 'border-success/60' : 'border-base-content/15'" :data-testid="`ref-row-${r.image.name}`">
              <div class="flex items-start gap-2">
                <input v-if="r.run?.status !== 'ok'" type="checkbox" class="checkbox checkbox-xs mt-0.5" :checked="r.checked" :disabled="running" :aria-label="t('edit.refImage.load', { image: r.image.name })"
                       :data-testid="`ref-check-${r.image.name}`" @change="checked[r.k] = ($event.target as HTMLInputElement).checked" />
                <span v-else class="w-4 text-success" :aria-label="t('edit.georefFiles.loaded')">✓</span>
                <span class="min-w-0 flex-1 break-all font-semibold">{{ r.image.name }}<span class="ms-1 font-normal text-base-content/60">{{ t('common.paren', { text: mb(r.image.size) }) }}</span></span>
                <button type="button" class="rounded px-1 text-xs text-base-content/60 hover:bg-base-content/10" :disabled="running" :aria-label="t('edit.refImage.removeList', { image: r.image.name })"
                        @click="removeRow(r.k)">✕</button>
              </div>
              <dl class="ms-6 mt-1 grid grid-cols-[auto_1fr] gap-x-2 gap-y-0.5 text-xs">
                <dt class="text-base-content/60">{{ t('edit.refImage.worldFile') }}</dt>
                <dd class="flex flex-wrap items-center gap-x-2" :data-testid="`ref-world-${r.image.name}`">
                  <template v-if="r.world"><span class="break-all">{{ r.world.name }}</span></template>
                  <span v-else class="text-base-content/70">{{ t('edit.refImage.noneLooking', { image: expectedWorldNames(r.image.name).join(t('edit.refImage.or')) }) }}<template v-if="isTiffName(r.image.name)">{{ t('edit.refImage.notNeededGeotiffEmbeddedCoordinates') }}</template></span>
                  <button v-if="r.run?.status !== 'ok'" type="button" class="underline" :disabled="running" @click="chooseSide(r.k, 'world')">{{ r.world ? t('edit.refImage.change') : t('edit.refImage.add') }}</button>
                  <button v-if="r.world && r.run?.status !== 'ok'" type="button" class="underline" :disabled="running" @click="clearSide(r.k, 'world')">{{ t('edit.refImage.notNeeded') }}</button>
                </dd>
                <dt class="text-base-content/60">prj</dt>
                <dd class="flex flex-wrap items-center gap-x-2" :data-testid="`ref-prj-${r.image.name}`">
                  <span v-if="r.prj" class="break-all">{{ r.prj.name }}</span>
                  <span v-else class="text-base-content/70">{{ t('edit.refImage.noneUseCoordinateSystemChosen') }}</span>
                  <button v-if="r.run?.status !== 'ok'" type="button" class="underline" :disabled="running" @click="chooseSide(r.k, 'prj')">{{ r.prj ? t('edit.refImage.change') : t('edit.refImage.add') }}</button>
                  <button v-if="r.prj && r.run?.status !== 'ok'" type="button" class="underline" :disabled="running" @click="clearSide(r.k, 'prj')">{{ t('edit.refImage.notNeeded') }}</button>
                </dd>
              </dl>
              <p v-if="r.worldWarn || r.prjWarn" class="ms-6 mt-1 w-fit rounded border border-warning bg-warning/15 px-1 text-xs text-base-content" :data-testid="`ref-warn-${r.image.name}`">
                {{ t('edit.refImage.fileNameDiffersImageYou', { Boolean: [r.worldWarn ? t('edit.worldFile') : '', r.prjWarn ? 'prj' : ''].filter(Boolean).join(t('common.listSep')) }) }}
              </p>

              <!-- 這一列的進度 -->
              <p v-if="r.run?.status === 'run'" class="ms-6 mt-1 flex flex-wrap items-center gap-2 text-xs" data-testid="ref-image-progress">
                <template v-for="s in STEPS" :key="s">
                  <span :class="s === r.run.step ? 'font-semibold' : STEPS.indexOf(s) < STEPS.indexOf(r.run.step ?? 'header') ? 'text-base-content/60' : 'text-base-content/40'">
                    {{ STEPS.indexOf(s) < STEPS.indexOf(r.run.step ?? 'header') ? '✓' : s === r.run.step ? '…' : '' }}{{ STEP_NAMES[s] }}
                  </span>
                </template>
                <template v-if="r.run.progress !== null">
                  <progress class="progress progress-primary h-2 w-24" :value="r.run.progress" max="1" />{{ etaOf(r.run) }}
                </template>
              </p>
              <!-- 這一列的錯誤 -->
              <div v-if="r.run?.status === 'fail' && r.run.failure" class="ms-6 mt-1 flex flex-col gap-1" role="alert" data-testid="ref-image-error">
                <p class="text-error">{{ r.run.failure.error }}</p>
                <template v-if="r.run.failure.command">
                  <p class="text-xs">{{ t('edit.refImage.runComputerGdalGdalComes') }}</p>
                  <div class="flex items-start gap-2">
                    <code class="min-w-0 flex-1 break-all rounded bg-base-content/10 px-2 py-1 text-xs" data-testid="ref-image-command">{{ r.run.failure.command }}</code>
                    <button type="button" class="shrink-0 rounded border border-base-content/30 px-2 text-xs" @click="copy(r.k, r.run.failure.command!)">{{ copied === r.k ? t('edit.refImage.copied') : t('edit.refImage.copy') }}</button>
                  </div>
                </template>
                <p v-if="r.run.failure.qgis" class="text-xs text-base-content/80">{{ r.run.failure.qgis }}</p>
              </div>
            </li>
          </ul>
          <p v-if="pairing.leftovers.length" class="text-xs text-base-content/70" data-testid="ref-leftovers">
            {{ t('edit.refImage.filesNotMatchedImageBase', { f: pairing.leftovers.map((f) => f.name).join(t('common.listSep')) }) }}
          </p>
          <p v-if="pairing.ignored.length" class="text-xs text-base-content/70" data-testid="ref-ignored">
            {{ t('edit.refImage.notLoaded') }}<template v-for="(x, i) in pairing.ignored" :key="x.file.name">{{ i ? t('common.listSep') : '' }}{{ x.file.name }}{{ t('common.paren', { text: x.reason }) }}</template>
          </p>
        </div>
        <p v-if="pickNote" class="text-xs text-error" role="alert">{{ pickNote }}</p>

        <div class="flex flex-wrap items-center gap-x-4 gap-y-1 text-xs">
          <label class="flex items-center gap-1">{{ t('edit.refImage.coordinateSystemWhenThereNo') }}
            <select v-model.number="srs" class="rounded border border-base-content/30 bg-base-100 px-1" :disabled="running" data-testid="ref-srs">
              <option v-for="o in SRS_OPTIONS" :key="o.value" :value="o.value">{{ o.label }}</option>
            </select>
          </label>
          <label class="flex items-center gap-1 text-base-content/50" :title="t('edit.refImage.buildTimeCacheSizeNeed')">
            <input type="checkbox" class="checkbox checkbox-xs" disabled data-testid="ref-pyramid" />{{ t('edit.refImage.buildPyramids') }}<span>{{ t('edit.refImage.availableAfterTesting') }}</span>
          </label>
        </div>

        <div class="flex justify-end gap-2">
          <button type="button" class="rounded border border-base-content/30 px-3 py-1" :disabled="running" @click="emit('close')">
            {{ rows.some((r) => r.run) ? t('common.close') : t('common.cancel') }}
          </button>
          <button type="button" class="btn-solid rounded px-3 py-1" :disabled="!toLoad.length || running" data-testid="ref-image-ok" @click="run">
            {{ toLoad.length > 1 ? t('edit.refImage.loadImages', { n: toLoad.length }) : t('edit.refImage.ok') }}
          </button>
        </div>
      </div>
    </div>
  </Teleport>
</template>
