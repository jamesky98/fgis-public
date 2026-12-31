// 檔案讀入、輸出與帳號偏好能選的坐標系統（開發期程第 23 項 E；決策紀錄第 1 條）。
// 同資料庫 core.local_crs_ok（0130）：TWD97 TM2、TWD67 TM2、UTM（WGS84）各帶；改的話兩邊一起改。
export const isUtm = (n: unknown): n is number =>
  typeof n === 'number' && Number.isInteger(n) && ((n >= 32601 && n <= 32660) || (n >= 32701 && n <= 32760))
/** 經緯度合不合理（不限地區，0133）：查詢範圍、讀入檔案用；不是數字、NaN 都不行 */
export const okLon = (n: unknown): n is number => typeof n === 'number' && n >= -180 && n <= 180
export const okLat = (n: unknown): n is number => typeof n === 'number' && n >= -90 && n <= 90
/** 編輯寫入的緯度上限：網頁地圖（3857）只畫到 85.05 度，再過去存了也看不到 */
export const MAX_EDIT_LAT = 85
/** 操作用的當地坐標系統（帳號偏好 auth.app_user.local_srid） */
export const isLocalSrid = (n: unknown): n is number => n === 3826 || n === 3828 || isUtm(n)
/** 臨時圖層的平面坐標能用的（決策紀錄第 1 條 F2）：臺灣 3826、其他地方 UTM、跨太寬的 3857。同資料庫 core.plane_crs_ok */
export const isPlaneSrid = (n: unknown): n is number => n === 3826 || n === 3857 || isUtm(n)
/**
 * 這個範圍（經緯度的西、南、東、北）用哪一個平面坐標系統：照中心自動選（臺灣 3826、其他 UTM；同 core.local_srid_at），
 * 東、西邊離中央經線超過 9 度就用 3857（變形大但算得回來；TM2、UTM 離中央經線約 90 度的地方算不回來）。同前端 localCoord.ts 的 planeSridFor
 */
export function planeSridFor([w, s, e, n]: readonly number[]): number {
  const lon = (w + e) / 2
  const lat = (s + n) / 2
  const tw = lon >= 118 && lon <= 122.5 && lat >= 21.5 && lat <= 26.5
  const zone = Math.min(60, Math.max(1, Math.floor((lon + 180) / 6) + 1))
  const central = tw ? 121 : zone * 6 - 183
  const ok = (x: number) => Math.abs(((x - central + 540) % 360) - 180) <= 9
  return !ok(w) || !ok(e) ? 3857 : tw ? 3826 : (lat >= 0 ? 32600 : 32700) + zone
}
/** 檔案的坐標系統：當地的，加上經緯度 */
export const isFileSrid = (n: unknown): n is number => n === 4326 || isLocalSrid(n)
