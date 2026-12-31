// 對位模式的狀態（開發期程第 4 項 3b；決策紀錄第 35 條 2026-11-05 補充「介面」）：一張影像一個 session，
// 左邊的來源影像窗格（GeorefSource.vue）與右邊的控制點側邊欄（GeorefPanel.vue）共用；主地圖上的控制點標記與預覽圖層也在這裡管。
// 儲存：存進系統（自己的一份，3b2；呼叫的人給 store），也記在這次編輯的 RefImage.georef（呼叫的人寫回）。匯入交換檔見 importFrom。
// 3c2：對象也可以是向量檔（整個檔，georefVector.ts 的 VectorSubject）：方法是分段仿射、來源是平面坐標（y 向上）、預覽是虛線的向量、
// 執行後換掉圖層的幾何；控制點表、主地圖的標記、吸附、拖曳、預覽的開關與按住比對都共用。向量檔的定位檔（存進系統、交換檔）3c3 起同影像。
import { t } from '@/shared/i18n'
import { computed, effectScope, ref, shallowRef, watch, type Ref } from 'vue'
import type OlMap from 'ol/Map'
import type MapBrowserEvent from 'ol/MapBrowserEvent'
import Feature from 'ol/Feature'
import Point from 'ol/geom/Point'
import VectorLayer from 'ol/layer/Vector'
import VectorSource from 'ol/source/Vector'
import { markStyle } from './georefMark'
import { createMarkDrag, GCP_NO } from './georefDrag'
import { Circle, Fill, Stroke, Style } from 'ol/style'
import type { FeatureLike } from 'ol/Feature'
import type ImageLayer from 'ol/layer/Image'
import type ImageStatic from 'ol/source/ImageStatic'
import { ALIGN_METHOD_OPTIONS, analyze, analyzeVector, flipMessage, isComplete, VECTOR_METHOD_OPTIONS, type AlignMethod, type Analysis, type Gcp } from './georefTable'
import { registerWarp, warpedLayer } from './georefLayer'
import { convertPlane, localToMap, mapToLocal, planeCoversMap, planeSridAtMap, sridName } from '@/shared/map/localCoord'
import { alignedLayer, fileTransformOf, foldFailure, imageSrid } from './georefApply'
import { displayTime, evictedNote, type ParsedExchange } from './georefFile'
import type { GeorefRecord, RefImage } from './refImageLoad'
import { frameOf } from './pwaffine'
import type { Pt } from './georef'
import { meshFeatures, meshStyle } from './georefMesh'
import { transformedFeatures, type VectorSubject } from './georefVector'

export const RUN_STEPS = [
  { key: 'save', name: t('edit.georef.saveGeoreferenceFile'), detail: t('edit.georef.methodControlPointsStoredSystem') },
  { key: 'fit', name: t('edit.georef.computeTransformation'), detail: t('edit.georef.forwardPixelsMapInverse') },
  { key: 'fold', name: t('edit.georef.checkFolding'), detail: t('edit.georef.imageCheckedCellCell96') },
  { key: 'update', name: t('edit.georef.updateImageMainMap'), detail: '' },
] as const
/** 向量檔（3c2；3c3 起先存定位檔，同影像） */
export const RUN_STEPS_VECTOR = [
  { key: 'save', name: t('edit.georef.saveGeoreferenceFile'), detail: t('edit.georef.methodControlPointsReadOptions') },
  { key: 'fit', name: t('edit.georef.computeTransformation'), detail: t('edit.georef.piecewiseAffineTriangleMeshAffine') },
  { key: 'fold', name: t('edit.georef.checkFlips'), detail: t('edit.georef.orientationEachMeshTriangleMain') },
  { key: 'update', name: t('edit.georef.updateLayersMainMap'), detail: t('edit.georef.onlyVerticesTransformedSharedVertices') },
] as const
export type RunStepKey = (typeof RUN_STEPS)[number]['key']
export type RunState = { step: number; failedAt: number | null; error: { title: string; detail: string; note: string } | null; startedAt: number }
export type RunResult =
  | { kind: 'image'; srid: number; layer: ImageLayer<ImageStatic>; extent3857: number[]; record: GeorefRecord; url: string; method: AlignMethod }
  | { kind: 'vector'; srid: number; forward: (p: Pt) => Pt; inverse: (p: Pt) => Pt; method: AlignMethod; points: Gcp[]; record: GeorefRecord }

