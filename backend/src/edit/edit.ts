// 地圖編輯（決策紀錄第 9、17 條）的共用部分：輸入檢查、關係樹、Group、重複、全部一起歇業、選單、錯誤訊息。
// 圖徵與形狀的讀寫 0083 起全部走通用編輯（generic.ts，全面整合 U2～U6b）：地標（edit.landmark）、區塊（edit.site）的舊路徑拿掉。
// 拆表、改名留舊名、刪除改歇業、版本號等規則全在資料庫的觸發器，這裡不重寫一份；只做形狀檢查（型別、範圍、筆數上限），
// 並把觸發器的錯誤訊息原樣轉給編輯者。
// 坐標以 GeoJSON 經緯度往返，資料庫轉 3826（小數 9 位約 0.1 mm，在容許值內：系統參數 edit.geom_moved_m，預設 1 mm，0019）。
import type pg from 'pg'
import { readAs } from '../sensScope.js'

export type Geometry =
  | { type: 'Point'; coordinates: number[] }
  | { type: 'Polygon'; coordinates: number[][][] }
  | { type: 'MultiPolygon'; coordinates: number[][][][] }
  | { type: 'LineString'; coordinates: number[][] }
  | { type: 'MultiLineString'; coordinates: number[][][] }

export type DatePrec = 'Y' | 'M' | 'D'

export type Feature = { type: 'Feature'; id: number; geometry: Geometry | null; properties: Record<string, unknown> }
export type BBox = [number, number, number, number]
/** 觸發器擋下的編輯（訊息給編輯者看）；409＝版本衝突 */
export class EditError extends Error {
  constructor(message: string, readonly status: 400 | 404 | 409 | 422) {
    super(message)
  }
}

export interface EditRepo {
  /** 編輯頁的選單：分類、狀態、系統參數、通用編輯的分類與圖層連動 */
  options(): Promise<EditOptions>
  /** 使用中的 Group 子圖徵（父圖徵要歇業前列出；0058 起由設施分區改成 Group） */
  activeParts(id: number, actor?: string): Promise<{ id: number; name: string | null }[]>
  /** 父圖徵與子圖徵一起歇業；partIds 是編輯者確認的清單，與目前不符就拒絕 */
  closeWithParts(actor: string, id: number, baseVersion: number, partIds: number[]): Promise<void>
  /** 關係樹（0061，屬性頁籤第 3 區）：坐落於、坐落在這棟的、歸屬於、底下的、歷史；找不到回 null */
  relations(id: number, actor?: string): Promise<Relations | null>
  /** 一筆圖徵的形狀（0063，屬性頁籤第 2 區的樹）；找不到回 null */
  shapes(id: number, actor?: string): Promise<Shape[] | null>
  /** 用編號找一筆（0065，搜尋框的「#編號」）：任何狀態都找得到；找不到回 null */
  locate(id: number, actor?: string): Promise<Located | null>
  /** Group 的加入與解除（0061）：self 是面板上的那一筆（child 或 parent），只比對、增加它的版本號 */
  setGroup(actor: string, child: number, parent: number, on: boolean, self: number, selfBase: number): Promise<void>
  /** 標為重複（0061）：id 是多的那一筆，keepId 是保留的那一筆 */
  markDuplicate(actor: string, id: number, baseVersion: number, keepId: number): Promise<void>
  /** 取消重複（0061）：改回使用中，結束的關係不還原 */
  unmarkDuplicate(actor: string, id: number, baseVersion: number): Promise<void>
}

/** 一筆圖徵與它的版本號（從建物解除坐落於時帶地標的版本號；0080 起由通用的改基本資料帶） */
export type VersionedId = { id: number; baseVersion: number }
/** 關係樹的一個對象（資料庫 edit.relation_item） */
export type RelationItem = {
  id: number; name: string | null; status: string; statusName: string | null; version: number
  typeCode: string | null; typeName: string | null; kind: 'landmark' | 'building' | 'water' | 'transport' | 'other'
  relId?: number; relType?: string; dir?: 'out' | 'in'; validFrom?: string | null; validTo?: string | null; review?: string
}
/** 關係樹（資料庫 edit.feature_relations） */
export type Relations = {
  self: RelationItem; locatedIn: RelationItem[]; occupants: RelationItem[]; parents: RelationItem[]; children: RelationItem[]; history: RelationItem[]
}

