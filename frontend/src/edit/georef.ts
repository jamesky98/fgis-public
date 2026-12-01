// 影像對位的轉換數學（開發期程第 4 項 3b，決策紀錄第 35 條「方法比較」「殘差與外插」「坐標與數值」）。不碰瀏覽器，單元測試直接跑。
//
// 坐標：
// - 來源端用「像素平面」坐標 (欄, −列)：GDAL 的像素坐標（左上角為 0、y 向下）把 y 取負號，y 向上，和地圖同方向。
//   一般的影像（沒有鏡像）轉到地圖就不會翻面：相似轉換（Helmert）擬合得了、翻摺檢查以「行列式為正」為準。
//   這也是 OpenLayers 像素投影的坐標（georefLayer.ts 的影像範圍是 [0, −高, 寬, 0]）。
// - 地圖端是 EPSG:3826（公尺），擬合也在 3826 上做（第 1 條）。
// - 解方程組前兩端各自減重心、縮放到 1 附近（TWD97 的 Y 約 267 萬，不縮放矩陣條件數很差，結果不報錯只會失準）。
//
// 方法：TPS（預設，控制點殘差為零）、仿射、相似、投影。TPS 的反方向（3826 → 像素，給 OpenLayers 重投影）另外擬合一組，
// 兩組只在控制點上互逆（同 GDAL `gdalwarp -tps`）。點數不夠所選方法時先用相似（2 點）預覽。
import { t } from '@/shared/i18n'

export type Pt = [number, number]
export type GcpMethod = 'tps' | 'affine' | 'helmert' | 'projective'
export const METHOD_NAMES: Record<GcpMethod, string> = { tps: 'TPS', affine: t('edit.georef.affine'), helmert: t('edit.georef.similarity'), projective: t('edit.georef.projective') }
/** 各方法最少要幾個點（TPS 剛好 3 點時就是仿射） */
export const MIN_POINTS: Record<GcpMethod, number> = { helmert: 2, affine: 3, tps: 3, projective: 4 }

export type Transform = {
  /** 實際用的方法（點數不夠時是退回的那一個） */
  method: GcpMethod
  /** 像素平面 → 3826 */
  forward: (p: Pt) => Pt
  /** 3826 → 像素平面（TPS 是另外擬合的一組） */
  inverse: (p: Pt) => Pt
}

export class GeorefError extends Error {}
const DEGENERATE = t('edit.georef.controlPointsDuplicatedAlmostStraight')

/** 點數不夠所選方法時用哪一個：所選的 → 相似（2 點）→ 沒有（1 點以下） */
export function effectiveMethod(method: GcpMethod, n: number): GcpMethod | null {
  if (n >= MIN_POINTS[method]) return method
  if (n >= MIN_POINTS.helmert) return 'helmert'
  return null
}

// ---------------------------------------------------------------- 線性代數（點數最多幾百個，高斯消去法就夠）

/** 解 A·X = B（B 可以好幾欄），部分選主元；矩陣奇異（主元太小）丟 GeorefError */
export function solve(A: number[][], B: number[][]): number[][] {
  const n = A.length
  const m = B[0].length
  const a = A.map((r, i) => [...r, ...B[i]])
  const scale = Math.max(1e-300, ...a.flatMap((r) => r.slice(0, n).map(Math.abs)))
  for (let c = 0; c < n; c++) {
    let p = c
    for (let r = c + 1; r < n; r++) if (Math.abs(a[r][c]) > Math.abs(a[p][c])) p = r
    if (Math.abs(a[p][c]) < scale * 1e-10) throw new GeorefError(DEGENERATE)
    ;[a[c], a[p]] = [a[p], a[c]]
    for (let r = c + 1; r < n; r++) {
      const f = a[r][c] / a[c][c]
      if (f === 0) continue
      for (let k = c; k < n + m; k++) a[r][k] -= f * a[c][k]
    }
  }
  const x = Array.from({ length: n }, () => new Array<number>(m).fill(0))
  for (let r = n - 1; r >= 0; r--) {
    for (let j = 0; j < m; j++) {
      let s = a[r][n + j]
      for (let k = r + 1; k < n; k++) s -= a[r][k] * x[k][j]
      x[r][j] = s / a[r][r]
    }
  }
  return x
}

/** 最小平方法：設計矩陣 rows、觀測 obs（每列一個值），解正規方程式 */
function leastSquares(rows: number[][], obs: number[]): number[] {
  const k = rows[0].length
  const N = Array.from({ length: k }, () => new Array<number>(k).fill(0))
  const b = Array.from({ length: k }, () => [0])
  rows.forEach((r, i) => {
    for (let p = 0; p < k; p++) {
      b[p][0] += r[p] * obs[i]
      for (let q = 0; q < k; q++) N[p][q] += r[p] * r[q]
    }
  })
  return solve(N, b).map((x) => x[0])
}

