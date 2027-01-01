// 輸出向量檔（開發期程第 11 項 V1；決策紀錄第 43 條）：編輯頁送要輸出的圖徵（平面坐標）、欄位定義與值，
// 這裡用 GDAL 的 ogr2ogr 轉成 Shapefile（zip）、GeoJSON 或 GeoPackage 回傳。檔案寫在暫存資料夾、轉完就刪，不留存。
// 欄位的型別、寬度、小數位與輸出名稱都用 OGR SQL 的 CAST … AS … 指定：送來的 GeoJSON 只帶值，型別寬度由 GDAL 自己猜會跟原檔不同。
// 輸入的屬性一律叫 f0、f1…（中文、空白、引號的名稱只出現在 AS 後面），避免名稱本身的問題。
// 坐標：有位置的是圖層的 srid（臨時圖層的平面坐標：臺灣 3826、其他 UTM、跨太寬 3857；F2），沒帶就是 from（系統圖徵 3826 或 4326），照選的坐標系統轉；
// 還沒對位的（本地坐標）照原值、不帶坐標系統。TWD67 只能由 3826 輸出：GDAL 由其他坐標系統直接轉 TWD67 是不做基準轉換的「大約」轉換，
// 偏約 830 m 不報錯（踩過的坑第三節；同讀入），由來源端先給 3826。
import { execFile } from 'node:child_process'
import { mkdir, mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { isFileSrid, isPlaneSrid, isUtm } from '../crs.js'
import { onlyReader } from './vectorImport.js'
import { zipFiles } from './zip.js'

export type ExportFormat = 'shp' | 'geojson' | 'gpkg'
/** 3826、4326、3828 或 UTM（326xx、327xx；crs.ts） */
export type ExportSrs = number
export type FieldType = 'text' | 'int' | 'real' | 'date' | 'bool'
export type ExportField = { name: string; type: FieldType; width: number; precision: number }
type Geom = { type: string; coordinates?: unknown; geometries?: unknown[] }
export type ExportLayer = { name: string; located: boolean; /** 幾何的坐標系統；沒帶是請求的 from */ srid?: number; fields: ExportField[]; features: { g: Geom; p: (string | number | boolean | null)[] }[] }
export type ExportRequest = { format: ExportFormat; /** 送來的坐標 */ from: 3826 | 4326; srs: ExportSrs; encoding: 'utf8' | 'big5'; name: string; layers: ExportLayer[] }
export type ExportResult = { data: Buffer; contentType: string; warnings: string[] }
export type Runner = (cmd: string, args: string[]) => Promise<{ stdout: string; stderr: string }>

/** 一次送的上限（JSON）：同 nginx 的 client_max_body_size 50m；編輯頁在 48 MB 先擋 */
export const MAX_EXPORT_BYTES = 50 * 1024 * 1024
/** 圖徵總數上限（同讀入） */
export const MAX_EXPORT_FEATURES = 50_000
export const MAX_EXPORT_LAYERS = 60
/** DBF 最多 255 欄 */
export const MAX_EXPORT_FIELDS = 255

export class ExportError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

const TYPES = new Set<FieldType>(['text', 'int', 'real', 'date', 'bool'])
const GEOM_TYPES = new Set(['Point', 'MultiPoint', 'LineString', 'MultiLineString', 'Polygon', 'MultiPolygon', 'GeometryCollection'])
const FAMILY: Record<string, string> = { Point: 'point', MultiPoint: 'point', LineString: 'line', MultiLineString: 'line', Polygon: 'polygon', MultiPolygon: 'polygon' }

/** 檔名、圖層名稱不能用的字換成底線（同編輯頁 safeName） */
export function safeName(s: string): string {
  const x = s.replace(/[\\/:*?"<>|\u0000-\u001f]/g, '_').replace(/\s+/g, ' ').trim().replace(/^\.+/, '')
  return x.slice(0, 80) || 'export'
}

const int = (v: unknown, lo: number, hi: number) => typeof v === 'number' && Number.isInteger(v) && v >= lo && v <= hi

/** 檢查送來的內容；不對回說明（400） */
export function parseExportRequest(body: unknown): ExportRequest | { error: string } {
  const b = (body ?? {}) as Record<string, unknown>
  if (b.format !== 'shp' && b.format !== 'geojson' && b.format !== 'gpkg') return { error: '格式只能是 Shapefile、GeoJSON、GeoPackage' }
  if (!isFileSrid(b.srs)) return { error: '坐標系統只能選 TWD97 TM2、TWD97 經緯度、TWD67 TM2、UTM' }
  const from = b.from === undefined ? 3826 : b.from
  if (from !== 3826 && from !== 4326) return { error: '送來的坐標只能是 TWD97 TM2 或經緯度' }
  if (from === 4326 && b.srs !== 4326 && !isUtm(b.srs)) return { error: '經緯度的坐標只能輸出成經緯度或 UTM' }
  if (b.format === 'geojson' && b.srs === 3828) return { error: 'GeoJSON 只能輸出經緯度、TWD97 TM2、UTM' }
  if (b.encoding !== 'utf8' && b.encoding !== 'big5') return { error: '文字編碼只能選 UTF-8、Big5' }
  if (typeof b.name !== 'string') return { error: '缺少檔名' }
  if (!Array.isArray(b.layers) || !b.layers.length) return { error: '沒有要輸出的圖層' }
  if (b.layers.length > MAX_EXPORT_LAYERS) return { error: `圖層太多（最多 ${MAX_EXPORT_LAYERS} 個）` }
  let total = 0
  const layers: ExportLayer[] = []
  for (const raw of b.layers as unknown[]) {
    const l = (raw ?? {}) as Record<string, unknown>
    if (typeof l.name !== 'string' || !l.name.trim()) return { error: '圖層缺少名稱' }
    if (typeof l.located !== 'boolean') return { error: '圖層缺少有沒有位置' }
    if (l.srid !== undefined && !isPlaneSrid(l.srid)) return { error: '圖層的坐標系統只能是 TWD97 TM2、UTM、3857' }
    if (l.located && b.srs === 3828 && l.srid !== undefined && l.srid !== 3826) return { error: 'TWD67 TM2 只能由 TWD97 TM2 輸出' }
    if (!Array.isArray(l.fields) || l.fields.length > MAX_EXPORT_FIELDS) return { error: `欄位最多 ${MAX_EXPORT_FIELDS} 個` }
    const fields: ExportField[] = []
    const seen = new Set<string>()
    for (const rf of l.fields as unknown[]) {
      const f = (rf ?? {}) as Record<string, unknown>
      if (typeof f.name !== 'string' || !f.name.trim() || [...f.name].length > 64) return { error: '欄位名稱要有 1～64 個字' }
      if (!TYPES.has(f.type as FieldType)) return { error: `欄位「${f.name}」的型別不對` }
      // 文字寬度：Shapefile（DBF）最多 254；GeoPackage、GeoJSON 不限，這裡擋到 65535
      if (!int(f.width, 0, b.format === 'shp' ? 254 : 65535) || !int(f.precision, 0, 22)) return { error: `欄位「${f.name}」的長度或小數位不對` }
      if (seen.has(f.name.toLowerCase())) return { error: `欄位「${f.name}」重複` }
      seen.add(f.name.toLowerCase())
      fields.push({ name: f.name, type: f.type as FieldType, width: f.width as number, precision: f.precision as number })
    }
    if (!Array.isArray(l.features)) return { error: '圖層缺少圖徵' }
    const features: ExportLayer['features'] = []
    const fams = new Set<string>()
    for (const rft of l.features as unknown[]) {
      const ft = (rft ?? {}) as { g?: Geom; p?: unknown[] }
      if (!ft.g || typeof ft.g !== 'object' || !GEOM_TYPES.has(ft.g.type)) return { error: '圖徵的幾何不對' }
      if (!Array.isArray(ft.p) || ft.p.length !== fields.length) return { error: '圖徵的值與欄位數不同' }
      if (!ft.p.every((v) => v === null || typeof v === 'string' || typeof v === 'boolean' || (typeof v === 'number' && Number.isFinite(v)))) return { error: '圖徵的值不對' }
      fams.add(FAMILY[ft.g.type] ?? 'other')
      features.push({ g: ft.g, p: ft.p as ExportLayer['features'][number]['p'] })
    }
    // Shapefile 一個檔一種幾何：編輯頁先分好（依點、線、面），集合放不進去
    if (b.format === 'shp' && (fams.size > 1 || fams.has('other'))) return { error: `圖層「${l.name}」的幾何種類混在一起：Shapefile 一個檔只能一種` }
    total += features.length
    if (total > MAX_EXPORT_FEATURES) return { error: `圖徵太多（超過 ${MAX_EXPORT_FEATURES.toLocaleString('en-US')} 筆）：請分幾次輸出` }
    if (features.length) layers.push({ name: safeName(l.name), located: l.located, ...(l.srid === undefined ? {} : { srid: l.srid as number }), fields, features })
  }
  if (!layers.length) return { error: '沒有要輸出的圖徵' }
  // 名稱不分大小寫不重複（同一個資料夾、同一個 GeoPackage）
  const names = new Set<string>()
  for (const l of layers) {
    if (names.has(l.name.toLowerCase())) return { error: `圖層名稱「${l.name}」重複` }
    names.add(l.name.toLowerCase())
  }
  return { format: b.format, from, srs: b.srs, encoding: b.encoding, name: safeName(b.name), layers }
}

/** OGR SQL 的型別：文字 character(寬)、整數 integer(寬)（10 位以上用 bigint）、小數 numeric(寬,小數位)、日期 date、是否 boolean */
export function castType(f: ExportField): string {
  switch (f.type) {
    case 'text': return `character(${Math.max(1, f.width)})`
    case 'int': return f.width >= 10 ? 'bigint' : f.width ? `integer(${f.width})` : 'integer'
    case 'real': return f.width ? `numeric(${f.width},${f.precision})` : 'float'
    case 'date': return 'date'
    default: return 'boolean'
  }
}
const quoteId = (s: string) => '"' + s.split('"').join('""') + '"'

/** 轉檔的 SQL：輸入的 fK 轉成輸出的名稱與型別 */
export function selectSql(l: ExportLayer, table: string): string | null {
  if (!l.fields.length) return null
  return `SELECT ${l.fields.map((f, k) => `CAST("f${k}" AS ${castType(f)}) AS ${quoteId(f.name)}`).join(', ')} FROM ${quoteId(table)}`
}

/** GDAL 的警告（stderr 的 Warning 行），去掉前面的「Warning 1: 」；同一句只留一次 */
export function warningsOf(stderr: string): string[] {
  const out = new Set<string>()
  for (const line of stderr.split('\n')) {
    const m = /^Warning \d+:\s*(.+)$/.exec(line.trim())
    if (m) out.add(m[1])
  }
  return [...out]
}

/**
 * 常見的 GDAL 警告換成看得懂的說明（其他的照原文，前面加圖層名稱）：
 * Big5 沒有的字（罕用字、表情符號）GDAL 只說轉不過去，檔案裡那個字整個不見（2026-11-24 線上實測「𠀋字」寫成「字」）
 */
export function friendlyWarning(layer: string, w: string): string {
  if (/couldn't be converted correctly from UTF-8 to CP950/i.test(w)) return `圖層「${layer}」有些字 Big5 沒有（罕用字、表情符號等），這些字在檔案裡會不見；要保留請改用 UTF-8`
  if (/truncated/i.test(w)) return `圖層「${layer}」有文字超過欄位長度，被截掉了（${w}）`
  return `圖層「${layer}」：${w}`
}

const defaultRunner: Runner = (cmd, args) =>
  new Promise((resolve, reject) => {
    execFile(cmd, args, { timeout: 180_000, maxBuffer: 16 * 1024 * 1024, encoding: 'utf8' }, (err, stdout, stderr) => {
      if (err) reject(Object.assign(err, { stdout, stderr }))
      else resolve({ stdout, stderr })
    })
  })

let running = 0
/** 同時最多轉幾個（NAS 的 CPU、記憶體有限；同讀入） */
export const MAX_EXPORT_CONCURRENT = 2

const CONTENT_TYPE = { zip: 'application/zip', geojson: 'application/geo+json', gpkg: 'application/geopackage+sqlite3' }

export async function exportVector(req: ExportRequest, run: Runner = defaultRunner): Promise<ExportResult> {
  if (running >= MAX_EXPORT_CONCURRENT) throw new ExportError('正在轉其他檔案，請稍候再試', 429)
  running++
  let dir: string | null = null
  try {
    dir = await mkdtemp(join(tmpdir(), 'fgis-vexp-'))
    const outDir = join(dir, 'out')
    await mkdir(outDir)
    const warnings: string[] = []
    const gpkg = join(outDir, `${req.name}.gpkg`)
    for (const [i, l] of req.layers.entries()) {
      const table = `in${i}`
      const input = join(dir, `${table}.geojson`)
      const from = l.srid ?? req.from
      const fc = {
        type: 'FeatureCollection',
        // GeoJSON 沒有 crs 就是經緯度；本地坐標也不帶（照原值，下面 -a_srs None）
        ...(l.located && from !== 4326 ? { crs: { type: 'name', properties: { name: `urn:ogc:def:crs:EPSG::${from}` } } } : {}),
        features: l.features.map((ft) => ({ type: 'Feature', properties: Object.fromEntries(ft.p.map((v, k) => [`f${k}`, v])), geometry: ft.g })),
      }
      await writeFile(input, JSON.stringify(fc))
      const sql = selectSql(l, table)
      const args: string[] = []
      let out: string
      if (req.format === 'shp') {
        out = join(outDir, `${l.name}.shp`)
        args.push('-f', 'ESRI Shapefile', out, input, '-lco', `ENCODING=${req.encoding === 'big5' ? 'CP950' : 'UTF-8'}`)
        // 點與多點混在一起時 Shapefile 要用多點
        if (l.features.some((f) => f.g.type === 'MultiPoint') && l.features.some((f) => f.g.type === 'Point')) args.push('-nlt', 'MULTIPOINT')
      } else if (req.format === 'geojson') {
        out = join(outDir, `${l.name}.geojson`)
        args.push('-f', 'GeoJSON', out, input)
        if (l.located && req.srs === 4326) args.push('-lco', 'RFC7946=YES', '-lco', 'COORDINATE_PRECISION=9')
        else args.push('-lco', 'RFC7946=NO')
        // TM2 照預設會印出 2672000.455999999772757 這種浮點雜訊（2026-11-24 NAS 實測）：留 4 位小數（0.1 mm）
        if (l.located && (req.srs === 3826 || isUtm(req.srs))) args.push('-lco', 'COORDINATE_PRECISION=4')
      } else {
        out = gpkg
        args.push('-f', 'GPKG', out, input)
        if (i > 0) args.push('-update')
      }
      args.push('-nln', l.name)
      if (sql) args.push('-sql', sql)
      if (l.located) args.push('-s_srs', `EPSG:${from}`, '-t_srs', `EPSG:${req.srs}`)
      // 本地坐標：GDAL 把沒有 crs 的 GeoJSON 當經緯度，照預設會寫出錯的 .prj（WGS84）。-a_srs None 三種格式都不帶坐標系統（NAS 實測）
      else args.push('-a_srs', 'None')
      // 中繼檔只准當成 GeoJSON 讀（見 onlyReader）
      args.push(...onlyReader('GeoJSON'))
      try {
        const r = await run('ogr2ogr', args)
        warnings.push(...warningsOf(r.stderr).map((w) => friendlyWarning(l.name, w)))
      } catch (e) {
        const msg = String((e as { stderr?: string }).stderr ?? (e as Error).message).split('\n').map((x) => x.trim()).find((x) => x && !x.startsWith('Warning')) ?? ''
        throw new ExportError(`圖層「${l.name}」轉不出來${msg ? `（${msg}）` : ''}`, 422)
      }
    }
    const files = (await readdir(outDir)).sort()
    if (req.format === 'gpkg') return { data: await readFile(gpkg), contentType: CONTENT_TYPE.gpkg, warnings }
    if (req.format === 'geojson' && files.length === 1) return { data: await readFile(join(outDir, files[0])), contentType: CONTENT_TYPE.geojson, warnings }
    const entries = await Promise.all(files.map(async (name) => ({ name, data: await readFile(join(outDir, name)) })))
    return { data: zipFiles(entries), contentType: CONTENT_TYPE.zip, warnings }
  } finally {
    running--
    if (dir) await rm(dir, { recursive: true, force: true })
  }
}