/**
 * 一個形狀（資料庫 edit.feature_shapes，0063）：typeCode 是有效分類（沒設時沿用圖徵的主分類）；size 是面積 m² 或長度 m（點是 null）；bbox 是經緯度。
 * at（0086）：「顯示對象」移到的點（經緯度，在形狀上：線取沿線中點、面取面上的點）
 */
export type Shape = {
  geomId: number; role: string; roleName: string; asShape: boolean; typeCode: string | null; ownType: boolean
  kind: 'pt' | 'ln' | 'ar'; parts: number; size: number | null; bbox: [number, number, number, number]; at?: [number, number]
}

/** 用編號找到的一筆（資料庫 edit.locate_feature，0065）：關係樹同一份的欄位，加上重複於、接合到誰與位置（經緯度；沒有形狀時是 null） */
export type Located = RelationItem & {
  /** 0070：沒有幾何的圖徵（位置、外接範圍取成員） */
  noGeom: boolean
  duplicateOf: { id: number; name: string | null } | null
  mergedInto: { id: number; name: string | null } | null
  lon: number | null; lat: number | null; bbox: [number, number, number, number] | null
}

/** 系統參數（0019 core.app_setting）：personal＝系統預設，編輯者可在 min～max 內自己調 */
export type EditSetting = { value: number; min: number; max: number; unit: string; personal: boolean }

export type EditOptions = {
  /** roles：分類允許的形狀角色（0063） */
  types: { code: string; name: string; parent: string | null; allowsFootprint: boolean; roles?: string[] }[]
  statuses: { code: string; name: string; visible: boolean }[]
  /** 編輯的容許誤差（edit.snap_px、edit.shared_vertex_m、edit.geom_moved_m、edit.suggest_building_m） */
  settings: Record<string, EditSetting>
}

// ---------------------------------------------------------------- 輸入檢查

// 服務範圍（與圖磚函式、搜尋相同）：118～124°E、21～27°N
const LON = [118, 124] as const
const LAT = [21, 27] as const
export const MAX_VERTICES = 5000
/** 一次讀取的範圍上限（經緯度）：約 3 km 見方，編輯頁放大到 z17 以上才讀 */
export const MAX_BBOX_DEG = 0.03

export type Problem = { error: string }
export const fail = (error: string): Problem => ({ error })
export const isProblem = (x: unknown): x is Problem => typeof x === 'object' && x !== null && 'error' in x

export function inRange(c: unknown): c is [number, number] {
  return Array.isArray(c) && c.length >= 2 && typeof c[0] === 'number' && typeof c[1] === 'number'
    && Number.isFinite(c[0]) && Number.isFinite(c[1])
    && c[0] >= LON[0] && c[0] <= LON[1] && c[1] >= LAT[0] && c[1] <= LAT[1]
}

export function checkRings(rings: unknown, count: { n: number }): boolean {
  if (!Array.isArray(rings) || rings.length === 0) return false
  for (const ring of rings) {
    if (!Array.isArray(ring) || ring.length < 4) return false
    for (const c of ring) {
      if (!inRange(c)) return false
      count.n++
    }
  }
  return true
}

/** 線：每一段至少兩個點、都在服務範圍內 */
export function checkPath(path: unknown, count: { n: number }): boolean {
  if (!Array.isArray(path) || path.length < 2) return false
  for (const c of path) {
    if (!inRange(c)) return false
    count.n++
  }
  return true
}

