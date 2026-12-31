<script setup lang="ts">
// 地圖編輯頁（決策紀錄第 9、17 條；編輯情境說明 1～10）。nginx 已擋下非編輯者（/edit/ 要編輯者以上）。
// 地圖底下是與瀏覽頁相同的圖磚；可編輯的資料另外從後端讀（含已歇業、版本號、關係），疊在上面。
// 儲存送整筆資料與編輯前讀到的版本號；規則（改名留舊名、刪除改歇業、同一個面不畫兩次…）在資料庫觸發器。
// OpenLayers 物件放在一般變數，不放進 Vue 的響應式（CLAUDE.md 第七節）。
import { dbName, locale, t } from '@/shared/i18n'
import { extraLayerDefs, layerVisibility } from '@/shared/map/layers'
import { computed, defineAsyncComponent, nextTick, onBeforeUnmount, onMounted, reactive, ref, shallowRef, watch } from 'vue'
import type OlMap from 'ol/Map'
import type Feature from 'ol/Feature'
import OlFeature from 'ol/Feature'
import Point from 'ol/geom/Point'
import LineString from 'ol/geom/LineString'
import type { Geometry as OlGeometry } from 'ol/geom'
import Collection from 'ol/Collection'
import VectorLayer from 'ol/layer/Vector'
import VectorSource from 'ol/source/Vector'
import { DoubleClickZoom, DragBox, Draw, Modify, Snap } from 'ol/interaction'
import { altKeyOnly, mouseActionButton, platformModifierKeyOnly, primaryAction, singleClick } from 'ol/events/condition'
import type MapBrowserEvent from 'ol/MapBrowserEvent'
import type { Coordinate } from 'ol/coordinate'
import { createEditingStyle } from 'ol/style/Style'
import { fromLonLat, toLonLat, transformExtent } from 'ol/proj'
import { Circle, Fill, Stroke, Style } from 'ol/style'
import MapView from '@/shared/components/MapView.vue'
import AppLogo from '@/shared/components/AppLogo.vue'
import SiteLinks from '@/shared/components/SiteLinks.vue'
import SearchBox from '@/shared/components/SearchBox.vue'
import { loadMapStyle, type MapStyleConfig } from '@/shared/map/mapStyle'
import { basemapDef, BASEMAPS, probeCrossOrigin, type BasemapKey } from '@/shared/map/basemap'
import { accountLabel, can, useAuth } from '@/shared/auth'
import { fetchOutline, geometryOutline } from '@/shared/map/outline'
import { outlineCache, overlapItems, withSharers, type OverlapItem, type OverlapRules } from '@/shared/map/overlap'
import { areaMergeText, pairBlocked, PAIR_NAME, unionPreview, type AreaMergeInfo, type PairKind, type PairMode } from './areaMerge'
import OverlapList from '@/shared/components/OverlapList.vue'
import FilterPanel from '@/shared/components/FilterPanel.vue'
import { useMapFilter } from '@/shared/map/useMapFilter'
import type { FilterItem } from '@/shared/map/filter'
import type { FilterCond } from '@/shared/map/filterMap'
import { hitStateText, parseIdQuery, searchFeatures, SearchError, targetZoom, type SearchHit, type SearchOptions } from '@/shared/map/search'
import {
  BUILDING, createEditApi, EditApiError, isLandmarkKind, LANDMARK, SITE,
  sameName, shapeShowAt, typeLabel, typeOrder, bareForm, bareInput, isWaterKind, TRANSPORT_AREA, TRANSPORT_LINE, WATER_AREA, WATER_LINE,
  type BareForm, type BareProps, type Shape as FeatureShape, type TypeOption, type EditOptions, type Kind,
  type ImportResult, type ImportSrs, type Relations, type GeorefSaved, type GeorefSummary,
  emptyGeneric, genericForm, genericInput, genericKind, isGenericKind, layerTypeChoices, parseGenericKind, DIM_NAME, ROLE_DIM,
  type Dim, type GenericForm, type GenericKind, type GenericProps, type GenericShapeProps,
  isSharedShape, type JunctionInfo, type SharedWith,
} from '@/shared/edit/api'
import { createEditLayers, EDIT_MAX_ZOOM, EDIT_MIN_ZOOM, fromGeoJSON, toGeoJSON, type EditLayers } from './editLayers'
import {
  closestSegment, coordsChanged, dropRepeatedVertices, extendSegment, insertOnEdges, linkKinds, mergeVertices, metersToMap, newVertices, ON_EDGE_EPS,
  pickMergeBase, snapToAnchors, vertices, type Coord,
} from './topology'
import { createHelperLayer } from './helperLayer'
import { outlinePolygons } from './outline'
import OlPolygon from 'ol/geom/Polygon'
import MultiPolygon from 'ol/geom/MultiPolygon'
import MultiLineString from 'ol/geom/MultiLineString'
import { addHole, addPart, partIndexAt, partsOf, removeHoleAt, removePartAt, shapeOf, type Part, type Result as PartResult, type Shape } from './parts'
import { addPath, cutAt, cutLine, joinLines, pathIndexAt, pathsOf, removePathAt, reversePathAt, type LineResult, type Path } from './lineParts'
import { reshapeParts, reshapePaths } from './reshape'
import { tempToSystem, type TempShapeMode } from './tempShape'
import { BLANK_ENCODING, blankKeyOf, blankResult, colorOf, farKm, importSummary, isCrossing, newBlankId, rowOf, rowsInBox, tempLayersOf, type TempLayer, type VectorFileInfo } from './vectorImport'
import { createEmpty, extend, intersects, isEmpty, type Extent } from 'ol/extent'
import { formatValue } from './vectorWork'
import { closestOnPath, currentTracePath, endTrace, isTracing, pulledAway } from './traceControl'
import { lastFixedVertex, PerpendicularSnap } from './perpSnap'
import { RegularShape, Text } from 'ol/style'
import { activeSrid, activeSridAtMap, formatLonLat, localToMap, mapToLocal, parseLatLon, parseLocal, planeSridAtMap, planeSridOf, sridLabel, sridName, utmChoices } from '@/shared/map/localCoord'
import { mapDistance } from '@/shared/map/geodesic'
import LocalCrsDialog from '@/shared/components/LocalCrsDialog.vue'
import type { CrsChoices } from './crsOptions'
import { applyGenericDefaults, checkSettings, effective, loadPrefs, savePrefs, type RowKey, type SettingKey, type SystemSettings } from './editSettings'
import { grabsTarget } from './modifyGuard'
import FeaturePanel, { type BasicFields } from './FeaturePanel.vue'
import ShapeOps from './ShapeOps.vue'
import ClassShapeTree, { type TypeChoice } from './ClassShapeTree.vue'
import { classRows, type ClassEntry, type ShapeKind } from './classTree'
import RelationTree from './RelationTree.vue'
import SensitiveMark from './SensitiveMark.vue'
import BareCreate from './BareCreate.vue'
import { relationRows, type GroupKey, type TreeRow } from './relationTree'
import LayerList from './LayerList.vue'
import AttrTable from './AttrTable.vue'
import AddFeatureDialog from './AddFeatureDialog.vue'
import AttrFieldsDialog from './AttrFieldsDialog.vue'
import AttrFillDialog from './AttrFillDialog.vue'
import VectorExportDialog from './VectorExportDialog.vue'
import FeatureImportDialog from './FeatureImportDialog.vue'
import { createFilterApi } from '@/shared/map/filter'
import FeatureExportDialog from './FeatureExportDialog.vue'
import { exportKeysOfRow } from './featureExport'
import WorkStoreDialog from './WorkStoreDialog.vue'
import BlankLayerDialog from './BlankLayerDialog.vue'
import { createAttrCtl } from './attrCtl'
import { createTempEdit, syncTempRows } from './tempEdit'
import { DYN_START } from './dynInput'
import TempEditOps from './TempEditOps.vue'
import TempAttrs from './TempAttrs.vue'
import ReviewPanel from './ReviewPanel.vue'
import { createReadGate, readKey } from './readGate'
import type { OverlayItem } from './reviewDiff'
import type { ReviewConflict } from '@/shared/edit/api'
import { deleteWork, loadWork, workKey, type RestoreItem, type WorkRecord } from './workStore'
import type { GeorefRecord, RefImage } from './refImageLoad'
import type { GeorefSession, GeorefStore, RunResult, SnapAt } from './georefSession'
import type { VectorGeoref, VectorSubject } from './georefVector'
import { spaceIsTyping } from './georefKeys'
import type { SourceImage } from './georefExport'
import { imageRowOf, REF_IMAGE_Z } from './refImage'
import { splitAt, splitByKey, SPLIT_DEFAULT } from './paneSplit'
import { autoTab, BUILTIN_GENERIC, canSelect, genericGroups, MAIN_GROUPS, PANEL_TABS, rowKeyOf, selectOrderOf, sidebarOpen, snapHelpersOn, snapKinds, tileOpacity, tileVisibility, transparencyOf, type PanelTab } from './layerPanel'
import { formFromClasses, patchesFrom, type AttrForm, type ClassAttrs } from '@/shared/attrs'
import LanguageMenu from '@/shared/components/LanguageMenu.vue'
import AccountMenu from '@/shared/components/AccountMenu.vue'
import HelpNote from '@/shared/components/HelpNote.vue'
import LoginDialog from '@/shared/components/LoginDialog.vue'
import AccountMailDialog from '@/shared/components/AccountMailDialog.vue'
import IdentityDialog from '@/shared/components/IdentityDialog.vue'
import { Download, Funnel, Map as MapIcon, Save, Undo2 } from '@lucide/vue'

// 參考影像的讀檔程式（geotiff.js、WebGL 圖層，約 400 KB）按［載入影像］才載入；這裡只能引用型別與 refImage.ts
const RefImageDialog = defineAsyncComponent(() => import('./RefImageDialog.vue'))
// 對位模式（3b）：按［對位］才載入
const GeorefSource = defineAsyncComponent(() => import('./GeorefSource.vue'))
const GeorefVectorSource = defineAsyncComponent(() => import('./GeorefVectorSource.vue'))
const GeorefPanel = defineAsyncComponent(() => import('./GeorefPanel.vue'))
const GeorefExportDialog = defineAsyncComponent(() => import('./GeorefExportDialog.vue'))
const GeorefFilesDialog = defineAsyncComponent(() => import('./GeorefFilesDialog.vue'))
const VectorImportDialog = defineAsyncComponent(() => import('./VectorImportDialog.vue'))

const api = createEditApi()
/** 整批匯入（0135）：匯入 API＋編輯頁的屬性欄位 API */
const importApi = { ...api, attrDefs: createFilterApi(true).attrDefs }
/** 匯入或撤銷後：重新讀畫面內的圖徵、晚一點重新整理圖磚（後端背景補做） */
function reloadAfterImport() {
  void reload()
  setTimeout(() => mapView.value?.refreshTiles(), 3000)
}
const auth = useAuth()
const { user } = auth
// 0122 一般編輯拆成四種（決策紀錄第 44 條第 17 節）：只決定畫面，真正的權限在後端與資料庫（edit.require_actor、api.export_begin）。
// 沒有 feat_edit：系統圖徵看得到、點得到屬性（唯讀）、可以吸附；沒有寫入的按鈕
const canFeatEdit = computed(() => can(user.value, 'feat_edit'))
const canFeatExport = computed(() => can(user.value, 'feat_export'))
const canTempEdit = computed(() => can(user.value, 'temp_edit'))
const canTempExport = computed(() => can(user.value, 'temp_export'))
const layerPerms = computed(() => ({
  tempUse: canTempEdit.value || canTempExport.value, tempEdit: canTempEdit.value, tempExport: canTempExport.value, featExport: canFeatExport.value, featEdit: canFeatEdit.value,
}))
/** 輔助點線：編輯臨時圖層或系統圖徵時都用得到 */
const canHelpers = computed(() => canTempEdit.value || canFeatEdit.value)
// 審查流程 R3（0137、0138；決策紀錄第 49 條第 7 節）：開關打開或有審查權限才有「審查」頁籤
const canReview = computed(() => can(user.value, 'review'))
const reviewEnabled = ref(false)
const reviewCount = ref(0)
const reviewPanel = ref<InstanceType<typeof ReviewPanel> | null>(null)
/** 草稿和正式資料衝突（P3，第 49 條第 15 點）：地圖上看到的是正式資料，要說清楚，否則像修改不見了 */
const reviewConflict = shallowRef<ReviewConflict | null>(null)
function openReviewTab() {
  rightOpen.value = true
  rightTab.value = 'review'
}
/** 移除或放棄了自己的修改：選取中的可能已經不存在，先收掉再重讀 */
function onReviewRemoved() {
  cancel()
  void reload()
}
const panelTabs = computed(() => PANEL_TABS.filter((x) => x.key !== 'review' || reviewEnabled.value || canReview.value))
/** 寫入系統圖徵的入口先問：沒有 feat_edit 就提示、不做 */
function needFeatEdit(): boolean {
  if (canFeatEdit.value) return true
  notice.value = { text: t('edit.perm.readOnly'), error: true }
  return false
}
function needTempEdit(): boolean {
  if (canTempEdit.value) return true
  notice.value = { text: t('edit.perm.noTempEdit'), error: true }
  return false
}

const mapStyle = shallowRef<MapStyleConfig>()
const options = shallowRef<EditOptions>({ types: [], statuses: [] })
const loadError = ref('')
// 底圖（使用者 2026-10-20：可切換灰階、彩色、正射影像、OSM）：各主機的 crossOrigin 在建立地圖前探測（basemap.ts）
const basemap = reactive<{
  crossOrigin: 'anonymous' | undefined; visible: boolean; key: BasemapKey; opacity: number; crossOrigins: Partial<Record<BasemapKey, 'anonymous' | undefined>>
}>({ crossOrigin: undefined, visible: true, key: 'emap_gray', opacity: 0.6, crossOrigins: {} })
/** 實際顯示的底圖：臺灣以外自動換成 OSM（MapView） */
const shownBasemap = ref<BasemapKey>('emap_gray')
const visible = reactive(layerVisibility({}))
const mapView = ref<InstanceType<typeof MapView>>()
const zoom = ref(0)
const showInactive = ref(false)
// 目前地圖畫面的網址 hash：「回到地圖瀏覽」帶著它，瀏覽頁停在剛編輯的地方（使用者要求）
const viewHash = ref(window.location.hash)

// 容許誤差：系統參數（0019，管理者改）＋個人的吸附設定（這台瀏覽器）。決策紀錄第 17 條補充「容許誤差與吸附」
const sys = shallowRef<SystemSettings | null>(null)
const prefs = reactive(loadPrefs())
// 圖層清單的顯示（左側；layerPanel.ts）：圖磚圖層、底圖在這裡先套；編輯圖層、輔助點線在地圖建好後套（applyLayerShow）
Object.assign(visible, tileVisibility(prefs))
basemap.visible = prefs.layerShow.basemap
applyBasemap()
/** 圖磚圖層的不透明度（圖層清單的透明度；layerPanel.ts） */
/**
 * 描圖（使用者 2026-11-24）：參考影像在主要圖層之下，描的時候按一下把主要圖層（圖磚、編輯圖層）統一調成很透明，影像透出來；再按一下回到各層原本的透明度。
 * 只在這次編輯（不存）；圖層清單上各列的透明度不動
 */
const tracing = ref(false)
/** 描圖時主要圖層統一的透明度（%；使用者 2026-11-24：「有時候 80% 太淡了」，可以調），記在這台瀏覽器 */
const TRACE_KEY = 'fgis.edit.traceTransparency'
function readTrace(): number {
  try {
    const n = Number(localStorage.getItem(TRACE_KEY))
    if (localStorage.getItem(TRACE_KEY) !== null && Number.isFinite(n) && n >= 0 && n <= 100) return n
  } catch {
    // 讀不到：用預設
  }
  return 80
}
const traceTransparency = ref(readTrace())
watch(traceTransparency, (v) => {
  try {
    localStorage.setItem(TRACE_KEY, String(v))
  } catch {
    // 存不了就算了（只是個人偏好）
  }
})
const traceOpacity = computed(() => 1 - traceTransparency.value / 100)
/** 編輯圖層（放大到能編輯時疊在圖磚上、可以點選的建物面、道路面…）顯示嗎（使用者 2026-11-24：要能關掉）；關掉時點不到系統圖徵 */
const editOverlayOn = ref(true)
// 沒有「編輯系統圖徵」（feat_edit）的帳號預設關掉（使用者 2026-11-29）：改不了系統圖徵，疊在圖磚上的編輯圖層只會擋住臨時圖層。
// 只在知道是誰登入的第一次決定，之後照使用者自己按的開關
let editOverlayDecided = false
watch(user, (u) => {
  if (editOverlayDecided || !u) return
  editOverlayDecided = true
  if (!can(u, 'feat_edit')) editOverlayOn.value = false
}, { immediate: true })
const tileOpacityNow = computed(() => {
  const o = tileOpacity(prefs)
  if (!tracing.value) return o
  return Object.fromEntries(Object.entries(o).map(([k, v]) => [k, Math.min(v, traceOpacity.value)])) as typeof o
})
function applyBasemap() {
  basemap.key = prefs.basemapKey
  basemap.opacity = 1 - transparencyOf(prefs, 'basemap', Math.round((1 - basemapDef(prefs.basemapKey).opacity) * 100)) / 100
}
// 側邊欄（使用者 2026-10-18：兩側都可收合）：按過就記住，沒按過時窄螢幕收起
const winWidth = ref(window.innerWidth)
const onResize = () => (winWidth.value = window.innerWidth)
window.addEventListener('resize', onResize)
onBeforeUnmount(() => window.removeEventListener('resize', onResize))
const leftOpen = computed({ get: () => sidebarOpen(prefs.leftOpen, winWidth.value), set: (v: boolean) => (prefs.leftOpen = v) })
const rightOpen = computed({ get: () => sidebarOpen(prefs.rightOpen, winWidth.value), set: (v: boolean) => (prefs.rightOpen = v) })
const snapPx = computed(() => (sys.value ? effective(sys.value['edit.snap_px'], prefs.snapPx) : 0))
/** 系統參數（公尺）換成所在位置的地圖長度 */
function tolAt(key: SettingKey, y: number): number {
  return metersToMap(sys.value![key].value, y)
}

onMounted(async () => {
  try {
    // 國土測繪中心與 OSM 是不同主機，各探測一次（同一台主機的底圖共用結果）
    const probes = Promise.all(BASEMAPS.map((b) => probeCrossOrigin(b.probeUrl)))
    const [style, corsList, opts] = await Promise.all([loadMapStyle(), probes, api.options(), auth.refresh()])
    basemap.crossOrigins = Object.fromEntries(BASEMAPS.map((b, i) => [b.key, corsList[i]]))
    basemap.crossOrigin = corsList[0]
    options.value = opts
    sys.value = checkSettings(opts.settings)
    mapStyle.value = style
  } catch (e) {
    loadError.value = e instanceof Error ? e.message : String(e)
  }
})

// ---------------------------------------------------------------- 地圖與編輯圖層
let map: OlMap | undefined
let layers: EditLayers | undefined
const draftSource = new VectorSource()
const draftLayer = new VectorLayer({
  source: draftSource,
  zIndex: 60,
  style: new Style({
    image: new Circle({ radius: 8, fill: new Fill({ color: '#ffffff' }), stroke: new Stroke({ color: '#d9480f', width: 3 }) }),
    stroke: new Stroke({ color: '#d9480f', width: 3 }),
    fill: new Fill({ color: 'rgba(217,72,15,0.12)' }),
  }),
})
// 審查流程 R3：草稿與待審批次的疊圖（新增綠、修改橘、結束紅虛線、改之前灰虛線；決策紀錄第 49 條第 7 節）
const reviewSource = new VectorSource()
const REVIEW_COLOR: Record<OverlayItem['mode'], string> = { added: '#2f9e44', modified: '#e8590c', ended: '#e03131', before: '#868e96' }
const reviewLayer = new VectorLayer({
  source: reviewSource,
  zIndex: 58,
  style: (f) => {
    const mode = f.get('mode') as OverlayItem['mode']
    const color = REVIEW_COLOR[mode]
    const dash = mode === 'before' || mode === 'ended' ? [6, 4] : undefined
    return new Style({
      image: new Circle({ radius: 7, fill: new Fill({ color: mode === 'before' || mode === 'ended' ? 'rgba(255,255,255,0.6)' : color }), stroke: new Stroke({ color, width: 2, lineDash: dash }) }),
      stroke: new Stroke({ color, width: mode === 'before' ? 2 : 3, lineDash: dash }),
      fill: new Fill({ color: mode === 'before' || mode === 'ended' ? 'rgba(134,142,150,0.08)' : `${color}26` }),
    })
  },
})
function setReviewOverlay(items: OverlayItem[] | null) {
  reviewSource.clear()
  if (!items?.length) return
  const fs = fromGeoJSON(items.map((o) => ({ type: 'Feature' as const, geometry: o.geometry, properties: { mode: o.mode, featureId: o.featureId } })))
  reviewSource.addFeatures(fs)
}
function reviewLocate([w, s, e, n]: [number, number, number, number]) {
  mapView.value?.focusOnExtent([w, s, e, n], (w + e) / 2, (s + n) / 2, EDIT_MIN_ZOOM)
}
// 輔助點、輔助線、量距離（只在這次編輯；見下方「聚合端點、輔助工具」）
const helpers = createHelperLayer()
helpers.source.on(['addfeature', 'removefeature', 'clear'], () => {
  helperCount.value = helpers.source.getFeatures().length
  resetSnaps()
})
let draw: Draw | undefined
let modify: Modify | undefined
let snaps: Snap[] = []
let loadSeq = 0
let moveTimer: ReturnType<typeof setTimeout> | undefined

watch(mapView, (mv) => {
  if (!mv || map) return
  map = mv.getMap()
  if (!map) return
  layers = createEditLayers((f) => mapFilter.dim(f))
  map.addLayer(draftLayer)
  map.addLayer(reviewLayer)
  map.addLayer(splitLayer)
  map.addLayer(lineToolLayer)
  map.addLayer(helpers.layer)
  map.addLayer(perpLayer)
  ensureGenericLayers()
  applyLayerShow()
  map.on('moveend', () => {
    clearTimeout(moveTimer)
    moveTimer = setTimeout(() => void reload(true), 300)
  })
  map.on('singleclick', (evt) => {
    lastClickShift = (evt.originalEvent as MouseEvent).shiftKey
    onMapClick(evt.pixel, evt.coordinate)
  })
  // 框選臨時圖層的圖徵（決策紀錄第 43 條）：Ctrl＋拖曳，或圖層標題列切到「選取」模式時直接拖曳（使用者 2026-11-25）。
  // 方向照 AutoCAD：由左往右拉＝整個在框內才選（實線框），由右往左拉＝框線碰到就選（虛線框）；Shift 加選
  const viewport = map.getViewport() as HTMLElement
  const wire = (box: DragBox, add: (e: { originalEvent?: Event } | null) => boolean) => {
    let start: number[] = [0, 0]
    box.on('boxstart', (e) => {
      start = e.coordinate
      viewport.classList.remove('fgis-crossing')
    })
    box.on('boxdrag', (e) => viewport.classList.toggle('fgis-crossing', isCrossing(start, e.coordinate)))
    box.on('boxend', (e) => {
      viewport.classList.remove('fgis-crossing')
      boxSelectTemps(box.getGeometry().getExtent(), isCrossing(start, e.coordinate), add(e.mapBrowserEvent))
    })
    map!.addInteraction(box)
  }
  attrBox = new DragBox({ condition: platformModifierKeyOnly, className: 'ol-box fgis-box' })
  wire(attrBox, () => false)
  attrBox.setActive(canBoxTemps())
  // 選取模式：拖曳由框選接手（DragBox 接手按下後擋掉後面的平移、Shift 框選放大，不用另外關掉它們）；
  // 正在畫、改形狀、用輔助工具或對位時不接手，照常平移
  boxTool = new DragBox({ condition: (e) => mapMode.value === 'select' && !mapToolBusy() && mouseActionButton(e), className: 'ol-box fgis-box' })
  wire(boxTool, (e) => !!(e?.originalEvent as MouseEvent | undefined)?.shiftKey)
  // 沿邊描繪中，游標拉離描繪的邊超過 40 px 就放開（traceControl.ts：OpenLayers 的描繪沒有距離上限，會一直黏在邊上）
  map.on('pointermove', (evt) => {
    const td = tempEdit.activeDraw()
    const d = draw ?? partDraw ?? td
    if (!d || (!td && !isShape(editKind.value)) || !isTracing(d)) return
    // 這個監聽在 Draw 之前執行：evt.coordinate 是滑鼠原本的位置。離「正在描的這一條」超過 40 px 就放開
    // （不是離任何建物：密集街廓裡 40 px 內幾乎都有別棟的邊，2026-10-12 NAS 實測從來不放開）
    const path = currentTracePath(d)
    const near = path && closestOnPath(path, evt.coordinate)
    if (near && pulledAway(evt.pixel, map!.getPixelFromCoordinate(near))) endTrace(d)
  })
  void reload()
})

// ---------------------------------------------------------------- 通用編輯（全面整合 U2；決策紀錄第 34 條）
// 後台新增的圖層（界線…）一個圖層一個群組，點、線、面各一列（使用者 2026-11-03）；種類是 x:圖層:點線面，選到的是點到的那個形狀。
// 水系 0077 起也走通用編輯（U4a）：編輯圖層是 water（線、面同一個圖層，共端點才會連動）；左側清單照舊是內建的「水系」群組。
// 建物 0080 起也是（U5b）：編輯圖層是 building；左側清單照舊是內建的「建物」群組。
// 地標 0083 起也是（U6b）：主點在 landmark_point、區塊在 landmark_area（同一筆的形狀在兩個圖層）；左側清單照舊是「地標點」「範圍與區塊」
// 交通 0085 起也是（開發期程第 9 項）：編輯圖層是 transport（同水系，線與面同一個圖層）；左側清單照舊是內建的「交通」群組
const extraDefs = computed(() => extraLayerDefs(mapStyle.value?.layers))
const extraGroups = computed(() => genericGroups(extraDefs.value, options.value.layerTypes))
// 內建圖層裡走通用編輯的（BUILTIN_GENERIC）與點選順序（selectOrderOf）在 layerPanel.ts
const genericKinds = computed(() => [...BUILTIN_GENERIC, ...extraGroups.value.flatMap((g) => g.rows.map((r) => r.key as GenericKind))])
/** 讀資料的圖層（每個圖層讀一次）：建物、水系、交通、地標點、地標範圍＋新圖層 */
const genericLayers = computed(() => ['building', 'water', 'transport', 'landmark_point', 'landmark_area', ...extraGroups.value.map((g) => g.key.slice(2))])
const BUILTIN_LAYER_NAME: Record<string, string> = { water: t('layers.water'), transport: t('layers.transport'), building: t('layers.building'), landmark_point: t('layers.landmarkPoint'), landmark_area: t('layers.landmarkPoint') }
const layerNameOf = (code: string) => BUILTIN_LAYER_NAME[code] ?? extraDefs.value.find((d) => d.code === code)?.name ?? code
/** 圖磚：新圖層有任何一列顯示就畫它的圖磚（MapView 的 extraVisible） */
const extraVisible = computed(() => Object.fromEntries(extraGroups.value.map((g) => [g.key.slice(2), g.rows.some((r) => prefs.layerShow[r.key])])))
/**
 * 疊放：新圖層的面在區塊之下、線在水系線之上、點在地標點之上（同一種形狀的新圖層都在同一層）；
 * 水系照原本的（面在最下面、線在建物上面：水系面 → 地標範圍 → 建物 → 交通 → 水系線 → 地標點，第 20 條補充）
 */
const GENERIC_Z: Record<Dim, number> = { area: 34, line: 46, point: 52 }
// 交通（0085）：照原本的疊放，面與線都在建物之上、水系線之下（第 20 條補充）
const BUILTIN_Z: Partial<Record<GenericKind, number>> = {
  [WATER_AREA]: 30, [SITE]: 35, [BUILDING]: 40, [TRANSPORT_AREA]: 42, [TRANSPORT_LINE]: 43, [WATER_LINE]: 45, [LANDMARK]: 50,
}
const zOf = (k: GenericKind) => BUILTIN_Z[k] ?? GENERIC_Z[parseGenericKind(k).dim]
function ensureGenericLayers() {
  if (!map || !layers) return
  for (const k of genericKinds.value) {
    const [layer, isNew] = layers.ensureGeneric(k, zOf(k))
    if (isNew) map.addLayer(layer)
  }
  applyLayerShow()
}
watch(extraGroups, (gs) => {
  applyGenericDefaults(prefs, gs.flatMap((g) => g.rows.map((r) => ({
    kind: r.key as GenericKind, defaultShow: extraDefs.value.find((d) => `x:${d.code}` === g.key)?.defaultOn ?? true,
  }))))
  ensureGenericLayers()
  void reload(true)
})
/** 新增的那一筆（先選分類再畫，使用者 2026-11-03）：選到的分類與它在這一種形狀用的角色 */
// ref（不是 shallowRef）：選單以 v-model 改 code，要觸發畫面更新（「在地圖上畫」按鈕才會變成可以按）
const genericPick = ref<{ kind: GenericKind; choices: { code: string; label: string; role: string }[]; code: string } | null>(null)
let genericNewRole: string | null = null

const tooFar = computed(() => zoom.value < EDIT_MIN_ZOOM)
/** 面的圖層（通用編輯的面：建物、水系面、區塊、新圖層的面）：改形狀、沿邊描繪、多塊與挖洞都用同一套 */
const isArea = (k: Kind | null | undefined): boolean => isGenericKind(k) && parseGenericKind(k).dim === 'area'
/** 線的圖層（通用編輯的線：水系線、新圖層的線）：改形狀、沿邊描繪同面；多段用加一段、刪一段 */
const isLine = (k: Kind | null | undefined): boolean => isGenericKind(k) && parseGenericKind(k).dim === 'line'
const isShape = (k: Kind | null | undefined): boolean => isArea(k) || isLine(k)

/** 正在編輯的圖徵：重讀時原物件留著（選取的那一筆、修改形狀時一起動的鄰棟） */
function editingFeatures(): Set<Feature<OlGeometry>> {
  const s = new Set<Feature<OlGeometry>>()
  if (selection.value) s.add(selection.value.feature)
  for (const n of neighbors) s.add(n.feature)
  for (const f of splitOriginals.keys()) s.add(f)   // 拆開中在頂點切斷過的線（還沒存）
  modifyFeatures?.forEach((f) => s.add(f))
  return s
}

/**
 * 讀目前範圍的可編輯資料。選取中也照常讀，只保留正在編輯的那幾筆（editingFeatures）。
 * 原本選取中完全不讀：2026-10-12 實測，選了一筆再把地圖移遠，那裡是空的，「合併另一筆…」點不到畫面外的重複點
 */
/** 形狀太多、只畫了靠近畫面中心那些的圖層（0143）：地圖左上提示，否則看起來像那裡本來就沒有資料 */
const tooMany = ref<{ layer: string; total: number }[]>([])
/** 地標的點與範圍分得出來（layerNameOf 兩個都是「地標」），名稱同圖層清單 */
const tooManyName = (code: string) => code === 'landmark_point' ? t('edit.layers.landmarkPoints') : code === 'landmark_area' ? t('edit.layers.extentsBlocks') : layerNameOf(code)
const readGate = createReadGate()
/** auto：地圖停下、圖層清單讀到時自動觸發的；和剛讀的完全一樣就不送（進頁面時同一個範圍會讀兩次） */
async function reload(auto = false) {
  if (!map || !layers) return
  const view = map.getView()
  if ((view.getZoom() ?? 0) < EDIT_MIN_ZOOM) {
    const keep = editingFeatures()
    for (const k of genericKinds.value) if (layers.sources[k]) layers.replace(k, [], keep)
    tooMany.value = []
    readGate.reset()
    return
  }
  // 範圍上限約 3 km（後端 MAX_BBOX_DEG）：畫面比這大時只讀中心附近
  let [w, s, e, n] = transformExtent(view.calculateExtent(map.getSize()), 'EPSG:3857', 'EPSG:4326')
  const half = 0.0149
  const cx = (w + e) / 2
  const cy = (s + n) / 2
  w = Math.max(w, cx - half); e = Math.min(e, cx + half); s = Math.max(s, cy - half); n = Math.min(n, cy + half)
  const gls = genericLayers.value
  if (!readGate.begin(readKey(gls, [w, s, e, n], showInactive.value), auto)) return
  const seq = ++loadSeq
  try {
    // 通用編輯（建物、水系、地標、新圖層）：全部圖層一次讀完（0143；分開讀時資料庫要重複找五次），依圖層與點線面分到各列
    const got = await api.listShapes(gls, [w, s, e, n], showInactive.value)
    if (seq !== loadSeq) return
    tooMany.value = got.truncated
    const byKind = new Map<string, typeof got.features>()
    for (const x of got.features) {
      const k = `${x.properties.layer}:${x.properties.dim}`
      const list = byKind.get(k)
      if (list) list.push(x)
      else byKind.set(k, [x])
    }
    ensureGenericLayers()
    const keep = editingFeatures()
    for (const k of genericKinds.value) {
      const { layer, dim } = parseGenericKind(k)
      if (gls.includes(layer) && layers.sources[k]) layers.replace(k, byKind.get(`${layer}:${dim}`) ?? [], keep)
    }
    if ((draw || partDraw) && isShape(editKind.value)) rebuildTraceSource()
    if (pendingSelect) {
      const p = pendingSelect
      if (pendingSeen.ref !== p) pendingSeen = { ref: p, at: Date.now() }
      // 以整筆的 id 找：選它的第一個形狀（地標先找主點：genericKinds 的順序是建物、水系、地標點、區塊）
      const f = 'feature' in p
        ? genericKinds.value
          .map((k) => layers!.sources[k]?.getFeatures().find((x) => Number(x.get('featureId')) === p.feature)).find(Boolean)
        : layers.sources[p.kind]?.getFeatureById(p.id)
      // 找到了才用掉：地圖還沒移過去時的那次重讀（例如自動打開「顯示歇業、已消失」觸發的）找不到，留給移過去之後那次；
      // 15 秒內都沒找到就放棄（2026-11-03 U2 部署實測：搜尋已消失的界線，移過去了卻沒選到）
      if (f || Date.now() - pendingSeen.at > 15000) pendingSelect = null
      if (f) select(f.get('__kind') as Kind, f as Feature<OlGeometry>)
    }
  } catch (e) {
    if (seq !== loadSeq) return
    readGate.reset()
    notice.value = { text: t('edit.couldNotLoadEditingData', { e: e instanceof Error ? e.message : e }), error: true }
    return
  }
  // 別人改了同一筆時，讀到的會變成正式資料而不報錯：移動後順便問草稿還在不在（存檔後「審查」分頁自己會重讀）
  if (auto && reviewCount.value) void reviewPanel.value?.checkConflict()
}
watch(showInactive, () => void reload())

