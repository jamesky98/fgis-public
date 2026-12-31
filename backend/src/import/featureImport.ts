// 向量檔整批匯入成系統圖徵（0135；決策紀錄第 48 條、開發期程第 22 項第一期）。
// 規則（分類、形狀、狀態、機敏、重複、撤銷條件）都在資料庫 edit.import_*；這裡只擋輸入的形狀，再以操作者身分呼叫。
// 編輯頁把一個臨時圖層切成每段最多 MAX_ROWS 列送來，進度由編輯頁算（每段一個交易，一列錯不影響其他列）。
import type pg from 'pg'
import { isPlaneSrid } from '../crs.js'

export const MAX_ROWS = 500
export const MAX_BATCH_ROWS = 50000

export type ImportRow = {
  row: number
  type: string
  name?: string | null
  name_en?: string | null
  exist_from?: string | null
  exist_from_prec?: 'Y' | 'M' | 'D' | null
  status?: string | null
  attrs?: Record<string, string | number | boolean>
  ext?: string | null
  g: { type: string; coordinates: unknown }
}
/** action（0136）：new＝新增；update＝外部識別碼對到既有的圖徵、會更新；same＝對到了但沒有要改的。conflicts＝人工改過、列為差異的欄位數 */
export type ImportAction = 'new' | 'update' | 'same'
export type CheckResult = {
  row: number; ok: boolean; error?: string; action?: ImportAction; conflicts?: number; id?: number
  dups: { id: number; name: string | null; why: 'shape' | 'ext' }[]
}
export type RowResult = { row: number; ok: boolean; id?: number; error?: string; action?: ImportAction; conflicts?: number; staged?: boolean }
export type Missing = { n: number; items: { id: number; name: string | null; ext: string }[] }
/** 差異（0136）：path＝name、name_en、exist_from、type、attrs.<欄位編號>、geom */
export type Conflict = {
  id: number; featureId: number | null; name?: string | null; path: string; status: 'open' | 'take_incoming' | 'keep_current' | 'obsolete'
  current?: unknown; incoming?: unknown; shared?: boolean; kindDiffers?: boolean; attrName?: string
}
export type ResolveResult = { id: number; ok: boolean; error?: string }
export type BatchInfo = {
  id: number; createdBy: string; createdAt: string; fileName: string; layerName: string; srid: number; scheme: string | null
  // 0139：staged＝審查開關打開時的匯入（列先暫存）；pending＝收尾了、等審查；rejected＝待審批次放棄了
  mapping: Record<string, unknown>; nRows: number; status: 'running' | 'done' | 'undone' | 'partly_undone' | 'staged' | 'pending' | 'rejected'
  finishedAt: string | null; undoneAt: string | null; undoneBy: string | null
  nOk: number; nFailed: number; nUndone: number; nKept: number
  nNew?: number; nUpdated?: number; nSame?: number; nConflicts?: number
  /** 0139：暫存的列數、還沒結束的待審批次；收尾、撤銷在審查開關打開時送審的那一批 */
  nStaged?: number; reviewBatch?: number | null; review?: ReviewRef
}
/** 送審的那一批（edit.review_batch_json 的一部分） */
export type ReviewRef = { id: number; status: string; [k: string]: unknown }
export type UndoResult = BatchInfo & { deleted: number; restored?: number; kept: { row: number; id: number; error: string }[] }
export type Problem = { row: number; status: 'failed' | 'kept'; id?: number; error: string }
export type BeginInput = { fileName: string; layerName: string; sha256: string | null; srid: number; scheme: string | null; mapping: Record<string, unknown>; nRows: number }

export class ImportError extends Error {
  constructor(message: string, readonly status: 400 | 403 | 404 = 400) {
    super(message)
  }
}

export interface ImportRepo {
  check(actor: string, srid: number, scheme: string | null, rows: ImportRow[]): Promise<CheckResult[]>
  begin(actor: string, b: BeginInput): Promise<number>
  rows(actor: string, batch: number, rows: ImportRow[]): Promise<RowResult[]>
  finish(actor: string, batch: number): Promise<BatchInfo>
  list(actor: string): Promise<BatchInfo[]>
  problems(actor: string, batch: number): Promise<Problem[]>
  undo(actor: string, batch: number): Promise<UndoResult>
  missing(actor: string, scheme: string, exts: string[]): Promise<Missing>
  conflicts(actor: string, batch: number): Promise<Conflict[]>
  resolve(actor: string, batch: number, ids: number[], take: boolean): Promise<{ results: ResolveResult[]; review?: ReviewRef }>
}

