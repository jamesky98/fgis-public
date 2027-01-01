// 輸出向量檔（開發期程第 11 項 V1；決策紀錄第 43 條）：編輯頁送要輸出的圖徵（平面坐標）、欄位定義與值，轉成 Shapefile（zip）、
// GeoJSON 或 GeoPackage 回傳，不留存。檢查與轉檔在套件 @jamesky98/gdal-vector（原始碼在 james-toolkit，不要在這裡另寫一份），
// 這裡只留本站的上限與訊息。訊息要和語言檔 srv.* 的樣板一字不差（前端 serverText 靠它翻譯）。
import {
  exportVector as convert, parseExportRequest as parse, VectorError,
  type CheckedExportRequest, type ErrorInfo, type ExportLayer, type Runner, type VectorWarning,
} from '@jamesky98/gdal-vector'

export type { ExportLayer, Runner }
export type { FieldType } from '@jamesky98/gdal-vector/names'
export type ExportRequest = CheckedExportRequest
export type ExportResult = { data: Buffer; contentType: string; warnings: string[] }

/** 一次送的上限（JSON）：同 nginx 的 client_max_body_size 50m；編輯頁在 48 MB 先擋 */
export const MAX_EXPORT_BYTES = 50 * 1024 * 1024
/** 圖徵總數上限（同讀入） */
export const MAX_EXPORT_FEATURES = 50_000
/** 同時最多 2 個：NAS 的 CPU、記憶體有限 */
const LIMITS = { maxLayers: 60, maxFeatures: MAX_EXPORT_FEATURES, maxConcurrent: 2, timeoutMs: 180_000 }

export class ExportError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

/** 套件的錯誤代碼 → 本站的訊息 */
function errorText({ code, layer, field, detail, max }: ErrorInfo): string {
  switch (code) {
    case 'busy': return '正在轉其他檔案，請稍候再試'
    case 'badFormat': return '格式只能是 Shapefile、GeoJSON、GeoPackage'
    case 'badSrs': return '坐標系統只能選 TWD97 TM2、TWD97 經緯度、TWD67 TM2、UTM'
    case 'badFrom': return '送來的坐標只能是 TWD97 TM2 或經緯度'
    case 'lonLatOnlyToLonLatOrUtm': return '經緯度的坐標只能輸出成經緯度或 UTM'
    case 'geojsonNoTwd67': return 'GeoJSON 只能輸出經緯度、TWD97 TM2、UTM'
    case 'badEncoding': return '文字編碼只能選 UTF-8、Big5'
    case 'badName': return '缺少檔名'
    case 'noExportLayers': return '沒有要輸出的圖層'
    case 'tooManyLayers': return `圖層太多（最多 ${max} 個）`
    case 'badLayer': return '圖層的內容不完整'
    case 'badLayerSrid': return '圖層的坐標系統只能是 TWD97 TM2、UTM、3857'
    case 'twd67OnlyFromTwd97': return 'TWD67 TM2 只能由 TWD97 TM2 輸出'
    case 'tooManyFields': return `欄位最多 ${max} 個`
    case 'badFieldName': return '欄位名稱要有 1～64 個字'
    case 'fieldNameChars': return `欄位「${field}」的名稱不能有雙引號、反斜線：請先改名再輸出`
    case 'badFieldType': return `欄位「${field}」的型別不對`
    case 'badFieldSize': return `欄位「${field}」的長度或小數位不對`
    case 'duplicateField': return `欄位「${field}」重複`
    case 'badFeature': return '圖徵的幾何或值不對'
    case 'mixedGeometry': return `圖層「${layer}」的幾何種類混在一起：Shapefile 一個檔只能一種`
    case 'tooManyFeatures': return `圖徵太多（超過 ${MAX_EXPORT_FEATURES.toLocaleString('en-US')} 筆）：請分幾次輸出`
    case 'noExportFeatures': return '沒有要輸出的圖徵'
    case 'duplicateLayer': return `圖層名稱「${layer}」重複`
    case 'convertFailed': return `圖層「${layer}」轉不出來${detail ? `（${detail}）` : ''}`
    default: return code   // 讀入才有的代碼、沒裝 GDAL：到不了使用者
  }
}

/** GDAL 的警告換成看得懂的說明（其他的照原文，前面加圖層名稱） */
export function warningText(w: VectorWarning): string {
  const { layer, detail } = w as { layer: string; detail: string }
  if (w.code === 'notInBig5') return `圖層「${layer}」有些字 Big5 沒有（罕用字、表情符號等），這些字在檔案裡會不見；要保留請改用 UTF-8`
  if (w.code === 'truncated') return `圖層「${layer}」有文字超過欄位長度，被截掉了（${detail}）`
  return `圖層「${layer}」：${detail}`
}

/** 檢查送來的內容；不對回說明（400） */
export function parseExportRequest(body: unknown): ExportRequest | { error: string } {
  const r = parse(body, LIMITS)
  return 'error' in r ? { error: errorText(r.error) } : r
}

const STATUS: Partial<Record<ErrorInfo['code'], number>> = { busy: 429, convertFailed: 422 }

export async function exportVector(req: ExportRequest, run?: Runner): Promise<ExportResult> {
  try {
    const r = await convert(req, { limits: LIMITS, run })
    return { ...r, warnings: r.warnings.map(warningText) }
  } catch (e) {
    if (!(e instanceof VectorError) || e.code === 'gdalMissing') throw e
    throw new ExportError(errorText(e.info), STATUS[e.code] ?? 400)
  }
}