export const str = (v: unknown, max = 200): string | null | Problem => {
  if (v === undefined || v === null) return null
  if (typeof v !== 'string') return fail('文字欄位格式不正確')
  if ([...v].length > max) return fail(`文字太長（上限 ${max} 字）`)
  return v
}
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/
export const optDate = (v: unknown, label: string): string | null | Problem => {
  if (v === undefined || v === null || v === '') return null
  return typeof v === 'string' && DATE_RE.test(v) && !Number.isNaN(Date.parse(v)) ? v : fail(`${label}的日期格式是 YYYY-MM-DD`)
}
export const optPrec = (v: unknown): DatePrec | null | Problem => {
  if (v === undefined || v === null || v === '') return null
  return v === 'Y' || v === 'M' || v === 'D' ? v : fail('日期精確度只能是 Y、M、D')
}
export const CODE_RE = /^[A-Z0-9_]+(\.[A-Z0-9_]+)*$/

export function parseBBox(v: unknown): BBox | Problem {
  const parts = typeof v === 'string' ? v.split(',').map((s) => (s.trim() === '' ? NaN : Number(s))) : []
  if (parts.length !== 4 || !parts.every(Number.isFinite)) return fail('bbox 的格式是「西,南,東,北」（經緯度）')
  const [w, s, e, n] = parts
  if (!(w < e && s < n)) return fail('bbox 的西要小於東、南要小於北')
  if (e - w > MAX_BBOX_DEG || n - s > MAX_BBOX_DEG) return fail('範圍太大：請放大地圖再編輯')
  return [w, s, e, n]
}

/** 從建物解除坐落於的地標清單（0061；0080 起由通用的改基本資料 PUT /api/edit/features/:id 帶）：[{ id, baseVersion }]，最多 500 筆、不重複；沒帶＝空 */
export function parseUnlink(v: unknown): VersionedId[] | Problem {
  if (v === undefined || v === null) return []
  if (!Array.isArray(v) || v.length > 500) return fail('要解除的地標清單格式不正確')
  const out: VersionedId[] = []
  for (const x of v) {
    const o = (x ?? {}) as Record<string, unknown>
    if (!Number.isSafeInteger(o.id) || (o.id as number) <= 0) return fail('要解除的地標編號不正確')
    const bv = parseBaseVersion(o.baseVersion)
    if (isProblem(bv)) return { error: '地標 #' + o.id + '：' + bv.error }
    if (out.some((u) => u.id === o.id)) return fail('地標 #' + o.id + ' 列了兩次')
    out.push({ id: o.id as number, baseVersion: bv })
  }
  return out
}

export function parseBaseVersion(v: unknown): number | Problem {
  return Number.isInteger(v) && (v as number) > 0 ? (v as number) : fail('缺少 baseVersion（編輯前讀到的版本號）；請重新載入後再編輯')
}


// ---------------------------------------------------------------- PostgreSQL

// 去掉高程：帶 Z 值的 GeoJSON 會違反 core.geom 的二維檢查，編輯者看到看不懂的錯誤
export const GEOM_IN = (p: string) => `ST_Transform(ST_SetSRID(ST_Force2D(ST_GeomFromGeoJSON(${p})), 4326), 3826)`

const camel = (s: string) => s.replace(/_([a-z])/g, (_, c: string) => c.toUpperCase())

export function toFeature(r: Record<string, unknown>): Feature {
  const { geojson, ...rest } = r
  const properties: Record<string, unknown> = {}
  for (const [k, v] of Object.entries(rest)) properties[camel(k)] = v
  properties.id = Number(rest.id)
  for (const k of ['buildingId', 'geomId', 'featureId', 'locatedIn']) if (properties[k] != null) properties[k] = Number(properties[k])
  if (typeof properties.extraTypes === 'string') properties.extraTypes = (properties.extraTypes as string).split(',')
  else if ('extraTypes' in properties) properties.extraTypes = []
  return { type: 'Feature', id: Number(rest.id), geometry: geojson ? (JSON.parse(geojson as string) as Geometry) : null, properties }
}

