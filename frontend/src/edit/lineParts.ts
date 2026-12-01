// 線的多段工具（使用者 2026-10-19：水系線的加一段、刪一段；拆開時先在頂點切斷）。決策紀錄第 17 條補充「開放水系的編輯」。
// 水系線存成 MultiLineString（匯入的就是；0047 的 edit.check_line 也存成 Multi），一段＝其中一條 LineString。
// 這裡只做坐標的增刪與看得懂的檢查；坐標是地圖的（EPSG:3857），tol 是地圖單位。
import { t } from '@/shared/i18n'
export type Coord = number[]
export type Path = Coord[]
export type LineResult = { paths: Path[] } | { error: string }

export function pathsOf(type: 'LineString' | 'MultiLineString', coordinates: Path | Path[]): Path[] {
  return type === 'LineString' ? [coordinates as Path] : (coordinates as Path[])
}

/** 點到線段的距離 */
function distToSeg(p: Coord, a: Coord, b: Coord): number {
  const dx = b[0] - a[0]
  const dy = b[1] - a[1]
  const len2 = dx * dx + dy * dy
  const t = len2 === 0 ? 0 : Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len2))
  return Math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dy))
}

export function distToPath(p: Coord, path: Path): number {
  let d = Infinity
  for (let i = 0; i + 1 < path.length; i++) d = Math.min(d, distToSeg(p, path[i], path[i + 1]))
  return path.length === 1 ? Math.hypot(p[0] - path[0][0], p[1] - path[0][1]) : d
}

/** 點到的是第幾段（最近、而且在 tol 內；沒有回 -1） */
export function pathIndexAt(paths: Path[], p: Coord, tol: number): number {
  let best = -1
  let bestD = tol
  paths.forEach((path, i) => {
    const d = distToPath(p, path)
    if (d <= bestD) {
      best = i
      bestD = d
    }
  })
  return best
}

const distinct = (path: Path) => path.some((c) => c[0] !== path[0][0] || c[1] !== path[0][1])

/** 加一段：至少兩個不同的點 */
export function addPath(paths: Path[], path: Path): LineResult {
  if (path.length < 2 || !distinct(path)) return { error: t('edit.shape.newSectionNeedsLeastTwo') }
  return { paths: [...paths, path] }
}

/** 刪一段：點在要刪的那一段上；只剩一段時不能刪 */
export function removePathAt(paths: Path[], p: Coord, tol: number): LineResult {
  const i = pathIndexAt(paths, p, tol)
  if (i < 0) return { error: t('edit.shape.lineNotThereClickSection') }
  if (paths.length <= 1) return { error: t('edit.shape.onlyOneSectionLeftCannot') }
  return { paths: paths.filter((_, k) => k !== i) }
}

/**
 * 在頂點切斷：點的那個頂點（tol 內最近的、不是一段的頭尾）把那一段分成兩段，頂點兩段都留（坐標相同，仍是相接的）。
 * 回傳的 cut 是切斷後新出現的那一段的編號（拆開時常常就是要拿走它）
 */
export function cutAt(paths: Path[], p: Coord, tol: number): LineResult & { cut?: number } {
  let hit: { i: number; j: number; d: number } | null = null
  paths.forEach((path, i) => {
    path.forEach((c, j) => {
      const d = Math.hypot(c[0] - p[0], c[1] - p[1])
      if (d <= tol && (!hit || d < hit.d)) hit = { i, j, d }
    })
  })
  if (!hit) return { error: t('edit.shape.thereNoVertexThereClick') }
  const { i, j } = hit as { i: number; j: number }
  const path = paths[i]
  if (j === 0 || j === path.length - 1) return { error: t('edit.shape.endSectionCannotCutHere') }
  const a = path.slice(0, j + 1)
  const b = path.slice(j)
  return { paths: [...paths.slice(0, i), a, b, ...paths.slice(i + 1)], cut: i + 1 }
}

