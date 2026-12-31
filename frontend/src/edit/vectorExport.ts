// 向量檔的輸出（開發期程第 11 項 V1；決策紀錄第 43 條）：瀏覽器把要輸出的圖徵（平面坐標）、欄位定義與值送後端，後端用 GDAL 轉檔回傳。
// 坐標從讀入時的平面坐標（plane）來，對位過的套用對位的轉換（不從地圖的經緯度轉回來，往返掉尾數）。
// Shapefile 的限制在這裡先處理：欄位名稱最多 10 個位元組（自動截短、不撞名，可在對話窗改）、文字欄寬依內容放大（最多 254）。
import { t } from '@/shared/i18n'
import { convertPlane } from '@/shared/map/localCoord'
import type { Pt } from './georef'
import { mapGeometry } from './georefVector'
import { byteLength, MAX_TEXT_WIDTH, type FieldDef, type FieldType, type Value, type Work } from './vectorWork'

/** 位元組數（對話窗顯示用） */
export const byteLengthOf = byteLength

export type ExportFormat = 'shp' | 'geojson' | 'gpkg'
/** 3826、4326、3828、UTM（326xx、327xx） */
export type ExportSrs = number
export type ExportEncoding = 'utf8' | 'big5'
export type ExportField = { name: string; type: FieldType; width: number; precision: number }
type Geom = { type: string; coordinates?: unknown; geometries?: Geom[] }
export type ExportLayer = {
  /** 輸出的圖層名稱（Shapefile 是檔名的主要部分，後端再依幾何加「_點／_線／_面」） */
  name: string
  /** 有位置嗎：false 是還沒對位的本地坐標，照原值輸出、不帶坐標系統 */
  located: boolean
  /** 幾何的坐標系統（located 才有意義；沒帶是 TWD97 TM2） */
  srid?: number
  fields: ExportField[]
  /** 每筆：幾何（located 是 srid 的平面坐標，否則原值）與值（順序同 fields） */
  features: { g: Geom; p: Value[] }[]
}
export type ExportRequest = { format: ExportFormat; srs: ExportSrs; encoding: ExportEncoding; name: string; layers: ExportLayer[] }

/** Shapefile 的欄位名稱最多幾個位元組（DBF 的限制；中文在 UTF-8 是 3 個位元組一字） */
export const SHP_NAME_BYTES = 10

/** 依位元組截短（不切半個字） */
export function cutBytes(s: string, max: number, enc: ExportEncoding): string {
  let out = ''
  for (const ch of s) {
    if (byteLength(out + ch, enc) > max) break
    out += ch
  }
  return out
}

export type ShpName = { key: string; name: string; bytes: number; out: string }
/**
 * Shapefile 的欄位名稱：超過 10 個位元組的自動截短；跟其他欄位撞名（不分大小寫）時尾巴換成 _1、_2…。
 * overrides：使用者在對話窗改的名稱（key → 名稱）。回每個欄位（照欄位順序）
 */
export function shpNames(fields: FieldDef[], enc: ExportEncoding, overrides: Record<string, string> = {}): ShpName[] {
  const used = new Set<string>()
  const out: ShpName[] = []
  // 使用者改過的、本來就不用截的先佔名字，自動截短的再避開它們
  const fixed = fields.map((f) => overrides[f.key]?.trim() || (byteLength(f.name, enc) <= SHP_NAME_BYTES ? f.name : null))
  for (const n of fixed) if (n) used.add(n.toLowerCase())
  fields.forEach((f, i) => {
    let name = fixed[i]
    if (!name) {
      const base = cutBytes(f.name, SHP_NAME_BYTES, enc)
      name = base
      for (let k = 1; used.has(name.toLowerCase()); k++) {
        const tail = `_${k}`
        name = cutBytes(base, SHP_NAME_BYTES - tail.length, enc) + tail
      }
      used.add(name.toLowerCase())
    }
    out.push({ key: f.key, name: f.name, bytes: byteLength(f.name, enc), out: name })
  })
  return out
}