// ---------------------------------------------------------------- 正規化

type Norm = { cx: number; cy: number; s: number }
function normOf(ps: Pt[]): Norm {
  const cx = ps.reduce((a, p) => a + p[0], 0) / ps.length
  const cy = ps.reduce((a, p) => a + p[1], 0) / ps.length
  const d = Math.sqrt(ps.reduce((a, p) => a + (p[0] - cx) ** 2 + (p[1] - cy) ** 2, 0) / ps.length)
  return { cx, cy, s: d > 0 ? d : 1 }
}
const toN = (n: Norm, p: Pt): Pt => [(p[0] - n.cx) / n.s, (p[1] - n.cy) / n.s]
const fromN = (n: Norm, p: Pt): Pt => [p[0] * n.s + n.cx, p[1] * n.s + n.cy]

/** 在正規化的坐標上擬合 f，包成原坐標的函式 */
function wrap(src: Pt[], dst: Pt[], fit: (u: Pt[], v: Pt[]) => (p: Pt) => Pt): (p: Pt) => Pt {
  const ns = normOf(src)
  const nd = normOf(dst)
  const f = fit(src.map((p) => toN(ns, p)), dst.map((p) => toN(nd, p)))
  return (p) => fromN(nd, f(toN(ns, p)))
}

// ---------------------------------------------------------------- 各方法（u → v，都在正規化的坐標上）

const tpsU = (r2: number) => (r2 === 0 ? 0 : r2 * Math.log(r2) / 2)   // r²·ln r

function fitTps(u: Pt[], v: Pt[]): (p: Pt) => Pt {
  const n = u.length
  const L = Array.from({ length: n + 3 }, () => new Array<number>(n + 3).fill(0))
  const B = Array.from({ length: n + 3 }, () => [0, 0])
  for (let i = 0; i < n; i++) {
    for (let j = 0; j < n; j++) L[i][j] = tpsU((u[i][0] - u[j][0]) ** 2 + (u[i][1] - u[j][1]) ** 2)
    L[i][n] = L[n][i] = 1
    L[i][n + 1] = L[n + 1][i] = u[i][0]
    L[i][n + 2] = L[n + 2][i] = u[i][1]
    B[i] = [v[i][0], v[i][1]]
  }
  const W = solve(L, B)
  return (p) => {
    let x = W[n][0] + W[n + 1][0] * p[0] + W[n + 2][0] * p[1]
    let y = W[n][1] + W[n + 1][1] * p[0] + W[n + 2][1] * p[1]
    for (let i = 0; i < n; i++) {
      const k = tpsU((p[0] - u[i][0]) ** 2 + (p[1] - u[i][1]) ** 2)
      x += W[i][0] * k
      y += W[i][1] * k
    }
    return [x, y]
  }
}

function fitAffine(u: Pt[], v: Pt[]): (p: Pt) => Pt {
  const rows = u.map((p) => [1, p[0], p[1]])
  const ax = leastSquares(rows, v.map((p) => p[0]))
  const ay = leastSquares(rows, v.map((p) => p[1]))
  return (p) => [ax[0] + ax[1] * p[0] + ax[2] * p[1], ay[0] + ay[1] * p[0] + ay[2] * p[1]]
}

function fitHelmert(u: Pt[], v: Pt[]): (p: Pt) => Pt {
  // x' = a·x − b·y + c；y' = b·x + a·y + d（旋轉、等比縮放、平移）
  const rows: number[][] = []
  const obs: number[] = []
  u.forEach((p, i) => {
    rows.push([p[0], -p[1], 1, 0]); obs.push(v[i][0])
    rows.push([p[1], p[0], 0, 1]); obs.push(v[i][1])
  })
  const [a, b, c, d] = leastSquares(rows, obs)
  if (a === 0 && b === 0) throw new GeorefError(DEGENERATE)
  return (p) => [a * p[0] - b * p[1] + c, b * p[0] + a * p[1] + d]
}

function fitProjective(u: Pt[], v: Pt[]): (p: Pt) => Pt {
  // x' = (h0·x + h1·y + h2) / (h6·x + h7·y + 1)，y' 同理（直接線性轉換）
  const rows: number[][] = []
  const obs: number[] = []
  u.forEach(([x, y], i) => {
    const [X, Y] = v[i]
    rows.push([x, y, 1, 0, 0, 0, -x * X, -y * X]); obs.push(X)
    rows.push([0, 0, 0, x, y, 1, -x * Y, -y * Y]); obs.push(Y)
  })
  const h = leastSquares(rows, obs)
  return ([x, y]) => {
    const w = h[6] * x + h[7] * y + 1
    return [(h[0] * x + h[1] * y + h[2]) / w, (h[3] * x + h[4] * y + h[5]) / w]
  }
}