/** 存檔要送的內容（origin：匯入交換檔後第一次存時帶出處；沒帶＝不動） */
export type GeorefDraft = { method: AlignMethod; points: Gcp[]; srid: number; origin?: Record<string, unknown> }
/** 存進系統：成功回這次編輯的紀錄（savedAt 是系統的時間），失敗丟出錯誤 */
export type GeorefStore = (d: GeorefDraft) => Promise<GeorefRecord>

/** 控制點表點一列時主地圖要移到的中心（EPSG:3857）：那一點的目標點；沒有這一點或還沒有目標點是 null */
export function focusCenter(points: Gcp[], no: number, srid: number): number[] | null {
  const p = points.find((q) => q.no === no)
  return p && isComplete(p) ? localToMap([p.x, p.y], srid) : null
}

export type GeorefSession = ReturnType<typeof createGeorefSession>

/**
 * 主地圖點目標點時的吸附（2026-11-22）：給螢幕位置與地圖坐標（EPSG:3857），回傳吸附到的頂點；附近沒有回 null。
 * 吸哪些圖層由呼叫的人決定（編輯頁：圖層清單上吸附開著的圖層、臨時圖層、輔助點線，和編輯時同一套）
 */
export type SnapAt = (pixel: number[], coord: number[]) => number[] | null

/** 吸附到的位置的提示：青色圓圈（和畫線時吸附到垂足的提示同一個顏色），中心就是會記下的位置 */
/**
 * 預覽影像疊在哪一層（使用者 2026-11-22 選方案 B＋D）：圖磚（1～29）與編輯圖層（30～60）之上，控制點標記（70）、吸附提示（71）之下。
 * 原本和參考影像一樣在圖磚下面，被建物、地標範圍的填色蓋住（附圖：公園整片淺綠）。結束對位後的影像照舊回到圖磚下面（o.zIndex）
 */
export const PREVIEW_Z = 65
/** 預覽影像的透明度預設 40%：看得到影像，也透得出底下的圖徵框線 */
export const PREVIEW_TRANSPARENCY = 40

const SNAP_HINT = new Style({ image: new Circle({ radius: 7, stroke: new Stroke({ color: '#0b7285', width: 2.5 }) }) })

/** 向量檔預覽的樣式：檔案的顏色、虛線（決策紀錄第 35 條：預覽以虛線把轉換後的向量畫在主地圖） */
const previewStyles = new Map<string, Style>()
function vectorPreviewStyle(f: FeatureLike): Style {
  const c = (f.get('__color') as string | undefined) ?? '#c2255c'
  let st = previewStyles.get(c)
  if (!st) {
    st = new Style({
      stroke: new Stroke({ color: c, width: 2, lineDash: [6, 4] }),
      image: new Circle({ radius: 4, fill: new Fill({ color: c }), stroke: new Stroke({ color: '#ffffff', width: 1 }) }),
    })
    previewStyles.set(c, st)
  }
  return st
}

type SessionOptions = {
  image?: RefImage; vector?: VectorSubject; map: OlMap; outlierLimit: number; zIndex: number; url?: Ref<string | null>; store?: GeorefStore; snapAt?: SnapAt
}

/**
 * 對位模式的 session：裡面的 watch、computed 都收在自己的 effectScope，dispose 時一起停掉。
 * 呼叫的人在元件外（App.vue 的 async 函式）建立，沒有元件幫忙收；不停掉的話，結束後的 session 還會跟著共用的 url 重畫預覽
 * （2026-11-23 實測：放棄並結束後再按［對位］，主地圖出現上一次丟掉的控制點的預覽，側欄的控制點卻是空的）
 */
export function createGeorefSession(o: SessionOptions) {
  const scope = effectScope()
  const s = scope.run(() => buildSession(o))!
  return { ...s, dispose() { s.dispose(); scope.stop() } }
}

