import { describe, expect, it } from 'vitest'
import { fileSrsOptions, geojsonPlanes } from './crsOptions'

describe('讀入、輸出的坐標系統選單', () => {
  it('固定三種加附近的 UTM；帳號選的那一帶不在附近也要有（否則預設值選不到）', () => {
    expect(fileSrsOptions({ local: 3826, utm: [32650, 32651] }).map((o) => o.value)).toEqual([3826, 4326, 3828, 32650, 32651])
    expect(fileSrsOptions({ local: 32652, utm: [32650, 32651] }).map((o) => o.value)).toContain(32652)
    expect(fileSrsOptions({ local: 32651, utm: [32650, 32651] }).at(-1)!.label).toBe('UTM 51N（EPSG:32651）')
  })
  it('GeoJSON 的平面坐標：當地的在前，TWD67 換成 TWD97', () => {
    expect([3826, 3828, 32651].map((local) => geojsonPlanes({ local, utm: [] }))).toEqual([[3826], [3826], [32651, 3826]])
  })
})