// ---------------------------------------------------------------- 選取與表單
type Selection = {
  kind: Kind
  id: number | null // null＝新增中
  feature: Feature<OlGeometry>
  props: GenericShapeProps | null
  originalGeom: OlGeometry | null
}
const selection = shallowRef<Selection | null>(null)
// 通用編輯（全面整合 U2；水系 0077、建物 0080、地標 0083 起也是）：選的是形狀，屬性是整筆的，另外讀
const gnForm = ref<GenericForm>(emptyGeneric())
const genericFeat = shallowRef<GenericProps | null>(null)
const genericError = ref<string | null>(null)
let genericSeq = 0
async function loadGeneric(fid: number) {
  const seq = ++genericSeq
  genericFeat.value = null
  genericError.value = null
  try {
    const r = await api.getFeature(fid)
    if (seq !== genericSeq) return
    genericFeat.value = { ...r.properties, id: fid }
    gnForm.value = genericForm(genericFeat.value)
    initialForm.value = JSON.stringify(gnForm.value)
  } catch (e) {
    if (seq === genericSeq) genericError.value = t('edit.couldNotLoadAttributes', { e: e instanceof Error ? e.message : String(e) })
  }
}
/** 給選到的這一筆加的形狀（樹上的「＋ 增加面」；按儲存才存）：畫好的放在草稿圖層 */
const addDraft = shallowRef<{ feature: Feature<OlGeometry>; role: string } | null>(null)
function clearAddDraft() {
  if (addDraft.value && draftSource.hasFeature(addDraft.value.feature)) draftSource.removeFeature(addDraft.value.feature)
  addDraft.value = null
}
/** 選到的形狀是哪一筆的（分類屬性、關係、形狀樹都讀整筆的） */
function featureIdOf(sel: Pick<Selection, 'kind' | 'id' | 'feature'>): number | null {
  if (sel.id === null) return null
  return Number(sel.feature.get('featureId'))
}
const initialForm = ref('')
const geomDirty = ref(false)
/** 選到的中心線的單線標記（23-3；0085 起交通、水系都用）：不是中心線時 null；和讀到的不同就是有修改 */
const singleDraft = ref<boolean | null>(null)
const singleChanged = computed(() => {
  const p = selection.value?.props as GenericShapeProps | undefined
  return singleDraft.value !== null && !!p && singleDraft.value !== !!p.asShape
})
const editingShape = ref(false)
const confirmDelete = ref(false)
const busy = ref(false)
const notice = ref<{ text: string; error: boolean; conflict?: boolean } | null>(null)
/** 重讀後選回的那一筆；{ feature }＝通用編輯（水系、新圖層）以整筆的 id 找 */
let pendingSelect: { kind: Kind; id: number } | { feature: number } | null = null
/** 這個待選的是什麼時候開始等的（reload 找不到時留著，太久就放棄） */
let pendingSeen: { ref: unknown; at: number } = { ref: null, at: 0 }

// ---------------------------------------------------------------- 沒有幾何的圖徵（22-4c 第二步 c2，0071；決策紀錄第 32 條）
// 不在地圖上，不是 selection（selection 一定是地圖上的一個形狀）：另外一份狀態，面板共用第 1 區基本資料、第 2 區分類（沒有形狀）、
// 第 3 區關係；沒有形狀操作。搜尋（kind＝group）、關係樹的「顯示對象」、兩個新增入口選到它；地圖上畫成員的外框（0066）
const bare = shallowRef<BareProps | null>(null)
const brForm = ref<BareForm>({ name: '', shortName: '', typeCode: '', extraTypes: [], status: 'active', existFrom: null, existFromPrec: null, existTo: null, existToPrec: null })
/** 新增沒有形狀的圖徵的表單：child＝從關係「歸屬於」新增上級（新增的同時以 Group 收面板上那一筆） */
const bareNew = shallowRef<{ child: { id: number; version: number; name: string; typeCode: string | null } | null } | null>(null)
let bareSeq = 0
function showBare(p: BareProps, text?: string) {
  clearSelection()
  bare.value = p
  brForm.value = bareForm(p)
  initialForm.value = JSON.stringify(brForm.value)
  void loadAttrs(p.id)
  void loadRelations(p.id)
  const seq = ++bareSeq
  void fetchOutline(p.id).then((o) => {
    if (seq === bareSeq && bare.value?.id === p.id) mapView.value?.showOutline(o)
  }).catch(() => undefined)
  if (text) notice.value = { text, error: false }
}
/**
 * 讀一筆沒有幾何的圖徵並選它。focus：移到成員的範圍（關係樹的「顯示對象」；搜尋已經移過）。
 * quiet：找不到（已合併的讀不到）、或那一筆其實有形狀時不說話，回 false
 */
async function openBare(id: number, opts: { text?: string; focus?: boolean; quiet?: boolean } = {}): Promise<boolean> {
  try {
    const fr = await api.getFeature(id)
    // 0078 起讀的是通用的 edit.feature：有形狀的也讀得到，不是沒有幾何的就交給呼叫端
    if (!fr.properties.noGeom) return false
    showBare({ ...fr.properties, id: fr.id }, opts.text)
    if (opts.focus) {
      const at = await api.locate(id)
      if (at.bbox && at.lon != null && at.lat != null) mapView.value?.focusOnExtent(at.bbox, at.lon, at.lat, EDIT_MIN_ZOOM)
    }
    return true
  } catch (e) {
    if (opts.quiet && e instanceof EditApiError && e.status === 404) return false
    showError(e)
    return false
  }
}

/** 表單內容（比對有沒有改過） */
function formJson(): string {
  return JSON.stringify(gnForm.value)
}
const dirty = computed(() =>
  (!!selection.value && (geomDirty.value || singleChanged.value || !!addDraft.value || formJson() !== initialForm.value
    || (!!attrClasses.value && patchesFrom(attrClasses.value, attrForm.value).patches.length > 0) || occupantUnlink.value.size > 0))
  || (!!bare.value && (JSON.stringify(brForm.value) !== initialForm.value
    || (!!attrClasses.value && patchesFrom(attrClasses.value, attrForm.value).patches.length > 0))),
)

function select(kind: Kind, feature: Feature<OlGeometry>) {
  clsHighlight.value = null
  if (bare.value) {
    bare.value = null
    mapView.value?.clearMarker()   // 沒有幾何的圖徵畫的成員外框
  }
  bareNew.value = null
  if (splitting.value) cancelSplit()
  if (lineTool.value) stopLineTool()
  if (areaMerge.value) stopAreaMerge()
  stopEditing()
  restoreNeighbors()
  const props = feature.getProperties() as GenericShapeProps
  const id = Number(feature.getId())
  selection.value = { kind, id, feature, props, originalGeom: feature.getGeometry()?.clone() ?? null }
  gnForm.value = emptyGeneric()
  void loadGeneric(Number(feature.get('featureId')))
  initialForm.value = formJson()
  geomDirty.value = false
  singleDraft.value = props?.role === 'centerline' && id > 0 ? !!props.asShape : null
  confirmDelete.value = false
  // 樹上標出選到的這個形狀（a3：點區塊時面板是它的地標，樹上標出那個區塊；0083 起各種類一樣）
  clsHighlight.value = id
  anchorOutside.value = kind === SITE && anchorOutsideOf(Number(feature.get('featureId')), feature.getGeometry())
  layers?.select(kind, id)
  const fid = featureIdOf({ kind, id, feature })
  // 選的是形狀，分類屬性、形狀、關係讀整筆的
  void loadAttrs(fid)
  void loadShapes(fid)
  void loadRelations(fid)
}

// ---------------------------------------------------------------- 圖層清單（左側；使用者 2026-10-18）
/** 顯示的開關套到圖磚、編輯圖層、輔助點線、底圖；隱藏了正在用的吸附與選取，由 layerPanel 的規則擋（吸附在 watch(prefs) 重建） */
function applyLayerShow() {
  Object.assign(visible, tileVisibility(prefs))
  basemap.visible = prefs.layerShow.basemap
  helpers.layer.setVisible(prefs.layerShow.helpers)
  // 透明度（使用者 2026-10-20）：編輯圖層跟著同一列的圖磚
  const op = (k: Parameters<typeof transparencyOf>[1]) => 1 - transparencyOf(prefs, k) / 100
  helpers.layer.setOpacity(op('helpers'))
  // 通用編輯的圖層：建物、水系、地標照內建的列（building、water_area、water_line、landmark、landmark_area），新圖層的列代碼就是種類
  for (const [k, l] of layers?.generic ?? []) {
    l.setVisible(!!prefs.layerShow[rowKeyOf(k)] && editOverlayOn.value)
    l.setOpacity(tracing.value ? Math.min(op(rowKeyOf(k)), traceOpacity.value) : op(rowKeyOf(k)))
  }
  applyBasemap()
}
watch(() => ({ ...prefs.layerShow, ...prefs.layerTransparency, basemapKey: prefs.basemapKey }), applyLayerShow)
watch([tracing, editOverlayOn, traceTransparency], applyLayerShow)
function toggleEditOverlay() {
  editOverlayOn.value = !editOverlayOn.value
  if (!editOverlayOn.value) {
    closeOverlap()
    notice.value = { text: t('edit.layers.editOverlayOff'), error: false }
  }
}
// 收起右側時點選了圖徵：打開，否則看不到表單
watch(selection, (sel) => {
  if (sel && !rightOpen.value) rightOpen.value = true
})

// ---------------------------------------------------------------- 分類屬性（0043；決策紀錄第 20 條）
// 每一條分類路徑的欄位與值；面板的「儲存」先存改了的屬性，再存其他資料
const attrClasses = shallowRef<ClassAttrs[] | null>(null)
const attrForm = ref<AttrForm>({})
const attrLoading = ref(false)
const attrError = ref<string | null>(null)
let attrSeq = 0
async function loadAttrs(id: number | null) {
  const seq = ++attrSeq
  attrClasses.value = null
  attrForm.value = {}
  attrError.value = null
  attrLoading.value = false
  if (id === null) return
  attrLoading.value = true
  try {
    const c = await api.featureAttrs(id)
    if (seq !== attrSeq) return
    attrClasses.value = c
    attrForm.value = formFromClasses(c)
  } catch (e) {
    if (seq === attrSeq) attrError.value = t('edit.couldNotLoadAttributes', { e: e instanceof Error ? e.message : String(e) })
  } finally {
    if (seq === attrSeq) attrLoading.value = false
  }
}
/** 表單上改了分類還沒存：屬性的欄位還是舊分類的（新分類的欄位存檔後才有） */
const attrsTypesChanged = computed(() => {
  const sel = selection.value
  if (!sel || sel.id === null || !initialForm.value) return false
  const init = JSON.parse(initialForm.value) as Partial<GenericForm>
  const key = (t: string, extra: string[] | undefined) => [t, ...[...(extra ?? [])].sort()].join(',')
  const f = gnForm.value
  return key(f.typeCode, f.extraTypes) !== key(init.typeCode ?? '', init.extraTypes)
})
/** 存改了的屬性。格式不對：顯示錯誤、回 null（什麼都不存）；回傳存了幾個欄位 */
async function saveAttrs(id: number | null): Promise<number | null> {
  if (id === null || !attrClasses.value) return 0
  const { patches, errors } = patchesFrom(attrClasses.value, attrForm.value)
  if (errors.length) {
    notice.value = { text: t('edit.someAttributesHaveWrongFormat', { errors: errors.join(t('common.semi')) }), error: true }
    return null
  }
  for (const p of patches) await api.patchAttrs(id, p)
  if (patches.length) await loadAttrs(id)
  return patches.reduce((n, p) => n + Object.keys(p.values).length, 0)
}

function clearSelection() {
  if (splitting.value) cancelSplit()
  if (areaMerge.value) stopAreaMerge()
  stopEditing()
  restoreNeighbors()
  draftSource.clear()
  mapView.value?.clearMarker()   // 搜尋到的交通畫的外框（0066）
  selection.value = null
  singleDraft.value = null
  bare.value = null
  bareNew.value = null
  layers?.select(null, null)
  confirmDelete.value = false
  genericFeat.value = null
  clearAddDraft()
  void loadAttrs(null)
  void loadShapes(null)
  void loadRelations(null)
}

/**
 * 取消：放棄沒存的修改，回到什麼都沒選的狀態。頁籤上方的常駐列一直有這個按鈕（使用者 2026-10-19：測試時操作狀態丟失，
 * 選取沒了、圖形卻還停在修改中，屬性頁籤底下的取消跟著不見，沒辦法退出），所以要能從任何狀態收拾乾淨：
 * 畫到一半的、多塊工具、輔助工具、點選、合併確認、切斷都結束；選取已經不在時，畫面上的形狀可能是改到一半的，重讀一次
 */
function cancel() {
  const sel = selection.value
  const orphan = !sel && (editingShape.value || !!editKind.value || !!draw || !!modify || !!partDraw)
  if (draw) {
    endTrace(draw)
    draw.abortDrawing()
  }
  stopHelper()
  pick.value = null
  relPick.value = null
  relConfirm.value = null
  cutting.value = false
  genericPick.value = null
  if (sel && sel.id !== null && sel.originalGeom) sel.feature.setGeometry(sel.originalGeom.clone())
  restoreNeighbors()
  clearSelection()
  notice.value = orphan ? { text: t('edit.editingEndedUnsavedChangesWere'), error: false } : null
  if (orphan) void reload()
}

/** 一個形狀所屬那一筆的名稱（「冒煙大樓（#9101）」） */
function shapeOwnerName(f: Feature<OlGeometry>): string {
  const fid = Number(f.get('featureId'))
  const name = f.get('name') as string | null | undefined
  return name ? `${name}${t('common.paren', { text: `#${fid}` })}` : `#${fid}`
}
/** 建物（0080 起走通用編輯）：讀進來的是建物面，以圖徵 id 找它的第一個建物面 */
function buildingShapeOf(fid: number | null): Feature<OlGeometry> | undefined {
  if (fid === null) return undefined
  return layers?.sources[BUILDING]?.getFeatures().find((f) => Number(f.get('featureId')) === fid) as Feature<OlGeometry> | undefined
}
function buildingName(fid: number | null): string {
  if (fid === null) return ''
  const name = buildingShapeOf(fid)?.get('name') as string | null | undefined
  return name ? `${name}${t('common.paren', { text: `#${fid}` })}` : `#${fid}${buildingShapeOf(fid) ? '' : t('edit.notCurrentView')}`
}

/** 選到的是地標（主點或區塊；0083 起走通用編輯） */
const isLandmarkSel = computed(() => isLandmarkKind(selection.value?.kind))
/** 這一筆有區塊嗎（坐落於與區塊只能擇一，0082）：形狀樹讀到的，加上還沒存的新區塊 */
const hasSite = computed(() => (shapes.value ?? []).some((x) => x.role === 'site') || addDraft.value?.role === 'site')
// 建物名稱與坐落於它的地標同名（台、臺視為相同；只提示，決策紀錄第 27 條）。只看得到目前畫面上載入的建物
const sameNameBuilding = computed(() => {
  const bid = gnForm.value.locatedIn ?? null
  if (!isLandmarkSel.value || bid === null) return null
  const b = buildingShapeOf(bid)
  return b && sameName(b.get('name') as string | null, gnForm.value.name) ? buildingName(bid) : null
})
/** 建物：坐落於這棟、名稱相同的地標（關係樹讀到的住戶） */
const sameNameLandmarks = computed(() => {
  if (selection.value?.kind !== BUILDING || selection.value.id === null) return []
  const name = gnForm.value.name
  return (relations.value?.occupants ?? []).filter((o) => sameName(o.name, name)).map((o) => `${o.name}${t('common.paren', { text: `#${o.id}` })}`)
})

// ---------------------------------------------------------------- 統一面板（22-4a 第三步，0064；決策紀錄第 26 條「a3 的做法」）
// 通用編輯（建物、水系、地標、新圖層）同一個面板：第 1 區基本資料都一樣，種類不同的只有提醒、形狀操作與刪除的說法
const panelKind = computed<GenericKind | null>(() => {
  const k = selection.value?.kind
  return isGenericKind(k) ? k : null
})
/** 基本資料：直接改表單（同一個物件，按儲存時送出） */
const basicForm = computed<BasicFields>({
  get: () => gnForm.value,
  set: () => {},
})
/** 面板標題：圖層名稱（地標、建物、水系、界線…） */
const panelLabel = computed(() => {
  const k = panelKind.value
  return k ? layerNameOf(parseGenericKind(k).layer) : ''
})
const panelVersion = computed(() => (selection.value?.id == null ? null : genericFeat.value?.version ?? null))
const panelUpdatedBy = computed(() => (selection.value?.id == null ? null : genericFeat.value?.updatedBy ?? null))
const panelDeleteLabel = computed(() => {
  const sel = selection.value
  if (!sel || sel.id === null || basicForm.value.status !== 'active') return null
  // 結束時的狀態依主要分類（0074、0075；地標歇業，建物、水系是已消失）
  return genericFeat.value ? t('edit.confirmChangeWholeFeatureData', { inactive: genericFeat.value.endStatus === 'inactive' ? t('edit.closed') : t('edit.gone') }) : null
})
/** 基本資料底下的提醒（只提醒，不擋存檔）：原本在各面板裡 */
const panelNotes = computed(() => {
  const sel = selection.value
  const out: { key: string; text: string }[] = []
  if (isLandmarkSel.value) {
    if (sameNameBuilding.value) {
      out.push({ key: 'same-name', text: t('edit.buildingHasSameNameLandmark', { sameNameBuilding: sameNameBuilding.value }) })
    }
    const gf = genericFeat.value
    const lr = gf?.locatedReview
    if (gf && gnForm.value.locatedIn != null && gnForm.value.locatedIn === gf.locatedIn && (lr === 'auto' || lr === 'pending')) {
      out.push({ key: 'review', text: t('edit.locatedWasMatchedAutomaticallyNeeds') })
    }
    // 0046：地標的點在區塊外面只提醒，不擋
    if (sel?.kind === SITE && anchorOutside.value) out.push({ key: 'anchor-outside', text: t('edit.landmarkSPointOutsideBlock') })
  } else if (sel?.kind === BUILDING && sameNameLandmarks.value.length) {
    out.push({ key: 'same-name', text: t('edit.landmarksLocatedBuildingHaveSame', { sameNameLandmarks: sameNameLandmarks.value.join(t('common.listSep')) }) })
  }
  return out
})

// ---------------------------------------------------------------- 分類與形狀（22-4a 第二步，0063；屬性頁籤第 2 區）
// 主分類、次要分類、屬性跟著面板的表單（按儲存才存，同原本的選單與「分類屬性」）；形狀讀資料庫（edit.feature_shapes），選取、存檔後重讀。
// 「＋」只放現有的操作（地標加區塊）；加出入口、把形狀改到另一個分類底下在 22-4b（決策紀錄第 26 條「a2 的範圍」）
const shapes = shallowRef<FeatureShape[] | null>(null)
const shapesError = ref<string | null>(null)
const clsClosed = ref<Set<string>>(new Set())
let shapeSeq = 0
async function loadShapes(id: number | null) {
  const seq = ++shapeSeq
  shapes.value = null
  shapesError.value = null
  if (id === null) return
  try {
    const r = await api.shapes(id)
    if (seq === shapeSeq) shapes.value = r
  } catch (e) {
    if (seq === shapeSeq) shapesError.value = t('edit.couldNotLoadShapes', { e: e instanceof Error ? e.message : String(e) })
  }
}
/** 分類選單（依分類樹排；整理中的分類列出但不能選，0026） */
function choicesOf(list: TypeOption[]): TypeChoice[] {
  const byCode = new Map(list.map((t) => [t.code, t]))
  return typeOrder(list).map(({ code, depth }) => ({ code, label: typeLabel(list, code), depth, selectable: byCode.get(code)?.selectable !== false }))
}
const lmChoices = computed(() => choicesOf(options.value.types))
/** 水系的分類（0077 起在 layerTypes 裡；沒有幾何的圖徵也能選水系的分類） */
const wtChoices = computed(() => choicesOf((options.value.layerTypes ?? []).filter((t) => t.code === 'WTR' || t.code.startsWith('WTR.'))))
/** 分類允許的形狀角色（edit.options 的 roles，0063）；建物的分類 0080 起在 layerTypes（房屋型態的選單拿掉，編輯只用分類樹） */
function rolesOf(code: string): string[] {
  const o = options.value
  return o.types.find((t) => t.code === code)?.roles ?? o.layerTypes?.find((t) => t.code === code)?.roles ?? []
}
const clsEntries = computed<ClassEntry[]>(() => {
  const sel = selection.value
  if (!sel) return []
  const f = gnForm.value
  // 主分類一定有一列（還沒選時是空字串，那一列放選單；新增中就是這樣）
  return [
    { code: f.typeCode, label: '', isPrimary: true },
    ...f.extraTypes.filter((c) => c !== f.typeCode).map((code) => ({ code, label: '', isPrimary: false })),
  ]
})
const DIM_SHAPE: Record<Dim, ShapeKind> = { point: 'pt', line: 'ln', area: 'ar' }
/** 同一種形狀（點線面）有好幾個角色時先用哪一個：面先區塊（地標的棚架才是建物面）、點先主點 */
const ROLE_PREF = ['site', 'surface', 'footprint', 'centerline', 'anchor']
/**
 * 這一筆再加一個點、線、面時用哪一個角色（null＝不能加）：分類允許的、照 ROLE_PREF。
 * 出入口先不開放（使用者 2026-11-10）；主點最多一個（0082，資料庫也擋），已經有了就不列
 */
function addRoleFor(dim: Dim): string | null {
  const has = new Set((shapes.value ?? []).map((x) => x.role))
  const ok = rolesOf(gnForm.value.typeCode).filter((r) => ROLE_DIM[r] === dim && r !== 'entrance' && !(r === 'anchor' && has.has('anchor')))
  return ok.sort((a, b) => ROLE_PREF.indexOf(a) - ROLE_PREF.indexOf(b))[0] ?? null
}
/** 這個分類的這個角色畫在哪個編輯圖層（選單的 roleLayers，0083；地標的區塊不在主點那一層） */
function kindForRole(typeCode: string, role: string, fallbackLayer: string): GenericKind {
  const t = options.value.layerTypes?.find((x) => x.code === typeCode)
  return genericKind(t?.roleLayers?.[role] ?? t?.layer ?? fallbackLayer, ROLE_DIM[role])
}
const clsAdds = computed<Partial<Record<ShapeKind, string>>>(() => {
  const sel = selection.value
  // 分類允許的點、線、面都可以再加一個（同一角色可以有好幾個，0074、0077、0079、0082）
  if (!sel || sel.id === null || !gnForm.value.typeCode) return {}
  const out: Partial<Record<ShapeKind, string>> = {}
  for (const dim of ['point', 'line', 'area'] as Dim[]) {
    const r = addRoleFor(dim)
    if (r) out[DIM_SHAPE[dim]] = t('edit.add', { dim: r === 'site' ? t('edit.block') : DIM_NAME[dim] })
  }
  return out
})
/** 選到的形狀（樹上標出來；a3：點區塊時面板是它的地標，樹上標出那個區塊） */
const clsHighlight = ref<number | null>(null)
/** 最後一個形狀不能拿掉（資料庫也擋）；地標的主點不能拿掉（要換位置用修改） */
// 共用的面（0088，路口面）路口、道路兩邊都不能拿掉：要重切請刪除路口（資料庫 edit.check_not_shared 也擋）
const clsRemovable = (x: FeatureShape) => (shapes.value?.length ?? 0) > 1 && !(isLandmarkSel.value && x.role === 'anchor') && !isSharedShape(x)
const clsRows = computed(() => classRows({
  classes: clsEntries.value, roles: rolesOf, shapes: shapes.value, attrs: attrClasses.value, adds: clsAdds.value,
  closed: clsClosed.value, isNew: selection.value?.id === null, highlight: clsHighlight.value, removable: clsRemovable,
}))
// 主分類、次要分類、選單：依選到的種類接到那一種表單（a3 合成一個面板）
const clsPrimary = computed<string>({
  get: () => gnForm.value.typeCode,
  set: (v) => { gnForm.value.typeCode = v },
})
const clsExtras = computed<string[]>({
  get: () => gnForm.value.extraTypes,
  set: (v) => { gnForm.value.extraTypes = v },
})
/**
 * 分類選單：這一筆的圖層、同一個主要分類底下的（主分類不能換主要分類，使用者決定第 5 點）。
 * 圖層看分類的 layer（地標選到區塊時，分類仍在主點那一層 landmark_point）
 */
const genericChoices = computed(() => {
  const k = panelKind.value
  if (!isGenericKind(k)) return []
  const code = gnForm.value.typeCode || genericFeat.value?.typeCode || ''
  const main = code.split('.')[0]
  const home = (options.value.layerTypes ?? []).find((t) => t.code === code)?.layer ?? parseGenericKind(k).layer
  return choicesOf((options.value.layerTypes ?? []).filter((t) => t.layer === home && (!main || t.code.split('.')[0] === main)))
})
const clsChoices = genericChoices
/** 沒有幾何的圖徵（0071）：主分類在哪一個大類底下都可以（地標、水系；交通的路線等現有的照樣列出），建物不行 */
const bareChoices = computed<TypeChoice[]>(() => {
  const list = [...lmChoices.value, ...wtChoices.value]
  const cur = brForm.value.typeCode
  return cur && bare.value && !list.some((c) => c.code === cur) ? [{ code: cur, label: cur, depth: 0, selectable: true }, ...list] : list
})
const bareClsRows = computed(() => classRows({
  classes: [{ code: brForm.value.typeCode, label: '', isPrimary: true },
    ...brForm.value.extraTypes.filter((c) => c !== brForm.value.typeCode).map((code) => ({ code, label: '', isPrimary: false }))],
  roles: () => [], shapes: [], attrs: attrClasses.value, adds: {}, closed: clsClosed.value, isNew: false, highlight: null,
}))
const bareTypesChanged = computed(() => {
  if (!bare.value || !initialForm.value) return false
  const init = JSON.parse(initialForm.value) as BareForm
  const key = (t: string, extra: string[]) => [t, ...[...extra].sort()].join(',')
  return key(brForm.value.typeCode, brForm.value.extraTypes) !== key(init.typeCode, init.extraTypes)
})
/** 基本資料：直接改 brForm（同 basicForm） */
const bareBasic = computed<BasicFields>({ get: () => brForm.value, set: () => {} })
const bareNotes = computed(() => {
  const n = bare.value?.nMembers ?? 0
  return [{ key: 'members', text: n
    ? t('edit.hasNoShapeOwnMap', { n })
    : t('edit.noMembersYetUnderRelations') }]
})
async function createBareNow(name: string, typeCode: string) {
  const c = bareNew.value
  if (!c) return
  busy.value = true
  try {
    const saved = await api.createBare(name, typeCode, c.child ? { id: c.child.id, version: c.child.version } : undefined)
    bareNew.value = null
    if (c.child) {
      await refreshSelected(t('edit.addedNoShapeBelongs', { name, id: saved.id, child: c.child.name }))
      setTimeout(() => mapView.value?.refreshTiles(), 3000)   // 子圖徵晚 2 級出現（0058）
    } else {
      showBare({ ...saved.properties, id: saved.id }, t('edit.addedNoShapePressNext', { name, id: saved.id }))
      rightTab.value = 'attrs'
    }
  } catch (e) {
    showError(e)
  } finally {
    busy.value = false
  }
}
function clsRemove(x: FeatureShape) {
  if (!needFeatEdit()) return
  void removeGenericShape(x)
}
function toggleCls(key: string) {
  const s = new Set(clsClosed.value)
  if (s.has(key)) s.delete(key)
  else s.add(key)
  clsClosed.value = s
}
/** 能在樹裡直接改的形狀：選到的那個形狀（同一筆的另一個形狀按「顯示對象」選它，再改） */
function clsEditable(x: FeatureShape): boolean {
  const sel = selection.value
  return canFeatEdit.value && !!sel && sel.id !== null && x.geomId === sel.id
}
function clsEdit() {
  startModify()
}
function clsAdd(kind: ShapeKind) {
  if (!needFeatEdit()) return
  const dim = (Object.keys(DIM_SHAPE) as Dim[]).find((d) => DIM_SHAPE[d] === kind)
  if (dim) startAddShape(dim)
}
/** 顯示對象：移到形狀上的點（0086；原本是外接範圍中心，彎曲的路會落在形狀外）；同一筆的另一個形狀順便選它（要先存好這一筆） */
function clsShow(x: FeatureShape) {
  const sel = selection.value
  if (sel && x.geomId !== sel.id && ROLE_DIM[x.role]) {
    // 同一筆的另一個形狀，選它（要先存好這一筆）
    if (dirty.value) {
      notice.value = { text: t('edit.featureHasUnsavedChangesSave'), error: true }
      return
    }
    // 畫在哪一層照分類的 roleLayers（地標的主點、區塊在不同圖層，0083）
    const k = kindForRole(x.typeCode ?? gnForm.value.typeCode, x.role, parseGenericKind(sel.kind).layer)
    clearSelection()
    pendingSelect = { kind: k, id: x.geomId }
    const f = layers?.sources[k]?.getFeatureById(x.geomId)
    if (f) {
      pendingSelect = null
      select(k, f as Feature<OlGeometry>)
    }
  }
  const [lon, lat] = shapeShowAt(x)
  mapView.value?.focusOn(lon, lat, Math.max(EDIT_MIN_ZOOM, zoom.value))
}

// ---------------------------------------------------------------- 關係樹（22-4a 第一步，0061；屬性頁籤第 3 區）
// 坐落於（地標）跟著表單、按儲存才生效；建物的「坐落在這棟的」解除也是按儲存時一起存（使用者選）。
// Group 的加入、解除與標為重複、取消重複是另外的操作：先在地圖上點對象、按「確定」就存（要先存好其他修改）
const relations = shallowRef<Relations | null>(null)
const relLoading = ref(false)
const relError = ref<string | null>(null)
const relClosed = ref<Set<string>>(new Set())
/** 建物：待解除的住戶（地標 id；0080 起由通用的改基本資料一起送） */
const occupantUnlink = ref<Set<number>>(new Set())
/** 等在地圖上點對象：parent＝加父圖徵、child＝加子圖徵、keep＝標為重複時保留的那一筆 */
const relPick = ref<'parent' | 'child' | 'keep' | null>(null)
/** 等按「確定」的操作 */
const relConfirm = shallowRef<{ text: string; run: () => Promise<void> } | null>(null)
const REL_PICK_HINT = {
  parent: t('edit.clickFeatureMapWillParent'),
  child: t('edit.clickFeatureMapWillGo'),
  keep: t('edit.clickFeatureMapKeepOne'),
} as const
let relSeq = 0
async function loadRelations(id: number | null) {
  const seq = ++relSeq
  relations.value = null
  relError.value = null
  relLoading.value = false
  relPick.value = null
  relConfirm.value = null
  occupantUnlink.value = new Set()
  if (id === null) return
  relLoading.value = true
  try {
    const r = await api.relations(id)
    if (seq === relSeq) relations.value = r
  } catch (e) {
    if (seq === relSeq) relError.value = t('edit.couldNotLoadRelations', { e: e instanceof Error ? e.message : String(e) })
  } finally {
    if (seq === relSeq) relLoading.value = false
  }
}
const relRows = computed(() => {
  const r = relations.value
  if (!r) return []
  // 地標：坐落於跟著表單（按儲存才生效）；有區塊時不能坐落於（擇一，0082）
  const bid = gnForm.value.locatedIn ?? null
  const located = r.self.kind === 'landmark' && isLandmarkSel.value
    ? { mode: hasSite.value ? 'site' as const : bid !== null ? 'located_in' as const : 'none' as const, buildingId: bid, buildingName: bid !== null ? buildingName(bid) : '' }
    : null
  return relationRows({ relations: r, located, pendingUnlink: occupantUnlink.value, closed: relClosed.value })
})
const relPending = computed(() =>
  relConfirm.value ? { text: relConfirm.value.text, ready: true } : relPick.value ? { text: REL_PICK_HINT[relPick.value], ready: false } : null)
function toggleRel(key: string) {
  const s = new Set(relClosed.value)
  if (s.has(key)) s.delete(key)
  else s.add(key)
  relClosed.value = s
}
/** Group、重複要另外存：有沒存的修改時先擋（存了會讓版本號對不上） */
function relReady(): boolean {
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave2'), error: true }
    return false
  }
  return true
}
function onRelAdd(group: GroupKey) {
  if (!needFeatEdit()) return
  if (group === 'located') {
    // 坐落於與區塊只能擇一（0082；資料庫也擋）
    if (hasSite.value) {
      notice.value = { text: t('edit.featureUsesBlockExtentMake'), error: true }
      return
    }
    pick.value = 'building'
    return
  }
  if ((group === 'parents' || group === 'children') && relReady()) {
    relConfirm.value = null
    relPick.value = group === 'parents' ? 'parent' : 'child'
  }
}
function onRelUnlink(row: TreeRow) {
  if (!needFeatEdit()) return
  const it = row.item
  const self = relations.value?.self
  if (!it || !self) return
  if (row.group === 'located') {
    gnForm.value.locatedIn = null
    notice.value = { text: t('edit.locatedRemovedTakesEffectWhen'), error: false }
  } else if (row.group === 'occupants') {
    occupantUnlink.value = new Set([...occupantUnlink.value, it.id])
  } else if ((row.group === 'parents' || row.group === 'children') && relReady()) {
    const role = row.group === 'parents' ? 'parent' : 'child'
    relPick.value = null
    relConfirm.value = {
      text: row.group === 'parents' ? t('edit.removeNoLongerBelongs', { id: self.name ?? `#${self.id}`, id2: it.name ?? `#${it.id}` })
        : t('edit.removeNoLongerBelongs', { id: it.name ?? `#${it.id}`, id2: self.name ?? `#${self.id}` }),
      run: async () => {
        await api.setGroup(self.id, self.version, it.id, role, false)
        await refreshSelected(t('edit.groupRemoved'))
      },
    }
  }
}
function onRelAction(group: GroupKey) {
  if (!needFeatEdit()) return
  const self = relations.value?.self
  if (group === 'parents' && self && relReady()) {
    // 新增沒有形狀的上級（0070；使用者 2026-11-01 選）：預設分類照這一筆的主分類
    relPick.value = null
    relConfirm.value = null
    bareNew.value = { child: { id: self.id, version: self.version, name: self.name ?? `#${self.id}`, typeCode: self.typeCode } }
    return
  }
  if (group !== 'history' || !self || !relReady()) return
  if (self.status === 'duplicate') {
    relPick.value = null
    relConfirm.value = {
      text: t('edit.undoDuplicateChangeBackUse', { id: self.name ?? `#${self.id}` }),
      run: async () => {
        await api.unmarkDuplicate(self.id, self.version)
        await refreshSelected(t('edit.duplicateUndoneBackUse'))
      },
    }
  } else {
    relConfirm.value = null
    relPick.value = 'keep'
  }
}
/** 在地圖上點到的對象：水系的線、面以整筆水系的 id；區塊就是它的地標 */
function relPickClick(pixel: number[]) {
  const self = relations.value?.self
  const mode = relPick.value
  if (!self || !mode) return
  const f = selectOrder.value.map((k) => (canSelect(prefs, k) ? featureAt(pixel, k) : undefined)).find(Boolean)
  if (!f) {
    notice.value = { text: t('edit.thereNoFeatureThereSelect', { mode: REL_PICK_HINT[mode] }), error: true }
    return
  }
  const id = Number(f.get('featureId'))
  const name = (f.get('name') as string | null) ?? `#${id}`
  if (id === self.id) {
    notice.value = { text: t('edit.youClickedFeatureItselfClick'), error: true }
    return
  }
  const me = self.name ?? `#${self.id}`
  relPick.value = null
  notice.value = null
  relConfirm.value = mode === 'keep'
    ? { text: t('edit.markDuplicateDuplicateFeatureBecomes', { me, name }),
        run: async () => {
          await api.markDuplicate(self.id, self.version, id)
          clearSelection()
          await reload()
          notice.value = { text: t('edit.markedDuplicateDuplicateTickShow', { me, name }), error: false }
        } }
    : { text: mode === 'parent' ? t('edit.addGroupBelongs', { me, name }) : t('edit.addGroupBelongs2', { name, me }),
        run: async () => {
          await api.setGroup(self.id, self.version, id, mode, true)
          await refreshSelected(t('edit.addedGroup'))
        } }
}
async function confirmRel() {
  const c = relConfirm.value
  if (!c) return
  busy.value = true
  try {
    await c.run()
    relConfirm.value = null
    setTimeout(() => mapView.value?.refreshTiles(), 3000)
  } catch (e) {
    showError(e)
  } finally {
    busy.value = false
  }
}
function cancelRel() {
  relPick.value = null
  relConfirm.value = null
  notice.value = null
}
/** Group、重複改了這一筆的版本號：重讀這一筆（關係樹跟著重讀） */
async function refreshSelected(text: string) {
  if (bare.value) {
    await openBare(bare.value.id, { text })
    return
  }
  const sel = selection.value
  if (!sel || sel.id === null) return
  const fresh = await api.getShape(sel.id, featureIdOf(sel)!)
  const f = layers!.upsert(sel.kind, fresh) as Feature<OlGeometry>
  select(sel.kind, f)
  notice.value = { text, error: false }
}
/** 顯示對象：移過去並選它（0085 起交通也可以） */
async function showRelItem(row: TreeRow) {
  const it = row.item
  if (!it) return
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave3'), error: true }
    return
  }
  // 沒有幾何的圖徵（0071）：選它、移到成員的範圍
  if (await openBare(it.id, { focus: true, quiet: true, text: t('edit.selectedNoShapeMapShows', { id: it.name ?? `#${it.id}` }) })) return
  // 通用編輯（建物、水系、地標、新圖層；全面整合 U2～U6b）：移過去、選它的第一個形狀
  if (it.typeCode && (options.value.layerTypes ?? []).some((t) => t.code === it.typeCode)) {
    try {
      const at = await api.locate(it.id)
      if (at.lon != null && at.lat != null) {
        clearSelection()
        pendingSelect = { feature: it.id }
        // 不是使用中的（重複、已合併、歇業）預設不載入：打開「顯示歇業、已消失」才選得到
        if (it.status !== 'active' && !showInactive.value) showInactive.value = true
        if (at.bbox) mapView.value?.focusOnExtent(at.bbox, at.lon, at.lat, EDIT_MIN_ZOOM)
        else mapView.value?.focusOn(at.lon, at.lat, Math.max(EDIT_MIN_ZOOM, zoom.value))
        // 地圖沒有移動（已經在那裡）時不會重讀：主動讀一次
        void reload()
        notice.value = { text: t('edit.moved', { id: it.name ?? `#${it.id}` }), error: false }
        return
      }
    } catch (e) {
      showError(e)
      return
    }
  }
  notice.value = { text: t('edit.kindCannotEditedEditingPage', { id: it.name ?? `#${it.id}`, typeName: dbName('types', it.typeCode, it.typeName) ?? t('edit.anotherLayer') }), error: false }
}