function buildSession(o: SessionOptions) {
  const img = o.image ?? null
  const vec = o.vector ?? null
  if (!img && !vec) throw new Error(t('edit.georef.georeferencingWorksImageVectorFile'))
  const kind: 'image' | 'vector' = img ? 'image' : 'vector'
  const title = img ? img.title : vec!.title
  const url = o.url ?? ref<string | null>(null)
  const size = img ? { width: img.width, height: img.height } : null
  /** 向量檔的來源點範圍：資料外框往外 10%（同虛擬控制點的外框） */
  const frame = vec ? frameOf(vec.box) : null
  const init = img ? img.georef : vec!.georef
  const points = ref<Gcp[]>(init ? init.points.map((p) => ({ ...p })) : [])
  /**
   * 目標點的平面坐標系統（決策紀錄第 1 條 F2）：存過的照紀錄；影像帶坐標的照它的位置；都沒有時由第一個目標點的位置決定
   * （pickSrid），在那之前先用地圖中心的。有了目標點就不再換
   */
  const centerSrid = () => planeSridAtMap(o.map.getView()?.getCenter() ?? [0, 0])
  const srid = ref<number>((img ? imageSrid(img, img.georef) : init?.points.some(isComplete) ? init.srid : null) ?? centerSrid())
  const fileT = img ? fileTransformOf(img.geoTransform, img.epsg, srid.value) : null
  const hasTarget = () => points.value.some(isComplete)
  function pickSrid(c?: number[]) {
    if (!fileT && !hasTarget()) srid.value = c ? planeSridAtMap(c) : centerSrid()
  }
  /** 這一點離其他控制點太遠、用不了同一個平面坐標系統：不收、說明 */
  function tooFar(c: number[]): boolean {
    if (planeCoversMap(srid.value, c)) return false
    message.value = { text: t('edit.georef.targetTooFar', { crs: sridName(srid.value) }), error: true }
    return true
  }
  // 有坐標的影像預設 TPS（加控制點修正；點不到 2 點時用檔案坐標），沒有坐標的也是 TPS（第 35 條）；向量檔只有分段仿射
  const defaultMethod: AlignMethod = vec ? 'pwaffine' : 'tps'
  const method = ref<AlignMethod>(init?.method ?? defaultMethod)
  const methodOptions = vec ? VECTOR_METHOD_OPTIONS : ALIGN_METHOD_OPTIONS.filter((m) => m.value !== 'file' || fileT)
  /** 顯示三角網（向量檔；預覽那一列的核選框） */
  const showMesh = ref(false)
  let nextNo = points.value.reduce((m, p) => Math.max(m, p.no), 0) + 1
  /** 點了來源、還沒點目標的那一點（號碼是下一號） */
  const pending = ref<{ no: number; col: number; row: number; srcFrom: Gcp['srcFrom'] } | null>(null)
  const picking = ref(true)
  const preview = ref(true)
  /** 預覽影像的透明度 0～100（側邊欄的拉桿；0＝不透明） */
  const previewTransparency = ref(PREVIEW_TRANSPARENCY)
  /** 按住比對（方案 D）：按住時預覽的顯示反過來（開著就暫時藏起來、關著就暫時顯示），放開還原 */
  const peek = ref(false)
  const previewShown = computed(() => preview.value !== peek.value)
  const previewOpacity = computed(() => 1 - Math.min(100, Math.max(0, previewTransparency.value)) / 100)
  const savedAt = ref<string | null>(init?.savedAt ?? null)
  // 同樣的數字換了坐標系統也算改過（匯入別人的交換檔）
  const snapOf = (m: AlignMethod, p: Gcp[], s: number) => JSON.stringify({ m, p, s: p.some(isComplete) ? s : 0 })
  const snap = () => snapOf(method.value, points.value, srid.value)
  const savedSnap = ref(init ? snapOf(init.method, init.points, init.srid) : snapOf(defaultMethod, [], 0))
  const dirty = computed(() => snap() !== savedSnap.value)
  /** 側邊欄上方的提示（主地圖點了但還沒點來源等） */
  const message = ref<{ text: string; error: boolean } | null>(null)
  /** 定位檔區的訊息（存檔失敗、匯入匯出的結果） */
  const fileMessage = ref<{ text: string; error: boolean } | null>(null)
  /** 控制點表選取中的點號（兩邊的標記亮顯；主地圖移到它，來源影像不動） */
  const selected = ref<number | null>(null)
  /** 主地圖點目標點、拖曳目標點時吸附到圖徵頂點（側邊欄可以關） */
  const snapOn = ref(true)

  const analysis = computed<Analysis>(() => (vec ? analyzeVector(points.value, o.outlierLimit, vec.box) : analyze(method.value, points.value, fileT, o.outlierLimit, size!)))

  // ---------------------------------------------------------------- 主地圖上的控制點標記
  const markSource = new VectorSource()
  const markLayer = new VectorLayer({ source: markSource, zIndex: 70 })
  o.map.addLayer(markLayer)
  function redrawMarks() {
    markSource.clear()
    for (const p of points.value) {
      if (!isComplete(p)) continue
      const f = new Feature(new Point(localToMap([p.x, p.y], srid.value)))
      f.set(GCP_NO, p.no)
      f.setStyle(markStyle(p.no, p.enabled ? 'on' : 'off', p.no === selected.value))
      markSource.addFeature(f)
    }
  }
  watch([points, selected, srid], redrawMarks, { deep: true, immediate: true })

  // 點選中主地圖的游標是十字
  const target = () => o.map.getTargetElement() as HTMLElement | null
  const restCursor = () => (picking.value ? 'crosshair' : '')
  watch(picking, () => { const t = target(); if (t) t.style.cursor = restCursor() }, { immediate: true })

  // ---------------------------------------------------------------- 吸附（主地圖）
  /** 吸附後的位置（EPSG:3857）；沒開、附近沒有頂點就是原位置 */
  function snapped(pixel: number[] | undefined, c: number[]): { c: number[]; hit: boolean } {
    const v = pixel && snapOn.value && o.snapAt ? o.snapAt(pixel, c) : null
    return v ? { c: v, hit: true } : { c, hit: false }
  }
  const hintSource = new VectorSource()
  const hintLayer = new VectorLayer({ source: hintSource, zIndex: 71, style: SNAP_HINT })
  o.map.addLayer(hintLayer)
  function showHint(c: number[] | null) {
    hintSource.clear()
    if (c) hintSource.addFeature(new Feature(new Point(c)))
  }
  /** 點選中游標移動：吸得到就畫提示 */
  const onMove = (e: MapBrowserEvent) => {
    if (e.dragging) return
    const r = picking.value ? snapped(e.pixel, e.coordinate) : null
    showHint(r?.hit ? r.c : null)
  }
  o.map.on('pointermove', onMove)
  watch([picking, snapOn], () => showHint(null))

  // 拖曳主地圖上的控制點：拖曳中吸附、提示，放開時寫回目標點（點選開或關都能拖）
  const drag = createMarkDrag({
    source: markSource,
    moving: (c, pixel) => { const r = snapped(pixel, c); showHint(r.hit ? r.c : null); return r.c },
    end: (no, c, pixel) => { showHint(null); moveTarget(no, c, pixel) },
    rest: restCursor,
  })
  o.map.addInteraction(drag)

  // ---------------------------------------------------------------- 預覽（主地圖上的影像換成目前的轉換）
  // 對位中原本的圖層先藏起來（有坐標的影像、向量檔不會疊兩份），結束時照「顯示」還原
  img?.layer?.setVisible(false)
  for (const l of vec?.layers ?? []) if (l.located) l.layer.setVisible(false)
  const previewLayer = shallowRef<ImageLayer<ImageStatic> | VectorLayer | null>(null)
  let timer: ReturnType<typeof setTimeout> | undefined
  function dropPreview() {
    if (previewLayer.value) {
      o.map.removeLayer(previewLayer.value)
      previewLayer.value.dispose()
      previewLayer.value = null
    }
  }
  function updatePreview() {
    clearTimeout(timer)
    timer = setTimeout(() => {
      dropPreview()
      const t = analysis.value.transform
      if (!t) return
      let layer: ImageLayer<ImageStatic> | VectorLayer
      if (vec) {
        // 向量檔：轉換後的向量，虛線、檔案的顏色
        const feats = vec.layers.flatMap((l) => {
          const fs = transformedFeatures(l, t.forward, srid.value)
          for (const f of fs) f.set('__color', l.color, true)
          return fs
        })
        layer = new VectorLayer({ source: new VectorSource({ features: feats }), zIndex: PREVIEW_Z, style: vectorPreviewStyle })
      } else {
        if (!url.value) return
        // 預覽關著也先做好（只是不顯示）：按住比對時要馬上出現，不能等重建
        const proj = registerWarp(img!.id, img!.width, img!.height, t, srid.value)
        layer = warpedLayer(url.value, img!.width, img!.height, proj, PREVIEW_Z)
      }
      layer.setOpacity(previewOpacity.value)
      layer.setVisible(previewShown.value)
      o.map.addLayer(layer)
      previewLayer.value = layer
    }, 150)
  }
  watch([analysis, url], updatePreview, { immediate: true })

  // ---------------------------------------------------------------- 三角網與虛擬控制點（向量檔，主地圖那一邊；標記之下）
  const meshSource = new VectorSource()
  const meshLayer = new VectorLayer({ source: meshSource, zIndex: 69, style: meshStyle })
  if (vec) {
    o.map.addLayer(meshLayer)
    watch([analysis, showMesh], () => {
      meshSource.clear()
      meshSource.addFeatures(meshFeatures(analysis.value.mesh, 'dst', (p) => localToMap(p, srid.value), showMesh.value))
    }, { immediate: true })
  }
  // 顯示、透明度只改圖層，不重建
  watch(previewShown, (v) => previewLayer.value?.setVisible(v))
  watch(previewOpacity, (v) => previewLayer.value?.setOpacity(v))

  // ---------------------------------------------------------------- 編輯控制點
  function addSource(col: number, row: number, from: Gcp['srcFrom'] = 'image') {
    pending.value = { no: pending.value?.no ?? nextNo, col, row, srcFrom: from }
    message.value = null
  }
  /** 主地圖點了（或輸入了）目標點：沒有待配對的來源點時回 false */
  function addTarget(x: number, y: number, from: Gcp['dstFrom'] = 'map'): boolean {
    const p = pending.value
    if (!p) {
      message.value = { text: t('edit.georef.firstClickSourceImageLeft'), error: true }
      return false
    }
    points.value = [...points.value, { no: p.no, col: p.col, row: p.row, x, y, enabled: true, srcFrom: p.srcFrom, dstFrom: from }]
    nextNo = p.no + 1
    pending.value = null
    message.value = null
    return true
  }
  const mm = (v: number) => Math.round(v * 1000) / 1000
  /** 主地圖上點的位置（EPSG:3857）當目標點；給了螢幕位置就吸附 */
  function addTargetAt(c: number[], pixel?: number[]): boolean {
    const at = snapped(pixel, c).c
    showHint(null)
    if (pending.value) {
      pickSrid(at)
      if (tooFar(at)) return false
    }
    const [x, y] = mapToLocal(at, srid.value)
    return addTarget(mm(x), mm(y), 'map')
  }
  /** 拖曳主地圖上的控制點放開：目標點改到那裡（給了螢幕位置就吸附），來源改成「主地圖」 */
  function moveTarget(no: number, c: number[], pixel?: number[]) {
    const at = snapped(pixel, c).c
    if (tooFar(at)) { redrawMarks(); return }
    const [x, y] = mapToLocal(at, srid.value)
    update(no, { x: mm(x), y: mm(y), dstFrom: 'map' })
  }
  /** 來源點在範圍內嗎：影像是像素（0～寬、0～高），向量檔是資料外框往外 10% */
  function inSource(col: number, row: number): boolean {
    if (frame) return col >= frame[0] && col <= frame[2] && row >= frame[1] && row <= frame[3]
    return col >= 0 && row >= 0 && col <= img!.width && row <= img!.height
  }
  /** 拖曳來源上的控制點放開：拖到範圍外面不改、回 false。影像存到 0.1 像素，向量檔存到 0.001（平面坐標） */
  function moveSource(no: number, col: number, row: number): boolean {
    if (!inSource(col, row)) {
      message.value = { text: vec ? t('edit.georef.draggedOutsideDataExtentControl') : t('edit.georef.draggedOutsideImageControlPoint'), error: true }
      return false
    }
    const r = vec ? mm : (v: number) => Math.round(v * 10) / 10
    update(no, { col: r(col), row: r(row), srcFrom: 'image' })
    message.value = null
    return true
  }
  /** 點了控制點表的一列：選取它，主地圖平移到它的目標點（縮放不變）；來源影像不動（使用者 2026-11-19） */
  function focus(no: number) {
    selected.value = no
    const c = focusCenter(points.value, no, srid.value)
    if (c) o.map.getView().animate({ center: c, duration: 250 })
  }
  function cancelPending() { pending.value = null }
  function update(no: number, patch: Partial<Gcp>) {
    points.value = points.value.map((p) => (p.no === no ? { ...p, ...patch } : p))
  }
  function remove(no: number) {
    points.value = points.value.filter((p) => p.no !== no)
    if (selected.value === no) selected.value = null
  }

  /** 匯入交換檔後還沒存過：下一次存檔帶上出處（交換檔的建立者、更新時間、檔名） */
  let importOrigin: Record<string, unknown> | null = null
  const saving = ref(false)
  /** 儲存：存進系統，成功回紀錄；失敗回 null（訊息在 message，表格維持「有未儲存的變更」） */
  async function save(): Promise<GeorefRecord | null> {
    if (saving.value) return null
    saving.value = true
    const sent = snap()   // 存的是按下去那一刻的內容：存檔途中又改了，存完仍算有未儲存的變更
    const draft: GeorefDraft = { method: method.value, points: points.value.map((p) => ({ ...p })), srid: srid.value, ...(importOrigin ? { origin: importOrigin } : {}) }
    try {
      if (!o.store) throw new Error(t('edit.georef.thereNoPlaceSave'))
      const r = await o.store(draft)
      savedSnap.value = sent
      savedAt.value = r.savedAt
      importOrigin = null
      // 超過每人保留的份數、自動刪掉舊的（0106）：說清楚刪了哪幾份
      const ev = evictedNote(r.evicted)
      if (ev) fileMessage.value = { text: t('edit.georef.saved2', { ev }), error: false }
      else if (fileMessage.value?.error) fileMessage.value = null
      return r
    } catch (e) {
      fileMessage.value = { text: t('edit.georef.georeferenceFileWasNotStored', { message: (e as Error).message }), error: true }
      return null
    } finally {
      saving.value = false
    }
  }

  /**
   * 匯入交換檔（比對與確認在畫面做完才呼叫）：replace＝換成檔裡的方法與控制點；merge＝檔裡的點接在後面重新編號、方法不變。
   * 不自動存：按［儲存］才存成自己的一份（第一次存時帶出處）
   */
  function importFrom(x: ParsedExchange, mode: 'replace' | 'merge') {
    // 坐標系統不同（F2）：影像帶坐標、或合併到已有的目標點時換成現在用的；否則照交換檔的
    const keep = !!fileT || (mode === 'merge' && hasTarget())
    const incoming = keep && x.srid !== srid.value
      ? x.points.map((p) => {
        if (!isComplete(p)) return { ...p }
        const [px, py] = convertPlane([p.x, p.y], x.srid, srid.value)
        return { ...p, x: mm(px), y: mm(py) }
      })
      : x.points.map((p) => ({ ...p }))
    if (keep && x.srid !== srid.value && x.points.some((p) => isComplete(p) && !planeCoversMap(srid.value, localToMap([p.x, p.y], x.srid)))) {
      fileMessage.value = { text: t('edit.georef.targetTooFar', { crs: sridName(srid.value) }), error: true }
      return
    }
    pending.value = null
    selected.value = null
    if (!keep) srid.value = x.srid
    if (mode === 'replace') {
      points.value = incoming
      method.value = x.method === 'file' && !fileT ? 'tps' : x.method
    } else {
      let next = points.value.reduce((m, p) => Math.max(m, p.no), 0) + 1
      points.value = [...points.value, ...incoming.map((p) => ({ ...p, no: next++ }))]
    }
    nextNo = points.value.reduce((m, p) => Math.max(m, p.no), 0) + 1
    importOrigin = { createdBy: x.createdBy, updatedAt: x.updatedAt, fileName: x.file.name, sha256: x.file.sha256 }
    const fileNote = mode === 'replace' && x.method === 'file' && !fileT ? t('edit.georef.methodFileFileCoordinatesBut') : ''
    const when = x.updatedAt && !Number.isNaN(Date.parse(x.updatedAt)) ? displayTime(new Date(x.updatedAt)) : t('edit.georef.timeUnknown')
    fileMessage.value = {
      text: t('edit.georef.pointsPressSaveKeepThem', { replace: mode === 'replace' ? t('edit.georef.imported') : t('edit.georef.merged'), n: x.points.length, createdBy: x.createdBy || t('edit.georef.creatorUnknown'), when, fileNote }),
      error: false,
    }
  }

  // ---------------------------------------------------------------- 執行對位：儲存 → 計算 → 翻摺 → 更新主地圖
  const run = ref<RunState | null>(null)
  const tick = () => new Promise((r) => setTimeout(r, 30))
  async function execute(onSave: (r: GeorefRecord) => void): Promise<RunResult | null> {
    run.value = { step: 0, failedAt: null, error: null, startedAt: Date.now() }
    const fail = (title: string, detail: string, note: string) => {
      run.value = { ...run.value!, failedAt: run.value!.step, error: { title, detail, note } }
      return null
    }
    if (vec) {
      // 向量檔：儲存 → 計算 → 翻面（擋下）→ 更新圖層（3c3 起同影像，先存定位檔）
      const rec = await save()
      if (!rec) return fail(t('edit.georef.georeferenceFileWasNotStored2'), fileMessage.value?.text ?? t('edit.georef.saveFailed'), t('edit.georef.layersMainMapWereNot'))
      onSave(rec)
      await tick()
      run.value = { ...run.value, step: 1 }
      await tick()
      const a = analysis.value
      if (!a.transform) return fail(t('edit.georef.noTransformationCanComputed'), a.error ?? a.countText, t('edit.georef.georeferenceFileWasSavedClose'))
      run.value = { ...run.value, step: 2 }
      await tick()
      if (a.fold?.folded) { const m = flipMessage(a); return fail(m.title, m.detail, t('edit.georef.georeferenceFileWasSavedClose2')) }
      run.value = { ...run.value, step: 3 }
      await tick()
      run.value = { ...run.value, step: 4 }
      return { kind: 'vector', srid: srid.value, forward: a.transform.forward, inverse: a.transform.inverse, method: method.value, points: points.value.map((p) => ({ ...p })), record: rec }
    }
    const im = img!
    const rec = await save()
    if (!rec) return fail(t('edit.georef.georeferenceFileWasNotStored2'), fileMessage.value?.text ?? t('edit.georef.saveFailed'), t('edit.georef.imageMainMapWasNot'))
    onSave(rec)
    await tick()
    run.value = { ...run.value, step: 1 }
    await tick()
    const a = analysis.value
    if (!a.transform) return fail(t('edit.georef.noTransformationCanComputed'), a.error ?? a.countText, t('edit.georef.georeferenceFileWasSavedClose'))
    run.value = { ...run.value, step: 2 }
    await tick()
    const fold = foldFailure(a.transform, points.value, im.width, im.height)
    if (fold) return fail(fold.title, fold.detail, t('edit.georef.georeferenceFileWasSavedClose3'))
    run.value = { ...run.value, step: 3 }
    await tick()
    if (!url.value) return fail(t('edit.georef.imageNotReadyYet'), t('edit.georef.sourceImageStillBeingDecoded2'), t('edit.georef.georeferenceFileWasSaved'))
    const { layer, extent3857 } = alignedLayer(im.id, url.value, im.width, im.height, a.transform, o.zIndex, srid.value)
    run.value = { ...run.value, step: 4 }
    return { kind: 'image', srid: srid.value, layer, extent3857, record: rec, url: url.value, method: a.methodUsed ?? method.value }
  }

  /** 結束對位模式：拿掉標記與預覽；原本的圖層照「顯示」還原（執行對位成功時呼叫的人換掉它） */
  function dispose() {
    clearTimeout(timer)
    dropPreview()
    o.map.removeLayer(markLayer)
    o.map.removeLayer(hintLayer)
    o.map.removeLayer(meshLayer)
    o.map.removeInteraction(drag)
    o.map.un('pointermove', onMove)
    const t = target()
    if (t) t.style.cursor = ''
    img?.layer?.setVisible(img.show)
    for (const l of vec?.layers ?? []) if (l.located) l.layer.setVisible(l.show)
  }

  return {
    kind, title, image: img, vector: vec, frame, fileT, srid, pickSrid, size, methodOptions, showMesh,
    runSteps: vec ? RUN_STEPS_VECTOR : RUN_STEPS,
    points, method, pending, picking, preview, previewTransparency, peek, previewShown, previewOpacity, savedAt, dirty, saving, message, fileMessage, analysis, run, url, selected, snapOn,
    canSnap: !!o.snapAt,
    addSource, addTarget, addTargetAt, moveTarget, moveSource, inSource, cancelPending, focus, update, remove, save, importFrom, execute, dispose,
  }
}
