// 地圖的起始位置（0129）：/api/map-style 的 home 轉成前端用的形狀；不完整或超出範圍就當作沒有（MapView 改用 DEFAULT_HOME）
import { describe, expect, it } from 'vitest'
import { DEFAULT_HOME, parseHome } from './mapStyle'

describe('parseHome', () => {
  it('經緯度與縮放轉成 center、zoom', () => {
    expect(parseHome({ lon: 120.97, lat: 23.7, zoom: 8 })).toEqual({ center: [120.97, 23.7], zoom: 8 })
  })
  it('0 是合法的值（本初子午線、赤道）', () => {
    expect(parseHome({ lon: 0, lat: 0, zoom: 2 })).toEqual({ center: [0, 0], zoom: 2 })
  })
  it('缺欄位、不是數字、超出範圍：當作沒有', () => {
    expect(parseHome(null)).toBeUndefined()
    expect(parseHome({ lon: 120, lat: 23 })).toBeUndefined()
    expect(parseHome({ lon: '120', lat: 23, zoom: 8 })).toBeUndefined()
    expect(parseHome({ lon: 181, lat: 23, zoom: 8 })).toBeUndefined()
    expect(parseHome({ lon: 120, lat: 86, zoom: 8 })).toBeUndefined()
    expect(parseHome({ lon: 120, lat: 23, zoom: 30 })).toBeUndefined()
  })
  it('內建的預設是臺灣全島（同 0129 的預設值）', () => {
    expect(DEFAULT_HOME).toEqual({ center: [120.97, 23.7], zoom: 8 })
  })
})
