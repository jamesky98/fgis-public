// 定位檔的交換檔與存進系統的格式（開發期程第 4 項 3b2；決策紀錄第 35 條「存檔與交換檔」）。不碰瀏覽器，畫面在 GeorefPanel.vue。
// - 交換檔 .georef.json：格式名稱與版本、檔案資訊、像素坐標慣例、坐標系統、方法、控制點、建立者、更新時間（+08:00）。殘差不放（由控制點重算）。
// - 匯入時和這張影像比對分三級：SHA-256 相同直接用；不同但像素寬高相同要使用者確認；寬高不同擋下。
// - 這張影像已有控制點時問取代或合併；合併時匯入的點接在後面重新編號。
// 控制點的格式規則與資料庫 core.georef_points_problem（0098）相同；資料庫是最後一關，這裡先擋下壞掉的檔，不讓它進到控制點表。
// 3c3（0106）：向量檔也用同一種交換檔，kind＝vector；沒有像素寬高，改記讀入選項與各圖層名稱、筆數（vector），來源點是平面坐標（可以是負的）。
// 比對：SHA-256 相同、讀入的坐標系統也相同直接用；不同但圖層名稱與筆數相同要確認；都不同（或坐標系統不同）擋下。
import { t } from '@/shared/i18n'
import { isLocalSrid, isPlaneSrid, sridName } from '@/shared/map/localCoord'
import type { GeorefSaved, VectorFileMeta } from '@/shared/edit/api'
import type { AlignMethod, Gcp } from './georefTable'
import type { GeorefRecord, RefImage } from './refImageLoad'

export const EXCHANGE_FORMAT = 'fgis-georef'
export const EXCHANGE_VERSION = 1
/** 像素坐標慣例（GDAL）：寫進交換檔給人看，讀的時候要相同 */
export const PIXEL_CONVENTION = 'gdal'
// i18n-ok: 寫進交換檔的固定說明（檔案格式的一部分，不隨介面語言）
export const PIXEL_CONVENTION_NOTE = 'GDAL 像素坐標：左上角像素的左上角為 (0, 0)、第一個像素中心為 (0.5, 0.5)、y 向下；檔案原始像素格網（JPG 不套 EXIF 方向）'
const METHODS: AlignMethod[] = ['tps', 'affine', 'helmert', 'projective', 'file']
/** 向量檔的方法（0106） */
const VECTOR_METHODS: AlignMethod[] = ['pwaffine']
/** 向量檔交換檔的來源點慣例 */
export const PLANE_CONVENTION = 'plane'
// i18n-ok: 寫進交換檔的固定說明（檔案格式的一部分，不隨介面語言）
export const PLANE_CONVENTION_NOTE = '平面坐標：讀入時的本地坐標或轉成的當地平面坐標（臺灣 TWD97 TM2，其他地方 UTM）；col＝x、row＝y（y 向上），不是像素'
export const MAX_POINTS = 1000

export type ExchangeFileInfo = { name: string; size: number; sha256: string; width: number; height: number }
type ExchangeCommon = { format: typeof EXCHANGE_FORMAT; version: typeof EXCHANGE_VERSION; /** 目標坐標系統：EPSG:3826；F2 起也可以是 UTM、EPSG:3857 */ crs: string; method: AlignMethod; points: Gcp[]; createdBy: string; updatedAt: string }
export type ExchangeFile =
  | ExchangeCommon & { kind: 'image'; file: ExchangeFileInfo; pixelConvention: typeof PIXEL_CONVENTION; pixelConventionNote: string }
  | ExchangeCommon & { kind: 'vector'; file: { name: string; size: number; sha256: string }; vector: VectorFileMeta; sourceConvention: typeof PLANE_CONVENTION; sourceConventionNote: string }
/** 讀進來的交換檔（已檢查）：影像有像素寬高、向量檔有檔案資訊（另一個是 null） */
export type ParsedExchange = {
  kind: 'image' | 'vector'
  file: { name: string; size: number; sha256: string; width: number | null; height: number | null }
  vector: VectorFileMeta | null
  method: AlignMethod
  points: Gcp[]
  /** 目標點的平面坐標系統 */
  srid: number
  createdBy: string
  updatedAt: string
}

/** 台灣時間的 ISO 字串（+08:00） */
export function taipeiIso(d: Date): string {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Taipei', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
  }).formatToParts(d).map((p) => [p.type, p.value]))
  return `${parts.year}-${parts.month}-${parts.day}T${parts.hour}:${parts.minute}:${parts.second}+08:00`
}
/** 畫面上的時間（台灣時間，到分）：「2026/11/19 12:40」 */
export function displayTime(d: Date): string {
  return new Intl.DateTimeFormat('zh-TW', { timeZone: 'Asia/Taipei', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false }).format(d)
}

