// 重畫一段邊（使用者 2026-10-19：修改既有形狀時也要能沿邊描繪；同 QGIS「重塑圖徵」）。
// 修改形狀用的 Modify 只能拖頂點，OpenLayers 的沿邊描繪（trace）只有 Draw 有；所以改成「畫一條線取代一段邊」：
// 線的起點、終點都在形狀的同一個環（或同一段線）上，起終點之間原本的那段被畫的線取代。
// 面：起終點把環分成兩段，換掉哪一段都是一個新的環，取面積較大的（往外畫＝擴大、往內畫＝切掉小的那邊；QGIS 同規則）。
// 坐標是地圖的（EPSG:3857），tol 是地圖單位；形狀是否有效最後仍由資料庫 ST_IsValid 判斷，這裡先擋看得懂的錯。
import { t } from '@/shared/i18n'
import polygonClipping from 'polygon-clipping'
import type { Coord, Part, Ring, Result } from './parts'
import type { LineResult, Path } from './lineParts'

/** 點投影到線段上：回傳參數 t（0～1）與距離 */
function project(p: Coord, a: Coord, b: Coord): { t: number; d: number } {
  const dx = b[0] - a[0]
  const dy = b[1] - a[1]
  const len2 = dx * dx + dy * dy
  const t = len2 === 0 ? 0 : Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len2))
  return { t, d: Math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dy)) }
}

/** 點在一串頂點上的位置（第 s 段、比例 t 合成 s＋t）與距離；closed 時最後一點連回第一點 */
function locate(p: Coord, pts: Coord[], closed: boolean): { pos: number; d: number } {
  let best = { pos: -1, d: Infinity }
  const n = pts.length
  const segs = closed ? n : n - 1
  for (let s = 0; s < segs; s++) {
    const { t, d } = project(p, pts[s], pts[(s + 1) % n])
    if (d < best.d) best = { pos: s + t, d }
  }
  return best
}

/** 環去掉最後重複的那一點 */
function open(r: Ring): Coord[] {
  const a = r[0]
  const b = r[r.length - 1]
  return a[0] === b[0] && a[1] === b[1] ? r.slice(0, -1) : r
}

/** 環上從位置 a 往前走到位置 b（不含兩端）經過的頂點 */
function forward(pts: Coord[], a: number, b: number): Coord[] {
  const n = pts.length
  const span = (((b - a) % n) + n) % n
  const out: Coord[] = []
  for (let k = 1; k <= n; k++) {
    const j = (Math.floor(a) + k) % n
    const rel = (((j - a) % n) + n) % n
    if (rel <= 0) continue
    if (rel >= span) break
    out.push(pts[j])
  }
  return out
}

function ringArea(r: Coord[]): number {
  let s = 0
  for (let i = 0; i < r.length; i++) {
    const a = r[i]
    const b = r[(i + 1) % r.length]
    s += a[0] * b[1] - b[0] * a[1]
  }
  return Math.abs(s) / 2
}

/** 兩條線段（不相鄰）有沒有相交 */
function segsCross(a: Coord, b: Coord, c: Coord, d: Coord): boolean {
  const o = (p: Coord, q: Coord, r: Coord) => Math.sign((q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]))
  return o(a, b, c) !== o(a, b, d) && o(c, d, a) !== o(c, d, b)
}

/** 環自己交叉（開放的頂點串，最後連回第一點） */
function selfCrossing(pts: Coord[]): boolean {
  const n = pts.length
  for (let i = 0; i < n; i++) {
    for (let j = i + 2; j < n; j++) {
      if (i === 0 && j === n - 1) continue // 相鄰（頭尾相連）
      if (segsCross(pts[i], pts[(i + 1) % n], pts[j], pts[(j + 1) % n])) return true
    }
  }
  return false
}

/** 去掉連續重複的點 */
function dedupe(pts: Coord[]): Coord[] {
  return pts.filter((c, i) => i === 0 || c[0] !== pts[i - 1][0] || c[1] !== pts[i - 1][1])
}

const AREA_EPS = 0.01
const pc = (rings: Coord[][]) => rings.map((r) => r.map((c) => [c[0], c[1]] as [number, number]))
const mpArea = (mp: [number, number][][][]) => mp.reduce((t, p) => t + ringArea(p[0]) - p.slice(1).reduce((h, r) => h + ringArea(r), 0), 0)

