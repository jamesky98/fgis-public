import { describe, expect, it } from 'vitest'
import Polygon from 'ol/geom/Polygon'
import { grabsTarget } from './modifyGuard'

// 選取的 A 與相鄰的 B 共用 x=10 那條邊；B 的右半邊是 B 自己的。坐標放在實際量級（3857，臺中一帶）
const X = 13434700
const Y = 2770000
const A = new Polygon([[[X, Y], [X + 10, Y], [X + 10, Y + 8], [X, Y + 8], [X, Y]]])
const B = new Polygon([[[X + 10, Y], [X + 20, Y], [X + 20, Y + 8], [X + 10, Y + 8], [X + 10, Y]]])
const TOL = 0.5 // 抓取距離（地圖單位）

describe('grabsTarget（修改形狀只能從選取的那一筆開始拖）', () => {
  it('選取圖徵自己的點、邊：可以拖', () => {
    expect(grabsTarget([X, Y], A, [B], TOL)).toBe(true)
    expect(grabsTarget([X + 5, Y + 0.2], A, [B], TOL)).toBe(true)
  })

  it('共用的點、共用的邊（兩邊一樣近）：可以拖，兩邊一起動', () => {
    expect(grabsTarget([X + 10, Y], A, [B], TOL)).toBe(true)
    expect(grabsTarget([X + 10, Y + 4], A, [B], TOL)).toBe(true)
  })

  it('相鄰圖徵自己的點、邊：不能拖（bug：原本拖得動，存檔時被當成一起改的相鄰圖徵）', () => {
    expect(grabsTarget([X + 20, Y + 8], A, [B], TOL)).toBe(false)
    expect(grabsTarget([X + 15, Y], A, [B], TOL)).toBe(false)
  })

  it('相鄰圖徵自己的點就在選取圖徵的抓取距離內：仍然不能拖（抓到的是相鄰圖徵的點）', () => {
    // C 在 A 下方，C 的右上角離 A 的下邊 0.3（小於抓取距離 0.5），但不在 A 上
    const C = new Polygon([[[X, Y - 5], [X + 5, Y - 5], [X + 5, Y - 0.3], [X, Y - 0.3], [X, Y - 5]]])
    expect(grabsTarget([X + 5, Y - 0.3], A, [B, C], TOL)).toBe(false)
    expect(grabsTarget([X + 5, Y - 0.3], A, [B], TOL)).toBe(true) // 沒有 C 時只是靠近 A 的下邊
  })

  it('靠近共用邊、但比較靠近相鄰圖徵那一側的邊：交給相鄰圖徵（不拖）', () => {
    // B 的下邊上、離共用角 0.3：離 A（角）0.3、離 B（邊上）0
    expect(grabsTarget([X + 10.3, Y], A, [B], TOL)).toBe(false)
  })

  it('離選取圖徵太遠（超過抓取距離）：不拖；沒有相鄰圖徵時只看距離', () => {
    expect(grabsTarget([X + 5, Y - 2], A, [], TOL)).toBe(false)
    expect(grabsTarget([X + 5, Y - 0.3], A, [], TOL)).toBe(true)
  })
})
