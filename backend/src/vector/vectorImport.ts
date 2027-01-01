// 讀入向量檔（編輯頁左側欄的臨時圖層，決策紀錄第 17 條 2026-10-20 補充第 1、2、4 點；開發期程「左側欄第 2 步」）。
// 轉檔與安全限制在套件 @jamesky98/gdal-vector（原始碼在 james-toolkit，不要在這裡另寫一份），這裡只留本站的上限與訊息。
// 訊息要和語言檔 srv.* 的樣板一字不差（前端 serverText 靠它翻譯）。
import { importVector as convert, VectorError, type ImportEncoding, type ImportLayer, type ImportSrs, type Runner, type VectorWarning } from '@jamesky98/gdal-vector'

export type { ImportEncoding, ImportLayer, ImportSrs, Runner }
export type ImportResult = { layers: ImportLayer[]; warnings: string[] }

export const MAX_IMPORT_BYTES = 30 * 1024 * 1024
/** 同時最多 2 個：NAS 的 CPU、記憶體有限 */
const LIMITS = { maxLayers: 20, maxFeatures: 50_000, maxConcurrent: 2, timeoutMs: 120_000 }

export class ImportError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

const crsHint = (srsFrom: 'file' | 'chosen') => (srsFrom === 'file' ? '檔案記錄的坐標系統可能不對' : '可能坐標系統選錯了')

function warningText(w: VectorWarning): string {
  switch (w.code) {
    case 'tooManyLayers': return `圖層太多：只讀前 ${w.max} 個（共 ${w.total} 個）`
    case 'noCadColor': return `圖層「${w.layer}」讀不到 CAD 顏色：${w.detail || '原因不明'}`
    case 'layerName': return `圖層「${w.layer}」的名稱以減號開頭，沒有載入：請改名再讀`
    case 'countMismatch': return `圖層「${w.layer}」轉不出來：${`平面坐標與經緯度的筆數不同（${w.plane}／${w.lonLat}）`}`
    case 'transformFailed': return `圖層「${w.layer}」有 ${w.count} 筆坐標轉換失敗，沒有載入：${crsHint(w.srsFrom)}`
    case 'notLonLat': return `圖層「${w.layer}」的坐標不是合理的經緯度，沒有載入：${crsHint(w.srsFrom)}`
    default: return `圖層「${w.layer}」轉不出來：${w.detail || '原因不明'}`
  }
}

/** 套件的錯誤代碼 → 本站的訊息與狀態碼；不是給使用者看的照原樣丟 */
function toImportError(e: unknown): unknown {
  if (!(e instanceof VectorError)) return e
  const { detail, warnings = [] } = e.info
  switch (e.code) {
    case 'unsupportedFile': return new ImportError('只能讀 DGN、DXF、GeoJSON、KML、KMZ、Shapefile（壓成 zip）', 400)
    case 'emptyFile': return new ImportError('檔案是空的', 400)
    case 'busy': return new ImportError('正在轉其他檔案，請稍候再試', 429)
    case 'unreadableDgn': return new ImportError('讀不了這個 DGN：可能是 V8 版（開放的轉檔工具只讀得了 V7）。請在 MicroStation 另存成 DXF 或 V7 的 DGN 再讀', 422)
    case 'unreadable': return new ImportError(`讀不了這個檔案${detail ? `（${detail}）` : ''}`, 422)
    case 'noShapefileInZip': return new ImportError('zip 裡沒有 Shapefile（要把 .shp、.shx、.dbf，有的話連 .prj 一起壓進去）', 422)
    case 'noLayers': return new ImportError('檔案裡沒有圖層', 422)
    case 'tooManyFeatures': return new ImportError(`圖徵太多（超過 ${LIMITS.maxFeatures.toLocaleString('en-US')} 筆）：請先在 CAD／GIS 軟體裡裁成小範圍再讀`, 422)
    case 'nothingLoaded': return new ImportError(warnings.map(warningText).join('；') || '沒有可以顯示的圖層', 422)
    default: return e
  }
}

export async function importVector(data: Buffer, fileName: string, srs: ImportSrs, encoding: ImportEncoding, run?: Runner): Promise<ImportResult> {
  try {
    const r = await convert(data, fileName, { srs, encoding, limits: LIMITS, run })
    return { layers: r.layers, warnings: r.warnings.map(warningText) }
  } catch (e) {
    throw toImportError(e)
  }
}
