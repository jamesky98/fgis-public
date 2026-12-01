import { describe, expect, it } from 'vitest'
import { spaceIsTyping } from './georefKeys'

describe('按住空白鍵比對：哪些焦點讓空白照常（使用者 2026-11-22 回報）', () => {
  it('打字的地方：文字、數字輸入框、沒寫 type 的輸入框、多行文字、可編輯的區塊', () => {
    expect(spaceIsTyping({ tagName: 'INPUT', type: 'text' })).toBe(true)
    expect(spaceIsTyping({ tagName: 'INPUT', type: 'number' })).toBe(true)
    expect(spaceIsTyping({ tagName: 'INPUT' })).toBe(true)
    expect(spaceIsTyping({ tagName: 'TEXTAREA' })).toBe(true)
    expect(spaceIsTyping({ tagName: 'DIV', isContentEditable: true })).toBe(true)
  })
  it('動過預覽的勾選框、透明度拉桿、演算方法的下拉選單之後：空白鍵仍是比對', () => {
    expect(spaceIsTyping({ tagName: 'INPUT', type: 'checkbox' })).toBe(false)
    expect(spaceIsTyping({ tagName: 'INPUT', type: 'range' })).toBe(false)
    expect(spaceIsTyping({ tagName: 'INPUT', type: 'CHECKBOX' })).toBe(false)
    expect(spaceIsTyping({ tagName: 'SELECT' })).toBe(false)
    expect(spaceIsTyping({ tagName: 'BUTTON' })).toBe(false)
    expect(spaceIsTyping({ tagName: 'BODY' })).toBe(false)
    expect(spaceIsTyping(null)).toBe(false)
  })
})
