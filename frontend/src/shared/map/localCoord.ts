// 操作用的當地坐標系統（決策紀錄第 1 條；開發期程第 23 項 E）：右鍵選單的坐標、輸入坐標、位移、臨時圖層讀入與輸出的預設。
// 資料庫與系統圖徵一律經緯度，這裡只換畫面上的數字。
// 偏好存在帳號（auth.app_user.local_srid，0130；null＝自動）。「自動」照 core.local_srid_at：臺灣（經度 118～122.5、
// 緯度 21.5～26.5）用 TWD97 TM2（EPSG:3826），其他地方用該點的 UTM 帶（WGS84，北半球 326xx、南半球 327xx）。範圍與資料庫相同，兩邊一起改。
// 換算一律用 proj4：OpenLayers 內建的 UTM 在帶的邊緣差到 0.5 mm（2026-12-03 與 PROJ 比），proj4 差 1e-9 m。
// TWD67（3828）照資料庫與 GDAL 的做法：TWD97 TM2 平移（E −828.589、N +206.915）。refImageLoad.ts 給影像用的七參數
// 和它差到 2 m，這裡不能用，否則輸入的坐標和輸出的檔對不起來。
import { t } from '@/shared/i18n'
import proj4 from 'proj4'
import { toLonLat } from 'ol/proj'
import { register } from 'ol/proj/proj4'
import { localPref } from '../localPref'
import { fromTwd97, toTwd97, type XY } from './twd97'

const TWD67_SHIFT: XY = [-828.589, 206.915]

export const isUtm = (n: number) => Number.isInteger(n) && ((n >= 32601 && n <= 32660) || (n >= 32701 && n <= 32760))
/** 同 core.local_crs_ok、後端 crs.ts */
export const isLocalSrid = (n: unknown): n is number => typeof n === 'number' && (n === 3826 || n === 3828 || isUtm(n))

const inTaiwan = (lon: number, lat: number) => lon >= 118 && lon <= 122.5 && lat >= 21.5 && lat <= 26.5

const utmAt = (lon: number, lat: number) => (lat >= 0 ? 32600 : 32700) + Math.min(60, Math.max(1, Math.floor((lon + 180) / 6) + 1))

/** 自動：同 core.local_srid_at */
export function localSridAt(lon: number, lat: number): number {
  return inTaiwan(lon, lat) ? 3826 : utmAt(lon, lat)
}

// ---------------------------------------------------------------- 平面坐標（臨時圖層、影像與向量檔對位的內部坐標系統；決策紀錄第 1 條 F2）

/** 平面坐標能用的：當地的（3826、UTM）；資料跨太多帶時用網頁地圖（3857）。同資料庫 core.plane_crs_ok、後端 crs.ts */
export const isPlaneSrid = (n: unknown): n is number => typeof n === 'number' && (n === 3826 || n === 3857 || isUtm(n))
/** 舊的工作檔、定位檔、交換檔沒有記坐標系統：都是 TWD97 TM2 */
export const planeSridOf = (n: unknown): number => (isPlaneSrid(n) ? n : 3826)
/** 離中央經線幾度以內可以用（再遠 UTM、TM2 變形太大；離 90 度附近算不回來） */
export const PLANE_MAX_DEG = 9
const centralOf = (srid: number) => (srid === 3826 ? 121 : utmCentral(srid))
/** 這個位置能不能用這個平面坐標系統（3857 哪裡都可以） */
export function planeCovers(srid: number, lon: number): boolean {
  return srid === 3857 || Math.abs(((lon - centralOf(srid) + 540) % 360) - 180) <= PLANE_MAX_DEG
}
/** 這個範圍（經緯度的西、南、東、北）用哪一個：照中心自動選，跨得太寬就用 3857。同後端 crs.ts 的 planeSridFor */
export function planeSridFor([w, s, e, n]: readonly number[]): number {
  const srid = localSridAt((w + e) / 2, (s + n) / 2)
  return planeCovers(srid, w) && planeCovers(srid, e) ? srid : 3857
}
/** 地圖坐標（3857）的那一點、那個範圍用哪一個 */
export function planeSridAtMap(c: readonly number[]): number {
  const [lon, lat] = toLonLat([c[0], c[1]])
  return localSridAt(lon, lat)
}
export const planeCoversMap = (srid: number, c: readonly number[]) => planeCovers(srid, toLonLat([c[0], c[1]])[0])

