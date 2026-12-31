import { describe, expect, it } from 'vitest'
import { tempToSystem } from './tempShape'

const sq = { type: 'Polygon', coordinates: [[[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]] }
const big = { type: 'Polygon', coordinates: [[[0, 0], [20, 0], [20, 20], [0, 20], [0, 0]]] }
const line = { type: 'MultiLineString', coordinates: [[[0, 0], [10, 0]]] }

describe('tempToSystem', () => {
  it('取代形狀：面換成臨時的面（不是原形狀）', () => {
    const r = tempToSystem('replace', sq, big, 1)
    expect(r).toEqual({ parts: { parts: [big.coordinates] } })
  })
  it('取代形狀：線換成臨時的線', () => {
    const tmp = { type: 'LineString', coordinates: [[5, 5], [6, 6], [7, 9]] }
    expect(tempToSystem('replace', line, tmp, 1)).toEqual({ lines: { paths: [tmp.coordinates] } })
  })
  it('取代形狀：種類不同擋下', () => {
    expect('error' in tempToSystem('replace', sq, line, 1)).toBe(true)
    expect('error' in tempToSystem('replace', line, sq, 1)).toBe(true)
  })
  it('改一段邊：臨時的線往外畫，面變大，其他邊不動', () => {
    const tmp = { type: 'LineString', coordinates: [[10, 2], [15, 5], [10, 8]] }
    const r = tempToSystem('reshape', sq, tmp, 0.5)
    if (!('parts' in r) || 'error' in r.parts) throw new Error(JSON.stringify(r))
    const ring = r.parts.parts[0][0]
    expect(ring).toContainEqual([15, 5])
    expect(ring).toContainEqual([0, 10])
    expect(ring).toContainEqual([10, 0])
    expect(ring).toContainEqual([10, 10])
  })
  it('改一段邊：起點離邊太遠擋下', () => {
    const tmp = { type: 'LineString', coordinates: [[13, 2], [15, 5], [10, 8]] }
    const r = tempToSystem('reshape', sq, tmp, 0.5)
    expect('parts' in r && 'error' in r.parts).toBe(true)
  })
  it('改一段邊：臨時形狀要是一條線', () => {
    expect('error' in tempToSystem('reshape', sq, big, 1)).toBe(true)
    expect('error' in tempToSystem('reshape', sq, { type: 'MultiLineString', coordinates: [[[0, 0], [1, 1]], [[2, 2], [3, 3]]] }, 1)).toBe(true)
  })
  it('改一段邊：線的系統圖徵也可以', () => {
    const sys = { type: 'MultiLineString', coordinates: [[[0, 0], [10, 0], [20, 0]]] }
    const tmp = { type: 'LineString', coordinates: [[5, 0], [10, 4], [15, 0]] }
    const r = tempToSystem('reshape', sys, tmp, 0.5)
    if (!('lines' in r) || 'error' in r.lines) throw new Error(JSON.stringify(r))
    expect(r.lines.paths[0]).toContainEqual([10, 4])
    expect(r.lines.paths[0]).not.toContainEqual([10, 0])
  })
})
