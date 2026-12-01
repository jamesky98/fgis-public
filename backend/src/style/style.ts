// 地圖樣式（決策紀錄第 8 條、第 19 條補充「後台第 3 階段」）：前端從 /api/map-style 讀，訪客也要。
// 樣式只有資料庫一份（core.map_style，0030 起不再匯出靜態檔）；回應帶版本標記（內容的 md5），沒變時回 304。
// 0072 起一併回傳圖層清單與套疊順序（core.map_layer；決策紀錄第 33 條）：三個頁面開頁時本來就讀這支，不另開一支
import pg from 'pg'

/** 圖層（0072）：使用中的、依套疊順序由下而上；mains＝指給這個新圖層的主要分類（內建的是空的） */
export type MapLayer = { code: string; name: string; order: number; defaultOn: boolean; builtin: boolean; mains: string[] }

/** icons：上傳的點圖示（0048；代碼 → 清理過的單色 SVG） */
export type MapStyleDoc = {
  styles: Record<string, { kind: string; style: Record<string, unknown> }>
  icons: Record<string, string>
  layers: MapLayer[]
  etag: string
}

export interface StyleRepo {
  get(): Promise<MapStyleDoc>
}

export class PgStyleRepo implements StyleRepo {
  constructor(private readonly pool: pg.Pool) {}

  async get(): Promise<MapStyleDoc> {
    // 版本標記涵蓋圖層：後台改了圖層或順序，瀏覽器重新下載
    const { rows } = await this.pool.query(
      `SELECT s.styles, s.icons, l.layers, md5(s.etag || l.layers::text) AS etag FROM api.map_style() s CROSS JOIN api.map_layers() l (layers)`)
    return { styles: rows[0].styles, icons: rows[0].icons ?? {}, layers: rows[0].layers ?? [], etag: rows[0].etag }
  }
}
