// 在瀏覽器寫 TIFF／GeoTIFF（輸出對位好的影像；決策紀錄第 35 條「輸出對位好的影像」）。
// - RGBA、每色 8 位元、ExtraSamples＝2（非預乘的透明度），分條（strip）存放，Deflate 壓縮（Compression＝8，zlib 格式；瀏覽器內建 CompressionStream）。
// - GeoTIFF：ModelPixelScale、ModelTiepoint（左上角像素的左上角＝(minX, maxY)）、GeoKeyDirectory
//   （GTModelType＝投影坐標、GTRasterType＝PixelIsArea、ProjectedCSType＝EPSG 代碼）。不帶 geo 就是一般的 TIFF（配 .tfw）。
// - 每一條壓縮好就丟進 Blob 的片段，不把整張影像留在記憶體；IFD 放在最後（檔頭指過去）。經典 TIFF，檔案要小於 4 GB。
import { t } from '@/shared/i18n'

export type TiffGeo = { minX: number; maxY: number; res: number; epsg: number }
export type TiffInput = {
  width: number
  height: number
  rowsPerStrip: number
  /** 第 index 條（從第 y0 列起 rows 列）的 RGBA 位元組 */
  strip: (index: number, y0: number, rows: number) => Uint8Array | Uint8ClampedArray | Promise<Uint8Array | Uint8ClampedArray>
  geo?: TiffGeo
  /** 預設 true（Deflate）；false＝不壓縮 */
  compress?: boolean
  onProgress?: (done: number, total: number) => void
  signal?: AbortSignal
}

/** zlib 格式的 Deflate（TIFF Compression＝8） */
export async function deflate(data: Uint8Array): Promise<Uint8Array> {
  const stream = new Blob([data as BlobPart]).stream().pipeThrough(new CompressionStream('deflate'))
  return new Uint8Array(await new Response(stream).arrayBuffer())
}

const SHORT = 3
const LONG = 4
const DOUBLE = 12
type Entry = { tag: number; type: number; values: number[] }

export async function encodeTiff(o: TiffInput): Promise<Blob> {
  const compress = o.compress ?? true
  const n = Math.ceil(o.height / o.rowsPerStrip)
  const parts: BlobPart[] = []
  const offsets: number[] = []
  const counts: number[] = []
  let pos = 8
  parts.push(new Uint8Array(8))   // 檔頭，最後再填 IFD 位置
  for (let i = 0; i < n; i++) {
    // i18n-ok: 內部錯誤，畫面只看 name（AbortError）
    if (o.signal?.aborted) throw new DOMException('已取消', 'AbortError')
    const y0 = i * o.rowsPerStrip
    const rows = Math.min(o.rowsPerStrip, o.height - y0)
    const raw = await o.strip(i, y0, rows)
    if (raw.length !== o.width * rows * 4) throw new Error(t('edit.georefExport.stripHasWrongSizeShould', { i: i + 1, n: raw.length, rows: o.width * rows * 4 }))
    const data = compress ? await deflate(new Uint8Array(raw.buffer, raw.byteOffset, raw.byteLength)) : new Uint8Array(raw)
    offsets.push(pos)
    counts.push(data.length)
    parts.push(data as BlobPart)
    pos += data.length
    if (pos % 2) { parts.push(new Uint8Array(1)); pos += 1 }   // 下一段對齊到偶數位置
    o.onProgress?.(i + 1, n)
  }

  const entries: Entry[] = [
    { tag: 256, type: LONG, values: [o.width] },
    { tag: 257, type: LONG, values: [o.height] },
    { tag: 258, type: SHORT, values: [8, 8, 8, 8] },
    { tag: 259, type: SHORT, values: [compress ? 8 : 1] },
    { tag: 262, type: SHORT, values: [2] },              // RGB
    { tag: 273, type: LONG, values: offsets },
    { tag: 277, type: SHORT, values: [4] },
    { tag: 278, type: LONG, values: [o.rowsPerStrip] },
    { tag: 279, type: LONG, values: counts },
    { tag: 284, type: SHORT, values: [1] },              // 交錯存放（RGBARGBA…）
    { tag: 338, type: SHORT, values: [2] },              // 第 4 個樣本是非預乘的透明度
  ]
  if (o.geo) {
    const g = o.geo
    entries.push(
      { tag: 33550, type: DOUBLE, values: [g.res, g.res, 0] },
      { tag: 33922, type: DOUBLE, values: [0, 0, 0, g.minX, g.maxY, 0] },
      // GeoKeyDirectory：版本 1.1.0、3 個鍵；1024 GTModelType＝1（投影）、1025 GTRasterType＝1（PixelIsArea）、3072 ProjectedCSType
      { tag: 34735, type: SHORT, values: [1, 1, 0, 3, 1024, 0, 1, 1, 1025, 0, 1, 1, 3072, 0, 1, g.epsg] },
    )
  }
  entries.sort((a, b) => a.tag - b.tag)

  // IFD：2＋12×項數＋4，之後是放不進 4 位元組的值
  const size = (e: Entry) => e.values.length * (e.type === DOUBLE ? 8 : e.type === LONG ? 4 : 2)
  const ifdStart = pos
  const ifdLen = 2 + entries.length * 12 + 4
  let extra = ifdStart + ifdLen
  const extraOf = new Map<Entry, number>()
  for (const e of entries) {
    if (size(e) > 4) {
      extraOf.set(e, extra)
      extra += size(e)
      if (extra % 2) extra += 1
    }
  }
  const buf = new ArrayBuffer(extra - ifdStart)
  const v = new DataView(buf)
  v.setUint16(0, entries.length, true)
  const put = (at: number, type: number, x: number) => {
    if (type === SHORT) v.setUint16(at, x, true)
    else if (type === LONG) v.setUint32(at, x, true)
    else v.setFloat64(at, x, true)
  }
  entries.forEach((e, k) => {
    const at = 2 + k * 12
    v.setUint16(at, e.tag, true)
    v.setUint16(at + 2, e.type, true)
    v.setUint32(at + 4, e.values.length, true)
    const w = e.type === DOUBLE ? 8 : e.type === LONG ? 4 : 2
    if (extraOf.has(e)) {
      const off = extraOf.get(e)!
      v.setUint32(at + 8, off, true)
      e.values.forEach((x, i) => put(off - ifdStart + i * w, e.type, x))
    } else {
      e.values.forEach((x, i) => put(at + 8 + i * w, e.type, x))
    }
  })
  v.setUint32(2 + entries.length * 12, 0, true)   // 沒有下一個 IFD
  if (extra > 0xffffffff) throw new Error(t('edit.georefExport.tiffOver4Gb'))

  const head = new DataView(new ArrayBuffer(8))
  head.setUint8(0, 0x49)
  head.setUint8(1, 0x49)   // II：little-endian
  head.setUint16(2, 42, true)
  head.setUint32(4, ifdStart, true)
  parts[0] = new Uint8Array(head.buffer)
  parts.push(new Uint8Array(buf))
  return new Blob(parts, { type: 'image/tiff' })
}
