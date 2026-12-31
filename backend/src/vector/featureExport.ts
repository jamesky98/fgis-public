// 系統圖徵匯出成檔案（開發期程第 12 項；決策紀錄第 43 條「系統圖徵匯出」，使用者 2026-11-25 決定）。
// 範圍（篩選結果、目前畫面）、條件、權限都在資料庫（0112 api.export_count、api.export_features；條件沿用篩選工具的 api.filter_where）。
// 這裡只檢查輸入、把資料庫的列組成輸出的圖層與欄位，再交給向量檔輸出同一支轉檔（vectorExport.ts 的 parseExportRequest、exportVector）。
// 一筆圖徵有好幾個形狀時照地圖圖層分開：每個「圖層:點線面」一層，同一個編號出現在好幾層。
import type pg from 'pg'
import { isFileSrid, okLat, okLon } from '../crs.js'
import { parseFilterQuery, type FilterQuery } from '../filter/filter.js'
import { MAX_EXPORT_FEATURES, parseExportRequest, type ExportRequest, type FieldType } from './vectorExport.js'

export type ExportScope = 'filter' | 'view'
/** 資料庫的條件：{scope, cond, bbox, layers}（格式見 0112） */
export type FeatureExportQuery = {
  scope: ExportScope
  cond: Omit<FilterQuery, 'view' | 'page'>
  bbox: [number, number, number, number] | null
  layers: string[] | null
}
export type AttrField = { id: number; name: string; dataType: string; ownerName?: string }
export type ExportCount = { layers: { key: string; count: number }[]; total: number; features: number; fields: AttrField[] }
export type ExportRow = {
  feature_id: number | string; layer: string; dim: string; role: string; geojson: string
  name: string | null; short_name: string | null; name_en: string | null; type_code: string; type_path: string | null; status: string
  exist_from: string | null; exist_to: string | null; town: string | null; village: string | null; attrs: Record<string, unknown> | null
}

// actor：匯出的人。0122 起權限與範圍由資料庫 api.export_begin 決定：要 feat_export；有 edit_r 才含機敏圖徵與受限欄位
// （只有 view_r 照公開範圍；使用者 2026-11-28 決定，決策紀錄第 44 條第 17 節）
export interface FeatureExportRepo {
  count(q: FeatureExportQuery, actor: string): Promise<ExportCount>
  /** 最多 limit 列（多要一列，知道有沒有超過上限）；geojson 的坐標是 from（見 exportFrom） */
  rows(q: FeatureExportQuery, limit: number, actor: string, from: ExportRequest['from']): Promise<ExportRow[]>
}

/** 資料庫存經緯度（0131）。輸出經緯度、UTM 直接用（UTM 由 GDAL 從經緯度轉，哪裡都準；不經過 3826，離 121°E 約 90 度的地方算不回來）；輸出 TM2、TWD67 由資料庫先轉 3826（GDAL 不能由 4326 直接轉 TWD67，見 vectorExport.ts） */
export const exportFrom = (srs: ExportRequest['srs']): ExportRequest['from'] => (srs === 3826 || srs === 3828 ? 3826 : 4326)

export class FeatureExportError extends Error {
  constructor(message: string, readonly status: 400 | 403 | 422) {
    super(message)
  }
}

/** 基本欄位（順序就是輸出的順序）：輸出的名稱由編輯頁依介面語言給（fieldNames），沒給的用鍵 */
export const BASE_FIELDS: { key: string; type: FieldType }[] = [
  { key: 'id', type: 'int' },
  { key: 'name', type: 'text' },
  { key: 'short', type: 'text' },
  { key: 'name_en', type: 'text' },
  { key: 'type_code', type: 'text' },
  { key: 'type', type: 'text' },
  { key: 'status', type: 'text' },
  { key: 'from', type: 'text' },
  { key: 'to', type: 'text' },
  { key: 'town', type: 'text' },
  { key: 'village', type: 'text' },
  { key: 'role', type: 'text' },
]
const ATTR_TYPE: Record<string, FieldType> = { text: 'text', code: 'text', integer: 'int', number: 'real', date: 'date', bool: 'bool' }
const LAYER_KEY = /^[a-z][a-z0-9_]{1,29}:(point|line|area)$/

