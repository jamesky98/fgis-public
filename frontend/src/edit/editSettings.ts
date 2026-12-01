// 編輯的容許誤差與吸附設定（決策紀錄第 17 條補充「容許誤差與吸附」）。
// 使用者決定：系統預設存資料庫（0019 core.app_setting，管理者改），編輯頁經 /api/edit/options 讀；
// 標為 personal 的（吸附距離）編輯者可以在上下限內自己調。吸附對象圖層、吸到邊上加頂點也是個人的操作偏好。
// 個人設定存在這台瀏覽器（localStorage）；讀不到（私密視窗、被封鎖）就用系統預設，不影響編輯。
import { t } from '@/shared/i18n'
import { BUILDING, isGenericKind, LANDMARK, parseGenericKind, SITE, TRANSPORT_AREA, TRANSPORT_LINE, WATER_AREA, WATER_LINE, type EditSetting, type GenericKind, type Kind } from '@/shared/edit/api'
import { BASEMAPS, type BasemapKey } from '@/shared/map/basemap'
import { clampSplit, SPLIT_DEFAULT } from './paneSplit'

/** 頁面用到的系統參數；後端沒給齊就不能開始編輯（不在前端另放一份預設數字） */
export const SETTING_KEYS = ['edit.snap_px', 'edit.shared_vertex_m', 'edit.geom_moved_m', 'edit.suggest_building_m', 'edit.merge_vertex_m', 'edit.georef_outlier_m'] as const
export type SettingKey = (typeof SETTING_KEYS)[number]
export type SystemSettings = Record<SettingKey, EditSetting>

export function checkSettings(s: Record<string, EditSetting> | undefined): SystemSettings {
  const missing = SETTING_KEYS.filter((k) => !s || typeof s[k]?.value !== 'number')
  if (missing.length) throw new Error(t('edit.editingSystemSettingsMissingDatabase', { missing: missing.join(t('common.listSep')) }))
  return s as SystemSettings
}

/** 可以吸附的編輯圖層（區塊 0046；水系線、水系面 0047；交通 0085）：水系 0077、建物 0080、地標點與區塊 0083、交通 0085 起是通用編輯的種類 */
export const SNAP_KINDS: Kind[] = [BUILDING, LANDMARK, SITE, WATER_LINE, WATER_AREA, TRANSPORT_LINE, TRANSPORT_AREA]
/** 舊版存的種類 → 通用編輯的種類（個人設定的選取、吸附照舊）：水系 0077、建物 0080、地標點與區塊（landmark、site）0083 以前 */
const LEGACY_KIND: Record<string, Kind> = { water_line: WATER_LINE, water_area: WATER_AREA, building: BUILDING, landmark: LANDMARK, site: SITE }
const legacyKind = (x: unknown): unknown => (typeof x === 'string' && LEGACY_KIND[x]) || x

/** 左側圖層清單的每一列（layerPanel.ts 的 LAYER_ROWS） */
// 2026-10-19 起交通、水系分成線、面兩個子圖層（使用者要求；layerPanel.ts 的 LAYER_GROUPS）
export type LayerRowKey = 'landmark' | 'landmark_area' | 'building' | 'transport_line' | 'transport_area' | 'water_line' | 'water_area' | 'helpers' | 'basemap'
export const LAYER_ROW_KEYS: LayerRowKey[] = ['landmark', 'landmark_area', 'building', 'transport_line', 'transport_area', 'water_line', 'water_area', 'helpers', 'basemap']
/** 圖層清單的一列：固定的幾列，加上通用編輯的新圖層每個點、線、面各一列（全面整合 U2；列的代碼就是 x:圖層:點線面） */
export type RowKey = LayerRowKey | GenericKind
/** 2026-10-19 以前一列控制線與面：讀舊設定時兩個子圖層都照它 */
const LEGACY_ROWS: Record<string, LayerRowKey[]> = { transport: ['transport_line', 'transport_area'], water: ['water_line', 'water_area'] }

