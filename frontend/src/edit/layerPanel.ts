// 編輯頁左側的圖層清單（使用者 2026-10-18，參考 ArcGIS、QGIS）：每一層有［顯示］［選取］［吸附］三個開關。
// 還不能編輯的圖層（交通、水系）先只能控制顯示，選取、吸附等那一層開放編輯時再打開（使用者決定的順序：區塊 → 水系 → 交通；交通 0085 打開）。
// 地標的區塊 2026-10-18 開放（0046）：這一列的選取、吸附是區塊；0083 起地標點、區塊走通用編輯（LANDMARK、SITE），列的代碼照舊。
// 規則：隱藏的圖層不能選取、不吸附（看不到的東西被點到、被吸過去會嚇到人）。
// 2026-10-19 使用者要求：次圖層做成收合清單（地標 → 地標點、範圍與區塊；交通、水系 → 線、面），開關到子圖層；
// 群組那一列的開關一次設定底下全部（部分開著時顯示半勾）。
import { t } from '@/shared/i18n'
import type { LayerKey } from '@/shared/map/layers'
import { BUILDING, DIM_NAME, genericKind, LANDMARK, parseGenericKind, ROLE_DIM, SITE, TRANSPORT_AREA, TRANSPORT_LINE, WATER_AREA, WATER_LINE, type Dim, type GenericKind, type Kind, type LayerTypeOption } from '@/shared/edit/api'
import type { MapLayerDef } from '@/shared/map/mapStyle'
import type { RowKey, Prefs } from './editSettings'

export type LayerRow = {
  key: RowKey
  title: string
  /** 名稱下一排的小字補充（使用者 2026-11-22：括號裡的備註換到下一排、小字灰色，例如形狀的「面、單線」） */
  note?: string
  /** 這一列控制的圖磚圖層 */
  tiles: LayerKey[]
  /** 可以編輯的圖層（有選取、吸附） */
  edit: Kind | null
  canSnap: boolean
  /** 還不能選取、吸附的原因（畫面上的說明） */
  pending?: string
  /** 這一列的［新增］畫哪一類（使用者 2026-10-20：取代右側編輯操作的新增按鈕）；區塊要從地標畫，沒有 */
  add?: Kind
}

/** 圖層群組：只有一列的直接顯示那一列；多列的有群組列、可收合（open＝沒有記錄時是否展開） */
export type LayerGroup = { key: string; title: string; rows: LayerRow[]; open: boolean; pending?: string }

export const LAYER_GROUPS: LayerGroup[] = [
  {
    key: 'landmark', title: t('layers.landmarkPoint'), open: true, rows: [
      // 0083 起走通用編輯（編輯的種類是 x:landmark_point:point、x:landmark_area:area；列的代碼照舊，個人設定不變）。區塊從地標的樹上加，這一列沒有［＋］
      { key: 'landmark', title: t('edit.layers.landmarkPoints'), tiles: ['landmark_point'], edit: LANDMARK, canSnap: true, add: LANDMARK },
      { key: 'landmark_area', title: t('edit.layers.extentsBlocks'), tiles: ['landmark_area'], edit: SITE, canSnap: true },
    ],
  },
  // 建物 0080 起走通用編輯（編輯的種類是 x:building:area；列的代碼照舊，個人設定不變）
  { key: 'building', title: t('layers.building'), open: true, rows: [{ key: 'building', title: t('layers.building'), tiles: ['building'], edit: BUILDING, canSnap: true, add: BUILDING }] },
  // 交通點（橋梁、隧道、交流道等路網設施的點；使用者 2026-10-19 決定歸交通）等第一批資料進來時加在這裡
  {
    // 0049（決策紀錄第 23 條）：形狀（面＋單線，名稱也在這一列）與中心線分開，中心線預設不顯示（editSettings.ts 的預設）。
    // 0085 起走通用編輯（開發期程第 9 項；編輯的種類是 x:transport:area、x:transport:line；列的代碼照舊，個人設定不變）
    key: 'transport', title: t('layers.transport'), open: false, rows: [
      { key: 'transport_area', title: t('edit.layers.shapes'), note: t('edit.layers.facesSingleLines'), tiles: ['transport_area', 'transport_single', 'transport_label'], edit: TRANSPORT_AREA, canSnap: true, add: TRANSPORT_AREA },
      { key: 'transport_line', title: t('layers.centerline'), tiles: ['transport_line'], edit: TRANSPORT_LINE, canSnap: true, add: TRANSPORT_LINE },
    ],
  },
  {
    // 水系 2026-10-19 開放編輯（0047）；吸附預設關閉。0077 起走通用編輯（編輯的種類是 x:water:area、x:water:line；列的代碼照舊，個人設定不變）
    key: 'water', title: t('layers.water'), open: false, rows: [
      // 單線是標為形狀的中心線：要選、要改單線的形狀，打開「中心線」（編輯的對象是中心線本身）
      { key: 'water_area', title: t('edit.layers.shapes'), note: t('edit.layers.facesSingleLines'), tiles: ['water_area', 'water_single', 'water_label'], edit: WATER_AREA, canSnap: true, add: WATER_AREA },
      { key: 'water_line', title: t('layers.centerline'), tiles: ['water_line'], edit: WATER_LINE, canSnap: true, add: WATER_LINE },
    ],
  },
  { key: 'helpers', title: t('edit.layers.helperPointsLines'), open: true, rows: [{ key: 'helpers', title: t('edit.layers.helperPointsLines'), tiles: [], edit: null, canSnap: true }] },
  { key: 'basemap', title: t('edit.layers.basemapNlsc'), open: true, rows: [{ key: 'basemap', title: t('edit.layers.basemapNlsc'), tiles: [], edit: null, canSnap: false }] },
]