const FIT: Record<GcpMethod, (u: Pt[], v: Pt[]) => (p: Pt) => Pt> = { tps: fitTps, affine: fitAffine, helmert: fitHelmert, projective: fitProjective }

/**
 * 擬合轉換：src 是像素平面坐標、dst 是 3826。點數不夠所選方法時退回相似（effectiveMethod）；1 點以下丟 GeorefError。
 * 反方向：仿射、相似、投影的最小平方法解換邊再擬合一次（它們是可逆的同一族函式；剛好最少點數時兩邊是精確的反函數，
 * 點數多時是「反方向的最小平方解」，與正向的反函數差在殘差的量級）；TPS 同 GDAL，反方向另外擬合一組
 */
export function fitTransform(method: GcpMethod, src: Pt[], dst: Pt[]): Transform {
  const m = effectiveMethod(method, src.length)
  if (!m) throw new GeorefError(t('edit.georef.leastControlPointsUseNeeded', { helmert: MIN_POINTS.helmert }))
  return { method: m, forward: wrap(src, dst, FIT[m]), inverse: wrap(dst, src, FIT[m]) }
}

/** 每個控制點的殘差（公尺）：正向轉換後的位置和目標點差多少；TPS 是 0（數值誤差） */
export function residuals(t: Transform, src: Pt[], dst: Pt[]): number[] {
  return src.map((p, i) => {
    const q = t.forward(p)
    return Math.hypot(q[0] - dst[i][0], q[1] - dst[i][1])
  })
}

// ---------------------------------------------------------------- 錯誤點檢查：最小中位數法（LMedS）
//
// 決策紀錄第 35 條 3b1「錯誤點檢查改用最小中位數法」：留一法在點錯一點時會把誤差攤到別的點上（實測 6 點、第 6 點偏 5 m，
// TPS 留一法最大的是第 3 點 9.02 m），點錯的那一點反而不是最大。改成：從最少點數的組合裡找「最多點彼此吻合」的那組當整體趨勢，
// 每一點和趨勢差多少就是偏離；只要過半的點是對的，點錯的點就會單獨浮出來。

/** 整體趨勢用哪一族：投影（斜拍的照片）用投影，其他用仿射 */
export type TrendModel = 'affine' | 'projective'
const TREND_SUBSET: Record<TrendModel, number> = { affine: 3, projective: 4 }
/** 算得出偏離的最少點數：第 h 小的殘差要比組合的點數多，才不會每個組合都是零（h 見 trendDeviation） */
export const TREND_MIN_POINTS: Record<TrendModel, number> = { affine: 5, projective: 6 }
/** 組合數超過這個就抽樣（固定亂數種子，同一組點每次結果一樣） */
const MAX_SUBSETS = 5000

