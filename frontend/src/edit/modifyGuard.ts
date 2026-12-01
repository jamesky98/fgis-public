// 修改形狀時只能從「選取的那一筆」開始拖（2026-10-11 使用者回報的 bug）。
// 共端點連動把相鄰圖徵也放進 Modify（共用的點、共用的邊才會兩邊一起動），
// 但這樣相鄰圖徵自己的點也拖得動，拖了還會被當成「一起改的相鄰圖徵」存進去。
// 判斷：按下的位置離選取圖徵最近（或一樣近：共用的點、共用的邊）才放行；離某個相鄰圖徵更近，就不讓 Modify 動。
// Modify 抓的是離游標最近的線段，這裡用同一個距離（幾何上的最近點）判斷，與它的選法一致。
import type { Coordinate } from 'ol/coordinate'
import type { Geometry } from 'ol/geom'

/** 兩個距離算「一樣近」的誤差（地圖單位；坐標約 1e7，最近點的浮點誤差約 1e-9） */
const TIE_EPS = 1e-6

function distance(at: Coordinate, g: Geometry): number {
  const p = g.getClosestPoint(at)
  return Math.hypot(p[0] - at[0], p[1] - at[1])
}

/**
 * at（按下的位置，已經過吸附）是否在選取圖徵上可抓的範圍：離 target 在 maxDist 內，而且沒有任何 others 比 target 更近。
 * maxDist 是 Modify 的抓取距離換成地圖單位（像素 × 解析度）
 */
export function grabsTarget(at: Coordinate, target: Geometry, others: Geometry[], maxDist: number): boolean {
  const d = distance(at, target)
  if (d > maxDist) return false
  return others.every((g) => distance(at, g) >= d - TIE_EPS)
}
