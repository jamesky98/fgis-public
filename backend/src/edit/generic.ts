// 通用編輯（全面整合 U2；決策紀錄第 34 條）：資料庫的 edit.feature（每筆一列）、edit.shape（每個形狀一列）、edit.remove_shape（0074、0075）。
// 新增的圖層（界線、控制點、管線…）先用；水系（U4a）、沒有幾何的（U4b）、建物（U5）已搬過來，地標、區塊 U6 搬（edit.generic_ready）。
// 規則都在資料庫（角色數量、主分類不換主要分類、結束時的狀態與檢查）；這裡只檢查輸入的形狀，錯誤訊息照資料庫的。
import type pg from 'pg'
import { editTx, previewDraft } from '../review/review.js'
import { readAs } from '../sensScope.js'
import {
  checkPath, checkRings, CODE_RE, EditError, fail, GEOM_IN, inRange, isProblem, MAX_VERTICES, optDate, optPrec, str, toEditError, toFeature,
  type BBox, type DatePrec, type Feature, type Geometry, type Problem, type VersionedId,
} from './edit.js'

/** 形狀是點、線還是面（edit.shape 的 dim） */
export type Dim = 'point' | 'line' | 'area'
/** 角色 → 點線面（ref.geom_role 的 allowed_types） */
export const ROLE_DIM: Record<string, Dim> = {
  anchor: 'point', entrance: 'point', centerline: 'line', surface: 'area', site: 'area', footprint: 'area',
}

/**
 * 基本資料與分類（所有種類都一樣，0064）；shapeZoom：undefined＝不改、null＝依寬度自動算。
 * locatedIn：坐落於哪一棟建物（建物的圖徵 id，0082）；undefined＝不改、null＝解除（新增時＝沒有）。
 * nameEn：英文名稱（0107，決策紀錄第 40 條）；undefined＝不改（舊的編輯頁不送）、null＝清掉
 */
export type FeatureInput = {
  name: string | null
  shortName: string | null
  typeCode: string
  extraTypes: string[]
  status: string
  existFrom: string | null
  existFromPrec: DatePrec | null
  existTo: string | null
  existToPrec: DatePrec | null
  shapeZoom?: number | null
  locatedIn?: number | null
  nameEn?: string | null
}
/**
 * 新增一筆：帶第一個形狀；或沒有幾何（0078，原 /api/edit/bare）——不帶形狀，child＝同時以 Group 收這一筆
 * （關係的「新增沒有形狀的上級」，帶它的版本號）。
 * linked：新畫的形狀吸附到相鄰形狀的邊上時，那些形狀在邊上加的頂點（0080 起，建物原本就有；同一個交易內存）
 */
export type FeatureCreate = FeatureInput & (
  | { noGeom: false; role: string; geometry: Geometry; linked: LinkedGenericShape[] }
  | { noGeom: true; child: { id: number; version: number } | null }
)
/** 給一筆加一個形狀；linked 同新增 */
export type ShapeAdd = { role: string; geometry: Geometry; asShape: boolean | null; linked: LinkedGenericShape[] }
/** 一起改的相鄰形狀（共端點一起移動、或吸附到邊上加的頂點）：同一個圖層、或後台設定成連動的圖層（0079） */
export type LinkedGenericShape = { id: number; featureId: number; baseVersion: number; geometry: Geometry }
/** 改一個形狀：baseVersion 是形狀的版本號；asShape：undefined＝不改（只有中心線能標單線） */
export type ShapeUpdate = { featureId: number; baseVersion: number; geometry: Geometry; asShape?: boolean; linked: LinkedGenericShape[] }

/** 讀圖層的結果；truncated：超過一次能畫的上限、只給了靠近中心的那些的圖層與總數（0143） */
export type ShapeList = { features: Feature[]; truncated: { layer: string; total: number }[] }
/** 每個圖層一次最多幾個形狀（瀏覽器畫得動的量） */
export const MAX_SHAPES = 5000

