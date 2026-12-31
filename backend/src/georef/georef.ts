// 參考影像的定位檔（0098；開發期程第 4 項 3b2；決策紀錄第 35 條「存檔與交換檔」）：
// 一人一檔（SHA-256）一份，存方法、控制點、檔案資訊；不存轉換係數與殘差。編輯者以上只讀寫自己的（擁有者＝登入者，不從請求帶）。
// 這裡只擋形狀不對的請求（型別、大小）；控制點的格式（點號、範圍、來源）在資料庫 core.georef_points_problem 檢查，訊息照轉給編輯者。
import type pg from 'pg'
import { isPlaneSrid } from '../crs.js'

export type GeorefKind = 'image' | 'vector'
export const GEOREF_METHODS = ['tps', 'affine', 'helmert', 'projective', 'file'] as const
/** 向量檔的方法（0106）：分段仿射 */
export const VECTOR_METHODS = ['pwaffine'] as const
export type GeorefMethod = (typeof GEOREF_METHODS)[number] | (typeof VECTOR_METHODS)[number]
/** 向量檔的檔案資訊（0106）：讀入選項與各圖層名稱、筆數；細的格式由資料庫 core.georef_vector_problem 檢查 */
export type VectorInfo = { srs: string; encoding: string; layers: { name: string; count: number }[] }

/** 存檔的內容（擁有者另外由登入者決定） */
export type GeorefInput = {
  kind: GeorefKind
  sha256: string
  fileName: string
  fileSize: number
  width: number | null
  height: number | null
  /** 向量檔才有（0106） */
  vector?: VectorInfo
  method: GeorefMethod
  points: unknown[]
  /** 目標點的平面坐標系統（0134）：3826、UTM、3857；沒帶是 3826 */
  srid: number
  /** 沒帶＝不動（一般的儲存）；null＝清掉；物件＝匯入後存檔時記出處 */
  origin?: Record<string, unknown> | null
}
/** 資料庫回傳的一份（時間是 +08:00 的字串） */
export type GeorefRecord = Omit<GeorefInput, 'origin'> & { origin: Record<string, unknown> | null; owner: string; createdAt: string; updatedAt: string }
/** 清單的一列（0105）：不帶控制點本身，只有點數與啟用的點數 */
export type GeorefSummary = Omit<GeorefRecord, 'points' | 'owner'> & { pointCount: number; enabledCount: number }

export interface GeorefRepo {
  get(owner: string, kind: GeorefKind, sha256: string): Promise<GeorefRecord | null>
  put(owner: string, rec: GeorefInput): Promise<GeorefRecord>
  /** 自己存過的（新的在前；0105） */
  list(owner: string, kind: GeorefKind): Promise<GeorefSummary[]>
  /** 刪除自己的一份；刪到了回 true（0105） */
  delete(owner: string, kind: GeorefKind, sha256: string): Promise<boolean>
}

export class GeorefError extends Error {
  constructor(message: string, readonly status: 400 | 403 = 400) {
    super(message)
  }
}

export const SHA256_RE = /^[0-9a-f]{64}$/
export const MAX_POINTS = 1000

export const parseKind = (v: unknown): GeorefKind | null => (v === undefined || v === 'image' ? 'image' : v === 'vector' ? 'vector' : null)

