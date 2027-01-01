<script setup lang="ts">
// 地圖瀏覽頁。訪客與登入者看同一套圖磚；訪客點選地圖時不查屬性，只提示要登入；
// 登入（檢視者以上、已改過臨時密碼）後點選地圖，以同一個 feature id 向 GeoServer 查完整屬性（決策紀錄第 13、15 條）。
// 搜尋訪客也能用：定位並標記；登入後同時查完整屬性（決策紀錄第 16 條）。
import { filledGroups, queryAttrs, type ClassAttrs } from '@/shared/attrs'
import { computed, nextTick, onMounted, reactive, ref, shallowRef, watch } from 'vue'
import MapView, { type PickedFeature } from '@/shared/components/MapView.vue'
import LocalCrsDialog from '@/shared/components/LocalCrsDialog.vue'
import { toLonLat } from 'ol/proj'
import MapContextMenu from '@/shared/components/MapContextMenu.vue'
import LoginDialog from '@/shared/components/LoginDialog.vue'
import AppLogo from '@/shared/components/AppLogo.vue'
import SiteLinks from '@/shared/components/SiteLinks.vue'
import SignupDialog from '@/shared/components/SignupDialog.vue'
import AccountMailDialog from '@/shared/components/AccountMailDialog.vue'
import IdentityDialog from '@/shared/components/IdentityDialog.vue'
import SearchBox from '@/shared/components/SearchBox.vue'
import { DEFAULT_HOME, loadMapStyle, type MapStyleConfig } from '@/shared/map/mapStyle'
import { LAYER_GROUPS, LAYER_TITLES, defaultGroupOn, extraLayerDefs, layerVisibility, pickRank, type LayerGroupKey, type QueryLayer } from '@/shared/map/layers'
import { accountLabel, can, canQuery, safeNext, splitHashToken, useAuth, type HashTokenKey } from '@/shared/auth'
import { BASEMAPS, BROWSE_BASEMAP_STORE, basemapDef, basemapNote, probeBasemaps, readBasemapKey, type BasemapKey, type ShownBasemap } from '@/shared/map/basemap'
import { parseViewHash } from '@/shared/map/viewState'
import BasemapGallery from './BasemapGallery.vue'
import { displayRows, loadPlaceNames, queryFeature, type QueryResult } from '@/shared/map/featureQuery'
import { describeHit, hitPick, targetZoom, type SearchHit } from '@/shared/map/search'
import { featureName, outlineCache, overlapItems, withSharers, type OverlapItem, type OverlapRules } from '@/shared/map/overlap'
import { fetchMembers, fetchSharers, JUNCTION_TYPE, membersSummary, type Members, type Sharer } from '@/shared/map/members'
import OverlapList from '@/shared/components/OverlapList.vue'
import FilterPanel from '@/shared/components/FilterPanel.vue'
import type { FilterItem } from '@/shared/map/filter'
import { useMapFilter } from '@/shared/map/useMapFilter'
import { searchFeatures } from '@/shared/map/search'
import { englishNames, t } from '@/shared/i18n'
import LanguageMenu from '@/shared/components/LanguageMenu.vue'
import GeoLocate from '@/shared/components/GeoLocate.vue'
import MapRotate from '@/shared/components/MapRotate.vue'
import AccountMenu from '@/shared/components/AccountMenu.vue'
import { ChevronsRight, Funnel, Layers, SquarePen } from '@lucide/vue'

const auth = useAuth()
const { user, ready } = auth

