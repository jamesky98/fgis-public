import { describe, expect, it } from 'vitest'
import { hitToleranceFor, MOUSE_HIT_PX, nearestFirst, pointDistance, TOUCH_HIT_PX } from './pickTouch'

describe('手機點地標（使用者 2026-11-25）', () => {
  it('手指的容許範圍比滑鼠、觸控筆大', () => {
    expect(hitToleranceFor('touch')).toBe(TOUCH_HIT_PX)
    expect(hitToleranceFor('mouse')).toBe(MOUSE_HIT_PX)
    expect(hitToleranceFor('pen')).toBe(MOUSE_HIT_PX)
    expect(hitToleranceFor(undefined)).toBe(MOUSE_HIT_PX)
    expect(TOUCH_HIT_PX).toBeGreaterThan(MOUSE_HIT_PX)
  })
  it('離點擊處近的先選；距離不知道的（線、面）排後面、彼此照原順序', () => {
    // 反過來排：最近的在最後
    const list = [{ k: 'a', dist: 9 }, { k: 'line1', dist: null }, { k: 'b', dist: 3 }, { k: 'line2' }, { k: 'c', dist: 1 }]
    expect(nearestFirst(list).map((x) => x.k)).toEqual(['c', 'b', 'a', 'line1', 'line2'])
  })
  it('點的像素距離；多點取最近的；換不出像素的略過', () => {
    const toPx = (c: [number, number]) => (c[0] < 0 ? null : [c[0], c[1]])
    expect(pointDistance([3, 4], 2, [0, 0], toPx)).toBe(5)
    expect(pointDistance([30, 40, 6, 8, -1, 0], 2, [0, 0], toPx)).toBe(10)
    expect(pointDistance([3, 4, 99], 3, [0, 0], toPx)).toBe(5)
    expect(pointDistance([-1, 0], 2, [0, 0], toPx)).toBeNull()
  })
})
