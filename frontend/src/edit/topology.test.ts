import { describe, expect, it } from 'vitest'
import { coordsChanged, insertOnEdges, linkKinds, metersToMap, newVertices, snapToAnchors, vertices } from './topology'

const TOL = 0.011 // 約 1 cm（3857）
const MOVED = 0.0011 // 約 1 mm

// 兩棟並排的建物：A 的右邊 = B 的左邊；B 的兩個角與 A 差 3 mm（匯入資料常見的微小落差）
const A = [[[0, 0], [10, 0], [10, 8], [0, 8], [0, 0]]]
const B = [[[10.003, 0], [20, 0], [20, 8], [10, 8.003], [10.003, 0]]]

describe('snapToAnchors', () => {
  it('相鄰建物上與這棟頂點相距 1 cm 內的點，對齊成完全相同的坐標；其他點不動', () => {
    const r = snapToAnchors(B, vertices(A), TOL)
    expect(r.count).toBe(3) // 共用的兩個角（第一點與閉合點各算一次）＋ 另一角
    expect(r.coords[0][0]).toEqual([10, 0])
    expect(r.coords[0][3]).toEqual([10, 8])
    expect(r.coords[0][1]).toEqual([20, 0])
    expect(r.coords[0][4]).toEqual([10, 0])
  })

  it('超過容許距離的不對齊（兩棟之間有真的巷子）', () => {
    const far = [[[10 + TOL * 2, 0], [20, 0], [20, 8], [10.5, 8], [10 + TOL * 2, 0]]]
    expect(snapToAnchors(far, vertices(A), TOL).count).toBe(0)
  })

  it('MultiPolygon 也適用；不改動傳入的坐標', () => {
    const multi = [B, [[[30, 0], [31, 0], [31, 1], [30, 0]]]]
    const before = JSON.stringify(multi)
    const r = snapToAnchors(multi, vertices(A), TOL)
    expect(r.count).toBe(3)
    expect(JSON.stringify(multi)).toBe(before)
  })
})

describe('跨圖層（線與面）', () => {
  it('線的頂點與面的邊界一樣能對齊（之後的道路、水路）', () => {
    const road = [[10.004, -5], [10.002, 0], [10.001, 8], [10, 20]]
    const r = snapToAnchors(road, vertices(A), TOL)
    expect(r.count).toBe(2)
    expect(r.coords[1]).toEqual([10, 0])
    expect(r.coords[2]).toEqual([10, 8])
  })

  it('0083 起所有編輯圖層都是通用編輯的種類：同一個圖層一律連動，圖層之間看後台設定；點不參與', () => {
    // 區塊之間（同一個圖層 landmark_area）照舊連動；地標點不參與
    expect(linkKinds('x:landmark_area:area', ['x:building:area', 'x:landmark_area:area', 'x:landmark_point:point'])).toEqual(['x:landmark_area:area'])
    expect(linkKinds('x:landmark_point:point', ['x:building:area', 'x:landmark_area:area'])).toEqual([])
    // 建物↔地標範圍要後台勾起來（0083 起預設打開）
    expect(linkKinds('x:building:area', ['x:building:area', 'x:landmark_area:area'], [['building', 'landmark_area']])).toEqual(['x:building:area', 'x:landmark_area:area'])
    expect(linkKinds('x:landmark_area:area', ['x:building:area', 'x:landmark_area:area'], [['building', 'landmark_area']])).toEqual(['x:building:area', 'x:landmark_area:area'])
    expect(linkKinds('x:building:area', ['x:building:area', 'x:landmark_area:area'])).toEqual(['x:building:area'])
  })

  it('實際連動的圖層＝後台設定（或同一個圖層）∩ 吸附開著的圖層（使用者 2026-10-18：吸附開著、勾了連動才連動）', () => {
    // 水系的線、面在同一個編輯圖層 water：彼此連動；建物要後台勾了建物↔水系才連
    expect(linkKinds('x:water:line', ['x:water:line', 'x:water:area', 'x:building:area'])).toEqual(['x:water:line', 'x:water:area'])
    expect(linkKinds('x:water:line', ['x:water:line', 'x:water:area', 'x:building:area'], [['building', 'water']])).toEqual(['x:water:line', 'x:water:area', 'x:building:area'])
    expect(linkKinds('x:building:area', ['x:water:area', 'x:landmark_area:area'], [['building', 'water']])).toEqual(['x:water:area'])
    expect(linkKinds('x:landmark_area:area', ['x:landmark_point:point'])).toEqual([])
  })
})