/** 只留控制點的已知欄位（交換檔、存檔都用這份） */
export function cleanPoint(p: Gcp): Gcp {
  const out: Gcp = { no: p.no, col: p.col, row: p.row, x: p.x, y: p.y, enabled: p.enabled, srcFrom: p.srcFrom, dstFrom: p.dstFrom }
  if (typeof p.note === 'string' && p.note) out.note = p.note
  return out
}

/** 控制點的格式問題（第一個）；沒有問題回 null。規則同資料庫 core.georef_points_problem */
export function pointsProblem(points: unknown, width: number | null, height: number | null): string | null {
  if (!Array.isArray(points)) return t('edit.georef.controlPointsMustArray')
  if (points.length > MAX_POINTS) return t('edit.georef.mostControlPoints', { MAX_POINTS })
  const seen = new Set<number>()
  const isNum = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v)
  const KEYS = new Set(['no', 'col', 'row', 'x', 'y', 'enabled', 'srcFrom', 'dstFrom', 'note'])
  for (let i = 0; i < points.length; i++) {
    const e = points[i] as Record<string, unknown>
    if (!e || typeof e !== 'object' || Array.isArray(e)) return t('edit.georef.pointNotObject', { i: i + 1 })
    if (!isNum(e.no) || !Number.isInteger(e.no) || e.no < 1 || e.no > 100000) return t('edit.georef.numberPointMustPositiveInteger', { i: i + 1 })
    const n = e.no
    if (seen.has(n)) return t('edit.georef.pointNumberDuplicated', { n })
    seen.add(n)
    if (!isNum(e.col) || !isNum(e.row)) return t('edit.georef.sourcePointColumnRowMust', { n })
    // 影像（有像素寬高）才檢查範圍；向量檔（寬高都是 null，0106）的來源點是平面坐標，可以是負的
    if ((width !== null || height !== null) && (e.col < 0 || e.row < 0 || (width !== null && e.col > width) || (height !== null && e.row > height))) {
      return t('edit.georef.sourcePointOutsideImage', { n, col: e.col, row: e.row })
    }
    const xNull = e.x === null || e.x === undefined
    const yNull = e.y === null || e.y === undefined
    if (!((isNum(e.x) && isNum(e.y)) || (xNull && yNull))) return t('edit.georef.targetXYMustBoth', { n })
    if (typeof e.enabled !== 'boolean') return t('edit.georef.useMustTrueFalse', { n })
    if (e.srcFrom !== 'image' && e.srcFrom !== 'input') return t('edit.georef.srcfromMustImageInput', { n })
    if (e.dstFrom !== 'map' && e.dstFrom !== 'input') return t('edit.georef.dstfromMustMapInput', { n })
    if ('note' in e && (typeof e.note !== 'string' || e.note.length > 200)) return t('edit.georef.noteMustTextMost200', { n })
    if (Object.keys(e).some((k) => !KEYS.has(k))) return t('edit.georef.hasUnknownFields', { n })
  }
  return null
}
/** 向量檔的檔案資訊的格式問題（第一個）；沒有問題回 null。規則同資料庫 core.georef_vector_problem（0106；UTM 0132） */
export function vectorProblem(v: unknown): string | null {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return t('edit.georef.vectorFileInformationMustObject')
  const o = v as Record<string, unknown>
  if (Object.keys(o).some((k) => !['srs', 'encoding', 'layers'].includes(k))) return t('edit.georef.vectorFileInformationHasUnknown')
  if (typeof o.srs !== 'string' || !(o.srs === 'local' || o.srs === '4326' || (/^\d{4,5}$/.test(o.srs) && isLocalSrid(Number(o.srs))))) return t('edit.georef.readSrsInvalid')
  if (typeof o.encoding !== 'string' || !['auto', 'big5', 'utf8'].includes(o.encoding)) return t('edit.georef.textEncodingReadMustOne')
  if (!Array.isArray(o.layers) || o.layers.length < 1 || o.layers.length > 20) return t('edit.georef.thereMust120Layers')
  for (let i = 0; i < o.layers.length; i++) {
    const e = o.layers[i] as Record<string, unknown>
    if (!e || typeof e !== 'object' || Array.isArray(e) || typeof e.name !== 'string' || e.name.length < 1 || e.name.length > 300) return t('edit.georef.nameLayerMust1300', { i: i + 1 })
    if (typeof e.count !== 'number' || !Number.isInteger(e.count) || e.count < 0 || e.count > 1000000) return t('edit.georef.featureCountLayerMustInteger', { i: i + 1 })
    if (Object.keys(e).some((k) => k !== 'name' && k !== 'count')) return t('edit.georef.layerHasUnknownFields', { i: i + 1 })
  }
  return null
}