/**
 * 面的重畫一段邊：line 的起點、終點要在同一個環上（tol 內）；起終點之間換成 line。
 * 外環、洞都可以；換完的外環不能和其他塊重疊、洞要還在外環裡面
 */
export function reshapeParts(parts: Part[], line: Coord[], tol: number): Result {
  const drawn = dedupe(line)
  if (drawn.length < 2) return { error: t('edit.shape.drawLineStartEdgeShape') }
  const start = drawn[0]
  const end = drawn[drawn.length - 1]
  let hit: { i: number; k: number; a: number; b: number } | null = null
  let missing = ''
  parts.forEach((part, i) => part.forEach((ring, k) => {
    const pts = open(ring)
    const s = locate(start, pts, true)
    const e = locate(end, pts, true)
    if (s.d <= tol && e.d <= tol && !hit) hit = { i, k, a: s.pos, b: e.pos }
    else if (!hit && (s.d <= tol || e.d <= tol)) missing = s.d <= tol ? t('edit.shape.endPoint') : t('edit.shape.startPoint')
  }))
  if (!hit) {
    return { error: missing ? t('edit.shape.notSameRingBothStart', { missing }) : t('edit.shape.bothStartEndMustEdges') }
  }
  const { i, k, a, b } = hit as { i: number; k: number; a: number; b: number }
  if (Math.abs(a - b) < 1e-9) return { error: t('edit.shape.startEndSamePointDraw') }
  const pts = open(parts[i][k])
  // 換掉 a→b 往前那段：線 ＋ 從 b 往前走回 a；換掉 b→a 那段：線 ＋ 從 b 往回走到 a
  const c1 = dedupe([...drawn, ...forward(pts, b, a)])
  const c2 = dedupe([...drawn, ...forward(pts, a, b).reverse()])
  const cands = [c1, c2].filter((c) => c.length >= 3 && ringArea(c) > AREA_EPS && !selfCrossing(c))
  if (!cands.length) return { error: t('edit.shape.finishedShapeWouldCrossItself') }
  const best = cands.reduce((x, y) => (ringArea(y) > ringArea(x) ? y : x))
  const ring = [...best, [best[0][0], best[0][1]]]
  const part = parts[i].map((r, j) => (j === k ? ring : r))
  if (k === 0) {
    for (let j = 0; j < parts.length; j++) {
      if (j !== i && mpArea(polygonClipping.intersection(pc([ring]), pc(parts[j]))) > AREA_EPS) {
        return { error: t('edit.shape.afterChangeWouldOverlapAnother') }
      }
    }
  }
  for (const h of part.slice(1)) {
    if (mpArea(polygonClipping.difference(pc([h]), pc([part[0]]))) > AREA_EPS) return { error: t('edit.shape.afterChangeHoleWouldOutside') }
  }
  return { parts: parts.map((p, j) => (j === i ? part : p)) }
}

/**
 * 線的重畫一段：line 的起點、終點要在同一段線上（tol 內）；起終點之間換成 line。
 * 畫的方向跟線相反也可以（自動反過來接）
 */
export function reshapePaths(paths: Path[], line: Coord[], tol: number): LineResult {
  const drawn = dedupe(line)
  if (drawn.length < 2) return { error: t('edit.shape.drawLineStartLineEnd') }
  for (let i = 0; i < paths.length; i++) {
    const s = locate(drawn[0], paths[i], false)
    const e = locate(drawn[drawn.length - 1], paths[i], false)
    if (s.d > tol || e.d > tol) continue
    if (Math.abs(s.pos - e.pos) < 1e-9) return { error: t('edit.shape.startEndSamePointDraw2') }
    const [lo, hi, mid] = s.pos < e.pos ? [s.pos, e.pos, drawn] : [e.pos, s.pos, [...drawn].reverse()]
    const p = paths[i]
    const before = p.filter((_, j) => j < lo - 1e-9)
    const after = p.filter((_, j) => j > hi + 1e-9)
    const path = dedupe([...before, ...mid, ...after])
    return { paths: paths.map((q, j) => (j === i ? path : q)) }
  }
  return { error: t('edit.shape.bothStartEndMustSame') }
}
