// 多塊與挖洞（使用者 2026-10-18：建物和區塊都能用，之後開放水系的面直接沿用；決策紀錄第 17 條補充「開放地標區塊的編輯」）。
// 資料模型本來就允許 MultiPolygon 與內環（臺中市建物有 1,588 筆多塊面），編輯頁原本只能改既有的頂點。
// 這裡只做坐標的增刪與看得懂的檢查（重疊、洞不在任何一塊裡）；形狀是否有效（自我交叉等）最後由資料庫 ST_IsValid 判斷。
// 坐標是地圖的（EPSG:3857）；面積只用來判斷「有沒有重疊」，不拿來報數字（3857 的面積不準，CLAUDE.md）。
import { t } from '@/shared/i18n'
import polygonClipping, { type Polygon as PcPolygon } from 'polygon-clipping'

export type Coord = number[]
export type Ring = Coord[]
/** 一塊：第一個是外環，其餘是內環（洞）；環頭尾相同 */
export type Part = Ring[]
export type Shape = { type: 'Polygon'; coordinates: Part } | { type: 'MultiPolygon'; coordinates: Part[] }
export type Result = { parts: Part[] } | { error: string }

/** 重疊面積小於這個值（地圖單位²，約 0.01 m²）不算重疊：只是邊貼在一起時，聯集的浮點誤差 */
const AREA_EPS = 0.01

export function partsOf(s: Shape): Part[] {
  return s.type === 'Polygon' ? [s.coordinates] : s.coordinates
}

/** 一塊時存成 Polygon、多塊時存成 MultiPolygon */
export function shapeOf(parts: Part[]): Shape {
  return parts.length === 1 ? { type: 'Polygon', coordinates: parts[0] } : { type: 'MultiPolygon', coordinates: parts }
}

function closed(r: Ring): Ring {
  const a = r[0]
  const b = r[r.length - 1]
  return a[0] === b[0] && a[1] === b[1] ? r : [...r, [a[0], a[1]]]
}

function ringArea(r: Ring): number {
  let s = 0
  for (let i = 0; i + 1 < r.length; i++) s += r[i][0] * r[i + 1][1] - r[i + 1][0] * r[i][1]
  return Math.abs(s) / 2
}

function area(mp: PcPolygon[]): number {
  return mp.reduce((t, p) => t + ringArea(p[0]) - p.slice(1).reduce((h, r) => h + ringArea(r), 0), 0)
}

const pc = (p: Part): PcPolygon => p.map((r) => r.map((c) => [c[0], c[1]] as [number, number]))

/** 點在環裡面嗎（射線法；剛好在邊上的不保證） */
export function inRing(pt: Coord, r: Ring): boolean {
  let inside = false
  for (let i = 0, j = r.length - 1; i < r.length; j = i++) {
    const [xi, yi] = r[i]
    const [xj, yj] = r[j]
    if (yi > pt[1] !== yj > pt[1] && pt[0] < ((xj - xi) * (pt[1] - yi)) / (yj - yi) + xi) inside = !inside
  }
  return inside
}

/** 點在這一塊裡面（在外環內、不在洞裡） */
function inPart(pt: Coord, p: Part): boolean {
  return inRing(pt, p[0]) && !p.slice(1).some((h) => inRing(pt, h))
}

/** 點到的是第幾塊（在外環內、不在洞裡；沒有回 -1）：拆開水系面時選要拆出去的塊（0047） */
export function partIndexAt(parts: Part[], pt: Coord): number {
  return parts.findIndex((p) => inPart(pt, p))
}

function validRing(r: Ring): boolean {
  return closed(r).length >= 4 && ringArea(closed(r)) > AREA_EPS
}

/** 加一塊：新的一塊不能和原本的任何一塊重疊（只碰到邊可以） */
export function addPart(parts: Part[], ring: Ring): Result {
  if (!validRing(ring)) return { error: t('edit.shape.newPartNeedsLeastThree') }
  const r = closed(ring)
  for (const p of parts) {
    if (area(polygonClipping.intersection(pc(p), pc([r]))) > AREA_EPS) {
      return { error: t('edit.shape.newPartOverlapsExistingShape') }
    }
  }
  return { parts: [...parts, [r]] }
}

/** 刪一塊：點在要刪的那一塊裡面；只剩一塊時不能刪 */
export function removePartAt(parts: Part[], pt: Coord): Result {
  const i = parts.findIndex((p) => inPart(pt, p))
  if (i < 0) return { error: t('edit.shape.notInsideAnyPartClick') }
  if (parts.length <= 1) return { error: t('edit.shape.onlyOnePartLeftCannot') }
  return { parts: parts.filter((_, k) => k !== i) }
}

/** 挖洞：洞要整個在某一塊裡面（也不能和既有的洞重疊），而且不能把整塊挖掉 */
export function addHole(parts: Part[], ring: Ring): Result {
  if (!validRing(ring)) return { error: t('edit.shape.holeNeedsLeastThreeCorners') }
  const r = closed(ring)
  for (let i = 0; i < parts.length; i++) {
    const outside = area(polygonClipping.difference(pc([r]), pc(parts[i])))
    if (outside > AREA_EPS) continue
    if (area(polygonClipping.difference(pc(parts[i]), pc([r]))) <= AREA_EPS) return { error: t('edit.shape.holeCutsAwayWholePart') }
    return { parts: parts.map((p, k) => (k === i ? [...p, r] : p)) }
  }
  return { error: t('edit.shape.holeMustLieEntirelyInside') }
}

/** 刪洞：點在洞的中間 */
export function removeHoleAt(parts: Part[], pt: Coord): Result {
  for (let i = 0; i < parts.length; i++) {
    const h = parts[i].findIndex((r, k) => k > 0 && inRing(pt, r))
    if (h > 0) return { parts: parts.map((p, k) => (k === i ? p.filter((_, j) => j !== h) : p)) }
  }
  return { error: t('edit.shape.notHoleClickMiddleHole') }
}
