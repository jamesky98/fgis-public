// TWD97 TM2（EPSG:3826）與地圖（EPSG:3857）的換算：輸入坐標放輔助點、量距離用（使用者要求，2026-10-11）。
// 距離一律在 3826 上算（公尺，決策紀錄第 1 條）：3857 直接量在臺灣多約 10%，球面公式也有千分之幾的誤差。
// 定義與 PostGIS spatial_ref_sys 的 3826 相同（GRS80、TWD97 與 WGS84 視為一致）。
import { t } from '@/shared/i18n'
import proj4 from 'proj4'
import { register } from 'ol/proj/proj4'
import { get as getProjection, transform } from 'ol/proj'

proj4.defs('EPSG:3826', '+proj=tmerc +lat_0=0 +lon_0=121 +k=0.9999 +x_0=250000 +y_0=0 +ellps=GRS80 +towgs84=0,0,0,0,0,0,0 +units=m +no_defs +type=crs')
if (!getProjection('EPSG:3826')) register(proj4)

export type XY = [number, number]

/** 地圖坐標（3857）→ TWD97（X 東、Y 北，公尺） */
export function toTwd97(c: number[]): XY {
  return transform(c, 'EPSG:3857', 'EPSG:3826') as XY
}

/** TWD97 → 地圖坐標（3857） */
export function fromTwd97(xy: number[]): XY {
  return transform(xy, 'EPSG:3826', 'EPSG:3857') as XY
}

/** 兩個地圖坐標之間的距離（公尺，在 TWD97 上量） */
export function distanceTwd97(a: number[], b: number[]): number {
  const p = toTwd97(a)
  const q = toTwd97(b)
  return Math.hypot(p[0] - q[0], p[1] - q[1])
}

/**
 * 解析編輯者輸入的 TWD97 坐標。常見的錯：X、Y 對調、輸入經緯度、少打一位數，
 * 都會落在臺灣範圍外，直接說哪裡不對（範圍：X 0～500,000、Y 2,300,000～2,950,000：本島與澎湖；金門、馬祖用另一個投影帶 EPSG:3825，不支援）
 */
export function parseTwd97(xText: string, yText: string): XY | { error: string } {
  const x = Number(String(xText).replace(/[,\s]/g, ''))
  const y = Number(String(yText).replace(/[,\s]/g, ''))
  if (!String(xText).trim() || !String(yText).trim() || !Number.isFinite(x) || !Number.isFinite(y)) {
    return { error: t('twd97.enterNumbersTwd97CoordinatesMeters') }
  }
  if (x > 2_300_000 && y < 500_000) return { error: t('twd97.xYSeemSwappedX') }
  if (Math.abs(x) <= 180 && Math.abs(y) <= 90) return { error: t('twd97.looksLikeLongitudeLatitudeEnter') }
  if (x < 0 || x > 500_000 || y < 2_300_000 || y > 2_950_000) return { error: t('twd97.coordinatesOutsideTaiwanSTwd97') }
  return [x, y]
}
