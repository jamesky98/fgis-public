// 把放上地圖的影像重新取樣輸出成檔案（開發期程第 4 項 3b；決策紀錄第 35 條「輸出對位好的影像」，使用者 2026-11-19）。
// 不碰瀏覽器（畫布、下載在 georefExportRun.ts），這裡是規則：
// - 輸出是對位用的平面坐標系統（臺灣 TWD97 TM2，其他地方 UTM，跨太寬的 3857）、正北朝上、正方形像素；範圍是影像四邊轉換後的外框，對齊到像素大小的整數倍（世界檔的數字乾淨）。
// - 解析度預設＝對位後平均每像素幾公尺（轉換後的面積 ÷ 原圖像素數，開根號），取兩位有效數字；可以改。
// - 重新取樣：雙線性。每個輸出像素中心用反方向轉換找回原圖的位置；反方向（尤其 TPS）一點一點算太慢，
//   先在每 GRID_STEP 個像素的粗格網上算，格網中間雙線性內插（同 GDAL 的近似轉換，誤差在 0.125 像素以內，見單元測試）。
// - 像素坐標照 GDAL：原圖左上角像素的左上角為 (0, 0)、像素中心在 +0.5；像素平面是 (欄, −列)（georef.ts 的 toPlane）。
import { t } from '@/shared/i18n'
import { isUtm, sridName, utmCentral } from '@/shared/map/localCoord'
import type { Pt } from './georef'

export type ExportFormat = 'png' | 'jpg' | 'geotiff' | 'tiff'
export const EXPORT_FORMATS: { value: ExportFormat; label: string; ext: string; world: string | null; note: string }[] = [
  { value: 'png', label: t('edit.georefExport.pngWorldFilePgw'), ext: '.png', world: '.pgw', note: t('edit.georefExport.losslessCornersOutsideImageTransparent') },
  { value: 'jpg', label: t('edit.georefExport.jpgWorldFileJgw'), ext: '.jpg', world: '.jgw', note: t('edit.georefExport.smallFileLossyCornersOutside') },
  { value: 'geotiff', label: t('edit.georefExport.geotiffCoordinatesInsideFile'), ext: '.tif', world: null, note: t('edit.georefExport.losslessDeflateCompressionNoSeparate') },
  { value: 'tiff', label: t('edit.georefExport.tiffWorldFileTfw'), ext: '.tif', world: '.tfw', note: t('edit.georefExport.losslessDeflateCompressionCoordinatesOnl') },
]
export const formatInfo = (f: ExportFormat) => EXPORT_FORMATS.find((x) => x.value === f)!

/** 輸出的格網：左上角（minX, maxY）、像素大小、寬高（平面坐標） */
export type OutGrid = { minX: number; maxY: number; res: number; width: number; height: number }
/** 輸出像素上限：同整張解碼的上限（refImage.ts 的 FULL_DECODE_MAX_PX；瀏覽器畫布 2.68 億像素以內） */
export const MAX_OUT_PX = 150_000_000
/** 畫布單邊上限（Chrome 32767） */
export const MAX_OUT_SIDE = 32767
export const GRID_STEP = 16

type Fn = (p: Pt) => Pt

/** 影像四邊（每邊取 n 點）轉換後的外框 [minX, minY, maxX, maxY]（平面坐標） */
export function warpedBounds(forward: Fn, width: number, height: number, n = 32): [number, number, number, number] {
  let x0 = Infinity; let y0 = Infinity; let x1 = -Infinity; let y1 = -Infinity
  for (let i = 0; i <= n; i++) {
    const s = i / n
    for (const p of [[s * width, 0], [s * width, -height], [0, -s * height], [width, -s * height]] as Pt[]) {
      const [x, y] = forward(p)
      if (x < x0) x0 = x
      if (y < y0) y0 = y
      if (x > x1) x1 = x
      if (y > y1) y1 = y
    }
  }
  return [x0, y0, x1, y1]
}

/** 兩位有效數字（0.1312 → 0.13、1.234 → 1.2、12.6 → 13） */
export function niceRes(r: number): number {
  if (!(r > 0) || !Number.isFinite(r)) return 1
  return Number(r.toPrecision(2))
}
/** 坐標取到 0.000001 m（去掉 k × res 的浮點尾巴，例如 2671000.3000000003） */
const roundTo = (v: number, d = 6) => Number(v.toFixed(d))