/** 新版沒有的（0136）：這次檔案裡全部的外部識別碼 */
export function parseExts(v: unknown): string[] | { error: string } {
  if (!Array.isArray(v)) return { error: '資料格式不對' }
  if (v.length > MAX_BATCH_ROWS) return { error: `一批最多 ${MAX_BATCH_ROWS} 筆` }
  if (!v.every((x) => typeof x === 'string' && x.length >= 1 && x.length <= 200)) return { error: '資料格式不對' }
  return v as string[]
}
/** 差異的編號（0136）：一次最多 2000 筆 */
export function parseConflictIds(v: unknown): number[] | { error: string } {
  if (!Array.isArray(v) || v.length === 0) return { error: '沒有要處理的差異' }
  if (v.length > 2000) return { error: `一次最多 ${2000} 筆` }
  if (!v.every((x) => typeof x === 'number' && Number.isInteger(x) && x > 0)) return { error: '資料格式不對' }
  return v as number[]
}

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v)
const optStr = (v: unknown, max: number): string | null | undefined | false =>
  v === undefined ? undefined : v === null ? null : typeof v === 'string' && v.length <= max ? v : false
const GEOM_TYPES = new Set(['Point', 'MultiPoint', 'LineString', 'MultiLineString', 'Polygon', 'MultiPolygon'])

/** 一段要送的列：形狀不對回錯誤（整段退回，是程式的錯，不是資料的錯） */
export function parseRows(v: unknown, max = MAX_ROWS): ImportRow[] | { error: string } {
  if (!Array.isArray(v) || v.length === 0) return { error: '沒有要匯入的資料' }
  if (v.length > max) return { error: `一次最多 ${max} 筆` }
  const out: ImportRow[] = []
  for (const r of v) {
    if (!isObj(r)) return { error: '資料格式不對' }
    const row = r.row
    if (typeof row !== 'number' || !Number.isInteger(row) || row < 0 || row >= MAX_BATCH_ROWS) return { error: '列號不對' }
    if (typeof r.type !== 'string' || r.type.length < 1 || r.type.length > 100) return { error: `第 ${row + 1} 筆沒有分類` }
    const name = optStr(r.name, 200), nameEn = optStr(r.name_en, 200), ext = optStr(r.ext, 200), status = optStr(r.status, 40)
    if (name === false || nameEn === false || ext === false || status === false) return { error: `第 ${row + 1} 筆的文字太長` }
    const ef = optStr(r.exist_from, 10)
    if (ef === false || (typeof ef === 'string' && !/^\d{4}-\d{2}-\d{2}$/.test(ef))) return { error: `第 ${row + 1} 筆的存在時間格式不對` }
    const prec = r.exist_from_prec
    if (prec !== undefined && prec !== null && prec !== 'Y' && prec !== 'M' && prec !== 'D') return { error: `第 ${row + 1} 筆的時間精度不對` }
    if (r.attrs !== undefined && (!isObj(r.attrs) || !Object.entries(r.attrs).every(([k, x]) => /^\d{1,9}$/.test(k) &&
      (typeof x === 'string' ? x.length <= 2000 : typeof x === 'number' ? Number.isFinite(x) : typeof x === 'boolean')))) {
      return { error: `第 ${row + 1} 筆的屬性格式不對` }
    }
    const g = r.g
    if (!isObj(g) || typeof g.type !== 'string' || !GEOM_TYPES.has(g.type) || !Array.isArray(g.coordinates)) return { error: `第 ${row + 1} 筆的形狀格式不對` }
    out.push({
      row, type: r.type, name, name_en: nameEn, ext, status, exist_from: ef, exist_from_prec: prec as ImportRow['exist_from_prec'],
      attrs: r.attrs as ImportRow['attrs'], g: { type: g.type, coordinates: g.coordinates },
    })
  }
  if (new Set(out.map((r) => r.row)).size !== out.length) return { error: '列號重複' }
  return out
}

export const okSrid = (v: unknown): v is number => v === 4326 || isPlaneSrid(v)

export function parseScheme(v: unknown): string | null | { error: string } {
  if (v === undefined || v === null || v === '') return null
  if (typeof v !== 'string' || v.trim().length < 1 || v.trim().length > 60) return { error: '外部識別碼的種類最多 60 字' }
  return v.trim()
}