export type FeatureExportBody = {
  mode: 'count' | 'export'
  query: FeatureExportQuery
  /** 匯出才有：格式、坐標系統、編碼、檔名、各圖層的輸出名稱、欄位的輸出名稱、要輸出的分類屬性欄位 */
  out?: {
    format: ExportRequest['format']; srs: ExportRequest['srs']; encoding: ExportRequest['encoding']; name: string
    layerNames: Record<string, string>; fieldNames: Record<string, string>; attrFields: AttrField[]
  }
}

/** 檢查輸入：條件照篩選工具（編輯者）；範圍、圖層、輸出選項 */
export function parseFeatureExport(b: Record<string, unknown>): FeatureExportBody | { error: string } {
  if (b.mode !== 'count' && b.mode !== 'export') return { error: '要給 count 或 export' }
  if (b.scope !== 'filter' && b.scope !== 'view') return { error: '匯出的範圍只能是篩選結果或目前畫面' }
  const c = parseFilterQuery({ ...((b.cond ?? {}) as Record<string, unknown>), view: undefined, page: undefined }, 'editor')
  if ('error' in c) return { error: c.error }
  let bbox: FeatureExportQuery['bbox'] = null
  if (b.scope === 'view') {
    const bb = b.bbox
    if (!Array.isArray(bb) || bb.length !== 4 || !okLon(bb[0]) || !okLat(bb[1]) || !okLon(bb[2]) || !okLat(bb[3]) || bb[0] >= bb[2] || bb[1] >= bb[3]) {
      return { error: '地圖範圍格式不正確' }
    }
    bbox = bb as [number, number, number, number]
  }
  let layers: string[] | null = null
  if (b.layers !== undefined && b.layers !== null) {
    if (!Array.isArray(b.layers) || b.layers.length > 60 || !b.layers.every((x) => typeof x === 'string' && LAYER_KEY.test(x))) return { error: '圖層格式不正確' }
    layers = [...new Set(b.layers as string[])]
  }
  const { view: _v, page: _p, ...cond } = c
  const query: FeatureExportQuery = { scope: b.scope, cond, bbox, layers }
  if (b.mode === 'count') return { mode: 'count', query }

  const strMap = (v: unknown, keyRe: RegExp, what: string): Record<string, string> | { error: string } => {
    if (v === undefined || v === null) return {}
    if (typeof v !== 'object' || Array.isArray(v)) return { error: `${what}格式不正確` }
    const out: Record<string, string> = {}
    for (const [k, x] of Object.entries(v as Record<string, unknown>)) {
      if (!keyRe.test(k) || typeof x !== 'string' || !x.trim() || [...x].length > 64) return { error: `${what}格式不正確` }
      out[k] = x.trim()
    }
    return out
  }
  const layerNames = strMap(b.layerNames, LAYER_KEY, '圖層名稱')
  // 鍵的格式擋掉了「error」：有這個鍵就是格式錯誤的說明
  if (typeof layerNames.error === 'string') return { error: layerNames.error }
  const fieldNames = strMap(b.fieldNames, /^(id|name|short|name_en|type_code|type|status|from|to|town|village|role|a\d{1,9})$/, '欄位名稱')
  if (typeof fieldNames.error === 'string') return { error: fieldNames.error }
  const raw = b.attrFields ?? []
  if (!Array.isArray(raw) || raw.length > 200) return { error: '屬性欄位格式不正確' }
  const attrFields: AttrField[] = []
  for (const r of raw as Record<string, unknown>[]) {
    if (typeof r !== 'object' || r === null || !Number.isSafeInteger(r.id) || (r.id as number) <= 0 || typeof r.name !== 'string' || !ATTR_TYPE[r.dataType as string]) {
      return { error: '屬性欄位格式不正確' }
    }
    attrFields.push({ id: r.id as number, name: r.name, dataType: r.dataType as string })
  }
  if (b.format !== 'shp' && b.format !== 'geojson' && b.format !== 'gpkg') return { error: '格式只能是 Shapefile、GeoJSON、GeoPackage' }
  if (!isFileSrid(b.srs)) return { error: '坐標系統只能選 TWD97 TM2、TWD97 經緯度、TWD67 TM2、UTM' }
  if (b.encoding !== 'utf8' && b.encoding !== 'big5') return { error: '文字編碼只能選 UTF-8、Big5' }
  if (typeof b.name !== 'string') return { error: '缺少檔名' }
  return { mode: 'export', query, out: { format: b.format, srs: b.srs, encoding: b.encoding, name: b.name, layerNames, fieldNames, attrFields } }
}