/** 對位後平均每像素幾公尺：影像外框（四邊取點）轉換後的面積 ÷ 原圖像素數，開根號 */
export function meanPixelSize(forward: Fn, width: number, height: number, n = 32): number {
  const ring: Pt[] = []
  for (let i = 0; i < n; i++) ring.push(forward([(i / n) * width, 0]))
  for (let i = 0; i < n; i++) ring.push(forward([width, -(i / n) * height]))
  for (let i = 0; i < n; i++) ring.push(forward([width - (i / n) * width, -height]))
  for (let i = 0; i < n; i++) ring.push(forward([0, -height + (i / n) * height]))
  let a = 0
  for (let i = 0; i < ring.length; i++) {
    const [x1, y1] = ring[i]
    const [x2, y2] = ring[(i + 1) % ring.length]
    a += x1 * y2 - x2 * y1
  }
  return Math.sqrt(Math.abs(a) / 2 / (width * height))
}

/** 輸出格網：外框往外對齊到 res 的整數倍 */
export function outputGrid(bounds: [number, number, number, number], res: number): OutGrid {
  const minX = roundTo(Math.floor(bounds[0] / res + 1e-9) * res)
  const minY = roundTo(Math.floor(bounds[1] / res + 1e-9) * res)
  const maxX = roundTo(Math.ceil(bounds[2] / res - 1e-9) * res)
  const maxY = roundTo(Math.ceil(bounds[3] / res - 1e-9) * res)
  return { minX, maxY, res, width: Math.max(1, Math.round((maxX - minX) / res)), height: Math.max(1, Math.round((maxY - minY) / res)) }
}

/** 輸出太大（或解析度不合理）時的說明；可以輸出回 null */
export function gridProblem(g: OutGrid, bounds: [number, number, number, number]): string | null {
  if (!(g.res > 0) || !Number.isFinite(g.res)) return t('edit.georefExport.sizePixelMustPositiveNumber')
  const px = g.width * g.height
  if (px > MAX_OUT_PX || g.width > MAX_OUT_SIDE || g.height > MAX_OUT_SIDE) {
    const w = bounds[2] - bounds[0]
    const h = bounds[3] - bounds[1]
    const need = Math.max(Math.sqrt((w * h) / MAX_OUT_PX), w / MAX_OUT_SIDE, h / MAX_OUT_SIDE)
    return t('edit.georefExport.outputPixelsMoreThanBrowser', { width: g.width.toLocaleString(), height: g.height.toLocaleString(), _000_000: MAX_OUT_PX / 1_000_000, MAX_OUT_SIDE: MAX_OUT_SIDE.toLocaleString(), need: niceRes(need * 1.05) })
  }
  return null
}

/** 數字最多 8 位小數（去掉 2670687.6 − 0.7 算出來的 2670686.8999999999 這種浮點尾巴），去掉尾巴的 0 */
const num = (v: number) => {
  const s = v.toFixed(8).replace(/0+$/, '').replace(/\.$/, '')
  return s === '-0' ? '0' : s
}
/** 世界檔六行：x 像素大小、0、0、−y 像素大小、左上角像素「中心」的 X、Y */
export function worldFileText(g: OutGrid): string {
  return [g.res, 0, 0, -g.res, g.minX + g.res / 2, g.maxY - g.res / 2].map(num).join('\r\n') + '\r\n'
}
/** .prj：TWD97 TM2（ESRI WKT，QGIS、ArcGIS、本系統的 prjEpsg 都認得 EPSG:3826） */
export const PRJ_TWD97_TM2 = 'PROJCS["TWD97_TM2",GEOGCS["GCS_TWD_1997",DATUM["D_TWD_1997",SPHEROID["GRS_1980",6378137.0,298.257222101]],PRIMEM["Greenwich",0.0],'
  + 'UNIT["Degree",0.0174532925199433]],PROJECTION["Transverse_Mercator"],PARAMETER["False_Easting",250000.0],PARAMETER["False_Northing",0.0],'
  + 'PARAMETER["Central_Meridian",121.0],PARAMETER["Scale_Factor",0.9999],PARAMETER["Latitude_Of_Origin",0.0],UNIT["Meter",1.0],AUTHORITY["EPSG",3826]]'

