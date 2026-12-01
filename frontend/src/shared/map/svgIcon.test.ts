import { describe, expect, it } from 'vitest'
import { composeIconSvg, iconDataUrl, parseIconSvg } from './svgIcon'

const ICON = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M2 2h20v20H2z" fill="currentColor"/></svg>'

describe('上傳圖示的組合（0048）', () => {
  it('讀 viewBox 與內容；格式不對回 null', () => {
    expect(parseIconSvg(ICON)).toEqual({ viewBox: [0, 0, 24, 24], inner: '<path d="M2 2h20v20H2z" fill="currentColor"/>' })
    expect(parseIconSvg('<svg><path/></svg>')).toBeNull()
    expect(parseIconSvg('<svg viewBox="0 0 0 24"><path/></svg>')).toBeNull()
    expect(parseIconSvg('<div/>')).toBeNull()
  })
  it('下層用外框色、向外擴張；上層用圖示色；擴張寬度換算成 viewBox 單位，四周留邊（畫大畫小外框在畫面上一樣寬）', () => {
    const a = composeIconSvg(ICON, { color: '#ffffff', outline: '#cc2200', px: 24, outlinePx: 1.5 })!
    expect(a).toContain('width="24" height="24"')
    expect(a).toContain('<g filter="url(#o)" color="#cc2200"')
    expect(a.indexOf('color="#cc2200"')).toBeLessThan(a.indexOf('color="#ffffff"'))
    // r = 24 × 1.5 ÷ (24 − 3) ≈ 1.714：viewBox 四周各留 r
    expect(a).toContain('radius="1.714"')
    expect(a).toContain('viewBox="-1.714 -1.714 27.428 27.428"')
    const b = composeIconSvg(ICON, { color: '#ffffff', outline: '#cc2200', px: 12, outlinePx: 1.5 })!
    expect(b).toContain('radius="4"')
  })
  it('顏色不是 #rrggbb 就不組（樣式寫壞了不要把字串塞進 SVG）', () => {
    expect(composeIconSvg(ICON, { color: 'red;}<script>', outline: '#000000', px: 20 })).toBeNull()
    expect(composeIconSvg(ICON, { color: '#ffffff', outline: 'x', px: 20 })).toBeNull()
  })
  it('data URL 有編碼（# 不會被當成網址的片段）', () => {
    expect(iconDataUrl('<svg fill="#fff"/>')).toBe('data:image/svg+xml;charset=utf-8,%3Csvg%20fill%3D%22%23fff%22%2F%3E')
  })
})
