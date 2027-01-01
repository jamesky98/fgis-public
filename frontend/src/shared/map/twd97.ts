// TWD97 TM2（EPSG:3826）與地圖（EPSG:3857）的換算（臺灣的平面坐標；其他地方是 UTM，見 localCoord.ts）。
// 使用者輸入與看到的坐標走 localCoord.ts（當地坐標系統）；距離走 geodesic.ts（橢球面）。
// 定義與換算在套件 @jamesky98/taiwan-crs（與 PostGIS spatial_ref_sys 的 3826 相同）；這裡只多做一件事：
// 向 OpenLayers 登記 3826，影像重投影要用（套件不會動 proj4 的全域定義）。
import { convert, projDef, type XY } from '@jamesky98/taiwan-crs'
import proj4 from 'proj4'
import { register } from 'ol/proj/proj4'
import { get as getProjection } from 'ol/proj'

proj4.defs('EPSG:3826', projDef(3826))
if (!getProjection('EPSG:3826')) register(proj4)

export type { XY }

/** 地圖坐標（3857）→ TWD97（X 東、Y 北，公尺） */
export const toTwd97 = (c: readonly number[]): XY => convert(c, 3857, 3826)

/** TWD97 → 地圖坐標（3857） */
export const fromTwd97 = (xy: readonly number[]): XY => convert(xy, 3826, 3857)