export type Prefs = {
  /** 吸附距離（像素）；null＝用系統預設 */
  snapPx: number | null
  /**
   * 吸附哪些圖層：每層一個開關，不分在編輯哪一類（使用者 2026-10-18，同 QGIS）。
   * 2026-10-18 以前是「編輯哪一類時吸附哪些」（{ building: [...], landmark: [...] }），讀舊設定時合併兩邊
   */
  snapTargets: Kind[]
  /**
   * 存設定時已經有的吸附圖層：之後新開放的圖層（例如 2026-10-18 的區塊）不在裡面，讀舊設定時那一層套預設，
   * 不會因為舊清單沒有它就當成「關掉」（使用者決定區塊預設吸附）
   */
  snapKnown: Kind[]
  /** 左側圖層清單：哪些圖層顯示（隱藏的不能選取、不吸附） */
  layerShow: Record<RowKey, boolean>
  /** 點地圖時選得到哪些圖層 */
  layerSelect: Record<Kind, boolean>
  /** 圖層清單上哪些群組展開（地標、交通、水系；layerPanel.ts 的 LAYER_GROUPS）；沒有記錄的照預設 */
  layerOpen: Record<string, boolean>
  /**
   * 各圖層的透明度 0～100（使用者 2026-10-20；0＝不透明、100＝看不見，同 ArcGIS 的 Transparency）；沒有記錄的是 0。
   * 底圖（basemap）沒有記錄時用那種底圖的預設不透明度（basemap.ts）
   */
  layerTransparency: Partial<Record<RowKey, number>>
  /** 底圖（使用者 2026-10-20：灰階、彩色、正射影像、OSM 切換） */
  basemapKey: BasemapKey
  /** 左、右側邊欄開著嗎；null＝依螢幕寬度（窄螢幕預設收起） */
  leftOpen: boolean | null
  rightOpen: boolean | null
  /** 吸到相鄰圖徵的邊上（不是端點）時，在那條邊加頂點 */
  insertOnEdge: boolean
  /** 吸附輔助點、輔助線與它們的交點（輔助工具，只在這次編輯） */
  snapHelpers: boolean
  /** 畫新建物時沿著相鄰建物的邊描繪（OpenLayers Draw 的 trace：點在邊上開始、沿邊移動、再點一下結束） */
  traceEdges: boolean
  /** 畫線時吸附到「從上一點到附近某條邊的垂足」（perpSnap.ts） */
  snapPerpendicular: boolean
  /** 對位模式：來源影像佔「來源影像＋主地圖」寬度的比例（使用者 2026-11-22，拖曳分隔條；paneSplit.ts） */
  georefSplit: number
}

/**
 * 預設：建物、區塊吸附（區塊：使用者 2026-10-18 選預設打開）；地標點不吸附（店家在建物裡面，吸到角上反而落在邊界、判斷不出在哪一棟）
 */
export function defaultPrefs(): Prefs {
  return {
    snapPx: null, snapTargets: [BUILDING, SITE], snapKnown: [...SNAP_KINDS], insertOnEdge: true, snapHelpers: true, traceEdges: true,
    snapPerpendicular: true,
    // 中心線預設不顯示（0049，決策紀錄第 23 條：瀏覽頁、編輯頁都是）
    layerShow: Object.fromEntries(LAYER_ROW_KEYS.map((k) => [k, k !== 'transport_line' && k !== 'water_line'])) as Record<LayerRowKey, boolean>,
    // 水系線、水系面的吸附預設關閉（使用者 2026-10-19：水系很少和建物、區塊共邊）；交通 0085 同水系，預設不吸附、選得到
    layerSelect: { [BUILDING]: true, [LANDMARK]: true, [SITE]: true, [WATER_LINE]: true, [WATER_AREA]: true, [TRANSPORT_LINE]: true, [TRANSPORT_AREA]: true }, layerOpen: {}, leftOpen: null, rightOpen: null,
    layerTransparency: {}, basemapKey: 'emap_gray', georefSplit: SPLIT_DEFAULT,
  }
}

/** 2026-10-18 以前存的設定沒有 snapKnown：那時只有建物、地標 */
const LEGACY_KNOWN: Kind[] = [BUILDING, LANDMARK]

const KEY = 'fgis.edit.prefs'

