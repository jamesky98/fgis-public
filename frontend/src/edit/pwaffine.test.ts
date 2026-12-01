import { describe, expect, it } from 'vitest'
import { cross, delaunay, DuplicateSourceError, fitPwAffine, frameOf, virtualPoints, type Box, type Tri } from './pwaffine'
import { GeorefError, type Pt } from './georef'

const area = (pts: Pt[], tris: Tri[]) => tris.reduce((s, t) => s + cross(pts[t[0]], pts[t[1]], pts[t[2]]) / 2, 0)
/** 凸包面積（monotone chain） */
function hullArea(pts: Pt[]): number {
  const p = [...pts].sort((a, b) => a[0] - b[0] || a[1] - b[1])
  const half = (list: Pt[]) => {
    const h: Pt[] = []
    for (const q of list) {
      while (h.length >= 2 && cross(h[h.length - 2], h[h.length - 1], q) <= 0) h.pop()
      h.push(q)
    }
    return h.slice(0, -1)
  }
  const hull = [...half(p), ...half([...p].reverse())]
  let a = 0
  for (let i = 0; i < hull.length; i++) a += cross([0, 0], hull[i], hull[(i + 1) % hull.length]) / 2
  return a
}
function hullCount(pts: Pt[]): number {
  const p = [...pts].sort((a, b) => a[0] - b[0] || a[1] - b[1])
  const half = (list: Pt[]) => {
    const h: Pt[] = []
    for (const q of list) {
      while (h.length >= 2 && cross(h[h.length - 2], h[h.length - 1], q) <= 0) h.pop()
      h.push(q)
    }
    return h.length - 1
  }
  return half(p) + half([...p].reverse())
}
/** 每個三角形的外接圓裡（嚴格）沒有別的點 */
function isDelaunay(pts: Pt[], tris: Tri[]): boolean {
  return tris.every((t) => {
    const [a, b, c] = t.map((k) => pts[k])
    const d = 2 * (a[0] * (b[1] - c[1]) + b[0] * (c[1] - a[1]) + c[0] * (a[1] - b[1]))
    const a2 = a[0] ** 2 + a[1] ** 2; const b2 = b[0] ** 2 + b[1] ** 2; const c2 = c[0] ** 2 + c[1] ** 2
    const ox = (a2 * (b[1] - c[1]) + b2 * (c[1] - a[1]) + c2 * (a[1] - b[1])) / d
    const oy = (a2 * (c[0] - b[0]) + b2 * (a[0] - c[0]) + c2 * (b[0] - a[0])) / d
    const r2 = (a[0] - ox) ** 2 + (a[1] - oy) ** 2
    return pts.every((p, i) => t.includes(i) || (p[0] - ox) ** 2 + (p[1] - oy) ** 2 >= r2 * (1 - 1e-9))
  })
}
let seed = 12345
const rnd = () => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 }

