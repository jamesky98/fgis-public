import { describe, expect, it } from 'vitest'
import { formatViewHash, parseViewHash } from './viewState'

describe('parseViewHash／formatViewHash', () => {
  it('寫出去再讀回來是同一個畫面（經緯度 6 位小數、縮放 2 位小數）', () => {
    const v = { center: [120.6869123, 24.1373456] as [number, number], zoom: 17.456 }
    const h = formatViewHash(v)
    expect(h).toBe('#map=17.46/24.137346/120.686912')
    expect(parseViewHash(h)).toEqual({ center: [120.686912, 24.137346], zoom: 17.46 })
  })

  it('緯度在前、經度在後（與 OpenStreetMap 相同）；讀出來的 center 是 [經度, 緯度]', () => {
    expect(parseViewHash('#map=15/24.1/120.6')?.center).toEqual([120.6, 24.1])
  })

  it('沒有、格式不對、超出範圍：回 null（用預設畫面）', () => {
    for (const h of ['', '#', '#map=', '#map=15/24.1', '#map=15/24.1/120.6/9', '#map=abc/24/120', '#map=24/24.1/120.6',
      '#map=-1/24.1/120.6', '#map=15/95/120.6', '#map=15/24.1/190', '#zoom=15/24.1/120.6']) {
      expect(parseViewHash(h)).toBeNull()
    }
  })

  it('編輯頁的最大縮放 23 讀得到（瀏覽頁再由 MapView 夾回 20）', () => {
    expect(parseViewHash('#map=23/24.1/120.6')?.zoom).toBe(23)
  })

  it('hash 裡還有其他參數也讀得到 map=', () => {
    expect(parseViewHash('#x=1&map=16/24.1/120.6')).toEqual({ center: [120.6, 24.1], zoom: 16 })
  })
})