const mapStyle = shallowRef<MapStyleConfig>()
const loadError = ref('')
// 目前地圖畫面的網址 hash：到編輯頁的連結帶著它，地圖停在同一處（使用者要求）
// 邀請連結 /#invite=<權杖>（0124；決策紀錄第 45 條）：地圖讀 hash 之前先取出權杖、從網址拿掉（不留在瀏覽紀錄與地圖的 hash）
// 已經開著地圖時貼上邀請連結只是 hash 改變、頁面不重新載入：hashchange 時也取一次
// 0125：信裡的確認連結 /#verify=…、重設密碼 /#reset=… 同樣處理
function takeToken(key: HashTokenKey): string | null {
  const r = splitHashToken(window.location.hash, key)
  if (r.token) window.history.replaceState(null, '', window.location.pathname + window.location.search + r.rest)
  return r.token
}
const takeInvite = () => takeToken('invite')
const inviteToken = ref(takeInvite())
/** email 的對話窗（0125）：填或改 email、忘記密碼、信裡的重設連結、確認連結 */
/** 當地坐標系統的設定（帳號選單；右鍵選單的坐標照它） */
const localCrsOpen = ref(false)
function mapCenter(): [number, number] {
  const c = mapView.value?.getMap()?.getView().getCenter()
  return c ? (toLonLat(c) as [number, number]) : [120.68, 24.14]
}
const identityOpen = ref(false)
const mailDialog = ref<'email' | 'forgot' | 'reset' | 'verify' | null>(null)
const mailToken = ref<string | null>(null)
function takeMailToken() {
  const v = takeToken('verify')
  const r = v ? null : takeToken('reset')
  if (!v && !r) return false
  mailToken.value = v ?? r
  mailDialog.value = null
  // 下一輪再打開：同一個對話窗換權杖時要重新查
  void nextTick(() => (mailDialog.value = v ? 'verify' : 'reset'))
  return true
}
takeMailToken()
const viewHash = ref(window.location.hash)
// 底圖的 crossOrigin 要在建立地圖前探測決定（見 shared/map/basemap.ts）；探測與讀樣式同時進行
// 2026-11-19 起可切換底圖（BasemapGallery.vue；同編輯頁的四種），國土測繪中心與 OSM 是不同主機，各探測一次；選的底圖記在這台瀏覽器
const basemap = reactive<{ crossOrigin: 'anonymous' | undefined; visible: boolean; key: BasemapKey; crossOrigins: Partial<Record<BasemapKey, 'anonymous' | undefined>> }>({
  crossOrigin: undefined, visible: true, key: readBasemapKey(() => window.localStorage.getItem(BROWSE_BASEMAP_STORE)), crossOrigins: {},
})
/** 實際顯示的底圖：臺灣以外、底圖服務連不上時自動換成 OSM（MapView） */
const shownBasemap = ref<ShownBasemap>({ key: basemap.key, failed: false })
watch(() => basemap.key, (k) => {
  try {
    window.localStorage.setItem(BROWSE_BASEMAP_STORE, k)
  } catch {
    // 私密視窗、封鎖網站資料：不記也能用
  }
})
/** 底圖縮圖用的地圖中心與縮放（網址 hash 跟著地圖走；還沒有 hash 時用 MapView 的預設畫面） */
// 網址沒帶畫面時用起始位置（0129，同 MapView）
const thumbView = computed(() => parseViewHash(viewHash.value) ?? mapStyle.value?.home ?? DEFAULT_HOME)

// ---- 登入對話框 ----
// nginx 擋下 /edit/、/admin/ 時導回 /?login=1&next=原網址（未登入）或 /?forbidden=1&next=（權限不夠或須先改密碼）
const params = new URLSearchParams(window.location.search)
const nextUrl = safeNext(params.get('next'))
const dialog = ref<'login' | 'change' | null>(null)
/** 申請帳號、用邀請連結（0124） */
const signup = ref<'apply' | 'invite' | null>(inviteToken.value ? 'invite' : null)
window.addEventListener('hashchange', () => {
  if (takeMailToken()) return
  const tok = takeInvite()
  if (!tok) return
  inviteToken.value = tok
  dialog.value = null
  signup.value = null
  // 下一輪再打開：同一個對話窗換權杖時要重新查
  void nextTick(() => (signup.value = 'invite'))
})
const canApply = ref(false)
const notice = ref('')

// 圖層欄可收合（使用者 2026-11-24：手機上右側的圖層欄太佔版面）：手機寬度（< 640px）預設收起、桌面預設展開；
// 按過的選擇記在這台瀏覽器（只是個人的偏好，讀寫失敗就用預設）
const LAYERS_COLLAPSED_STORE = 'fgis.browse.layersCollapsed'
function readLayersCollapsed(): boolean {
  try {
    const v = localStorage.getItem(LAYERS_COLLAPSED_STORE)
    if (v === '1' || v === '0') return v === '1'
  } catch {
    // 私密瀏覽等讀不到：用預設
  }
  return typeof window !== 'undefined' && window.matchMedia?.('(max-width: 639px)').matches === true
}
const layersCollapsed = ref(readLayersCollapsed())
watch(layersCollapsed, (v) => {
  try {
    localStorage.setItem(LAYERS_COLLAPSED_STORE, v ? '1' : '0')
  } catch {
    // 存不了就算了
  }
})

function cleanUrl() {
  // 處理完 login／forbidden 參數就從網址拿掉，重新整理不會再跳出對話框
  // 保留 hash（地圖畫面 #map=…，從編輯頁導回來登入時帶著）
  window.history.replaceState(null, '', window.location.pathname + window.location.hash)
}

function afterAuthChange() {
  if (user.value?.mustChangePassword) {
    dialog.value = 'change'
    return
  }
  dialog.value = null
  // 還沒填 email（0125）：改完密碼接著填，填完才能用（後端也擋）
  if (user.value?.mustSetEmail) {
    mailDialog.value = 'email'
    return
  }
  // 從 /edit/ 等頁被導回來登入的：登入完成回原頁（只接受站內路徑，見 safeNext）
  if (user.value && nextUrl) window.location.assign(nextUrl + window.location.hash)
}