const toGcp = (e: Record<string, unknown>): Gcp => cleanPoint({
  no: e.no as number, col: e.col as number, row: e.row as number, x: (e.x ?? null) as number | null, y: (e.y ?? null) as number | null,
  enabled: e.enabled as boolean, srcFrom: e.srcFrom as Gcp['srcFrom'], dstFrom: e.dstFrom as Gcp['dstFrom'], note: e.note as string | undefined,
})

/** 做交換檔（目前控制點表上的內容，含還沒儲存的） */
export function buildExchange(img: Pick<RefImage, 'title' | 'size' | 'sha256' | 'width' | 'height'>, method: AlignMethod, points: Gcp[], srid: number, createdBy: string, now = new Date()): ExchangeFile {
  return {
    format: EXCHANGE_FORMAT, version: EXCHANGE_VERSION, kind: 'image',
    file: { name: img.title, size: img.size, sha256: img.sha256, width: img.width, height: img.height },
    pixelConvention: PIXEL_CONVENTION, pixelConventionNote: PIXEL_CONVENTION_NOTE, crs: `EPSG:${srid}`,
    method, points: points.map(cleanPoint), createdBy, updatedAt: taipeiIso(now),
  }
}
/** 做向量檔的交換檔（3c3）：檔案資訊是讀入選項與各圖層，來源點是平面坐標 */
export function buildVectorExchange(f: { title: string; size: number; sha256: string; meta: VectorFileMeta }, method: AlignMethod, points: Gcp[], srid: number, createdBy: string, now = new Date()): ExchangeFile {
  return {
    format: EXCHANGE_FORMAT, version: EXCHANGE_VERSION, kind: 'vector',
    file: { name: f.title, size: f.size, sha256: f.sha256 }, vector: f.meta,
    sourceConvention: PLANE_CONVENTION, sourceConventionNote: PLANE_CONVENTION_NOTE, crs: `EPSG:${srid}`,
    method, points: points.map(cleanPoint), createdBy, updatedAt: taipeiIso(now),
  }
}
/** 交換檔的檔名：影像的主檔名＋.georef.json */
export function exchangeFileName(title: string): string {
  const base = title.replace(/\.[^.\\/]+$/, '') || 'image'
  return `${base}.georef.json`
}

/** 讀交換檔：不是我們的格式、版本不認得、內容壞掉都回錯誤訊息 */
export function parseExchange(text: string): ParsedExchange | { error: string } {
  let j: Record<string, unknown>
  try {
    j = JSON.parse(text) as Record<string, unknown>
  } catch {
    return { error: t('edit.georef.notJsonFile') }
  }
  if (!j || typeof j !== 'object' || Array.isArray(j) || j.format !== EXCHANGE_FORMAT) return { error: t('edit.georef.notGeoreferenceFileGeorefJson', { EXCHANGE_FORMAT }) }
  if (j.version !== EXCHANGE_VERSION) return { error: t('edit.georef.georeferenceFileVersionNotRecognized', { version: String(j.version), EXCHANGE_VERSION }) }
  if (j.kind !== 'image' && j.kind !== 'vector') return { error: t('edit.georef.kindGeoreferenceFileNotRecognized') }
  const vec = j.kind === 'vector'
  if (!vec && j.pixelConvention !== PIXEL_CONVENTION) return { error: t('edit.georef.pixelConventionMust', { PIXEL_CONVENTION }) }
  if (vec && j.sourceConvention !== PLANE_CONVENTION) return { error: t('edit.georef.sourcePointConventionMust', { PLANE_CONVENTION }) }
  const srid = typeof j.crs === 'string' && /^EPSG:\d{4,5}$/.test(j.crs) ? Number(j.crs.slice(5)) : NaN
  if (!isPlaneSrid(srid)) return { error: t('edit.georef.targetCrsInvalid') }
  const f = j.file as Record<string, unknown> | null
  const posInt = (v: unknown) => typeof v === 'number' && Number.isSafeInteger(v) && v > 0
  if (!f || typeof f !== 'object' || typeof f.name !== 'string' || typeof f.sha256 !== 'string' || !/^[0-9a-fA-F]{64}$/.test(f.sha256)
    || (!vec && (!posInt(f.width) || !posInt(f.height))) || typeof f.size !== 'number' || f.size < 0) {
    return { error: vec ? t('edit.georef.fileInformationGeoreferenceFileName') : t('edit.georef.fileInformationGeoreferenceFileName2') }
  }
  if (vec) {
    const vp = vectorProblem(j.vector)
    if (vp) return { error: vp }
  }
  if (typeof j.method !== 'string' || !(vec ? VECTOR_METHODS : METHODS).includes(j.method as AlignMethod)) return { error: t('edit.georef.methodNotRecognized', { method: String(j.method) }) }
  const width = vec ? null : (f.width as number)
  const height = vec ? null : (f.height as number)
  const problem = pointsProblem(j.points, width, height)
  if (problem) return { error: t('edit.georef.controlPoints', { problem }) }
  return {
    kind: vec ? 'vector' : 'image',
    file: { name: f.name, size: f.size as number, sha256: (f.sha256 as string).toLowerCase(), width, height },
    vector: vec ? (j.vector as VectorFileMeta) : null,
    method: j.method as AlignMethod,
    points: (j.points as Record<string, unknown>[]).map(toGcp),
    srid,
    createdBy: typeof j.createdBy === 'string' ? j.createdBy : '',
    updatedAt: typeof j.updatedAt === 'string' ? j.updatedAt : '',
  }
}