/** 請求內容 → GeorefInput；不對時回錯誤訊息 */
export function parseGeorefInput(sha256: string, b: Record<string, unknown> | null | undefined): GeorefInput | { error: string } {
  if (!b || typeof b !== 'object' || Array.isArray(b)) return { error: '內容要是 JSON 物件' }
  const sha = sha256.toLowerCase()
  if (!SHA256_RE.test(sha)) return { error: 'SHA-256 要是 64 個十六進位字' }
  const kind = parseKind(b.kind)
  if (!kind) return { error: '種類要是 image 或 vector' }
  if (typeof b.fileName !== 'string' || b.fileName.length < 1 || b.fileName.length > 255) return { error: '檔名要是 1～255 字' }
  if (typeof b.fileSize !== 'number' || !Number.isSafeInteger(b.fileSize) || b.fileSize < 0) return { error: '檔案大小要是 0 以上的整數' }
  const dim = (v: unknown) => (v === undefined || v === null ? null : typeof v === 'number' && Number.isSafeInteger(v) && v > 0 ? v : NaN)
  const width = dim(b.width)
  const height = dim(b.height)
  if (Number.isNaN(width) || Number.isNaN(height)) return { error: '像素寬高要是正整數' }
  if (kind === 'image' && (width === null || height === null)) return { error: '影像要有像素寬高' }
  const methods: readonly string[] = kind === 'vector' ? VECTOR_METHODS : GEOREF_METHODS
  if (typeof b.method !== 'string' || !methods.includes(b.method)) return { error: `${kind === 'vector' ? '向量檔的' : ''}演算方法要是 ${methods.join('、')} 其中之一` }
  if (!Array.isArray(b.points)) return { error: '控制點要是陣列' }
  if (b.points.length > MAX_POINTS) return { error: `控制點最多 ${MAX_POINTS} 點` }
  const srid = b.srid === undefined ? 3826 : b.srid
  if (!isPlaneSrid(srid)) return { error: '目標坐標系統要是 3826、UTM（326xx、327xx）、3857 其中之一' }
  // 向量檔：沒有像素寬高（帶了也不用），要有檔案資訊（形狀不對先擋；細的格式交給資料庫）
  const out: GeorefInput = { kind, sha256: sha, fileName: b.fileName, fileSize: b.fileSize, width: kind === 'vector' ? null : width, height: kind === 'vector' ? null : height,
    method: b.method as GeorefMethod, points: b.points, srid }
  if (kind === 'vector') {
    const v = b.vector as Record<string, unknown> | null | undefined
    if (!v || typeof v !== 'object' || Array.isArray(v) || typeof v.srs !== 'string' || typeof v.encoding !== 'string' || !Array.isArray(v.layers) || v.layers.length > 20) {
      return { error: '向量檔要有檔案資訊（讀入的坐標系統、文字編碼、各圖層的名稱與筆數）' }
    }
    out.vector = v as VectorInfo
  }
  if ('origin' in b) {
    if (b.origin !== null && (typeof b.origin !== 'object' || Array.isArray(b.origin))) return { error: '出處要是物件或 null' }
    out.origin = b.origin as Record<string, unknown> | null
  }
  return out
}

export class PgGeorefRepo implements GeorefRepo {
  constructor(private readonly pool: pg.Pool) {}

  async get(owner: string, kind: GeorefKind, sha256: string): Promise<GeorefRecord | null> {
    const { rows } = await this.pool.query('SELECT edit.georef_get($1, $2, $3) AS r', [owner, kind, sha256])
    return (rows[0]?.r as GeorefRecord | null) ?? null
  }

  async list(owner: string, kind: GeorefKind): Promise<GeorefSummary[]> {
    const { rows } = await this.pool.query('SELECT edit.georef_list($1, $2) AS r', [owner, kind])
    return (rows[0]?.r as GeorefSummary[] | null) ?? []
  }

  async delete(owner: string, kind: GeorefKind, sha256: string): Promise<boolean> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      // 異動紀錄的操作者（刪掉的整份留在 core.change_log）
      await c.query(`SELECT set_config('fgis.user', $1, true)`, [owner])
      const { rows } = await c.query('SELECT edit.georef_delete($1, $2, $3) AS r', [owner, kind, sha256])
      await c.query('COMMIT')
      return rows[0].r === true
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      // 0123：沒有 temp_edit（資料庫的第二道；後端先擋）
      if ((e as { code?: string }).code === '23514') throw new GeorefError((e as Error).message, 403)
      throw e
    } finally {
      c.release()
    }
  }

  async put(owner: string, rec: GeorefInput): Promise<GeorefRecord> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      // 異動紀錄的操作者（core.trg_change_log 讀 fgis.user）
      await c.query(`SELECT set_config('fgis.user', $1, true)`, [owner])
      const { rows } = await c.query('SELECT edit.georef_put($1, $2::jsonb) AS r', [owner, JSON.stringify(rec)])
      await c.query('COMMIT')
      return rows[0].r as GeorefRecord
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      // 資料庫的格式檢查（22023）與型別轉換失敗（22P02）：訊息給編輯者看
      const code = (e as { code?: string }).code
      if (code === '22023' || code === '22P02') throw new GeorefError((e as Error).message)
      if (code === '23514') throw new GeorefError((e as Error).message, 403)   // 0123：沒有 temp_edit（資料庫的第二道）
      throw e
    } finally {
      c.release()
    }
  }
}