describe('Delaunay 三角網（delaunator）', () => {
  it('正方形 4 點：2 個三角形、逆時針、面積剛好', () => {
    const pts: Pt[] = [[0, 0], [1, 0], [1, 1], [0, 1]]
    const t = delaunay(pts)
    expect(t).toHaveLength(2)
    expect(t.every((x) => cross(pts[x[0]], pts[x[1]], pts[x[2]]) > 0)).toBe(true)
    expect(area(pts, t)).toBeCloseTo(1, 12)
  })

  it('5×5 格點（大量共圓）：32 個三角形、蓋滿、不重疊、符合 Delaunay', () => {
    const pts: Pt[] = []
    for (let j = 0; j < 5; j++) for (let i = 0; i < 5; i++) pts.push([i * 10, j * 10])
    const t = delaunay(pts)
    expect(t).toHaveLength(32)
    expect(area(pts, t)).toBeCloseTo(1600, 9)
    expect(t.every((x) => cross(pts[x[0]], pts[x[1]], pts[x[2]]) > 0)).toBe(true)
    expect(isDelaunay(pts, t)).toBe(true)
  })

  it('隨機 60 點（TWD97 大坐標）：面積等於凸包、符合 Delaunay；三角形數 = 2n − 2 − 凸包點數', () => {
    const pts: Pt[] = Array.from({ length: 60 }, () => [215000 + rnd() * 800, 2670000 + rnd() * 600])
    const t = delaunay(pts)
    // 37 萬平方公尺的面積，大坐標相乘的浮點誤差約 1e-4；少一個三角形會差到幾十以上
    expect(area(pts, t)).toBeCloseTo(hullArea(pts), 2)
    expect(isDelaunay(pts, t)).toBe(true)
    expect(t).toHaveLength(2 * 60 - 2 - hullCount(pts))
    expect(t.every((x) => cross(pts[x[0]], pts[x[1]], pts[x[2]]) > 0)).toBe(true)
  })

  it('外框 8 點（邊上三點一直線）加裡面的點：蓋滿外框、沒有零面積的三角形', () => {
    const frame: Box = [-10, -5, 110, 65]
    const pts: Pt[] = [[20, 10], [80, 15], [50, 50], [10, 40], ...virtualPoints(frame)]
    const t = delaunay(pts)
    expect(area(pts, t)).toBeCloseTo(120 * 70, 9)
    expect(t.every((x) => cross(pts[x[0]], pts[x[1]], pts[x[2]]) > 1e-9)).toBe(true)
  })

  it('同一組點每次同一份；順序反過來仍是有效的三角網（面積相同）', () => {
    const pts: Pt[] = Array.from({ length: 20 }, () => [rnd() * 100, rnd() * 100])
    expect(delaunay(pts)).toEqual(delaunay(pts))
    const rev = [...pts].reverse()
    expect(area(rev, delaunay(rev))).toBeCloseTo(area(pts, delaunay(pts)), 9)
  })

  it('少於 3 點、全部一直線：沒有三角形', () => {
    expect(delaunay([[0, 0], [1, 1]])).toEqual([])
    expect(delaunay([[0, 0], [1, 1], [2, 2], [3, 3]])).toEqual([])
  })
})

describe('虛擬控制點的外框', () => {
  it('各邊往外 10%；只有寬（一條水平線）時高度用寬算', () => {
    expect(frameOf([0, 0, 100, 50])).toEqual([-10, -5, 110, 55])
    expect(frameOf([0, 7, 100, 7])).toEqual([-10, -3, 110, 17])
    expect(frameOf([3, 4, 3, 4])).toEqual([2.9, 3.9, 3.1, 4.1])
    expect(virtualPoints([0, 0, 10, 20])).toEqual([[0, 0], [10, 0], [10, 20], [0, 20], [5, 0], [10, 10], [5, 20], [0, 10]])
  })
})