export interface GenericRepo {
  /** 幾個圖層在範圍內的形狀，一次讀完（layers＝圖層代碼，edit.shape 的 layer）；同一個圖層裡依形狀編號、畫它的那筆在前 */
  // actor（0120）：以操作者身分讀，沒有 view_r 時看不到機敏的（edit.shape、edit.feature 的過濾外殼）
  listShapes(layers: string[], bbox: BBox, includeInactive: boolean, actor?: string): Promise<ShapeList>
  getShape(id: number, featureId: number, actor?: string): Promise<Feature | null>
  /** 一筆的屬性（沒有形狀；geometry 是 null） */
  getFeature(id: number, actor?: string): Promise<Feature | null>
  createFeature(actor: string, input: FeatureCreate): Promise<number>
  /** unlink：從這一筆解除「坐落於」的地標（0061，記成否決；按儲存時一起存，各帶那一筆地標的版本號；0080 由建物搬過來） */
  updateFeature(actor: string, id: number, baseVersion: number, input: FeatureInput, unlink?: VersionedId[]): Promise<void>
  /** 刪除＝改成這個主要分類結束時的狀態（地標歇業、其他已消失）；以修改狀態送出、比對版本號 */
  removeFeature(actor: string, id: number, baseVersion: number): Promise<void>
  /** 回傳新形狀的 id；baseVersion 是圖徵的版本號 */
  addShape(actor: string, featureId: number, baseVersion: number, input: ShapeAdd): Promise<number>
  updateShape(actor: string, id: number, input: ShapeUpdate): Promise<void>
  /** 拿掉一個形狀（連結拿掉、形狀保留為歷史；最後一個不能拿掉）：圖徵與形狀的版本號都比對 */
  removeShape(actor: string, featureId: number, baseVersion: number, id: number, geomVersion: number): Promise<void>
  // ---- 形狀操作（全面整合 U3，0076）：依點線面，不依種類
  /** 截斷線：斷點之後那段變成新的一筆；baseVersion 是形狀的版本號。回傳新的一筆的 id */
  cutShape(actor: string, featureId: number, id: number, baseVersion: number, keep: Geometry, take: Geometry): Promise<number>
  /** 接合兩條線（端點接在一起）：不同筆＝Merge（後選那筆改為已合併） */
  joinShapes(actor: string, id: number, j: ShapeJoin): Promise<void>
  /** 合併面（merge，要相接）或併成多塊（collect，要分開）：版本號是兩筆圖徵的。回傳搬過來的坐落於筆數 */
  pairShapes(actor: string, mode: 'merge' | 'collect', id: number, p: ShapePair): Promise<number>
  /** 拆開：選的段（塊）變成新的一筆；回傳新的一筆的 id */
  splitShapes(actor: string, featureId: number, baseVersion: number, take: ShapeSplitTake[]): Promise<number>
  // ---- 切路口（0088，T2b；決策紀錄第 36 條）：先預覽再確認
  /**
   * 在交會點（經緯度）切路口。expect＝null：預覽（切了、讀出來、ROLLBACK，不留資料）；
   * 給預覽看到的道路與路口面：確認（切出來的不一樣就擋，請重新預覽）
   */
  cutJunction(actor: string, at: [number, number], expect: JunctionExpect | null): Promise<JunctionInfo>
}
/** 確認切路口時送回預覽看到的：連結的道路、路口面 */
export type JunctionExpect = { roads: number[]; face: Geometry }
/** 切出來（或預覽）的路口：路口面（經緯度）、連結它的道路 */
export type JunctionInfo = {
  id: number; name: string | null; version: number; geomId: number; area: number; face: Geometry
  roads: { id: number; name: string | null; typeName: string | null }[]
}
/** 接合：這條（featureId、baseVersion 是形狀的）＋另一條；keepBaseVersion、dropBaseVersion 是兩筆圖徵的（同一筆時相同） */
export type ShapeJoin = {
  featureId: number; baseVersion: number; otherId: number; otherFeatureId: number; otherVersion: number
  geometry: Geometry; keepBaseVersion: number; dropBaseVersion: number
}
/** 合併面、併成多塊：這一筆的這個形狀（baseVersion 是圖徵的）＋另一筆的那個形狀（otherVersion 是那一筆圖徵的） */
export type ShapePair = { featureId: number; baseVersion: number; otherId: number; otherFeatureId: number; otherVersion: number }
/** 拆開：要拆出去的段（塊），1 起算；geometry＝先在頂點切斷過的整個形狀 */
export type ShapeSplitTake = { geomId: number; version: number; parts: number[]; geometry?: Geometry }

// ---------------------------------------------------------------- 輸入檢查

export const LAYER_RE = /^[a-z][a-z0-9_]{1,29}$/

/** 兩個編輯圖層之間共端點連動嗎（同一個圖層一律是；不同的看 edit.layer_links()，0079，順序不拘） */
export function layerLinked(links: readonly (readonly [string, string])[], a: string, b: string): boolean {
  return a === b || links.some(([x, y]) => (x === a && y === b) || (x === b && y === a))
}
const DIM_WHAT: Record<Dim, string> = { point: '點', line: '線', area: '面' }