// ---------------------------------------------------------------- 篩選（0091，決策紀錄第 37 條）：搜尋框旁的［篩選］打開
// 編輯頁可以篩狀態、列出地圖上看不到的；選一筆照關係樹的「顯示對象」：移過去選它（不是使用中的打開「顯示歇業、已消失」），沒有形狀的打開它
const filterOpen = ref(false)
// 面板第一次打開才建立，之後關掉只是藏起來（v-show）：條件與結果留著，「地圖只顯示符合的」關掉面板仍有效
const filterMounted = ref(false)
const filterPanel = ref<InstanceType<typeof FilterPanel>>()
function openFilter() {
  filterOpen.value = true
  if (filterMounted.value) filterPanel.value?.reshow()
  filterMounted.value = true
}
// 第二期（0092，使用者 2026-11-15）：地圖只顯示符合的——不符合的淡化（圖磚與編輯的圖層）、符合的畫小圓點。
// 停用／歇業等本來就不在圖磚上：只有小圓點（放大到編輯的級數、打開「顯示歇業、已消失」才看得到形狀）
const mapFilter = useMapFilter(true, {
  getViewBox: () => mapView.value?.getViewBox(),
  apply: (m) => {
    mapView.value?.setFilterMatch(m)
    layers?.redraw()
  },
})
// ---------------------------------------------------------------- 系統圖徵匯出（開發期程第 12 項；使用者 2026-11-25）
// 篩選結果（篩選面板的［匯出］：最後一次篩選的條件）、目前畫面內全部（主要圖層功能列：顯示中的圖層；打開「顯示歇業、已消失」時含那些狀態）
const featureExportReq = ref<{ scope: 'filter' | 'view'; cond: FilterCond; bbox: [number, number, number, number] | null; layers: string[] | null } | null>(null)
const extraLayerNames = computed(() => Object.fromEntries(extraDefs.value.map((d) => [d.code, d.name])))
function openFeatureExport(scope: 'filter' | 'view') {
  if (scope === 'filter') {
    const cond = mapFilter.applied.value
    if (!cond) return
    featureExportReq.value = { scope, cond, bbox: null, layers: null }
    return
  }
  const bbox = mapView.value?.getViewBox()
  if (!bbox) return
  const rows = [...MAIN_GROUPS, ...extraGroups.value].flatMap((g) => g.rows).filter((r) => prefs.layerShow[r.key])
  const layers = [...new Set(rows.flatMap((r) => exportKeysOfRow(r.key)))]
  const statuses = showInactive.value ? options.value.statuses.map((x) => x.code).filter((c) => c !== 'merged') : []
  featureExportReq.value = { scope, cond: { types: [], towns: [], villages: [], statuses, levels: [], attrType: null, attrs: [] }, bbox, layers }
}

function filterView() {
  const b = mapView.value?.getViewBox()
  const c = mapView.value?.getCenterLonLat()
  return b && c ? { bbox: b, center: c } : null
}
function onFilterResults(items: FilterItem[], active: number | null, offset: number) {
  mapView.value?.showFilterPoints(items.flatMap((i, k) => (i.lon != null && i.lat != null
    ? [{ lon: i.lon, lat: i.lat, n: offset + k + 1, active: i.id === active }] : [])))
}
async function onFilterChoose(i: FilterItem) {
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave3'), error: true }
    return
  }
  if (i.lon == null || i.lat == null) {
    await openBare(i.id, { focus: true, quiet: true, text: t('edit.selectedNoShapeMapShows', { id: i.name ?? `#${i.id}` }) })
    return
  }
  clearSelection()
  pendingSelect = { feature: i.id }
  if (i.status !== 'active' && !showInactive.value) showInactive.value = true
  mapView.value?.focusOn(i.lon, i.lat, Math.max(EDIT_MIN_ZOOM, zoom.value))
  // 地圖沒有移動（已經在那裡）時不會重讀：主動讀一次
  void reload()
  notice.value = { text: t('edit.moved', { id: i.name ?? `#${i.id}` }), error: false }
}
function closeFilter() {
  filterOpen.value = false
  mapView.value?.showFilterPoints([])
}

// ---------------------------------------------------------------- 地圖點選（選取或「在地圖上點選」）
type PickTarget = 'building'
const pick = ref<PickTarget | null>(null)
const PICK_HINT: Record<PickTarget, string> = {
  building: t('edit.clickBuildingMap'),
}

function featureAt(pixel: number[], kind: Kind): Feature<OlGeometry> | undefined {
  let found: Feature<OlGeometry> | undefined
  map?.forEachFeatureAtPixel(pixel, (f, layer) => {
    if (!found && layer?.get('editKind') === kind) found = f as Feature<OlGeometry>
  }, { hitTolerance: 5 })
  return found
}

/**
 * 沿邊描繪的對象：相鄰建物合起來的街廓外框（含中間空地的內框；outline.ts）。
 * OpenLayers 的 trace 開始時就決定要沿哪些圖形走，一棟的外框在轉角就轉彎；街廓外框讓描繪可以一路走到下一棟的邊
 * （2026-10-11 使用者回報：描到轉角卡住）。
 * 只給街廓外框、不給各棟自己的外框：2026-10-12 NAS 真資料實測，一個角由三棟共用時，描繪在各棟外框與街廓外框之間
 * 來回切換，畫出來繞進別棟裡面又折返、自我交叉（23 點）。新建物貼著的一定是街廓的外框或空地的內框。
 * 範圍：目前畫面附近已讀進來的建物；地圖移動、重讀後重算。
 * 跟著圖層清單的吸附開關（使用者 2026-10-18）：建物吸附開著才描建物；區塊吸附開著時也描區塊（0046）。
 * 區塊不合成外框：區塊會互相包住、重疊（校園裡的操場），各自的外框（與洞）直接給（0083 起是通用編輯的面，同水系面）
 */
const traceSource = new VectorSource()
function rebuildTraceSource(exclude?: unknown) {
  traceSource.clear()
  if (!map || !layers || !sys.value) return
  const [x0, y0, x1, y1] = map.getView().calculateExtent(map.getSize())
  const mx = (x1 - x0) / 2
  const my = (y1 - y0) / 2
  const box = [x0 - mx, y0 - my, x1 + mx, y1 + my]
  const on = snapKinds(prefs)
  // 建物（0080 起走通用編輯）：照樣合成街廓外框，不是各棟自己的外框（上面的說明）
  const feats = on.includes(BUILDING) ? (layers.sources[BUILDING]?.getFeaturesInExtent(box) ?? []).filter((f) => f.get('status') === 'active' && f !== exclude) : []
  const polys: Coord[][][] = []
  for (const f of feats) {
    const g = f.getGeometry() as Shaped | undefined
    if (!g) continue
    if (g.getType() === 'Polygon') polys.push(g.getCoordinates() as Coord[][])
    else if (g.getType() === 'MultiPolygon') polys.push(...(g.getCoordinates() as Coord[][][]))
  }
  const tol = tolAt('edit.shared_vertex_m', (y0 + y1) / 2)
  // 外框一定要給面：OpenLayers 只對面的環比較兩個方向哪個近，給閉合的線會繞遠路（outline.ts）
  let outlines: Coord[][][]
  try {
    outlines = outlinePolygons(polys, tol)
  } catch (err) {
    // 聯集（polygon-clipping）遇到退化的幾何可能丟例外：退回各棟自己的外框，至少還能沿單棟的邊描（轉角不會接續）
    console.error('街廓外框計算失敗，改用各棟外框', err)
    outlines = polys.map((p) => [p[0]])
  }
  for (const poly of outlines) traceSource.addFeature(new OlFeature(new OlPolygon(poly)))
  // 通用編輯（水系、區塊、新圖層）：吸附開著的線、面（建物已在上面合成街廓外框）
  for (const k of on.filter((x) => isGenericKind(x) && x !== BUILDING && parseGenericKind(x).dim !== 'point')) {
    for (const f of layers.sources[k]?.getFeaturesInExtent(box) ?? []) {
      const g = f.getGeometry() as Shaped | undefined
      const t = g?.getType()
      if (f.get('status') !== 'active' || !g || f === exclude) continue
      if (t === 'LineString') traceSource.addFeature(new OlFeature(new LineString(g.getCoordinates() as unknown as Coord[])))
      else if (t === 'MultiLineString') for (const path of g.getCoordinates() as Coord[][]) traceSource.addFeature(new OlFeature(new LineString(path)))
      else if (t === 'Polygon') traceSource.addFeature(new OlFeature(new OlPolygon(g.getCoordinates() as Coord[][])))
      else if (t === 'MultiPolygon') for (const pp of g.getCoordinates() as Coord[][][]) traceSource.addFeature(new OlFeature(new OlPolygon(pp)))
    }
  }
  // 讀進來的向量圖層（臨時圖層）：吸附開著的線、面也描
  for (const src of tempSnapSources()) {
    for (const f of src.getFeaturesInExtent(box)) {
      const g = f.getGeometry() as Shaped | undefined
      const t = g?.getType()
      if (!g) continue
      if (t === 'LineString') traceSource.addFeature(new OlFeature(new LineString(g.getCoordinates() as unknown as Coord[])))
      else if (t === 'MultiLineString') for (const path of g.getCoordinates() as Coord[][]) traceSource.addFeature(new OlFeature(new LineString(path)))
      else if (t === 'Polygon') traceSource.addFeature(new OlFeature(new OlPolygon(g.getCoordinates() as Coord[][])))
      else if (t === 'MultiPolygon') for (const pp of g.getCoordinates() as Coord[][][]) traceSource.addFeature(new OlFeature(new OlPolygon(pp)))
    }
  }
}

/** 畫完的那一下點擊（雙擊或點回起點）會在約 250 ms 後再送一次 singleclick，不要當成選取 */
let lastDrawEnd = 0
/**
 * 按兩下結束畫圖時，畫圖工具在第二下就結束、被拿掉，接著的雙擊沒人擋，地圖被放大一級（2026-10-18 實測：畫完一塊從 20 級跳到 21 級）。
 * 結束時暫停雙擊縮放一下
 */
function holdDoubleClickZoom() {
  const zooms = map?.getInteractions().getArray().filter((i) => i instanceof DoubleClickZoom && i.getActive()) ?? []
  for (const z of zooms) z.setActive(false)
  setTimeout(() => zooms.forEach((z) => z.setActive(true)), 400)
}

function onMapClick(pixel: number[], at: Coord) {
  if (Date.now() - lastDrawEnd < 600) return
  // 對位模式的點選控制點（3b）：主地圖點的是目標點；開關跳起時照原本的查詢選擇
  if (georef.value?.picking.value) return void georef.value.addTargetAt(at, pixel)
  // 臨時圖層的幾何編輯（V2）：改形狀、畫、移動、複製中的點擊由工具處理
  if (tempEdit.busy()) return
  // 輔助工具與聚合端點的點擊（吸附後的位置）；放點、畫線由各自的 Draw 處理
  if (helperTool.value === 'extend') return extendAt(pixel, at)
  if (mergeMode.value) return doMerge(at)
  if (jxTool.value) return void junctionClick(at)
  // 多塊與挖洞：刪一塊、刪洞用點的；加一塊、挖洞是畫面（畫的每一下也會送單擊，不能當成點選）
  if (partTool.value === 'remove' || partTool.value === 'unhole' || partTool.value === 'removePath') return partClick(at)
  if (partTool.value) return
  if (helperTool.value) return
  if (lineTool.value) return lineToolClick(pixel, at)
  if (areaMerge.value) return areaMergeClick(pixel)
  if (splitting.value) return splitClick(pixel, at)
  if (draw || editingShape.value) return
  if (relPick.value) return relPickClick(pixel)
  if (pick.value) {
    const f = featureAt(pixel, BUILDING)
    if (!f) {
      notice.value = { text: t('edit.thereNoBuildingTherePress', { pick: PICK_HINT[pick.value] }), error: true }
      return
    }
    applyPick(pick.value, f)
    pick.value = null
    return
  }
  // 編輯對象是臨時圖層：點選只選它的圖徵（Shift＋點加選或取消；決策紀錄第 43 條），不選系統的圖徵
  if (tempEdit.state.target) {
    const target = pickTemp()
    return target ? attrPick(target, pixel, lastClickShift) : undefined
  }
  // 點到顯示中的臨時圖層的圖徵就選它、打開它的屬性表並捲到那一列（使用者 2026-11-25「沒進到編輯模式或沒開啟屬性表時選不到圖徵」）；
  // 臨時圖層畫在系統圖徵上面，點到它就不選系統的圖徵。沒點到臨時圖層就照常選系統圖徵——屬性表開著也一樣
  // （使用者 2026-11-25「目前編輯是系統圖徵時，下方的屬性表沒有關閉時選不到系統圖徵」；原本屬性表開著時只取消選取就結束）
  const hit = tempHitAt(pixel, pickTemp())
  if (hit) return pickTempRow(hit.tl, hit.row, lastClickShift)
  if (!lastClickShift) for (const x of temps.value) attr.clearSelection(x.id)
  // 只選得到圖層清單上「選取」開著（而且顯示中）的圖層；疊著兩筆以上時照舊選最上層，旁邊列出全部（開發期程第 12 項）
  const items = withSharers(overlapItems(featuresAt(pixel, selectOrder.value.filter((k) => canSelect(prefs, k))), EDIT_PICK_RULES), sharersOf)
  closeOverlap()
  if (!items.length) return
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave4'), error: true }
    return
  }
  selectPicked(items[0])
  if (items.length > 1) overlap.value = { items, x: pixel[0], y: pixel[1], seq: ++overlapSeq }
}

// 點選順序（規則與理由見 layerPanel.ts 的 selectOrderOf；新圖層的面 2026-11-10 起排在內建的面之後）
const selectOrder = computed<Kind[]>(() => selectOrderOf(genericKinds.value))
const SELECT_LAYER_NAME: Partial<Record<Kind, string>> = { [LANDMARK]: t('layers.landmarkPoint'), [SITE]: t('edit.blocks'), [BUILDING]: t('layers.building') }
const pickLayerName = (k: Kind) => {
  if (SELECT_LAYER_NAME[k]) return SELECT_LAYER_NAME[k]
  const { layer, dim } = parseGenericKind(k)
  return `${layerNameOf(layer)}${t('common.paren', { text: DIM_NAME[dim] })}`
}
const EDIT_PICK_RULES: OverlapRules<Feature<OlGeometry>> = {
  // 形狀的 id 是形狀的，圖徵 id 在 featureId
  featureId: (f) => Number(f.get('featureId')),
  rank: (f) => selectOrder.value.indexOf(f.get('__kind') as Kind),
  name: (f) => f.get('name') as string | null | undefined,
  layerName: (f) => pickLayerName(f.get('__kind') as Kind),
}

/**
 * 共用的形狀（0088，路口面）：重疊清單也列出連結它的道路（使用者 2026-11-11）。編輯圖層同一個形狀只留畫它的那筆（路口），
 * 道路改用它自己已經讀進來的形狀（同一個圖層的優先）；範圍外沒讀到的不列
 */
function sharersOf(it: OverlapItem<Feature<OlGeometry>>) {
  const list = (it.pick.get('sharedWith') as SharedWith[] | null | undefined) ?? []
  const kind = it.pick.get('__kind') as Kind
  return list.flatMap((w) => {
    const kinds = [kind, ...genericKinds.value.filter((k) => k !== kind)]
    const f = kinds.map((k) => layers?.sources[k]?.getFeatures().find((x) => Number(x.get('featureId')) === w.id)).find(Boolean)
    return f ? [{ featureId: w.id, title: w.name, sub: t('edit.connectsJunction', { Kind: pickLayerName(f.get('__kind') as Kind), id: w.id }), pick: f as Feature<OlGeometry> }] : []
  })
}

/** 點的位置上這幾個圖層的全部圖徵（上面的先） */
function featuresAt(pixel: number[], kinds: Kind[]): Feature<OlGeometry>[] {
  const out: Feature<OlGeometry>[] = []
  map?.forEachFeatureAtPixel(pixel, (f, layer) => {
    if (kinds.includes(layer?.get('editKind') as Kind)) out.push(f as Feature<OlGeometry>)
  }, { hitTolerance: 5 })
  return out
}

function selectPicked(it: OverlapItem<Feature<OlGeometry>>) {
  const f = it.pick
  // 點到區塊：選區塊本身，面板是它的地標、樹上標出這個區塊（0083，使用者 2026-11-10「選區塊本身」）
  select(f.get('__kind') as Kind, f)
  notice.value = null
  overlapActive.value = it.key
  overlapChosen = selection.value?.feature ?? null
}

// ---------------------------------------------------------------- 點到的地方疊著好幾筆（開發期程第 12 項；使用者 2026-11-01 決定）
// 滑過清單畫那一筆的外框（後端 0066；歇業、已消失的地圖上看不到，畫它自己的形狀）；點清單換選。選到的那一筆照舊用編輯的選取樣式
const overlap = shallowRef<{ items: OverlapItem<Feature<OlGeometry>>[]; x: number; y: number; seq: number } | null>(null)
const overlapActive = ref<string | null>(null)
let overlapSeq = 0
let overlapChosen: Feature<OlGeometry> | null = null
let hoverSeq = 0
const outlines = outlineCache()

async function onOverlapHover(key: string | null) {
  const seq = ++hoverSeq
  const it = key ? overlap.value?.items.find((i) => i.key === key) : undefined
  if (!it || it.featureId === null) {
    mapView.value?.clearMarker()
    return
  }
  const geom = it.pick.getGeometry()
  const o = (await outlines.get(it.featureId)) ?? (geom ? geometryOutline(it.featureId, geom) : null)
  if (seq === hoverSeq) mapView.value?.showOutline(o)
}

function onOverlapChoose(key: string) {
  const it = overlap.value?.items.find((i) => i.key === key)
  if (!it || it.key === overlapActive.value) return
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave4'), error: true }
    return
  }
  selectPicked(it)
}

function closeOverlap() {
  if (!overlap.value) return
  overlap.value = null
  hoverSeq++
  outlines.clear()
  mapView.value?.clearMarker()
}

// 選取由別的地方換掉（搜尋、關係樹、新增…）時清單就過時了；開始改形狀、截斷等工具時也關（在 script 最後，工具的 ref 宣告在後面）
watch(() => selection.value?.feature, (f) => {
  if (overlap.value && f !== overlapChosen) closeOverlap()
})

function applyPick(target: PickTarget, f: Feature<OlGeometry>) {
  // 建物（0080 起走通用編輯）：點到的是建物面，坐落於的對象是它所屬的那一棟
  const id = Number(f.get('featureId'))
  const sel = selection.value
  if (!sel) return
  if (target === 'building') gnForm.value.locatedIn = id
  notice.value = null
}

// ---------------------------------------------------------------- 新增、移動位置、改形狀
/** 左側清單的［＋］：先選分類再畫（使用者 2026-11-03）；地標照舊先放點、再在面板選分類（主點的角色一定是 anchor） */
function onAdd(kind: Kind) {
  // 左側清單的［新增］是系統圖徵：編輯對象切回系統圖徵
  if (tempEdit.state.target) endTempEdit()
  if (kind === LANDMARK) {
    genericPick.value = null
    startDraw(kind)
    genericNewRole = 'anchor'
    gnForm.value = emptyGeneric()
    return
  }
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave4'), error: true }
    return
  }
  const { layer, dim } = parseGenericKind(kind)
  const choices = addChoices(kind)
  if (!choices.length) {
    notice.value = { text: t('edit.hasNoCategoryCanDrawn', { layer: layerNameOf(layer), dim: DIM_NAME[dim] }), error: true }
    return
  }
  clearSelection()
  genericPick.value = { kind, choices, code: addPreset(kind) }
  rightOpen.value = true
}
/** 這一種（通用編輯的圖層＋點線面）可以選的分類與它在這種形狀用的角色 */
function addChoices(kind: Kind): { code: string; label: string; role: string }[] {
  const { layer, dim } = parseGenericKind(kind)
  const list = layerTypeChoices(options.value.layerTypes, layer, dim)
  const labels = new Map(choicesOf(list.map((c) => c.type)).map((c) => [c.code, c.label]))
  return list.map((c) => ({ code: c.type.code, label: labels.get(c.type.code) ?? c.type.name, role: c.role }))
}
/** 預設的分類：只有一個就是它；建物預設「建物（型態不明）」，按「在地圖上畫」就能直接畫（使用者 2026-11-08） */
function addPreset(kind: Kind): string {
  const choices = kind === LANDMARK ? [] : addChoices(kind)
  return choices.length === 1 ? choices[0].code : kind === BUILDING && choices.some((c) => c.code === 'STR.BLD') ? 'STR.BLD' : ''
}

// 新增圖徵對話窗（使用者 2026-11-24：圖層清單的［＋］欄拿掉，改成右側儲存列的［新增］）：選種類、分類，按［在地圖上畫］
const addOpen = ref(false)
const addGroups = computed(() => [...MAIN_GROUPS, ...extraGroups.value])
function openAdd() {
  if (!needFeatEdit()) return
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave4'), error: true }
    return
  }
  addOpen.value = true
}
const addShown = (key: RowKey) => !!prefs.layerShow[key]
/** 對話窗的分類清單：地標放點後才選（null） */
const addChoicesOrNull = (kind: Kind) => (kind === LANDMARK ? null : addChoices(kind))
/** 對話窗選好了：地標照舊先放點；其他直接用選的分類開始畫 */
function addFromDialog(kind: Kind, code: string | null) {
  addOpen.value = false
  onAdd(kind)
  if (kind !== LANDMARK && code && genericPick.value?.kind === kind) {
    genericPick.value.code = code
    startGenericDraw()
  }
}
/** 對話窗選了「沒有形狀的圖徵」：在編輯操作頁籤填（同原本的［新增沒有形狀的圖徵…］） */
function addBareFromDialog() {
  addOpen.value = false
  if (tempEdit.state.target) endTempEdit()
  clearSelection()
  bareNew.value = { child: null }
  rightOpen.value = true
  rightTab.value = 'ops'
}
function startGenericDraw() {
  const p = genericPick.value
  const c = p?.choices.find((x) => x.code === p.code)
  if (!p || !c) return
  genericPick.value = null
  genericNewRole = c.role
  startDraw(p.kind)
  gnForm.value = emptyGeneric(c.code)
}

function startDraw(kind: Kind) {
  if (!needFeatEdit()) return
  if (!map || !layers) return
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave4'), error: true }
    return
  }
  clearSelection()
  stopHelper()
  const gdim = parseGenericKind(kind).dim
  const isPoint = gdim === 'point'
  if (!isPoint) rebuildTraceSource()
  // 畫建物時可沿相鄰建物的邊描繪（使用者要求；OpenLayers Draw 的 trace）：點在邊上開始、沿著邊移動就把那段邊的頂點照抄，
  // 再點一下結束。描出來的頂點與鄰棟完全相同，共邊不必一點一點吸附
  draw = new Draw({
    source: draftSource,
    type: isPoint ? 'Point' : gdim === 'line' ? 'LineString' : 'Polygon',
    trace: !isPoint && prefs.traceEdges,
    traceSource,
  })
  map.addInteraction(draw)
  draw.on('drawstart', (evt) => { sketch = evt.feature as Feature<OlGeometry> })
  draw.on('drawabort', () => { sketch = null; perpSource.clear() })
  // 吸附對象由編輯者選（預設：建物吸附建物；地標點不吸附——店家在建物裡面，吸到角上反而落在邊界、判斷不出在哪一棟）
  editKind.value = kind
  addSnaps(kind)
  notice.value = {
    text: kind === LANDMARK ? t('edit.clickMapWhereLandmarkGoes')
      : gdim === 'point' ? t('edit.clickMapWhereGoes')
      : kind === WATER_LINE ? t('edit.clickAlongWaterFlowMap')
      : kind === TRANSPORT_LINE ? t('edit.clickAlongMiddleRoadMap')
      : gdim === 'line' ? t('edit.clickPointsLineMapDouble')
      : t('edit.clickCornersMapDoubleClick', { BUILDING: kind === WATER_AREA ? t('edit.waterFace2') : kind === TRANSPORT_AREA ? t('edit.roadFace2') : kind === BUILDING ? t('edit.building3') : t('edit.class.face'), traceEdges: prefs.traceEdges ? t('edit.whenSharingEdgeNeighborClick') : '' }),
    error: false,
  }
  draw.on('drawend', (evt) => {
    const feature = evt.feature as Feature<OlGeometry>
    lastDrawEnd = Date.now()
    holdDoubleClickZoom()
    if (!isPoint) {
      // 沿邊描繪的起點會連續出現兩次（點擊＋描繪起點，2026-10-11 實測），去掉相鄰重複的點
      const g = feature.getGeometry() as Shaped
      const d = dropRepeatedVertices(g.getCoordinates())
      if (d.removed) g.setCoordinates(d.coords)
    }
    stopEditing()
    selection.value = { kind, id: null, feature, props: null, originalGeom: null }
    // 吸附到相鄰圖徵的邊上的角：在那一筆的邊上加頂點，儲存時一起存（通用編輯的新增 0080 起也收相鄰形狀）
    const added = insertIntoNeighbors(selection.value)
    // 分類在畫之前選好了（startGenericDraw 填進 gnForm）；地標在面板選
    genericFeat.value = null
    genericError.value = null
    if (kind === LANDMARK) {
      // 建議點位所在的建物；不在任何建物裡時建議 edit.suggest_building_m（預設 30 m）內最近的一棟（情境 3）。
      // 存檔時一起建立坐落於（使用者 2026-11-09「保留，新增時一起存」）；不對就在「關係」解除或改選
      const coord = (feature.getGeometry() as unknown as { getCoordinates(): number[] }).getCoordinates()
      const b = suggestBuilding(coord)
      gnForm.value.locatedIn = b ? Number(b.get('featureId')) : null
    }
    initialForm.value = ''
    geomDirty.value = true
    notice.value = added ? { text: t('edit.addedVerticesEdgesNeighboringFeatures', { n: neighbors.length, added }), error: false } : null
  })
}

// ---------------------------------------------------------------- 給選到的這一筆加一個形狀（全面整合 U2；按儲存才存）
function startAddShape(dim: Dim) {
  const sel = selection.value
  if (!map || !layers || !sel || sel.id === null) return
  const role = addRoleFor(dim)
  if (!role) return
  stopEditing()
  stopHelper()
  clearAddDraft()
  if (dim !== 'point') rebuildTraceSource()
  draw = new Draw({ source: draftSource, type: dim === 'point' ? 'Point' : dim === 'line' ? 'LineString' : 'Polygon', trace: dim !== 'point' && prefs.traceEdges, traceSource })
  map.addInteraction(draw)
  draw.on('drawstart', (evt) => { sketch = evt.feature as Feature<OlGeometry> })
  draw.on('drawabort', () => { sketch = null; perpSource.clear() })
  // 畫在這個角色的圖層（地標的區塊在 landmark_area，0083）
  editKind.value = kindForRole(gnForm.value.typeCode, role, parseGenericKind(sel.kind).layer)
  addSnaps(editKind.value)
  const what = role === 'site' ? t('edit.block') : DIM_NAME[dim]
  // 坐落於與區塊只能擇一（0082）：加區塊就解除坐落於（同原本「與建物的關係」改成區塊；按儲存才生效）
  const unlinked = role === 'site' && gnForm.value.locatedIn != null
  if (unlinked) gnForm.value.locatedIn = null
  notice.value = {
    text: t('edit.drawAddMapStoredOnly', { what, point: dim === 'point' ? t('edit.clickOnce') : t('edit.doubleClickLastPointFinish') })
      + (unlinked ? t('edit.addingBlockRemovesLocatedFeature') : ''),
    error: false,
  }
  draw.on('drawend', (evt) => {
    const feature = evt.feature as Feature<OlGeometry>
    lastDrawEnd = Date.now()
    holdDoubleClickZoom()
    if (dim !== 'point') {
      const g = feature.getGeometry() as Shaped
      const d = dropRepeatedVertices(g.getCoordinates())
      if (d.removed) g.setCoordinates(d.coords)
    }
    stopEditing()
    addDraft.value = { feature, role }
    notice.value = { text: t('edit.addDrawnStoredOnlyWhen', { what, unlinked: unlinked ? t('edit.locatedRemovedSameTime') : '' }), error: false }
  })
}

/** 拿掉這一筆的一個形狀（樹上的 ✕；馬上存，最後一個不能拿掉） */
async function removeGenericShape(x: FeatureShape) {
  const sel = selection.value
  const fid = sel ? featureIdOf(sel) : null
  if (!sel || fid === null || !genericFeat.value) return
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave5'), error: true }
    return
  }
  const what = ROLE_DIM[x.role] ? t('edit.this', { role: ({ point: t('edit.point'), line: t('edit.line'), area: t('edit.face') } as const)[ROLE_DIM[x.role]] }) : t('edit.this2', { roleName: x.roleName })
  if (!window.confirm(t('edit.removeShapeStaysHistory', { what }))) return
  busy.value = true
  try {
    const cur = await api.getShape(x.geomId, fid)
    await api.removeShape(x.geomId, fid, genericFeat.value.version, cur.properties.version)
    const keep = x.geomId === sel.id ? null : { kind: sel.kind, id: sel.id! }
    clearSelection()
    pendingSelect = keep ?? { feature: fid }
    await reload()
    notice.value = { text: t('edit.removedShapeStaysHistory', { what }), error: false }
    setTimeout(() => mapView.value?.refreshTiles(), 3000)
  } catch (e) {
    showError(e)
  } finally {
    busy.value = false
  }
}

/** 地標的點在區塊外面嗎（0046：只提醒，不擋）。點在已讀進來的地標點裡找；找不到（不在畫面）就不提醒 */
const anchorOutside = ref(false)
function anchorOutsideOf(fid: number, g: OlGeometry | undefined): boolean {
  if (!g || !layers) return false
  const a = layers.sources[LANDMARK]?.getFeatures().find((f) => Number(f.get('featureId')) === fid && f.get('role') === 'anchor')
  const p = (a?.getGeometry() as Point | undefined)?.getCoordinates()
  return !!p && !g.intersectsCoordinate(p)
}

/** 建議的建物面（0080 起是通用編輯的形狀：用它的 featureId） */
function suggestBuilding(coord: number[]): Feature | undefined {
  const src = layers!.sources[BUILDING]
  if (!src) return undefined
  const inside = src.getFeaturesAtCoordinate(coord).find((f) => f.get('status') === 'active')
  if (inside) return inside
  const near = src.getClosestFeatureToCoordinate(coord, (f) => f.get('status') === 'active')
  const p = near?.getGeometry()?.getClosestPoint(coord)
  return p && Math.hypot(p[0] - coord[0], p[1] - coord[1]) <= tolAt('edit.suggest_building_m', coord[1]) ? near ?? undefined : undefined
}

// 共端點一起移動的相鄰圖徵（使用者決定，可以關掉；跨圖層依 topology.ts 的 LINK_RULES，而且那一層的吸附要開著：使用者 2026-10-18）。
// 吸附到相鄰圖徵的邊上時在那條邊加的頂點，也記在這裡、儲存時一起存。
// OpenLayers 物件不放進響應式；面板只看名稱清單
type Neighbor = { kind: Kind; feature: Feature<OlGeometry>; original: OlGeometry; snapped: Coord[][] | Coord[][][]; version: number }
let neighbors: Neighbor[] = []
let modifyFeatures: Collection<Feature<OlGeometry>> | undefined
const MAX_NEIGHBORS = 20 // 後端 MAX_LINKED
const linkNeighbors = ref(true)
const linkedNames = ref<string[]>([])
/** 正在畫或拖曳的圖層（吸附設定列只在這時顯示） */
const editKind = ref<Kind | null>(null)


// 右側欄的頁籤（使用者 2026-10-19）：開始畫、改形狀切到編輯操作，點選另一筆切到屬性（layerPanel.ts 的 autoTab）。
// 要寫在 editKind 之後：watch 建立時就讀它，寫在前面會 TDZ、整頁空白（CLAUDE.md 第七節）
// 兩個條件放在同一個 watch：「修改區塊形狀」是先選取再開始改，分開寫時誰後執行就聽誰的
const rightTab = ref<PanelTab>('attrs')
watch([selection, () => editKind.value], ([sel, kind], [oldSel, oldKind]) => {
  rightTab.value = autoTab(rightTab.value, {
    editingStarted: !!kind && !oldKind, selectionChanged: sel !== oldSel, editing: !!kind, selected: !!sel,
  })
})
// 沒有幾何的圖徵（0071）：選到另一筆時切到屬性、打開右側
watch(bare, (b, o) => {
  if (b && b.id !== o?.id) rightTab.value = 'attrs'
  if (b && !rightOpen.value) rightOpen.value = true
})

// 線與面都有 getCoordinates／setCoordinates（巢狀坐標），共端點的判斷只看頂點
type Shaped = OlGeometry & { getCoordinates(): Coord[][] | Coord[][][]; setCoordinates(c: Coord[][] | Coord[][][]): void }

/** 已經在一起改的名單上（共用的形狀在讀進來時同一個 id 只有一份，0083 起區塊也是；不會重複） */
function isNeighbor(f: Feature<OlGeometry>): boolean {
  return neighbors.some((n) => n.feature === f)
}
/** 這一筆實際連動的圖層：連動規則允許、吸附開著（使用者 2026-10-18：「圖層之間要有吸附及連動，才執行連動」） */
function linkedKindsOf(kind: Kind): Kind[] {
  return linkKinds(kind, snapKinds(prefs), options.value.layerLinks ?? [])
}