describe('分段仿射', () => {
  // 本地坐標（公尺）→ 3826：平移、轉 30°、放大 1.001，再加局部的變形
  const ang = Math.PI / 6
  const g = ([x, y]: Pt): Pt => [215000 + 1.001 * (x * Math.cos(ang) - y * Math.sin(ang)), 2670000 + 1.001 * (x * Math.sin(ang) + y * Math.cos(ang))]
  const BOX: Box = [0, 0, 200, 100]
  const SRC: Pt[] = [[10, 10], [190, 15], [180, 90], [20, 85], [100, 50], [60, 30]]
  const DST: Pt[] = SRC.map((p, i) => { const q = g(p); return i === 4 ? [q[0] + 0.8, q[1] - 0.5] : q })

  it('真的控制點殘差為零；虛擬點照全域仿射；三角網蓋滿外框', () => {
    const f = fitPwAffine(SRC, DST, BOX)
    SRC.forEach((p, i) => {
      const q = f.forward(p)
      expect(Math.hypot(q[0] - DST[i][0], q[1] - DST[i][1])).toBeLessThan(1e-6)
    })
    expect(f.nReal).toBe(6)
    expect(f.src).toHaveLength(14)
    f.src.slice(6).forEach((v, k) => expect(f.dst[6 + k]).toEqual(f.global(v)))
    expect(area(f.src, f.tris)).toBeCloseTo(240 * 120, 6)
    expect(f.flipped).toEqual([])
  })

  it('剛好 3 點：整張就是那一組仿射（虛擬點也在同一個仿射上）', () => {
    const f = fitPwAffine(SRC.slice(0, 3), SRC.slice(0, 3).map(g), BOX)
    for (const p of [[0, 0], [200, 100], [57.3, 12.9]] as Pt[]) {
      const q = f.forward(p); const r = g(p)
      expect(Math.hypot(q[0] - r[0], q[1] - r[1])).toBeLessThan(1e-6)
    }
  })

  it('三角形的邊上兩邊算出來一樣（連續）；反算回得去', () => {
    const f = fitPwAffine(SRC, DST, BOX)
    const t = f.tris[0]
    const a = f.src[t[0]]; const b = f.src[t[1]]
    const mid: Pt = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2]
    const q = f.forward(mid)
    const da = f.dst[t[0]]; const db = f.dst[t[1]]
    expect(Math.hypot(q[0] - (da[0] + db[0]) / 2, q[1] - (da[1] + db[1]) / 2)).toBeLessThan(1e-6)
    for (const p of [[33, 44], [150, 70], [5, 95]] as Pt[]) {
      const back = f.inverse(f.forward(p))
      expect(Math.hypot(back[0] - p[0], back[1] - p[1])).toBeLessThan(1e-6)
    }
  })

  it('翻面：靠近外框的點和整體趨勢差很多時，夾在它和虛擬點之間的三角形翻面；整張鏡像不算翻面', () => {
    const src: Pt[] = [...SRC, [199, 50]]
    // 靠右邊外框的點（199, 50）被點到 260 的位置：越過右邊中間的虛擬點（220, 50），夾在中間的三角形翻面
    const dst: Pt[] = [...DST, g([260, 50])]
    const f = fitPwAffine(src, dst, BOX)
    expect(f.flipped.length).toBeGreaterThan(0)
    expect(f.flipped.every((i) => f.tris[i].includes(6))).toBe(true)
    // 往內拉到 150（沒越過相連的點）不翻面：只看三角形的方向，不是看偏多少
    expect(fitPwAffine(src, [...DST, g([150, 50])], BOX).flipped).toEqual([])
    // 鏡像：全部的目標點 x 反號（整張翻面的圖，例如掃描時翻過來）
    const mir = SRC.map(g).map(([x, y]) => [-x, y] as Pt)
    expect(fitPwAffine(SRC, mir, BOX).flipped).toEqual([])
  })

  it('錯誤：少於 3 點、來源點重疊（帶兩個索引）、全部一直線', () => {
    expect(() => fitPwAffine(SRC.slice(0, 2), DST.slice(0, 2), BOX)).toThrow(GeorefError)
    const dup: Pt[] = [SRC[0], SRC[1], SRC[2], SRC[1]]
    try {
      fitPwAffine(dup, dup.map(g), BOX)
      expect.unreachable()
    } catch (e) {
      expect(e).toBeInstanceOf(DuplicateSourceError)
      expect([(e as DuplicateSourceError).i, (e as DuplicateSourceError).j]).toEqual([1, 3])
    }
    const line: Pt[] = [[0, 0], [50, 0], [100, 0]]
    expect(() => fitPwAffine(line, line.map(g), BOX)).toThrow(GeorefError)
  })

  it('真的點剛好在虛擬點上：那個虛擬點讓給真的點', () => {
    const src: Pt[] = [[10, 10], [190, 15], [180, 90], [-20, -10]]   // 第 4 點就是外框的左下角
    const f = fitPwAffine(src, src.map(g), BOX)
    expect(f.src).toHaveLength(4 + 7)
    expect(area(f.src, f.tris)).toBeCloseTo(240 * 120, 6)
  })
})
