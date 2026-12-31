// 輸出對位好的影像：在瀏覽器裡讀原圖、分段重新取樣、編碼、下載（決策紀錄第 35 條「輸出對位好的影像」）。
// 規則（範圍、解析度、取樣、世界檔）在 georefExport.ts；TIFF 編碼在 tiffWriter.ts。影像不上傳。
import { t } from '@/shared/i18n'
import { auxXmlText, formatInfo, outputNames, prjText, resampleRows, worldFileText, type ExportFormat, type ResampleMethod, type OutGrid, type SourceImage } from './georefExport'
import { encodeTiff } from './tiffWriter'
import type { Pt } from './georef'

export type ExportStage = 'decode' | 'resample' | 'encode'
export const STAGE_NAMES: Record<ExportStage, string> = { decode: t('edit.georefExport.readingOriginal'), resample: t('edit.georefExport.resampling'), encode: t('edit.georefExport.writingFile') }
export type ExportJob = {
  /** 原圖的像素（從原檔解碼，refImageLoad.ts 的 decodePixels；不要用主地圖上顯示的那張） */
  getSource: () => Promise<SourceImage>
  inverse: (p: Pt) => Pt
  /** 格網的平面坐標系統（寫進 GeoTIFF、.prj、.aux.xml） */
  srid: number
  grid: OutGrid
  format: ExportFormat
  /** 重新取樣的方法（使用者選，預設雙線性） */
  method: ResampleMethod
  /** JPG 品質 0～1 */
  quality: number
  baseName: string
  /** 另附 .aux.xml（GDAL、QGIS 自動認得坐標系統） */
  aux: boolean
  onProgress: (stage: ExportStage, done: number) => void
  signal: AbortSignal
}
export type OutFile = { name: string; blob: Blob }

const tick = () => new Promise((r) => setTimeout(r, 0))
// i18n-ok: 內部錯誤，畫面只看 name（AbortError）
const aborted = (s: AbortSignal) => { if (s.aborted) throw new DOMException('已取消', 'AbortError') }

export async function runExport(j: ExportJob): Promise<OutFile[]> {
  const { grid: g, format, signal } = j
  j.onProgress('decode', 0)
  const src = await j.getSource()
  aborted(signal)
  const names = outputNames(j.baseName, format, j.aux)
  const files: OutFile[] = []
  if (format === 'png' || format === 'jpg') {
    const bg: [number, number, number, number] = format === 'jpg' ? [255, 255, 255, 255] : [0, 0, 0, 0]
    const c = document.createElement('canvas')
    c.width = g.width
    c.height = g.height
    const ctx = c.getContext('2d')
    if (!ctx) throw new Error(t('edit.georefExport.browserCannotCreateCanvasLarge'))
    const step = 256
    for (let y0 = 0; y0 < g.height; y0 += step) {
      aborted(signal)
      const rows = Math.min(step, g.height - y0)
      const px = resampleRows(src, j.inverse, g, y0, rows, bg, j.method)
      ctx.putImageData(new ImageData(px, g.width, rows), 0, y0)
      j.onProgress('resample', (y0 + rows) / g.height)
      await tick()
    }
    j.onProgress('encode', 0)
    const blob = await new Promise<Blob | null>((r) => c.toBlob(r, format === 'jpg' ? 'image/jpeg' : 'image/png', j.quality))
    c.width = 0
    if (!blob) throw new Error(t('edit.georefExport.browserCannotWriteImageLarge'))
    files.push({ name: names[0], blob })
  } else {
    const blob = await encodeTiff({
      width: g.width, height: g.height, rowsPerStrip: 64, signal,
      strip: async (_i, y0, rows) => {
        const px = resampleRows(src, j.inverse, g, y0, rows, [0, 0, 0, 0], j.method)
        await tick()
        return px
      },
      onProgress: (done, total) => j.onProgress('resample', done / total),
      geo: format === 'geotiff' ? { minX: g.minX, maxY: g.maxY, res: g.res, epsg: j.srid } : undefined,
    })
    files.push({ name: names[0], blob })
  }
  if (formatInfo(format).world) {
    files.push({ name: names[1], blob: new Blob([worldFileText(g)], { type: 'text/plain' }) })
    files.push({ name: names[2], blob: new Blob([prjText(j.srid)], { type: 'text/plain' }) })
    if (j.aux) files.push({ name: names[3], blob: new Blob([auxXmlText(j.srid)], { type: 'application/xml' }) })
  }
  j.onProgress('encode', 1)
  return files
}

/** 一個一個下載（瀏覽器可能會問要不要允許這個網站下載多個檔案） */
export async function downloadFiles(files: OutFile[]) {
  for (const f of files) {
    const url = URL.createObjectURL(f.blob)
    const a = document.createElement('a')
    a.href = url
    a.download = f.name
    document.body.append(a)
    a.click()
    a.remove()
    setTimeout(() => URL.revokeObjectURL(url), 60_000)
    await new Promise((r) => setTimeout(r, 400))
  }
}