function centerY(g: OlGeometry): number {
  const [, y0, , y1] = g.getExtent()
  return (y0 + y1) / 2
}

/** 吸附：圖層清單上「吸附」開著、顯示中的圖層（不分正在編輯哪一類；使用者 2026-10-18），吸附距離是個人設定（系統預設 edit.snap_px） */
function addSnaps(_kind: Kind) {
  if (!map || !layers) return
  for (const k of snapKinds(prefs)) {
    if (!layers.sources[k]) continue
    const s = new Snap({ source: layers.sources[k], pixelTolerance: snapPx.value })
    map.addInteraction(s)
    snaps.push(s)
  }
  // 讀進來的向量圖層（顯示中、吸附開著的）
  for (const src of tempSnapSources()) {
    const s = new Snap({ source: src, pixelTolerance: snapPx.value })
    map.addInteraction(s)
    snaps.push(s)
  }
  // 輔助點線與交點（排在最後＝最先處理；之後建物的吸附遇到附近的角仍會改吸到角）
  for (const s of helperSnapInteractions()) {
    map.addInteraction(s)
    snaps.push(s)
  }
  placePerpSnap()
}

// ---------------------------------------------------------------- 吸附到垂足（使用者要求，2026-10-11；perpSnap.ts）
// 畫線時從上一點往某條邊畫，游標靠近垂足就吸過去、顯示 ⊥。放在所有 Snap 之後加入（＝最先處理），角仍優先
let sketch: Feature<OlGeometry> | null = null
const perpSource = new VectorSource()
const perpLayer = new VectorLayer({
  source: perpSource,
  zIndex: 80,
  style: new Style({
    image: new RegularShape({ points: 4, radius: 8, angle: Math.PI / 4, stroke: new Stroke({ color: '#0b7285', width: 2 }), fill: new Fill({ color: 'rgba(255,255,255,0.85)' }) }),
    text: new Text({ text: '⊥', font: '700 12px sans-serif', fill: new Fill({ color: '#0b7285' }), offsetY: 1 }),
  }),
})
const perpSnap = new PerpendicularSnap({
  // 吸附開著的面圖層（建物、區塊）與輔助點線
  sources: () => [...snapKinds(prefs).filter(isShape).map((k) => layers!.sources[k]).filter(Boolean), ...tempSnapSources(), helpers.source],
  from: () => (sketch ? lastFixedVertex(sketch.getGeometry()) : null),
  pixelTolerance: () => snapPx.value,
  enabled: () => prefs.snapPerpendicular,
  onSnap: (foot) => {
    perpSource.clear()
    if (foot) perpSource.addFeature(new OlFeature(new Point(foot)))
  },
})
function placePerpSnap() {
  if (!map) return
  map.removeInteraction(perpSnap)
  map.addInteraction(perpSnap)
}
function removePerpSnap() {
  map?.removeInteraction(perpSnap)
  perpSource.clear()
  sketch = null
}

/** 畫或拖曳中改了吸附設定：重建吸附（要排在 Draw／Modify 之後才有效） */
function resetSnaps() {
  for (const s of snaps) map?.removeInteraction(s)
  snaps = []
  if (editKind.value) addSnaps(editKind.value)
  else if (tempSnapping) addSnaps(LANDMARK)
}
/** 臨時圖層的工具（V2）在用吸附：圖層清單、吸附設定改了也要重建 */
let tempSnapping = false

function onSnapPx(e: Event) {
  const v = Number((e.target as HTMLInputElement).value)
  if (Number.isFinite(v)) prefs.snapPx = v
}

watch(prefs, () => {
  savePrefs(prefs)
  resetSnaps()
  if (draw && editKind.value === BUILDING) {
    draw.setTrace(prefs.traceEdges)
    // 關掉時連進行中的描繪也結束（setTrace 只管「能不能開始」，進行中的會一直黏著；traceControl.ts）
    if (!prefs.traceEdges) endTrace(draw)
  }
}, { deep: true })

/** 找出與選取圖徵有共端點（edit.shared_vertex_m 內）的相鄰圖徵（依連動規則，可跨圖層），把那些端點對齊成完全相同的坐標 */
function collectNeighbors(sel: Selection): void {
  const g = sel.feature.getGeometry() as Shaped | undefined
  if (!layers || !g) return
  const tol = tolAt('edit.shared_vertex_m', centerY(g))
  const anchors = vertices(g.getCoordinates())
  const [x0, y0, x1, y1] = g.getExtent()
  const box = [x0 - tol, y0 - tol, x1 + tol, y1 + tol]
  for (const kind of linkedKindsOf(sel.kind)) {
    layers.sources[kind]?.forEachFeatureInExtent(box, (f) => {
      if (f === sel.feature || f.get('status') !== 'active' || neighbors.length >= MAX_NEIGHBORS) return
      if (isNeighbor(f as Feature<OlGeometry>)) return
      const ng = f.getGeometry() as Shaped | undefined
      if (!ng) return
      const r = snapToAnchors(ng.getCoordinates(), anchors, tol)
      if (r.count === 0) return
      neighbors.push({ kind, feature: f as Feature<OlGeometry>, original: ng.clone(), snapped: r.coords, version: f.get('version') as number })
      ng.setCoordinates(r.coords)
    })
  }
}

/**
 * 這一筆新加或移動過的頂點落在相鄰圖徵的邊上（吸附到邊、不是端點）時，在那條邊加頂點（使用者決定，可以關掉）。
 * 只對連動規則內、而且有勾選吸附的圖層；回傳加了幾個頂點
 */
function insertIntoNeighbors(sel: Selection): number {
  const g = sel.feature.getGeometry() as Shaped | undefined
  if (!layers || !g || !prefs.insertOnEdge) return 0
  const kinds = linkedKindsOf(sel.kind)
  const pts = newVertices(g.getCoordinates(), (sel.originalGeom as Shaped | null)?.getCoordinates() ?? null)
  if (!kinds.length || !pts.length) return 0
  let added = 0
  let full = false
  for (const p of pts) {
    const box = [p[0] - ON_EDGE_EPS, p[1] - ON_EDGE_EPS, p[0] + ON_EDGE_EPS, p[1] + ON_EDGE_EPS]
    for (const kind of kinds) {
      layers.sources[kind]?.forEachFeatureInExtent(box, (f) => {
        if (f === sel.feature || f.get('status') !== 'active') return
        const ng = f.getGeometry() as Shaped | undefined
        if (!ng) return
        let n = neighbors.find((x) => x.feature === f)
        const r = insertOnEdges(ng.getCoordinates(), [p])
        if (r.count === 0) return
        if (!n) {
          if (neighbors.length >= MAX_NEIGHBORS) {
            full = true
            return
          }
          n = { kind, feature: f as Feature<OlGeometry>, original: ng.clone(), snapped: ng.getCoordinates(), version: f.get('version') as number }
          neighbors.push(n)
          // 加了頂點之後兩邊共用這一點：連動開著時，之後拖這一點兩邊一起動
          if (linkNeighbors.value && modifyFeatures && !modifyFeatures.getArray().includes(f as Feature<OlGeometry>)) {
            modifyFeatures.push(f as Feature<OlGeometry>)
          }
        }
        ng.setCoordinates(r.coords)
        added += r.count
      })
    }
  }
  if (full) notice.value = { text: t('edit.mostNeighboringFeaturesCanChanged', { MAX_NEIGHBORS }), error: true }
  updateLinkedNames()
  return added
}

function restoreNeighbors() {
  for (const n of neighbors) n.feature.setGeometry(n.original.clone())
  neighbors = []
  linkedNames.value = []
}

/**
 * 實際被改到的相鄰圖徵（容許誤差 edit.geom_moved_m）：與對齊後的形狀不同（不是只對齊、沒拖到），
 * 而且與資料庫原本的形狀也不同（聚合端點把對齊過的點移回原位時，不必存）
 */
function changedNeighbors(): Neighbor[] {
  return neighbors.filter((n) => {
    const g = n.feature.getGeometry() as Shaped
    const tol = tolAt('edit.geom_moved_m', centerY(g))
    return coordsChanged(n.snapped, g.getCoordinates(), tol) && coordsChanged((n.original as Shaped).getCoordinates(), g.getCoordinates(), tol)
  })
}

/** Modify 的抓取距離（像素，OpenLayers 預設 10） */
const MODIFY_PX = 10
const VERTEX_STYLE = createEditingStyle().Point

/** 這個位置抓得到選取的這一筆嗎（不是只抓到相鄰圖徵自己的點、邊） */
function canGrab(at: Coordinate): boolean {
  const sel = selection.value
  const g = sel?.feature.getGeometry()
  if (!map || !g || !modifyFeatures) return false
  const others = modifyFeatures.getArray().filter((f) => f !== sel!.feature).map((f) => f.getGeometry()).filter((x): x is OlGeometry => !!x)
  return grabsTarget(at, g, others, MODIFY_PX * (map.getView().getResolution() ?? 1))
}

function updateLinkedNames() {
  linkedNames.value = changedNeighbors().map((n) => `${(n.feature.get('name') as string | null) ?? `#${n.feature.get('featureId')}`}${t('common.paren', { text: pickLayerName(n.kind) })}`)
}

/** 拖曳點或頂點；形狀吸附勾選的圖層，共端點的相鄰圖徵一起移動（可以關掉），吸到邊上時在那條邊加頂點（可以關掉） */
function startModify() {
  if (!needFeatEdit()) return
  const sel = selection.value
  if (!map || !layers || !sel) return
  if (modify) {
    stopEditing()
    return
  }
  stopHelper()
  modifyFeatures = new Collection([sel.feature])
  if (linkedKindsOf(sel.kind).length && linkNeighbors.value) {
    collectNeighbors(sel)
    for (const n of neighbors) modifyFeatures.push(n.feature)
  }
  // 只能從選取的這一筆開始拖、刪點（相鄰圖徵自己的點不能動；共用的點、共用的邊兩邊一起動）；
  // 游標停在相鄰圖徵自己的點上時也不顯示可拖的圓點（modifyGuard.ts）
  modify = new Modify({
    features: modifyFeatures,
    pixelTolerance: MODIFY_PX,
    condition: (e) => primaryAction(e) && canGrab(e.coordinate),
    deleteCondition: (e: MapBrowserEvent) => altKeyOnly(e) && singleClick(e) && canGrab(e.coordinate),
    style: (f) => {
      const c = (f.getGeometry() as unknown as { getCoordinates(): Coordinate } | undefined)?.getCoordinates()
      return c && canGrab(c) ? VERTEX_STYLE : undefined
    },
  })
  map.addInteraction(modify)
  editKind.value = sel.kind
  addSnaps(sel.kind)
  editingShape.value = true
  // 重新開始（例如切換連動）時，已經移到邊上的頂點再補一次
  insertIntoNeighbors(sel)
  modify.on('modifyend', () => {
    geomDirty.value = true
    if (sel.kind === SITE) anchorOutside.value = anchorOutsideOf(Number(sel.feature.get('featureId')), sel.feature.getGeometry())
    insertIntoNeighbors(sel)
    // 刪點（Alt＋點）沒有新的頂點，insertIntoNeighbors 提早返回不會更新清單；這裡一律重算「這次會同時改到」
    updateLinkedNames()
  })
  const shared = neighbors.length ? t('edit.endpointsSharedNeighboringFeaturesMove', { n: neighbors.length }) : ''
  notice.value = { text: parseGenericKind(sel.kind).dim === 'point' ? t('edit.dragPointNewPositionThen') : t('edit.dragVerticesChangeShapeDrag', { shared }), error: false }
}

// 修改中切換「連動相鄰圖徵」、或改了吸附的圖層（連動跟著吸附，使用者 2026-10-18）：放棄相鄰圖徵的變動，重新開始
watch([linkNeighbors, () => snapKinds(prefs).join(',')], () => {
  if (!modify) return
  stopEditing()
  restoreNeighbors()
  startModify()
})

function stopEditing() {
  mergeMode.value = false
  partTool.value = null
  removePerpSnap()
  for (const i of [draw, modify, partDraw, ...snaps]) if (i) map?.removeInteraction(i)
  draw = modify = partDraw = undefined
  modifyFeatures = undefined
  snaps = []
  editKind.value = null
  editingShape.value = false
}

// ---------------------------------------------------------------- 聚合端點、輔助工具（使用者要求，2026-10-11）
// 決策紀錄第 17 條補充「聚合端點與輔助工具」；編輯情境說明情境 2

/** 聚合端點：按下後點一個頂點，edit.merge_vertex_m 內的頂點都聚到它（Modify 暫停，點完恢復） */
const mergeMode = ref(false)
const mergeRadiusText = computed(() => (sys.value ? `${Math.round(sys.value['edit.merge_vertex_m'].value * 1000) / 10} cm` : ''))

function toggleMerge() {
  if (!needFeatEdit()) return
  if (!modify) return
  stopHelper()
  stopPartTool()
  mergeMode.value = !mergeMode.value
  modify.setActive(!mergeMode.value)
  if (mergeMode.value) notice.value = { text: t('edit.clickVertexUseReferenceVertices', { mergeRadiusText: mergeRadiusText.value }), error: false }
}

function endMerge() {
  mergeMode.value = false
  modify?.setActive(true)
}

function doMerge(at: Coord) {
  endMerge()
  const sel = selection.value
  const g = sel?.feature.getGeometry() as Shaped | undefined
  if (!map || !layers || !sel || !g) return
  const pick = MODIFY_PX * (map.getView().getResolution() ?? 1)
  const r = tolAt('edit.merge_vertex_m', at[1])
  // 鄰棟（連動開著才一起聚合；只看連動規則內的圖層）
  const others: { kind: Kind; f: Feature<OlGeometry> }[] = []
  if (linkNeighbors.value) {
    const box = [at[0] - r - pick, at[1] - r - pick, at[0] + r + pick, at[1] + r + pick]
    for (const kind of linkedKindsOf(sel.kind)) {
      layers.sources[kind]?.forEachFeatureInExtent(box, (f) => {
        if (f !== sel.feature && f.get('status') === 'active') others.push({ kind, f: f as Feature<OlGeometry> })
      })
    }
  }
  const shapeOf = (f: Feature<OlGeometry>) => f.getGeometry() as Shaped
  // 鄰棟用資料庫原本的坐標挑基準（開始修改時對齊過的不算），聚完兩棟在資料庫裡才是真的同一點
  const originalOf = (f: Feature<OlGeometry>) => ((neighbors.find((n) => n.feature === f)?.original ?? f.getGeometry()) as Shaped).getCoordinates()
  const base = pickMergeBase(at, vertices(g.getCoordinates()), others.map((o) => vertices(originalOf(o.f))), pick)
  if (!base) {
    notice.value = { text: t('edit.thereNoVertexThereClick'), error: true }
    return
  }
  if (!vertices(g.getCoordinates()).some((p) => Math.hypot(p[0] - base[0], p[1] - base[1]) <= r)) {
    notice.value = { text: t('edit.thereNoVertexSelectedBuilding', { mergeRadiusText: mergeRadiusText.value }), error: true }
    return
  }
  const mine = mergeVertices(g.getCoordinates(), base, r)
  const theirs = others.map((o) => ({ ...o, r: mergeVertices(shapeOf(o.f).getCoordinates(), base, r) }))
  const broken = [mine.tooFew ? t('edit.building') : '', ...theirs.filter((t) => t.r.tooFew).map((t) => shapeOwnerName(t.f))].filter(Boolean)
  if (broken.length) {
    notice.value = { text: t('edit.afterMergingWouldHaveFewer', { broken: broken.join(t('common.listSep')) }), error: true }
    return
  }
  const changedOthers = theirs.filter((t) => t.r.moved + t.r.removed > 0)
  if (mine.moved + mine.removed === 0 && changedOthers.length === 0) {
    notice.value = { text: t('edit.onlyPointWithinThereNothing', { mergeRadiusText: mergeRadiusText.value }), error: false }
    return
  }
  g.setCoordinates(mine.coords)
  for (const t of changedOthers) {
    const ng = shapeOf(t.f)
    if (!isNeighbor(t.f)) {
      if (neighbors.length >= MAX_NEIGHBORS) continue
      neighbors.push({ kind: t.kind, feature: t.f, original: ng.clone(), snapped: ng.getCoordinates(), version: t.f.get('version') as number })
      if (modifyFeatures && !modifyFeatures.getArray().includes(t.f)) modifyFeatures.push(t.f)
    }
    ng.setCoordinates(t.r.coords)
  }
  geomDirty.value = true
  updateLinkedNames()
  const srid = activeSridAtMap(base)
  const tw = mapToLocal(base, srid)
  notice.value = {
    text: t('edit.mergedAt', { crs: sridName(srid), tw: tw[0].toFixed(3), tw2: tw[1].toFixed(3), moved: mine.moved, removed: mine.removed })
      + (linkedNames.value.length ? t('edit.neighboringFeaturesChangedToo', { n: linkedNames.value.length, linkedNames: linkedNames.value.join(t('common.listSep')) }) : '') + t('edit.pressSaveWhenDone'),
    error: false,
  }
}

/** 輔助工具：點、線、延長邊、量距離（只在這次編輯，不存檔） */
type HelperTool = 'point' | 'line' | 'extend' | 'measure'
const HELPER_HINT: Record<HelperTool, string> = {
  point: t('edit.clickMapPlaceHelperPoint'),
  line: t('edit.clickTwiceDrawHelperLine'),
  extend: t('edit.clickEdgeBuildingHelperLine'),
  measure: t('edit.measureHint'),
}
const helperTool = ref<HelperTool | null>(null)
const helperCount = ref(0)
/** 輸入坐標放輔助點：當地坐標系統或經緯度（打開時照地圖中心決定當地是哪一個） */
const coordInput = ref<{ mode: 'local' | 'lonlat'; srid: number; x: string; y: string; error: string } | null>(null)
/** 地圖中心與那裡的坐標系統選擇（對話窗打開時取一次） */
function centerLonLat(): [number, number] {
  const c = map?.getView().getCenter()
  return c ? (toLonLat(c) as [number, number]) : [120.68, 24.14]
}
function crsChoices(): CrsChoices {
  const [lon, lat] = centerLonLat()
  return { local: activeSrid(lon, lat), utm: utmChoices(lon, lat) }
}
let helperDraw: Draw | undefined
let helperSnaps: Snap[] = []

/** 吸附輔助點、輔助線，以及輔助線與建物邊（或輔助線彼此）的交點。交點只在同一個 Snap 的圖徵之間計算，所以另建一個 */
function helperSnapInteractions(): Snap[] {
  if (!layers || !snapHelpersOn(prefs) || helperCount.value === 0) return []
  const out = [new Snap({ source: helpers.source, pixelTolerance: snapPx.value, intersection: true })]
  const lines = helpers.source.getFeatures().filter((f) => f.getGeometry()?.getType() === 'LineString')
  if (lines.length) {
    const cross = new Collection<Feature<OlGeometry>>([...lines] as Feature<OlGeometry>[])
    const seen = new Set<unknown>()
    // 輔助線與吸附開著的面圖層（建物、區塊）的交點
    for (const l of lines) {
      for (const k of snapKinds(prefs).filter(isShape)) {
        for (const b of layers.sources[k].getFeaturesInExtent(l.getGeometry()!.getExtent())) {
          if (!seen.has(b)) {
            seen.add(b)
            cross.push(b as Feature<OlGeometry>)
          }
        }
      }
    }
    out.push(new Snap({ features: cross, pixelTolerance: snapPx.value, vertex: false, edge: false, intersection: true }))
  }
  return out
}

function startHelper(tool: HelperTool) {
  if (!map || !layers) return
  if (draw) {
    notice.value = { text: t('edit.finishCancelLandmarkBuildingYou'), error: true }
    return
  }
  stopHelper()
  stopPartTool()
  if (mergeMode.value) endMerge()
  helperTool.value = tool
  modify?.setActive(false)
  notice.value = { text: t('edit.escCancel', { tool: HELPER_HINT[tool] }), error: false }
  if (tool === 'extend') return // 由地圖點擊處理（onMapClick）
  helperDraw = new Draw({ source: helpers.source, type: tool === 'point' ? 'Point' : 'LineString', maxPoints: tool === 'point' ? undefined : 2 })
  map.addInteraction(helperDraw)
  // 放輔助物件時吸附建物、地標、水系與既有的輔助物件（交點）
  const builtin = BUILTIN_GENERIC.map((k) => layers!.sources[k]).filter(Boolean)
  for (const src of [...builtin, ...tempSnapSources()]) {
    helperSnaps.push(new Snap({ source: src, pixelTolerance: snapPx.value }))
  }
  helperSnaps.push(...helperSnapInteractions())
  for (const s of helperSnaps) map.addInteraction(s)
  placePerpSnap()
  helperDraw.on('drawstart', (evt) => { sketch = evt.feature as Feature<OlGeometry> })
  helperDraw.on('drawend', (evt) => {
    const f = evt.feature
    const kind = tool === 'point' ? 'point' : tool === 'line' ? 'line' : 'measure'
    f.set('helperKind', kind)
    if (kind === 'point') {
      const c = (f.getGeometry() as unknown as { getCoordinates(): Coord }).getCoordinates()
      const srid = activeSridAtMap(c)
      const at = mapToLocal(c, srid)
      const [lon, lat] = toLonLat(c)
      notice.value = { text: t('edit.helperPointAt', { latLon: formatLonLat(lon, lat), crs: sridName(srid), x: at[0].toFixed(3), y: at[1].toFixed(3) }), error: false }
    } else if (kind === 'measure') {
      const [a, b] = (f.getGeometry() as unknown as { getCoordinates(): Coord[] }).getCoordinates()
      const d = mapDistance(a, b)
      f.set('label', `${d.toFixed(3)} m`)
      notice.value = { text: t('edit.distanceM', { d: d.toFixed(3) }), error: false }
    } else {
      notice.value = { text: t('edit.helperLineDrawnWhenEditing'), error: false }
    }
    stopHelper()
  })
}

function stopHelper() {
  if (helperDraw) removePerpSnap()
  for (const i of [helperDraw, ...helperSnaps]) if (i) map?.removeInteraction(i)
  helperDraw = undefined
  helperSnaps = []
  if (helperTool.value) {
    helperTool.value = null
    modify?.setActive(!mergeMode.value)
  }
}

/** 延長邊：點擊處的建物邊或輔助線 */
function extendAt(pixel: number[], at: Coord) {
  stopHelper()
  if (!map || !layers) return
  let hit: Feature<OlGeometry> | undefined
  map.forEachFeatureAtPixel(pixel, (f, layer) => {
    if (hit) return
    const isHelperLine = layer?.get('helper') && f.get('helperKind') === 'line'
    if (isHelperLine || isShape(layer?.get('editKind'))) hit = f as Feature<OlGeometry>
  }, { hitTolerance: MODIFY_PX })
  const seg = hit && closestSegment((hit.getGeometry() as Shaped).getCoordinates(), at)
  const line = seg && extendSegment(seg.a, seg.b, metersToMap(100, at[1]))
  if (!line) {
    notice.value = { text: t('edit.thereNoEdgeBuildingBlock'), error: true }
    return
  }
  const f = new OlFeature(new LineString(line))
  f.set('helperKind', 'line')
  helpers.source.addFeature(f)
  notice.value = { text: t('edit.extensionLineDrawnCrossingPoint'), error: false }
}

function openCoordInput() {
  stopHelper()
  coordInput.value = { mode: 'local', srid: crsChoices().local, x: '', y: '', error: '' }
}

function placeCoordPoint() {
  const c = coordInput.value
  if (!c || !map) return
  let at: Coord
  let where: string
  if (c.mode === 'lonlat') {
    const p = parseLatLon(c.x, c.y)
    if ('error' in p) return void (c.error = p.error)
    at = fromLonLat([p.lon, p.lat]) as Coord
    where = formatLonLat(p.lon, p.lat)
  } else {
    const xy = parseLocal(c.x, c.y, c.srid)
    if ('error' in xy) return void (c.error = xy.error)
    at = localToMap(xy, c.srid) as Coord
    where = `${sridName(c.srid)} X ${xy[0]}${t('common.listSep')}Y ${xy[1]}`
  }
  const f = new OlFeature(new Point(at))
  f.set('helperKind', 'point')
  helpers.source.addFeature(f)
  coordInput.value = null
  map.getView().setCenter(at)
  if ((map.getView().getZoom() ?? 0) < 20) map.getView().setZoom(20)
  notice.value = { text: t('edit.helperPlaced', { where }), error: false }
}

function clearHelpers() {
  stopHelper()
  helpers.source.clear()
  notice.value = { text: t('edit.allHelperPointsHelperLines'), error: false }
}

// ---------------------------------------------------------------- 多塊與挖洞（使用者 2026-10-18：建物和區塊都能用；parts.ts）
// 修改形狀時才有。加一塊、挖洞：畫一個面（吸附、沿邊描繪照常）；刪一塊、刪洞：點那一塊、那個洞。Modify 暫停，做完恢復
// 重畫一段邊（使用者 2026-10-19；reshape.ts）：Modify 不能沿邊描繪，改成畫一條線取代起終點之間的邊，畫的時候可以沿邊描繪
type PartTool = 'reshape' | 'add' | 'remove' | 'hole' | 'unhole' | 'reshapePath' | 'addPath' | 'removePath'
const PART_TOOLS: PartTool[] = ['reshape', 'add', 'remove', 'hole', 'unhole']
/** 線的多段（水系線，0047；lineParts.ts） */
const PATH_TOOLS: PartTool[] = ['reshapePath', 'addPath', 'removePath']
/** 用臨時圖層的形狀改這筆（tempShape.ts）也走 applyParts／applyLines */
type ApplyTool = PartTool | 'tempReplace' | 'tempReshape'
const PART_LABEL: Record<ApplyTool, string> = {
  tempReplace: t('edit.tempShape.replace'), tempReshape: t('edit.tempShape.reshape'),
  reshape: t('edit.redrawPartEdge'), add: t('edit.addPart'), remove: t('edit.deletePart'), hole: t('edit.cutHole'), unhole: t('edit.deleteHole'), reshapePath: t('edit.redrawSection'), addPath: t('edit.addSection'), removePath: t('edit.deleteSection'),
}
const PART_HINT: Record<PartTool, string> = {
  reshape: t('edit.clickEdgeShapeStartDraw'),
  reshapePath: t('edit.clickLineStartDrawNew'),
  addPath: t('edit.drawNewSectionClickPoints'),
  removePath: t('edit.clickSectionDeleteLastSection'),
  add: t('edit.drawNewPartClickCorners'),
  remove: t('edit.clickPartDeleteLastPart'),
  hole: t('edit.drawHoleClickCornersDouble'),
  unhole: t('edit.clickHoleDeleteClickMiddle'),
}
const partTool = ref<PartTool | null>(null)
let partDraw: Draw | undefined

function currentParts(): Part[] | null {
  const g = selection.value?.feature.getGeometry() as Shaped | undefined
  const t = g?.getType()
  if (t !== 'Polygon' && t !== 'MultiPolygon') return null
  return partsOf({ type: t, coordinates: g!.getCoordinates() } as Shape)
}

/** 選取的這一條線的各段（水系線，0047） */
function currentPaths(): Path[] | null {
  const g = selection.value?.feature.getGeometry() as Shaped | undefined
  const t = g?.getType()
  if (t !== 'LineString' && t !== 'MultiLineString') return null
  return pathsOf(t, g!.getCoordinates() as Path | Path[])
}
const isPathTool = (t: PartTool) => t === 'addPath' || t === 'removePath' || t === 'reshapePath'
const isReshape = (t: PartTool) => t === 'reshape' || t === 'reshapePath'

function startPartTool(tool: PartTool) {
  if (!needFeatEdit()) return
  if (!map || !modify || !(isPathTool(tool) ? currentPaths() : currentParts())) return
  stopHelper()
  if (mergeMode.value) endMerge()
  stopPartTool()
  partTool.value = tool
  modify.setActive(false)
  notice.value = { text: t('edit.escCancel2', { t: PART_HINT[tool] }), error: false }
  if (tool === 'remove' || tool === 'unhole' || tool === 'removePath') return // 由地圖點擊處理（onMapClick → partClick）
  // 重畫一段邊：不沿自己的邊描（起點點在自己的邊上，一移動就會黏著自己的邊走）；建物去掉自己後，街廓外框才有和隔壁共用的那條邊
  rebuildTraceSource(isReshape(tool) ? selection.value?.feature : undefined)
  partDraw = new Draw({ source: new VectorSource(), type: tool === 'addPath' || isReshape(tool) ? 'LineString' : 'Polygon', trace: prefs.traceEdges, traceSource })
  map.addInteraction(partDraw)
  partDraw.on('drawstart', (evt) => { sketch = evt.feature as Feature<OlGeometry> })
  partDraw.on('drawabort', () => { sketch = null; perpSource.clear() })
  partDraw.on('drawend', (evt) => {
    lastDrawEnd = Date.now()
    holdDoubleClickZoom()
    const tol = MODIFY_PX * (map?.getView().getResolution() ?? 1)
    if (tool === 'addPath' || isReshape(tool)) {
      const path = dropRepeatedVertices((evt.feature.getGeometry() as LineString).getCoordinates() as Coord[]).coords
      if (tool === 'reshape') {
        const parts = currentParts()
        stopPartTool()
        if (parts) applyParts(reshapeParts(parts, path, tol), tool)
        return
      }
      const paths = currentPaths()
      stopPartTool()
      if (paths) applyLines(tool === 'addPath' ? addPath(paths, path) : reshapePaths(paths, path, tol), tool)
      return
    }
    const ring = dropRepeatedVertices((evt.feature.getGeometry() as OlPolygon).getCoordinates() as Coord[][]).coords[0]
    const parts = currentParts()
    stopPartTool()
    if (parts) applyParts(tool === 'add' ? addPart(parts, ring) : addHole(parts, ring), tool)
  })
  // 吸附要排在 Draw 之後才有效
  resetSnaps()
}

function stopPartTool() {
  if (partDraw) {
    map?.removeInteraction(partDraw)
    partDraw = undefined
    removePerpSnap()
  }
  if (partTool.value) {
    partTool.value = null
    modify?.setActive(!mergeMode.value)
    resetSnaps()
  }
}

function partClick(at: Coord) {
  const tool = partTool.value
  if (tool === 'removePath') {
    const paths = currentPaths()
    stopPartTool()
    if (paths) applyLines(removePathAt(paths, at, MODIFY_PX * (map?.getView().getResolution() ?? 1)), tool)
    return
  }
  const parts = currentParts()
  stopPartTool()
  if (!tool || !parts) return
  applyParts(tool === 'remove' ? removePartAt(parts, at) : removeHoleAt(parts, at), tool)
}

/** 換成新的線（一律 MultiLineString，同資料庫）；同 applyParts */
function applyLines(r: LineResult, tool: ApplyTool) {
  const sel = selection.value
  if (!sel) return
  if ('error' in r) {
    notice.value = { text: r.error, error: true }
    return
  }
  sel.feature.setGeometry(new MultiLineString(r.paths))
  geomDirty.value = true
  const added = insertIntoNeighbors(sel)
  updateLinkedNames()
  notice.value = {
    text: t('edit.doneNowSections', { t: PART_LABEL[tool], n: r.paths.length }) + (added ? t('edit.addedVerticesEdgesNeighboringFeatures2', { n: neighbors.length, added }) : '') + t('edit.pressSaveWhenDone'),
    error: false,
  }
}

/** 臨時圖層選到的形狀（地圖坐標）：所有臨時圖層合起來要剛好一個 */
function pickedTempShape(): { g: { type: string; coordinates: unknown } } | { error: string } {
  const hits: { g: { type: string; coordinates: unknown } }[] = []
  for (const tl of temps.value) {
    for (const f of tl.source.getFeatures()) {
      const g = f.getGeometry() as Shaped | undefined
      if (g && tl.selected.has(f.get('__row') as number)) hits.push({ g: { type: g.getType(), coordinates: g.getCoordinates() } })
    }
  }
  if (hits.length !== 1) return { error: t('edit.tempShape.pickOne', { n: hits.length }) }
  return hits[0]
}

/** 用臨時圖層的形狀改選取的系統圖徵（決策紀錄第 48 條第 6 節）：放回地圖，按存檔才寫入 */
function useTempShape(mode: TempShapeMode) {
  if (!needFeatEdit()) return
  const g = selection.value?.feature.getGeometry() as Shaped | undefined
  if (!g) return
  const picked = pickedTempShape()
  if ('error' in picked) {
    notice.value = { text: picked.error, error: true }
    return
  }
  stopPartTool()
  const tool: ApplyTool = mode === 'replace' ? 'tempReplace' : 'tempReshape'
  const r = tempToSystem(mode, { type: g.getType(), coordinates: g.getCoordinates() }, picked.g, MODIFY_PX * (map?.getView().getResolution() ?? 1))
  if ('error' in r) notice.value = { text: r.error, error: true }
  else if ('parts' in r) applyParts(r.parts, tool)
  else applyLines(r.lines, tool)
}

function applyParts(r: PartResult, tool: ApplyTool) {
  const sel = selection.value
  if (!sel) return
  if ('error' in r) {
    notice.value = { text: r.error, error: true }
    return
  }
  const shape = shapeOf(r.parts)
  // 換成新的幾何物件（Polygon ↔ MultiPolygon）：Modify 會跟著重新索引這一筆
  sel.feature.setGeometry(shape.type === 'Polygon' ? new OlPolygon(shape.coordinates) : new MultiPolygon(shape.coordinates))
  geomDirty.value = true
  const added = insertIntoNeighbors(sel)
  updateLinkedNames()
  if (sel.kind === SITE) anchorOutside.value = anchorOutsideOf(Number(sel.feature.get('featureId')), sel.feature.getGeometry())
  notice.value = {
    text: t('edit.doneNowPartsHoles', { t: PART_LABEL[tool], n: r.parts.length, p: r.parts.reduce((n, p) => n + p.length - 1, 0) })
      + (added ? t('edit.addedVerticesEdgesNeighboringFeatures2', { n: neighbors.length, added }) : '') + t('edit.pressSaveWhenDone'),
    error: false,
  }
}

// 新增地標、建物畫到一半：取消（使用者要求，2026-10-12）、退回上一點
/** 正在新增（畫建物或放地標，不是修改既有的形狀） */
const drawing = computed(() => !!editKind.value && !editingShape.value)

function cancelDraw() {
  if (!draw) return
  endTrace(draw)
  draw.abortDrawing()
  // 給選到的這一筆加形狀（區塊等）：只丟掉畫到一半的，選取與已經畫好的留著
  const adding = !!selection.value && selection.value.id !== null
  stopEditing()
  if (adding) {
    notice.value = { text: t('edit.drawingShapeAddWasCancelled'), error: false }
    return
  }
  draftSource.clear()
  notice.value = { text: t('edit.addingWasCancelled'), error: false }
}

function undoLastPoint() {
  if (!draw || !sketch) return
  endTrace(draw)
  draw.removeLastPoint()
}

function onKeydown(e: KeyboardEvent) {
  // 輸入框裡的按鍵（坐標、名稱）不攔
  const el = e.target as HTMLElement | null
  if (el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.tagName === 'SELECT' || el.isContentEditable)) return
  // 移動、複製中直接打數字：打進游標旁的輸入框（仿 AutoCAD 的動態輸入）
  if (tempEdit.dynActive() && !e.ctrlKey && !e.metaKey && !e.altKey && DYN_START.test(e.key)) {
    e.preventDefault()
    tempEdit.state.dyn.text += e.key
    tempEdit.state.dyn.error = ''
    if (!tempEdit.state.dyn.shown) {
      // 游標還沒進地圖：放在地圖中間
      const sz = map?.getSize()
      if (sz) Object.assign(tempEdit.state.dyn, { x: sz[0] / 2, y: sz[1] / 2, shown: true })
    }
    void nextTick(() => dynInputEl.value?.focus())
    return
  }
  if (e.key === 'Backspace' && draw && sketch) {
    e.preventDefault()
    undoLastPoint()
    return
  }
  // 編輯臨時圖層（V2）：Ctrl＋Z 復原（幾何與屬性同一條；屬性表裡的 Ctrl＋Z 由屬性表處理）
  if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'z' && tempEdit.state.target && !(el instanceof Element && el.closest('[data-testid="attr-table"]'))) {
    e.preventDefault()
    attr.undo(tempEdit.state.target)
    return
  }
  if (e.key === 'Backspace' && tempEdit.activeDraw() && sketch) {
    e.preventDefault()
    tempEdit.undoLastPoint()
    return
  }
  if (e.key !== 'Escape') return
  // 臨時圖層的工具（V2）：畫面時先結束沿邊描繪；其他直接結束工具
  const td = tempEdit.activeDraw()
  if (td && endTrace(td)) return
  if (tempEdit.cancel()) return
  // 畫建物、區塊時 Esc 先結束沿邊描繪（不取消整個）；沒在描繪時 Esc 取消新增
  if (draw && isArea(editKind.value) && endTrace(draw)) {
    notice.value = { text: t('edit.edgeTracingFinishedContinueClicking'), error: false }
    return
  }
  if (partDraw && endTrace(partDraw)) return
  if (partTool.value) {
    stopPartTool()
    notice.value = null
    return
  }
  if (areaMerge.value) {
    stopAreaMerge()
    notice.value = { text: t('edit.cancelled', { areaMode: PAIR_NAME[areaMode.value] }), error: false }
    return
  }
  if (lineTool.value) {
    const el = LINE_TOOL_NAME[lineTool.value]
    stopLineTool()
    notice.value = { text: t('edit.cancelled2', { t: el }), error: false }
    return
  }
  if (cutting.value) {
    cutting.value = false
    notice.value = null
    return
  }
  if (splitting.value) {
    cancelSplit()
    notice.value = { text: t('edit.splittingWasCancelled'), error: false }
    return
  }
  if (jxTool.value) {
    stopJunction()
    notice.value = { text: t('edit.cuttingJunctionWasCancelled'), error: false }
    return
  }
  if (helperTool.value) return stopHelper()
  if (mergeMode.value) return endMerge()
  if (relPick.value || relConfirm.value) return cancelRel()
  if (coordInput.value) {
    coordInput.value = null
    return
  }
  if (draw) cancelDraw()
}
window.addEventListener('keydown', onKeydown)
onBeforeUnmount(() => window.removeEventListener('keydown', onKeydown))

