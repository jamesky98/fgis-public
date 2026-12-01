// 街廓外框：相鄰建物合起來的外框線（2026-10-11 使用者回報：沿隔壁的邊描繪到轉角就卡住，描不到下一棟的邊）。
// OpenLayers Draw 的 trace 開始時就決定要沿哪些圖形走（起點附近的），途中不會換到別的建物；
// 一棟建物的外框在轉角就轉彎了，接著的那一棟不在名單上。給它「整排建物合起來的外框」當描繪對象，就能一路描過去。
//
// 做法：
// 1. 相距 tol（共端點容許距離）內的頂點視為同一點，取先出現的那一個（「吸附到附近已出現過的值」，CLAUDE.md 第三節），
//    免得差一點點的共點在聯集後留下細縫、細片。
// 2. 接上 T 字點：一棟的角落在別棟的邊上（tol 內、不在端點）時，把這個角插進那條邊，兩邊用完全相同的坐標。
//    2026-10-12 NAS 真資料：353235 的角離 196011 的邊 8×10⁻⁶，聯集留下幾乎零寬的細縫，外框多出一根尖刺，
//    描繪沿著尖刺走進去又折返。
// 3. 以 polygon-clipping 做聯集（union），取結果的每一圈（外框與中間空地的內框）。
// 4. 聯集會拿掉「剛好在直線上」的頂點（例如兩棟並排時前緣的交界點），描繪時新建物在那裡就沒有角、與鄰棟的共點斷掉；
//    把各棟原本落在外框邊上的頂點補回去。
//
// 第一版（2026-10-11）不用函式庫：各棟外環定成逆時針，共用的邊方向相反互相抵銷，剩下的接成外框。
// 2026-10-12 NAS 真資料實測失敗：189071 與 195548 兩棟重疊、共用同一條方向相同的邊，加上 196001 共三棟用同一條邊，
// 抵銷後還剩一條，外框穿進建物裡面，描繪繞進別棟又折返、自我交叉。資料裡建物會重疊，只能做真正的聯集。
import polygonClipping from 'polygon-clipping'

export type Coord = number[]

/** 頂點聚類：tol 內取先出現的代表點（格子大小 tol，查 3×3 格） */
function makeClusterer(tol: number) {
  const cell = Math.max(tol, 1e-9)
  const grid = new Map<string, Coord[]>()
  return (p: Coord): Coord => {
    const cx = Math.floor(p[0] / cell)
    const cy = Math.floor(p[1] / cell)
    for (let dx = -1; dx <= 1; dx++) {
      for (let dy = -1; dy <= 1; dy++) {
        for (const r of grid.get(`${cx + dx},${cy + dy}`) ?? []) {
          if (Math.hypot(r[0] - p[0], r[1] - p[1]) <= tol) return r
        }
      }
    }
    const r: Coord = [p[0], p[1]]
    const k = `${cx},${cy}`
    grid.set(k, [...(grid.get(k) ?? []), r])
    return r
  }
}

type Pair = [number, number]

/** 頂點落在環的邊上（距離 eps 內、不在兩端）的，依沿線順序插進去；skip 裡的點（環自己的頂點）不插 */
function restoreVertices(ring: Coord[], grid: Map<string, Coord[]>, cell: number, eps: number, skip?: Set<Coord>): Coord[] {
  const out: Coord[] = []
  for (let i = 0; i < ring.length; i++) {
    const a = ring[i]
    out.push(a)
    const b = ring[i + 1]
    if (!b) break
    const dx = b[0] - a[0]
    const dy = b[1] - a[1]
    const len2 = dx * dx + dy * dy
    if (len2 === 0) continue
    const hits: { t: number; p: Coord }[] = []
    const seen = new Set<Coord>()
    for (let gx = Math.floor(Math.min(a[0], b[0]) / cell) - 1; gx <= Math.floor(Math.max(a[0], b[0]) / cell) + 1; gx++) {
      for (let gy = Math.floor(Math.min(a[1], b[1]) / cell) - 1; gy <= Math.floor(Math.max(a[1], b[1]) / cell) + 1; gy++) {
        for (const p of grid.get(`${gx},${gy}`) ?? []) {
          if (seen.has(p) || skip?.has(p)) continue
          seen.add(p)
          const t = ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len2
          if (t <= 0 || t >= 1) continue
          if (Math.hypot(a[0] + t * dx - p[0], a[1] + t * dy - p[1]) > eps) continue
          if (Math.hypot(p[0] - a[0], p[1] - a[1]) <= eps || Math.hypot(p[0] - b[0], p[1] - b[1]) <= eps) continue
          hits.push({ t, p })
        }
      }
    }
    hits.sort((u, v) => u.t - v.t)
    for (const h of hits) out.push([h.p[0], h.p[1]])
  }
  return out
}

/**
 * polygons：每棟一個面，面是環的陣列（第一個外環、其餘內環；頭尾相同的閉合環）。回傳外框（與內框）的閉合環。
 * tol：地圖單位；相距 tol 內的頂點先合成同一點
 */
export function blockOutlines(polygons: Coord[][][], tol: number): Coord[][] {
  const cluster = makeClusterer(tol)
  // 聚類後的環：同一點共用同一個陣列物件（cluster 回傳代表點本身）
  const clustered: Coord[][][] = []
  for (const poly of polygons) {
    const rings: Coord[][] = []
    for (const ring of poly) {
      const out: Coord[] = []
      for (const p of ring) {
        const r = cluster(p)
        if (out[out.length - 1] !== r) out.push(r)
      }
      if (out.length >= 4) rings.push(out)
    }
    if (rings.length) clustered.push(rings)
  }
  if (!clustered.length) return []
  // 所有頂點（代表點）以粗格子索引：接 T 字點與補回直線上的點都用
  const cell = 2 * Math.max(tol * 200, 1)
  const grid = new Map<string, Coord[]>()
  const added = new Set<Coord>()
  for (const g of clustered) {
    for (const ring of g) {
      for (const p of ring) {
        if (added.has(p)) continue
        added.add(p)
        const k = `${Math.floor(p[0] / cell)},${Math.floor(p[1] / cell)}`
        grid.set(k, [...(grid.get(k) ?? []), p])
      }
    }
  }
  const geoms: Pair[][][] = clustered.map((g) =>
    g.map((ring) => restoreVertices(ring, grid, cell, tol, new Set(ring)).map((p) => [p[0], p[1]] as Pair)),
  )
  const [first, ...rest] = geoms
  const union = polygonClipping.union(first, ...rest)
  const result: Coord[][] = []
  for (const poly of union) {
    for (const ring of poly) {
      let r = ring.map((p) => [p[0], p[1]])
      if (r.length && (r[0][0] !== r[r.length - 1][0] || r[0][1] !== r[r.length - 1][1])) r.push([r[0][0], r[0][1]])
      r = restoreVertices(r, grid, cell, 1e-6)
      if (r.length >= 4) result.push(r)
    }
  }
  return result
}

/**
 * 給 OpenLayers 沿邊描繪用：每一圈外框做成一個面（[環]）。
 * 一定要是面：OpenLayers 只對面的環比較「往哪個方向走比較近」；給閉合的線會照點的順序走，可能繞最遠的路
 * （2026-10-11 使用者回報，outline.test.ts 有重現）
 */
export function outlinePolygons(polygons: Coord[][][], tol: number): Coord[][][] {
  return blockOutlines(polygons, tol).map((ring) => [ring])
}
