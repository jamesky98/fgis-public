import { describe, expect, it } from 'vitest'
import Feature from 'ol/Feature'
import LineString from 'ol/geom/LineString'
import Polygon from 'ol/geom/Polygon'
import { getTraceTargets, getTraceTargetUpdate } from 'ol/interaction/tracing'
import { blockOutlines, outlinePolygons, type Coord } from './outline'

const sq = (x0: number, y0: number, x1: number, y1: number): Coord[][] => [[[x0, y0], [x1, y0], [x1, y1], [x0, y1], [x0, y0]]]
const TOL = 0.011
const has = (ring: Coord[], p: Coord) => ring.some((q) => q[0] === p[0] && q[1] === p[1])
const area = (ring: Coord[]) => Math.abs(ring.slice(0, -1).reduce((a, p, i) => a + p[0] * ring[i + 1][1] - ring[i + 1][0] * p[1], 0) / 2)

describe('blockOutlines（街廓外框：相鄰建物合起來的外框）', () => {
  it('兩棟並排：共邊抵銷，剩一圈外框（含共邊兩端的點）', () => {
    const r = blockOutlines([sq(0, 0, 10, 8), sq(10, 0, 20, 8)], TOL)
    expect(r).toHaveLength(1)
    expect(r[0]).toHaveLength(7) // 6 個頂點＋閉合
    expect(area(r[0])).toBeCloseTo(160, 6)
  })

  it('使用者回報的情況：沿第 2 棟的邊走到轉角，接著是第 3 棟的邊——外框一路連過去（L 形三棟）', () => {
    // 2 號（左上）、3 號（右上，與 2 共邊）、4 號（3 的下方，與 3 共邊）
    const r = blockOutlines([sq(0, 4, 4, 8), sq(4, 4, 8, 8), sq(4, 0, 8, 4)], TOL)
    expect(r).toHaveLength(1)
    // 2 號的下邊 (0,4)→(4,4) 接著 4 號的左邊 (4,4)→(4,0)：同一圈上
    for (const p of [[0, 4], [4, 4], [4, 0], [8, 0], [8, 8], [0, 8]]) expect(has(r[0], p)).toBe(true)
    expect(area(r[0])).toBeCloseTo(48, 6)
  })

  it('T 字形（一棟的角在另一棟的邊上）：先切開再抵銷', () => {
    const r = blockOutlines([sq(0, 0, 20, 10), sq(0, -10, 10, 0), sq(10, -10, 20, 0)], TOL)
    expect(r).toHaveLength(1)
    expect(area(r[0])).toBeCloseTo(400, 6)
    expect(has(r[0], [10, 0])).toBe(false) // 中間的 T 點在共邊上，抵銷後不在外框
  })

  it('共點差 0.1 mm（匯入資料的微小落差）：在容許距離內視為同一點，仍抵銷成一圈；外框用先出現的坐標', () => {
    const a = sq(0, 0, 10, 8)
    const b: Coord[][] = [[[10.0001, 0], [20, 0], [20, 8], [10, 8.0001], [10.0001, 0]]]
    const r = blockOutlines([a, b], TOL)
    expect(r).toHaveLength(1)
    expect(has(r[0], [10, 0])).toBe(true)
    expect(has(r[0], [10.0001, 0])).toBe(false)
  })

  it('中間有空地（四棟圍一圈）：外框＋內框兩圈', () => {
    const r = blockOutlines([sq(0, 0, 30, 10), sq(0, 20, 30, 30), sq(0, 10, 10, 20), sq(20, 10, 30, 20)], TOL)
    expect(r).toHaveLength(2)
    expect(r.map(area).sort((x, y) => x - y)).toEqual([100, 900].map((v) => expect.closeTo(v, 6)))
  })

  it('分開的建物：各自一圈；不改動傳入的坐標', () => {
    const polys = [sq(0, 0, 10, 8), sq(30, 0, 40, 8)]
    const before = JSON.stringify(polys)
    expect(blockOutlines(polys, TOL)).toHaveLength(2)
    expect(JSON.stringify(polys)).toBe(before)
  })
})

