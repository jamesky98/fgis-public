// 向量檔的輸出（開發期程第 11 項 V1；決策紀錄第 43 條）：瀏覽器把要輸出的圖徵（平面坐標）、欄位定義與值送後端，後端用 GDAL 轉檔回傳。
// 坐標從讀入時的平面坐標（plane）來，對位過的套用對位的轉換（不從地圖的經緯度轉回來，往返掉尾數）。
// 欄位名稱、欄寬、檔名、依幾何分檔的規則在套件 @jamesky98/gdal-vector/names（和後端同一個；原始碼在 james-toolkit，不要在這裡另寫一份），
// 這裡只留組成要送的內容與本站的訊息。
import {
  byteLength, shpNameProblems as findNameProblems, textWidths as widthsOf,
  type ExportFormat, type FieldType, type ShpName, type TextEncodingName, type Value,
} from '@jamesky98/gdal-vector/names'
import { t } from '@/shared/i18n'
import { convertPlane } from '@/shared/map/localCoord'
import type { Pt } from './georef'
import { mapGeometry } from './georefVector'
import type { Work } from './vectorWork'

export { cutBytes, layerOutName, outputExt, safeName, shpNames, splitByFamily, uniqueNames } from '@jamesky98/gdal-vector/names'
export type { ExportFormat, ShpName }

/** 位元組數（對話窗顯示用） */
export const byteLengthOf = byteLength

/** 3826、4326、3828、UTM（326xx、327xx） */
export type ExportSrs = number
export type ExportEncoding = TextEncodingName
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

/** 輸出名稱的問題：空白、超過 10 個位元組、撞名（Shapefile 用） */
export function shpNameProblems(names: ShpName[], enc: ExportEncoding): string[] {
  return findNameProblems(names, enc).map(({ code, name, bytes }) => (
    code === 'empty' ? t('edit.vexport.nameEmpty', { name })
      : code === 'tooLong' ? t('edit.vexport.nameTooLong', { name, n: bytes })
        : t('edit.vexport.nameDuplicate', { name })))
}

/** 要輸出的列的文字欄寬（規則見套件）；內容超過上限、會被截掉的列在 over */
export function textWidths(w: Work, rows: number[], format: ExportFormat = 'shp'): ReturnType<typeof widthsOf> {
  return widthsOf(w.fields, rows.flatMap((r) => (w.rows[r] ? [w.rows[r]] : [])), format)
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