const GCS_WGS84 = 'GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",SPHEROID["WGS_1984",6378137.0,298.257223563]],PRIMEM["Greenwich",0.0],UNIT["Degree",0.0174532925199433]]'
/** .prj：對位用的平面坐標系統（TWD97 TM2、UTM、3857），寫法同上 */
export function prjText(srid: number): string {
  if (srid === 3826) return PRJ_TWD97_TM2
  if (!isUtm(srid)) {
    return `PROJCS["WGS_1984_Web_Mercator_Auxiliary_Sphere",${GCS_WGS84},PROJECTION["Mercator_Auxiliary_Sphere"],PARAMETER["False_Easting",0.0],PARAMETER["False_Northing",0.0],`
      + 'PARAMETER["Central_Meridian",0.0],PARAMETER["Standard_Parallel_1",0.0],PARAMETER["Auxiliary_Sphere_Type",0.0],UNIT["Meter",1.0],AUTHORITY["EPSG",3857]]'
  }
  const south = srid >= 32700
  return `PROJCS["WGS_1984_UTM_Zone_${srid % 100}${south ? 'S' : 'N'}",${GCS_WGS84},PROJECTION["Transverse_Mercator"],PARAMETER["False_Easting",500000.0],`
    + `PARAMETER["False_Northing",${south ? '10000000.0' : '0.0'}],PARAMETER["Central_Meridian",${utmCentral(srid)}.0],PARAMETER["Scale_Factor",0.9996],`
    + `PARAMETER["Latitude_Of_Origin",0.0],UNIT["Meter",1.0],AUTHORITY["EPSG",${srid}]]`
}

/**
 * .aux.xml（GDAL 的輔助檔）：GDAL 與 QGIS 不讀影像旁邊的 .prj，坐標系統要寫在這裡才會自動認得
 * （2026-11-19 用 QGIS 3.40 的 gdalinfo 實測：只有 .pgw＋.prj 時沒有坐標系統，加上它就是 EPSG:3826）
 */
export const auxXmlText = (epsg: number) => `<PAMDataset>\n  <SRS dataAxisToSRSAxisMapping="1,2">EPSG:${epsg}</SRS>\n</PAMDataset>\n`