/** 依幾何型別判斷點線面並檢查坐標（地圖的範圍、頂點上限）；dim 給了就要相符 */
export function parseShapeGeometry(g: unknown, dim?: Dim): Geometry | Problem {
  if (typeof g !== 'object' || g === null) return fail('缺少形狀')
  const { type, coordinates } = g as { type?: unknown; coordinates?: unknown }
  const got: Dim | null = type === 'Point' ? 'point' : type === 'LineString' || type === 'MultiLineString' ? 'line'
    : type === 'Polygon' || type === 'MultiPolygon' ? 'area' : null
  if (!got) return fail('形狀必須是點、線或面')
  if (dim && got !== dim) return fail(`形狀必須是${DIM_WHAT[dim]}`)
  if (got === 'point') {
    if (!inRange(coordinates)) return fail('點的坐標超出地圖的範圍（經度 ±180、緯度 ±85）')
    return { type: 'Point', coordinates: [coordinates[0], coordinates[1]] } as Geometry
  }
  const count = { n: 0 }
  const ok = type === 'LineString' ? checkPath(coordinates, count)
    : type === 'Polygon' ? checkRings(coordinates, count)
    : Array.isArray(coordinates) && coordinates.length > 0
      && coordinates.every((p) => (type === 'MultiLineString' ? checkPath(p, count) : checkRings(p, count)))
  if (!ok) return fail(`${DIM_WHAT[got]}的坐標不正確或超出地圖的範圍${got === 'line' ? '（每一段至少兩個點）' : ''}`)
  if (count.n > MAX_VERTICES) return fail(`形狀的頂點太多（${count.n} 個，上限 ${MAX_VERTICES}）`)
  return { type, coordinates } as Geometry
}

/** 角色要是已知的（實際允許哪些角色由資料庫依分類判斷） */
export function parseRole(v: unknown): string | Problem {
  return typeof v === 'string' && v in ROLE_DIM ? v : fail('形狀的角色不正確')
}

export function parseFeatureInput(b: Record<string, unknown>): FeatureInput | Problem {
  const fields = {
    name: str(b.name), shortName: str(b.shortName, 50),
    existFrom: optDate(b.existFrom, '開始'), existFromPrec: optPrec(b.existFromPrec),
    existTo: optDate(b.existTo, '結束'), existToPrec: optPrec(b.existToPrec),
  }
  for (const v of Object.values(fields)) if (isProblem(v)) return v
  if (typeof b.typeCode !== 'string' || !CODE_RE.test(b.typeCode)) return fail('請選擇主分類')
  const extra = b.extraTypes ?? []
  if (!Array.isArray(extra) || extra.length > 20 || !extra.every((c) => typeof c === 'string' && CODE_RE.test(c))) {
    return fail('次要分類格式不正確')
  }
  const status = b.status ?? 'active'
  if (typeof status !== 'string' || !/^[a-z_]{1,30}$/.test(status)) return fail('狀態格式不正確')
  const out: FeatureInput = {
    ...(fields as Pick<FeatureInput, 'name' | 'shortName' | 'existFrom' | 'existFromPrec' | 'existTo' | 'existToPrec'>),
    typeCode: b.typeCode, extraTypes: extra as string[], status,
  }
  if (b.shapeZoom !== undefined) {
    // 0 不能當成「沒填」：null 才是改回自動（CLAUDE.md 第二節）
    if (b.shapeZoom !== null && !(Number.isInteger(b.shapeZoom) && (b.shapeZoom as number) >= 10 && (b.shapeZoom as number) <= 22)) {
      return fail('換成面的級別要在 z10～z22 之間（空白＝依寬度自動算）')
    }
    out.shapeZoom = b.shapeZoom as number | null
  }
  if (b.nameEn !== undefined) {
    // 前後空白由資料庫去掉、空白＝沒有（edit.trg_feature，0107）
    const v = str(b.nameEn)
    if (isProblem(v)) return v
    out.nameEn = v
  }
  if (b.locatedIn !== undefined) {
    // null＝解除；0 不是「沒填」（CLAUDE.md 第二節）。規則（要是使用中的建物、與區塊擇一）在資料庫
    if (b.locatedIn !== null && !posInt(b.locatedIn)) return fail('坐落於的建物編號不正確')
    out.locatedIn = b.locatedIn as number | null
  }
  return out
}