/**
 * 文字的寬度（位元組）：轉檔的 OGR SQL 用 CAST(… AS character(寬)) 定欄位，GDAL 以位元組截斷——中文一個字 UTF-8 是 3 個位元組，
 * 用字數算會把「使用中」截成「使」（2026-11-25 部署後實測）。Shapefile 選 Big5 時照 Big5 算（中文 2 個），最多 254；其他格式照 UTF-8
 */
function widthOf(values: (string | null)[], format: ExportRequest['format'], encoding: ExportRequest['encoding']): number {
  let w = 1
  for (const v of values) {
    if (v === null) continue
    const n = format === 'shp' && encoding === 'big5' ? [...v].reduce((a, ch) => a + (ch.charCodeAt(0) < 0x80 ? 1 : 2), 0) : Buffer.byteLength(v, 'utf8')
    if (n > w) w = n
  }
  return format === 'shp' ? Math.min(w, 254) : Math.min(w, 65535)
}

/** 一個分類屬性的值換成輸出的型別（型別不合的當成沒有值，不讓整個檔失敗） */
function attrValue(t: FieldType, v: unknown): string | number | boolean | null {
  if (v === null || v === undefined) return null
  if (t === 'int') return typeof v === 'number' && Number.isInteger(v) ? v : null
  if (t === 'real') return typeof v === 'number' && Number.isFinite(v) ? v : null
  if (t === 'bool') return typeof v === 'boolean' ? v : null
  if (t === 'date') return typeof v === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(v) ? v : null
  return typeof v === 'string' ? v : typeof v === 'number' || typeof v === 'boolean' ? String(v) : null
}

/**
 * 資料庫的列 → 輸出請求（再經 parseExportRequest 檢查，規則只寫一處）。每個「圖層:點線面」一層；
 * 欄位＝基本欄位＋這一層有值的分類屬性欄位（attrFields 裡有的）
 */