/** 輸出名稱的問題：空白、超過 10 個位元組、撞名（Shapefile 用） */
export function shpNameProblems(names: ShpName[], enc: ExportEncoding): string[] {
  const out: string[] = []
  const seen = new Map<string, string>()
  for (const n of names) {
    if (!n.out.trim()) out.push(t('edit.vexport.nameEmpty', { name: n.name }))
    else if (byteLength(n.out, enc) > SHP_NAME_BYTES) out.push(t('edit.vexport.nameTooLong', { name: n.out, n: byteLength(n.out, enc) }))
    const k = n.out.trim().toLowerCase()
    if (k && seen.has(k)) out.push(t('edit.vexport.nameDuplicate', { name: n.out }))
    seen.set(k, n.name)
  }
  return out
}

/** GeoPackage、GeoJSON 的文字寬度上限（只是宣告，不會截；後端也擋在這裡） */
export const MAX_WIDE_TEXT = 65535

/**
 * 文字欄的寬度：原本的寬度與內容最長的取大，最少 1；Shapefile 最多 254，其他最多 65535。
 * 一律照 UTF-8 的位元組算：GDAL 轉檔時的 CAST 照 UTF-8 位元組截斷（連 Big5 輸出也是），寬度不夠會切出半個中文字
 * （2026-11-24 NAS 實測：寬度 4 把「臨計畫道路碁」切成「臨」加半個字）。Big5 輸出的欄寬因此可能比原檔寬，內容不會少。
 * 內容超過上限的會被截掉：列在 over（欄位名稱、最長的位元組數）
 */
export function textWidths(w: Work, rows: number[], format: ExportFormat = 'shp'): { widths: Record<string, number>; over: { name: string; bytes: number }[] } {
  const cap = format === 'shp' ? MAX_TEXT_WIDTH : MAX_WIDE_TEXT
  const widths: Record<string, number> = {}
  const over: { name: string; bytes: number }[] = []
  for (const f of w.fields) {
    if (f.type !== 'text') continue
    let need = 0
    for (const r of rows) {
      const v = w.rows[r]?.[f.key]
      if (typeof v === 'string' && v) need = Math.max(need, byteLength(v))
    }
    widths[f.key] = Math.min(cap, Math.max(f.width || 0, need, 1))
    if (need > cap) over.push({ name: f.name, bytes: need })
  }
  return { widths, over }
}

/**
 * 一個臨時圖層要送的內容。plane：讀入時的平面坐標（列號＝索引）；forward：對位的轉換（沒對位過是 null）；
 * located：有位置（讀入就有坐標，或對位過）。names：輸出的欄位名稱（key → 名稱；沒給的照欄位名稱）
 */
export function exportLayerOf(o: {
  name: string; work: Work; plane: { features: unknown[] }; rows: number[]; located: boolean
  forward: ((p: Pt) => Pt) | null
  /** 圖層的平面坐標系統（TempLayer.srid）與要輸出的坐標系統 */
  srid: number; outSrs: number; names?: Record<string, string>; widths?: Record<string, number>
}): ExportLayer {
  const fields = o.work.fields.map((f) => ({ name: o.names?.[f.key] ?? f.name, type: f.type, width: f.type === 'text' ? o.widths?.[f.key] ?? f.width : f.width, precision: f.precision }))
  // 輸出 TWD67 要從 TWD97 TM2 轉：後端的 GDAL 由其他坐標系統直接轉，偏約 830 m 不報錯（踩過的坑第三節）
  const srid = o.outSrs === 3828 ? 3826 : o.srid
  const move = o.located && (o.forward || srid !== o.srid)
    ? (p: Pt): Pt => convertPlane(o.forward ? o.forward(p) : p, o.srid, srid) as Pt : null
  const features = o.rows.flatMap((r) => {
    const g = (o.plane.features[r] as { geometry?: Geom | null } | undefined)?.geometry
    if (!g) return []
    const geom = move ? (mapGeometry(g, move) as Geom) : g
    return [{ g: geom, p: o.work.fields.map((f) => o.work.rows[r][f.key] ?? null) }]
  })
  return { name: o.name, located: o.located, srid, fields, features }
}