onMounted(async () => {
  try {
    const [style, cors] = await Promise.all([loadMapStyle(), probeBasemaps(BASEMAPS), auth.refresh(), auth.signupOpen().then((v) => (canApply.value = v))])
    basemap.crossOrigins = cors
    basemap.crossOrigin = cors.emap_gray
    for (const d of extraLayerDefs(style.layers)) extraOn[d.code] = d.defaultOn
    mapStyle.value = style
  } catch (e) {
    loadError.value = e instanceof Error ? e.message : String(e)
  }
  if (user.value?.mustChangePassword) {
    dialog.value = 'change'
  } else if (user.value?.mustSetEmail && !mailDialog.value) {
    mailDialog.value = 'email'
  } else if (params.get('login') === '1' && !user.value) {
    notice.value = nextUrl ? t('browse.needLogin', { url: nextUrl }) : ''
    dialog.value = 'login'
  } else if (params.get('forbidden') === '1') {
    notice.value = user.value
      ? t('browse.forbidden', { role: accountLabel(user.value), url: nextUrl ?? t('browse.thatPage') })
      : t('browse.forbiddenGuest')
    if (!user.value) dialog.value = 'login'
  }
  if (params.has('login') || params.has('forbidden')) cleanUrl()
})

// 登入後若須改臨時密碼，對話框直接切到改密碼（改完前什麼都不能做；後端也擋）
watch(
  () => user.value?.mustChangePassword,
  (must) => {
    if (must) dialog.value = 'change'
  },
)
watch(
  () => user.value?.mustSetEmail,
  (must) => {
    if (must && !user.value?.mustChangePassword && mailDialog.value !== 'verify') mailDialog.value = 'email'
  },
)
/** 填了 email 還沒點確認連結（0125）：提醒去收信 */
const emailUnconfirmed = computed(() => !!user.value?.emailPending && !user.value.mustSetEmail)
/** 從郵件對話窗回到登入（重設密碼後、連結失效時重寄） */
function mailToLogin() {
  const wasReset = mailDialog.value === 'reset'
  mailDialog.value = null
  if (wasReset && !user.value) {
    notice.value = ''
    dialog.value = 'login'
  } else if (!wasReset) {
    mailDialog.value = 'forgot'
  }
}

async function logout() {
  await auth.logout()
  closePanel()
}

// 圖層開關依主要分類（0032，決策紀錄第 20 條補充 B 方案）；一個開關控制該分類的點、線、面。
// 0049（第 23 條）：交通、水系底下多一個「中心線」子開關，預設關閉；上一層控制形狀（面、單線、名稱）
const groupOn = reactive<Record<LayerGroupKey, boolean>>(defaultGroupOn())
const visible = computed(() => layerVisibility(groupOn))
// 後台新增的圖層（0072；決策紀錄第 33 條）：一個圖層一個開關，預設照後台的設定；列在內建圖層之後
const extraOn = reactive<Record<string, boolean>>({})
const extraDefs = computed(() => extraLayerDefs(mapStyle.value?.layers).slice().reverse())

/** 查詢面板的「圖層」：後台新增的圖層依主要分類找圖層名稱（搜尋來的沒有點到的圖層名稱） */
function titleOf(layer: QueryLayer, typeCode?: string | null): string {
  if (layer !== 'extra_feature') return LAYER_TITLES[layer]
  const main = typeCode?.split('.')[0]
  return extraLayerDefs(mapStyle.value?.layers).find((d) => !!main && d.mains.includes(main))?.name ?? t('browse.otherLayer')
}

const zoom = ref(0)
const zoomText = computed(() => zoom.value.toFixed(1))

// ---- 點選查詢、搜尋定位 ----
/** 分類屬性：失敗只顯示在屬性那一段，不影響基本資料 */
async function loadAttrs(id: number, seq: number) {
  if (!Number.isSafeInteger(id) || id <= 0) return
  try {
    const c = await queryAttrs(id)
    if (seq === querySeq) attrClasses.value = c ?? []
  } catch (e) {
    if (seq === querySeq) attrError.value = e instanceof Error ? e.message : String(e)
  }
}
const mapView = ref<InstanceType<typeof MapView>>()
const picked = ref<PickedFeature[] | null>(null)
const searchHit = ref<SearchHit | null>(null) // 從搜尋選來的：面板顯示它的名稱與分類（訪客也看得到）
// 0070：沒有幾何的圖徵（搜尋的 kind＝group）不查 GeoServer，面板列出成員與經過的區（訪客也看得到）
const groupMembers = shallowRef<Members | null>(null)
const membersError = ref('')
let membersSeq = 0
const result = ref<QueryResult | null>(null)
// 分類屬性（0043；決策紀錄第 20 條）：基本資料走 GeoServer，分類附帶的欄位另向後端取（欄位由後台動態增減）
const attrClasses = ref<ClassAttrs[] | null>(null)
const attrError = ref('')
const queryError = ref('')
const querying = ref(false)
let querySeq = 0
let outlineSeq = 0

/**
 * 選到的圖徵畫形狀外框（0066；使用者 2026-11-01：點選和搜尋一樣）：線、面畫外框，主點畫圈，Group 子圖徵另一種外框。
 * 拿不到外框（地圖上看不到、網路錯誤）時：搜尋的保留代表點上的圈，點選的不畫
 */
