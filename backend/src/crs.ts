// 檔案讀入、輸出與帳號偏好能選的坐標系統（開發期程第 23 項 E；決策紀錄第 1 條）。
// 判斷 UTM、經緯度與選帶的規則在套件 @jamesky98/taiwan-crs（前端 localCoord.ts 用同一個），這裡只留本站允許哪些。
// 同資料庫 core.local_crs_ok（0130）：TWD97 TM2、TWD67 TM2、UTM（WGS84）各帶；改的話兩邊一起改。
import { isLat, isLon, isUtm, sridFor } from '@jamesky98/taiwan-crs/rules'

export { isUtm }
/** 經緯度合不合理（不限地區，0133）：查詢範圍、讀入檔案用；不是數字、NaN 都不行 */
export const okLon = isLon
export const okLat = isLat
/** 編輯寫入的緯度上限：網頁地圖（3857）只畫到 85.05 度，再過去存了也看不到 */
export const MAX_EDIT_LAT = 85
/** 操作用的當地坐標系統（帳號偏好 auth.app_user.local_srid） */
export const isLocalSrid = (n: unknown): n is number => n === 3826 || n === 3828 || isUtm(n)
/** 臨時圖層的平面坐標能用的（決策紀錄第 1 條 F2）：臺灣 3826、其他地方 UTM、跨太寬的 3857。同資料庫 core.plane_crs_ok */
export const isPlaneSrid = (n: unknown): n is number => n === 3826 || n === 3857 || isUtm(n)
/** 這個範圍（經緯度的西、南、東、北）用哪一個平面坐標系統：照中心自動選，離中央經線超過 9 度就用 3857 */
export const planeSridFor = ([w, s, e, n]: readonly number[]): number => sridFor([w, s, e, n])
/** 檔案的坐標系統：當地的，加上經緯度 */
export const isFileSrid = (n: unknown): n is number => n === 4326 || isLocalSrid(n)