/** UTM 帶的中央經線 */
export const utmCentral = (srid: number) => (srid % 100) * 6 - 183

export { localPref }

/**
 * 在這個位置實際用哪一個：偏好在這裡能用就用偏好，否則自動。
 * TWD97、TWD67 只在臺灣範圍提供；UTM 離中央經線 9 度以上（隔壁帶之外）變形太大，也改用自動
 */
export function activeSrid(lon: number, lat: number, pref: number | null = localPref.value): number {
  if (pref === 3826 || pref === 3828) return inTaiwan(lon, lat) ? pref : localSridAt(lon, lat)
  if (pref !== null && isUtm(pref)) {
    const d = Math.abs(((lon - utmCentral(pref) + 540) % 360) - 180)
    if (d < 9) return pref
  }
  return localSridAt(lon, lat)
}

/** 地圖坐標（3857）的那一點用哪一個 */
export function activeSridAtMap(c: number[], pref: number | null = localPref.value): number {
  const [lon, lat] = toLonLat(c)
  return activeSrid(lon, lat, pref)
}

/** 坐標系統的名稱（畫面顯示用，不翻譯：是專有名詞） */
export function sridName(srid: number): string {
  if (srid === 3826) return 'TWD97 TM2'
  if (srid === 3828) return 'TWD67 TM2'
  if (srid === 3857) return 'Web Mercator'
  return `UTM ${srid % 100}${srid >= 32700 ? 'S' : 'N'}`
}
/** 名稱與 EPSG 代碼（選單用） */
export const sridLabel = (srid: number) => sridName(srid) + t('common.paren', { text: `EPSG:${srid}` })

/** 這個位置附近的 UTM 帶（前後不到 3 度落在哪幾帶，一或兩帶），加上目前用的；讀入、輸出的選單用 */
export function utmChoices(lon: number, lat: number, pref: number | null = localPref.value): number[] {
  const out = new Set<number>([utmAt(lon - 2.9, lat), utmAt(lon + 2.9, lat)])
  if (pref !== null && isUtm(pref)) out.add(pref)
  return [...out].sort((a, b) => a - b)
}

// ---------------------------------------------------------------- 換算

const utmDef = (srid: number) => `+proj=utm +zone=${srid % 100}${srid >= 32700 ? ' +south' : ''} +datum=WGS84 +units=m +no_defs`
/** 交給 OpenLayers 重投影的（UTM 的參考影像）：用 proj4 的定義登記，不用 OpenLayers 內建的 */
export function ensureUtmProjection(srid: number) {
  const code = `EPSG:${srid}`
  if (!isUtm(srid) || proj4.defs(code)) return
  proj4.defs(code, utmDef(srid))
  register(proj4)
}
/** 經緯度 → 當地坐標 */
function fromLonLatTo(srid: number, p: number[]): XY {
  if (srid === 3828) {
    const q = proj4('EPSG:4326', 'EPSG:3826', [p[0], p[1]])
    return [q[0] + TWD67_SHIFT[0], q[1] + TWD67_SHIFT[1]]
  }
  return proj4('EPSG:4326', srid === 3826 ? 'EPSG:3826' : utmDef(srid), [p[0], p[1]]) as XY
}

