// 地圖搜尋（決策紀錄第 16 條）：訪客可用，只回傳地圖上看得到的圖徵（資料庫函式 api.search_features，migration 0016；
// 0041 起含交通、水系；公路路線 0060 停用，不再回傳）。
// 比對、正規化、排序都在資料庫；這裡只檢查輸入、限制筆數，並把資料列轉成 API 的形狀。
import type pg from 'pg'
import { scopedQuery, type SensScope } from '../sensScope.js'

/** group：沒有幾何的圖徵（0070；成員在地圖上看得到才回，沒有圖層）；extra：後台新增的圖層（0072，界線、控制點、管線…） */
export type SearchKind = 'landmark' | 'building' | 'transport' | 'water' | 'group' | 'extra'
/** 點選與查詢用的圖層（前端的 LayerKey）；extra_feature：後台新增的圖層共用的 GeoServer 圖層（0072） */
export type SearchLayer = 'landmark_point' | 'building' | 'transport_line' | 'transport_area' | 'water_line' | 'water_area' | 'extra_feature'
/** id：以「#編號」找到（0065） */
export type SearchMatch = 'name' | 'short' | 'alias' | 'historical' | 'brand' | 'en' | 'class' | 'id'

export type SearchHit = {
  kind: SearchKind
  id: number
  name: string | null
  /** 不是主名稱比對到時：比對到的其他名稱或分類名稱 */
  matchedName: string | null
  match: SearchMatch
  typeCode: string
  typeName: string | null
  townName: string | null
  villageName: string | null
  lon: number
  lat: number
  minZoom: number | null
  labelMinZoom: number | null
  /** 0070：沒有幾何的圖徵（kind＝group）沒有圖層，是 null */
  layer: SearchLayer | null
  /** GeoServer 查詢用的 feature id（0060 起都等於 id；路線停用前路線是最近的路段） */
  queryId: number
  /** 主鍵 (id, geom_id) 的圖層才有（交通、水系） */
  geomId: number | null
  /** 線、面的外接範圍 [西, 南, 東, 北]（經緯度）；點為 null（0041：點選後縮放到整條） */
  bbox: [number, number, number, number] | null
}

export type SearchQuery = { q: string; near: { lon: number; lat: number } | null; limit: number }

/**
 * 選到的圖徵的形狀外框（0066，api.feature_outline）：part＝self 是它自己、child 是它的 Group 子圖徵；geom 是經緯度 GeoJSON。
 * 地圖上畫的點（0067，取自 pub.landmark_point）帶 styleKey、featured
 */
export type Outline = {
  id: number
  shapes: { part: 'self' | 'child'; id: number; role: string; geom: { type: string; coordinates: unknown }; styleKey?: string; featured?: boolean }[]
}

/** 一筆圖徵的成員（0070；瀏覽頁查詢沒有幾何的圖徵時列出）。towns：成員經過的鄉鎮市區（村里代碼留空，使用者 2026-11-01 選） */
export type Members = {
  id: number; name: string | null; typeCode: string; typeName: string | null; noGeom: boolean
  members: { id: number; name: string | null; typeName: string | null }[]
  towns: string[]
}

/**
 * 連結同一個形狀的其他圖徵（0088，api.feature_sharers；路口面 → 連結它的道路）：地圖上看得到的才列，
 * layer、geomId 是查詢用的圖層與形狀（同搜尋結果：中心線優先）
 */
export type Sharer = { id: number; name: string | null; typeCode: string; typeName: string | null; layer: string; geomId: number }

// scope：all＝有進階檢視（view_r）的請求，看得到機敏圖徵（0118；sensScope.ts）；沒給＝只有公開的
export interface SearchRepo {
  search(query: SearchQuery, scope?: SensScope): Promise<SearchHit[]>
  /** 地圖上看不到、不存在時回 null；沒給時 API 回 503 */
  outline?(id: number, scope?: SensScope): Promise<Outline | null>
  /** 成員（Group 子圖徵，地圖上看得到的）與經過的鄉鎮市區（0070，api.feature_members）；地圖上看不到、不存在時回 null */
  members?(id: number, scope?: SensScope): Promise<Members | null>
  /** 連結同一個形狀的其他圖徵（0088）；沒有時回 [] */
  sharers?(id: number, scope?: SensScope): Promise<Sharer[]>
}

export const MAX_QUERY_CHARS = 50
export const MAX_LIMIT = 20
export const DEFAULT_LIMIT = 10

