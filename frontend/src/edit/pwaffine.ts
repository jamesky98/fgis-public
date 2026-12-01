// 向量檔對位的分段仿射（開發期程第 4 項 3c2；決策紀錄第 35 條 2026-11-04 補充「讀入的向量檔也要能對位，用分段仿射」）。
// 控制點（真的＋虛擬的）在來源坐標上做 Delaunay 三角網，每個三角形一組由三個頂點決定的仿射：真的控制點殘差為零。
// 虛擬控制點：資料外框各邊往外放寬 10%，四角加各邊中點共 8 點，地圖端位置由真的控制點以全域最小平方法（仿射）推算，
// 資料全部落在三角網內、外圍照全域趨勢。不碰瀏覽器。
//
// 三角網用 delaunator 5.0.1（決策紀錄第 35 條 2026-11-04 提到的套件；2026-11-22 使用者裝好後由自己寫的 Bowyer–Watson 換過來）：
// 方向判斷用精確的幾何判斷（robust-predicates），點剛好共圓、共線時比容許誤差的做法穩。
// 同一組點、同一個順序每次產生同一份三角網。控制點共圓時三角網不唯一（對角線選哪一條都對）：換實作會選到不同的對角線，
// 同一組控制點算出的轉換在那一帶會不一樣——所以要在存定位檔（3c3）之前換定，之後不要再換。
import { t } from '@/shared/i18n'
import Delaunator from 'delaunator'
import { fitTransform, GeorefError, orientationSign, type Pt } from './georef'

/** 三角形：三個頂點在點陣列的索引，來源坐標上逆時針 */
export type Tri = [number, number, number]

/** 有向面積的兩倍（逆時針為正） */
export const cross = (a: Pt, b: Pt, c: Pt) => (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])

/**
 * Delaunay 三角網（delaunator）。坐標照原值給：delaunator 的判斷用各點的坐標差，TWD97 的大坐標（21 萬、267 萬）不影響
 * （試過先平移縮放到 1 左右，測試結果完全一樣，拿掉了）。delaunator 的三角形在 y 向上的坐標裡是順時針（它照螢幕坐標寫），這裡換成逆時針。
 * 點少於 3 個、或全部排成一直線時回空陣列（delaunator 本身就是這樣）
 */
export function delaunay(pts: Pt[]): Tri[] {
  if (pts.length < 3) return []
  const t = Delaunator.from(pts).triangles
  const out: Tri[] = []
  for (let i = 0; i < t.length; i += 3) {
    const a = t[i]; const b = t[i + 1]; const c = t[i + 2]
    out.push(cross(pts[a], pts[b], pts[c]) > 0 ? [a, b, c] : [a, c, b])
  }
  return out
}

/** 資料外框（來源坐標）：[minX, minY, maxX, maxY] */
export type Box = [number, number, number, number]

/** 虛擬控制點的外框：資料外框各邊往外放寬 10%（寬或高是 0 的，例如只有一條水平線，用另一邊的長度；都是 0 用 1） */
export function frameOf(b: Box, margin = 0.1): Box {
  const w = b[2] - b[0]
  const h = b[3] - b[1]
  const mx = (w || h || 1) * margin
  const my = (h || w || 1) * margin
  return [b[0] - mx, b[1] - my, b[2] + mx, b[3] + my]
}

/** 8 個虛擬控制點（來源坐標）：四角（左下、右下、右上、左上），再各邊中點（下、右、上、左） */
export function virtualPoints(frame: Box): Pt[] {
  const [x0, y0, x1, y1] = frame
  const xm = (x0 + x1) / 2
  const ym = (y0 + y1) / 2
  return [[x0, y0], [x1, y0], [x1, y1], [x0, y1], [xm, y0], [x1, ym], [xm, y1], [x0, ym]]
}

export type PwAffine = {
  /** 全部的點：前 nReal 個是真的控制點（照傳進來的順序），後面 8 個是虛擬的 */
  src: Pt[]
  dst: Pt[]
  nReal: number
  tris: Tri[]
  /** 地圖端翻面的三角形（和整體方向相反，或壓成一直線）：在 tris 的索引 */
  flipped: number[]
  /** 來源 → 地圖（3826）：落在哪個三角形就用那一組仿射；三角網外面（不該發生）用全域仿射 */
  forward: (p: Pt) => Pt
  /** 地圖 → 來源：同一份三角網在地圖端反算（有翻面時不可靠） */
  inverse: (p: Pt) => Pt
  /** 全域最小平方法仿射（虛擬點的位置由它推算） */
  global: (p: Pt) => Pt
}