export function loadPrefs(storage: Pick<Storage, 'getItem'> | undefined = safeStorage()): Prefs {
  const p = defaultPrefs()
  try {
    const raw = storage?.getItem(KEY)
    if (!raw) return p
    const v = JSON.parse(raw) as Partial<Prefs>
    if (typeof v.snapPx === 'number' && Number.isFinite(v.snapPx)) p.snapPx = v.snapPx
    if (typeof v.insertOnEdge === 'boolean') p.insertOnEdge = v.insertOnEdge
    if (typeof v.snapHelpers === 'boolean') p.snapHelpers = v.snapHelpers
    if (typeof v.traceEdges === 'boolean') p.traceEdges = v.traceEdges
    if (typeof v.snapPerpendicular === 'boolean') p.snapPerpendicular = v.snapPerpendicular
    // 吸附：新的是清單；舊的（依編輯中的類別分開）合併兩邊（勾過的都算）。存的時候還沒有的圖層套預設
    const known = (Array.isArray(v.snapKnown) ? (v.snapKnown as unknown[]) : LEGACY_KNOWN).map(legacyKind)
    const st = v.snapTargets as unknown
    const saved = (Array.isArray(st) ? st : st && typeof st === 'object'
      ? Object.values(st as Record<string, unknown>).flatMap((t) => (Array.isArray(t) ? t : []))
      : null)?.map(legacyKind) ?? null
    if (saved) p.snapTargets = SNAP_KINDS.filter((x) => (known.includes(x) ? saved.includes(x) : p.snapTargets.includes(x)))
    // 通用編輯的列（全面整合 U2）：存過的照存的；沒存過的由 applyGenericDefaults 套預設
    const gk = (x: unknown): x is GenericKind => typeof x === 'string' && isGenericKind(x) && !SNAP_KINDS.includes(x)
    p.snapKnown.push(...known.filter(gk))
    if (saved) p.snapTargets.push(...saved.filter(gk))
    for (const [old, rows] of Object.entries(LEGACY_ROWS)) {
      const x = (v.layerShow as Record<string, unknown> | undefined)?.[old]
      if (typeof x === 'boolean') for (const k of rows) p.layerShow[k] = x
    }
    for (const k of LAYER_ROW_KEYS) if (typeof v.layerShow?.[k] === 'boolean') p.layerShow[k] = v.layerShow[k]
    if (v.layerOpen && typeof v.layerOpen === 'object') {
      for (const [k, x] of Object.entries(v.layerOpen)) if (typeof x === 'boolean') p.layerOpen[k] = x
    }
    const sel = Object.fromEntries(Object.entries(v.layerSelect ?? {}).map(([k, x]) => [legacyKind(k) as string, x]))
    for (const k of SNAP_KINDS) if (typeof sel[k] === 'boolean') p.layerSelect[k] = sel[k] as boolean
    for (const [k, x] of Object.entries(v.layerShow ?? {})) if (gk(k) && typeof x === 'boolean') p.layerShow[k] = x
    for (const [k, x] of Object.entries(v.layerSelect ?? {})) if (gk(k) && typeof x === 'boolean') p.layerSelect[k] = x
    if (v.layerTransparency && typeof v.layerTransparency === 'object') {
      const keys: RowKey[] = [...LAYER_ROW_KEYS, ...Object.keys(v.layerTransparency).filter(gk)]
      for (const k of keys) {
        const t = (v.layerTransparency as Record<string, unknown>)[k]
        if (typeof t === 'number' && Number.isFinite(t)) p.layerTransparency[k] = Math.min(100, Math.max(0, Math.round(t)))
      }
    }
    if (BASEMAPS.some((b) => b.key === v.basemapKey)) p.basemapKey = v.basemapKey as BasemapKey
    if (typeof v.leftOpen === 'boolean') p.leftOpen = v.leftOpen
    if (typeof v.rightOpen === 'boolean') p.rightOpen = v.rightOpen
    if (v.georefSplit !== undefined) p.georefSplit = clampSplit(v.georefSplit)
  } catch {
    // 壞掉的設定就用預設
  }
  return p
}

export function savePrefs(p: Prefs, storage: Pick<Storage, 'setItem'> | undefined = safeStorage()): void {
  try {
    storage?.setItem(KEY, JSON.stringify({ ...p, snapKnown: [...SNAP_KINDS, ...p.snapKnown.filter((k) => isGenericKind(k) && !SNAP_KINDS.includes(k))] }))
  } catch {
    // 存不了（私密視窗等）就只在這次有效
  }
}

function safeStorage(): Storage | undefined {
  try {
    return globalThis.localStorage
  } catch {
    return undefined
  }
}

/** 個人可調的參數：沒設就用系統值；超出系統上下限就夾回範圍內 */
export function effective(s: EditSetting, personal: number | null): number {
  if (!s.personal || personal === null || !Number.isFinite(personal)) return s.value
  return Math.min(s.max, Math.max(s.min, personal))
}

/**
 * 通用編輯的列（全面整合 U2）還沒有設定時的預設：顯示照圖層的預設開關、選得到；吸附線與面（同一個新圖層內共端點連動要吸附開著，
 * 使用者 2026-11-03），點不吸附（同地標點）。吸附記在 snapKnown，之後編輯者關掉的照關掉
 */
export function applyGenericDefaults(p: Prefs, rows: { kind: GenericKind; defaultShow: boolean }[]): void {
  for (const r of rows) {
    if (typeof p.layerShow[r.kind] !== 'boolean') p.layerShow[r.kind] = r.defaultShow
    if (typeof p.layerSelect[r.kind] !== 'boolean') p.layerSelect[r.kind] = true
    if (!p.snapKnown.includes(r.kind)) {
      p.snapKnown.push(r.kind)
      if (parseGenericKind(r.kind).dim !== 'point' && !p.snapTargets.includes(r.kind)) p.snapTargets.push(r.kind)
    }
  }
}