export const LAYER_ROWS: LayerRow[] = LAYER_GROUPS.flatMap((g) => g.rows)

/**
 * 通用編輯的新圖層（全面整合 U2；使用者 2026-11-03：一個圖層一個群組，點、線、面各一列）：圖層的主要分類底下有分類允許那一種形狀，
 * 才列那一列。列的代碼是 x:圖層:點線面（同時是編輯圖層的種類）；圖磚的開關由 App.vue 依這幾列合起來決定（extraVisible）
 */
export function genericGroups(defs: MapLayerDef[], types: LayerTypeOption[] | undefined): LayerGroup[] {
  const out: LayerGroup[] = []
  for (const d of defs) {
    if (d.builtin) continue
    const dims = new Set<Dim>()
    for (const t of types ?? []) if (t.layer === d.code) for (const r of t.roles ?? []) if (ROLE_DIM[r]) dims.add(ROLE_DIM[r])
    const rows: LayerRow[] = (['area', 'line', 'point'] as Dim[]).filter((x) => dims.has(x)).map((dim) => {
      const kind = genericKind(d.code, dim)
      return { key: kind, title: DIM_NAME[dim], tiles: [], edit: kind, canSnap: true, add: kind }
    })
    if (rows.length) out.push({ key: `x:${d.code}`, title: d.name, rows, open: true })
  }
  return out
}

/**
 * 左側欄由上而下三個區塊（使用者 2026-10-20）：臨時圖層（輔助點線；之後加讀入的向量檔、參考影像）、
 * 主要圖層（圖臺向量圖磚：地標、建物、交通、水系；最下方是顯示歇業與已消失）、底圖（切換底圖）
 */
export const TEMP_GROUPS: LayerGroup[] = LAYER_GROUPS.filter((g) => g.key === 'helpers')
export const MAIN_GROUPS: LayerGroup[] = LAYER_GROUPS.filter((g) => g.key !== 'helpers' && g.key !== 'basemap')

export type LayerCol = 'show' | 'select' | 'snap'
/** 群組列的開關：底下能設的列全開＝on、部分開＝mixed、沒有能設的列＝不顯示（applicable false）；隱藏的列不能選取、吸附 */
export function groupState(p: Prefs, g: LayerGroup, col: LayerCol): { applicable: boolean; on: boolean; mixed: boolean; enabled: boolean } {
  const rows = g.rows.filter((r) => (col === 'show' ? true : col === 'select' ? !!r.edit : r.canSnap))
  if (!rows.length) return { applicable: false, on: false, mixed: false, enabled: false }
  const val = (r: LayerRow) => (col === 'show' ? p.layerShow[r.key] : col === 'select' ? canSelect(p, r.edit!) : snapState(p, r).on && p.layerShow[r.key])
  const enabled = col === 'show' || rows.some((r) => p.layerShow[r.key])
  const usable = col === 'show' ? rows : rows.filter((r) => p.layerShow[r.key])
  const n = usable.filter(val).length
  return { applicable: true, on: usable.length > 0 && n === usable.length, mixed: n > 0 && n < usable.length, enabled }
}