// 換算器留著重用：每次給定義字串會重新解析，整個圖層的頂點逐點換時太慢
const convs = new Map<string, (p: number[]) => number[]>()
function conv(from: string, to: string): (p: number[]) => number[] {
  const k = `${from}>${to}`
  let f = convs.get(k)
  if (!f) convs.set(k, (f = proj4(from, to).forward as (p: number[]) => number[]))
  return f
}
const defOf = (srid: number) => (isUtm(srid) ? utmDef(srid) : `EPSG:${srid}`)
/** 兩個平面坐標系統之間的換算。相同的原樣傳回，不多出尾數；TWD67 只和 TWD97 TM2 差平移，其他的先經過 TM2 */
export function convertPlane(p: readonly number[], from: number, to: number): XY {
  if (from === to) return [p[0], p[1]]
  if (from === 3828) return convertPlane([p[0] - TWD67_SHIFT[0], p[1] - TWD67_SHIFT[1]], 3826, to)
  if (to === 3828) {
    const q = convertPlane(p, from, 3826)
    return [q[0] + TWD67_SHIFT[0], q[1] + TWD67_SHIFT[1]]
  }
  return conv(defOf(from), defOf(to))([p[0], p[1]]) as XY
}
/** 地圖坐標（3857）→ 當地坐標 */
export function mapToLocal(c: number[], srid: number): XY {
  if (srid === 3857) return [c[0], c[1]]
  return isUtm(srid) ? (conv('EPSG:3857', utmDef(srid))([c[0], c[1]]) as XY) : convertPlane(toTwd97(c), 3826, srid)
}
/** 當地坐標 → 地圖坐標（3857） */
export function localToMap(p: readonly number[], srid: number): XY {
  if (srid === 3857) return [p[0], p[1]]
  return isUtm(srid) ? (conv(utmDef(srid), 'EPSG:3857')([p[0], p[1]]) as XY) : fromTwd97(convertPlane(p, srid, 3826))
}

// ---------------------------------------------------------------- 文字

/** 經緯度文字：緯度在前（Google 地圖等貼上就能找），小數 8 位（約 1 mm；決策紀錄第 1 條：至少 8 位才有公分級） */
export function formatLonLat(lon: number, lat: number): string {
  return `${lat.toFixed(8)}, ${lon.toFixed(8)}`
}

/** 當地坐標：X（東）在前、Y（北），公尺到小數 3 位 */
export function localCoord(lon: number, lat: number, srid = activeSrid(lon, lat)): { srid: number; name: string; text: string } {
  const [x, y] = fromLonLatTo(srid, [lon, lat])
  return { srid, name: sridName(srid), text: `${x.toFixed(3)}, ${y.toFixed(3)}` }
}

/**
 * 解析編輯者輸入的當地坐標（回地圖坐標與原值）。常見的錯：X、Y 對調、輸入經緯度、少打一位數，都直接說哪裡不對。
 * 範圍：臺灣的 TM2 是 X 0～500,000、Y 2,300,000～2,950,000；UTM 是 X 100,000～900,000、Y 0～10,000,000
 */
export function parseLocal(xText: string, yText: string, srid: number): XY | { error: string } {
  const num = (s: string) => (String(s).trim() ? Number(String(s).replace(/[,\s]/g, '')) : NaN)
  const x = num(xText)
  const y = num(yText)
  const crs = sridName(srid)
  if (!Number.isFinite(x) || !Number.isFinite(y)) return { error: t('localCrs.enterNumbers', { crs }) }
  const utm = isUtm(srid)
  const ok = (a: number, b: number) => (utm ? a >= 100_000 && a <= 900_000 && b >= 0 && b <= 10_000_000 : a >= 0 && a <= 500_000 && b >= 2_300_000 && b <= 2_950_000)
  if (Math.abs(x) <= 180 && Math.abs(y) <= 90) return { error: t('localCrs.looksLikeLonLat', { crs }) }
  if (srid === 3857 || ok(x, y)) return [x, y]
  if (x > 900_000 && ok(y, x)) return { error: t('localCrs.swapped') }
  if (!utm && ok(y, x)) return { error: t('localCrs.swapped') }
  return { error: utm ? t('localCrs.outsideUtm', { crs }) : t('localCrs.outsideTaiwan', { crs }) }
}
/** 解析經緯度（緯度、經度；EPSG:4326）→ 地圖坐標的經緯度 */
export function parseLatLon(latText: string, lonText: string): { lon: number; lat: number } | { error: string } {
  const num = (s: string) => (String(s).trim() ? Number(String(s).trim()) : NaN)
  const lat = num(latText)
  const lon = num(lonText)
  if (!Number.isFinite(lat) || !Number.isFinite(lon)) return { error: t('localCrs.enterLatLon') }
  if (Math.abs(lat) > 85) return { error: t('localCrs.latLonRange') }
  if (Math.abs(lon) > 180) return { error: t('localCrs.latLonRange') }
  return { lon, lat }
}