export class PgEditRepo implements EditRepo {
  constructor(private readonly pool: pg.Pool) {}

  /** 以編輯者身分在一個交易內執行；觸發器的錯誤轉成 EditError */
  private async tx<T>(actor: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      // 0120：操作者＋依他有沒有 view_r 設定看得到機敏的範圍（core.set_actor）
      await c.query('SELECT core.set_actor($1)', [actor])
      const r = await fn(c)
      await c.query('COMMIT')
      return r
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      throw toEditError(e)
    } finally {
      c.release()
    }
  }

  // ---------------------------------------------------------------- 關係樹（0061）

  // 讀取帶操作者（0120）：看不到的機敏圖徵回 null、清單裡的機敏拿掉（資料庫的外殼做）
  async relations(id: number, actor?: string): Promise<Relations | null> {
    const { rows } = await readAs(this.pool, actor, 'SELECT edit.feature_relations($1) AS r', [id])
    return (rows[0]?.r as Relations | null) ?? null
  }

  async shapes(id: number, actor?: string): Promise<Shape[] | null> {
    const { rows } = await readAs(this.pool, actor, 'SELECT edit.feature_shapes($1) AS s', [id])
    return (rows[0]?.s as Shape[] | null) ?? null
  }

  async locate(id: number, actor?: string): Promise<Located | null> {
    const { rows } = await readAs(this.pool, actor, 'SELECT edit.locate_feature($1) AS f', [id])
    return (rows[0]?.f as Located | null) ?? null
  }

  async setGroup(actor: string, child: number, parent: number, on: boolean, self: number, selfBase: number): Promise<void> {
    await this.tx(actor, (c) => c.query('SELECT edit.set_group($1, $2, $3, $4, $5)', [child, parent, on, self, selfBase]))
  }

  async markDuplicate(actor: string, id: number, baseVersion: number, keepId: number): Promise<void> {
    await this.tx(actor, (c) => c.query('SELECT edit.mark_duplicate($1, $2, $3)', [id, baseVersion, keepId]))
  }

  async unmarkDuplicate(actor: string, id: number, baseVersion: number): Promise<void> {
    await this.tx(actor, (c) => c.query('SELECT edit.unmark_duplicate($1, $2)', [id, baseVersion]))
  }

  async activeParts(id: number, actor?: string): Promise<{ id: number; name: string | null }[]> {
    const { rows } = await readAs(this.pool, actor, 'SELECT id, name FROM edit.active_parts_of($1)', [id])
    return rows.map((r) => ({ id: Number(r.id), name: r.name }))
  }

  async closeWithParts(actor: string, id: number, baseVersion: number, partIds: number[]): Promise<void> {
    await this.tx(actor, (c) => c.query('SELECT edit.close_with_parts($1, $2, $3::bigint[])', [id, baseVersion, partIds]))
  }

  async options(): Promise<EditOptions> {
    const { rows } = await this.pool.query('SELECT edit.options() AS o')
    return rows[0].o as EditOptions
  }

}

/** 資料庫錯誤 → 給編輯者的訊息。觸發器（RAISE EXCEPTION，P0001）與資料檢查（23xxx）的訊息是寫給人看的，原樣轉出 */
export function toEditError(e: unknown): unknown {
  if (e instanceof EditError) return e
  const err = e as { code?: string; message?: string }
  if (err?.code === 'P0001' && err.message) {
    return new EditError(err.message, err.message.includes('已被其他人修改') ? 409 : 422)
  }
  if (err?.code?.startsWith('23') && err.message) return new EditError(`資料不符合規則：${err.message}`, 422)
  if (err?.code === '22P02' || err?.code === '22007' || err?.code === '22008') return new EditError(`格式不正確：${err.message}`, 400)
  // 兩個人同時改到相關的資料（例如一人改建物、一人改坐落在裡面的地標），資料庫擋下其中一個
  if (err?.code === '40P01' || err?.code === '40001') return new EditError('同時有人在改相關的資料，請重新載入後再試', 409)
  return e
}