// 對位模式按住空白鍵比對（使用者 2026-11-22 選方案 B＋D）：按住時預覽影像的顯示反過來，放開還原。
// 輸入框裡的空白照常；焦點在按鈕上時也攔下來（否則按住空白會按到剛點過的［點選控制點］，把點選關掉）。
// 視窗失去焦點（切到別的程式）時放開的事件收不到，一律還原
// 哪些焦點讓空白照常：georefKeys.ts 的 spaceIsTyping（勾選框、拉桿、下拉選單上按空白一樣是比對）
const isTyping = (t: EventTarget | null) => spaceIsTyping(t as HTMLInputElement | null)
function onPeekDown(e: KeyboardEvent) {
  if (e.code !== 'Space' || !georef.value || isTyping(e.target)) return
  e.preventDefault()
  if (!e.repeat) georef.value.peek.value = true
}
function onPeekUp(e: KeyboardEvent) {
  if (e.code !== 'Space' || !georef.value) return
  if (!isTyping(e.target)) e.preventDefault()
  georef.value.peek.value = false
}
const endPeek = () => { if (georef.value) georef.value.peek.value = false }
window.addEventListener('keydown', onPeekDown)
window.addEventListener('keyup', onPeekUp)
window.addEventListener('blur', endPeek)
onBeforeUnmount(() => {
  window.removeEventListener('keydown', onPeekDown)
  window.removeEventListener('keyup', onPeekUp)
  window.removeEventListener('blur', endPeek)
})

// ---------------------------------------------------------------- 切路口（0088，T2b；決策紀錄第 36 條，使用者 2026-11-11「先預覽再確認」）
// 按「切路口…」→ 點道路的交會點 → 後端在交易裡切一次、讀出路口面與道路就退回（不留資料），地圖畫橘色的預覽 →「確定切開」才寫入。
// 規則只在資料庫（core.cut_junction）；確認時送回預覽看到的道路與路口面，預覽之後被改過（別人改了道路、先切了）就擋，請重新預覽
const jxTool = shallowRef<{ at: [number, number] | null; info: JunctionInfo | null; loading: boolean } | null>(null)
let jxSeq = 0
function startJunction() {
  if (!needFeatEdit()) return
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave6'), error: true }
    return
  }
  if (draw) {
    notice.value = { text: t('edit.finishCancelFeatureYouAdding'), error: true }
    return
  }
  clearSelection()
  stopHelper()
  if (mergeMode.value) endMerge()
  lineToolSource.clear()
  jxTool.value = { at: null, info: null, loading: false }
  notice.value = { text: t('edit.cutJunctionClickWhereRoads'), error: false }
}
function stopJunction() {
  jxSeq++
  jxTool.value = null
  lineToolSource.clear()
}
async function junctionClick(at: Coord) {
  const jx = jxTool.value
  if (!jx || jx.loading) return
  const ll = toLonLat(at) as [number, number]
  const seq = ++jxSeq
  jxTool.value = { at: ll, info: null, loading: true }
  lineToolSource.clear()
  notice.value = { text: t('edit.previewing'), error: false }
  try {
    const info = await api.previewJunction(ll)
    if (seq !== jxSeq) return
    jxTool.value = { at: ll, info, loading: false }
    const [f] = fromGeoJSON([{ type: 'Feature', geometry: info.face, properties: {} }])
    lineToolSource.addFeature(f)
    notice.value = { text: t('edit.previewJunctionAreaMWill', { info: info.name ?? t('common.noName'), TW: info.area.toLocaleString(locale()), n: info.roads.length })
      + t('edit.ifLooksRightPressCut'), error: false }
  } catch (e) {
    if (seq !== jxSeq) return
    jxTool.value = { at: null, info: null, loading: false }
    showError(e)
  }
}
async function confirmJunction() {
  const jx = jxTool.value
  if (!jx?.at || !jx.info) return
  busy.value = true
  try {
    const r = await api.cutJunction(jx.at, jx.info)
    stopJunction()
    // 切到的道路也變了：整個重讀、選新的路口
    pendingSelect = { feature: r.id }
    void reload()
    setTimeout(() => mapView.value?.refreshTiles(), 3000)
    notice.value = { text: t('edit.cutOutJunctionAreaM', { id: r.name ?? `#${r.id}`, id2: r.id, TW: r.area.toLocaleString(locale()) })
      + t('edit.ifWasCutMistakeDelete', { id: r.roads.map((x) => x.name ?? `#${x.id}`).join(t('common.listSep')) }), error: false }
  } catch (e) {
    showError(e)
  } finally {
    busy.value = false
  }
}
// 選到別的（搜尋、關係樹）就結束
watch(selection, (sel) => {
  if (sel && jxTool.value) stopJunction()
})

// ---------------------------------------------------------------- 儲存、刪除
function showError(e: unknown) {
  // i18n-ok: 比對資料庫回的訊息（edit.check_no_active_parts），不是畫面文字
  if (bare.value && e instanceof EditApiError && e.message.includes('底下還有使用中的子圖徵')) {
    // 沒有幾何的圖徵（0071）不帶著成員一起結束（資料庫的訊息是寫給地標的「全部一起歇業」）
    // i18n-ok: 用資料庫訊息裡的冒號切出名稱
    const names = e.message.split('：').slice(1).join('：')
    notice.value = { text: t('edit.thereStillActiveMembersBelow', { names }), error: true }
    return
  }
  // i18n-ok: 比對資料庫回的訊息
  if (e instanceof EditApiError && e.message.includes('底下還有使用中的子圖徵')) {
    // 以修改狀態讓父圖徵歇業時被擋：提示另一條路（0058 起由設施分區改成 Group）
    notice.value = { text: t('edit.youCanAlsoPressDelete', { message: e.message }), error: true }
    return
  }
  if (e instanceof EditApiError) notice.value = { text: e.message, error: true, conflict: e.isConflict }
  else notice.value = { text: e instanceof Error ? e.message : String(e), error: true }
}

async function save() {
  if (!needFeatEdit()) return
  if (bare.value) return saveBare(bare.value)
  const sel = selection.value
  const g = sel?.feature.getGeometry()
  if (!sel || !g) return
  return saveGeneric(sel, g)
}

/**
 * 通用編輯（新圖層；水系 0077、建物 0080、地標 0083 起）：分類屬性、基本資料與分類（圖徵的版本號，連同要解除的坐落於）、
 * 形狀（形狀自己的版本號，連同共端點一起移動的形狀）、加的形狀（圖徵的版本號，放最後：會讓圖徵的版本號加一）各自存；
 * 存了都整區重讀再選回。新增：分類先選好、畫好的形狀跟基本資料一起送（連同吸附到相鄰形狀的邊上加的頂點）。
 * 地標的坐落於（0082）在基本資料裡一起送：新增時建議的建物、換一棟、解除；加區塊時先解除坐落於再加（擇一）
 */
async function saveGeneric(sel: Selection, g: OlGeometry) {
  busy.value = true
  let nAttrs = 0
  const done: string[] = []
  try {
    if (sel.id === null) {
      if (!genericNewRole) throw new Error(t('edit.noCategoryWasChosenPress'))
      const linked = changedNeighbors().map((x) => ({
        id: Number(x.feature.getId()), featureId: Number(x.feature.get('featureId')), baseVersion: x.version, geometry: toGeoJSON(x.feature.getGeometry()!),
      }))
      const saved = await api.createFeature(genericInput(gnForm.value), genericNewRole, toGeoJSON(g), linked)
      genericNewRole = null
      neighbors = []
      linkedNames.value = []
      clearSelection()
      pendingSelect = { feature: saved.id }
      await reload()
      notice.value = { text: t('edit.added', { id: saved.properties?.name ?? `#${saved.id}` }), error: false }
      setTimeout(() => mapView.value?.refreshTiles(), 3000)
      return
    }
    const fid = featureIdOf(sel)!
    const n = await saveAttrs(fid)
    if (n === null) return
    nAttrs = n
    if (nAttrs) done.push(t('edit.categoryAttributeFields', { nAttrs }))
    if (!genericFeat.value) throw new Error(t('edit.featureSAttributesHaveNot'))
    let version = genericFeat.value.version
    // 0061：從這一筆解除坐落於的地標（帶關係樹讀到的版本號；0080 由建物的存檔搬過來）
    const unlink = (relations.value?.occupants ?? []).filter((o) => occupantUnlink.value.has(o.id)).map((o) => ({ id: o.id, baseVersion: o.version }))
    // 地標：自動配對、待確認的坐落於存檔即確認（0082），表單沒改也要送一次
    const toConfirm = gnForm.value.locatedIn != null && (genericFeat.value.locatedReview === 'auto' || genericFeat.value.locatedReview === 'pending')
    if (JSON.stringify(gnForm.value) !== initialForm.value || unlink.length || toConfirm) {
      const before = genericFeat.value
      const saved = await api.updateFeature(fid, version, genericInput(gnForm.value), unlink)
      if (saved.properties.version !== version) {
        const { locatedIn: _a, ...restNow } = gnForm.value
        const { locatedIn: _b, ...restBefore } = JSON.parse(initialForm.value) as GenericForm
        if (JSON.stringify(restNow) !== JSON.stringify(restBefore)) done.push(t('edit.basicDataCategory'))
        if ((gnForm.value.locatedIn ?? null) !== (before.locatedIn ?? null)) done.push(gnForm.value.locatedIn == null ? t('edit.removedLocated') : t('edit.located'))
        else if (toConfirm) done.push(t('edit.confirmedLocated'))
      }
      version = saved.properties.version
      if (unlink.length) done.push(t('edit.removedLocatedLandmarks', { n: unlink.length }))
    }
    // 單線標記（23-3）跟形狀用同一支 API：只改標記時形狀原樣送回
    const single = singleChanged.value ? singleDraft.value! : undefined
    if (geomDirty.value || single !== undefined) {
      const linked = geomDirty.value ? changedNeighbors().map((x) => ({
        id: Number(x.feature.getId()), featureId: Number(x.feature.get('featureId')), baseVersion: x.version, geometry: toGeoJSON(x.feature.getGeometry()!),
      })) : []
      await api.updateShape(sel.id, {
        featureId: fid, baseVersion: (sel.props as GenericShapeProps).version, geometry: toGeoJSON(g), linked,
        ...(single !== undefined ? { asShape: single } : {}),
      })
      if (geomDirty.value) done.push(linked.length ? t('edit.shapeTogetherNeighboringFeatures', { n: linked.length }) : t('edit.shape'))
      if (single !== undefined) done.push(single ? t('edit.markedSingleLine') : t('edit.unmarkedSingleLine'))
    }
    const add = addDraft.value
    if (add?.feature.getGeometry()) {
      await api.addShape(fid, version, add.role, toGeoJSON(add.feature.getGeometry()!))
      done.push(add.role === 'site' ? t('edit.addedBlock') : t('edit.added2', { role: ({ point: t('edit.point2'), line: t('edit.line2'), area: t('edit.face2') } as const)[ROLE_DIM[add.role]] }))
    }
    neighbors = []
    linkedNames.value = []
    const { kind, id } = sel
    clearSelection()
    pendingSelect = { kind, id }
    await reload()
    notice.value = { text: done.length ? t('edit.saved', { done: done.join(t('common.listSep')) }) : t('edit.noChangesSameDatabaseSo'), error: false }
    if (done.length) setTimeout(() => mapView.value?.refreshTiles(), 3000)
  } catch (e) {
    showError(e)
    if (done.length && notice.value) notice.value = { ...notice.value, text: t('edit.savedNotSaved', { done: done.join(t('common.listSep')), text: notice.value.text }) }
  } finally {
    busy.value = false
  }
}

/** 沒有幾何的圖徵（0071）：分類屬性、基本資料與分類各自存，存完重讀 */
async function saveBare(b: BareProps) {
  busy.value = true
  const done: string[] = []
  try {
    const n = await saveAttrs(b.id)
    if (n === null) return
    if (n) done.push(t('edit.categoryAttributeFields2', { n }))
    if (JSON.stringify(brForm.value) !== initialForm.value) {
      const saved = await api.updateFeature(b.id, b.version, bareInput(brForm.value))
      if (saved.properties.version !== b.version) done.push(t('edit.basicDataCategory'))
    }
    await openBare(b.id, { text: done.length ? t('edit.saved', { done: done.join(t('common.listSep')) }) : t('edit.noChangesSameDatabaseSo') })
  } catch (e) {
    showError(e)
    if (done.length && notice.value) notice.value = { ...notice.value, text: t('edit.savedNotSaved', { done: done.join(t('common.listSep')), text: notice.value.text }) }
  } finally {
    busy.value = false
  }
}

// 父圖徵要歇業時，底下還有使用中的 Group 子圖徵：列出來，讓編輯者選「全部一起歇業」或「逐一處理」（使用者決定；0058 起由設施分區改成 Group）
const closingParts = shallowRef<{ id: number; version: number; name: string; parts: { id: number; name: string | null }[] } | null>(null)

async function remove() {
  if (!needFeatEdit()) return
  const b = bare.value
  if (b) {
    // 沒有幾何的圖徵（0071）：改為已消失；底下還有使用中的成員時資料庫擋下
    busy.value = true
    try {
      const saved = await api.removeFeature(b.id, b.version)
      // 結束時的狀態依主要分類（0078 起照通用規則，使用者 2026-11-04：地標歇業、其他已消失）
      await openBare(b.id, { text: t('edit.changedDataKept', { id: b.name ?? `#${b.id}`, inactive: saved.properties.status === 'inactive' ? t('edit.closed') : t('edit.gone') }) })
    } catch (e) {
      showError(e)
    } finally {
      busy.value = false
      confirmDelete.value = false
    }
    return
  }
  const sel = selection.value
  if (!sel || sel.id === null) return
  busy.value = true
  try {
    // 刪除＝整筆改成這個主要分類結束時的狀態（資料保留；地標歇業、其他已消失）
    const gf = genericFeat.value
    if (!gf) return
    // 底下還有使用中的 Group 子圖徵：列出來讓編輯者選「全部一起歇業」或逐一處理（0058；0083 起任何種類都先看）
    const parts = await api.parts(gf.id)
    if (parts.length) {
      closingParts.value = { id: gf.id, version: gf.version, name: gf.name ?? `#${gf.id}`, parts }
      return
    }
    const saved = await api.removeFeature(gf.id, gf.version)
    if (showInactive.value) pendingSelect = { feature: gf.id }
    clearSelection()
    await reload()
    notice.value = { text: t('edit.changedWholeDataKept', { id: gf.name ?? `#${gf.id}`, inactive: saved.properties.status === 'inactive' ? t('edit.closed') : t('edit.gone') }), error: false }
    setTimeout(() => mapView.value?.refreshTiles(), 3000)
  } catch (e) {
    showError(e)
  } finally {
    busy.value = false
    confirmDelete.value = false
  }
}

async function closeAllParts() {
  const c = closingParts.value
  if (!c) return
  busy.value = true
  try {
    await api.closeWithParts(c.id, c.version, c.parts.map((p) => p.id))
    closingParts.value = null
    clearSelection()
    await reload()
    notice.value = { text: t('edit.childFeaturesAllClosedData', { c: c.name, n: c.parts.length }), error: false }
    setTimeout(() => mapView.value?.refreshTiles(), 3000)
  } catch (e) {
    closingParts.value = null
    showError(e)
  } finally {
    busy.value = false
  }
}

/** 版本衝突後：放棄自己的修改，讀別人存的最新版 */
async function reloadSelected() {
  if (bare.value) {
    await openBare(bare.value.id, { text: t('edit.latestVersionWasLoadedPlease') })
    return
  }
  const sel = selection.value
  if (!sel || sel.id === null) return
  try {
    const fresh = await api.getShape(sel.id, featureIdOf(sel)!)
    const f = layers!.upsert(sel.kind, fresh) as Feature<OlGeometry>
    select(sel.kind, f)
    notice.value = { text: t('edit.latestVersionWasLoadedPlease'), error: false }
  } catch (e) {
    showError(e)
  }
}

// ---------------------------------------------------------------- 水系的拆開（0047；使用者 2026-10-19）
// 舊的合併（情境 6）、單獨合併水系、解除合併（情境 8）0058 拿掉（決策紀錄第 26 條）；處理重複改成「重複於」，22-4 才有畫面
// 拆開：點這筆水系要拆出去的段（線）、塊（面）；可以先在頂點把線切斷（lineParts.ts 的 cutAt）。
// 已選的段塊畫在 splitLayer；切斷過的線先改在地圖上（還沒存），取消時改回原本的形狀
const splitting = ref(false)
const cutting = ref(false)
// 鍵是形狀 id（建物 0080 起也走通用的拆開：一棟的建物面、或一個建物面的某幾塊）
const splitPick = shallowRef<Record<number, { kind: Kind; parts: number[] }>>({})
let splitOriginals = new Map<Feature<OlGeometry>, OlGeometry>()
const splitCount = computed(() => Object.values(splitPick.value).reduce((n, x) => n + x.parts.length, 0))
const splitSource = new VectorSource()
const splitLayer = new VectorLayer({
  source: splitSource,
  zIndex: 70,
  style: new Style({
    stroke: new Stroke({ color: '#e8590c', width: 5, lineDash: [10, 6] }),
    fill: new Fill({ color: 'rgba(232,89,12,0.25)' }),
  }),
})

function startSplit() {
  if (!needFeatEdit()) return
  const sel = selection.value
  if (!sel || sel.id === null) return
  // 通用編輯（全面整合 U3；水系 0077、建物 0080、地標的區塊 0083 起）：線、面
  if (!genericFeat.value || !isShape(sel.kind)) return
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave7'), error: true }
    return
  }
  stopEditing()
  stopHelper()
  splitting.value = true
  cutting.value = false
  splitPick.value = {}
  splitOriginals = new Map()
  splitSource.clear()
  notice.value = {
    text: sel.kind === BUILDING ? t('edit.splitClickBuildingFacesFace')
      : sel.kind === SITE ? t('edit.splitClickBlocksBlockParts')
      : t('edit.splitClickLineSectionsFace', { kind: isWaterKind(sel.kind) ? t('edit.waterFeature') : t('edit.feature') }),
    error: false,
  }
}

function cancelSplit() {
  for (const [f, g] of splitOriginals) f.setGeometry(g)
  splitOriginals = new Map()
  splitting.value = false
  cutting.value = false
  splitPick.value = {}
  splitSource.clear()
}

function toggleCut() {
  if (!needFeatEdit()) return
  cutting.value = !cutting.value
  notice.value = cutting.value ? { text: t('edit.clickVertexMiddleLineCut'), error: false } : null
}

function refreshSplitLayer() {
  splitSource.clear()
  for (const [gid, x] of Object.entries(splitPick.value)) {
    const g = layers?.sources[x.kind].getFeatureById(Number(gid))?.getGeometry() as Shaped | undefined
    if (!g) continue
    if (isLine(x.kind)) {
      const paths = pathsOf(g.getType() as 'LineString' | 'MultiLineString', g.getCoordinates() as Path | Path[])
      for (const i of x.parts) if (paths[i]) splitSource.addFeature(new OlFeature(new LineString(paths[i])))
    } else {
      const parts = partsOf({ type: g.getType(), coordinates: g.getCoordinates() } as Shape)
      for (const i of x.parts) if (parts[i]) splitSource.addFeature(new OlFeature(new OlPolygon(parts[i])))
    }
  }
}

function splitClick(pixel: number[], at: Coord) {
  const sel = selection.value
  if (!map || !layers || !sel) return
  if (!isGenericKind(sel.kind) || !isShape(sel.kind)) return
  const fid = featureIdOf(sel)
  const tol = MODIFY_PX * (map.getView().getResolution() ?? 1)
  // 同一筆的線、面：同一個圖層的線與面（水系、新圖層）
  const family = (ek: Kind | undefined) => isGenericKind(ek) && isShape(ek) && parseGenericKind(ek).layer === parseGenericKind(sel.kind as GenericKind).layer
  let hit: Feature<OlGeometry> | undefined
  map.forEachFeatureAtPixel(pixel, (f, layer) => {
    if (!hit && family(layer?.get('editKind') as Kind | undefined) && Number(f.get('featureId')) === fid) hit = f as Feature<OlGeometry>
  }, { hitTolerance: MODIFY_PX })
  if (!hit) {
    notice.value = { text: t('edit.thereNoLineFaceThere', { kind: isWaterKind(sel.kind) ? t('edit.waterFeature') : t('edit.feature') }), error: true }
    return
  }
  const kind = hit.get('__kind') as Kind
  const g = hit.getGeometry() as Shaped
  const gid = Number(hit.getId())
  if (cutting.value) {
    if (!isLine(kind)) {
      notice.value = { text: t('edit.onlyLinesCanCutVertex'), error: true }
      return
    }
    const r = cutAt(pathsOf(g.getType() as 'LineString' | 'MultiLineString', g.getCoordinates() as Path | Path[]), at, tol)
    if ('error' in r) {
      notice.value = { text: r.error, error: true }
      return
    }
    if (!splitOriginals.has(hit)) splitOriginals.set(hit, g.clone())
    hit.setGeometry(new MultiLineString(r.paths))
    // 切斷後段的編號變了：這條線改成只選新分出的那一段
    splitPick.value = { ...splitPick.value, [gid]: { kind, parts: [r.cut!] } }
    cutting.value = false
    refreshSplitLayer()
    notice.value = { text: t('edit.cutVertexSelectedSectionWas'), error: false }
    return
  }
  const idx = isLine(kind)
    ? pathIndexAt(pathsOf(g.getType() as 'LineString' | 'MultiLineString', g.getCoordinates() as Path | Path[]), at, tol)
    : partIndexAt(partsOf({ type: g.getType(), coordinates: g.getCoordinates() } as Shape), at)
  if (idx < 0) {
    notice.value = { text: isLine(kind) ? t('edit.clickLineSection') : t('edit.clickInsideFacePartHoles'), error: true }
    return
  }
  const cur = splitPick.value[gid]?.parts ?? []
  const next = cur.includes(idx) ? cur.filter((i) => i !== idx) : [...cur, idx]
  const { [gid]: _, ...rest } = splitPick.value
  splitPick.value = next.length ? { ...rest, [gid]: { kind, parts: next } } : rest
  refreshSplitLayer()
  notice.value = null
}

async function confirmSplit() {
  const sel = selection.value
  // 拆的是哪一筆、它的版本號（通用編輯：建物、水系、新圖層）
  const w = sel && isGenericKind(sel.kind) ? genericFeat.value : null
  if (!sel || !w || !layers || !splitCount.value) return
  const take = Object.entries(splitPick.value).map(([gid, x]) => {
    const f = layers!.sources[x.kind].getFeatureById(Number(gid)) as Feature<OlGeometry>
    return {
      geomId: Number(gid), version: f.get('version') as number, parts: [...x.parts].sort((a, b) => a - b).map((i) => i + 1),
      ...(splitOriginals.has(f) ? { geometry: toGeoJSON(f.getGeometry()!) } : {}),
    }
  })
  busy.value = true
  try {
    const nw = await api.splitShapes(w.id, w.version, take)
    splitOriginals = new Map()   // 已經存了，不改回
    cancelSplit()
    clearSelection()
    pendingSelect = { feature: nw.id }
    await reload()
    notice.value = { text: t('edit.splitOffNewFeatureName', { id: nw.id }), error: false }
    setTimeout(() => mapView.value?.refreshTiles(), 3000)
  } catch (e) {
    showError(e)
  } finally {
    busy.value = false
  }
}

// ---------------------------------------------------------------- 讀入向量檔（臨時圖層；決策紀錄第 17 條 2026-10-20 補充）
// 後端用 GDAL 轉成經緯度（vectorImport.ts）；只在這次編輯用，不存。顯示中、吸附開著的頂點與邊吸得到，沿邊描繪也描得到
const temps = shallowRef<TempLayer[]>([])
const tempRows = computed(() => temps.value.map(rowOf))
let importCount = 0

/** exceptFile：不吸這個檔的圖層（對位中的那個檔：它還沒對齊，吸過去就錯了） */
function tempSnapSources(exceptFile?: string): VectorSource[] {
  return temps.value.filter((t) => t.located && t.show && t.snap && t.fileId !== exceptFile).map((t) => t.source)
}

/** 改了臨時圖層：吸附重建；正在畫面時連沿邊描繪的對象也重算 */
function afterTempChange() {
  resetSnaps()
  if ((draw || partDraw) && isShape(editKind.value)) rebuildTraceSource()
}

// 讀入向量檔對話窗（使用者 2026-11-19：照載入影像）：對話窗送後端轉檔，每讀好一份送一次，全部成功後自己關閉
const vectorDialogOpen = ref(false)
async function onVectorLoaded(name: string, r: ImportResult, srs: ImportSrs, file: VectorFileInfo, saved?: { record: GeorefSaved | null; error: string | null }) {
  if (!map) return
  const added = tempLayersOf(name, r, srs, colorOf(importCount++), file)
  for (const t of added) labelFromWork(t)
  // 剛讀進來的選好（跟載入影像一樣）：圖層清單的功能列直接作用在它（使用者 2026-11-25）
  if (added.length) selectedTemp.value = added[0].id
  // 本地坐標的（3c1）還沒有位置：不放上主地圖，清單標尚未定位
  for (const t of added) if (t.located) { map.addLayer(t.layer); map.addLayer(t.labels) }
  temps.value = [...temps.value, ...added]
  // 讀進來的不在畫面裡：移過去看（太大的範圍縮到看得到全部）
  const ext = createEmpty()
  const center = map.getView().getCenter() ?? [0, 0]
  let far: number | null = null
  for (const t of added.filter((x) => x.located)) {
    const e = t.source.getExtent()
    if (e) extend(ext, e)
    const km = e && farKm(e, center)
    if (km) far = Math.max(far ?? 0, km)
  }
  if (!isEmpty(ext) && !intersects(ext, map.getView().calculateExtent(map.getSize()))) {
    map.getView().fit(ext, { padding: [40, 40, 40, 40], maxZoom: 19, duration: 300 })
  }
  // 離原本的畫面很遠：照樣載入，提醒看坐標系統（0133；取代「不在臺灣就不載入」）
  const farText = far ? t('common.semi') + t('edit.vector.farFromView', { km: far.toLocaleString('en-US') }) : ''
  notice.value = { text: importSummary(name, r) + farText, error: !!far }
  // 通知列只顯示一行，提醒在後半：直接展開
  if (far) void nextTick(() => (noticeWide.value = true))
  afterTempChange()
  void offerRestore(name, added)
  // 存過的定位檔（3c3）：照它放上主地圖；查的時候出錯只說明
  if (saved?.error) notice.value = { text: t('edit.couldNotCheckSavedGeoreference', { r: importSummary(name, r) + farText, error: saved.error }), error: false }
  else if (saved?.record && added.length) {
    const more = await applySavedVector(added[0].fileId, saved.record)
    const placed = temps.value.some((t) => t.fileId === added[0].fileId && t.located && t.aligned)
    notice.value = { text: importSummary(name, r, placed) + more, error: false }
  }
}

// ---------------------------------------------------------------- 空的臨時圖層（使用者 2026-11-25：從零開始建立向量檔）
// 當成 0 筆、0 個欄位的檔（vectorImport.ts 的 blankResult；坐標系統記當地坐標系統；內部的平面坐標系統照地圖的位置、接回時照工作檔）：畫點線面、新增欄位、存在這台瀏覽器、輸出都跟讀入的檔一樣。
// 名稱只在建立時取；接回時從工作檔的鍵拆出代號與名稱（blankKeyOf）
const blankDialogOpen = ref(false)
const openBlankShas = computed(() => temps.value.filter((x) => x.blank).map((x) => x.sha256))
function addBlank(name: string, sha256: string, srid: number): TempLayer | null {
  if (!map) return null
  const file: VectorFileInfo = { size: 0, sha256, encoding: BLANK_ENCODING }
  const [tl] = tempLayersOf(name, blankResult(name, srid), crsChoices().local, colorOf(importCount++), file, true)
  labelFromWork(tl)
  map.addLayer(tl.layer)
  map.addLayer(tl.labels)
  temps.value = [...temps.value, tl]
  selectedTemp.value = tl.id
  afterTempChange()
  return tl
}
function createBlank(name: string) {
  if (!needTempEdit()) return
  blankDialogOpen.value = false
  const tl = addBlank(name, newBlankId(), planeSridAtMap(map?.getView().getCenter() ?? [0, 0]))
  if (!tl) return
  attr.open(tl.id)
  notice.value = { text: t('edit.blank.created', { name }), error: false }
}
async function resumeBlank(key: string) {
  blankDialogOpen.value = false
  const b = blankKeyOf(key)
  const rec = b ? await loadWork(key) : null
  if (!b || !rec) {
    notice.value = { text: t('edit.blank.cannotRead'), error: true }
    return
  }
  const tl = addBlank(b.name, b.sha256, planeSridOf(rec.srid))
  if (!tl) return
  attr.restore(tl.id, rec, rec.savedAt)
  attr.open(tl.id)
  tl.count = attr.workOf(tl.id)?.rows.length ?? 0
  temps.value = [...temps.value]
  zoomTo(tl.source.getExtent())
  notice.value = { text: t('edit.blank.resumed', { name: b.name }), error: false }
}

/**
 * CAD 文字的標註畫 Text 欄目前的值（使用者 2026-11-25「直接將 DXF 的 Text 值 label 在地圖上」）：
 * 從工作資料讀，屬性表改了、復原了跟著變；欄位刪掉了就沒有文字（照一般的點畫）
 */
function labelFromWork(tl: TempLayer) {
  tl.cad.text = (row) => {
    const w = attr.workOf(tl.id)
    const key = w?.origFields.find((f) => f.name === 'Text')?.key
    if (!w || !key || !w.field(key)) return null
    const v = w.rows[row]?.[key]
    return v === null || v === undefined || String(v).trim() === '' ? null : String(v)
  }
  // 一般向量檔選的標註欄位（使用者 2026-11-25）：照屬性表目前的值（布林寫成是／否）；欄位刪掉了就不標
  tl.label.text = (row) => {
    const w = attr.workOf(tl.id)
    const f = tl.label.field && w ? w.field(tl.label.field) : undefined
    if (!w || !f) return null
    const v = formatValue(f, w.rows[row]?.[f.key] ?? null)
    return v.trim() === '' ? null : v
  }
}

/** 標註欄位（圖層清單的［標註］）：null＝不標註 */
function setTempLabel(id: string, field: string | null) {
  const tl = temps.value.find((x) => x.id === id)
  if (!tl) return
  tl.label.field = field
  tl.labels.changed()
  temps.value = [...temps.value]
}
/** 選到的向量檔可以標註的欄位（屬性表目前的欄位，含新增、改名的） */
const labelFields = computed(() => {
  void attr.state.tick
  const tl = temps.value.find((x) => x.id === selectedTemp.value)
  const w = tl && tl.located ? attr.workOf(tl.id) : null
  return w ? w.fields.map((f) => ({ key: f.key, name: f.name })) : []
})

function updateTemp(id: string, patch: Partial<Pick<TempLayer, 'show' | 'snap' | 'transparency'>> & { cadColors?: boolean | null }) {
  temps.value = temps.value.map((t) => {
    if (t.id !== id) return t
    const { cadColors, ...rest } = patch
    const n = { ...t, ...rest }
    n.layer.setVisible(n.show)
    n.layer.setOpacity(1 - n.transparency / 100)
    // 照 CAD 顏色畫／一個檔一種顏色（V3）：樣式函式讀 cad.on
    if (typeof cadColors === 'boolean' && n.cad.on !== cadColors) {
      n.cad.on = cadColors
      n.layer.changed()
    }
    return n
  })
  afterTempChange()
}

/** 圖層清單的定位鈕：平移縮放到範圍（使用者 2026-11-19）。只有一個點時縮到 maxZoom */
function zoomTo(ext: number[] | null | undefined) {
  if (!map || !ext || isEmpty(ext) || !ext.every(Number.isFinite)) return
  map.getView().fit(ext, { padding: [40, 40, 40, 40], maxZoom: 19, duration: 300 })
}

function zoomToTemp(id: string) {
  zoomTo(temps.value.find((x) => x.id === id)?.source.getExtent())
}

function removeTemp(id: string) {
  tempEdit.forget(id)
  attr.forget(id)
  const t = temps.value.find((x) => x.id === id)
  if (t) { map?.removeLayer(t.layer); map?.removeLayer(t.labels) }
  temps.value = temps.value.filter((x) => x.id !== id)
  if (selectedTemp.value === id) selectedTemp.value = null
  afterTempChange()
}

// ---------------------------------------------------------------- 臨時圖層的屬性表與輸出（開發期程第 11 項 V1；決策紀錄第 43 條）
// 工作檔存在這台瀏覽器（方案 A）：改了自動存（attrCtl），重新讀入同一個檔時問要不要接著上次的編輯
const attr = createAttrCtl({
  getTemp: (id) => temps.value.find((x) => x.id === id),
  // 幾何改了（V2：改形狀、新增、刪除、復原、接回存過的）：地圖照平面坐標重畫那幾列
  onGeom: (id, rows) => {
    const tl = temps.value.find((x) => x.id === id)
    const w = attr.workOf(id)
    if (tl && w) syncTempRows(tl, w, rows)
    if (tempEdit.state.target === id) tempEdit.refresh()
  },
})