/** 要輸出的列號：選到的（照列號排）或全部；刪除的（V2，只標記 deleted）不輸出 */
export function exportRows(plane: { features: unknown[] }, selected: ReadonlySet<number>, scope: 'all' | 'selected'): number[] {
  const all = scope === 'selected' ? [...selected].sort((a, b) => a - b) : plane.features.map((_, i) => i)
  return all.filter((r) => {
    const f = plane.features[r] as { deleted?: boolean } | undefined
    return !!f && !f.deleted
  })
}

/** 檔名不能用的字換成底線；空的用「export」 */
export function safeName(s: string): string {
  const x = s.replace(/[\\/:*?"<>|\u0000-\u001f]/g, '_').replace(/\s+/g, ' ').trim().replace(/^\.+/, '')
  return x.slice(0, 80) || 'export'
}

/** 臨時圖層的輸出名稱：只有一個圖層的檔用檔名（去掉副檔名），多個圖層的用「檔名_圖層名」 */
export function layerOutName(fileName: string, layerName: string, single: boolean): string {
  const stem = fileName.replace(/\.[^.]+$/, '')
  return safeName(single ? stem : `${stem}_${layerName}`)
}

// ---------------------------------------------------------------- Shapefile 依幾何分檔、名稱、副檔名

export type Family = 'point' | 'line' | 'polygon' | 'other'
const FAMILY: Record<string, Family> = { Point: 'point', MultiPoint: 'point', LineString: 'line', MultiLineString: 'line', Polygon: 'polygon', MultiPolygon: 'polygon' }
export const familyOf = (type: string): Family => FAMILY[type] ?? 'other'

/**
 * Shapefile 一個檔只能一種幾何：照點、線、面分成幾個圖層，名稱加上 suffix（「_點」等）；
 * 幾何集合（GeometryCollection）放不進 Shapefile，略過並回筆數
 */
export function splitByFamily(l: ExportLayer, suffix: Record<'point' | 'line' | 'polygon', string>): { layers: ExportLayer[]; skipped: number } {
  const groups: Record<'point' | 'line' | 'polygon', ExportLayer['features']> = { point: [], line: [], polygon: [] }
  let skipped = 0
  for (const ft of l.features) {
    const fam = familyOf(ft.g.type)
    if (fam === 'other') skipped++
    else groups[fam].push(ft)
  }
  const fams = (['point', 'line', 'polygon'] as const).filter((k) => groups[k].length)
  return { layers: fams.map((k) => ({ ...l, name: `${l.name}${suffix[k]}`, features: groups[k] })), skipped }
}

/** 圖層名稱不重複（不分大小寫）：重複的加 _2、_3… */
export function uniqueNames<T extends { name: string }>(layers: T[]): T[] {
  const used = new Set<string>()
  return layers.map((l) => {
    let n = l.name
    for (let k = 2; used.has(n.toLowerCase()); k++) n = `${l.name}_${k}`
    used.add(n.toLowerCase())
    return n === l.name ? l : { ...l, name: n }
  })
}

/** 下載的副檔名：Shapefile 一律 zip；GeoJSON 一個圖層是 .geojson、多個打包 zip；GeoPackage 一個 .gpkg（多個圖層在同一個檔） */
export function outputExt(format: ExportFormat, layers: number): '.zip' | '.geojson' | '.gpkg' {
  if (format === 'shp') return '.zip'
  if (format === 'gpkg') return '.gpkg'
  return layers > 1 ? '.zip' : '.geojson'
}
