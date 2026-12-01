import { describe, expect, it } from 'vitest'
import { addHole, addPart, inRing, partIndexAt, partsOf, removeHoleAt, removePartAt, shapeOf, type Part, type Ring } from './parts'

const sq = (x: number, y: number, s: number): Ring => [[x, y], [x + s, y], [x + s, y + s], [x, y + s], [x, y]]
const A: Part = [sq(0, 0, 100)]
const parts = (r: ReturnType<typeof addPart>) => {
  if ('error' in r) throw new Error(r.error)
  return r.parts
}

describe('多塊', () => {
  it('加一塊：不重疊就加上；只碰到邊也可以；一塊存 Polygon、多塊存 MultiPolygon', () => {
    const two = parts(addPart([A], sq(200, 0, 50)))
    expect(two).toHaveLength(2)
    expect(shapeOf(two).type).toBe('MultiPolygon')
    expect(parts(addPart([A], sq(100, 0, 50)))).toHaveLength(2) // 共邊
    expect(shapeOf([A])).toEqual({ type: 'Polygon', coordinates: A })
    expect(partsOf(shapeOf(two))).toEqual(two)
  })

  it('加一塊：和原本的重疊要擋；沒閉合的環自動閉合；太少點要擋', () => {
    const r = addPart([A], sq(50, 50, 100))
    expect('error' in r && r.error).toContain('重疊')
    const open = sq(300, 0, 10).slice(0, 4)
    const ok = parts(addPart([A], open))
    expect(ok[1][0]).toHaveLength(5)
    expect(ok[1][0][4]).toEqual(ok[1][0][0])
    expect('error' in addPart([A], [[300, 0], [310, 0], [300, 0]])).toBe(true)
  })

  it('加一塊：新的一塊落在既有的洞裡不算重疊（洞是空的）', () => {
    const withHole: Part = [sq(0, 0, 100), sq(30, 30, 40)]
    expect(parts(addPart([withHole], sq(40, 40, 10)))).toHaveLength(2)
  })

  it('刪一塊：點在哪一塊就刪哪一塊（反過來排也一樣）；只剩一塊不能刪；點在外面要說', () => {
    const B: Part = [sq(200, 0, 50)]
    expect(parts(removePartAt([A, B], [220, 20]))).toEqual([A])
    expect(parts(removePartAt([B, A], [220, 20]))).toEqual([A])
    expect(parts(removePartAt([A, B], [50, 50]))).toEqual([B])
    const one = removePartAt([A], [50, 50])
    expect('error' in one && one.error).toContain('只剩一塊')
    const out = removePartAt([A, B], [150, 150])
    expect('error' in out && out.error).toContain('不在任何一塊')
  })

  it('刪一塊：點在洞裡不算點到那一塊', () => {
    const withHole: Part = [sq(0, 0, 100), sq(30, 30, 40)]
    const r = removePartAt([withHole, [sq(200, 0, 50)]], [50, 50])
    expect('error' in r).toBe(true)
  })
})

describe('挖洞', () => {
  it('洞整個在某一塊裡：加到那一塊（第二塊也找得到）', () => {
    const B: Part = [sq(200, 0, 100)]
    const r = parts(addHole([A, B], sq(230, 30, 20)))
    expect(r[0]).toEqual(A)
    expect(r[1]).toHaveLength(2)
    expect(parts(addHole([A], sq(10, 10, 20)))[0]).toHaveLength(2)
  })

  it('洞跑出外面、和既有的洞重疊、把整塊挖掉都要擋', () => {
    expect('error' in addHole([A], sq(90, 90, 20))).toBe(true)
    const withHole: Part = [sq(0, 0, 100), sq(30, 30, 40)]
    expect('error' in addHole([withHole], sq(50, 50, 30))).toBe(true)
    const all = addHole([A], sq(0, 0, 100))
    expect('error' in all && all.error).toContain('整塊挖掉')
  })

  it('刪洞：點在哪個洞就刪哪個；點不在洞裡要說', () => {
    const p: Part = [sq(0, 0, 100), sq(10, 10, 20), sq(60, 60, 20)]
    expect(parts(removeHoleAt([p], [70, 70]))[0]).toEqual([sq(0, 0, 100), sq(10, 10, 20)])
    expect(parts(removeHoleAt([p], [20, 20]))[0]).toEqual([sq(0, 0, 100), sq(60, 60, 20)])
    const r = removeHoleAt([p], [50, 50])
    expect('error' in r && r.error).toContain('不是洞')
  })
})

describe('inRing', () => {
  it('凹多邊形：凹進去的地方在外面', () => {
    const L: Ring = [[0, 0], [100, 0], [100, 40], [40, 40], [40, 100], [0, 100], [0, 0]]
    expect([inRing([20, 20], L), inRing([70, 70], L), inRing([20, 80], L)]).toEqual([true, false, true])
  })
})

describe('partIndexAt', () => {
  it('點在第幾塊（反過來排也一樣）；在洞裡、在外面回 -1', () => {
    const holed: Part = [sq(0, 0, 100), sq(30, 30, 40)]
    const B: Part = [sq(200, 0, 50)]
    expect([partIndexAt([holed, B], [10, 10]), partIndexAt([B, holed], [10, 10])]).toEqual([0, 1])
    expect([partIndexAt([holed, B], [50, 50]), partIndexAt([holed, B], [150, 10])]).toEqual([-1, -1])
  })
})
