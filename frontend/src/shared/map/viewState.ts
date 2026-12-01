// 地圖畫面（中心、縮放）放在網址的 hash：#map=<縮放>/<緯度>/<經度>（與 OpenStreetMap 相同的寫法）。
// 使用者要求：從編輯頁回到瀏覽頁時，地圖停在編輯時的位置與縮放，才看得到剛改的地方；瀏覽頁進編輯頁也一樣。
// 用 hash 而不是 localStorage：網址本身就帶著畫面（重新整理、另開分頁、貼給別人都一樣），不會被別的分頁蓋掉；
// hash 不送到伺服器，nginx 導去登入再導回時瀏覽器會保留。
export type MapViewState = { center: [number, number]; zoom: number } // center 是經緯度

const MIN_ZOOM = 0
const MAX_ZOOM = 23 // 編輯頁最大到 23（MapView 的 maxZoom）；瀏覽頁最大 20，由 MapView 夾回

/** 從 location.hash 讀畫面；格式不對或超出範圍就回 null（用預設畫面） */
export function parseViewHash(hash: string): MapViewState | null {
  const m = /(?:^#|&)map=([^&]+)/.exec(hash)
  if (!m) return null
  const parts = m[1].split('/')
  if (parts.length !== 3) return null
  const [zoom, lat, lon] = parts.map(Number)
  if (![zoom, lat, lon].every(Number.isFinite)) return null
  if (zoom < MIN_ZOOM || zoom > MAX_ZOOM || Math.abs(lat) > 85 || Math.abs(lon) > 180) return null
  return { center: [lon, lat], zoom }
}

/** 畫面 → hash。經緯度 6 位小數約 0.1 m，縮放 2 位小數 */
export function formatViewHash(v: MapViewState): string {
  const z = Math.round(v.zoom * 100) / 100
  return `#map=${z}/${v.center[1].toFixed(6)}/${v.center[0].toFixed(6)}`
}