/** 輸出的檔名：影像、世界檔、prj，要的話再加 .aux.xml（GeoTIFF 只有影像，坐標系統寫在檔案裡） */
export function outputNames(base: string, f: ExportFormat, aux = false): string[] {
  const info = formatInfo(f)
  const b = base.replace(/[\\/:*?"<>|]/g, '_').trim() || 'image'
  return [b + info.ext, ...(info.world ? [b + info.world, b + '.prj', ...(aux ? [b + info.ext + '.aux.xml'] : [])] : [])]
}
/** 預設的主檔名：原圖主檔名＋坐標系統（_TWD97、_UTM51N、_3857） */
export const defaultBaseName = (title: string, srid: number) =>
  `${title.replace(/\.[^.\\/]+$/, '') || 'image'}_${srid === 3826 ? 'TWD97' : isUtm(srid) ? sridName(srid).replace(' ', '') : srid}`

export type SourceImage = { data: Uint8ClampedArray | Uint8Array; width: number; height: number }

/**
 * 一段輸出列（y0 起 rows 列）每個像素中心對應的原圖 (欄, 列)：反方向轉換只在每 step 個像素的粗格網上算，中間雙線性內插
 */
export function sourceCoords(inverse: Fn, g: OutGrid, y0: number, rows: number, step = GRID_STEP): { col: Float64Array; row: Float64Array } {
  const W = g.width
  const nx: number[] = []
  for (let i = 0; i < W - 1; i += step) nx.push(i)
  nx.push(W - 1)
  const ny: number[] = []
  for (let j = y0; j < y0 + rows - 1; j += step) ny.push(j)
  ny.push(y0 + rows - 1)
  const cs = new Float64Array(nx.length * ny.length)
  const rs = new Float64Array(nx.length * ny.length)
  for (let b = 0; b < ny.length; b++) {
    const Y = g.maxY - (ny[b] + 0.5) * g.res
    for (let a = 0; a < nx.length; a++) {
      const [px, py] = inverse([g.minX + (nx[a] + 0.5) * g.res, Y])
      cs[b * nx.length + a] = px
      rs[b * nx.length + a] = -py
    }
  }
  const col = new Float64Array(W * rows)
  const row = new Float64Array(W * rows)
  let k = 0
  let b = 0
  const last = (n: number, len: number) => Math.min(n, len - 1)
  for (let j = y0; j < y0 + rows; j++) {
    while (b < ny.length - 2 && j > ny[b + 1]) b++
    const jb0 = ny[b]
    const jb1 = ny[last(b + 1, ny.length)]
    const ty = jb1 === jb0 ? 0 : (j - jb0) / (jb1 - jb0)
    let a = 0
    for (let i = 0; i < W; i++) {
      while (a < nx.length - 2 && i > nx[a + 1]) a++
      const ia0 = nx[a]
      const ia1 = nx[last(a + 1, nx.length)]
      const tx = ia1 === ia0 ? 0 : (i - ia0) / (ia1 - ia0)
      const r0 = b * nx.length
      const r1 = last(b + 1, ny.length) * nx.length
      const a1 = last(a + 1, nx.length)
      col[k] = (cs[r0 + a] * (1 - tx) + cs[r0 + a1] * tx) * (1 - ty) + (cs[r1 + a] * (1 - tx) + cs[r1 + a1] * tx) * ty
      row[k] = (rs[r0 + a] * (1 - tx) + rs[r0 + a1] * tx) * (1 - ty) + (rs[r1 + a] * (1 - tx) + rs[r1 + a1] * tx) * ty
      k++
    }
  }
  return { col, row }
}

/** 重新取樣的方法（使用者 2026-11-19：讓使用者選，預設雙線性） */
export type ResampleMethod = 'bilinear' | 'nearest'
export const RESAMPLE_METHODS: { value: ResampleMethod; label: string; note: string }[] = [
  { value: 'bilinear', label: t('edit.georefExport.bilinear'), note: t('edit.georefExport.photosOrthophotosLookSmoothSame') },
  { value: 'nearest', label: t('edit.georefExport.nearestNeighbor'), note: t('edit.georefExport.createsNoNewColorsSuits') },
]

/**
 * 重新取樣一段輸出列（y0 起 rows 列）：回傳 RGBA。原圖外的像素填 background。
 * inverse：平面坐標 → 原圖的像素平面 (欄, −列)
 */
export function resampleRows(src: SourceImage, inverse: Fn, g: OutGrid, y0: number, rows: number,
  background: [number, number, number, number] = [0, 0, 0, 0], method: ResampleMethod = 'bilinear', step = GRID_STEP): Uint8ClampedArray<ArrayBuffer> {
  const W = g.width
  const out = new Uint8ClampedArray(W * rows * 4)
  const { col: cols, row: rowsAt } = sourceCoords(inverse, g, y0, rows, step)
  const sw = src.width
  const sh = src.height
  const d = src.data
  let o = 0
  for (let k = 0; k < W * rows; k++) {
    const col = cols[k]
    const row = rowsAt[k]
    if (!(col >= 0 && col <= sw && row >= 0 && row <= sh)) {
      out[o] = background[0]; out[o + 1] = background[1]; out[o + 2] = background[2]; out[o + 3] = background[3]
      o += 4
      continue
    }
    if (method === 'nearest') {
      // 最近鄰：落在哪個像素就用那個像素（右邊、下邊的邊線算最後一個像素）
      const p = (Math.min(Math.floor(row), sh - 1) * sw + Math.min(Math.floor(col), sw - 1)) * 4
      for (let c = 0; c < 4; c++) out[o + c] = d[p + c]
    } else {
      bilinear(o, col, row)
    }
    if (background[3] === 255 && out[o + 3] < 255) {
      // JPG（不透明）：原圖本身有透明的地方疊在背景色上
      const al = out[o + 3] / 255
      for (let c = 0; c < 3; c++) out[o + c] = out[o + c] * al + background[c] * (1 - al)
      out[o + 3] = 255
    }
    o += 4
  }
  return out

  function bilinear(o: number, col: number, row: number) {
    // 雙線性：以像素中心為取樣點（欄 − 0.5、列 − 0.5），邊上的半個像素用最外圈的值
    const sx = col - 0.5
    const sy = row - 0.5
    let x0 = Math.floor(sx)
    let yy0 = Math.floor(sy)
    const fx = sx - x0
    const fy = sy - yy0
    let x1 = x0 + 1
    let yy1 = yy0 + 1
    if (x0 < 0) x0 = 0
    if (x1 < 0) x1 = 0
    if (x1 > sw - 1) x1 = sw - 1
    if (x0 > sw - 1) x0 = sw - 1
    if (yy0 < 0) yy0 = 0
    if (yy1 < 0) yy1 = 0
    if (yy1 > sh - 1) yy1 = sh - 1
    if (yy0 > sh - 1) yy0 = sh - 1
    const p00 = (yy0 * sw + x0) * 4
    const p10 = (yy0 * sw + x1) * 4
    const p01 = (yy1 * sw + x0) * 4
    const p11 = (yy1 * sw + x1) * 4
    const w00 = (1 - fx) * (1 - fy)
    const w10 = fx * (1 - fy)
    const w01 = (1 - fx) * fy
    const w11 = fx * fy
    for (let c = 0; c < 4; c++) out[o + c] = d[p00 + c] * w00 + d[p10 + c] * w10 + d[p01 + c] * w01 + d[p11 + c] * w11
  }
}