describe('coordsChanged', () => {
  it('頂點移動超過約 1 mm、或頂點數改變才算改了', () => {
    expect(coordsChanged(A, A, MOVED)).toBe(false)
    expect(coordsChanged(A, [[[0, 0], [10, 0.0005], [10, 8], [0, 8], [0, 0]]], MOVED)).toBe(false)
    expect(coordsChanged(A, [[[0, 0], [10, 0.5], [10, 8], [0, 8], [0, 0]]], MOVED)).toBe(true)
    expect(coordsChanged(A, [[[0, 0], [5, 0], [10, 0], [10, 8], [0, 8], [0, 0]]], MOVED)).toBe(true)
    // 容許誤差由參數決定：放寬到 1 m，移 0.5 m 就不算
    expect(coordsChanged(A, [[[0, 0], [10, 0.5], [10, 8], [0, 8], [0, 0]]], 1)).toBe(false)
  })
})

describe('metersToMap', () => {
  it('3857 的長度是實際的 1/cos(緯度) 倍：赤道 1 倍、臺中（北緯 24.14°）約 1.096 倍', () => {
    expect(metersToMap(1, 0)).toBeCloseTo(1, 9)
    const yTaichung = 2772000 // EPSG:3857，約北緯 24.14°
    expect(metersToMap(30, yTaichung)).toBeCloseTo(30 * 1.0959, 2)
    expect(metersToMap(0.01, yTaichung)).toBeCloseTo(0.010959, 5)
  })
})

describe('insertOnEdges（吸附到邊上時，被吸附的邊加頂點）', () => {
  it('點在相鄰建物的邊上（不是端點）：在那一段中間加頂點，其他段不動', () => {
    const r = insertOnEdges(A, [[10, 3]])
    expect(r.count).toBe(1)
    expect(r.coords[0]).toEqual([[0, 0], [10, 0], [10, 3], [10, 8], [0, 8], [0, 0]])
  })

  it('同一段有兩點：依沿線順序插入（反過來給也一樣）', () => {
    const want = [[0, 0], [10, 0], [10, 2], [10, 6], [10, 8], [0, 8], [0, 0]]
    expect(insertOnEdges(A, [[10, 2], [10, 6]]).coords[0]).toEqual(want)
    expect(insertOnEdges(A, [[10, 6], [10, 2]]).coords[0]).toEqual(want)
  })

  it('吸在端點上、離邊有距離（沒吸到）、落在延長線上都不加；閉合段（最後一段）也算', () => {
    expect(insertOnEdges(A, [[10, 0], [10.01, 3], [10, 9]]).count).toBe(0)
    const r = insertOnEdges(A, [[0, 4]])
    expect(r.count).toBe(1)
    expect(r.coords[0]).toEqual([[0, 0], [10, 0], [10, 8], [0, 8], [0, 4], [0, 0]])
  })

  it('吸附算出的點有浮點誤差（斜邊、實際坐標量級）也加得進去；不改動傳入的坐標', () => {
    const x0 = 13433000.123456, y0 = 2772000.654321
    const ring = [[[x0, y0], [x0 + 7.3, y0 + 3.1], [x0 + 5, y0 + 9], [x0, y0]]]
    const t = 0.37
    const p = [x0 + t * 7.3, y0 + t * 3.1] // 斜邊上的點（浮點運算，與線段的距離約 1e-9）
    const before = JSON.stringify(ring)
    const r = insertOnEdges(ring, [p])
    expect(r.count).toBe(1)
    expect(r.coords[0][1]).toEqual(p)
    expect(JSON.stringify(ring)).toBe(before)
  })

  it('線（之後的道路、水路）也適用；MultiPolygon 每個面各自處理', () => {
    expect(insertOnEdges([[0, 0], [10, 0]], [[4, 0]]).coords).toEqual([[0, 0], [4, 0], [10, 0]])
    const multi = [A, [[[20, 0], [30, 0], [30, 5], [20, 0]]]]
    const r = insertOnEdges(multi, [[25, 0], [10, 4]])
    expect(r.count).toBe(2)
    expect(r.coords[1][0]).toEqual([[20, 0], [25, 0], [30, 0], [30, 5], [20, 0]])
  })
})

describe('newVertices', () => {
  it('新加的與移動過的頂點；沒動的不算；新增（沒有原形狀）時全部都算', () => {
    const moved = [[[0, 0], [10, 0], [10, 3], [10.5, 8], [0, 8], [0, 0]]]
    expect(newVertices(moved, A)).toEqual([[10, 3], [10.5, 8]])
    expect(newVertices(A, null)).toHaveLength(5)
  })
})
