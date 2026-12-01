// 樣式設定（決策紀錄第 8 條：樣式存在資料庫 core.map_style，依 style_key 套用）。
// 圖磚只帶 style_key、label、sort_key 等屬性，樣式由前端套用：改樣式不必重產圖磚。
//
// 由後端 /api/map-style 提供（0030；決策紀錄第 19 條補充「後台第 3 階段」）：樣式只有資料庫一份，後台改了重新整理就生效。
// 回應帶 ETag、Cache-Control: no-cache：瀏覽器每次都問，內容沒變時後端回 304、不重傳。
// 原本的靜態檔 /config/map-style.json 與匯出腳本已拿掉（使用者決定只用 API，避免兩份不一致）。
import { dbName, t } from '@/shared/i18n'

/** 線型（0048；使用者 2026-10-23：實線、虛線、點線、一長一短）；沒設是實線 */
export type DashKind = 'solid' | 'dash' | 'dot' | 'dashdot'
/** 下層寬線（雙線畫法：第 23 條的中心線＝下層白實線＋上層細虛線）；width 是下層線的總寬，沒設時比上層寬 2 px */
export type Casing = { color: string; width?: number }
/** 水系中心線的流向箭頭（0048；第 23 條）：沿線重複的箭頭字元，往旁邊偏移；halo 是箭頭的外框 */
export type ArrowStyle = { color: string; halo?: string; size?: number; spacing?: number; offset?: number }

export type FillStyle = { fill: string; fillOpacity?: number; stroke?: string; strokeWidth?: number; dash?: DashKind; casing?: Casing }
/** 線（交通、水系的中心線；0032）：資料庫的 core.map_style_valid 要求有 stroke，fill 可省略 */
export type LineStyle = {
  stroke: string; strokeWidth?: number; fill?: string; fillOpacity?: number; dash?: DashKind; casing?: Casing; arrow?: ArrowStyle
}
export type TextStyle = { color: string; halo?: string; size?: number }
/**
 * 點：icon 是內建形狀（dot／star／building）或上傳的圖示 svg:<代碼>（0048）；color＝圖示色（前景）、
 * outline＝圖示外框色（背景，沒設是白色）、size＝圖示大小 px（沒設時內建形狀照原本的大小、上傳的圖示 20）
 */
export type SymbolStyle = { icon: 'dot' | 'star' | 'building' | string; color: string; outline?: string; size?: number; text?: TextStyle }

export type MapStyleEntry =
  | { kind: 'fill'; style: FillStyle }
  | { kind: 'line'; style: LineStyle }
  | { kind: 'symbol'; style: SymbolStyle }

/**
 * 圖層（0072；決策紀錄第 33 條）：使用中的、依套疊順序（order，大者在上）。builtin＝地標、建物、交通、水系的既有圖層；
 * 其他是後台新增的（界線、控制點、管線…），共用圖磚來源 tile_extra，mains＝指給它的主要分類
 */
export type MapLayerDef = { code: string; name: string; order: number; defaultOn: boolean; builtin: boolean; mains: string[] }

/** icons：上傳的點圖示（0048；代碼 → 清理過的單色 SVG，顏色寫成 currentColor）；layers：圖層清單（0072，沒給時照內建的順序） */
/** 地圖的起始位置（0129；系統參數 view.home_*）：網址沒帶畫面（#map=…）時用 */
export type MapHome = { center: [number, number]; zoom: number }
/** 後端沒給起始位置（舊版後端、讀取失敗）時用：臺灣全島（同 0129 的預設） */
export const DEFAULT_HOME: MapHome = { center: [120.97, 23.7], zoom: 8 }
export type MapStyleConfig = { styles: Record<string, MapStyleEntry>; icons?: Record<string, string>; layers?: MapLayerDef[]; home?: MapHome }

/** /api/map-style 的 home（{ lon, lat, zoom }）轉成前端用的形狀；不完整或超出範圍就當作沒有 */
export function parseHome(h: unknown): MapHome | undefined {
  if (!h || typeof h !== 'object') return undefined
  const o = h as Record<string, unknown>
  const lon = o.lon, lat = o.lat, zoom = o.zoom
  if (typeof lon !== 'number' || typeof lat !== 'number' || typeof zoom !== 'number') return undefined
  if (!(Math.abs(lon) <= 180 && Math.abs(lat) <= 85 && zoom >= 0 && zoom <= 24)) return undefined
  return { center: [lon, lat], zoom }
}

export const MAP_STYLE_URL = '/api/map-style'

export async function loadMapStyle(url = MAP_STYLE_URL): Promise<MapStyleConfig> {
  const res = await fetch(url)
  if (!res.ok) throw new Error(t('style.loadFailed', { url, status: res.status }))
  const json = (await res.json()) as MapStyleConfig
  if (!json.styles || typeof json.styles !== 'object') throw new Error(t('style.badFormat', { url }))
  return {
    styles: json.styles,
    icons: json.icons && typeof json.icons === 'object' ? json.icons : {},
    // 英文介面：圖層名稱換成英文（0109；後台「圖層」分頁填）
    layers: Array.isArray(json.layers) ? json.layers.map((l) => ({ ...l, name: dbName('layers', l.code, l.name) })) : undefined,
    home: parseHome((json as { home?: unknown }).home),
  }
}