// 屬性表改了值（含復原、接回存過的）：CAD 文字的標註重畫
watch(() => attr.state.tick, () => {
  for (const tl of temps.value) if (tl.cad.text || tl.label.field) tl.labels.changed()
})

// ---------------------------------------------------------------- 臨時圖層的幾何編輯（開發期程第 11 項 V2；決策紀錄第 43 條）
// 右側「編輯對象」選了臨時圖層：屬性、編輯操作兩個分頁換成它的；一次只改一個，改的時候不選系統的圖徵、不能進對位模式
const tempEdit = createTempEdit({
  map: () => map,
  temp: (id) => temps.value.find((x) => x.id === id),
  ctl: attr,
  snapsOn: () => {
    tempSnapping = true
    resetSnaps()
  },
  snapsOff: () => {
    tempSnapping = false
    for (const s of snaps) map?.removeInteraction(s)
    snaps = []
    removePerpSnap()
  },
  traceSource,
  rebuildTrace: () => rebuildTraceSource(),
  setSketch: (f) => {
    sketch = f
    if (!f) perpSource.clear()
  },
  afterDraw: () => {
    lastDrawEnd = Date.now()
    holdDoubleClickZoom()
  },
  notice: (text, error = false) => (notice.value = { text, error }),
  prefs: () => prefs,
  closeTol: () => sys.value?.['edit.shared_vertex_m'].value ?? 0.05,
})
const dynInputEl = ref<HTMLInputElement | null>(null)
function onDynEnter() {
  tempEdit.dynEnter()
  // 移動做完工具就結束（輸入框跟著消失）；複製繼續放：游標留在輸入框，可以接著打下一份
}
/** 輸入框的 Esc：有字先清掉，沒字就結束工具（同地圖上的 Esc） */
function onDynEsc() {
  if (tempEdit.state.dyn.text) {
    tempEdit.state.dyn.text = ''
    tempEdit.state.dyn.error = ''
    return
  }
  dynInputEl.value?.blur()
  tempEdit.cancel()
}
/** 編輯對象可以選的臨時圖層（已經有位置的） */
const editableTemps = computed(() => tempRows.value.filter((r) => r.located))
/** 切換編輯對象：''＝系統圖徵 */
function setEditTarget(id: string) {
  if (!needTempEdit()) return
  if (!id) return endTempEdit()
  if (georef.value) {
    notice.value = { text: t('edit.temp.notWhileGeoref'), error: true }
    return
  }
  if (dirty.value || busyReason()) {
    notice.value = { text: busyReason() ?? t('edit.featureHasUnsavedChangesSave4'), error: true }
    return
  }
  closeOverlap()
  clearSelection()
  if (tempEdit.begin(id)) {
    rightOpen.value = true
    rightTab.value = 'ops'
  }
}
/**
 * 左側清單選了臨時圖層（使用者 2026-11-29）：右邊正在編輯某個臨時圖層時，換成編輯選到的這一個（已定位的向量檔才行）；
 * 正在編輯系統圖徵時不切過去（使用者選「只在臨時圖層之間同步」）。反方向（右邊換了編輯對象，左邊跟著選）在下面的 watch
 */
function selectTemp(id: string) {
  selectedTemp.value = id
  const cur = tempEdit.state.target
  if (!cur || cur === id || !editableTemps.value.some((r) => r.id === id)) return
  const tab = rightTab.value
  setEditTarget(id)
  if (tempEdit.state.target === id) rightTab.value = tab   // 臨時圖層之間換：留在原本的頁籤
}
watch(() => tempEdit.state.target, (id) => {
  if (id) selectedTemp.value = id
})
function endTempEdit() {
  const id = tempEdit.state.target
  tempEdit.end()
  if (id) notice.value = { text: t('edit.temp.ended', { title: tempTitle(id) }), error: false }
}
const tempSaved = computed(() => {
  const id = tempEdit.state.target
  const st = id ? attr.state.saved[id] : undefined
  if (!st || st.ok === null) return t('edit.attr.notChangedYet')
  if (!st.ok) return t('edit.attr.saveFailed')
  return t('edit.attr.savedAt', { time: new Date(st.at!).toLocaleTimeString('zh-TW', { hour: '2-digit', minute: '2-digit', hour12: false, timeZone: 'Asia/Taipei' }) })
})
/** ［儲存］：馬上存到這台瀏覽器（平常改了 0.6 秒後自動存），編輯照樣繼續 */
async function saveTempNow() {
  const id = tempEdit.state.target
  if (!id) return
  await attr.persist(id)
  const st = attr.state.saved[id]
  notice.value = st?.ok ? { text: t('edit.temp.savedNow', { title: tempTitle(id) }), error: false } : { text: t('edit.attr.saveFailed'), error: true }
}
const tempCanUndo = computed(() => {
  void attr.state.tick
  const id = tempEdit.state.target
  return !!(id && attr.workOf(id)?.canUndo)
})
const ATTR_H_KEY = 'fgis.edit.attrHeight'
function readAttrHeight(): number {
  try {
    const n = Number(localStorage.getItem(ATTR_H_KEY))
    if (Number.isFinite(n) && n >= 140) return n
  } catch {
    // 讀不到：用預設
  }
  return 320
}
const attrHeight = ref(readAttrHeight())
watch(attrHeight, (h) => {
  try {
    localStorage.setItem(ATTR_H_KEY, String(h))
  } catch {
    // 存不了就算了（只是個人偏好）
  }
})
const attrDialog = ref<{ kind: 'fields' | 'fill' | 'export' | 'import'; id: string } | null>(null)
const workDialog = ref<{ mode: 'restore'; fileName: string; items: RestoreItem[]; recs: { id: string; rec: WorkRecord }[] } | { mode: 'manage' } | null>(null)
let attrBox: DragBox | null = null
/**
 * 地圖的滑鼠模式（使用者 2026-11-25「預設是啟用地圖平移模式，點滑鼠箭頭按鈕時則切換到選取圖徵模式」）：
 * pan＝拖曳平移（預設）；select＝拖曳是框選臨時圖層。單點兩種模式都照樣選圖徵（使用者選的）
 */
let boxTool: DragBox | null = null
const mapMode = ref<'pan' | 'select'>('pan')
let lastClickShift = false
const tempTitle = (id: string) => temps.value.find((x) => x.id === id)?.title ?? ''

/** 屬性表開著（目前的表、沒收起、在主地圖上顯示中）時，地圖點選與框選的對象 */
function attrPickTemp(): TempLayer | null {
  const id = attr.state.active
  if (!id || attr.state.collapsed || georef.value) return null
  const tl = temps.value.find((x) => x.id === id)
  return tl && tl.located && tl.show ? tl : null
}

/** 地圖點選與框選的臨時圖層：編輯對象是臨時圖層時是它（顯示中才選得到），否則照屬性表 */
function pickTemp(): TempLayer | null {
  const id = tempEdit.state.target
  if (id && !georef.value) {
    const tl = temps.value.find((x) => x.id === id)
    return tl && tl.located && tl.show ? tl : null
  }
  return attrPickTemp()
}

function attrPick(tl: TempLayer, pixel: number[], add: boolean) {
  let row: number | null = null
  map?.forEachFeatureAtPixel(pixel, (f) => {
    row = f.get('__row') as number
    return true
  }, { hitTolerance: 5, layerFilter: (l) => l === tl.layer || l === tl.labels })
  if (row === null) {
    if (!add) attr.clearSelection(tl.id)
    return
  }
  attr.select(tl.id, [row], add ? 'toggle' : 'set', true)
}

/** 點選、框選得到的臨時圖層：在主地圖上、顯示中（對位模式中不選） */
const pickableTemps = (): TempLayer[] => (georef.value ? [] : temps.value.filter((x) => x.located && x.show))
/** Ctrl＋拖曳的框選什麼時候有作用：有顯示中的臨時圖層 */
const canBoxTemps = () => pickableTemps().length > 0

/** 這一點的臨時圖層圖徵（含標註）；同時點到好幾個圖層時優先 prefer（屬性表開著的那個），其次最上面的 */
function tempHitAt(pixel: number[], prefer: TempLayer | null): { tl: TempLayer; row: number } | null {
  const list = pickableTemps()
  if (!map || !list.length) return null
  const hits: { tl: TempLayer; row: number }[] = []
  map.forEachFeatureAtPixel(pixel, (f, layer) => {
    const tl = list.find((x) => x.layer === layer || x.labels === layer)
    if (tl && !hits.some((h) => h.tl === tl)) hits.push({ tl, row: f.get('__row') as number })
  }, { hitTolerance: 5, layerFilter: (l) => list.some((x) => x.layer === l || x.labels === l) })
  return hits.find((h) => h.tl === prefer) ?? hits[0] ?? null
}

/** 選一筆：那個圖層變成清單上選到的圖層、打開它的屬性表並捲到那一列；沒按 Shift 時其他臨時圖層的選取清掉 */
function pickTempRow(tl: TempLayer, row: number, add: boolean) {
  if (!add) for (const x of temps.value) if (x.id !== tl.id) attr.clearSelection(x.id)
  if (attr.state.active !== tl.id || attr.state.collapsed) attr.open(tl.id)
  attr.select(tl.id, [row], add ? 'toggle' : 'set', true)
  selectedTemp.value = tl.id
}

/**
 * 框選（Ctrl＋拖曳、框選模式）：編輯對象是臨時圖層時只選它，否則所有顯示中的臨時圖層。
 * 沒按 Shift 時框外的取消；選到的圖層打開屬性表（屬性表開著的那個有選到就留著，否則換到第一個選到的）
 */
function boxSelectTemps(box: Extent, crossing: boolean, add: boolean) {
  const target = tempEdit.state.target ? pickTemp() : null
  const list = tempEdit.state.target ? (target ? [target] : []) : pickableTemps()
  let first: TempLayer | null = null
  let activeHit = false
  for (const tl of list) {
    const rows = rowsInBox(tl.source.getFeatures(), box, crossing)
    if (rows.length) {
      first ??= tl
      if (tl.id === attr.state.active) activeHit = true
      attr.select(tl.id, rows, add ? 'add' : 'set', tl.id === attr.state.active)
    } else if (!add) attr.clearSelection(tl.id)
  }
  if (!first || tempEdit.state.target) return
  if (!activeHit || attr.state.collapsed) {
    attr.open(first.id)
    const rows = [...first.selected]
    if (rows.length) attr.select(first.id, rows, 'add', true)
  }
  selectedTemp.value = activeHit ? attr.state.active : first.id
}

/** 正在用會吃滑鼠的工具（畫、改形狀、輔助工具、對位等）：選取模式的拖曳不接手，讓它照常平移 */
function mapToolBusy(): boolean {
  return !!georef.value || tempEdit.busy() || !!draw || editingShape.value || !!helperTool.value || mergeMode.value || !!jxTool.value
    || !!partTool.value || !!lineTool.value || !!areaMerge.value || !!splitting.value || !!relPick.value || !!pick.value
}

/** 縮放到選到的圖徵 */
function zoomAttrSelection(id: string) {
  const tl = temps.value.find((x) => x.id === id)
  if (!tl) return
  const ext = createEmpty()
  for (const f of tl.source.getFeatures()) {
    const g = f.getGeometry()
    if (g && tl.selected.has(f.get('__row') as number)) extend(ext, g.getExtent())
  }
  zoomTo(ext)
}

/** 讀入的檔有存在這台瀏覽器的工作檔（筆數也一樣）：問要不要接著用 */
async function offerRestore(fileName: string, added: TempLayer[]) {
  const recs: { id: string; rec: WorkRecord }[] = []
  for (const tl of added) {
    const rec = await loadWork(workKey(tl.sha256, tl.encoding, tl.layerName))
    if (rec && rec.count === tl.plane.features.length) recs.push({ id: tl.id, rec })
  }
  if (!recs.length) return
  workDialog.value = {
    mode: 'restore', fileName, recs,
    items: recs.map(({ id, rec }) => ({
      tempId: id, title: tempTitle(id), savedAt: rec.savedAt, cells: rec.cells.length, added: rec.fields.filter((f) => /^a\d+$/.test(f.key)).length,
      // 形狀（V2）：改過的與新增的（geoms）＋刪除的原檔列
      shapes: new Set([...(rec.geoms ?? []).map(([r]) => r), ...(rec.deleted ?? [])]).size,
    })),
  }
}
function restoreWork(go: boolean) {
  const d = workDialog.value
  if (!d || d.mode !== 'restore') return
  for (const { id, rec } of d.recs) {
    if (go) attr.restore(id, rec, rec.savedAt)
    else void deleteWork(rec.key)
  }
  if (go && d.recs[0]) attr.open(d.recs[0].id)
  workDialog.value = null
  notice.value = { text: go ? t('edit.work.restored', { n: d.recs.length }) : t('edit.work.restarted'), error: false }
}
// 離開頁面前把還沒存的存掉（盡力而為：IndexedDB 是非同步的）
window.addEventListener('pagehide', () => attr.flush())

// ---------------------------------------------------------------- 參考影像（臨時圖層；開發期程第 4 項 3a，決策紀錄第 35 條）
// 只在瀏覽器讀、不上傳也不存；有坐標的放上主地圖（底圖之上、圖磚之下），沒有坐標的列在清單、標「尚未定位」（等 3b 對位）
const refImages = shallowRef<RefImage[]>([])
const imageRows = computed(() => refImages.value.map(imageRowOf))
const imageDialogOpen = ref(false)
/** 我的定位檔（0105） */
const georefFilesOpen = ref(false)
// 「已載入」：影像與向量檔分開認（鍵是「種類:SHA-256」）
const loadedShas = computed(() => [...refImages.value.map((m) => `image:${m.sha256}`), ...temps.value.map((t) => `vector:${t.sha256}`)])
/** 我的定位檔：影像與向量檔的一起列（新的在前） */
async function loadAllGeorefs(): Promise<GeorefSummary[]> {
  const [a, b] = await Promise.all([api.georefList('image'), api.georefList('vector')])
  return [...a, ...b].sort((x, y) => y.updatedAt.localeCompare(x.updatedAt))
}

// 一次可以讀好幾張：對話窗每讀好一張送一次，全部成功後自己關閉（有失敗的留在對話窗）
function onImageLoaded(img: RefImage) {
  refImages.value = [...refImages.value, img]
  selectedTemp.value = img.id
  if (img.layer && map) {
    map.addLayer(img.layer)
    // 不在畫面裡：移過去看（太大的縮到看得到全部）
    if (img.extent3857 && !intersects(img.extent3857, map.getView().calculateExtent(map.getSize()))) {
      map.getView().fit(img.extent3857, { padding: [40, 40, 40, 40], maxZoom: 19, duration: 300 })
    }
  }
  notice.value = { text: img.located ? t('edit.imageLoaded', { title: img.title }) : t('edit.imageLoadedNoCoordinatesNot', { title: img.title }), error: false }
}

function updateImage(id: string, patch: Partial<Pick<RefImage, 'show' | 'transparency'>>) {
  refImages.value = refImages.value.map((m) => {
    if (m.id !== id) return m
    const n = { ...m, ...patch }
    n.layer?.setVisible(n.show)
    n.layer?.setOpacity(1 - n.transparency / 100)
    return n
  })
}

function zoomToImage(id: string) {
  zoomTo(refImages.value.find((x) => x.id === id)?.extent3857)
}

// ---------------------------------------------------------------- 對位模式（開發期程第 4 項 3b；決策紀錄第 35 條 2026-11-05 補充「介面」）
// ［對位］作用在臨時圖層裡選取中的影像；主畫面分成左邊的來源影像、中間的主地圖、右邊的控制點側邊欄，圖層區與編輯面板藏起來（v-show：編輯中的表單不會丟）
// 選取中的臨時圖層（影像或讀入的向量檔，一次一個；使用者 2026-11-22 要所有臨時圖層都能選）。［對位］只認影像（向量檔的對位 3c 還沒做）
const selectedTemp = ref<string | null>(null)
const georef = shallowRef<GeorefSession | null>(null)
// 屬性表的框選只在屬性表開著時有作用（寫在 georef 之後：watch 一建立就會讀它，寫在前面是 TDZ）
watch(() => [attr.state.active, attr.state.collapsed, georef.value, temps.value, tempEdit.state.target], () => attrBox?.setActive(canBoxTemps()))
// 進對位模式時回到平移（對位要在主地圖上拖曳找控制點）
watch(() => georef.value, (g) => { if (g) mapMode.value = 'pan' })
/** 對位窗格的 key：換了對象就重建 */
const georefKey = computed(() => (georef.value ? `${georef.value.kind}:${georef.value.image?.id ?? georef.value.vector?.id}` : ''))
const georefUrl = ref<string | null>(null)

/** 編輯操作進行中不能進對位模式（主地圖的點選會被兩邊搶） */
function busyReason(): string | null {
  if (tempEdit.busy()) return t('edit.finishCancelCurrentEditingOperation')
  if (draw || editingShape.value || partTool.value || lineTool.value || splitting.value || areaMerge.value || helperTool.value || mergeMode.value || jxTool.value || pick.value || relPick.value) {
    return t('edit.finishCancelCurrentEditingOperation')
  }
  return null
}

async function enterGeoref() {
  if (!needTempEdit()) return
  if (!map || georef.value) return
  const img = refImages.value.find((x) => x.id === selectedTemp.value)
  const tmp = img ? null : temps.value.find((x) => x.id === selectedTemp.value)
  if (!img && !tmp) return
  if (tmp?.blank) return   // 從零建立的空圖層本來就有坐標，沒有要對位的原檔
  const busy = busyReason()
  if (busy) { notice.value = { text: busy, error: true }; return }
  closeOverlap()
  // 對位面板開著時不能改幾何（決策紀錄第 43 條 V2）：編輯對象切回系統圖徵
  if (tempEdit.state.target) tempEdit.end()
  const { createGeorefSession } = await import('./georefSession')
  if (tmp) {
    // 向量檔（3c2）：同一個檔的圖層一起對位（決策紀錄第 35 條：對位單位是整個檔）
    const { vectorSubjectOf } = await import('./georefVector')
    const layers = temps.value.filter((t) => t.fileId === tmp.fileId)
    const subject = vectorSubjectOf(layers, vectorGeorefs.get(tmp.fileId) ?? null)
    if (!subject) { notice.value = { text: t('edit.hasNoCoordinatesGeoreference', { fileName: tmp.fileName }), error: true }; return }
    georef.value = createGeorefSession({ vector: subject, map, outlierLimit: sys.value?.['edit.georef_outlier_m'].value ?? 1, zIndex: REF_IMAGE_Z, store: vectorStore(subject), snapAt: georefSnapOn(tmp.fileId) })
    // 有位置的：不在畫面裡就移過去
    const ext = createEmpty()
    for (const l of layers) { const e = l.located ? l.source.getExtent() : null; if (e) extend(ext, e) }
    if (!isEmpty(ext) && !intersects(ext, map.getView().calculateExtent(map.getSize()))) zoomTo(ext)
    return
  }
  if (!img) return
  georefUrl.value = img.objectUrl
  georef.value = createGeorefSession({ image: img, map, outlierLimit: sys.value?.['edit.georef_outlier_m'].value ?? 1, zIndex: REF_IMAGE_Z, url: georefUrl, store: georefStore(img), snapAt: georefSnapOn() })
  if (!img.objectUrl) {
    try {
      const { alignUrl } = await import('./refImageLoad')
      const url = await alignUrl(img)
      img.objectUrl = url   // 移除影像時一起釋放
      if (georef.value?.image === img) georefUrl.value = url
      else URL.revokeObjectURL(url)
    } catch (e) {
      if (georef.value?.image === img) georef.value.message.value = { text: t('edit.imageCannotRead', { message: (e as Error).message }), error: true }
    }
  }
  // 地圖還沒有影像的位置時不移動；有的話移過去
  if (img.extent3857 && !intersects(img.extent3857, map.getView().calculateExtent(map.getSize()))) zoomTo(img.extent3857)
}

/** 定位檔存進系統（3b2）：自己的一份，以影像的 SHA-256 認；回來的時間換成畫面的格式 */
// 對位時主地圖點目標點、拖曳目標點的吸附（開發期程第 4 項 3b1「還沒做的」；2026-11-22）：和編輯時同一套圖層
// （圖層清單上吸附開著、顯示中的圖層、臨時圖層、輔助點線與交點），吸附距離同個人設定。
// 地圖的點擊事件比互動先送出，掛在地圖上的 Snap 改不到點擊的坐標，所以 Snap 掛上去但不啟用（只拿它的索引），
// 點擊、拖曳時直接呼叫 snapTo。圖層只吸頂點不吸邊（控制點要對準角、路口；沿邊滑動的位置沒有意義）；輔助線照編輯時（含交點）。
let georefSnaps: Snap[] = []
/** exceptFile：對位中的向量檔，它自己的圖層不吸 */
function georefSnapOn(exceptFile?: string): SnapAt | undefined {
  georefSnapOff()
  if (!map || !layers) return undefined
  const list: Snap[] = []
  for (const k of snapKinds(prefs)) if (layers.sources[k]) list.push(new Snap({ source: layers.sources[k], pixelTolerance: snapPx.value, edge: false }))
  for (const src of tempSnapSources(exceptFile)) list.push(new Snap({ source: src, pixelTolerance: snapPx.value, edge: false }))
  list.push(...helperSnapInteractions())
  for (const s of list) { s.setActive(false); map.addInteraction(s) }
  georefSnaps = list
  const m = map
  // 和編輯時同一個先後：後加入的先吸（輔助點線），前面的（圖層）遇到附近的角再改吸到角
  return (pixel, coord) => {
    let px = pixel
    let c = coord
    let hit = false
    for (let i = georefSnaps.length - 1; i >= 0; i--) {
      const r = georefSnaps[i].snapTo(px, c, m)
      if (r?.vertex && r.vertexPixel) { c = r.vertex.slice(0, 2); px = r.vertexPixel; hit = true }
    }
    return hit ? c : null
  }
}
function georefSnapOff() {
  for (const s of georefSnaps) map?.removeInteraction(s)
  georefSnaps = []
}

function georefStore(img: RefImage): GeorefStore {
  return async (d) => {
    const { cleanPoint, recordFromSaved } = await import('./georefFile')
    const saved = await api.saveGeoref(img.sha256, {
      kind: 'image', fileName: img.title, fileSize: img.size, width: img.width, height: img.height,
      method: d.method, srid: d.srid, points: d.points.map(cleanPoint), ...(d.origin ? { origin: d.origin } : {}),
    })
    const r = recordFromSaved(saved)
    if ('error' in r) throw new Error(r.error)
    return r
  }
}
/** 向量檔的定位檔存進系統（3c3）：自己的一份，以檔案的 SHA-256 認；帶讀入選項與各圖層 */
function vectorStore(v: VectorSubject): GeorefStore {
  return async (d) => {
    const { cleanPoint, recordFromSaved } = await import('./georefFile')
    const saved = await api.saveGeoref(v.sha256, {
      kind: 'vector', fileName: v.title, fileSize: v.size, width: null, height: null, vector: v.meta,
      method: d.method, srid: d.srid, points: d.points.map(cleanPoint), ...(d.origin ? { origin: d.origin } : {}),
    })
    const r = recordFromSaved(saved)
    if ('error' in r) throw new Error(r.error)
    return r
  }
}
/** 載入影像時查自己存過的定位檔（3b2；只認 SHA-256）：查到就照它放上主地圖 */
async function lookupGeoref(sha256: string): Promise<GeorefRecord | null> {
  const saved = await api.georef(sha256)
  if (!saved) return null
  const { recordFromSaved } = await import('./georefFile')
  const r = recordFromSaved(saved)
  if ('error' in r) throw new Error(t('edit.savedGeoreferenceFileBroken', { error: r.error }))
  return r
}

// ---------------------------------------------------------------- 輸出對位好的影像（決策紀錄第 35 條「輸出對位好的影像」）
// 兩個入口：對位側邊欄（目前控制點表的結果，含還沒儲存的）、臨時圖層的影像資訊（主地圖上現在的位置）
type ExportReq = { srid: number; title: string; width: number; height: number; transform: { forward: (p: [number, number]) => [number, number]; inverse: (p: [number, number]) => [number, number] }; sourceLabel: string; getSource: () => Promise<SourceImage> }
const exportReq = shallowRef<ExportReq | null>(null)
/** 輸出用的原圖像素：一律從原檔解碼（主地圖上顯示的那張可能是重新壓縮過的 JPG） */
async function sourceOf(img: RefImage): Promise<SourceImage> {
  const { decodePixels } = await import('./refImageLoad')
  return decodePixels(img)
}
async function openExportFromSession() {
  const s = georef.value
  const tf = s?.analysis.value.transform
  if (!s || !tf || !s.image) return
  const im = s.image
  const { methodName } = await import('./georefTable')
  const m = s.analysis.value.methodUsed
  const name = m ? methodName(m) : ''
  exportReq.value = {
    srid: s.srid.value, title: im.title, width: im.width, height: im.height, transform: tf,
    sourceLabel: t('edit.currentResultControlPointTable', { name, n: s.analysis.value.used.length, dirty: s.dirty.value ? t('edit.includingUnsavedChanges') : '' }),
    getSource: () => sourceOf(im),
  }
}
async function openExportForImage(id: string) {
  const img = refImages.value.find((x) => x.id === id)
  if (!img || !img.located) return
  const { checkAlign, fileTransformOf, imageSrid } = await import('./georefApply')
  const { methodName } = await import('./georefTable')
  const srid = imageSrid(img, img.aligned ? img.georef : null) ?? img.georef?.srid ?? 3826
  const fileT = fileTransformOf(img.geoTransform, img.epsg, srid)
  let transform: ExportReq['transform'] | null = null
  let sourceLabel = ''
  if (img.aligned && img.georef) {
    const chk = checkAlign(img.georef.method, img.georef.points, fileT, img.width, img.height)
    if ('step' in chk) { notice.value = { text: t('edit.cannotExport', { title: chk.title }), error: true }; return }
    transform = chk.transform
    const n = img.georef.points.filter((p) => p.enabled && p.x !== null && p.y !== null).length
    sourceLabel = t('edit.controlPointGeoreferencingPoints', { methodUsed: methodName(chk.methodUsed), n, savedAt: img.georef.savedAt })
  } else if (fileT) {
    transform = fileT
    sourceLabel = t('edit.coordinatesFileEpsg', { world: img.georefFrom === 'world' ? t('edit.worldFile') : t('edit.embeddedFile'), epsg: img.epsg })
  }
  if (!transform) { notice.value = { text: t('edit.imageHasNoPositionYet'), error: true }; return }
  exportReq.value = { srid, title: img.title, width: img.width, height: img.height, transform, sourceLabel, getSource: () => sourceOf(img) }
}

// 來源影像與主地圖之間的分隔條（使用者 2026-11-22：「做個可以拖曳的捲簾調整功能」；paneSplit.ts）。
// 兩個窗格照比例分寬度（flex-grow）；拖曳中只改畫面，放開才存進個人設定（不在每次移動都寫 localStorage）。
// 兩邊的地圖都由 OpenLayers 自己的 ResizeObserver 跟著改尺寸
const splitLive = ref<number | null>(null)
const georefSplit = computed(() => splitLive.value ?? prefs.georefSplit)
function onSplitDown(e: PointerEvent) {
  if (e.button !== 0) return
  const bar = e.currentTarget as HTMLElement
  const prev = bar.previousElementSibling?.getBoundingClientRect()
  const next = bar.nextElementSibling?.getBoundingClientRect()
  if (!prev?.width || !next?.width) return
  e.preventDefault()
  bar.setPointerCapture(e.pointerId)   // 拖過兩邊的地圖時，事件不會跑到地圖去
  const move = (ev: PointerEvent) => (splitLive.value = splitAt(ev.clientX, prev.left, next.right))
  const up = () => {
    bar.removeEventListener('pointermove', move)
    bar.removeEventListener('pointerup', up)
    bar.removeEventListener('pointercancel', up)
    if (splitLive.value !== null) prefs.georefSplit = splitLive.value
    splitLive.value = null
  }
  bar.addEventListener('pointermove', move)
  bar.addEventListener('pointerup', up)
  bar.addEventListener('pointercancel', up)
}
function onSplitKey(e: KeyboardEvent) {
  const v = splitByKey(prefs.georefSplit, e.key)
  if (v === null) return
  e.preventDefault()
  prefs.georefSplit = v
}

function exitGeoref() {
  georefSnapOff()
  georef.value?.dispose()
  georef.value = null
  georefUrl.value = null
}

function onGeorefSaved(rec: GeorefRecord) {
  // 超過每人保留的份數、自動刪掉舊的（0106）：編輯頁上方也說（執行對位後側邊欄就關了）
  if (rec.evicted?.length) {
    void import('./georefFile').then(({ evictedNote }) => { const t = evictedNote(rec.evicted); if (t) notice.value = { text: t, error: false } })
  }
  const vec = georef.value?.vector
  if (vec) { vectorGeorefs.set(vec.id, rec); return }
  const img = georef.value?.image
  if (!img) return
  img.georef = rec
  refImages.value = [...refImages.value]
}

async function onGeorefExecuted(r: RunResult) {
  if (r.kind === 'vector') return applyVectorGeoref(r)
  const img = georef.value?.image
  if (!img || !map) return
  if (img.layer) {
    map.removeLayer(img.layer)
    img.layer.dispose()
  }
  r.layer.set('refImageId', img.id)
  r.layer.setOpacity(1 - img.transparency / 100)
  map.addLayer(r.layer)
  const { alignedNote } = await import('./georefApply')
  Object.assign(img, {
    layer: r.layer, located: true, aligned: true, extent3857: r.extent3857,
    note: alignedNote(img.width, img.height, r.method, r.record.points, r.record.savedAt),
  })
  refImages.value = [...refImages.value]
  exitGeoref()
  notice.value = { text: t('edit.georeferenced', { title: img.title }), error: false }
}

// 向量檔的對位結果（3c2）：這次編輯裡記著（再進對位模式接回控制點）；存進系統是 3c3
const vectorGeorefs = new Map<string, VectorGeoref>()
/** 執行對位（向量檔）：整個檔的圖層換成轉換後的幾何（從原本的平面坐標算），尚未定位的放上主地圖 */
async function applyVectorGeoref(r: Extract<RunResult, { kind: 'vector' }>) {
  const vec = georef.value?.vector
  if (!vec || !map) return
  exitGeoref()   // 先結束對位（還原原本圖層的顯示），再換幾何
  const aligned = await placeVector(vec.layers.map((l) => l.id), r.forward, r.inverse, r.srid, r.record)
  vectorGeorefs.set(vec.id, r.record)
  notice.value = { text: t('edit.georeferencedLayers', { title: vec.title, n: vec.layers.length, aligned }), error: false }
}
/** 同一個檔的圖層換成轉換後的幾何、放上主地圖（執行對位、載入時照存過的定位檔，都走這裡）；回對位的說明 */
async function placeVector(layerIds: string[], forward: (p: [number, number]) => [number, number], inverse: (p: [number, number]) => [number, number], srid: number, rec: GeorefRecord): Promise<string> {
  const m = map!
  const [{ transformedFeatures }, { methodName }] = await Promise.all([import('./georefVector'), import('./georefTable')])
  const ids = new Set(layerIds)
  const n = rec.points.filter((p) => p.enabled && p.x !== null && p.y !== null).length
  const aligned = t('edit.points', { method: methodName(rec.method), n, savedAt: rec.savedAt })
  temps.value = temps.value.map((t) => {
    if (!ids.has(t.id)) return t
    t.source.clear()
    t.source.addFeatures(transformedFeatures(t, forward, srid))
    if (!t.located) { m.addLayer(t.layer); m.addLayer(t.labels) }
    t.layer.setVisible(true)
    // 本地坐標的放上地圖後照一般圖層：顯示、吸附打開
    return { ...t, located: true, show: true, snap: t.located ? t.snap : true, aligned, forward, inverse, srid }
  })
  afterTempChange()
  const ext = createEmpty()
  for (const t of temps.value) { const e = ids.has(t.id) ? t.source.getExtent() : null; if (e) extend(ext, e) }
  if (!isEmpty(ext) && !intersects(ext, m.getView().calculateExtent(m.getSize()))) zoomTo(ext)
  return aligned
}

/**
 * 讀入向量檔時查到自己存過的定位檔（3c3；對話窗只認 SHA-256）：讀入的坐標系統與圖層名稱、筆數也一樣才照它放上主地圖
 * （坐標系統不同，來源坐標整個不一樣）。算不出轉換、有翻面時不放，說明原因，按［對位］可以接回控制點修正。回說明文字
 */
async function applySavedVector(fileId: string, saved: GeorefSaved): Promise<string> {
  const layers = temps.value.filter((t) => t.fileId === fileId)
  const [{ recordFromSaved, sameLayers, srsName }, { vectorSubjectOf }, { analyzeVector }] = await Promise.all([import('./georefFile'), import('./georefVector'), import('./georefTable')])
  const v = vectorSubjectOf(layers, null)
  if (!v || !saved.vector) return ''
  if (saved.vector.srs !== v.meta.srs) return t('edit.savedGeoreferenceFileWasRead', { srs: srsName(saved.vector.srs), srs2: srsName(v.meta.srs) })
  if (!sameLayers(saved.vector.layers, v.meta.layers)) return t('edit.layerNamesCountsSavedGeoreference')
  const rec = recordFromSaved(saved)
  if ('error' in rec) return t('edit.savedGeoreferenceFileBrokenWas', { error: rec.error })
  vectorGeorefs.set(fileId, rec)
  const a = analyzeVector(rec.points, sys.value?.['edit.georef_outlier_m'].value ?? 1, v.box)
  if (!a.transform) return t('edit.noTransformationCouldComputedSaved', { countText: a.error ?? a.countText })
  if (a.fold?.folded) return t('edit.savedGeoreferenceFileFoldsOver', { foldNote: a.foldNote })
  const aligned = await placeVector(layers.map((l) => l.id), a.transform.forward, a.transform.inverse, rec.srid, rec)
  return t('edit.placedMainMapUsingSaved', { aligned })
}

function removeImage(id: string) {
  const m = refImages.value.find((x) => x.id === id)
  if (m?.layer) {
    map?.removeLayer(m.layer)
    m.layer.dispose()
  }
  if (m?.objectUrl) URL.revokeObjectURL(m.objectUrl)
  refImages.value = refImages.value.filter((x) => x.id !== id)
  if (selectedTemp.value === id) selectedTemp.value = null
}

// ---------------------------------------------------------------- 水系線的反轉方向、截斷、接合（23-3；決策紀錄第 23 條 2026-10-25 補充）
// 反轉方向改的是選取的這條線（存檔才生效，照一般的改形狀）；截斷、接合預覽後按確定就存（同拆開、合併）。
// 形狀在 lineParts.ts 算，資料庫（0053）只檢查沒有改到形狀
type LineTool = 'reverse' | 'cut' | 'join'
const LINE_TOOL_NAME: Record<LineTool, string> = { reverse: t('edit.reverseDirection'), cut: t('edit.cut'), join: t('edit.join') }
const lineTool = ref<LineTool | null>(null)
const cutPreview = shallowRef<{ keep: Path[]; take: Path[] } | null>(null)
// otherWater：另一條線屬於別筆時那一筆（水系或新圖層的圖徵；版本號用來 Merge）
const joinPreview = shallowRef<{ other: Feature<OlGeometry>; otherWater: { id: number; name: string | null; version: number } | null; paths: Path[]; reversed: boolean } | null>(null)
const lineToolReady = computed(() => (lineTool.value === 'cut' && !!cutPreview.value) || (lineTool.value === 'join' && !!joinPreview.value))
const lineToolSource = new VectorSource()
const lineToolLayer = new VectorLayer({
  source: lineToolSource,
  zIndex: 71,
  style: new Style({ stroke: new Stroke({ color: '#e8590c', width: 6, lineDash: [12, 6] }) }),
})

