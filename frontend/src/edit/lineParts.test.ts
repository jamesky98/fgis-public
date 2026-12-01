import { describe, expect, it } from 'vitest'
import { addPath, arrowMarks, cutAt, cutLine, joinLines, pathIndexAt, pathsOf, removePathAt, reversePathAt, type Path } from './lineParts'

const A: Path = [[0, 0], [100, 0], [200, 0]]
const B: Path = [[0, 50], [100, 50]]
const ok = (r: ReturnType<typeof addPath>) => {
  if ('error' in r) throw new Error(r.error)
  return r.paths
}

describe('線的多段', () => {
  it('LineString、MultiLineString 都換成段的清單', () => {
    expect(pathsOf('LineString', A)).toEqual([A])
    expect(pathsOf('MultiLineString', [A, B])).toEqual([A, B])
  })

  it('點到第幾段：最近、在容許距離內；反過來排也一樣；太遠回 -1', () => {
    expect(pathIndexAt([A, B], [50, 45], 10)).toBe(1)
    expect(pathIndexAt([B, A], [50, 45], 10)).toBe(0)
    expect(pathIndexAt([A, B], [50, 5], 10)).toBe(0)
    expect(pathIndexAt([A, B], [50, 25], 10)).toBe(-1)
  })

  it('加一段：至少兩個不同的點', () => {
    expect(ok(addPath([A], B))).toEqual([A, B])
    expect('error' in addPath([A], [[1, 1]])).toBe(true)
    expect('error' in addPath([A], [[1, 1], [1, 1]])).toBe(true)
  })

  it('刪一段：點在哪一段刪哪一段；只剩一段不能刪；點在外面要說', () => {
    expect(ok(removePathAt([A, B], [50, 48], 5))).toEqual([A])
    expect(ok(removePathAt([B, A], [150, 2], 5))).toEqual([B])
    const one = removePathAt([A], [50, 0], 5)
    expect('error' in one && one.error).toContain('只剩一段')
    expect('error' in removePathAt([A, B], [50, 25], 5)).toBe(true)
  })
})

describe('在頂點切斷', () => {
  it('中間的頂點把那一段分成兩段，頂點兩段都留（仍相接）；回傳新的那一段的編號', () => {
    const r = cutAt([B, A], [101, 1], 5)
    if ('error' in r) throw new Error(r.error)
    expect(r.paths).toEqual([B, [[0, 0], [100, 0]], [[100, 0], [200, 0]]])
    expect(r.cut).toBe(2)
  })

  it('端點不能切；附近沒有頂點要說（邊的中間不算）', () => {
    const end = cutAt([A], [0, 1], 5)
    expect('error' in end && end.error).toContain('端點')
    const mid = cutAt([A], [50, 0], 5)
    expect('error' in mid && mid.error).toContain('沒有頂點')
  })

  it('兩段都有頂點在附近：取最近的那一個', () => {
    const C: Path = [[0, 3], [100, 3], [200, 3]]
    const r = cutAt([C, A], [100, 1], 5)
    if ('error' in r) throw new Error(r.error)
    expect(r.paths).toHaveLength(3)
    expect(r.paths[0]).toEqual(C)
  })
})

// 23-3（決策紀錄第 23 條 2026-10-25 補充）
describe('反轉方向', () => {
  it('只反轉指定的那一段', () => {
    expect(reversePathAt([[[0, 0], [1, 0]], [[5, 5], [6, 6], [7, 7]]], 1)).toEqual([[[0, 0], [1, 0]], [[7, 7], [6, 6], [5, 5]]])
  })
})

