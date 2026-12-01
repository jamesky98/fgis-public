import { describe, expect, it } from 'vitest'
import { nextRotation, rotationDeg } from './georefPaneControls'

describe('來源窗格的旋轉（使用者 2026-11-22：每按一次 90°）', () => {
  it('從 0 起每次順時針多 90°，轉四次回到 0', () => {
    let r = 0
    const seen: number[] = []
    for (let i = 0; i < 4; i++) { r = nextRotation(r); seen.push(rotationDeg(r)) }
    expect(seen).toEqual([90, 180, 270, 0])
    expect(r).toBe(0)
  })
  it('先對齊到最近的 90°（動畫中途再按、或有一點誤差都不會累積）；負的角度也對', () => {
    expect(rotationDeg(nextRotation(Math.PI / 2 + 0.01))).toBe(180)
    expect(rotationDeg(nextRotation(Math.PI / 2 - 0.3))).toBe(180)
    expect(rotationDeg(nextRotation(-Math.PI / 2))).toBe(0)
    expect(rotationDeg(-Math.PI / 2)).toBe(270)
    expect(rotationDeg(2 * Math.PI)).toBe(0)
  })
})