function selectedPaths(): Path[] | null {
  const g = selection.value?.feature.getGeometry() as Shaped | undefined
  if (!g || (g.getType() !== 'LineString' && g.getType() !== 'MultiLineString')) return null
  return pathsOf(g.getType() as 'LineString' | 'MultiLineString', g.getCoordinates() as Path | Path[])
}

function startLineTool(tool: LineTool) {
  if (!needFeatEdit()) return
  const sel = selection.value
  if (!sel || !isLine(sel.kind) || sel.id === null) return
  const paths = selectedPaths()
  if (!paths) return
  if (tool !== 'reverse' && dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave8', { t: LINE_TOOL_NAME[tool] }), error: true }
    return
  }
  if (splitting.value) cancelSplit()
  stopHelper()
  if (tool === 'reverse' && paths.length === 1) {
    reverseAt(paths, 0)
    return
  }
  stopEditing()
  lineTool.value = tool
  cutPreview.value = null
  joinPreview.value = null
  lineToolSource.clear()
  notice.value = {
    text: tool === 'reverse' ? t('edit.reverseDirectionClickSectionReverse')
      : tool === 'cut' ? t('edit.cutClickPointLineBreak')
        : t('edit.joinClickOtherLineConnect'),
    error: false,
  }
}

function stopLineTool() {
  lineTool.value = null
  cutPreview.value = null
  joinPreview.value = null
  lineToolSource.clear()
}

function reverseAt(paths: Path[], i: number) {
  const sel = selection.value!
  sel.feature.setGeometry(new MultiLineString(reversePathAt(paths, i)))
  geomDirty.value = true
  stopLineTool()
  notice.value = { text: t('edit.reversedDirectionArrowsShowDrawing', { n: paths.length > 1 ? t('edit.section', { i: i + 1 }) : t('edit.line3') }), error: false }
}

function lineToolClick(pixel: number[], at: Coord) {
  const sel = selection.value
  const paths = selectedPaths()
  if (!map || !layers || !sel || sel.id === null || !paths || !lineTool.value) return
  const tol = MODIFY_PX * (map.getView().getResolution() ?? 1)
  const eps = tolAt('edit.shared_vertex_m', at[1])
  if (lineTool.value === 'reverse') {
    const i = pathIndexAt(paths, at, tol)
    if (i < 0) {
      notice.value = { text: t('edit.clickSectionLineReverse'), error: true }
      return
    }
    reverseAt(paths, i)
    return
  }
  if (lineTool.value === 'cut') {
    const r = cutLine(paths, at, tol, eps)
    if ('error' in r) {
      notice.value = { text: r.error, error: true }
      return
    }
    cutPreview.value = r
    lineToolSource.clear()
    lineToolSource.addFeature(new OlFeature(new MultiLineString(r.take)))
    notice.value = { text: t('edit.orangeSectionsWillBecomeNew', { n: r.take.length, keep: r.keep.length }), error: false }
    return
  }
  // 接合：點另一條同一圖層的線（可以是別筆的；水系線、新圖層的線）
  let hit: Feature<OlGeometry> | undefined
  map.forEachFeatureAtPixel(pixel, (f, layer) => {
    if (!hit && layer?.get('editKind') === sel.kind && Number(f.getId()) !== sel.id) hit = f as Feature<OlGeometry>
  }, { hitTolerance: MODIFY_PX })
  if (!hit) {
    notice.value = { text: t('edit.thereNoOtherLineThere'), error: true }
    return
  }
  const og = hit.getGeometry() as Shaped
  const other = pathsOf(og.getType() as 'LineString' | 'MultiLineString', og.getCoordinates() as Path | Path[])
  const r = joinLines(paths, other, eps)
  if ('gap' in r) {
    const m = Number.isFinite(r.gap) ? (r.gap / metersToMap(1, at[1])).toFixed(2) : '—'
    notice.value = { text: t('edit.endpointsTwoLinesDoNot', { m }), error: true }
    return
  }
  const otherFid = Number(hit.get('featureId'))
  const mine = featureIdOf(sel)
  const picked = hit
  joinPreview.value = { other: picked, otherWater: null, paths: r.paths, reversed: r.reversed }
  lineToolSource.clear()
  lineToolSource.addFeature(new OlFeature(new MultiLineString(r.paths)))
  const say = (w: { id: number; name: string | null } | null) => {
    const parts = [t('edit.afterJoiningOneLineSections', { n: r.paths.length })]
    if (r.reversed) parts.push(t('edit.secondLineRanOtherWay'))
    if (w) parts.push(t('edit.belongsAnotherFeatureWhichWill', { id: w.name ?? `#${w.id}` }))
    notice.value = { text: t('edit.pressJoinClickAnotherLine', { parts: parts.join(t('common.semi')) }), error: false }
  }
  if (otherFid === mine) {
    say(null)
    return
  }
  void api.getFeature(otherFid).then((d) => {
    if (joinPreview.value?.other !== picked) return
    joinPreview.value = { ...joinPreview.value, otherWater: { ...d.properties, id: otherFid } }
    say(joinPreview.value.otherWater)
  }).catch((e) => {
    joinPreview.value = null
    lineToolSource.clear()
    showError(e)
  })
}

async function confirmLineTool() {
  const sel = selection.value
  if (!sel || !isLine(sel.kind) || sel.id === null || !lineToolReady.value) return
  const version = (sel.props as { version: number }).version
  const id = sel.id
  busy.value = true
  try {
    if (lineTool.value === 'cut' && cutPreview.value) {
      const r = cutPreview.value
      const keep = toGeoJSON(new MultiLineString(r.keep))
      const take = toGeoJSON(new MultiLineString(r.take))
      const nw = await api.cutShape(id, featureIdOf(sel)!, version, keep, take)
      const { kind } = sel
      stopLineTool()
      clearSelection()
      pendingSelect = { kind, id }
      await reload()
      notice.value = { text: t('edit.cutOrangeSectionsBecameNew', { n: r.take.length, id: nw.id }), error: false }
    } else if (lineTool.value === 'join' && joinPreview.value) {
      const j = joinPreview.value
      const w = genericFeat.value
      const otherFid = Number(j.other.get('featureId'))
      if (otherFid !== featureIdOf(sel) && !j.otherWater) throw new Error(t('edit.otherFeatureSDataHas'))
      if (!w) throw new Error(t('edit.featureSDataHasNot'))
      // 0076：兩條線的形狀版本號＋兩筆圖徵的版本號（同一筆時相同）
      await api.joinShapes(id, {
        featureId: w.id, baseVersion: version, otherId: Number(j.other.getId()), otherFeatureId: otherFid, otherVersion: j.other.get('version') as number,
        geometry: toGeoJSON(new MultiLineString(j.paths)), keepBaseVersion: w.version, dropBaseVersion: j.otherWater?.version ?? w.version,
      })
      const { kind } = sel
      stopLineTool()
      clearSelection()
      pendingSelect = { kind, id }
      await reload()
      notice.value = {
        text: t('edit.joined', { reversed: j.reversed ? t('edit.secondLineWasReversed') : '', id: j.otherWater ? t('edit.wasMergedIntoFeature', { id: j.otherWater.name ?? `#${j.otherWater.id}` }) : '' }),
        error: false,
      }
    }
    setTimeout(() => mapView.value?.refreshTiles(), 3000)
  } catch (e) {
    showError(e)
  } finally {
    busy.value = false
  }
}

// ---------------------------------------------------------------- 合併面、併成多塊（22-4b，0068、0069；決策紀錄第 31 條）
// 跨兩筆：先選的保留（同接合）。點另一筆 → 預覽（橘色）與說明 → 確定就存。
// - 合併面（建物、水系面）：dissolve 成一個，要相接。
// - 併成多塊（建物、水系面、水系線）：原樣收進同一個 Multi，要分開（相接的面用合併面、頭尾相接的線用接合）。
// 預覽只是示意（areaMerge.ts）；相接與否、0.01 m 內的縫由資料庫判斷
const areaMerge = ref(false)
const areaMode = ref<PairMode>('merge')
const areaPreview = shallowRef<{ other: Feature<OlGeometry>; otherFid: number; info: AreaMergeInfo | null; otherVersion: number | null } | null>(null)
const areaMergeReady = computed(() => areaMerge.value && !!areaPreview.value?.info && areaPreview.value.otherVersion !== null
  && !pairBlocked(areaPreview.value.info))
const AREA_NAME: Record<PairKind, string> = { generic_area: t('edit.faceFeature'), generic_line: t('edit.lineFeature') }
/** 提示裡的「另一○○」：建物、水系照原本的說法 */
const areaNameOf = (k: Kind, pk: PairKind) => (k === WATER_AREA ? t('edit.waterFace') : k === WATER_LINE ? t('edit.waterLine') : k === TRANSPORT_AREA ? t('edit.roadFace')
  : k === TRANSPORT_LINE ? t('edit.roadCenterline') : k === BUILDING ? t('edit.building2') : k === SITE ? t('edit.landmarkBlock') : AREA_NAME[pk])
/** 這一種能不能跨兩筆合（通用編輯的面與線：建物、水系、新圖層） */
function pairKindOf(k: Kind | null | undefined): PairKind | null {
  if (isGenericKind(k) && isShape(k)) return isLine(k) ? 'generic_line' : 'generic_area'
  return null
}

function areaPartsOf(f: Feature<OlGeometry>): Part[] | null {
  const g = f.getGeometry() as Shaped | undefined
  const t = g?.getType()
  if (!g || (t !== 'Polygon' && t !== 'MultiPolygon')) return null
  return partsOf({ type: t, coordinates: g.getCoordinates() } as Shape)
}

function linePathsOf(f: Feature<OlGeometry>): Path[] | null {
  const g = f.getGeometry() as Shaped | undefined
  const t = g?.getType()
  if (!g || (t !== 'LineString' && t !== 'MultiLineString')) return null
  return pathsOf(t, g.getCoordinates() as Path | Path[])
}

function startAreaMerge(mode: PairMode) {
  if (!needFeatEdit()) return
  const sel = selection.value
  const pk = pairKindOf(sel?.kind)
  if (!sel || !pk || sel.id === null) return
  if (mode === 'merge' && isLine(sel.kind)) return
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave9', { mode: PAIR_NAME[mode] }), error: true }
    return
  }
  if (splitting.value) cancelSplit()
  if (lineTool.value) stopLineTool()
  stopHelper()
  stopEditing()
  areaMerge.value = true
  areaMode.value = mode
  areaPreview.value = null
  lineToolSource.clear()
  const need = mode === 'merge' ? t('edit.theyMustTouch') : isLine(sel.kind) ? t('edit.belongsAnotherFeatureEndpointsDo') : t('edit.theyMustSeparateNotTouching')
  notice.value = { text: t('edit.clickOtherMergeMergedInto', { mode: PAIR_NAME[mode], pk: areaNameOf(sel.kind, pk), need }), error: false }
}

function stopAreaMerge() {
  areaMerge.value = false
  areaPreview.value = null
  lineToolSource.clear()
}

function areaMergeClick(pixel: number[]) {
  const sel = selection.value
  const kind = pairKindOf(sel?.kind)
  if (!sel || sel.id === null || !kind) return
  const mode = areaMode.value
  const mine = featureIdOf(sel)
  const hit = featuresAt(pixel, [sel.kind]).find((f) => EDIT_PICK_RULES.featureId(f) !== mine)
  if (!hit) {
    notice.value = { text: t('edit.thereNoOtherThereClick', { kind: areaNameOf(sel.kind, kind), kind2: pickLayerName(sel.kind), kind3: isLine(sel.kind) ? t('edit.linesUseAddSection') : t('edit.facesDoNotNeedMerging') }), error: true }
    return
  }
  const otherFid = EDIT_PICK_RULES.featureId(hit)
  if (otherFid === null) return
  // 共用的面（0088，路口面）不能合併面、併成多塊（資料庫 edit.check_not_shared 也擋）
  if (isSharedShape(hit.getProperties() as GenericShapeProps)) {
    notice.value = { text: t('edit.sharedJunctionFaceLinkedRoads', { otherFid: hit.get('name') ?? `#${otherFid}`, mode: PAIR_NAME[mode] }), error: true }
    return
  }
  let joined: boolean
  let count: number
  if (isLine(sel.kind)) {
    const a = linePathsOf(sel.feature)
    const b = linePathsOf(hit)
    if (!a || !b) return
    joined = !('gap' in joinLines(a, b, tolAt('edit.shared_vertex_m', a[0][0][1])))
    count = a.length + b.length
    lineToolSource.clear()
    lineToolSource.addFeature(new OlFeature(new MultiLineString([...a, ...b])))
  } else {
    const a = areaPartsOf(sel.feature)
    const b = areaPartsOf(hit)
    if (!a || !b) return
    const pv = unionPreview(a, b)
    joined = pv.joined
    count = mode === 'merge' ? pv.parts.length : a.length + b.length
    lineToolSource.clear()
    lineToolSource.addFeature(new OlFeature(new MultiPolygon(mode === 'merge' ? pv.parts : [...a, ...b])))
  }
  areaPreview.value = { other: hit, otherFid, info: null, otherVersion: null }
  notice.value = { text: t('edit.loadingOtherFeatureSData'), error: false }
  void api.relations(otherFid).then((r) => {
    if (areaPreview.value?.other !== hit) return
    const info: AreaMergeInfo = {
      mode, kind, joined, count, other: { id: otherFid, name: r.self.name },
      occupants: r.occupants.map((o) => ({ id: o.id, name: o.name })), children: r.children.length,
      ...(isGenericKind(sel.kind) ? { what: layerNameOf(parseGenericKind(sel.kind).layer) } : {}),
    }
    areaPreview.value = { ...areaPreview.value, info, otherVersion: r.self.version }
    notice.value = { text: areaMergeText(info), error: pairBlocked(info) }
  }).catch((e) => {
    areaPreview.value = null
    lineToolSource.clear()
    showError(e)
  })
}

async function confirmAreaMerge() {
  const sel = selection.value
  const p = areaPreview.value
  if (!sel || sel.id === null || !p?.info || p.otherVersion === null || !areaMergeReady.value) return
  // 保留的是圖徵：選到的面、線所屬的那一筆（版本號是那一筆的）
  const keep = featureIdOf(sel)
  const keepVersion = genericFeat.value?.version
  if (keep === null || keepVersion == null) {
    notice.value = { text: t('edit.featureSDataHasNot'), error: true }
    return
  }
  const { kind, id } = sel
  const { mode, other } = p.info
  busy.value = true
  try {
    // 通用編輯（0076）：這一筆的這個形狀＋另一筆的那個形狀，兩筆圖徵的版本號
    const moved = (await api.pairShapes(mode, id!, {
      featureId: keep, baseVersion: keepVersion, otherId: Number(p.other.getId()), otherFeatureId: p.otherFid, otherVersion: p.otherVersion,
    })).movedLocatedIn
    stopAreaMerge()
    clearSelection()
    pendingSelect = { kind, id }
    await reload()
    notice.value = {
      text: t('edit.doneWasMergedIntoFeature', { mode: PAIR_NAME[mode], id: other.name ? t('common.quoted', { text: other.name }) : `#${other.id}`, moved: moved ? t('edit.landmarksNowLocatedBuilding', { moved }) : '' }),
      error: false,
    }
    setTimeout(() => mapView.value?.refreshTiles(), 3000)
  } catch (e) {
    showError(e)
  } finally {
    busy.value = false
  }
}

// ---------------------------------------------------------------- 搜尋定位
/**
 * 編輯頁的搜尋：「#編號」改查編輯 API（0065，任何狀態都找得到：歇業、已消失、重複；使用者 2026-11-01 決定），
 * 其餘照瀏覽頁的 /api/search
 */
const SEARCH_LAYER = { landmark: 'landmark_point', building: 'building', water: 'water_line', transport: 'transport_line' } as const
async function editSearch(q: string, opts: SearchOptions): Promise<SearchHit[]> {
  const id = parseIdQuery(q)
  if (id === null) return searchFeatures(q, opts)
  let f
  try {
    f = await api.locate(id)
  } catch (e) {
    if (e instanceof EditApiError && e.status === 404) return []
    throw e
  }
  const label = `#${f.id}${f.name ? t('common.quoted', { text: f.name }) : ''}`
  if (f.lon == null || f.lat == null) throw new SearchError(t('edit.soCannotLocated', { label, noGeom: f.noGeom ? t('edit.hasNoGeometryNoMembers') : t('edit.hasNoShape') }), 422)
  // 0070：沒有幾何的圖徵當成 group（移到成員的範圍、畫成員的外框；編輯面板在 22-4c 第二步）
  if (f.noGeom) {
    return [{
      kind: 'group', id: f.id, name: f.name, matchedName: null, match: 'id', typeCode: f.typeCode ?? '', typeName: f.typeName,
      townName: null, villageName: null, lon: f.lon, lat: f.lat, minZoom: null, labelMinZoom: null, layer: null, queryId: f.id, geomId: null,
      bbox: f.bbox, state: { status: f.status, statusName: f.statusName, duplicateOf: f.duplicateOf, mergedInto: f.mergedInto },
    }]
  }
  // 新圖層（全面整合 U2）：分類在新圖層的選單裡就能編輯
  if (f.kind === 'other' && (options.value.layerTypes ?? []).some((t) => t.code === f.typeCode)) {
    return [{
      kind: 'extra', id: f.id, name: f.name, matchedName: null, match: 'id', typeCode: f.typeCode ?? '', typeName: f.typeName,
      townName: null, villageName: null, lon: f.lon, lat: f.lat, minZoom: null, labelMinZoom: null, layer: 'extra_feature', queryId: f.id, geomId: null,
      bbox: f.bbox, state: { status: f.status, statusName: f.statusName, duplicateOf: f.duplicateOf, mergedInto: f.mergedInto },
    }]
  }
  if (f.kind === 'other') throw new SearchError(t('edit.kindCannotEditedEditingPage2', { label, typeName: dbName('types', f.typeCode, f.typeName) ?? t('edit.anotherLayer') }), 422)
  return [{
    kind: f.kind, id: f.id, name: f.name, matchedName: null, match: 'id', typeCode: f.typeCode ?? '', typeName: f.typeName,
    townName: null, villageName: null, lon: f.lon, lat: f.lat, minZoom: null, labelMinZoom: null,
    layer: SEARCH_LAYER[f.kind], queryId: f.id, geomId: null,
    // 地標、建物移到點上；水系、交通縮放到整條（與 /api/search 的結果一樣）
    bbox: f.kind === 'water' || f.kind === 'transport' ? f.bbox : null,
    state: { status: f.status, statusName: f.statusName, duplicateOf: f.duplicateOf, mergedInto: f.mergedInto },
  }]
}

function onSearchSelect(hit: SearchHit) {
  if (dirty.value) {
    notice.value = { text: t('edit.featureHasUnsavedChangesSave4'), error: true }
    return
  }
  clearSelection()
  // 編號找到的不是使用中的（歇業、已消失、重複）：預設不載入，打開「顯示歇業、已消失」才選得到（同關係樹的「顯示對象」）；
  // 重複的選它本身、說明重複於誰（使用者 2026-11-01 決定）
  const st = hit.state
  if (st) {
    if (st.status !== 'active' && !showInactive.value) showInactive.value = true
    const extra = hitStateText(st)
    notice.value = { text: t('edit.moved2', { id: hit.id, hit: hit.name ? t('common.quoted', { text: hit.name }) : '', extra: extra ? t('common.paren', { text: extra }) : '' }), error: false }
  }
  // 水系（0047）、新圖層（全面整合 U2）、建物（0080）、地標（0083）、交通（0085）：移過去之後選它（以整筆的 id 找它的形狀）
  if (hit.kind === 'water' || hit.kind === 'extra' || hit.kind === 'building' || hit.kind === 'landmark' || hit.kind === 'transport') {
    pendingSelect = { feature: hit.id }
    if (hit.bbox) mapView.value?.focusOnExtent(hit.bbox, hit.lon, hit.lat, Math.max(EDIT_MIN_ZOOM, hit.minZoom ?? 11))
    else mapView.value?.focusOn(hit.lon, hit.lat, Math.max(EDIT_MIN_ZOOM, targetZoom(hit, zoom.value)))
    // 地圖已經在那裡（沒有移動就不會重讀）：主動讀一次
    void reload()
    return
  }
  // 沒有幾何的圖徵（0070，kind＝group）：移到成員的範圍、畫成員的外框（0066；0085 以前交通也走這裡）。
  void fetchOutline(hit.id).then((o) => mapView.value?.showOutline(o)).catch(() => undefined)
  if (hit.bbox) mapView.value?.focusOnExtent(hit.bbox, hit.lon, hit.lat, Math.max(EDIT_MIN_ZOOM, hit.minZoom ?? 11))
  else mapView.value?.focusOn(hit.lon, hit.lat, Math.max(EDIT_MIN_ZOOM, targetZoom(hit, zoom.value)))
  // 沒有幾何的圖徵（0071）：選它（面板在屬性頁籤）；已合併的不在可編輯的範圍，只移動地圖
  if (hit.kind === 'group') void openBare(hit.id, { quiet: true })
}

/** 帳號選單的變更密碼（同瀏覽頁的對話窗） */
const pwDialog = ref(false)
/** 帳號選單的 email（0125） */
const mailOpen = ref(false)
const identityOpen = ref(false)
const localCrsOpen = ref(false)
/** 登出：編輯頁要登入，回地圖瀏覽（停在同一個畫面）。臨時圖層的屬性編輯先存好 */
async function logout() {
  attr.flush()
  await auth.logout()
  window.location.assign(`/${viewHash.value}`)
}

// 地圖上方的提示訊息：換了訊息就回到一列（展開是看上一則的）
const noticeWide = ref(false)
watch(() => notice.value?.text, () => (noticeWide.value = false))

// 重疊清單（開發期程第 12 項）：開始改形狀、截斷、輔助線、點選建物等工具時關掉（滑過的外框會疊在編輯中的形狀上）。
// 放在最後：watch 建立時就會讀這些 ref，寫在它們宣告之前會 TDZ（整頁空白）
watch(
  () => [editingShape.value, splitting.value, lineTool.value, areaMerge.value, partTool.value, helperTool.value, mergeMode.value, pick.value, relPick.value].some(Boolean),
  (busyTool) => {
    if (busyTool) closeOverlap()
  },
)
</script>