/** 三個點決定的仿射係數：p → [a·x + b·y + c, d·x + e·y + f]；三點一直線回 null */
function affine3(s: Pt[], d: Pt[]): number[] | null {
  const det = cross(s[0], s[1], s[2])
  if (Math.abs(det) < 1e-18) return null
  // 用重心坐標：p = s0 + u·(s1 − s0) + v·(s2 − s0)
  const [x0, y0] = s[0]
  const ux = s[1][0] - x0; const uy = s[1][1] - y0; const vx = s[2][0] - x0; const vy = s[2][1] - y0
  const coef = (k: 0 | 1) => {
    const q0 = d[0][k]; const qu = d[1][k] - q0; const qv = d[2][k] - q0
    // f(x, y) = q0 + qu·u + qv·v，u、v 由 (x − x0, y − y0) 解出
    const a = (qu * vy - qv * uy) / det
    const b = (qv * ux - qu * vx) / det
    return [a, b, q0 - a * x0 - b * y0]
  }
  return [...coef(0), ...coef(1)]
}

/** 點落在哪個三角形（含邊上，留一點容許誤差）：找不到回 -1。last 是上一次找到的（相鄰的頂點通常在同一個三角形，先試它） */
function locate(pts: Pt[], tris: Tri[], boxes: Box[], p: Pt, last: number): number {
  const inside = (i: number) => {
    const b = boxes[i]
    if (p[0] < b[0] || p[0] > b[2] || p[1] < b[1] || p[1] > b[3]) return false
    const [a, c, d] = tris[i]
    const area = cross(pts[a], pts[c], pts[d])
    const eps = -1e-9 * Math.abs(area)
    return cross(pts[a], pts[c], p) >= eps && cross(pts[c], pts[d], p) >= eps && cross(pts[d], pts[a], p) >= eps
  }
  if (last >= 0 && last < tris.length && inside(last)) return last
  for (let i = 0; i < tris.length; i++) if (inside(i)) return i
  return -1
}

function piecewise(pts: Pt[], out: Pt[], tris: Tri[], fallback: (p: Pt) => Pt): (p: Pt) => Pt {
  const coefs = tris.map((t) => affine3(t.map((k) => pts[k]), t.map((k) => out[k])))
  const boxes: Box[] = tris.map((t) => {
    const xs = t.map((k) => pts[k][0]); const ys = t.map((k) => pts[k][1])
    const pad = 1e-9 * Math.max(Math.max(...xs) - Math.min(...xs), Math.max(...ys) - Math.min(...ys))
    return [Math.min(...xs) - pad, Math.min(...ys) - pad, Math.max(...xs) + pad, Math.max(...ys) + pad]
  })
  let last = -1
  return (p) => {
    const i = locate(pts, tris, boxes, p, last)
    const c = i >= 0 ? coefs[i] : null
    if (!c) return fallback(p)
    last = i
    return [c[0] * p[0] + c[1] * p[1] + c[2], c[3] * p[0] + c[4] * p[1] + c[5]]
  }
}

/**
 * 擬合分段仿射。src、dst 是啟用的真的控制點（來源坐標、3826）；box 是資料外框（來源坐標）。
 * 3 點以下、全部排成一直線（全域仿射算不出來）、來源點重疊時丟 GeorefError（重疊的訊息帶兩個索引，呼叫的人換成點號）
 */
export function fitPwAffine(src: Pt[], dst: Pt[], box: Box): PwAffine {
  if (src.length < 3) throw new GeorefError(t('edit.georef.piecewiseAffineNeedsLeast33'))
  for (let i = 0; i < src.length; i++) {
    for (let j = i + 1; j < src.length; j++) {
      if (src[i][0] === src[j][0] && src[i][1] === src[j][1]) throw new DuplicateSourceError(i, j)
    }
  }
  const global = fitTransform('affine', src, dst).forward
  const vs = virtualPoints(frameOf(box))
  const all = [...src, ...vs]
  // 真的點剛好落在虛擬點上：虛擬點讓給真的點（拿掉那個虛擬點）
  const keepV = vs.filter((v) => !src.some((p) => p[0] === v[0] && p[1] === v[1]))
  const pts: Pt[] = keepV.length === vs.length ? all : [...src, ...keepV]
  const out: Pt[] = [...dst, ...pts.slice(src.length).map(global)]
  const tris = delaunay(pts)
  if (!tris.length) throw new GeorefError(t('edit.georef.controlPointsStraightLineSo'))
  const ref = orientationSign(src, dst)
  const flipped: number[] = []
  tris.forEach((t, i) => {
    const a = cross(out[t[0]], out[t[1]], out[t[2]])
    const scale = Math.abs(cross(pts[t[0]], pts[t[1]], pts[t[2]]))
    if (Math.sign(a) !== ref || Math.abs(a) < 1e-12 * Math.max(1, scale)) flipped.push(i)
  })
  return {
    src: pts, dst: out, nReal: src.length, tris, flipped,
    forward: piecewise(pts, out, tris, global),
    inverse: piecewise(out, pts, tris, fitTransform('affine', dst, src).forward),
    global,
  }
}

/** 來源點重疊（同一個位置點了兩次）：i、j 是傳進來的索引 */
export class DuplicateSourceError extends GeorefError {
  constructor(readonly i: number, readonly j: number) {
    super(t('edit.georef.twoControlPointsHaveTheir'))
  }
}
