import { describe, expect, it } from 'vitest'
import { DRAG_PX, nearestMark } from './georefDrag'

describe('nearestMark（拖曳控制點：按下時找哪一個標記）', () => {
  const marks = [{ no: 1, pixel: [100, 100] }, { no: 2, pixel: [106, 100] }, { no: 3, pixel: [300, 300] }]
  it('取最近的那一個；順序反過來也一樣', () => {
    for (const m of [marks, [...marks].reverse()]) {
      expect(nearestMark(m, [104, 100])).toBe(2)
      expect(nearestMark(m, [101, 101])).toBe(1)
      expect(nearestMark(m, [305, 305])).toBe(3)
    }
  })
  it('一樣近時取點號小的（順序反過來也一樣）', () => {
    for (const m of [marks, [...marks].reverse()]) expect(nearestMark(m, [103, 100])).toBe(1)
  })
  it(`超過容許距離（${DRAG_PX} px）回 null；剛好在邊上算按到`, () => {
    expect(nearestMark(marks, [300 + DRAG_PX + 0.5, 300])).toBeNull()
    expect(nearestMark(marks, [300 + DRAG_PX, 300])).toBe(3)
    expect(nearestMark([], [0, 0])).toBeNull()
  })
})
