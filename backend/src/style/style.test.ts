// 地圖的起始位置（0129）：資料庫的 numeric 回來是字串，要轉成數字；缺一個或不是數字就當作沒有（前端改用內建的預設）
import { describe, expect, it } from 'vitest'
import { toHome } from './style.js'

describe('toHome', () => {
  it('資料庫回的字串轉成數字', () => {
    expect(toHome({ lon: '120.97', lat: '23.7', zoom: '8' })).toEqual({ lon: 120.97, lat: 23.7, zoom: 8 })
  })
  it('0 是合法的值（本初子午線、赤道），不能當成沒有', () => {
    expect(toHome({ lon: '0', lat: '0', zoom: '2' })).toEqual({ lon: 0, lat: 0, zoom: 2 })
  })
  it('缺欄位、不是數字、整個沒有：回 null', () => {
    expect(toHome({ lon: '120', lat: null, zoom: '8' })).toBeNull()
    expect(toHome({ lon: '120', lat: '23', zoom: 'x' })).toBeNull()
    expect(toHome({ lon: '', lat: '23', zoom: '8' })).toBeNull()
    expect(toHome(null)).toBeNull()
  })
})