/** 按群組列的開關：底下能設的列一起開或關（選取、吸附只動顯示中的列） */
export function setGroup(p: Prefs, g: LayerGroup, col: LayerCol, on: boolean): void {
  for (const r of g.rows) {
    if (col === 'show') p.layerShow[r.key] = on
    else if (!p.layerShow[r.key]) continue
    else if (col === 'select' && r.edit) p.layerSelect[r.edit] = on
    else if (col === 'snap' && r.canSnap) toggleSnap(p, r, on)
  }
}

/** 主要圖層每一欄上方的全選（使用者 2026-10-20）：同群組列的規則，範圍是所有主要圖層 */
export function allState(p: Prefs, col: LayerCol, groups: LayerGroup[] = MAIN_GROUPS) {
  return groupState(p, { key: 'all', title: t('edit.layers.all3'), open: true, rows: groups.flatMap((g) => g.rows) }, col)
}
export function setAll(p: Prefs, col: LayerCol, on: boolean, groups: LayerGroup[] = MAIN_GROUPS): void {
  setGroup(p, { key: 'all', title: t('edit.layers.all3'), open: true, rows: groups.flatMap((g) => g.rows) }, col, on)
}

/** 一列的透明度 0～100（0＝不透明）；底圖沒設時用那種底圖的預設 */
export function transparencyOf(p: Prefs, key: RowKey, basemapDefault = 0): number {
  return p.layerTransparency[key] ?? (key === 'basemap' ? basemapDefault : 0)
}
/** 群組的透明度：底下都一樣時是那個值，不一樣時 null（畫面顯示「不同」） */
export function groupTransparency(p: Prefs, g: LayerGroup): number | null {
  const vals = [...new Set(g.rows.map((r) => transparencyOf(p, r.key)))]
  return vals.length === 1 ? vals[0] : null
}
export function setTransparency(p: Prefs, keys: RowKey[], value: number): void {
  const v = Math.min(100, Math.max(0, Math.round(value)))
  p.layerTransparency = { ...p.layerTransparency, ...Object.fromEntries(keys.map((k) => [k, v])) }
}
/** 圖磚圖層的不透明度（MapView 的 opacity，0～1） */
export function tileOpacity(p: Prefs): Record<LayerKey, number> {
  const out = {} as Record<LayerKey, number>
  for (const r of LAYER_ROWS) for (const t of r.tiles) out[t] = 1 - transparencyOf(p, r.key) / 100
  return out
}

/** 群組展開了嗎（記在這台瀏覽器；沒按過照預設） */
export function groupOpen(p: Prefs, g: LayerGroup): boolean {
  return p.layerOpen[g.key] ?? g.open
}

const ROW_OF: Record<string, RowKey> = {
  [LANDMARK]: 'landmark', [BUILDING]: 'building', [SITE]: 'landmark_area', [WATER_LINE]: 'water_line', [WATER_AREA]: 'water_area',
  [TRANSPORT_LINE]: 'transport_line', [TRANSPORT_AREA]: 'transport_area',
}
/** 編輯圖層 → 左側清單的列（顯示、透明度用那一列的；通用編輯的新圖層，列的代碼就是種類） */
/** 內建圖層裡走通用編輯的（建物、水系、交通、地標點與區塊）：不在新圖層的群組裡，疊放與點選順序照原本的 */
export const BUILTIN_GENERIC: GenericKind[] = [BUILDING, WATER_AREA, WATER_LINE, TRANSPORT_AREA, TRANSPORT_LINE, LANDMARK, SITE]

/**
 * 地圖上點選的順序（前面的先選到；重疊清單也照這個排）。
 * - 點最先、再來線（細，壓在面上時要點得到）：新圖層的點 → 地標點 → 新圖層的線 → 水系線 → 道路中心線。
 * - 面：建物 → 道路面 → 區塊 → 水系面 → 新圖層的面。區塊大、放後面：點區塊裡的建物先選到建物（0046）；水系面在內建的最下面（0047）；
 *   道路面排在建物之後（點路邊的建物先選到建物，0085）。
 * - 新圖層（界線…）的面排在全部內建的面之後（使用者 2026-11-10：「要先選到道路水系之後才是界線」）：
 *   原本排在建物與道路面之間，村里界的面很大，點道路面先選到村里。
 */