// ---------------------------------------------------------------- 23-3：反轉方向、截斷、接合（決策紀錄第 23 條 2026-10-25 補充）
// 形狀在這裡算（預覽與存檔用同一份結果）；資料庫（0053）只檢查沒有改到形狀。eps＝共端點容許距離換成地圖單位

const near = (a: Coord, b: Coord, eps: number) => Math.hypot(a[0] - b[0], a[1] - b[1]) <= eps
const first = (path: Path) => path[0]
const last = (path: Path) => path[path.length - 1]

/** 反轉一段的方向（頂點順序倒過來）；其他段不動 */
export function reversePathAt(paths: Path[], i: number): Path[] {
  return paths.map((p, k) => (k === i ? [...p].reverse() : p))
}

/** 點投影到一段上最近的位置：第幾個邊（path[k]→path[k+1]）、投影點、距離 */
function nearestOnPath(p: Coord, path: Path): { k: number; q: Coord; d: number } {
  let best = { k: 0, q: path[0], d: Infinity }
  for (let k = 0; k + 1 < path.length; k++) {
    const a = path[k]
    const b = path[k + 1]
    const dx = b[0] - a[0]
    const dy = b[1] - a[1]
    const len2 = dx * dx + dy * dy
    const t = len2 === 0 ? 0 : Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len2))
    const q = [a[0] + t * dx, a[1] + t * dy]
    const d = Math.hypot(p[0] - q[0], p[1] - q[1])
    if (d < best.d) best = { k, q, d }
  }
  return best
}

/**
 * 截斷：在點的位置（tol 內最近的那一段上）切開；斷點之後的半段，加上從它的終點「順著畫線方向接下去」的段
 * （起點與前一段的終點相距 eps 內，一直接下去），變成新的一條（take），其餘留在原本的線（keep）。
 * 斷點在一段的頭或尾不能截斷（那裡本來就是兩段的交界，用「拆開」）。點在頂點附近（tol 內）就在那個頂點切開，
 * 不會留下手點偏了的一小截（2026-10-25 假後端實測：偏 0.3 m 時新的線開頭多一段 0.3 m）
 */
export function cutLine(paths: Path[], p: Coord, tol: number, eps: number): { keep: Path[]; take: Path[] } | { error: string } {
  let hit: { i: number; k: number; q: Coord; d: number } | null = null
  paths.forEach((path, i) => {
    if (path.length < 2) return
    const r = nearestOnPath(p, path)
    if (r.d <= tol && (!hit || r.d < hit.d)) hit = { i, ...r }
  })
  if (!hit) return { error: t('edit.shape.lineNotThereClickPoint') }
  const { i, k, q } = hit as { i: number; k: number; q: Coord }
  const path = paths[i]
  if (near(q, first(path), tol) || near(q, last(path), tol)) return { error: t('edit.shape.startEndSectionCannotCut') }
  // 點在頂點附近：在最近的那個頂點切開（兩端都近時取近的）
  const dk = Math.hypot(q[0] - path[k][0], q[1] - path[k][1])
  const dk1 = Math.hypot(q[0] - path[k + 1][0], q[1] - path[k + 1][1])
  let a: Path
  let b: Path
  if (dk <= tol && dk <= dk1) {
    a = path.slice(0, k + 1)
    b = path.slice(k)
  } else if (dk1 <= tol) {
    a = path.slice(0, k + 2)
    b = path.slice(k + 1)
  } else {
    a = [...path.slice(0, k + 1), q]
    b = [q, ...path.slice(k + 1)]
  }
  // 順著畫線方向接下去的段
  const taken = new Set<number>([i])
  const ends: Coord[] = [last(b)]
  for (let grew = true; grew; ) {
    grew = false
    paths.forEach((other, j) => {
      if (taken.has(j) || other.length < 2) return
      if (ends.some((e) => near(e, first(other), eps))) {
        taken.add(j)
        ends.push(last(other))
        grew = true
      }
    })
  }
  const keep = paths.flatMap((x, j) => (j === i ? [a] : taken.has(j) ? [] : [x]))
  const take = paths.flatMap((x, j) => (j === i ? [b] : taken.has(j) ? [x] : []))
  return { keep, take }
}

