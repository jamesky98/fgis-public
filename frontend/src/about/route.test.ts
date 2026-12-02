import { describe, expect, it } from 'vitest'
import { backHref, parseHash } from './route'

describe('關於頁的錨點', () => {
  it('沒有錨點是首頁', () => {
    expect(parseHash('')).toEqual({ tab: null, anchor: null })
    expect(parseHash('#')).toEqual({ tab: null, anchor: null })
  })
  it('項目本身', () => {
    expect(parseHash('#intro')).toEqual({ tab: 'intro', anchor: null })
    expect(parseHash('#help')).toEqual({ tab: 'help', anchor: null })
    expect(parseHash('#sources')).toEqual({ tab: 'sources', anchor: null })
    expect(parseHash('#license')).toEqual({ tab: 'license', anchor: null })
  })
  it('既有連結的 #privacy、#terms 落在隱私權政策及服務條款，再捲到該節', () => {
    expect(parseHash('#privacy')).toEqual({ tab: 'legal', anchor: 'privacy' })
    expect(parseHash('#terms')).toEqual({ tab: 'legal', anchor: 'terms' })
  })
  it('操作說明的章節', () => {
    expect(parseHash('#help-edit')).toEqual({ tab: 'help', anchor: 'help-edit' })
    expect(parseHash('#help-faq')).toEqual({ tab: 'help', anchor: 'help-faq' })
  })
  it('不認得的錨點回首頁', () => {
    expect(parseHash('#nope')).toEqual({ tab: null, anchor: null })
    expect(parseHash('#%E0')).toEqual({ tab: null, anchor: null })
  })
})

describe('回到地圖', () => {
  const o = 'https://map.example.com'
  it('從編輯頁、後台來的回原頁', () => {
    expect(backHref(`${o}/edit/?x=1`, o)).toBe('/edit/')
    expect(backHref(`${o}/admin/#users`, o)).toBe('/admin/')
  })
  it('其他一律回瀏覽頁', () => {
    expect(backHref('', o)).toBe('/')
    expect(backHref(`${o}/`, o)).toBe('/')
    expect(backHref('https://evil.example.org/edit/', o)).toBe('/')
    expect(backHref('not a url', o)).toBe('/')
  })
})
