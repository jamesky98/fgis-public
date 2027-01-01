// 操作用的當地坐標系統（決策紀錄第 1 條；開發期程第 23 項 E）：右鍵選單的坐標、輸入坐標、位移、臨時圖層讀入與輸出的預設。
// 資料庫與系統圖徵一律經緯度，這裡只換畫面上的數字。
//
// 換算、選帶、輸入檢查在套件 @jamesky98/taiwan-crs（原始碼在 james-toolkit；後端 crs.ts 用同一個），不要在這裡另寫一份。
// 這裡只接上本站的東西：帳號偏好（localPref）、畫面文字、地圖坐標（3857）、OpenLayers 的登記，以及本站允許的坐標系統。
// 「自動」的範圍與可用的清單和資料庫相同（core.local_srid_at、core.local_crs_ok、core.plane_crs_ok），換套件版本時要一起看。
// TWD67（3828）是 TWD97 TM2 平移。refImageLoad.ts 給影像用的七參數和它差到 2 m，不能混用，否則輸入的坐標和輸出的檔對不起來。
import {
  activeSrid as activeSridFor, centralMeridian, convert, covers, formatLatLon, formatPlane, isUtm, parseLatLon as parseLatLonText, parsePlane, projDef,
  sridAt, sridFor, sridName, utmChoices as utmChoicesFor, type XY,
} from '@jamesky98/taiwan-crs'
import proj4 from 'proj4'
import { toLonLat } from 'ol/proj'
import { register } from 'ol/proj/proj4'
import { t } from '@/shared/i18n'
import { localPref } from '../localPref'
import './twd97' // 向 OpenLayers 登記 3826

export { isUtm, localPref, sridName }

// ---------------------------------------------------------------- 本站允許的坐標系統（和資料庫的 CHECK 一致；套件認得的比較多，例如 3825）

/** 能選來操作的。同 core.local_crs_ok、後端 crs.ts */
export const isLocalSrid = (n: unknown): n is number => n === 3826 || n === 3828 || isUtm(n)
/** 平面坐標能用的（臨時圖層、影像與向量檔對位的內部坐標系統；決策紀錄第 1 條 F2）：3826、UTM，跨太多帶時用 3857。同 core.plane_crs_ok、後端 crs.ts */
export const isPlaneSrid = (n: unknown): n is number => n === 3826 || n === 3857 || isUtm(n)
/** 舊的工作檔、定位檔、交換檔沒有記坐標系統：都是 TWD97 TM2 */
export const planeSridOf = (n: unknown): number => (isPlaneSrid(n) ? n : 3826)

// ---------------------------------------------------------------- 選哪一個

/** 自動：同 core.local_srid_at */
export const localSridAt = sridAt
/** 這個位置能不能用這個平面坐標系統（3857 哪裡都可以） */
export const planeCovers = covers
/** 這個範圍（經緯度的西、南、東、北）用哪一個：照中心自動選，跨得太寬就用 3857 */
export const planeSridFor = ([w, s, e, n]: readonly number[]): number => sridFor([w, s, e, n])
/** 地圖坐標（3857）的那一點用哪一個平面坐標系統 */
export function planeSridAtMap(c: readonly number[]): number {
  const [lon, lat] = toLonLat([c[0], c[1]])
  return sridAt(lon, lat)
}
export const planeCoversMap = (srid: number, c: readonly number[]) => covers(srid, toLonLat([c[0], c[1]])[0])

/** UTM 帶的中央經線 */
export const utmCentral = (srid: number): number => centralMeridian(srid)!

/** 在這個位置實際用哪一個：帳號偏好在這裡能用就用偏好，否則自動 */
export const activeSrid = (lon: number, lat: number, pref: number | null = localPref.value): number => activeSridFor(lon, lat, pref)

/** 地圖坐標（3857）的那一點用哪一個 */
export function activeSridAtMap(c: number[], pref: number | null = localPref.value): number {
  const [lon, lat] = toLonLat(c)
  return activeSrid(lon, lat, pref)
}

/** 這個位置附近的 UTM 帶，加上目前用的；讀入、輸出的選單用 */
export const utmChoices = (lon: number, lat: number, pref: number | null = localPref.value): number[] => utmChoicesFor(lon, lat, pref)

/** 名稱與 EPSG 代碼（選單用） */
export const sridLabel = (srid: number) => sridName(srid) + t('common.paren', { text: `EPSG:${srid}` })

// ---------------------------------------------------------------- 換算

/**
 * 交給 OpenLayers 重投影的（UTM 的參考影像）：用 proj4 的定義登記，不用 OpenLayers 內建的（帶的邊緣差到 0.5 mm）。
 * proj4 2.22 自帶 UTM 的定義，twd97.ts 的 register 已一併登記，所以平常走不到下面兩行；留著是以防 proj4 拿掉它們
 */
export function ensureUtmProjection(srid: number) {
  const code = `EPSG:${srid}`
  if (!isUtm(srid) || proj4.defs(code)) return
  proj4.defs(code, projDef(srid))
  register(proj4)
}
/** 兩個平面坐標系統之間的換算 */
export const convertPlane = convert
/** 地圖坐標（3857）→ 當地坐標 */
export const mapToLocal = (c: readonly number[], srid: number): XY => convert(c, 3857, srid)
/** 當地坐標 → 地圖坐標（3857） */
export const localToMap = (p: readonly number[], srid: number): XY => convert(p, srid, 3857)

// ---------------------------------------------------------------- 文字

/** 經緯度文字：緯度在前（Google 地圖等貼上就能找），小數 8 位（約 1 mm；決策紀錄第 1 條：至少 8 位才有公分級） */
export const formatLonLat = formatLatLon

/** 當地坐標：X（東）在前、Y（北），公尺到小數 3 位 */
export const localCoord = (lon: number, lat: number, srid = activeSrid(lon, lat)): { srid: number; name: string; text: string } =>
  ({ srid, name: sridName(srid), text: formatPlane(convert([lon, lat], 4326, srid)) })

/** 解析編輯者輸入的當地坐標（回坐標或畫面文字）。範圍在套件的 planeRange，訊息裡的數字要和它一致（localCoord.test.ts 檢查） */
export function parseLocal(xText: string, yText: string, srid: number): XY | { error: string } {
  const r = parsePlane(String(xText), String(yText), srid)
  if (!('error' in r)) return r
  const crs = sridName(srid)
  if (r.error === 'notNumber') return { error: t('localCrs.enterNumbers', { crs }) }
  if (r.error === 'looksLikeLonLat') return { error: t('localCrs.looksLikeLonLat', { crs }) }
  if (r.error === 'swapped') return { error: t('localCrs.swapped') }
  return { error: isUtm(srid) ? t('localCrs.outsideUtm', { crs }) : t('localCrs.outsideTaiwan', { crs }) }
}
/** 解析經緯度（緯度、經度；EPSG:4326）→ 地圖坐標的經緯度 */
export function parseLatLon(latText: string, lonText: string): { lon: number; lat: number } | { error: string } {
  const r = parseLatLonText(String(latText), String(lonText))
  if (!('error' in r)) return r
  return { error: r.error === 'notNumber' ? t('localCrs.enterLatLon') : t('localCrs.latLonRange') }
}
