// 用臨時圖層的形狀改系統圖徵（決策紀錄第 48 條第 6 節，使用者 2026-12-05）：
// 取代形狀＝整個換成臨時形狀（面換面、線換線）；改一段邊＝臨時的線當成「重畫一段邊」的那條線（規則同 reshape.ts，不另寫）。
// 坐標都是地圖的（EPSG:3857），組好的形狀放回地圖，照舊按存檔經由 edit.shape 寫入。
import { t } from '@/shared/i18n'
import { partsOf, type Part, type Result as PartResult, type Shape } from './parts'
import { pathsOf, type LineResult, type Path } from './lineParts'
import { reshapeParts, reshapePaths } from './reshape'

export type TempShapeMode = 'replace' | 'reshape'
export type Geo = { type: string; coordinates: unknown }

const isArea = (s: string) => s === 'Polygon' || s === 'MultiPolygon'
const isLine = (s: string) => s === 'LineString' || s === 'MultiLineString'

/** 系統圖徵目前的形狀 sys、臨時形狀 tmp → 新的面（parts）或線（paths）；tol 是地圖單位 */
export function tempToSystem(mode: TempShapeMode, sys: Geo, tmp: Geo, tol: number): { parts: PartResult } | { lines: LineResult } | { error: string } {
  if (!isArea(sys.type) && !isLine(sys.type)) return { error: t('edit.tempShape.sysKind') }
  if (mode === 'replace') {
    if (isArea(sys.type) && isArea(tmp.type)) return { parts: { parts: partsOf(tmp as Shape) } }
    if (isLine(sys.type) && isLine(tmp.type)) return { lines: { paths: pathsOf(tmp.type as 'LineString', tmp.coordinates as Path) } }
    return { error: t('edit.tempShape.kindMismatch') }
  }
  // 改一段邊：臨時形狀要是一條線（只有一段）
  let line: Path | null = null
  if (tmp.type === 'LineString') line = tmp.coordinates as Path
  else if (tmp.type === 'MultiLineString' && (tmp.coordinates as Path[]).length === 1) line = (tmp.coordinates as Path[])[0]
  if (!line || line.length < 2) return { error: t('edit.tempShape.needLine') }
  if (isArea(sys.type)) return { parts: reshapeParts(partsOf(sys as Shape) as Part[], line, tol) }
  return { lines: reshapePaths(pathsOf(sys.type as 'LineString', sys.coordinates as Path), line, tol) }
}