export function parseFeatureCreate(b: Record<string, unknown>): FeatureCreate | Problem {
  const input = parseFeatureInput(b)
  if (isProblem(input)) return input
  if (b.noGeom === true) {
    // 名稱必填、不能是建物由資料庫擋（edit.trg_feature，0078）
    if (b.role !== undefined || b.geometry !== undefined) return fail('沒有幾何的圖徵不能帶形狀')
    if (b.childId === undefined || b.childId === null) return { ...input, noGeom: true, child: null }
    if (!posInt(b.childId)) return fail('子圖徵編號不正確')
    if (!posInt(b.childVersion)) return fail('缺少子圖徵的版本號（請重新載入）')
    return { ...input, noGeom: true, child: { id: b.childId, version: b.childVersion } }
  }
  const role = parseRole(b.role)
  if (isProblem(role)) return role
  const geometry = parseShapeGeometry(b.geometry, ROLE_DIM[role])
  if (isProblem(geometry)) return geometry
  const linked = parseLinkedShapes(b.linked, null)
  if (isProblem(linked)) return linked
  return { ...input, noGeom: false, role, geometry, linked }
}

export function parseShapeAdd(b: Record<string, unknown>): ShapeAdd | Problem {
  const role = parseRole(b.role)
  if (isProblem(role)) return role
  const geometry = parseShapeGeometry(b.geometry, ROLE_DIM[role])
  if (isProblem(geometry)) return geometry
  if (b.asShape !== undefined && typeof b.asShape !== 'boolean') return fail('單線標記格式不正確')
  const linked = parseLinkedShapes(b.linked, null)
  if (isProblem(linked)) return linked
  // 沒帶＝null：由資料庫依分類的顯示設定決定要不要預設單線（0077 edit.default_single）
  return { role, geometry, asShape: b.asShape === undefined || b.asShape === null ? null : b.asShape, linked }
}

const posInt = (v: unknown): v is number => Number.isSafeInteger(v) && (v as number) > 0

/** 一起改的相鄰形狀：最多 50 個、不重複、不含這個形狀自己（self：「圖徵:形狀」；新增時 null） */
export function parseLinkedShapes(v: unknown, self: string | null): LinkedGenericShape[] | Problem {
  const raw = v ?? []
  if (!Array.isArray(raw) || raw.length > 50) return fail('一起修改的相鄰形狀最多 50 個')
  const seen = new Set<string>(self ? [self] : [])
  const linked: LinkedGenericShape[] = []
  for (const x of raw as Record<string, unknown>[]) {
    if (!posInt(x?.id) || !posInt(x?.featureId) || !posInt(x?.baseVersion)) return fail('相鄰形狀的 id、所屬圖徵或版本號不正確')
    const key = `${x.featureId}:${x.id}`
    if (seen.has(key)) return fail('相鄰形狀重複，或包含這個形狀自己')
    seen.add(key)
    const g = parseShapeGeometry(x.geometry)
    if (isProblem(g)) return g
    linked.push({ id: x.id, featureId: x.featureId, baseVersion: x.baseVersion, geometry: g })
  }
  return linked
}

export function parseShapeUpdate(b: Record<string, unknown>, selfId: number): ShapeUpdate | Problem {
  if (!posInt(b.featureId)) return fail('缺少形狀所屬的圖徵（featureId）')
  if (!posInt(b.baseVersion)) return fail('缺少 baseVersion（編輯前讀到的版本號）；請重新載入後再編輯')
  const geometry = parseShapeGeometry(b.geometry)
  if (isProblem(geometry)) return geometry
  if (b.asShape !== undefined && typeof b.asShape !== 'boolean') return fail('單線標記格式不正確')
  const linked = parseLinkedShapes(b.linked, `${b.featureId}:${selfId}`)
  if (isProblem(linked)) return linked
  const out: ShapeUpdate = { featureId: b.featureId, baseVersion: b.baseVersion, geometry, linked }
  if (b.asShape !== undefined) out.asShape = b.asShape as boolean
  return out
}

export function parseShapeJoin(b: Record<string, unknown>): ShapeJoin | Problem {
  for (const k of ['featureId', 'baseVersion', 'otherId', 'otherFeatureId', 'otherVersion', 'keepBaseVersion', 'dropBaseVersion']) {
    if (!posInt(b[k])) return fail(`缺少 ${k}（形狀、圖徵的編號與版本號）；請重新載入後再接合`)
  }
  const geometry = parseShapeGeometry(b.geometry, 'line')
  if (isProblem(geometry)) return geometry
  return {
    featureId: b.featureId as number, baseVersion: b.baseVersion as number, otherId: b.otherId as number, otherFeatureId: b.otherFeatureId as number,
    otherVersion: b.otherVersion as number, geometry, keepBaseVersion: b.keepBaseVersion as number, dropBaseVersion: b.dropBaseVersion as number,
  }
}