/** 三級比對：same＝SHA-256 相同；similar＝不同但像素寬高相同（要確認）；different＝寬高不同（擋） */
export type MatchLevel = 'same' | 'similar' | 'different'
export function matchLevel(file: { sha256: string; width: number | null; height: number | null }, img: Pick<RefImage, 'sha256' | 'width' | 'height'>): MatchLevel {
  if (file.sha256.toLowerCase() === img.sha256.toLowerCase()) return 'same'
  return file.width === img.width && file.height === img.height ? 'similar' : 'different'
}

/** 兩份圖層清單一樣嗎（名稱與筆數，照順序） */
export const sameLayers = (a: VectorFileMeta['layers'], b: VectorFileMeta['layers']) =>
  a.length === b.length && a.every((l, i) => l.name === b[i].name && l.count === b[i].count)
/**
 * 向量檔的比對（3c3）：讀入的坐標系統不同 → different（來源坐標整個不一樣，點都對不上）；SHA-256 相同 → same；
 * 不同但圖層名稱與筆數相同 → similar（要確認）；都不同 → different。文字編碼不比（只影響屬性文字；圖層名稱變了就會在圖層比對擋下）
 */
export function matchVector(f: { sha256: string; vector: VectorFileMeta }, cur: { sha256: string; meta: VectorFileMeta }): MatchLevel {
  if (f.vector.srs !== cur.meta.srs) return 'different'
  if (f.sha256.toLowerCase() === cur.sha256.toLowerCase()) return 'same'
  return sameLayers(f.vector.layers, cur.meta.layers) ? 'similar' : 'different'
}
/** 坐標系統的名稱（訊息用） */
export const srsName = (s: string) => (s === 'local' ? t('edit.georef.noCoordinatesLocalCoordinates') : s === '4326' ? t('edit.georef.twd97LongitudeLatitude') : isLocalSrid(Number(s)) ? sridName(Number(s)) : s)

/** 合併：匯入的點接在後面，點號從現有的最大號 +1 起依原順序重新編 */
export function mergePoints(existing: Gcp[], incoming: Gcp[]): Gcp[] {
  let next = existing.reduce((m, p) => Math.max(m, p.no), 0) + 1
  return [...existing.map(cleanPoint), ...incoming.map((p) => ({ ...cleanPoint(p), no: next++ }))]
}

/** 系統回來的一份 → 這次編輯的紀錄（控制點再檢查一次，壞掉的不用） */
export function recordFromSaved(s: GeorefSaved): GeorefRecord | { error: string } {
  if (!(s.kind === 'vector' ? VECTOR_METHODS : METHODS).includes(s.method as AlignMethod)) return { error: t('edit.georef.methodNotRecognized', { method: s.method }) }
  const problem = pointsProblem(s.points, s.width, s.height)
  if (problem) return { error: t('edit.georef.controlPoints', { problem }) }
  // 0134 之前存的沒有這一欄：都是 TWD97 TM2
  const srid = s.srid ?? 3826
  if (!isPlaneSrid(srid)) return { error: t('edit.georef.targetCrsInvalid') }
  const out: GeorefRecord = { method: s.method as AlignMethod, srid, points: (s.points as Record<string, unknown>[]).map(toGcp), savedAt: displayTime(new Date(s.updatedAt)) }
  if (s.evicted?.length) out.evicted = s.evicted.map((e) => ({ kind: e.kind, fileName: e.fileName }))
  return out
}

/** 自動刪掉的說明（0106：超過每人保留的份數）：「自動刪掉最久沒儲存的 2 份定位檔：a.jpg、b.dxf（向量檔）」；沒有回 null */
export function evictedNote(ev: GeorefRecord['evicted']): string | null {
  if (!ev?.length) return null
  return t('edit.georef.overNumberEachPersonKeeps', { n: ev.length, fileName: ev.map((e) => (e.kind === 'vector' ? t('edit.georef.vectorFile2', { fileName: e.fileName }) : e.fileName)).join(t('common.listSep')) })
}