/**
 * 接合：a（先選的）與 b（後選的）有端點相距 eps 內就接成一段（端點用 a 的）；方向以 a 為準，
 * b 的方向對不起來（頭接頭、尾接尾）時整條 b 反轉（reversed）。其他段照原樣（b 反轉時一起反轉）接在後面。
 * 沒有接上的端點時回傳最近的距離（地圖單位）
 */
export function joinLines(a: Path[], b: Path[], eps: number): { paths: Path[]; reversed: boolean } | { gap: number } {
  type Hit = { ia: number; ib: number; aEnd: boolean; bStart: boolean; d: number }
  let best: Hit | null = null
  // 先試「a 的尾接 b 的頭」（不用反轉、b 接在後面），距離一樣時優先
  const combos: [boolean, boolean][] = [[true, true], [true, false], [false, false], [false, true]]
  for (const [aEnd, bStart] of combos) {
    a.forEach((pa, ia) => b.forEach((pb, ib) => {
      if (pa.length < 2 || pb.length < 2) return
      const ca = aEnd ? last(pa) : first(pa)
      const cb = bStart ? first(pb) : last(pb)
      const d = Math.hypot(ca[0] - cb[0], ca[1] - cb[1])
      if (!best || d < best.d) best = { ia, ib, aEnd, bStart, d }
    }))
  }
  if (!best) return { gap: Infinity }
  const h = best as Hit
  if (h.d > eps) return { gap: h.d }
  // a 的尾接 b 的頭、a 的頭接 b 的尾：方向一致；頭接頭、尾接尾時 b 反轉
  const flip = h.aEnd !== h.bStart
  const pa = a[h.ia]
  const pb = flip ? [...b[h.ib]].reverse() : b[h.ib]
  const merged = h.aEnd ? [...pa, ...pb.slice(1)] : [...pb.slice(0, -1), ...pa]
  const rest = b.filter((_, j) => j !== h.ib)
  const others = flip ? rest.map((x) => [...x].reverse()).reverse() : rest
  return { paths: [...a.map((x, j) => (j === h.ia ? merged : x)), ...others], reversed: flip }
}

/** 方向箭頭的位置：沿著一段每隔 spacing（地圖單位）一個，第一個在 spacing／2；太短的放中間。angle 是行進方向（弧度，逆時針、從東起算） */
export function arrowMarks(path: Path, spacing: number): { at: Coord; angle: number }[] {
  const segs: { a: Coord; b: Coord; len: number }[] = []
  let total = 0
  for (let k = 0; k + 1 < path.length; k++) {
    const len = Math.hypot(path[k + 1][0] - path[k][0], path[k + 1][1] - path[k][1])
    if (len > 0) segs.push({ a: path[k], b: path[k + 1], len })
    total += len
  }
  if (!segs.length || spacing <= 0) return []
  const at = (s: number) => {
    for (const g of segs) {
      if (s <= g.len) {
        const t = s / g.len
        return { at: [g.a[0] + t * (g.b[0] - g.a[0]), g.a[1] + t * (g.b[1] - g.a[1])], angle: Math.atan2(g.b[1] - g.a[1], g.b[0] - g.a[0]) }
      }
      s -= g.len
    }
    const g = segs[segs.length - 1]
    return { at: g.b, angle: Math.atan2(g.b[1] - g.a[1], g.b[0] - g.a[0]) }
  }
  if (total < spacing) return [at(total / 2)]
  const out: { at: Coord; angle: number }[] = []
  for (let s = spacing / 2; s < total; s += spacing) out.push(at(s))
  return out
}