export function parseShapePair(b: Record<string, unknown>): ShapePair | Problem {
  for (const k of ['featureId', 'baseVersion', 'otherId', 'otherFeatureId', 'otherVersion']) {
    if (!posInt(b[k])) return fail(`缺少 ${k}（形狀、圖徵的編號與版本號）；請重新載入後再操作`)
  }
  return { featureId: b.featureId as number, baseVersion: b.baseVersion as number, otherId: b.otherId as number,
    otherFeatureId: b.otherFeatureId as number, otherVersion: b.otherVersion as number }
}

/** 拆開：最多 50 個形狀；段（塊）編號 1 起算、不重複（同 edit.ts 的 parseSplit，形狀依型別判斷線或面） */
export function parseShapeSplit(v: unknown): ShapeSplitTake[] | Problem {
  if (!Array.isArray(v) || v.length === 0) return fail('請在地圖上點要拆出去的線段或面塊')
  if (v.length > 50) return fail('一次最多拆 50 個形狀')
  const out: ShapeSplitTake[] = []
  for (const x of v as Record<string, unknown>[]) {
    if (!posInt(x?.geomId)) return fail('要拆的形狀 id 不正確')
    if (!posInt(x?.version)) return fail('缺少形狀的版本號；請重新載入後再拆')
    const parts = x.parts
    if (!Array.isArray(parts) || parts.length === 0 || parts.length > 1000
        || !parts.every((p) => Number.isSafeInteger(p) && (p as number) >= 1) || new Set(parts).size !== parts.length) {
      return fail('要拆出去的段（塊）編號不正確')
    }
    const item: ShapeSplitTake = { geomId: x.geomId, version: x.version, parts: parts as number[] }
    if (x.geometry !== undefined && x.geometry !== null) {
      const g = parseShapeGeometry(x.geometry)
      if (isProblem(g)) return g
      item.geometry = g
    }
    out.push(item)
  }
  return out
}

// ---------------------------------------------------------------- PostgreSQL

export const FEATURE_COLS = `id, name, short_name, type_code, extra_types, main_code, status, no_geom,
  exist_from::text AS exist_from, exist_from_prec, exist_to::text AS exist_to, exist_to_prec,
  shape_zoom, shape_zoom_auto, shape_width_m, generic, n_shapes, n_members, end_status, version, updated_at, updated_by,
  located_in, located_review, name_en`
// drawn、shared_with（0087、0088）：共用的路口面在路口底下 drawn；shared_with 是連結它的其他圖徵（編輯頁的重疊清單列出道路）
export const SHAPE_COLS = `id, feature_id, role, as_shape, own_type, type_code, layer, dim, parts, name, status, shared_by,
  source_code, method_code, version, feature_version, updated_at, updated_by, drawn, shared_with`

export class PgGenericRepo implements GenericRepo {
  constructor(private readonly pool: pg.Pool) {}

  /** 以編輯者身分在一個交易內執行；觸發器的錯誤轉成 EditError（同 PgEditRepo） */
  // 0137：審查流程打開時記成待審的操作、不寫入（review/review.ts）
  private tx<T>(actor: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
    return editTx(this.pool, actor, fn)
  }

  // 0143：先由 edit.shapes_in_view 挑好要畫哪些（便宜），再用編號接 edit.shape 讀其他欄位。
  // 圖層用挑的時候算好的（view 的 layer 每一列都要呼叫函式）
  async listShapes(layers: string[], [w, s, e, n]: BBox, includeInactive: boolean, actor?: string): Promise<ShapeList> {
    const { rows } = await readAs<Record<string, unknown> & { layer: string; layer_total: number }>(
      this.pool,
      actor,
      `SELECT ${SHAPE_COLS.replace(' layer,', ' k.in_layer AS layer,')}, ST_AsGeoJSON(geom, 9) AS geojson, k.layer_total
       FROM edit.shapes_in_view($1::text[], $2, $3, $4, $5, $6, $7) k
       JOIN edit.shape ON id = k.shape_id AND feature_id = k.of_feature
       ORDER BY k.in_layer, id, drawn DESC, feature_id`, // 0087：共用的路口面先列畫它的那筆（路口）；編輯頁同一個形狀留第一列，點到選路口
      [layers, w, s, e, n, includeInactive, MAX_SHAPES],
    )
    const totals = new Map<string, number>()
    const features = rows.map(({ layer_total, ...r }) => {
      if (layer_total > MAX_SHAPES) totals.set(r.layer as string, layer_total)
      return toFeature(r)
    })
    return { features, truncated: [...totals].map(([layer, total]) => ({ layer, total })) }
  }