export function selectOrderOf(kinds: readonly GenericKind[]): Kind[] {
  const g = (dim: Dim) => kinds.filter((k) => !BUILTIN_GENERIC.includes(k) && parseGenericKind(k).dim === dim)
  return [...g('point'), LANDMARK, ...g('line'), WATER_LINE, TRANSPORT_LINE, BUILDING, TRANSPORT_AREA, SITE, WATER_AREA, ...g('area')]   // 改壞時把 g('area') 移回建物之後
}

export const rowKeyOf = (k: Kind): RowKey => ROW_OF[k] ?? k
const rowOf = rowKeyOf

/** 點地圖時選得到這一類嗎（要顯示中、選取開著） */
export function canSelect(p: Prefs, k: Kind): boolean {
  return p.layerShow[rowOf(k)] && p.layerSelect[k]
}

/** 實際吸附的編輯圖層（顯示中、吸附開著） */
export function snapKinds(p: Prefs): Kind[] {
  return p.snapTargets.filter((k) => p.layerShow[rowOf(k)])
}

/** 吸附輔助點線嗎（顯示中、吸附開著） */
export function snapHelpersOn(p: Prefs): boolean {
  return p.layerShow.helpers && p.snapHelpers
}

/** 圖磚圖層的顯示（MapView 的 visible） */
export function tileVisibility(p: Prefs): Record<LayerKey, boolean> {
  const out = {} as Record<LayerKey, boolean>
  for (const r of LAYER_ROWS) for (const t of r.tiles) out[t] = p.layerShow[r.key]
  return out
}

/** 一列的吸附開關現在的值與能不能按 */
export function snapState(p: Prefs, r: LayerRow): { on: boolean; enabled: boolean } {
  if (!r.canSnap) return { on: false, enabled: false }
  const on = r.key === 'helpers' ? p.snapHelpers : !!r.edit && p.snapTargets.includes(r.edit)
  return { on, enabled: p.layerShow[r.key] }
}

/** 切換一列的吸附 */
export function toggleSnap(p: Prefs, r: LayerRow, on: boolean): void {
  if (r.key === 'helpers') p.snapHelpers = on
  else if (r.edit) p.snapTargets = on ? [...new Set([...p.snapTargets, r.edit])] : p.snapTargets.filter((k) => k !== r.edit)
}

/** 右側欄的頁籤（使用者 2026-10-19：［屬性］［編輯操作］［輔助工具］改成頁籤） */
export type PanelTab = 'attrs' | 'ops' | 'helpers' | 'review'
export const PANEL_TABS: { key: PanelTab; title: string }[] = [
  { key: 'attrs', title: t('filter.attrs') },
  { key: 'ops', title: t('edit.editingOperations') },
  { key: 'helpers', title: t('edit.helperTools') },
  // 審查流程 R3（決策紀錄第 49 條第 7 節）：開關打開或有審查權限才出現
  { key: 'review', title: t('edit.review.tab') },
]

/**
 * 自動切換頁籤（使用者 2026-10-19 選「自動切換＋頁籤上方常駐儲存列」）：
 * 開始畫或修改形狀 → 編輯操作（操作提示、多塊與挖洞、吸附設定在那裡）；點選了另一筆（不是在畫、改形狀）→ 屬性。
 * 其他時候停在使用者點的頁籤。畫完新圖徵時兩件事同時發生（停止畫、選取新的那一筆）：切到屬性填資料
 */
export function autoTab(current: PanelTab, e: { editingStarted: boolean; selectionChanged: boolean; editing: boolean; selected: boolean }): PanelTab {
  if (e.editingStarted) return 'ops'
  if (e.selectionChanged && e.selected && !e.editing) return 'attrs'
  return current
}

/** 側邊欄開著嗎：使用者按過就照他的；沒按過時寬螢幕開、窄螢幕收起 */
export function sidebarOpen(saved: boolean | null, viewportWidth: number): boolean {
  return saved ?? viewportWidth >= 1024
}