function* subsets(n: number, k: number): Generator<number[]> {
  const total = comb(n, k)
  if (total <= MAX_SUBSETS) {
    const idx = Array.from({ length: k }, (_, i) => i)
    while (true) {
      yield [...idx]
      let i = k - 1
      while (i >= 0 && idx[i] === n - k + i) i--
      if (i < 0) return
      idx[i]++
      for (let j = i + 1; j < k; j++) idx[j] = idx[j - 1] + 1
    }
  }
  let seed = 0x9e3779b9
  const rnd = () => {   // mulberry32
    seed = (seed + 0x6d2b79f5) | 0
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
  for (let s = 0; s < MAX_SUBSETS; s++) {
    const pick = new Set<number>()
    while (pick.size < k) pick.add(Math.floor(rnd() * n))
    yield [...pick].sort((a, b) => a - b)
  }
}
function comb(n: number, k: number): number {
  let c = 1
  for (let i = 0; i < k; i++) c = (c * (n - i)) / (i + 1)
  return c
}

/**
 * 每個控制點偏離整體趨勢多少（公尺）；點數不到 TREND_MIN_POINTS 回 null。
 * 1. 每個最少點數的組合（仿射 3 點）精確擬合，算全部點的殘差，取第 h 小的（h = ⌊(n + 組合點數 + 1) / 2⌋，Rousseeuw 的 LMS）；
 *    第 h 小的最小的那個組合就是趨勢。
 * 2. 穩健尺度 s = 1.4826·(1 + 5/(n − 組合點數))·√(第 h 小的平方)，殘差在 2.5·s 以內的點用最小平方法重擬合一次（減少只靠 3 點的雜訊），
 *    每一點對重擬合的殘差就是偏離
 */
export function trendDeviation(model: TrendModel, src: Pt[], dst: Pt[]): number[] | null {
  const n = src.length
  if (n < TREND_MIN_POINTS[model]) return null
  const ns = normOf(src)
  const nd = normOf(dst)
  const u = src.map((p) => toN(ns, p))
  const v = dst.map((p) => toN(nd, p))
  const k = TREND_SUBSET[model]
  const h = Math.floor((n + k + 1) / 2)
  const r2 = (f: (p: Pt) => Pt) => u.map((p, i) => {
    const q = f(p)
    return (q[0] - v[i][0]) ** 2 + (q[1] - v[i][1]) ** 2
  })
  let best = Infinity
  let bestR: number[] | null = null
  for (const s of subsets(n, k)) {
    let f: (p: Pt) => Pt
    try {
      f = FIT[model](s.map((i) => u[i]), s.map((i) => v[i]))
    } catch {
      continue   // 組合的點排成一直線
    }
    const r = r2(f)
    const kth = [...r].sort((a, b) => a - b)[h - 1]
    if (Number.isFinite(kth) && kth < best) { best = kth; bestR = r }
  }
  if (!bestR) return null
  const scale = 1.4826 * (1 + 5 / (n - k)) * Math.sqrt(best)
  const lim = (2.5 * scale) ** 2 + 1e-18
  const inl = bestR.map((r, i) => (r <= lim ? i : -1)).filter((i) => i >= 0)
  let final = bestR
  try {
    final = r2(FIT[model](inl.map((i) => u[i]), inl.map((i) => v[i])))
  } catch {
    // 重擬合失敗就用組合的結果
  }
  return final.map((r) => Math.sqrt(r) * nd.s)
}

export type FoldResult = {
  folded: boolean
  /** 翻面的格子占全部的比例 */
  ratio: number
  /** 翻面最嚴重的格子中心（像素平面坐標） */
  at: Pt | null
}

/**
 * 翻摺檢查：影像範圍（像素平面 [0, −高]～[寬, 0]）切成 cells×cells 格，每格兩個三角形，正向轉換後算有向面積；
 * 方向和 refSign 相反就是影像在那裡折疊（第 35 條「殘差與外插」第 3 點：逐格的 Jacobian 行列式）。
 * refSign：一般影像是 +1（像素平面與地圖同方向）；整張是鏡像的影像（例如掃描時翻面）傳 −1
 */
export function foldCheck(forward: (p: Pt) => Pt, width: number, height: number, refSign = 1, cells = 48): FoldResult {
  const nx = cells
  const ny = cells
  const grid: Pt[][] = []
  for (let j = 0; j <= ny; j++) {
    const row: Pt[] = []
    for (let i = 0; i <= nx; i++) row.push(forward([(i / nx) * width, -(j / ny) * height]))
    grid.push(row)
  }
  const area = (a: Pt, b: Pt, c: Pt) => (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
  let bad = 0
  let worst = 0
  let at: Pt | null = null
  for (let j = 0; j < ny; j++) {
    for (let i = 0; i < nx; i++) {
      // 像素平面的 y 是往下（−列）走：(i,j)→(i+1,j)→(i,j+1) 在像素平面是順時針，取負號換成逆時針為正
      const a1 = -area(grid[j][i], grid[j][i + 1], grid[j + 1][i])
      const a2 = -area(grid[j][i + 1], grid[j + 1][i + 1], grid[j + 1][i])
      for (const a of [a1, a2]) {
        if (Math.sign(a) === -refSign || a === 0) {
          bad++
          const s = Math.abs(a)
          if (at === null || s > worst) { worst = s; at = [((i + 0.5) / nx) * width, -((j + 0.5) / ny) * height] }
        }
      }
    }
  }
  return { folded: bad > 0, ratio: bad / (nx * ny * 2), at }
}

/** 整體方向：最小平方法仿射的行列式正負（3 點以上；整張鏡像的影像是 −1）；算不出來當成 +1 */
export function orientationSign(src: Pt[], dst: Pt[]): number {
  if (src.length < 3) return 1
  try {
    const f = wrap(src, dst, fitAffine)
    const o = f([0, 0])
    const x = f([1, 0])
    const y = f([0, 1])
    const det = (x[0] - o[0]) * (y[1] - o[1]) - (x[1] - o[1]) * (y[0] - o[0])
    return det < 0 ? -1 : 1
  } catch {
    return 1
  }
}

/** GDAL 像素坐標（欄、列，y 向下）↔ 像素平面（欄、−列） */
export const toPlane = (col: number, row: number): Pt => [col, -row]
export const fromPlane = (p: Pt): { col: number; row: number } => ({ col: p[0], row: -p[1] })