  async getShape(id: number, featureId: number, actor?: string): Promise<Feature | null> {
    const { rows } = await readAs(
      this.pool,
      actor,
      `SELECT ${SHAPE_COLS}, ST_AsGeoJSON(geom, 9) AS geojson FROM edit.shape WHERE id = $1 AND feature_id = $2`,
      [id, featureId],
    )
    return rows[0] ? toFeature(rows[0]) : null
  }

  async getFeature(id: number, actor?: string): Promise<Feature | null> {
    const { rows } = await readAs(this.pool, actor, `SELECT ${FEATURE_COLS} FROM edit.feature WHERE id = $1`, [id])
    return rows[0] ? toFeature(rows[0]) : null
  }

  private featureParams(i: FeatureInput): unknown[] {
    return [i.name, i.shortName, i.typeCode, i.extraTypes.join(','), i.status, i.existFrom, i.existFromPrec, i.existTo, i.existToPrec]
  }

  async createFeature(actor: string, i: FeatureCreate): Promise<number> {
    return this.tx(actor, async (c) => {
      const { rows } = await c.query(
        `INSERT INTO edit.feature (name, short_name, type_code, extra_types, status, exist_from, exist_from_prec, exist_to, exist_to_prec,
           new_role, new_geom, no_geom, located_in, name_en)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, ${GEOM_IN('$11')}, $12, $13, $14) RETURNING id`,
        [...this.featureParams(i), i.noGeom ? null : i.role, i.noGeom ? null : JSON.stringify(i.geometry), i.noGeom, i.locatedIn ?? null,
          i.nameEn ?? null],
      )
      const id = Number(rows[0].id)
      // 沒有幾何、同時收一個子圖徵（0078，原 edit.create_bare 的 p_child）：同一個交易，比對子圖徵的版本號
      if (i.noGeom && i.child) await c.query('SELECT edit.set_group($1, $2, true, $1, $3)', [i.child.id, id, i.child.version])
      // 新畫的形狀吸附到相鄰形狀的邊上加的頂點（0080）：新的這筆只有一個形狀，以它的圖層判斷能不能一起改
      if (!i.noGeom && i.linked.length) {
        const { rows: s } = await c.query('SELECT layer FROM edit.shape WHERE feature_id = $1 LIMIT 1', [id])
        await this.writeLinked(c, s[0]?.layer ?? null, i.linked)
      }
      return id
    })
  }

  /**
   * 一起改的相鄰形狀能不能改：同一個圖層一律可以（使用者 2026-11-03），不同圖層要後台「圖層」分頁打開那一對（core.layer_link，0079）
   */
  private async checkLinkedLayers(c: pg.PoolClient, own: string | null, linked: LinkedGenericShape[]): Promise<void> {
    if (!linked.length) return
    const { rows } = await c.query(
      `SELECT x.id, x.feature_id, s.layer FROM unnest($1::bigint[], $2::bigint[]) AS x (id, feature_id)
       LEFT JOIN edit.shape s ON s.id = x.id AND s.feature_id = x.feature_id`,
      [linked.map((l) => l.id), linked.map((l) => l.featureId)],
    )
    const layerOf = new Map(rows.map((r) => [`${r.feature_id}:${r.id}`, r.layer as string | null]))
    const other = linked.map((l) => layerOf.get(`${l.featureId}:${l.id}`) ?? null)
    if (other.some((x) => x === null)) throw new EditError('找不到一起修改的相鄰形狀（可能已拿掉，或圖徵已被合併）', 404)
    if (other.some((x) => x !== own)) {
      const { rows: lk } = await c.query(`SELECT edit.layer_links() AS links`)
      if (!own || !other.every((x) => layerLinked(lk[0].links as [string, string][], own, x!))) {
        throw new EditError('只能和同一個圖層、或後台設定成連動的圖層的形狀一起修改共端點', 400)
      }
    }
  }
  /** 相鄰形狀只改形狀（版本號各自比對，別人剛改過就整批不存）；依形狀 id 順序寫（鎖的順序一致，不會互卡） */
  private async writeLinked(c: pg.PoolClient, own: string | null, linked: LinkedGenericShape[]): Promise<void> {
    await this.checkLinkedLayers(c, own, linked)
    for (const l of [...linked].sort((a, b) => a.id - b.id || a.featureId - b.featureId)) {
      const r = await c.query(`UPDATE edit.shape SET geom = ${GEOM_IN('$1')}, base_version = $2 WHERE id = $3 AND feature_id = $4`,
        [JSON.stringify(l.geometry), l.baseVersion, l.id, l.featureId])
      if (r.rowCount === 0) throw new EditError('找不到一起修改的相鄰形狀（可能已拿掉，或圖徵已被合併）', 404)
    }
  }

