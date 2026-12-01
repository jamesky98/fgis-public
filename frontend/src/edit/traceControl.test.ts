import { describe, expect, it } from 'vitest'
import Draw from 'ol/interaction/Draw'
import VectorSource from 'ol/source/Vector'
import { getTraceTargets } from 'ol/interaction/tracing'
import Feature from 'ol/Feature'
import Polygon from 'ol/geom/Polygon'
import { closestOnPath, currentTracePath, endTrace, isTracing, pulledAway } from './traceControl'

describe('沿邊描繪的補強（用到 OpenLayers 的內部成員）', () => {
  it('OpenLayers Draw 仍有 traceState_、deactivateTrace_（升級 OpenLayers 後這項變紅＝補強失效，要改寫）', () => {
    const d = new Draw({ type: 'Polygon', source: new VectorSource(), trace: true })
    const internals = d as unknown as { traceState_?: unknown; deactivateTrace_?: unknown }
    expect(internals.traceState_).toEqual({ active: false })
    expect(typeof internals.deactivateTrace_).toBe('function')
  })

  it('描繪中 → endTrace 結束、回 true；沒在描繪 → 回 false', () => {
    const d = new Draw({ type: 'Polygon', source: new VectorSource(), trace: true })
    const internals = d as unknown as { traceState_: { active: boolean } }
    internals.traceState_ = { active: true }
    expect(isTracing(d)).toBe(true)
    expect(endTrace(d)).toBe(true)
    expect(isTracing(d)).toBe(false)
    expect(endTrace(d)).toBe(false)
  })

  it('正在描的那一條：用 OpenLayers 內部的 targets[targetIndex].coordinates（結構變了就回 null，不放開）', () => {
    const d = new Draw({ type: 'Polygon', source: new VectorSource(), trace: true })
    const internals = d as unknown as { traceState_: unknown }
    const targets = getTraceTargets([0, 5], [new Feature(new Polygon([[[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]]))])
    expect(targets[0].coordinates).toHaveLength(5) // OpenLayers 的結構：每個描繪對象有 coordinates
    internals.traceState_ = { active: true, targets, targetIndex: -1 }
    expect(currentTracePath(d)).toBeNull() // 還沒選定
    internals.traceState_ = { active: true, targets, targetIndex: 0 }
    expect(currentTracePath(d)).toEqual(targets[0].coordinates)
    internals.traceState_ = { active: false }
    expect(currentTracePath(d)).toBeNull()
  })

  it('路徑上最近的點', () => {
    const path = [[0, 0], [10, 0], [10, 10]]
    expect(closestOnPath(path, [4, 3])).toEqual([4, 0])
    expect(closestOnPath(path, [13, 6])).toEqual([10, 6])
    expect(closestOnPath(path, [-5, -5])).toEqual([0, 0])
  })

  it('游標拉開超過 40 px 才放開；沿著邊移動（被投影回邊上的距離小）不放開', () => {
    expect(pulledAway([100, 100], [100, 100])).toBe(false)
    expect(pulledAway([130, 100], [100, 100])).toBe(false)
    expect(pulledAway([145, 100], [100, 100])).toBe(true)
  })
})
