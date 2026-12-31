// TWD97 TM2（EPSG:3826）與地圖（EPSG:3857）的換算（臺灣的平面坐標；其他地方是 UTM，見 localCoord.ts）。
// 使用者輸入與看到的坐標走 localCoord.ts（當地坐標系統）；距離走 geodesic.ts（橢球面）。
// 定義與 PostGIS spatial_ref_sys 的 3826 相同（GRS80、TWD97 與 WGS84 視為一致）。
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