  async updateFeature(actor: string, id: number, baseVersion: number, i: FeatureInput, unlink: VersionedId[] = []): Promise<void> {
    await this.tx(actor, async (c) => {
      const r = await c.query(
        `UPDATE edit.feature SET name = $1, short_name = $2, type_code = $3, extra_types = $4, status = $5, exist_from = $6,
           exist_from_prec = $7, exist_to = $8, exist_to_prec = $9,
           shape_zoom = CASE WHEN $10 THEN $11::smallint ELSE shape_zoom END, base_version = $12,
           located_in = CASE WHEN $14 THEN $15::bigint ELSE located_in END,
           name_en = CASE WHEN $16 THEN $17::text ELSE name_en END
         WHERE id = $13`,
        [...this.featureParams(i), i.shapeZoom !== undefined, i.shapeZoom ?? null, baseVersion, id, i.locatedIn !== undefined, i.locatedIn ?? null,
          i.nameEn !== undefined, i.nameEn ?? null],
      )
      if (r.rowCount === 0) throw new EditError('找不到這筆資料（可能已被合併）', 404)
      // 0061：從這一筆解除坐落於的地標（依 id 順序；任何一筆被別人改過就整批不存）
      for (const u of [...unlink].sort((a, b) => a.id - b.id)) {
        await c.query('SELECT edit.reject_occupant($1, $2, $3)', [id, u.id, u.baseVersion])
      }
    })
  }

  async removeFeature(actor: string, id: number, baseVersion: number): Promise<void> {
    await this.tx(actor, async (c) => {
      const cur = await c.query(`SELECT status, end_status FROM edit.feature WHERE id = $1`, [id])
      if (!cur.rows[0]) throw new EditError('找不到這筆資料（可能已被合併）', 404)
      if (cur.rows[0].status !== 'active') throw new EditError('這一筆已經不是使用中，不能再刪除；要改狀態請用修改', 422)
      await c.query(`UPDATE edit.feature SET status = $2, base_version = $3 WHERE id = $1`, [id, cur.rows[0].end_status, baseVersion])
    })
  }

  async addShape(actor: string, featureId: number, baseVersion: number, i: ShapeAdd): Promise<number> {
    return this.tx(actor, async (c) => {
      const { rows } = await c.query(
        `INSERT INTO edit.shape (feature_id, feature_base_version, role, geom, as_shape)
         VALUES ($1, $2, $3, ${GEOM_IN('$4')}, $5) RETURNING id, layer`,
        [featureId, baseVersion, i.role, JSON.stringify(i.geometry), i.asShape],
      )
      await this.writeLinked(c, rows[0].layer ?? null, i.linked)
      return Number(rows[0].id)
    })
  }

  async updateShape(actor: string, id: number, u: ShapeUpdate): Promise<void> {
    await this.tx(actor, async (c) => {
      // 連動：同一個圖層內一律可以（使用者 2026-11-03）；不同圖層要後台「圖層」分頁打開那一對（core.layer_link，0079）
      const { rows } = await c.query('SELECT layer FROM edit.shape WHERE id = $1 AND feature_id = $2', [id, u.featureId])
      if (!rows[0]) throw new EditError('找不到這個形狀（可能已拿掉，或圖徵已被合併）', 404)
      await this.checkLinkedLayers(c, rows[0].layer as string, u.linked)
      // 依形狀 id 順序寫（兩人同時改到同一組相鄰形狀時，鎖的順序一致，不會互卡）
      const jobs = [{ main: true, id, featureId: u.featureId, baseVersion: u.baseVersion, geometry: u.geometry },
        ...u.linked.map((l) => ({ main: false, ...l }))].sort((a, b) => a.id - b.id || a.featureId - b.featureId)
      for (const j of jobs) {
        const r = await c.query(
          `UPDATE edit.shape SET geom = ${GEOM_IN('$1')}, base_version = $2, as_shape = CASE WHEN $3 THEN $4 ELSE as_shape END
           WHERE id = $5 AND feature_id = $6`,
          [JSON.stringify(j.geometry), j.baseVersion, j.main && u.asShape !== undefined, j.main ? u.asShape ?? false : false, j.id, j.featureId],
        )
        if (r.rowCount === 0) throw new EditError('找不到這個形狀（可能已拿掉，或圖徵已被合併）', 404)
      }
    })
  }

  async removeShape(actor: string, featureId: number, baseVersion: number, id: number, geomVersion: number): Promise<void> {
    await this.tx(actor, async (c) => {
      await c.query(`SELECT edit.remove_shape($1, $2, $3, $4)`, [featureId, baseVersion, id, geomVersion])
    })
  }

