import { describe, expect, it } from 'vitest'
import { isFileSrid, isLocalSrid, isPlaneSrid, okLat, okLon, planeSridFor } from './crs.js'

// 規則本身的測試在套件 @jamesky98/taiwan-crs；這裡檢查本站允許的清單（同資料庫的 CHECK）與接法
describe('本站允許的坐標系統', () => {
  const UTM = [32601, 32660, 32701, 32760]
  const BAD = [3825, 32600, 32661, 32700, 32761, 32651.5, NaN, '3826', null, undefined]
  it('操作用的：同 core.local_crs_ok', () => {
    expect([3826, 3828, ...UTM].every(isLocalSrid)).toBe(true)
    expect([4326, 3857, ...BAD].some(isLocalSrid)).toBe(false)
  })
  it('平面坐標：同 core.plane_crs_ok', () => {
    expect([3826, 3857, ...UTM].every(isPlaneSrid)).toBe(true)
    expect([4326, 3828, ...BAD].some(isPlaneSrid)).toBe(false)
  })
  it('檔案：操作用的加上經緯度', () => {
    expect([4326, 3826, 3828, ...UTM].every(isFileSrid)).toBe(true)
    expect([3857, ...BAD].some(isFileSrid)).toBe(false)
  })
})

describe('接到套件的規則', () => {
  it('範圍選平面坐標系統（和前端 localCoord.test.ts 同一組例子）', () => {
    expect(planeSridFor([120, 22, 122, 25])).toBe(3826)
    expect(planeSridFor([139, 35, 140, 36])).toBe(32654)
    expect(planeSridFor([36, -2, 37, -1])).toBe(32737)
    expect(planeSridFor([-7, 50, 5.9, 52])).toBe(32630)
    expect(planeSridFor([-12.1, 50, 6, 52])).toBe(3857)
    expect(planeSridFor([-6.2, 50, 6.1, 52])).toBe(3857)
  })
  it('經度、緯度沒有接反', () => {
    expect([okLon(120), okLat(120), okLon(-180), okLat(-90), okLat(90.1), okLon(NaN)]).toEqual([true, false, true, true, false, false])
  })
})