export function parseBegin(b: unknown): BeginInput | { error: string } {
  if (!isObj(b)) return { error: '資料格式不對' }
  if (typeof b.fileName !== 'string' || b.fileName.trim().length < 1 || b.fileName.length > 300) return { error: '缺少檔名' }
  const layerName = b.layerName === undefined ? '' : b.layerName
  if (typeof layerName !== 'string' || layerName.length > 300) return { error: '圖層名稱太長' }
  const sha = b.sha256 === undefined || b.sha256 === null || b.sha256 === '' ? null : b.sha256
  if (sha !== null && (typeof sha !== 'string' || !/^[0-9a-f]{64}$/.test(sha))) return { error: 'SHA-256 格式不對' }
  if (!okSrid(b.srid)) return { error: '不能用的坐標系統' }
  const scheme = parseScheme(b.scheme)
  if (scheme !== null && typeof scheme === 'object') return scheme
  const mapping = b.mapping === undefined ? {} : b.mapping
  if (!isObj(mapping) || JSON.stringify(mapping).length > 20000) return { error: '對應設定格式不對' }
  if (typeof b.nRows !== 'number' || !Number.isInteger(b.nRows) || b.nRows < 1 || b.nRows > MAX_BATCH_ROWS) return { error: `一批最多 ${MAX_BATCH_ROWS} 筆` }
  return { fileName: b.fileName.trim(), layerName, sha256: sha, srid: b.srid, scheme, mapping, nRows: b.nRows }
}

/** 資料庫的錯誤 → 給使用者看的狀態碼 */
function toImportError(e: unknown): unknown {
  const code = (e as { code?: string }).code
  const msg = (e as Error).message
  if (code === 'P0002') return new ImportError(msg, 404)
  if (code === '42501') return new ImportError(msg, 403)
  if (code === '23514' && /只有能編輯系統圖徵/.test(msg)) return new ImportError(msg, 403)
  if (code === '23514' || code === 'P0001' || code === '22023' || code === '22P02') return new ImportError(msg)
  return e
}

export class PgImportRepo implements ImportRepo {
  constructor(private readonly pool: pg.Pool) {}

  private async tx<T>(actor: string, sql: string, params: unknown[]): Promise<T> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      // 0120：操作者＋依他有沒有 view_r 設定看得到機敏的範圍
      await c.query('SELECT core.set_actor($1)', [actor])
      const { rows } = await c.query(sql, params)
      await c.query('COMMIT')
      return rows[0]?.r as T
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      throw toImportError(e)
    } finally {
      c.release()
    }
  }

  check(actor: string, srid: number, scheme: string | null, rows: ImportRow[]) {
    return this.tx<CheckResult[]>(actor, 'SELECT edit.import_check($1, $2, $3::jsonb) AS r', [srid, scheme, JSON.stringify(rows)])
  }
  async begin(actor: string, b: BeginInput) {
    return Number(await this.tx<string>(actor, 'SELECT edit.import_begin($1, $2, $3, $4, $5, $6::jsonb, $7) AS r',
      [b.fileName, b.layerName, b.sha256, b.srid, b.scheme, JSON.stringify(b.mapping), b.nRows]))
  }
  rows(actor: string, batch: number, rows: ImportRow[]) {
    return this.tx<RowResult[]>(actor, 'SELECT edit.import_rows($1, $2::jsonb) AS r', [batch, JSON.stringify(rows)])
  }
  finish(actor: string, batch: number) {
    return this.tx<BatchInfo>(actor, 'SELECT edit.import_finish($1) AS r', [batch])
  }
  async list(actor: string) {
    return (await this.tx<BatchInfo[] | null>(actor, 'SELECT edit.import_batches(50) AS r', [])) ?? []
  }
  async problems(actor: string, batch: number) {
    return (await this.tx<Problem[] | null>(actor, 'SELECT edit.import_problems($1) AS r', [batch])) ?? []
  }
  // 0139：審查開關打開時撤銷、處理差異不直接做，各自成一批送審（edit.review_queue_call）
  undo(actor: string, batch: number) {
    return this.tx<UndoResult>(actor, `SELECT CASE WHEN core.review_on()
        THEN edit.import_batch_info($1) || jsonb_build_object('deleted', 0, 'kept', '[]'::jsonb, 'review', edit.review_queue_call($1, 'undo'))
        ELSE edit.import_undo($1) END AS r`, [batch])
  }
  missing(actor: string, scheme: string, exts: string[]) {
    return this.tx<Missing>(actor, 'SELECT edit.import_missing($1, $2::jsonb) AS r', [scheme, JSON.stringify(exts)])
  }
  async conflicts(actor: string, batch: number) {
    return (await this.tx<Conflict[] | null>(actor, 'SELECT edit.import_conflicts($1) AS r', [batch])) ?? []
  }
  async resolve(actor: string, batch: number, ids: number[], take: boolean) {
    const r = await this.tx<{ results: ResolveResult[] | null; review?: ReviewRef }>(actor, `SELECT CASE WHEN core.review_on()
        THEN jsonb_build_object('results', '[]'::jsonb, 'review', edit.review_queue_call($1, 'resolve', $2::bigint[], $3))
        ELSE jsonb_build_object('results', edit.import_resolve($1, $2::bigint[], $3)) END AS r`, [batch, ids, take])
    return { results: r.results ?? [], ...(r.review ? { review: r.review } : {}) }
  }
}
