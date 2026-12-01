import { describe, expect, it } from 'vitest'
import { nameEnArg, nameEnOf } from './nameEn.js'

describe('英文名稱的三種意思（0109）', () => {
  it('沒帶＝不動、null 或空白＝清掉、文字＝改成它（去掉前後空白）；太長或不是文字擋', () => {
    expect(nameEnOf(undefined)).toBeUndefined()
    expect(nameEnOf(null)).toBeNull()
    expect(nameEnOf('   ')).toBeNull()
    expect(nameEnOf(' Floors ')).toBe('Floors')
    expect(nameEnOf('x'.repeat(100))).toBe('x'.repeat(100))
    expect(nameEnOf('x'.repeat(101))).toHaveProperty('error')
    expect(nameEnOf(3)).toHaveProperty('error')
  })
  it('給資料庫：不動→NULL、清掉→空字串、文字照給', () => {
    expect(nameEnArg(undefined)).toBeNull()
    expect(nameEnArg(null)).toBe('')
    expect(nameEnArg('Floors')).toBe('Floors')
  })
})