describe('街廓外框交給 OpenLayers 描繪：要用面（環），不能用閉合的線', () => {
  // 2026-10-11 使用者回報「沿最遠的路徑描繪」：外框原本給閉合的 LineString，OpenLayers 不當成環，
  // 只照點的順序走，不比較兩個方向哪個近。給 Polygon（ring＝true）才會選近的方向。
  // 正方形外框，起點在左邊中間 (0,5)，游標在下邊中間 (5,0)：近的路經過 (0,0)（10），遠的路繞過另外三個角（30）
  const ring = [[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]
  const start = [0, 5]
  const cursor = [5, 0]
  const fakeMap = { getPixelFromCoordinate: (c: number[]) => c } as never
  // OpenLayers 描出來的路徑長度：從 startIndex 走到 endIndex（環可以超過頭尾、繞回來）
  const tracedLength = (geom: Polygon | LineString) => {
    const targets = getTraceTargets(start, [new Feature(geom)])
    const state = { active: true, startCoord: start, targets, targetIndex: -1 }
    const u = getTraceTargetUpdate(cursor, state, fakeMap, 1)
    const c = targets[u.index].coordinates
    const n = c.length
    const at = (t: number) => {
      const k = ((Math.floor(t) % n) + n) % n
      const f = t - Math.floor(t)
      const a = c[k]
      const b = c[(k + 1) % n]
      return [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f]
    }
    const s = targets[u.index].startIndex
    const e = u.endIndex
    const step = e > s ? 1 : -1
    const marks = [s]
    for (let t = step > 0 ? Math.floor(s) + 1 : Math.ceil(s) - 1; step > 0 ? t < e : t > e; t += step) marks.push(t)
    marks.push(e)
    let len = 0
    for (let i = 1; i < marks.length; i++) {
      const p = at(marks[i - 1])
      const q = at(marks[i])
      len += Math.hypot(q[0] - p[0], q[1] - p[1])
    }
    return len
  }

  it('閉合的線：走遠路 30（重現問題）；面：走近路 10', () => {
    expect(tracedLength(new LineString(ring))).toBeCloseTo(30, 6)
    expect(tracedLength(new Polygon([ring]))).toBeCloseTo(10, 6)
  })

  it('outlinePolygons 給的是面', () => {
    const polys = outlinePolygons([sq(0, 0, 10, 8), sq(10, 0, 20, 8)], TOL)
    expect(polys).toHaveLength(1)
    expect(new Polygon(polys[0]).getType()).toBe('Polygon')
  })
})

describe('建物重疊（2026-10-12 NAS 真資料：189071、195548 共用同一條邊、同一個方向，兩棟重疊）', () => {
  it('三棟共用一條邊（兩棟重疊）：外框仍是合起來的外框，不含那條共邊', () => {
    // A、C 重疊（同一個方向的邊 (10,0)→(10,8)），B 在右邊與 A 共邊
    const A = sq(0, 0, 10, 8)
    const C = sq(2, 0, 10, 8)
    const B = sq(10, 0, 20, 8)
    const r = blockOutlines([A, B, C], TOL)
    expect(r).toHaveLength(1)
    expect(area(r[0])).toBeCloseTo(160, 6)
    const hasSharedEdge = r[0].some((p, i) => i + 1 < r[0].length && p[0] === 10 && r[0][i + 1][0] === 10)
    expect(hasSharedEdge).toBe(false)
  })

  it('部分重疊的兩棟：外框是聯集', () => {
    const r = blockOutlines([sq(0, 0, 10, 8), sq(5, 4, 15, 12)], TOL)
    expect(r).toHaveLength(1)
    expect(area(r[0])).toBeCloseTo(80 + 80 - 20, 6)
  })
})

describe('T 字點的微小落差（2026-10-12 NAS 真資料：353235 的角離 196011 的邊 8×10⁻⁶）', () => {
  // 原始坐標（EPSG:3857，前端讀進來的值）：353235 的 [5] 在 196011 [3]→[4] 這條邊上，但偏了 8.4×10⁻⁶
  const A: Coord[][] = [[
    [13434548.670435717, 2769741.2086152164], [13434539.755302977, 2769737.135159776], [13434536.216901643, 2769735.5136579107],
    [13434536.041796083, 2769735.4361995775], [13434532.913607072, 2769742.351461547], [13434545.531226078, 2769748.145836457],
    [13434548.670435717, 2769741.2086152164],
  ]]
  const B: Coord[][] = [[
    [13434532.864960456, 2769735.0070682177], [13434534.275712363, 2769732.18575549], [13434537.14653071, 2769733.5332863075],
    [13434536.216901643, 2769735.5136579107], [13434536.041796083, 2769735.4361995775], [13434535.663309814, 2769736.2728715804],
    [13434532.864960456, 2769735.0070682177],
  ]]
  // 尖刺：走到一點又沿原路折回（前後兩段方向相反、共線）
  const spikes = (ring: Coord[]) => {
    const n = ring.length - 1
    let k = 0
    for (let i = 0; i < n; i++) {
      const a = ring[(i - 1 + n) % n]
      const b = ring[i]
      const c = ring[(i + 1) % n]
      const u = [b[0] - a[0], b[1] - a[1]]
      const v = [c[0] - b[0], c[1] - b[1]]
      const cross = (u[0] * v[1] - u[1] * v[0]) / (Math.hypot(...u) * Math.hypot(...v))
      const dot = u[0] * v[0] + u[1] * v[1]
      if (Math.abs(cross) < 1e-3 && dot < 0) k++
    }
    return k
  }

  it('外框沒有尖刺；兩棟共用的那個角（全部邊都是共邊）不在外框上', () => {
    for (const polys of [[A, B], [B, A]]) {
      const r = blockOutlines(polys, 0.011)
      expect(r).toHaveLength(1)
      expect(spikes(r[0])).toBe(0)
      expect(has(r[0], A[0][3])).toBe(false)
      expect(has(r[0], B[0][5])).toBe(true) // T 點本身是外框的角
    }
  })
})