export function buildExportRequest(rows: ExportRow[], out: NonNullable<FeatureExportBody['out']>): ExportRequest | { error: string } {
  const groups = new Map<string, ExportRow[]>()
  for (const r of rows) {
    const k = `${r.layer}:${r.dim}`
    const g = groups.get(k)
    if (g) g.push(r)
    else groups.set(k, [r])
  }
  const attrById = new Map(out.attrFields.map((a) => [String(a.id), a]))
  const layers = [...groups.entries()].map(([key, rs]) => {
    const used = out.attrFields.filter((a) => rs.some((r) => r.attrs && r.attrs[String(a.id)] !== undefined && r.attrs[String(a.id)] !== null))
    const base = rs.map((r) => [
      Number(r.feature_id), r.name, r.short_name, r.name_en, r.type_code, r.type_path, r.status, r.exist_from, r.exist_to, r.town, r.village, r.role,
    ] as (string | number | null)[])
    const attrVals = rs.map((r) => used.map((a) => attrValue(ATTR_TYPE[a.dataType], r.attrs?.[String(a.id)])))
    const fields = [
      ...BASE_FIELDS.map((f, i) => ({
        name: out.fieldNames[f.key] ?? f.key, type: f.type, precision: 0,
        width: f.type === 'text' ? widthOf(base.map((v) => v[i] as string | null), out.format, out.encoding) : f.type === 'int' ? 10 : 0,
      })),
      ...used.map((a, j) => {
        const t = ATTR_TYPE[a.dataType]
        return {
          name: out.fieldNames[`a${a.id}`] ?? attrById.get(String(a.id))?.name ?? `a${a.id}`, type: t, precision: 0,
          width: t === 'text' ? widthOf(attrVals.map((v) => v[j] as string | null), out.format, out.encoding) : 0,
        }
      }),
    ]
    return {
      name: out.layerNames[key] ?? key.replace(':', '_'), located: true, fields,
      features: rs.map((r, i) => ({ g: JSON.parse(r.geojson), p: [...base[i], ...attrVals[i]] })),
    }
  })
  const parsed = parseExportRequest({ format: out.format, from: exportFrom(out.srs), srs: out.srs, encoding: out.encoding, name: out.name, layers })
  return parsed
}

/** 資料庫擋下的條件（P0001）、值的格式回 422；逾時回 422 */
function dbError(e: unknown): unknown {
  const err = e as { code?: string; message?: string }
  if (err.code === 'P0001' || err.code === '22P02' || err.code === '22007' || err.code === '22008') return new FeatureExportError(err.message ?? '匯出條件不正確', 422)
  if (err.code === '23514') return new FeatureExportError(err.message ?? '只有能匯出系統圖徵的帳號能匯出', 403)   // api.export_begin（0122）
  if (err.code === '57014') return new FeatureExportError('匯出太久沒有結果（超過 2 分鐘）：請多加條件或縮小範圍', 422)
  return e
}

export class PgFeatureExportRepo implements FeatureExportRepo {
  constructor(private readonly pool: pg.Pool) {}

  private async inTx<T>(actor: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN READ ONLY')
      await c.query("SET LOCAL statement_timeout = '120s'")
      await c.query('SELECT api.export_begin($1)', [actor])
      const r = await fn(c)
      await c.query('COMMIT')
      return r
    } catch (e) {
      await c.query('ROLLBACK').catch(() => undefined)
      throw dbError(e)
    } finally {
      c.release()
    }
  }

  count(q: FeatureExportQuery, actor: string): Promise<ExportCount> {
    return this.inTx(actor, async (c) => {
      const { rows } = await c.query('SELECT api.export_count($1::jsonb, $2) AS r', [JSON.stringify(q), 'editor'])
      const r = rows[0].r as ExportCount
      return { ...r, total: Number(r.total), features: Number(r.features), layers: r.layers.map((l) => ({ key: l.key, count: Number(l.count) })) }
    })
  }

  rows(q: FeatureExportQuery, limit: number, actor: string, from: ExportRequest['from']): Promise<ExportRow[]> {
    return this.inTx(actor, async (c) => {
      if (from === 4326) {
        const { rows } = await c.query('SELECT * FROM api.export_features($1::jsonb, $2)', [JSON.stringify({ ...q, limit }), 'editor'])
        return rows as ExportRow[]
      }
      const { rows } = await c.query(
        `SELECT x.*, ST_AsGeoJSON(ST_Transform(ST_SetSRID(ST_GeomFromGeoJSON(x.geojson), 4326), 3826), 4) AS geojson_tm2
         FROM api.export_features($1::jsonb, $2) x`, [JSON.stringify({ ...q, limit }), 'editor'])
      return rows.map(({ geojson_tm2, ...r }) => ({ ...r, geojson: geojson_tm2 })) as ExportRow[]
    })
  }
}

/** 超過上限：多要一列，有拿到就是超過 */
export const ROW_LIMIT = MAX_EXPORT_FEATURES + 1
