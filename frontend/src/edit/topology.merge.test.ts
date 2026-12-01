import { describe, expect, it } from 'vitest'
import { closestSegment, dropRepeatedVertices, extendSegment, mergeVertices, perpendicularFoot, pickMergeBase, pickPerpendicular } from './topology'

// 數化時在右下角連點兩次：(10,0) 與 (10.0102,0.0003) 兩個很近的頂點
const DOUBLE = [[[0, 0], [10, 0], [10.0102, 0.0003], [10, 8], [0, 8], [0, 0]]]

describe('mergeVertices（聚合端點）', () => {
  it('半徑內的頂點移到基準點，連在一起的重複點去掉；環仍閉合', () => {
    const r = mergeVertices(DOUBLE, [10, 0], 0.05)
    expect(r.coords[0]).toEqual([[0, 0], [10, 0], [10, 8], [0, 8], [0, 0]])
    expect(r).toMatchObject({ moved: 1, removed: 1, tooFew: false })
  })

  it('基準點是別的位置（鄰棟的角）：兩個重複點都移過去、只留一個', () => {
    const r = mergeVertices(DOUBLE, [10.005, 0.001], 0.05)
    expect(r.coords[0]).toEqual([[0, 0], [10.005, 0.001], [10, 8], [0, 8], [0, 0]])
    expect(r).toMatchObject({ moved: 2, removed: 1 })
  })

  it('起點（也是閉合點）在半徑內：閉合點跟著移動，環仍閉合', () => {
    const ring = [[[0.003, 0], [10, 0], [10, 8], [0, 8], [0, 0.002], [0.003, 0]]]
    const r = mergeVertices(ring, [0, 0], 0.01)
    expect(r.coords[0]).toEqual([[0, 0], [10, 0], [10, 8], [0, 8], [0, 0]])
    expect(r.removed).toBe(1)
  })

  it('半徑外的不動；沒有頂點在半徑內時 moved＝0、形狀不變', () => {
    const r = mergeVertices(DOUBLE, [5, 4], 0.05)
    expect(r.coords).toEqual(DOUBLE)
    expect(r).toMatchObject({ moved: 0, removed: 0 })
  })

  it('聚完剩不到三個角：tooFew（呼叫端拒絕）', () => {
    const thin = [[[0, 0], [0.01, 0], [0.01, 0.01], [0, 0]]]
    expect(mergeVertices(thin, [0, 0], 0.05).tooFew).toBe(true)
  })

  it('線也適用（之後的道路、水路）；不改動傳入的坐標', () => {
    const line = [[0, 0], [5, 0], [5.01, 0], [10, 0]]
    const before = JSON.stringify(line)
    expect(mergeVertices(line, [5, 0], 0.05).coords).toEqual([[0, 0], [5, 0], [10, 0]])
    expect(JSON.stringify(line)).toBe(before)
  })
})

describe('pickMergeBase（聚合的基準點）', () => {
  // 這棟在右下角連點兩次；鄰棟的角在 (10.0102, 0.0003)（資料庫原本的坐標）
  const mine = [[10, 0], [10.005, 0.0001], [10, 8]]
  const neighbor = [[10.0102, 0.0003], [20, 0]]

  it('鄰棟的頂點優先，即使點擊離這棟自己的點比較近（A09 的實例：鄰棟是沒在改的參考）', () => {
    expect(pickMergeBase([10.001, 0], mine, [neighbor], 0.2)).toEqual([10.0102, 0.0003])
  })

  it('鄰棟之間：已經是共點（出現在越多筆）的優先，一樣多時取離點擊最近的', () => {
    // (10.03, 0) 出現在 3 筆、(10.0102, 0.0003) 出現在 2 筆：點擊雖然靠近後者，仍取前者
    const n2 = [[10.03, 0], [10.0102, 0.0003]]
    const n3 = [[10.03, 0]]
    const n4 = [[10.03, 0], [30, 0]]
    expect(pickMergeBase([10.0102, 0], mine, [neighbor, n2, n3, n4], 0.2)).toEqual([10.03, 0])
    expect(pickMergeBase([10.029, 0], mine, [neighbor, [[10.03, 0]]], 0.2)).toEqual([10.03, 0])
    expect(pickMergeBase([10.012, 0], mine, [[[10.03, 0]], neighbor], 0.2)).toEqual([10.0102, 0.0003])
  })

  it('附近沒有鄰棟頂點：用這棟自己離點擊最近的點（反過來給也一樣）', () => {
    expect(pickMergeBase([10.001, 0], mine, [], 0.2)).toEqual([10, 0])
    expect(pickMergeBase([10.004, 0], [...mine].reverse(), [], 0.2)).toEqual([10.005, 0.0001])
  })

  it('點擊位置附近沒有頂點：null', () => {
    expect(pickMergeBase([5, 4], mine, [neighbor], 0.2)).toBeNull()
  })
})