  async cutShape(actor: string, featureId: number, id: number, baseVersion: number, keep: Geometry, take: Geometry): Promise<number> {
    return this.tx(actor, async (c) => {
      const { rows } = await c.query(`SELECT edit.shape_cut($1, $2, $3, ${GEOM_IN('$4')}, ${GEOM_IN('$5')}) AS id`,
        [featureId, id, baseVersion, JSON.stringify(keep), JSON.stringify(take)])
      return Number(rows[0].id)
    })
  }

  async joinShapes(actor: string, id: number, j: ShapeJoin): Promise<void> {
    await this.tx(actor, async (c) => {
      await c.query(`SELECT edit.shape_join($1, $2, $3, $4, $5, $6, ${GEOM_IN('$7')}, $8, $9)`,
        [j.featureId, id, j.baseVersion, j.otherFeatureId, j.otherId, j.otherVersion, JSON.stringify(j.geometry), j.keepBaseVersion, j.dropBaseVersion])
    })
  }

  async pairShapes(actor: string, mode: 'merge' | 'collect', id: number, p: ShapePair): Promise<number> {
    return this.tx(actor, async (c) => {
      const fn = mode === 'merge' ? 'edit.shape_merge_area' : 'edit.shape_collect'
      const { rows } = await c.query(`SELECT ${fn}($1, $2, $3, $4, $5, $6) AS n`,
        [p.featureId, id, p.baseVersion, p.otherFeatureId, p.otherId, p.otherVersion])
      return Number(rows[0].n)
    })
  }

  async splitShapes(actor: string, featureId: number, baseVersion: number, take: ShapeSplitTake[]): Promise<number> {
    return this.tx(actor, async (c) => {
      const { rows } = await c.query(`SELECT edit.shape_split($1, $2, $3::jsonb) AS id`, [featureId, baseVersion, JSON.stringify(take)])
      return Number(rows[0].id)
    })
  }

  async cutJunction(actor: string, [lon, lat]: [number, number], expect: JunctionExpect | null): Promise<JunctionInfo> {
    const run = async (c: pg.PoolClient) => {
      const cut = await c.query(`SELECT edit.cut_junction($1, $2, $3::jsonb) AS id`, [lon, lat, expect ? JSON.stringify(expect) : null])
      // 讀要另一條語句：edit.junction_info 是 STABLE，和切路口寫在同一條語句時用的是語句開始時的快照，看不到剛切出來的路口
      // （2026-11-13 部署後實測：預覽回 500「Cannot read properties of null」）
      const { rows } = await c.query(`SELECT edit.junction_info($1) AS j`, [cut.rows[0].id])
      const j = rows[0]?.j as JunctionInfo | null
      if (!j) throw new EditError('切出路口後讀不到它（請回報）', 422)
      return { ...j, id: Number(j.id), geomId: Number(j.geomId), area: Number(j.area), roads: j.roads.map((r) => ({ ...r, id: Number(r.id) })) }
    }
    // 確認：照一般的存檔（審查流程打開時記成待審的操作）
    if (expect) return this.tx(actor, run)
    // 預覽：切了、讀出來就退回（規則只寫在資料庫，預覽和確認走同一支）；建立在自己的草稿上，不記操作（0137）
    const c = await this.pool.connect()
    try {
      return await previewDraft(c, actor, run)
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      throw toEditError(e)
    } finally {
      c.release()
    }
  }
}

/** 切路口的輸入：at＝交會點 [經度, 緯度]；確認時 expect＝預覽看到的道路與路口面 */
export function parseJunctionCut(b: Record<string, unknown>, confirm: boolean): { at: [number, number]; expect: JunctionExpect | null } | Problem {
  const at = b.at
  if (!inRange(at)) return fail('請在地圖上點道路的交會點（坐標不正確）')
  if (!confirm) return { at: [at[0], at[1]], expect: null }
  const e = b.expect
  if (typeof e !== 'object' || e === null) return fail('缺少預覽的結果：請先預覽再確認')
  const { roads, face } = e as { roads?: unknown; face?: unknown }
  if (!Array.isArray(roads) || roads.length < 2 || roads.length > 50 || !roads.every((x) => Number.isSafeInteger(x) && (x as number) > 0)) {
    return fail('預覽的道路清單不正確：請重新預覽')
  }
  const g = parseShapeGeometry(face, 'area')
  if (isProblem(g)) return fail('預覽的路口面不正確：請重新預覽')
  return { at: [at[0], at[1]], expect: { roads: roads as number[], face: g } }
}
