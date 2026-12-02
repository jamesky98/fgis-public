// 右鍵選單的坐標文字（瀏覽頁，使用者 2026-12-02）：經緯度與當地坐標系統。
// 當地坐標系統照 0130 的「自動」：臺灣（經度 118～122.5、緯度 21.5～26.5）用 TWD97 TM2（EPSG:3826），
// 其他地方用該點的 UTM 帶（WGS84，北半球 326xx、南半球 327xx）。範圍與 core.local_srid_at 相同，兩邊一起改。
// 帳號的 local_srid 偏好（0130）之後接上時，由呼叫端傳 srid 進來。
// UTM（EPSG:326xx／327xx）OpenLayers 本身認得（ol/proj/utm），不用另外定義；3826 由 twd97.ts 登錄
import { transform } from 'ol/proj'
import './twd97'

/** 同 core.local_srid_at */
export function localSridAt(lon: number, lat: number): number {
  if (lon >= 118 && lon <= 122.5 && lat >= 21.5 && lat <= 26.5) return 3826
  const zone = Math.min(60, Math.max(1, Math.floor((lon + 180) / 6) + 1))
  return (lat >= 0 ? 32600 : 32700) + zone
}

/** 坐標系統的名稱（畫面顯示用，不翻譯：是專有名詞） */
export function sridName(srid: number): string {
  if (srid === 3826) return 'TWD97 TM2'
  const zone = srid % 100
  return `UTM ${zone}${srid >= 32700 ? 'S' : 'N'}`
}

/** 經緯度文字：緯度在前（Google 地圖等貼上就能找），小數 6 位（約 0.1 公尺） */
export function formatLonLat(lon: number, lat: number): string {
  return `${lat.toFixed(6)}, ${lon.toFixed(6)}`
}

/** 當地坐標：X（東）在前、Y（北），公尺到小數 2 位 */
export function localCoord(lon: number, lat: number, srid = localSridAt(lon, lat)): { srid: number; name: string; text: string } {
  const [x, y] = transform([lon, lat], 'EPSG:4326', `EPSG:${srid}`)
  return { srid, name: sridName(srid), text: `${x.toFixed(2)}, ${y.toFixed(2)}` }
}