// ---- 篩選（0091，決策紀錄第 37 條）：搜尋框旁的［篩選］打開；訪客只有分類、行政區，登入才有屬性
const filterOpen = ref(false)
// 面板第一次打開才建立，之後關掉只是藏起來（v-show）：條件與結果留著，「地圖只顯示符合的」關掉面板仍有效
const filterMounted = ref(false)
const filterPanel = ref<InstanceType<typeof FilterPanel>>()
function openFilter() {
  filterOpen.value = true
  if (filterMounted.value) filterPanel.value?.reshow()
  filterMounted.value = true
}
// 第二期（0092，使用者 2026-11-15）：地圖只顯示符合的——不符合的淡化、符合的畫小圓點
const mapFilter = useMapFilter(false, { getViewBox: () => mapView.value?.getViewBox(), apply: (m) => mapView.value?.setFilterMatch(m) })
/** 點到小圓點（還沒到出現級的那一筆）：照搜尋 #編號 定位並查詢 */
async function onMatchPick(id: number) {
  try {
    const [hit] = await searchFeatures(`#${id}`, { near: mapView.value?.getCenterLonLat() })
    if (hit) await onSearchSelect(hit)
  } catch {
    // 定位不到：不動
  }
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
/** 選清單的一筆：移過去、畫外框、查屬性（訪客只顯示名稱與位置） */
function onFilterChoose(i: FilterItem) {
  if (i.lon == null || i.lat == null) return
  overlap.value = null
  searchHit.value = null
  groupMembers.value = null
  mapView.value?.focusOn(i.lon, i.lat, Math.max(zoom.value, 17))
  void showOutline(i.id)
  if (!i.layer) return
  const layer = i.layer as QueryLayer
  void showFeature({
    layer, id: i.id, props: i.geomId == null ? {} : { id: i.id, geom_id: i.geomId }, title: titleOf(layer, i.typeCode), zIndex: 0,
    geom: layer === 'landmark_point' ? 'point' : layer.endsWith('_line') ? 'line' : 'area',
  })
}
function closeFilter() {
  filterOpen.value = false
  mapView.value?.showFilterPoints([])
}

async function showOutline(id: number | null) {
  const seq = ++outlineSeq
  if (id === null) return
  // 外框只是標示：取不到時照舊（面板照樣顯示屬性）；重疊清單滑過來滑過去時同一筆只取一次
  const o = await outlines.get(id)
  if (seq === outlineSeq && o) mapView.value?.showOutline(o)
}
const outlines = outlineCache()

// 點到的地方疊著好幾筆時列出全部（開發期程第 12 項；使用者 2026-11-01 決定）：照舊選最上層，滑過清單畫外框、點清單換選
const overlap = shallowRef<{ items: OverlapItem<PickedFeature>[]; x: number; y: number; seq: number } | null>(null)
const overlapActive = ref<string | null>(null)
let overlapSeq = 0
const PICK_RULES: OverlapRules<PickedFeature> = {
  // 主鍵 (id, geom_id) 的圖層（交通、水系、地標面）圖徵 id 在屬性裡；都沒有時不要變成 0（Number(null)）
  featureId: (f) => {
    const raw = f.props.id ?? f.id
    return raw == null ? null : Number(raw)
  },
  // 疊在一起時：點、線優先，同一類取上面的圖層（疊放順序 0072 起由後台決定）
  rank: pickRank,
  // 英文介面列英文名稱（0107）：圖磚的 label_en（點、線）或 name_en（面、新增圖層的形狀），沒有就用主要名稱
  name: (f) => featureName(f.props, englishNames()),
  layerName: (f) => f.title,
}

function closePanel() {
  overlap.value = null
  membersSeq++
  groupMembers.value = null
  membersError.value = ''
  picked.value = null
  searchHit.value = null
  result.value = null
  attrClasses.value = null
  attrError.value = ''
  querySeq++ // 還在路上的查詢回來也不顯示
  querying.value = false
  outlineSeq++
  mapView.value?.clearMarker()
}

function onPick(features: PickedFeature[], pixel: [number, number]) {
  searchHit.value = null
  membersSeq++
  groupMembers.value = null
  membersError.value = ''
  outlineSeq++
  mapView.value?.clearMarker()
  outlines.clear()
  const items = overlapItems(features, PICK_RULES)
  overlap.value = items.length > 1 ? { items, x: pixel[0], y: pixel[1], seq: ++overlapSeq } : null
  sharerSeq++
  if (!items.length) {
    closePanel()
    return
  }
  void addSharers(items, pixel)
  return choosePick(items[0])
}

/**
 * 點到路口面（0087 的共用的面，圖磚只畫路口那一筆）：重疊清單也列出連結它的道路（0088，使用者 2026-11-11）。
 * 讀回來之前清單照舊；讀不到不影響點選
 */
let sharerSeq = 0
async function addSharers(items: OverlapItem<PickedFeature>[], pixel: [number, number]) {
  const jx = items.filter((i) => i.featureId !== null && i.pick.props.type_code === JUNCTION_TYPE)
  if (!jx.length) return
  const seq = sharerSeq
  try {
    const lists = new Map(await Promise.all(jx.map(async (i) => [i.featureId!, await fetchSharers(i.featureId!)] as const)))
    if (seq !== sharerSeq) return
    const all = withSharers(items, (it) => (lists.get(it.featureId ?? -1) ?? []).map((x) => sharerItem(x)))
    if (all.length > 1) overlap.value = { items: all, x: pixel[0], y: pixel[1], seq: ++overlapSeq }
  } catch {
    // 列不出道路：清單照舊
  }
}
function sharerItem(x: Sharer) {
  const layer = x.layer as QueryLayer
  const title = titleOf(layer, x.typeCode)
  const pick: PickedFeature = {
    layer, id: x.id, props: { id: x.id, geom_id: x.geomId, type_code: x.typeCode }, title, zIndex: 0,
    geom: layer.endsWith('_line') ? 'line' : 'area',
  }
  return { featureId: x.id, title: x.name, sub: [title, `#${x.id}`, t('browse.sharesJunction')].join(t('common.sep')), pick }
}

function choosePick(it: OverlapItem<PickedFeature>) {
  overlapActive.value = it.key
  void showOutline(it.featureId)
  return showFeature(it.pick)
}

/** 滑過清單的一筆畫它的外框；離開清單畫回選到的那一筆 */
function onOverlapHover(key: string | null) {
  const items = overlap.value?.items ?? []
  const it = items.find((i) => i.key === (key ?? overlapActive.value))
  if (it?.featureId == null) {
    outlineSeq++
    mapView.value?.clearMarker()
    return
  }
  void showOutline(it.featureId)
}

function closeOverlap() {
  sharerSeq++
  if (!overlap.value) return
  onOverlapHover(null) // 滑過時畫的外框換回選到的那一筆（要在清掉清單之前：選到的那一筆從清單裡找）
  overlap.value = null
}

function onView(h: string) {
  viewHash.value = h
  closeOverlap()
  mapFilter.moved()
}

function onOverlapChoose(key: string) {
  const it = overlap.value?.items.find((i) => i.key === key)
  if (it) return choosePick(it)
}

function onSearchSelect(hit: SearchHit) {
  // 道路、河川（有外接範圍）縮放到整條（使用者 2026-10-18 決定）；點放大到名稱看得到。沒有幾何的圖徵（0070）縮放到成員的範圍
  if (hit.bbox) mapView.value?.focusOnExtent(hit.bbox, hit.lon, hit.lat, hit.minZoom ?? 11)
  else mapView.value?.focusOn(hit.lon, hit.lat, targetZoom(hit, zoom.value))
  overlap.value = null
  outlines.clear()
  void showOutline(hit.id)
  const pick = hitPick(hit)
  if (!pick) {
    // 沒有幾何的圖徵：外框畫成員（0066 的 Group 子圖徵外框），面板列出成員
    picked.value = []
    result.value = null
    querying.value = false
    querySeq++
    searchHit.value = hit
    return showMembers(hit.id)
  }
  groupMembers.value = null
  const r = showFeature({ ...pick, title: titleOf(pick.layer, hit.typeCode), zIndex: 0, geom: hit.bbox ? 'line' : 'point' })
  searchHit.value = hit
  return r
}

async function showMembers(id: number) {
  const seq = ++membersSeq
  groupMembers.value = null
  membersError.value = ''
  try {
    const m = await fetchMembers(id)
    if (seq !== membersSeq) return
    if (m) groupMembers.value = m
    else membersError.value = t('browse.goneFromMap')
  } catch (e) {
    if (seq === membersSeq) membersError.value = e instanceof Error ? e.message : String(e)
  }
}

async function showFeature(target: PickedFeature) {
  picked.value = [target]
  result.value = null
  attrClasses.value = null
  attrError.value = ''
  queryError.value = ''
  const seq = ++querySeq
  querying.value = false
  if (!canQuery(user.value)) return
  querying.value = true
  try {
    // 行政區名稱（0114）一起載入（只載一次；失敗照代碼顯示）
    const [r] = await Promise.all([queryFeature(target), loadPlaceNames()])
    if (seq !== querySeq) return // 連點時只顯示最後一次
    result.value = r
    if (!r) queryError.value = t('browse.notInGeoServer')
    else void loadAttrs(Number(r.properties.id ?? target.id), seq)
  } catch (e) {
    if (seq !== querySeq) return
    queryError.value = e instanceof Error ? e.message : String(e)
    // session 過期：更新登入狀態
    await auth.refresh()
  } finally {
    if (seq === querySeq) querying.value = false
  }
}
</script>

<template>
  <div class="flex h-full flex-col bg-base-100 text-base-content">
    <header class="flex flex-wrap items-center gap-x-3 gap-y-2 border-b border-base-content/15 px-4 py-2">
      <h1 class="flex shrink-0 items-center gap-2 text-lg font-semibold"><AppLogo />{{ t('browse.title') }}</h1>
      <!-- 窄螢幕（手機）搜尋框自成一列放在最下面，否則會被擠到幾乎看不到 -->
      <div class="order-last basis-full sm:order-none sm:basis-auto sm:flex-1">
        <SearchBox :get-near="() => mapView?.getCenterLonLat()" @select="onSearchSelect">
          <!-- 篩選：漏斗圖示，緊貼搜尋框右邊（使用者 2026-11-24） -->
          <template #append>
            <button type="button" class="-ms-px inline-flex shrink-0 items-center rounded-e border px-2"
                    :class="filterOpen ? 'border-transparent bg-primary text-primary-content' : 'border-base-content/30 bg-base-100 text-base-content hover:bg-base-content/10'"
                    :aria-pressed="filterOpen" :aria-label="t('filter.title')" :title="t('filter.title')" data-testid="filter-toggle"
                    @click="filterOpen ? closeFilter() : openFilter()"><Funnel :size="16" aria-hidden="true" /></button>
          </template>
        </SearchBox>
      </div>
      <!-- 手機寬度藏起來（標題列放不下；使用者 2026-11-24） -->
      <span class="hidden shrink-0 text-sm text-base-content/70 sm:inline" data-testid="zoom">{{ t('browse.zoom', { z: zoomText }) }}</span>
      <!-- 地圖編輯是圖示按鈕；登入者、後台、變更密碼、登入／登出收進帳號選單（使用者 2026-11-24） -->
      <div class="ms-auto flex items-center gap-2" data-testid="account">
        <LanguageMenu :logged-in="!!user" />
        <a v-if="ready && can(user, 'edit')" :href="`/edit/${viewHash}`"
           class="inline-flex size-8 items-center justify-center rounded border border-base-content/30 bg-base-100 text-base-content hover:bg-base-content/10"
           :title="t('browse.toEdit')" :aria-label="t('browse.toEdit')" data-testid="to-edit"><SquarePen :size="17" aria-hidden="true" /></a>
        <AccountMenu v-if="ready" :user="user ? { displayName: user.displayName, roleName: accountLabel(user), isAdmin: can(user, 'admin'), email: user.email, emailPending: user.emailPending } : null"
                     can-email can-identity @identity="identityOpen = true" can-local-crs @local-crs="localCrsOpen = true" @login="(notice = ''), (dialog = 'login')" @change="dialog = 'change'" @email="mailDialog = 'email'" @logout="logout" />
        <!-- 關於、原始碼（使用者 2026-12-01：原本在地圖左下角；AGPL 第 7 條的附加條件要保留，NOTICE.md 第 2 節） -->
        <SiteLinks />
      </div>
    </header>

    <p v-if="emailUnconfirmed && mailDialog === null" class="border-b border-base-content/15 px-4 py-2 text-sm" role="status" data-testid="email-unconfirmed">
      {{ t('mail.unconfirmedBanner', { email: user!.emailPending! }) }}
      <button type="button" class="ms-1 underline" @click="mailDialog = 'email'">{{ t('mail.resendShort') }}</button>
    </p>
    <p v-if="notice && dialog === null" class="border-b border-base-content/15 px-4 py-2 text-sm" role="status" data-testid="notice">
      {{ notice }}
      <button type="button" class="ms-2 underline" @click="notice = ''">{{ t('browse.gotIt') }}</button>
    </p>

    <main class="relative min-h-0 flex-1">
      <p v-if="loadError" class="p-4 text-error" role="alert">{{ t('browse.loadError', { message: loadError }) }}</p>
      <p v-else-if="!mapStyle" class="p-4 text-base-content/70">{{ t('common.loading') }}</p>
      <MapView v-else ref="mapView" :map-style="mapStyle" :visible="visible" :extra-visible="extraOn" :basemap="basemap" :sensitive="can(auth.user.value, 'view_r')" @pick="onPick" @zoom="(z) => (zoom = z)" @view="onView" @match-pick="onMatchPick" @basemap-shown="(k) => (shownBasemap = k)" />
      <!-- GPS 定位（開發期程第 10 項）：縮放按鈕正下方 -->
      <GeoLocate v-if="mapStyle && !loadError" :get-map="() => mapView?.getMap()" />
      <!-- 右鍵選單（複製經緯度、當地坐標）與中鍵平移（使用者 2026-12-02） -->
      <MapContextMenu v-if="mapStyle && !loadError" :get-map="() => mapView?.getMap()" />
      <FilterPanel v-if="filterMounted && mapStyle" v-show="filterOpen" ref="filterPanel" v-model:map-only="mapFilter.mapOnly.value"
                   class="absolute top-3 left-3 z-20 max-h-[70%] w-80 max-w-[calc(100%-1.5rem)]"
                   :edit="false" :can-attrs="canQuery(user)" :get-view="filterView" :map-status="mapFilter.text.value"
                   @choose="onFilterChoose" @results="onFilterResults" @close="closeFilter" @applied="(c) => (mapFilter.applied.value = c)" />
      <!-- 地圖只顯示符合的：面板關著時在左上說明，可一鍵取消（面板開著時說明在面板裡）。left-12 讓開縮放按鈕（對外網址實測時蓋住了「＋」）、右邊留給圖層開關 -->
      <div v-if="!filterOpen && mapFilter.text.value"
           class="absolute top-3 left-12 z-20 flex max-w-[calc(100%-14rem)] items-center gap-2 rounded-lg border border-base-content/20 bg-base-100 px-3 py-1 text-xs text-base-content shadow"
           role="status" data-testid="map-filter-status">
        <span class="min-w-0">{{ mapFilter.text.value }}</span>
        <button type="button" class="shrink-0 underline" data-testid="map-filter-cancel" @click="mapFilter.cancel()">{{ t('common.cancel') }}</button>
      </div>
      <!-- 地圖移動後清單的位置對不上點的地方，關掉（選到的那一筆不變） -->
      <OverlapList
        v-if="overlap" :key="overlap.seq" :items="overlap.items" :x="overlap.x" :y="overlap.y" :active-key="overlapActive"
        @hover="onOverlapHover" @choose="onOverlapChoose" @close="closeOverlap"
      />

      <!-- 圖層開關（浮動面板：base-100 當底、base-content 當字，見 CLAUDE.md 第七節 FlyonUI 主題色） -->
      <!-- 右上一欄（使用者 2026-11-25）：最上面是地圖轉向（正北／跟隨面向），下面是圖層按鈕或圖層面板 -->
      <div class="pointer-events-none absolute top-3 right-3 z-10 flex max-h-[calc(100%-1.5rem)] flex-col items-end gap-2">
      <MapRotate v-if="mapStyle && !loadError" class="pointer-events-auto" :get-map="() => mapView?.getMap()" />
      <!-- 收起時只剩一顆圖層按鈕（使用者 2026-11-24） -->
      <button v-if="layersCollapsed" type="button"
              class="pointer-events-auto inline-flex items-center gap-1 rounded-lg border border-base-content/20 bg-base-100 px-2 py-1.5 text-sm text-base-content shadow hover:bg-base-content/10"
              :aria-label="t('browse.layersExpand')" :title="t('browse.layersExpand')" aria-expanded="false" data-testid="layers-expand"
              @click="layersCollapsed = false">
        <Layers :size="16" aria-hidden="true" /><span class="hidden sm:inline">{{ t('browse.layers') }}</span>
      </button>
      <section v-else
        class="pointer-events-auto min-h-0 overflow-y-auto rounded-lg border border-base-content/20 bg-base-100 p-3 text-sm text-base-content shadow"
        :aria-label="t('browse.layers')" data-testid="layers-panel"
      >
        <div class="mb-1 flex items-center gap-2">
          <h2 class="font-semibold">{{ t('browse.layers') }}</h2>
          <button type="button" class="ms-auto inline-flex items-center rounded border border-base-content/30 px-1 text-base-content/80 hover:bg-base-content/10"
                  :aria-label="t('browse.layersCollapse')" :title="t('browse.layersCollapse')" aria-expanded="true" data-testid="layers-collapse"
                  @click="layersCollapsed = true"><ChevronsRight :size="16" aria-hidden="true" /></button>
        </div>
        <label v-for="g in LAYER_GROUPS" :key="g.key" :for="`layer-${g.key}`" class="flex cursor-pointer items-center gap-2 py-0.5"
               :class="g.parent ? ['ps-6 text-xs', groupOn[g.parent] ? '' : 'text-base-content/50'] : ''">
          <input :id="`layer-${g.key}`" v-model="groupOn[g.key]" type="checkbox" :class="g.parent ? 'checkbox checkbox-xs' : 'checkbox checkbox-sm'"
                 :disabled="!!g.parent && !groupOn[g.parent]" :data-testid="`layer-${g.key}`" />
          {{ g.title }}
        </label>
        <label v-for="d in extraDefs" :key="d.code" :for="`layer-x-${d.code}`" class="flex cursor-pointer items-center gap-2 py-0.5">
          <input :id="`layer-x-${d.code}`" v-model="extraOn[d.code]" type="checkbox" class="checkbox checkbox-sm" :data-testid="`layer-x-${d.code}`" />
          {{ d.name }}
        </label>
        <div class="flex items-center gap-2 py-0.5">
          <label for="layer-basemap" class="flex min-w-0 cursor-pointer items-center gap-2">
            <input id="layer-basemap" v-model="basemap.visible" type="checkbox" class="checkbox checkbox-sm" data-testid="layer-basemap" />
            <span>{{ t('basemap.title') }} <span class="text-xs text-base-content/70" data-testid="basemap-current" :title="basemapNote(basemap.key, shownBasemap) || undefined">{{ basemapDef(shownBasemap.key).title }}</span></span>
          </label>
          <BasemapGallery v-model="basemap.key" :center="thumbView.center" :zoom="thumbView.zoom" @choose="basemap.visible = true" />
        </div>
        <p v-if="shownBasemap.failed && basemap.visible" class="w-0 min-w-full text-xs text-base-content/70" data-testid="basemap-failed">{{ basemapNote(basemap.key, shownBasemap) }}</p>
      </section>
      </div>

      <!-- 點選結果。篩選面板開著時它佔住左邊（w-80）：寬螢幕移到它右邊，窄螢幕疊在它上面（不然從清單選一筆，屬性被蓋住看不到） -->
      <section
        v-if="picked"
        class="absolute bottom-3 left-3 max-h-[60%] max-w-sm overflow-auto rounded-lg border border-base-content/20 bg-base-100 p-3 text-sm text-base-content shadow"
        :class="filterOpen ? 'z-30 sm:left-[21.5rem]' : 'z-10'"
        data-testid="pick-panel"
      >
        <div class="mb-1 flex items-center">
          <h2 class="font-semibold">{{ t('browse.queryTitle') }}</h2>
          <button type="button" class="ms-auto px-1 text-base-content/70" :aria-label="t('common.close')" @click="closePanel">✕</button>
        </div>
        <div v-if="searchHit" class="mb-2" data-testid="search-hit">
          <div class="font-medium">{{ describeHit(searchHit).title }}</div>
          <div v-if="describeHit(searchHit).subtitle" class="text-xs text-base-content/70">{{ describeHit(searchHit).subtitle }}</div>
          <div v-if="describeHit(searchHit).note" class="text-xs text-base-content/70">{{ describeHit(searchHit).note }}</div>
        </div>
        <!-- 0070：沒有幾何的圖徵：成員與經過的區（訪客也看得到） -->
        <div v-if="searchHit?.kind === 'group'" class="flex flex-col gap-1" data-testid="group-members">
          <p v-if="membersError" class="text-error" role="alert">{{ membersError }}</p>
          <p v-else-if="!groupMembers">{{ t('browse.loadingMembers') }}</p>
          <template v-else>
            <p v-for="line in membersSummary(groupMembers)" :key="line" class="text-xs text-base-content/75">{{ line }}</p>
            <ul class="list-disc ps-5">
              <li v-for="m in groupMembers.members" :key="m.id">{{ m.name ?? t('common.noName') }}<span v-if="m.typeName" class="ms-1 text-xs text-base-content/75">{{ m.typeName }}</span></li>
            </ul>
          </template>
        </div>
        <p v-else-if="!user">{{ t('browse.guestHint') }}</p>
        <p v-else-if="user.mustChangePassword">{{ t('browse.changeFirst') }}</p>
        <p v-else-if="user.mustSetEmail">{{ t('mail.setFirst') }}</p>
        <p v-else-if="querying">{{ t('browse.querying') }}</p>
        <p v-else-if="queryError" class="text-error" role="alert">{{ queryError }}</p>
        <table v-else-if="result" class="w-full" data-testid="attr-table">
          <tbody>
            <tr><th class="pe-3 text-start font-normal text-base-content/70">{{ t('browse.layer') }}</th><td>{{ picked?.[0]?.title ?? titleOf(result.layer, result.properties.type_code as string | undefined) }}</td></tr>
            <tr v-for="[label, value] in displayRows(result.properties)" :key="label">
              <th class="pe-3 text-start align-top font-normal text-base-content/70">{{ label }}</th>
              <td class="break-all">{{ value }}</td>
            </tr>
          </tbody>
        </table>
        <!-- 分類屬性：每一條分類路徑一段（主分類展開），依所屬分類分組；只列有填的 -->
        <p v-if="result && attrError" class="mt-2 text-error" role="alert">{{ t('browse.attrError', { message: attrError }) }}</p>
        <div v-else-if="result && attrClasses" class="mt-2 flex flex-col gap-1" data-testid="class-attrs-view">
          <details v-for="c in attrClasses" :key="c.typeCode" :open="c.isPrimary" class="rounded border border-base-content/15 px-2 py-1">
            <summary class="cursor-pointer">{{ c.path.join(' › ') }}<span class="ms-1 text-xs text-base-content/60">{{ t(c.isPrimary ? 'browse.primaryClass' : 'browse.secondaryClass') }}</span></summary>
            <p v-if="!filledGroups(c).length" class="text-xs text-base-content/60">{{ c.fields.length ? t('browse.noFilled') : t('filter.noAttrFields') }}</p>
            <table v-for="g in filledGroups(c)" :key="g.owner" class="mt-1 w-full">
              <caption class="text-start text-xs text-base-content/60">{{ g.owner }}</caption>
              <tbody>
                <tr v-for="[label, value] in g.rows" :key="label">
                  <th class="pe-3 text-start align-top font-normal text-base-content/70">{{ label }}</th>
                  <td class="break-all">{{ value }}</td>
                </tr>
              </tbody>
            </table>
          </details>
        </div>
      </section>
    </main>

    <LocalCrsDialog v-if="localCrsOpen" :center="mapCenter()" @close="localCrsOpen = false" />
    <LoginDialog v-if="dialog" :mode="dialog" :notice="notice" :can-apply="canApply && dialog === 'login'" can-forgot
                 @close="dialog = null" @done="afterAuthChange" @apply="(dialog = null), (signup = 'apply')"
                 @forgot="(dialog = null), (mailDialog = 'forgot')" />
    <AccountMailDialog v-if="mailDialog" :mode="mailDialog" :token="mailToken ?? undefined"
                       @close="mailDialog = null" @done="(mailDialog = null), afterAuthChange()" @login="mailToLogin" />
    <IdentityDialog v-if="identityOpen" @close="identityOpen = false" />
    <SignupDialog v-if="signup" :mode="signup" :token="inviteToken ?? undefined" @close="signup = null" @done="(signup = null), afterAuthChange()" />
  </div>
</template>
