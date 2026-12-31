import { describe, expect, it } from 'vitest'
import '@/shared/map/twd97'
import { planeSridOfFile } from './georefLayer'

describe('planeSridOfFile：影像帶的坐標用哪一個平面坐標系統（決策紀錄第 1 條 F2）', () => {
  const at = (x: number, y: number, size: number): [number, number, number, number, number, number] => [x, size, 0, y, 0, -size]
  it('經緯度的檔照位置：臺灣 3826、國外 UTM、跨太寬 3857；不認得的坐標系統回 null', () => {
    expect(planeSridOfFile(at(120.6, 24.2, 0.0001), 4326, 1000, 1000)).toBe(3826)
    expect(planeSridOfFile(at(36.8, -1.2, 0.0001), 4326, 1000, 1000)).toBe(32737)
    expect(planeSridOfFile(at(-100, 60, 0.1), 4326, 1000, 1000)).toBe(3857)
    expect(planeSridOfFile(at(0, 0, 1), 2000, 10, 10)).toBeNull()
  })
  it('TWD97、TWD67 的檔一律 3826，不看位置（東邊超出臺灣的範圍也是）', () => {
    expect(planeSridOfFile(at(500000, 2700000, 1), 3826, 100, 100)).toBe(3826)
    expect(planeSridOfFile(at(500000, 2700000, 1), 3828, 100, 100)).toBe(3826)
  })
})
