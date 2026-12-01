// 地圖樣式（決策紀錄第 8 條、第 19 條補充「後台第 3 階段」）：前端從 /api/map-style 讀，訪客也要。
// 樣式只有資料庫一份（core.map_style，0030 起不再匯出靜態檔）；回應帶版本標記（內容的 md5），沒變時回 304。
// 0072 起一併回傳圖層清單與套疊順序（core.map_layer；決策紀錄第 33 條）：三個頁面開頁時本來就讀這支，不另開一支
import pg from 'pg'

/** 圖層（0072）：使用中的、依套疊順序由下而上；mains＝指給這個新圖層的主要分類（內建的是空的） */
export type MapLayer = { code: string; name: string; order: number; defaultOn: boolean; builtin: boolean; mains: string[] }

/** 地圖的起始位置（0129）：系統參數 view.home_*，網址沒帶畫面時用 */
export type MapHome = { lon: number; lat: number; zoom: number }

/** icons：上傳的點圖示（0048；代碼 → 清理過的單色 SVG） */
export type MapStyleDoc = {
  styles: Record<string, { kind: string; style: Record<string, unknown> }>
  icons: Record<string, string>
  layers: MapLayer[]
  home: MapHome | null
  etag: string
}

export interface StyleRepo {
  get(): Promise<MapStyleDoc>
}

export class PgStyleRepo implements StyleRepo {
  constructor(private readonly pool: pg.Pool) {}

  async get(): Promise<MapStyleDoc> {
    // 版本標記涵蓋圖層與起始位置：後台改了圖層、順序或起始位置，瀏覽器重新下載
    const { rows } = await this.pool.query(
      `SELECT s.styles, s.icons, l.layers, h.home, md5(s.etag || l.layers::text || h.home::text) AS etag
       FROM api.map_style() s CROSS JOIN api.map_layers() l (layers) CROSS JOIN api.map_home() h (home)`)
    return { styles: rows[0].styles, icons: rows[0].icons ?? {}, layers: rows[0].layers ?? [], home: toHome(rows[0].home), etag: rows[0].etag }
  }
}

/** 系統參數是 numeric，pg 回字串；任一個不是數字就當作沒有（前端用內建的預設） */
export function toHome(h: unknown): MapHome | null {
  if (!h || typeof h !== 'object') return null
  const o = h as Record<string, unknown>
  // Number('') 與 Number(null) 都是 0：空的要先擋掉，否則會變成經緯度 0
  const num = (v: unknown) => (v == null || (typeof v === 'string' && v.trim() === '') ? NaN : Number(v))
  const lon = num(o.lon), lat = num(o.lat), zoom = num(o.zoom)
  if (!Number.isFinite(lon) || !Number.isFinite(lat) || !Number.isFinite(zoom)) return null
  return { lon, lat, zoom }
}
