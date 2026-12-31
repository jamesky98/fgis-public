// 兩點的大地線距離（WGS84 橢球面，Vincenty 反算）：同資料庫的 core.dist_m（geography），決策紀錄第 1 條「量測一律 geography」。
// OpenLayers 的 ol/sphere 是球面公式，差到千分之幾，不用它。
import { toLonLat } from 'ol/proj'

const A = 6378137
const F = 1 / 298.257223563
const B = A * (1 - F)
const RAD = Math.PI / 180

/** 經緯度兩點的距離（公尺）；幾乎在地球兩端、算不收斂時回 NaN */
export function geodesicDistance(p: readonly number[], q: readonly number[]): number {
  const L = (q[0] - p[0]) * RAD
  const U1 = Math.atan((1 - F) * Math.tan(p[1] * RAD))
  const U2 = Math.atan((1 - F) * Math.tan(q[1] * RAD))
  const [s1, c1, s2, c2] = [Math.sin(U1), Math.cos(U1), Math.sin(U2), Math.cos(U2)]
  let lam = L
  for (let i = 0; i < 200; i++) {
    const sl = Math.sin(lam)
    const cl = Math.cos(lam)
    const ss = Math.hypot(c2 * sl, c1 * s2 - s1 * c2 * cl)
    if (ss === 0) return 0
    const cs = s1 * s2 + c1 * c2 * cl
    const sig = Math.atan2(ss, cs)
    const sa = (c1 * c2 * sl) / ss
    const ca2 = 1 - sa * sa
    const c2m = ca2 ? cs - (2 * s1 * s2) / ca2 : 0
    const C = (F / 16) * ca2 * (4 + F * (4 - 3 * ca2))
    const prev = lam
    lam = L + (1 - C) * F * sa * (sig + C * ss * (c2m + C * cs * (2 * c2m * c2m - 1)))
    if (Math.abs(lam - prev) < 1e-13) {
      const u2 = (ca2 * (A * A - B * B)) / (B * B)
      const K = 1 + (u2 / 16384) * (4096 + u2 * (-768 + u2 * (320 - 175 * u2)))
      const G = (u2 / 1024) * (256 + u2 * (-128 + u2 * (74 - 47 * u2)))
      const d = G * ss * (c2m + (G / 4) * (cs * (2 * c2m * c2m - 1) - (G / 6) * c2m * (4 * ss * ss - 3) * (4 * c2m * c2m - 3)))
      return B * K * (sig - d)
    }
  }
  return NaN
}

/** 兩個地圖坐標（3857）的距離 */
export const mapDistance = (a: number[], b: number[]) => geodesicDistance(toLonLat(a), toLonLat(b))