describe('closestSegment／extendSegment（延長邊）', () => {
  it('找離點擊最近的邊', () => {
    const s = closestSegment(DOUBLE, [5, 7.9])
    expect(s?.a).toEqual([10, 8])
    expect(s?.b).toEqual([0, 8])
  })

  it('往兩端各延長，方向不變', () => {
    expect(extendSegment([0, 0], [10, 0], 100)).toEqual([[-100, 0], [110, 0]])
    expect(extendSegment([0, 0], [0, 0], 100)).toBeNull()
  })
})

describe('dropRepeatedVertices（沿邊描繪的起點重複）', () => {
  it('連續重複的點去掉（2026-10-11 實測：描繪起點出現兩次）；環仍閉合', () => {
    const ring = [[[0, 0], [0, 0], [10, 0], [10, 8], [0, 8], [0, 0]]]
    expect(dropRepeatedVertices(ring)).toEqual({ coords: [[[0, 0], [10, 0], [10, 8], [0, 8], [0, 0]]], removed: 1 })
  })

  it('閉合點前一點與起點相同（重複在環的接縫）也去掉；沒有重複就不動', () => {
    expect(dropRepeatedVertices([[[0, 0], [10, 0], [10, 8], [0, 0], [0, 0]]]).coords).toEqual([[[0, 0], [10, 0], [10, 8], [0, 0]]])
    expect(dropRepeatedVertices(DOUBLE)).toEqual({ coords: DOUBLE, removed: 0 })
  })
})

describe('垂足（perpendicularFoot／pickPerpendicular）', () => {
  // 斜的牆 a–b；從外面一點 p 畫過來
  const a = [0, 0]
  const b = [10, 10]
  const p = [0, 10]

  it('垂足在線上、與 p 的連線垂直於牆', () => {
    const r = perpendicularFoot(p, a, b)!
    expect(r.foot[0]).toBeCloseTo(5, 12)
    expect(r.foot[1]).toBeCloseTo(5, 12)
    expect(r.t).toBeCloseTo(0.5, 12)
    expect((r.foot[0] - p[0]) * (b[0] - a[0]) + (r.foot[1] - p[1]) * (b[1] - a[1])).toBeCloseTo(0, 9)
  })

  it('游標在垂足附近（tol 內）才吸；離太遠不吸', () => {
    expect(pickPerpendicular(p, [5.3, 5.1], [[a, b]], 0.5)).toEqual([5, 5])
    expect(pickPerpendicular(p, [7, 7], [[a, b]], 0.5)).toBeNull()
  })

  it('垂足落在線段外（延長線上）不吸；起點本身在邊上（垂足＝起點）不吸', () => {
    expect(pickPerpendicular([20, 0], [10, 10], [[a, b]], 1)).toEqual([10, 10]) // 垂足正好在端點（t=1）仍在線段上：吸
    expect(pickPerpendicular([30, 10], [20, 20], [[a, b]], 1)).toBeNull()
    expect(pickPerpendicular([3, 3], [3.1, 3.1], [[a, b]], 0.5)).toBeNull()
  })

  it('好幾條邊：取離游標最近的垂足（反過來給也一樣）', () => {
    const wall2: [number[], number[]] = [[0, 6], [10, 6]] // 水平牆，垂足 (0,6)
    const near = [4.8, 5.2]
    expect(pickPerpendicular(p, near, [[a, b], [[-5, 5.5], [10, 5.5]]], 1)).toEqual([5, 5])
    expect(pickPerpendicular(p, near, [[[-5, 5.5], [10, 5.5]], [a, b]], 1)).toEqual([5, 5])
    expect(pickPerpendicular(p, [0.2, 6.1], [[a, b], wall2], 1)).toEqual([0, 6])
  })
})