/** 檢查查詢參數；不合法回錯誤訊息 */
export function parseSearchQuery(raw: { q?: unknown; near?: unknown; limit?: unknown }): SearchQuery | { error: string } {
  if (typeof raw.q !== 'string') return { error: '請輸入搜尋文字' }
  const q = raw.q.trim()
  const chars = [...q].length // 以字元數計（中文、表情符號都算一個字）
  if (chars === 0) return { error: '請輸入搜尋文字' }
  if (chars > MAX_QUERY_CHARS) return { error: `搜尋文字最多 ${MAX_QUERY_CHARS} 個字` }

  let near: SearchQuery['near'] = null
  if (raw.near !== undefined && raw.near !== '') {
    const parts = typeof raw.near === 'string' ? raw.near.split(',') : []
    const [lon, lat] = parts.map((s) => (s.trim() === '' ? NaN : Number(s)))
    if (parts.length !== 2 || !Number.isFinite(lon) || !Number.isFinite(lat)) return { error: 'near 的格式是「經度,緯度」' }
    near = { lon, lat }
  }

  let limit = DEFAULT_LIMIT
  if (raw.limit !== undefined && raw.limit !== '') {
    const n = typeof raw.limit === 'string' && /^\d+$/.test(raw.limit) ? Number(raw.limit) : NaN
    if (!Number.isInteger(n) || n < 1 || n > MAX_LIMIT) return { error: `limit 要是 1～${MAX_LIMIT} 的整數` }
    limit = n
  }
  return { q, near, limit }
}

export type Row = {
  kind: SearchKind
  id: string // bigint
  name: string | null
  matched_name: string | null
  match: SearchMatch
  type_code: string
  type_name: string | null
  town_name: string | null
  village_name: string | null
  lon: number
  lat: number
  min_zoom: number | null
  label_min_zoom: number | null
  layer: SearchLayer
  query_id: string // bigint
  geom_id: string | null
  min_lon: number | null
  min_lat: number | null
  max_lon: number | null
  max_lat: number | null
}

/** 資料列 → API 的形狀（外接範圍四個值都有才給） */
export function toHit(r: Row): SearchHit {
  const b = [r.min_lon, r.min_lat, r.max_lon, r.max_lat]
  return {
    kind: r.kind,
    id: Number(r.id),
    name: r.name,
    matchedName: r.matched_name,
    match: r.match,
    typeCode: r.type_code,
    typeName: r.type_name,
    townName: r.town_name,
    villageName: r.village_name,
    lon: r.lon,
    lat: r.lat,
    minZoom: r.min_zoom,
    labelMinZoom: r.label_min_zoom,
    layer: r.layer,
    queryId: Number(r.query_id),
    geomId: r.geom_id == null ? null : Number(r.geom_id),
    bbox: b.every((v) => typeof v === 'number' && Number.isFinite(v)) ? (b as [number, number, number, number]) : null,
  }
}

export class PgSearchRepo implements SearchRepo {
  constructor(private readonly pool: pg.Pool) {}

  async search({ q, near, limit }: SearchQuery, scope?: SensScope): Promise<SearchHit[]> {
    const { rows } = await scopedQuery<Row>(
      this.pool,
      scope,
      `SELECT kind, id, name, matched_name, match, type_code, type_name, town_name, village_name, lon, lat, min_zoom, label_min_zoom,
              layer, query_id, geom_id, min_lon, min_lat, max_lon, max_lat
       FROM api.search_features($1, $2, $3, $4)`,
      [q, near?.lon ?? null, near?.lat ?? null, limit],
    )
    return rows.map(toHit)
  }

  async outline(id: number, scope?: SensScope): Promise<Outline | null> {
    const { rows } = await scopedQuery(this.pool, scope, 'SELECT api.feature_outline($1) AS o', [id])
    return (rows[0]?.o as Outline | null) ?? null
  }

  async members(id: number, scope?: SensScope): Promise<Members | null> {
    const { rows } = await scopedQuery(this.pool, scope, 'SELECT api.feature_members($1) AS m', [id])
    return (rows[0]?.m as Members | null) ?? null
  }

  async sharers(id: number, scope?: SensScope): Promise<Sharer[]> {
    const { rows } = await scopedQuery(this.pool, scope, 'SELECT api.feature_sharers($1) AS s', [id])
    return ((rows[0]?.s as Sharer[] | null) ?? []).map((s) => ({ ...s, id: Number(s.id), geomId: Number(s.geomId) }))
  }
}
