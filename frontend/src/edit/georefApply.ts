// 用一組方法與控制點把影像放上主地圖（開發期程第 4 項 3b；決策紀錄第 35 條）：執行對位（georefSession.ts）與
// 載入時依 SHA-256 自動接回存過的定位檔（refImageLoad.ts，3b2）共用，規則只寫這一份：
// 算轉換 → 翻摺檢查（96×96 格）→ 做成主地圖的圖層。
import { t } from '@/shared/i18n'
import { foldCheck, orientationSign, toPlane, type Pt } from './georef'
import { analyze, isComplete, methodName, type AlignMethod, type Analysis, type Gcp } from './georefTable'
import { fileTransform, planeSridOfFile, registerWarp, warpedExtent3857, warpedLayer } from './georefLayer'
import type { GeoTransform } from './refImage'

export type AlignFailure = { step: 'fit' | 'fold'; title: string; detail: string }
type Transform = NonNullable<Analysis['transform']>

/** 影像帶的坐標（GeoTIFF 內含或世界檔）當「檔案坐標」轉換；沒有是 null */
export function fileTransformOf(gt: GeoTransform | null, epsg: number | null, srid: number) {
  return gt && epsg ? fileTransform(gt, epsg, srid) : null
}
type Placed = { geoTransform: GeoTransform | null; epsg: number | null; width: number; height: number }
/** 影像對位用的平面坐標系統：存過而且有目標點的照紀錄；否則照檔案坐標的位置；都沒有是 null（由第一個目標點決定） */
export function imageSrid(img: Placed, rec: { points: Gcp[]; srid: number } | null): number | null {
  if (rec?.points.some(isComplete)) return rec.srid
  return img.geoTransform && img.epsg ? planeSridOfFile(img.geoTransform, img.epsg, img.width, img.height) : null
}

/** 翻摺檢查（執行時 96×96 格）：有折疊回錯誤訊息（最接近折疊處的兩個點號），沒有回 null */
export function foldFailure(transform: Transform, points: Gcp[], width: number, height: number, cells = 96): AlignFailure | null {
  const use = points.filter((p) => isComplete(p) && p.enabled)
  const src: Pt[] = use.map((p) => toPlane(p.col, p.row))
  const dst: Pt[] = use.map((p) => [p.x!, p.y!])
  const fold = foldCheck(transform.forward, width, height, orientationSign(src, dst), cells)
  if (!fold.folded) return null
  const near = fold.at ? use.map((p, i) => ({ no: p.no, d: Math.hypot(src[i][0] - fold.at![0], src[i][1] - fold.at![1]) })).sort((x, y) => x.d - y.d).slice(0, 2).map((x) => x.no).sort((x, y) => x - y) : []
  return near.length === 2
    ? { step: 'fold', title: t('edit.georef.imageFoldsBetween', { near: near[0], near2: near[1] }), detail: t('edit.georef.theseTwoPointsOppositeOrder') }
    : { step: 'fold', title: t('edit.georef.imageFoldsOverSomewhere'), detail: t('edit.georef.someControlPointsOppositeRelative') }
}

/** 算轉換並檢查翻摺：可以放上地圖回轉換與實際用的方法，不行回原因 */
export function checkAlign(method: AlignMethod, points: Gcp[], fileT: ReturnType<typeof fileTransformOf>, width: number, height: number):
  { transform: Transform; methodUsed: AlignMethod } | AlignFailure {
  const a = analyze(method, points, fileT, Number.POSITIVE_INFINITY, { width, height })
  if (!a.transform) return { step: 'fit', title: t('edit.georef.noTransformationCanComputed'), detail: a.error ?? a.countText }
  return foldFailure(a.transform, points, width, height) ?? { transform: a.transform, methodUsed: a.methodUsed ?? method }
}

/** 對位後主地圖上的圖層與範圍 */
export function alignedLayer(id: string, url: string, width: number, height: number, transform: Transform, zIndex: number, srid: number) {
  const proj = registerWarp(id, width, height, transform, srid)
  return { layer: warpedLayer(url, width, height, proj, zIndex), extent3857: warpedExtent3857(transform.forward, width, height, srid) }
}

/** 臨時圖層上那一列的說明：「800×600；控制點對位（TPS，6 點；2026/11/19 12:40）」 */
export function alignedNote(width: number, height: number, methodUsed: AlignMethod, points: Gcp[], savedAt: string): string {
  const n = points.filter((p) => p.enabled && isComplete(p)).length
  const name = methodName(methodUsed)
  return t('edit.georef.controlPointGeoreferencingPoints', { width, height, name, n, savedAt })
}
