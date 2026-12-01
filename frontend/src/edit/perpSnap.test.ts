import { describe, expect, it } from 'vitest'
import Feature from 'ol/Feature'
import LineString from 'ol/geom/LineString'
import Polygon from 'ol/geom/Polygon'
import VectorSource from 'ol/source/Vector'
import type MapBrowserEvent from 'ol/MapBrowserEvent'
import { lastFixedVertex, PerpendicularSnap } from './perpSnap'

describe('lastFixedVertex（畫圖中最後點下的頂點）', () => {
  it('面：[...已點, 游標, 起點] → 游標前一個；線：[...已點, 游標] → 游標前一個', () => {
    expect(lastFixedVertex(new Polygon([[[0, 0], [10, 0], [12, 5], [0, 0]]]))).toEqual([10, 0])
    expect(lastFixedVertex(new Polygon([[[0, 0], [3, 3], [0, 0]]]))).toEqual([0, 0]) // 只點了起點
    expect(lastFixedVertex(new LineString([[0, 0], [10, 0], [12, 5]]))).toEqual([10, 0])
    expect(lastFixedVertex(undefined)).toBeNull()
  })
})

describe('PerpendicularSnap（吸到垂足）', () => {
  // 斜牆 (0,0)–(10,10)；上一點 (0,10)，垂足 (5,5)
  const wall = new VectorSource({ features: [new Feature(new LineString([[0, 0], [10, 10]]))] })
  const fakeEvent = (coordinate: number[]) => ({
    type: 'pointermove', coordinate, pixel: [0, 0],
    map: { getView: () => ({ getResolution: () => 0.1 }), getPixelFromCoordinate: (c: number[]) => [c[0] * 10, c[1] * 10] },
  }) as unknown as MapBrowserEvent
  const make = (enabled = true, from: number[] | null = [0, 10]) => {
    const snapped: (number[] | null)[] = []
    const s = new PerpendicularSnap({ sources: () => [wall], from: () => from, pixelTolerance: () => 10, enabled: () => enabled, onSnap: (f) => snapped.push(f) })
    return { s, snapped }
  }

  it('游標在垂足 1 個單位（10 px × 0.1）內：事件坐標改成垂足，並回報給 ⊥ 記號', () => {
    const { s, snapped } = make()
    const e = fakeEvent([5.4, 5.2])
    expect(s.handleEvent(e)).toBe(true)
    expect(e.coordinate[0]).toBeCloseTo(5, 12)
    expect(e.coordinate[1]).toBeCloseTo(5, 12)
    expect(snapped.at(-1)).not.toBeNull()
  })

  it('離垂足太遠、關掉、沒在畫線（沒有上一點）：坐標不動', () => {
    for (const [enabled, from, at] of [[true, [0, 10], [8, 8]], [false, [0, 10], [5.4, 5.2]], [true, null, [5.4, 5.2]]] as const) {
      const e = fakeEvent([...at])
      make(enabled, from as number[] | null).s.handleEvent(e)
      expect(e.coordinate).toEqual([...at])
    }
  })
})