describe('截斷', () => {
  const P1: Path = [[0, 0], [100, 0]]
  const P2: Path = [[100, 0], [200, 0]]
  const P4: Path = [[200, 0], [300, 0]]
  const P3: Path = [[0, 50], [50, 50]]
  const IN: Path = [[150, 80], [200, 0]]   // 支流：終點接在 P2 的終點（流進來），不是接下去的
  const cut = (paths: Path[], p: number[]) => {
    const r = cutLine(paths, p, 5, 0.01)
    if ('error' in r) throw new Error(r.error)
    return r
  }
  it('斷點後的半段＋順著接下去的段（多跳）變成新的一條；流進來的支流、沒接到的段留著', () => {
    const r = cut([P3, P1, P2, IN, P4], [50, 1])
    expect(r.take).toEqual([[[50, 0], [100, 0]], P2, P4])
    expect(r.keep).toEqual([P3, [[0, 0], [50, 0]], IN])
  })
  it('接下去的段排在被點的那段前面也找得到（反過來排列）', () => {
    const r = cut([P4, P2, P3, P1], [50, 1])
    expect(r.take).toEqual([P4, P2, [[50, 0], [100, 0]]])
    expect(r.keep).toEqual([P3, [[0, 0], [50, 0]]])
  })
  it('點在中間的頂點上：在頂點切開，不多插點', () => {
    const r = cut([[[0, 0], [100, 0], [200, 0]]], [100, 2])
    expect(r).toEqual({ keep: [[[0, 0], [100, 0]]], take: [[[100, 0], [200, 0]]] })
  })
  it('點偏了一點（在 tol 內）：在最近的頂點切開，不留一小截', () => {
    expect(cut([[[0, 0], [100, 0], [200, 0]]], [97, 1])).toEqual({ keep: [[[0, 0], [100, 0]]], take: [[[100, 0], [200, 0]]] })
    expect(cut([[[0, 0], [100, 0], [200, 0]]], [103, -1])).toEqual({ keep: [[[0, 0], [100, 0]]], take: [[[100, 0], [200, 0]]] })
  })
  it('離頂點比 tol 遠：在點的位置插一個點切開', () => {
    expect(cut([[[0, 0], [100, 0]]], [40, 1])).toEqual({ keep: [[[0, 0], [40, 0]]], take: [[[40, 0], [100, 0]]] })
  })
  it('一段的頭尾、沒點到線 → 看得懂的錯誤', () => {
    expect(cutLine([P1, P2], [100, 1], 5, 0.01)).toEqual({ error: expect.stringContaining('頭或尾') })
    expect(cutLine([P1], [3, 1], 5, 0.01)).toEqual({ error: expect.stringContaining('頭或尾') })
    expect(cutLine([P1], [50, 30], 5, 0.01)).toEqual({ error: expect.stringContaining('沒有這條線') })
  })
})

describe('接合', () => {
  const A: Path = [[0, 0], [100, 0]]
  const join = (a: Path[], b: Path[]) => {
    const r = joinLines(a, b, 0.01)
    if ('gap' in r) throw new Error(`gap ${r.gap}`)
    return r
  }
  it('a 的尾接 b 的頭：直接接，不反轉（端點用 a 的）', () => {
    expect(join([A], [[[100, 0.005], [200, 0]]])).toEqual({ paths: [[[0, 0], [100, 0], [200, 0]]], reversed: false })
  })
  it('尾接尾：b 反轉後接在後面', () => {
    expect(join([A], [[[200, 0], [100, 0]]])).toEqual({ paths: [[[0, 0], [100, 0], [200, 0]]], reversed: true })
  })
  it('a 的頭接 b 的尾：b 接在前面，不反轉', () => {
    expect(join([A], [[[-100, 0], [0, 0]]])).toEqual({ paths: [[[-100, 0], [0, 0], [100, 0]]], reversed: false })
  })
  it('頭接頭：b 反轉後接在前面；b 其他的段也一起反轉（順序也倒過來）', () => {
    const r = join([[[50, 50], [60, 50]], A], [[[0, 0], [-100, 0]], [[-100, 0], [-200, 0]]])
    expect(r.reversed).toBe(true)
    expect(r.paths).toEqual([[[50, 50], [60, 50]], [[-100, 0], [0, 0], [100, 0]], [[-100, 0], [-200, 0]].reverse()])
  })
  it('端點沒接上：回傳最近的距離', () => {
    expect(joinLines([A], [[[150, 0], [200, 0]]], 0.01)).toEqual({ gap: 50 })
  })
})

describe('方向箭頭的位置', () => {
  it('每隔 spacing 一個、第一個在一半；角度是行進方向', () => {
    expect(arrowMarks([[0, 0], [300, 0]], 100)).toEqual([
      { at: [50, 0], angle: 0 }, { at: [150, 0], angle: 0 }, { at: [250, 0], angle: 0 },
    ])
    const up = arrowMarks([[0, 0], [0, 100], [0, 200]], 100)
    expect(up.map((m) => m.at)).toEqual([[0, 50], [0, 150]])
    expect(up[0].angle).toBeCloseTo(Math.PI / 2)
  })
  it('比 spacing 短的放中間', () => {
    expect(arrowMarks([[0, 0], [10, 0]], 100)).toEqual([{ at: [5, 0], angle: 0 }])
  })
})