<template>
  <div class="flex h-full flex-col bg-base-100 text-base-content">
    <header class="flex flex-wrap items-center gap-x-3 gap-y-2 border-b border-base-content/15 px-4 py-2">
      <h1 class="flex shrink-0 items-center gap-2 text-lg font-semibold"><AppLogo />{{ t('browse.toEdit') }}</h1>
      <div class="order-last basis-full sm:order-none sm:basis-auto sm:flex-1">
        <SearchBox :get-near="() => mapView?.getCenterLonLat()" :search="editSearch" @select="onSearchSelect">
          <!-- 篩選：漏斗圖示，緊貼搜尋框右邊（使用者 2026-11-24：比照地圖瀏覽頁） -->
          <template #append>
            <button type="button" class="-ms-px inline-flex shrink-0 items-center rounded-e border px-2"
                    :class="filterOpen ? 'border-transparent bg-primary text-primary-content' : 'border-base-content/30 bg-base-100 text-base-content hover:bg-base-content/10'"
                    :aria-pressed="filterOpen" :aria-label="t('filter.title')" :title="t('filter.title')" data-testid="filter-toggle"
                    @click="filterOpen ? closeFilter() : openFilter()"><Funnel :size="16" aria-hidden="true" /></button>
          </template>
        </SearchBox>
      </div>
      <span class="shrink-0 text-sm text-base-content/70">{{ t('edit.zoom', { zoom: zoom.toFixed(1) }) }}</span>
      <!-- 登入者、我的定位檔、變更密碼、登出收進帳號選單（使用者 2026-11-24：比照地圖瀏覽頁；我的定位檔原本在圖層欄的功能按鈕） -->
      <div class="ms-auto flex items-center gap-2 text-sm" data-testid="account">
        <LanguageMenu :logged-in="!!user" />
        <!-- 回到地圖瀏覽：圖示按鈕（使用者 2026-11-24；同瀏覽頁的［地圖編輯］）。順序同瀏覽頁、後台：語言 → 換頁 → 帳號選單（使用者 2026-11-30） -->
        <a :href="`/${viewHash}`" class="inline-flex size-8 items-center justify-center rounded border border-base-content/30 bg-base-100 text-base-content hover:bg-base-content/10"
           :title="t('edit.backMap')" :aria-label="t('edit.backMap')" data-testid="to-browse"><MapIcon :size="17" aria-hidden="true" /></a>
        <AccountMenu v-if="user" :user="{ displayName: user.displayName, roleName: accountLabel(user), isAdmin: can(user, 'admin'), email: user.email, emailPending: user.emailPending }" can-email can-identity @identity="identityOpen = true" can-local-crs @email="mailOpen = true" @local-crs="localCrsOpen = true" :georef-files="layerPerms.tempUse"
                     @georef-files="georefFilesOpen = true" @change="pwDialog = true" @logout="logout" />
        <SiteLinks />
      </div>
    </header>

    <LoginDialog v-if="pwDialog" mode="change" @close="pwDialog = false" @done="pwDialog = false" />
    <IdentityDialog v-if="identityOpen" @close="identityOpen = false" />
    <AccountMailDialog v-if="mailOpen" mode="email" @close="mailOpen = false" @done="mailOpen = false" @login="mailOpen = false" />
    <LocalCrsDialog v-if="localCrsOpen" :center="centerLonLat()" @close="localCrsOpen = false" />
    <AddFeatureDialog v-if="addOpen" :groups="addGroups" :can-add="!tooFar && !!sys" :shown="addShown" :choices="addChoicesOrNull" :preset="addPreset"
                      @close="addOpen = false" @draw="addFromDialog" @bare="addBareFromDialog" />
    <GeorefExportDialog v-if="exportReq" v-bind="exportReq" @close="exportReq = null" />
    <RefImageDialog v-if="imageDialogOpen" :crs="crsChoices()" :lookup="lookupGeoref" @close="imageDialogOpen = false" @loaded="onImageLoaded" />
    <GeorefFilesDialog v-if="georefFilesOpen" :load="loadAllGeorefs" :remove="canTempEdit ? api.deleteGeoref : undefined" :loaded-shas="loadedShas"
                       :keep="options?.settings?.['edit.georef_keep']?.value ?? null" @close="georefFilesOpen = false" />
    <AttrFieldsDialog v-if="attrDialog?.kind === 'fields'" :ctl="attr" :id="attrDialog.id" :title="tempTitle(attrDialog.id)" @close="attrDialog = null" />
    <AttrFillDialog v-if="attrDialog?.kind === 'fill'" :ctl="attr" :id="attrDialog.id" @close="attrDialog = null"
                    @done="(n) => (notice = { text: t('edit.attr.filled', { n }), error: false })" />
    <FeatureExportDialog v-if="featureExportReq" :crs="crsChoices()" :scope="featureExportReq.scope" :cond="featureExportReq.cond" :bbox="featureExportReq.bbox"
                         :layers="featureExportReq.layers" :extra-names="extraLayerNames" :counter="api.featureExportCount" :exporter="api.featureExport"
                         @close="featureExportReq = null" @done="(text) => (notice = { text, error: false })" />
    <FeatureImportDialog v-if="attrDialog?.kind === 'import'" :temps="temps" :ctl="attr" :initial-id="attrDialog.id" :options="options" :api="importApi"
                         :me="user?.username ?? ''" @close="attrDialog = null" @done="(text) => { notice = { text, error: false }; reloadAfterImport() }" />
    <VectorExportDialog v-if="attrDialog?.kind === 'export'" :crs="crsChoices()" :ctl="attr" :temps="temps" :initial-id="attrDialog.id" :exporter="api.exportVector"
                        @close="attrDialog = null" @done="(text) => (notice = { text, error: false })" />
    <WorkStoreDialog v-if="workDialog" :mode="workDialog.mode" :items="workDialog.mode === 'restore' ? workDialog.items : undefined"
                     :file-name="workDialog.mode === 'restore' ? workDialog.fileName : undefined"
                     @close="workDialog = null" @continue="restoreWork(true)" @restart="restoreWork(false)" @manage="workDialog = { mode: 'manage' }" />
    <BlankLayerDialog v-if="blankDialogOpen" :crs-name="sridLabel(crsChoices().local)" :open-shas="openBlankShas" @close="blankDialogOpen = false" @create="createBlank" @resume="resumeBlank" />
    <VectorImportDialog v-if="vectorDialogOpen" :crs="crsChoices()" :importer="api.importVector" :lookup="(sha) => api.georef(sha, 'vector')" @close="vectorDialogOpen = false" @loaded="onVectorLoaded" />

    <main class="flex min-h-0 flex-1">
      <!-- 左側：圖層清單（使用者 2026-10-18，參考 ArcGIS、QGIS；可收合） -->
      <!-- 寬 17.5rem（2026-11-24 由 23rem 一路縮回，使用者要求）：表頭改成圖示、臨時圖層的功能按鈕換到名稱下一行、拿掉［＋］欄之後，
           清單一律留捲軸的位置（scrollbar-gutter）。實測 17rem 時「範圍與區塊」會折成兩行、16.5rem 以下「主要圖層」標題那一行會折。原本 23rem 是因為表頭「勾選框＋顯示／選取／吸附」排在同一行（2026-11-22） -->
      <!-- 2026-11-23：aside 不捲，捲動在 LayerList 裡的圖層清單（上方功能按鈕固定） -->
      <aside v-if="leftOpen" v-show="!georef" class="flex w-[17.5rem] shrink-0 flex-col overflow-hidden border-e border-base-content/15 bg-base-100" :aria-label="t('browse.layers')">
        <LayerList :perms="layerPerms" :basemap-auto="shownBasemap !== prefs.basemapKey" v-model="prefs" v-model:show-inactive="showInactive" :temps="tempRows"
                   :extra-groups="extraGroups" :images="imageRows" :selected-temp="selectedTemp"
                   @close="leftOpen = false" @temp-update="updateTemp" @temp-remove="removeTemp" @temp-zoom="zoomToTemp"
                   @load-image="imageDialogOpen = true" @image-update="updateImage" @image-remove="removeImage" @image-zoom="zoomToImage"
                   @load-vector="vectorDialogOpen = true" @new-blank="blankDialogOpen = true" @temp-select="selectTemp" @georef="enterGeoref" @image-export="openExportForImage"
                   :table-open="attr.state.tabs" @temp-table="(id) => attr.open(id)" @temp-export="(id) => (attrDialog = { kind: 'export', id })" @temp-import="(id) => (attrDialog = { kind: 'import', id })"
                   :label-fields="labelFields" @temp-label="setTempLabel"
                   :map-mode="mapMode" @map-mode="(m) => (mapMode = m)" @export-view="openFeatureExport('view')"
                   :editing-temp="tempEdit.state.target" :tracing="tracing" :trace-transparency="traceTransparency" :edit-overlay="editOverlayOn"
                   @trace-transparency="(v) => (traceTransparency = v)"
                   @tracing="tracing = !tracing" @edit-overlay="toggleEditOverlay" @temp-edit="(id) => (tempEdit.state.target === id ? endTempEdit() : setEditTarget(id))" />
      </aside>
      <GeorefSource v-if="georef?.kind === 'image'" :key="georefKey" :session="georef" :style="{ flex: `${georefSplit} 1 0%` }" />
      <GeorefVectorSource v-else-if="georef" :key="georefKey" :session="georef" :style="{ flex: `${georefSplit} 1 0%` }" />
      <!-- 分隔條：拖曳調整左右比例；雙擊回到一半；鍵盤左右鍵一次 5% -->
      <div v-if="georef" role="separator" aria-orientation="vertical" :aria-label="t('edit.adjustWidthsSourceImageMain')" tabindex="0"
           :aria-valuenow="Math.round(georefSplit * 100)" aria-valuemin="15" aria-valuemax="85"
           :title="t('edit.dragAdjustWidthsSourceImage')"
           class="relative z-10 w-2 shrink-0 cursor-col-resize touch-none bg-base-content/25 hover:bg-primary focus-visible:bg-primary focus-visible:outline-none"
           :class="{ 'bg-primary': splitLive !== null }" data-testid="georef-split"
           @pointerdown="onSplitDown" @dblclick="prefs.georefSplit = SPLIT_DEFAULT" @keydown="onSplitKey">
        <span class="pointer-events-none absolute top-1/2 left-1/2 h-8 w-0.5 -translate-x-1/2 -translate-y-1/2 rounded bg-base-100/80" aria-hidden="true"></span>
      </div>

      <!-- 地圖＋屬性表（決策紀錄第 43 條：屬性表從地圖下方拉出，地圖跟著變矮） -->
      <div class="flex min-w-0 flex-1 flex-col" :style="georef ? { flex: `${1 - georefSplit} 1 0%` } : undefined">
      <div class="relative min-h-0 flex-1">
        <p v-if="loadError" class="p-4 text-error" role="alert">{{ t('edit.editingPageCouldNotLoaded', { loadError }) }}</p>
        <p v-else-if="!mapStyle" class="p-4 text-base-content/70">{{ t('common.loading') }}</p>
        <MapView
          v-else ref="mapView" :marker="false" :map-style="mapStyle" :visible="visible" :extra-visible="extraVisible" :opacity="tileOpacityNow" :basemap="basemap" :zoom="EDIT_MIN_ZOOM" :min-initial-zoom="EDIT_MIN_ZOOM" :max-zoom="EDIT_MAX_ZOOM"
          :sensitive="can(user, 'view_r')"
          @zoom="(z) => (zoom = z)" @view="(h) => { viewHash = h; closeOverlap(); mapFilter.moved() }" @basemap-shown="(k) => (shownBasemap = k)"
        />
        <FilterPanel v-if="filterMounted && mapStyle" v-show="filterOpen" ref="filterPanel" v-model:map-only="mapFilter.mapOnly.value"
                     class="absolute top-2 left-12 z-20 max-h-[calc(100%-1rem)] w-80 max-w-[calc(100%-4rem)]"
                     :edit="true" :can-attrs="true" :get-view="filterView" :map-status="mapFilter.text.value" :exportable="canFeatExport" @export="openFeatureExport('filter')"
                     @choose="onFilterChoose" @results="onFilterResults" @close="closeFilter" @applied="(c) => (mapFilter.applied.value = c)" />
        <!-- 地圖只顯示符合的：面板關著時在地圖下方說明，可一鍵取消（面板開著時說明在面板裡；上方是工具與提示） -->
        <div v-if="!filterOpen && mapFilter.text.value"
             class="absolute bottom-8 left-1/2 z-20 flex max-w-[calc(100%-4rem)] -translate-x-1/2 items-center gap-2 rounded-lg border border-base-content/20 bg-base-100 px-3 py-1 text-xs text-base-content shadow"
             role="status" data-testid="map-filter-status">
          <span class="min-w-0">{{ mapFilter.text.value }}</span>
          <button type="button" class="shrink-0 underline" data-testid="map-filter-cancel" @click="mapFilter.cancel()">{{ t('common.cancel') }}</button>
        </div>
        <!-- 疊著好幾筆時的清單（開發期程第 12 項）；地圖移動後位置對不上，關掉 -->
        <OverlapList
          v-if="overlap" :key="overlap.seq" :items="overlap.items" :x="overlap.x" :y="overlap.y" :active-key="overlapActive"
          @hover="onOverlapHover" @choose="onOverlapChoose" @close="closeOverlap"
        />

        <!-- 收起的側邊欄：地圖角落的開啟按鈕（地圖左上是放大縮小，左邊的按鈕放在它下面） -->
        <button v-if="!leftOpen && !georef" type="button" class="absolute top-20 left-2 z-10 rounded border border-base-content/30 bg-base-100 px-2 py-1 text-sm shadow"
                data-testid="layers-open" @click="leftOpen = true">{{ t('edit.layers') }}</button>
        <button v-if="!rightOpen && !georef" type="button" class="absolute top-2 right-2 z-10 rounded border border-base-content/30 bg-base-100 px-2 py-1 text-sm shadow"
                data-testid="panel-open" @click="rightOpen = true">{{ t('edit.edit') }}</button>
        <!-- 地圖左上的提示排成一欄；上方有通知時往下讓，否則會被蓋住 -->
        <div class="pointer-events-none absolute left-14 z-10 flex max-w-[calc(100%-5rem)] flex-col items-start gap-1" :class="notice ? 'top-14' : 'top-3'">
        <p v-if="tooFar && mapStyle" class="rounded border border-base-content/20 bg-base-100 px-2 py-1 text-sm shadow" role="status">
          {{ t('edit.zoomLevelMoreEditNow', { EDIT_MIN_ZOOM, zoom: zoom.toFixed(1) }) }}
        </p>
        <p v-else-if="tooMany.length" class="rounded border border-warning bg-base-100 px-2 py-1 text-sm shadow" role="status" data-testid="too-many">
          {{ t('edit.tooManyShapes', { layers: tooMany.map((x) => t('edit.tooManyLayer', { layer: tooManyName(x.layer), total: x.total.toLocaleString() })).join(t('common.listSep')) }) }}
        </p>
        <p v-if="pick" class="rounded border border-warning bg-base-100 px-2 py-1 text-sm shadow" role="status">{{ PICK_HINT[pick] }}</p>
        <p v-if="reviewConflict" class="rounded border border-error bg-base-100 px-2 py-1 text-sm shadow" role="alert" data-testid="review-conflict-map">
          {{ t('edit.review.conflictMap') }}
          <button type="button" class="pointer-events-auto ms-1 underline" data-testid="review-conflict-open" @click="openReviewTab">{{ t('edit.review.conflictOpen') }}</button>
        </p>
        </div>
        <!-- 移動、複製時游標旁的輸入框（使用者 2026-11-24：仿 AutoCAD 的動態輸入；dynInput.ts）：直接打數字就出現在這裡，Enter 確定、Esc 清掉 -->
        <div v-if="tempEdit.dynActive() && tempEdit.state.dyn.shown" class="pointer-events-none absolute z-30"
             :style="{ left: `${tempEdit.state.dyn.x + 18}px`, top: `${tempEdit.state.dyn.y + 18}px` }" data-testid="dyn-box">
          <div class="pointer-events-auto flex flex-col gap-0.5 rounded border border-base-content/30 bg-base-100 px-1.5 py-1 text-xs text-base-content shadow">
            <span class="text-base-content/75">{{ tempEdit.state.base ? t('edit.dyn.promptDest') : t('edit.dyn.promptBaseCrs', { crs: tempEdit.crsName() }) }}</span>
            <input ref="dynInputEl" v-model="tempEdit.state.dyn.text" class="input input-xs w-44 font-mono" :class="tempEdit.state.dyn.error ? 'input-error' : ''"
                   inputmode="decimal" autocomplete="off" :aria-label="tempEdit.state.base ? t('edit.dyn.promptDest') : t('edit.dyn.promptBaseCrs', { crs: tempEdit.crsName() })" data-testid="dyn-input"
                   @keydown.enter.prevent="onDynEnter" @keydown.esc.prevent="onDynEsc" />
            <span v-if="tempEdit.state.dyn.error" class="text-error" role="alert" data-testid="dyn-error">{{ tempEdit.state.dyn.error }}</span>
          </div>
        </div>
        <!-- 提示訊息（使用者 2026-11-24：原本在右側邊欄最上面，佔掉編輯欄的空間，改成主地圖中間上方的一列浮動訊息）。
             太長時一列放不下的截斷，點文字展開成多列、再點收回；換了訊息回到一列 -->
        <div v-if="notice && !georef"
             class="absolute top-2 left-1/2 z-20 flex max-w-[calc(100%-7rem)] -translate-x-1/2 items-start gap-2 rounded-lg border bg-base-100 px-3 py-1 text-sm shadow"
             :class="notice.error ? 'border-error text-error' : 'border-base-content/25 text-base-content'" role="status" data-testid="edit-notice">
          <button type="button" class="min-w-0 cursor-pointer text-start" :class="noticeWide ? 'whitespace-normal' : 'truncate'" :title="noticeWide ? undefined : notice.text"
                  :aria-expanded="noticeWide" data-testid="edit-notice-text" @click="noticeWide = !noticeWide">{{ notice.text }}</button>
          <button v-if="notice.conflict" type="button" class="shrink-0 underline" @click="reloadSelected">{{ t('edit.reloadFeature') }}</button>
          <button type="button" class="shrink-0 rounded px-1 text-base-content/70 hover:bg-base-content/10" :aria-label="t('browse.gotIt')" :title="t('browse.gotIt')"
                  data-testid="edit-notice-close" @click="notice = null">✕</button>
        </div>

        <!-- 對話框（輸入坐標、主體歇業、合併）蓋在地圖上 -->
        <!-- 輸入坐標放輔助點：當地坐標系統或經緯度 -->
        <div v-if="coordInput" class="absolute inset-0 z-30 flex items-center justify-center bg-base-content/30 p-4" role="dialog" :aria-label="t('edit.enterCoordinates')">
          <form class="w-full max-w-sm rounded-lg border border-base-content/20 bg-base-100 p-4 text-sm shadow-lg" data-testid="coord-dialog" @submit.prevent="placeCoordPoint">
            <h2 class="mb-2 font-semibold">{{ t('edit.coordTitle') }}</h2>
            <div class="mb-2 flex flex-wrap gap-x-4 gap-y-1">
              <label class="flex items-center gap-1.5"><input v-model="coordInput.mode" type="radio" value="local" class="radio radio-xs" data-testid="coord-local" @change="coordInput.error = ''" />{{ sridLabel(coordInput.srid) }}</label>
              <label class="flex items-center gap-1.5"><input v-model="coordInput.mode" type="radio" value="lonlat" class="radio radio-xs" data-testid="coord-lonlat" @change="coordInput.error = ''" />{{ t('mapMenu.latLon') }}</label>
            </div>
            <p class="mb-2 text-base-content/70">{{ coordInput.mode === 'local' ? t('edit.coordHintLocal', { crs: sridName(coordInput.srid) }) : t('edit.coordHintLonLat') }}</p>
            <label class="mb-2 flex items-center gap-2">{{ coordInput.mode === 'local' ? t('edit.xEast') : t('localCrs.lat') }}<input v-model="coordInput.x" class="input input-sm flex-1" inputmode="decimal" :placeholder="coordInput.mode === 'lonlat' ? '24.12345678' : coordInput.srid > 32600 ? '265781.730' : '217900.123'" data-testid="coord-x" /></label>
            <label class="mb-2 flex items-center gap-2">{{ coordInput.mode === 'local' ? t('edit.yNorth') : t('localCrs.lon') }}<input v-model="coordInput.y" class="input input-sm flex-1" inputmode="decimal" :placeholder="coordInput.mode === 'lonlat' ? '120.68765432' : '2670750.456'" data-testid="coord-y" /></label>
            <p v-if="coordInput.error" class="mb-2 text-error" role="alert">{{ coordInput.error }}</p>
            <div class="flex justify-end gap-2">
              <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" @click="coordInput = null">{{ t('common.cancel') }}</button>
              <button type="submit" class="btn-solid rounded px-3 py-1" data-testid="coord-ok">{{ t('edit.placeHelperPoint') }}</button>
            </div>
          </form>
        </div>

        <!-- 父圖徵與 Group 子圖徵一起歇業（使用者決定；0058 起由設施分區改成 Group） -->
        <div v-if="closingParts" class="absolute inset-0 z-30 flex items-center justify-center bg-base-content/30 p-4" role="dialog" :aria-label="t('edit.parentFeatureClosing')">
          <div class="w-full max-w-md rounded-lg border border-base-content/20 bg-base-100 p-4 text-sm shadow-lg" data-testid="parts-dialog">
            <h2 class="mb-2 font-semibold">{{ t('edit.stillHasActiveChildFeatures', { closingParts: closingParts.name }) }}</h2>
            <ul class="mb-2 list-disc ps-5">
              <li v-for="p in closingParts.parts" :key="p.id">{{ p.name ?? `#${p.id}` }}</li>
            </ul>
            <p>{{ t('edit.youCanCloseThemAll') }}</p>
            <div class="mt-3 flex flex-wrap gap-2">
              <button type="button" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="parts-close-all" @click="closeAllParts">
                {{ t('edit.closeThemAllTogetherTotal', { n: closingParts.parts.length + 1 }) }}
              </button>
              <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" @click="closingParts = null">{{ t('edit.cancelIWillHandleThem') }}</button>
            </div>
          </div>
        </div>

      </div>
      <AttrTable v-if="attr.state.tabs.length && !georef" v-model:height="attrHeight" :ctl="attr" :temps="tempRows" :readonly="!canTempEdit" :no-export="!canTempExport"
                 @zoom="zoomAttrSelection" @fields="(id) => (attrDialog = { kind: 'fields', id })" @fill="(id) => (attrDialog = { kind: 'fill', id })"
                 @manage="workDialog = { mode: 'manage' }" />
      </div>

      <!-- 右側：屬性、編輯操作、輔助工具（使用者 2026-10-18；可收合；2026-10-19 改成頁籤） -->
      <!-- 頁籤（使用者 2026-10-19）：上面是提示、常駐的儲存列、頁籤列（不捲動），下面是頁籤內容（捲動）。
           頁籤內容用 v-show：切頁籤不會丟掉表單上還沒存的內容 -->
      <GeorefPanel v-if="georef" :key="georefKey" :session="georef" :user="user?.username ?? ''" @close="exitGeoref" @saved="onGeorefSaved" @executed="onGeorefExecuted" @export="openExportFromSession" />
      <aside v-if="rightOpen" v-show="!georef" class="flex w-96 shrink-0 flex-col border-s border-base-content/15 bg-base-100 text-sm" :aria-label="t('edit.edit2')" data-testid="edit-panel">
        <div class="flex shrink-0 flex-col gap-2 px-3 pt-3">
          <div class="flex items-center">
            <h2 class="font-semibold">{{ t('edit.edit2') }}</h2>
            <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :aria-label="t('edit.collapseEditingPanel')" data-testid="panel-close" @click="rightOpen = false">»</button>
          </div>
          <!-- 編輯對象（V2，決策紀錄第 43 條「介面」第 1 點）：系統圖徵或某一個臨時圖層（圖層清單的鉛筆是捷徑）。有讀進來、已定位的向量檔才出現 -->
          <div v-if="editableTemps.length && canTempEdit" class="flex flex-wrap items-center gap-2" data-testid="edit-target">
            <span class="text-base-content/75">{{ t('edit.temp.target') }}</span>
            <div class="flex min-w-0 flex-1 overflow-hidden rounded border border-base-content/30" role="group" :aria-label="t('edit.temp.target')">
              <button type="button" class="shrink-0 px-2 py-0.5" :class="!tempEdit.state.target ? 'btn-solid' : 'bg-base-100'" :aria-pressed="!tempEdit.state.target"
                      data-testid="edit-target-system" @click="endTempEdit">{{ t('edit.temp.targetSystem') }}</button>
              <select class="min-w-0 flex-1 border-s border-base-content/30 px-1 py-0.5" :class="tempEdit.state.target ? 'btn-solid' : 'bg-base-100'"
                      :value="tempEdit.state.target ?? ''" :aria-label="t('edit.temp.targetTemp')" data-testid="edit-target-temp"
                      @change="setEditTarget(($event.target as HTMLSelectElement).value); ($event.target as HTMLSelectElement).value = tempEdit.state.target ?? ''">
                <option value="">{{ t('edit.temp.targetPick') }}</option>
                <option v-for="r in editableTemps" :key="r.id" :value="r.id">{{ r.title }}</option>
              </select>
            </div>
          </div>
          <!-- 臨時圖層：儲存列換成「已自動存到這台瀏覽器＋復原＋完成」（幾何與屬性同一條復原） -->
          <div v-if="tempEdit.state.target" class="flex items-center gap-2 rounded border border-base-content/20 px-2 py-1" data-testid="temp-bar">
            <span class="min-w-0 flex-1 text-base-content/75" data-testid="temp-bar-state">{{ tempSaved }}</span>
            <!-- 圖示按鈕（使用者 2026-11-24）：復原、儲存（馬上存到這台瀏覽器；原本的［完成］，結束編輯用上面的［系統圖徵］）、匯出（同圖層清單那一列的輸出） -->
            <button type="button" class="ib" :disabled="!tempCanUndo" :title="t('edit.attr.undo')" :aria-label="t('edit.attr.undo')" data-testid="temp-undo"
                    @click="attr.undo(tempEdit.state.target!)"><Undo2 :size="16" aria-hidden="true" /></button>
            <button type="button" class="ib" :title="t('edit.temp.saveTip')" :aria-label="t('edit.temp.save')" data-testid="temp-save"
                    @click="saveTempNow"><Save :size="16" aria-hidden="true" /></button>
            <button v-if="canTempExport" type="button" class="ib" :title="t('edit.temp.exportTip')" :aria-label="t('edit.temp.export')" data-testid="temp-export"
                    @click="attrDialog = { kind: 'export', id: tempEdit.state.target! }"><Download :size="16" aria-hidden="true" /></button>
          </div>
          <!-- 儲存列一直顯示（使用者 2026-10-19：屬性頁籤底下的儲存、取消拿掉，只留這一組）：在哪個頁籤都能存、
               狀態亂掉時也一定有取消可以按（cancel 會把所有進行中的操作收掉） -->
          <div v-else class="flex items-center gap-2 rounded border px-2 py-1" :class="(selection || bare) && dirty ? 'border-warning/60' : 'border-base-content/20'" data-testid="save-bar">
            <span class="min-w-0 flex-1" :class="(selection || bare) && dirty ? '' : 'text-base-content/70'" data-testid="save-bar-state">
              {{ !canFeatEdit ? t('edit.perm.readOnly') : !selection && !bare ? (editingShape || editKind ? t('edit.editingNothingSelected') : t('edit.nothingSelected')) : !dirty ? t('edit.noChanges') : selection?.id === null ? t('edit.addingNotSavedYet') : t('edit.unsavedChanges') }}</span>
            <!-- 新增（使用者 2026-11-24：統一從這裡新增圖徵，取代圖層清單的［＋］） -->
            <template v-if="canFeatEdit">
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-0.5" :disabled="busy || drawing" data-testid="save-bar-add" @click="openAdd">{{ t('admin.lang.add') }}</button>
            <button type="button" class="btn-solid rounded px-3 py-0.5" :disabled="busy || (!selection && !bare) || !dirty || splitting" data-testid="save-bar-save" @click="save">{{ t('edit.save') }}</button>
            </template>
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-0.5" :disabled="busy" data-testid="save-bar-cancel" @click="cancel">{{ t('common.cancel') }}</button>
          </div>
          <div class="flex border-b border-base-content/20" role="tablist" :aria-label="t('edit.editingPanel')">
            <button
              v-for="tab in panelTabs" :key="tab.key" type="button" role="tab" :aria-selected="rightTab === tab.key" :data-testid="`tab-${tab.key}`"
              class="-mb-px border-b-2 px-3 py-1.5"
              :class="rightTab === tab.key ? 'border-base-content font-semibold text-base-content' : 'border-transparent text-base-content/70 hover:text-base-content'"
              @click="rightTab = tab.key"
            >
              {{ tab.title }}{{ tab.key === 'helpers' && helperCount ? t('common.paren', { text: helperCount }) : tab.key === 'review' && reviewCount ? t('common.paren', { text: reviewCount }) : '' }}
            </button>
          </div>
        </div>

        <div class="min-h-0 flex-1 overflow-auto p-3">
        <section v-show="rightTab === 'attrs'" role="tabpanel" :aria-label="t('filter.attrs')" data-testid="sec-attrs">
          <TempAttrs v-if="tempEdit.state.target" :edit="tempEdit" :ctl="attr" @fields="(id) => (attrDialog = { kind: 'fields', id })" />
          <div v-else class="flex flex-col gap-2">
            <!-- 新圖層的新增（全面整合 U2；使用者 2026-11-03：先選分類再畫） -->
            <form v-if="genericPick" class="flex flex-col gap-2 rounded border border-warning/60 px-2 py-1.5" data-testid="generic-pick" @submit.prevent="startGenericDraw">
              <p class="font-semibold">{{ t('edit.addChooseCategoryFirst', { kind: pickLayerName(genericPick.kind) }) }}</p>
              <select v-model="genericPick.code" class="select select-sm" :aria-label="t('filter.type')" data-testid="generic-pick-type">
                <option value="" disabled>{{ t('edit.chooseCategory') }}</option>
                <option v-for="c in genericPick.choices" :key="c.code" :value="c.code">{{ c.label }}</option>
              </select>
              <div class="flex gap-2">
                <button type="submit" class="btn-solid rounded px-3 py-0.5" :disabled="!genericPick.code" data-testid="generic-pick-start">{{ t('edit.drawMap') }}</button>
                <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-0.5" @click="genericPick = null">{{ t('common.cancel') }}</button>
              </div>
            </form>
            <!-- 統一面板（22-4a 第三步，0064）：第 1 區基本資料、第 2 區分類與形狀、第 3 區關係（形狀操作 2026-11-01 搬到編輯操作頁籤） -->
            <FeaturePanel
              v-if="panelKind && selection"
              v-model="basicForm"
              v-model:confirm-delete="confirmDelete"
              :kind-label="panelLabel"
              :is-new="selection.id === null"
              :version="panelVersion"
              :updated-by="panelUpdatedBy"
              :statuses="options.statuses"
              :busy="busy"
              :notes="panelNotes"
              :load-error="genericError"
              :delete-label="panelDeleteLabel"
              :readonly="!canFeatEdit"
              @save="save"
              @remove="remove"
            >
              <!-- 機敏（0117）：編輯者看得到狀態，進階編輯者能標（存好之後才有） -->
              <SensitiveMark v-if="selection.id !== null" :api="api" :feature-id="featureIdOf(selection)!" :can-mark="can(user, 'edit_r')" />
              <ClassShapeTree v-model:primary="clsPrimary" v-model:extras="clsExtras" v-model:attr-form="attrForm"
                              :choices="clsChoices" :extra-choices="null"
                              :rows="clsRows" :attr-classes="attrClasses" :loading="attrLoading" :error="attrError ?? shapesError"
                              :types-changed="attrsTypesChanged" :editable="clsEditable" :readonly="!canFeatEdit"
                              @toggle="toggleCls" @show="clsShow" @edit="clsEdit" @add="clsAdd" @remove="clsRemove" />
              <!-- 新增地標：放點時建議的建物（使用者 2026-11-09「保留，新增時一起存」）；存檔前可以改選或不要。存好之後在「關係」改 -->
              <div v-if="isLandmarkSel && selection.id === null" class="flex flex-wrap items-center gap-2 rounded border border-base-content/20 px-2 py-1" data-testid="new-located">
                <span data-testid="new-located-name">{{ t('edit.located2', { locatedIn: gnForm.locatedIn != null ? buildingName(gnForm.locatedIn) : t('edit.none') }) }}</span>
                <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" data-testid="new-located-pick" @click="pick = 'building'">
                  {{ gnForm.locatedIn != null ? t('edit.chooseAnotherBuilding') : t('edit.chooseBuilding') }}
                </button>
                <button v-if="gnForm.locatedIn != null" type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" data-testid="new-located-clear"
                        @click="gnForm.locatedIn = null">{{ t('edit.notLocatedBuilding') }}</button>
                <span class="basis-full text-xs text-base-content/70">{{ t('edit.whenPointPlacedBuildingNearest') }}</span>
              </div>
              <!-- 第 3 區「關係」（22-4a 第一步，0061） -->
              <RelationTree
                v-if="selection.id !== null"
                :rows="relRows"
                :loading="relLoading"
                :error="relError"
                :pending="relPending"
                :blocked="!canFeatEdit ? t('edit.perm.readOnly') : busy ? t('edit.working') : null"
                @toggle="toggleRel"
                @show="showRelItem"
                @unlink="onRelUnlink"
                @add="onRelAdd"
                @action="onRelAction"
                @confirm="confirmRel"
                @cancel="cancelRel"
              />
              <BareCreate v-if="bareNew?.child" :key="`bare-new-${bareNew.child.id}`" :choices="bareChoices" :initial-type="bareNew.child.typeCode ?? undefined"
                          :child-name="bareNew.child.name" :busy="busy" @create="createBareNow" @cancel="bareNew = null" />
            </FeaturePanel>
            <!-- 沒有幾何的圖徵（22-4c c2，0071）：第 1 區基本資料、第 2 區分類（沒有形狀）、第 3 區關係 -->
            <FeaturePanel
              v-else-if="bare"
              v-model="bareBasic"
              v-model:confirm-delete="confirmDelete"
              :kind-label="t('edit.featureWithoutShape')"
              :is-new="false"
              :version="bare.version"
              :updated-by="bare.updatedBy"
              :statuses="options.statuses"
              :busy="busy"
              :notes="bareNotes"
              :delete-label="bare.status === 'active' ? t('edit.confirmChangeDataKept', { inactive: bare.endStatus === 'inactive' ? t('edit.closed') : t('edit.gone') }) : null"
              :readonly="!canFeatEdit"
              data-testid="bare-panel"
              @save="save"
              @remove="remove"
            >
              <SensitiveMark :api="api" :feature-id="bare.id" :can-mark="can(user, 'edit_r')" />
              <ClassShapeTree v-model:primary="brForm.typeCode" v-model:extras="brForm.extraTypes" v-model:attr-form="attrForm"
                              :choices="bareChoices" :extra-choices="bareChoices"
                              :rows="bareClsRows" :attr-classes="attrClasses" :loading="attrLoading" :error="attrError"
                              :types-changed="bareTypesChanged" :editable="() => false" :readonly="!canFeatEdit" @toggle="toggleCls" />
              <RelationTree
                :rows="relRows"
                :loading="relLoading"
                :error="relError"
                :pending="relPending"
                :blocked="!canFeatEdit ? t('edit.perm.readOnly') : busy ? t('edit.working') : null"
                @toggle="toggleRel"
                @show="showRelItem"
                @unlink="onRelUnlink"
                @add="onRelAdd"
                @action="onRelAction"
                @confirm="confirmRel"
                @cancel="cancelRel"
              />
              <BareCreate v-if="bareNew?.child" :key="`bare-new-${bareNew.child.id}`" :choices="bareChoices" :initial-type="bareNew.child.typeCode ?? undefined"
                          :child-name="bareNew.child.name" :busy="busy" @create="createBareNow" @cancel="bareNew = null" />
            </FeaturePanel>

            <p v-if="!selection && !bare" class="text-base-content/70">{{ t('edit.clickOrAddHint') }}</p>
          </div>
        </section>

        <section v-show="rightTab === 'ops'" role="tabpanel" :aria-label="t('edit.editingOperations')" data-testid="sec-ops">
          <div class="flex flex-col gap-2">
            <TempEditOps v-if="tempEdit.state.target" :edit="tempEdit" :ctl="attr" />
            <template v-else>
            <div class="flex flex-wrap items-center gap-2">
              <!-- 新增：2026-10-20 搬到左側圖層清單每一列的［＋］，2026-11-24 改成上面儲存列的［新增］（對話窗選種類；沒有形狀的圖徵也在那裡） -->
              <span v-if="!drawing && !selection && !bare" class="text-base-content/70">{{ t('edit.addHintAddButton') }}</span>
              <span v-if="bare" class="text-base-content/70">{{ t('edit.hasNoShapeSoThere', { id: bare.name ?? `#${bare.id}` }) }}</span>
              <!-- 切路口（0088，T2b）：先預覽再確認 -->
              <button v-if="canFeatEdit && !drawing && !selection && !bare && !bareNew && !jxTool" type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-1"
                      :title="t('edit.cutJunctionFaceWhereRoads')" data-testid="jx-start" @click="startJunction">{{ t('edit.cutJunction') }}</button>
              <template v-if="drawing">
                <button type="button" class="rounded border border-error bg-base-100 px-2 py-1 text-error" data-testid="draw-cancel" @click="cancelDraw">
                  {{ t('edit.cancelDrawing') }}<kbd class="font-mono text-xs">Esc</kbd>{{ t('common.rparen') }}
                </button>
                <button v-if="isShape(editKind)" type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" data-testid="draw-undo" @click="undoLastPoint">
                  {{ t('edit.undoLastPoint') }}<kbd class="font-mono text-xs">Backspace</kbd>{{ t('common.rparen') }}
                </button>
              </template>

              <button v-if="pick" type="button" class="rounded border border-warning px-2 py-1" @click="pick = null">{{ t('edit.cancelPicking') }}</button>
            </div>
            <div v-if="jxTool" class="flex flex-col gap-1 rounded border border-warning/60 px-2 py-1" data-testid="jx-panel">
              <p v-if="!jxTool.info">{{ jxTool.loading ? t('edit.previewing') : t('edit.clickWhereRoadsMeetWhere') }}</p>
              <template v-else>
                <p data-testid="jx-preview">{{ t('edit.previewOrange') }}<b>{{ jxTool.info.name ?? t('common.noName') }}</b>{{ t('edit.junctionFaceM', { TW: jxTool.info.area.toLocaleString(locale()) }) }}</p>
                <p class="text-xs">{{ t('edit.takenOutRoadFacesThese', { typeName: jxTool.info.roads.map((r) => `${r.name ?? `#${r.id}`}${t('common.paren', { text: r.typeName ?? t('edit.road') })}`).join(t('common.listSep')) }) }}</p>
                <p class="text-xs text-base-content/70">{{ t('edit.tryAnotherSpotClickAgain') }}</p>
              </template>
              <div class="flex flex-wrap items-center gap-2">
                <button type="button" class="btn-solid rounded px-2 py-0.5" :disabled="busy || !jxTool.info" data-testid="jx-confirm" @click="confirmJunction">{{ t('edit.cut2') }}</button>
                <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" data-testid="jx-cancel" @click="stopJunction(); notice = null">{{ t('common.cancel') }}</button>
              </div>
            </div>
            <BareCreate v-if="bareNew && !bareNew.child" :choices="bareChoices" :busy="busy" @create="createBareNow" @cancel="bareNew = null" />
            <!-- 形狀操作（22-4a 第三步，22-4b）：使用者 2026-11-01 要求從屬性頁籤搬到編輯操作頁籤 -->
            <ShapeOps
              v-if="panelKind && selection && canFeatEdit"
              v-model:link-neighbors="linkNeighbors"
              :zoom-form="gnForm"
              v-model:single="singleDraft"
              :kind="panelKind"
              :is-new="selection.id === null"
              :geom-dirty="geomDirty"
              :editing-shape="editingShape"
              :linked-names="linkedNames"
              :busy="busy"
              :shared-by="selection.props?.sharedBy ?? null"
              :shared="!!selection.props && isSharedShape(selection.props)"
              :feat="genericFeat"
              :geom="selection.props"
              :splitting="splitting"
              :split-count="splitCount"
              :cutting="cutting"
              :line-tool="lineTool"
              :line-tool-ready="lineToolReady"
              :area-merge="areaMerge"
              :area-mode="areaMode"
              :area-merge-ready="areaMergeReady"
              @start-split="startSplit"
              @toggle-cut="toggleCut"
              @confirm-split="confirmSplit"
              @cancel-split="cancelSplit"
              @line-tool="startLineTool"
              @confirm-line-tool="confirmLineTool"
              @cancel-line-tool="stopLineTool(); notice = null"
              @area-merge="startAreaMerge"
              @confirm-area-merge="confirmAreaMerge"
              @cancel-area-merge="stopAreaMerge(); notice = null"
            />
            <!-- 修改形狀的操作提示（使用者要求：Alt＋點刪頂點要有明顯提示）。改建物、區塊形狀時一直顯示，不會被其他訊息蓋掉 -->
            <div v-if="editingShape && isShape(editKind)" class="flex flex-wrap items-center gap-x-3 gap-y-1 border-t border-base-content/15 pt-2" data-testid="shape-hints">
              <span class="text-base-content/70">{{ t('edit.operations') }}</span>
              <span>{{ t('edit.dragVertexMove') }}</span>
              <span>{{ t('edit.dragMiddleEdgeAddVertex') }}</span>
              <span class="rounded border border-warning/60 px-1.5" data-testid="hint-delete-vertex">
                <kbd class="rounded border border-base-content/40 px-1 font-mono text-xs">Alt</kbd>{{ t('edit.clickVertexDelete') }}
                <span class="text-base-content/70">{{ t('edit.mac') }} <kbd class="rounded border border-base-content/40 px-1 font-mono text-xs">Option</kbd>{{ t('edit.threeCornersLeftNothingMore') }}</span>
              </span>
              <button
                type="button" class="rounded border px-2 py-0.5" :class="mergeMode ? 'btn-solid border-transparent' : 'rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content'"
                :aria-pressed="mergeMode" data-testid="merge-vertices" @click="toggleMerge"
              >
                {{ t('edit.mergeEndpointsWithin', { mergeRadiusText }) }}
              </button>
              <!-- 多塊與挖洞（使用者 2026-10-18：建物和區塊都能用；水系面也用，0047）；線的多段（水系線，0047） -->
              <span class="basis-full text-base-content/70">{{ isLine(editKind) ? t('edit.multipleSections') : t('edit.multiplePartsHoles') }}</span>
              <button
                v-for="t in (isLine(editKind) ? PATH_TOOLS : PART_TOOLS)" :key="t" type="button" class="rounded border px-2 py-0.5"
                :class="partTool === t ? 'btn-solid border-transparent' : 'rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content'"
                :aria-pressed="partTool === t" :data-testid="`part-${t}`" @click="partTool === t ? stopPartTool() : startPartTool(t)"
              >
                {{ PART_LABEL[t] }}
              </button>
              <!-- 用臨時圖層的形狀改這筆（決策紀錄第 48 條第 6 節）：先在臨時圖層選一個形狀 -->
              <template v-if="temps.length">
                <span class="basis-full text-base-content/70">{{ t('edit.tempShape.title') }}</span>
                <button
                  v-for="m in (['replace', 'reshape'] as const)" :key="m" type="button"
                  class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content"
                  :data-testid="`temp-shape-${m}`" @click="useTempShape(m)"
                >
                  {{ PART_LABEL[m === 'replace' ? 'tempReplace' : 'tempReshape'] }}
                </button>
              </template>
            </div>

            </template>
            <!-- 吸附的細項（使用者 2026-10-18：放在編輯操作；要吸附哪些圖層在左側圖層清單）。存在這台瀏覽器。
                 臨時圖層（V2）也用這一份（決策紀錄第 43 條使用者意見 4：吸哪些圖層只看圖層清單，這裡不另設） -->
            <!-- 使用者 2026-11-01：加外框（同形狀操作）；功能名稱改成交邊設點、垂足、共邊追蹤，說明用小一號的灰字 -->
            <section v-if="sys" class="flex flex-col gap-1.5 rounded border border-base-content/20 px-2 py-1.5 text-sm" :aria-label="t('edit.snappingSettings')" data-testid="snap-bar">
              <h3 class="font-semibold">{{ t('edit.snappingSettings') }}</h3>
              <label class="flex items-center gap-1">
                {{ t('edit.distance') }}
                <input
                  type="number" class="input input-xs w-16" data-testid="snap-px"
                  :min="sys['edit.snap_px'].min" :max="sys['edit.snap_px'].max" step="1" :value="snapPx"
                  @change="onSnapPx"
                />
                {{ t('edit.pixels') }}
              </label>
              <!-- 說明文字收進每一項後面的說明鈕（使用者 2026-11-24） -->
              <div class="flex items-center gap-1">
                <label class="flex items-center gap-1">
                  <input v-model="prefs.insertOnEdge" type="checkbox" class="checkbox checkbox-xs" data-testid="snap-insert" />{{ t('edit.vertexEdge') }}
                </label>
                <HelpNote :title="t('edit.vertexEdge')" testid="snap-insert"><p>{{ t('edit.snapNote.insertOnEdge') }}</p></HelpNote>
              </div>
              <div class="flex items-center gap-1">
                <label class="flex items-center gap-1">
                  <input v-model="prefs.snapPerpendicular" type="checkbox" class="checkbox checkbox-xs" data-testid="snap-perp" />{{ t('edit.perpendicular') }}
                </label>
                <HelpNote :title="t('edit.perpendicular')" testid="snap-perp"><p>{{ t('edit.snapNote.perpendicular') }}</p></HelpNote>
              </div>
              <div class="flex items-center gap-1">
                <label class="flex items-center gap-1">
                  <input v-model="prefs.traceEdges" type="checkbox" class="checkbox checkbox-xs" data-testid="snap-trace" />{{ t('edit.edgeTracing') }}
                </label>
                <HelpNote :title="t('edit.edgeTracing')" testid="snap-trace"><p>{{ t('edit.snapNote.traceEdges') }}</p></HelpNote>
              </div>
            </section>
          </div>
        </section>

        <!-- 審查流程 R3：一直掛著（聽存檔事件、維持疊圖與頁籤上的數字），只是切到這個頁籤才看得到 -->
        <section v-show="rightTab === 'review'" role="tabpanel" :aria-label="t('edit.review.tab')" data-testid="sec-review">
          <ReviewPanel
            v-if="user" ref="reviewPanel" :api="api" :options="options" :can-feat-edit="canFeatEdit" :can-review="canReview" :active="rightTab === 'review'"
            @overlay="setReviewOverlay" @locate="reviewLocate" @count="(n) => (reviewCount = n)" @enabled="(on) => (reviewEnabled = on)" @approved="reloadAfterImport"
            @conflict="(c) => (reviewConflict = c)" @removed="onReviewRemoved"
          />
        </section>

        <section v-show="rightTab === 'helpers'" role="tabpanel" :aria-label="t('edit.helperTools')" data-testid="sec-helpers">
          <!-- 只在這次編輯，不存檔（使用者決定）：輔助點、輔助線、延長邊、輸入坐標、量距離 -->
          <div class="flex flex-wrap items-center gap-2" data-testid="helper-bar">
            <button
              v-for="ht in (['point', 'line', 'extend', 'measure'] as const)" :key="ht" type="button" class="rounded border px-2 py-0.5" :disabled="tooFar || !sys || !canHelpers"
              :class="helperTool === ht ? 'btn-solid border-transparent' : 'rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content'" :data-testid="`helper-${ht}`"
              @click="helperTool === ht ? stopHelper() : startHelper(ht)"
            >
              {{ { point: t('edit.helperPoint'), line: t('edit.helperLine'), extend: t('edit.extendEdge'), measure: t('edit.measureDistance') }[ht] }}
            </button>
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content py-0.5" :disabled="tooFar || !sys || !canHelpers" data-testid="helper-coord" @click="openCoordInput">{{ t('edit.enterCoordinates') }}</button>
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content py-0.5" :disabled="!helperCount" data-testid="helper-clear" @click="clearHelpers">{{ t('edit.clearHelpers') }}</button>
            <span v-if="helperTool" class="text-base-content/70">{{ t('edit.press') }} <kbd class="rounded border border-base-content/40 px-1 font-mono text-xs">Esc</kbd> {{ t('edit.cancel') }}</span>

          </div>
        </section>
        </div>
      </aside>
    </main>
  </div>
</template>
