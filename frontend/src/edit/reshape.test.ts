import { describe, expect, it } from 'vitest'
import { reshapeParts, reshapePaths } from './reshape'
import type { Part } from './parts'

const sq: Part = [[[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]] // 逆時針
const sqCw: Part = [[[0, 0], [0, 10], [10, 10], [10, 0], [0, 0]]] // 順時針（同一個正方形反過來排）

function area(r: number[][]): number {
  let s = 0
  for (let i = 0; i + 1 < r.length; i++) s += r[i][0] * r[i + 1][1] - r[i + 1][0] * r[i][1]
  return Math.abs(s) / 2
}
const outer = (r: ReturnType<typeof reshapeParts>) => {
  if ('error' in r) throw new Error(r.error)
  return r.parts[0][0]
}
const has = (r: number[][], c: number[]) => r.some((p) => p[0] === c[0] && p[1] === c[1])

describe('reshapeParts（重畫一段邊）', () => {
  for (const [name, part] of [['逆時針', sq], ['順時針', sqCw]] as const) {
    it(`往外畫＝擴大（${name}）`, () => {
      const r = outer(reshapeParts([part], [[10, 2], [15, 2], [15, 8], [10, 8]], 0.5))
      expect(area(r)).toBeCloseTo(130)
      expect(has(r, [15, 2]) && has(r, [15, 8])).toBe(true)
      expect(r[0]).toEqual(r[r.length - 1])
    })
    it(`往內畫＝切掉小的那邊（${name}）`, () => {
      const r = outer(reshapeParts([part], [[10, 2], [7, 2], [7, 8], [10, 8]], 0.5))
      expect(area(r)).toBeCloseTo(82)
      expect(has(r, [10, 10]) && has(r, [0, 0])).toBe(true)
    })
    it(`反方向畫結果一樣（${name}）`, () => {
      const r = outer(reshapeParts([part], [[10, 8], [15, 8], [15, 2], [10, 2]], 0.5))
      expect(area(r)).toBeCloseTo(130)
    })
  }

  it('起終點跨過轉角：轉角那個頂點被換掉', () => {
    const r = outer(reshapeParts([sq], [[5, 0], [12, -2], [10, 5]], 0.5))
    expect(has(r, [10, 0])).toBe(false)
    expect(has(r, [12, -2]) && has(r, [0, 0]) && has(r, [10, 10])).toBe(true)
  })

  it('起終點剛好在頂點上：只換掉兩個頂點之間那條邊', () => {
    const r = outer(reshapeParts([sq], [[10, 0], [14, 5], [10, 10]], 0.5))
    expect(area(r)).toBeCloseTo(120)
    expect(r.length).toBe(6) // 5 個角＋收尾
  })

  it('起點或終點不在邊上：擋下來', () => {
    expect(reshapeParts([sq], [[10, 2], [15, 2], [15, 8]], 0.5)).toHaveProperty('error')
    expect(reshapeParts([sq], [[12, 2], [15, 2], [10, 8]], 0.5)).toHaveProperty('error')
  })

  it('起點和終點同一點：擋下來', () => {
    // 畫回原點、圍出一塊有面積的：沒擋的話整個形狀會被換成這一小塊
    const r = reshapeParts([sq], [[10, 2], [15, 2], [15, 8], [10, 2]], 0.5)
    expect('error' in r && r.error).toMatch('同一點')
  })

  it('改完和同一筆的另一塊重疊：擋下來', () => {
    const other: Part = [[[20, 0], [30, 0], [30, 10], [20, 10], [20, 0]]]
    expect(reshapeParts([sq, other], [[10, 2], [25, 2], [25, 8], [10, 8]], 0.5)).toHaveProperty('error')
    const ok = reshapeParts([sq, other], [[10, 2], [15, 2], [15, 8], [10, 8]], 0.5)
    expect('parts' in ok && ok.parts[1]).toEqual(other)
  })

  it('洞會跑到外框外面：擋下來', () => {
    const withHole: Part = [sq[0], [[6, 4], [8, 4], [8, 6], [6, 6], [6, 4]]]
    expect(reshapeParts([withHole], [[10, 2], [5, 2], [5, 8], [10, 8]], 0.5)).toHaveProperty('error')
    const ok = reshapeParts([withHole], [[10, 2], [15, 2], [15, 8], [10, 8]], 0.5)
    expect('parts' in ok && ok.parts[0][1]).toEqual(withHole[1])
  })

  it('改洞的邊：起終點在洞上就改洞', () => {
    const withHole: Part = [sq[0], [[4, 4], [6, 4], [6, 6], [4, 6], [4, 4]]]
    const r = reshapeParts([withHole], [[6, 4.5], [7, 4.5], [7, 5.5], [6, 5.5]], 0.1)
    if ('error' in r) throw new Error(r.error)
    expect(r.parts[0][0]).toEqual(sq[0])
    expect(area(r.parts[0][1])).toBeCloseTo(5)
  })
})

describe('reshapePaths（線的重畫一段）', () => {
  const line = [[0, 0], [10, 0], [20, 0]]
  it('起終點之間換成畫的線', () => {
    const r = reshapePaths([line], [[5, 0], [5, 5], [15, 5], [15, 0]], 0.5)
    expect(r).toEqual({ paths: [[[0, 0], [5, 0], [5, 5], [15, 5], [15, 0], [20, 0]]] })
  })
  it('反方向畫結果一樣', () => {
    const r = reshapePaths([line], [[15, 0], [15, 5], [5, 5], [5, 0]], 0.5)
    expect(r).toEqual({ paths: [[[0, 0], [5, 0], [5, 5], [15, 5], [15, 0], [20, 0]]] })
  })
  it('起點在頂點上', () => {
    const r = reshapePaths([line], [[10, 0], [10, 3], [20, 0]], 0.5)
    expect(r).toEqual({ paths: [[[0, 0], [10, 0], [10, 3], [20, 0]]] })
  })
  it('只改點到的那一段，其他段不動', () => {
    const other = [[0, 10], [20, 10]]
    const r = reshapePaths([other, line], [[5, 0], [5, 5], [15, 0]], 0.5)
    expect('paths' in r && r.paths[0]).toEqual(other)
  })
  it('起終點不在同一段線上：擋下來', () => {
    expect(reshapePaths([line], [[5, 0], [5, 5], [15, 3]], 0.5)).toHaveProperty('error')
    expect(reshapePaths([line, [[0, 10], [20, 10]]], [[5, 0], [5, 5], [15, 10]], 0.5)).toHaveProperty('error')
  })
})
