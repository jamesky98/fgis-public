import { describe, expect, it } from 'vitest'
import { areaMergeText, pairBlocked, unionPreview, type AreaMergeInfo } from './areaMerge'
import type { Part } from './parts'

const sq = (x0: number, y0: number, x1: number, y1: number): Part => [[[x0, y0], [x1, y0], [x1, y1], [x0, y1], [x0, y0]]]

describe('unionPreview（合併面的預覽，0068）', () => {
  it('共邊的兩個面合成一塊；面積是兩個加起來', () => {
    const r = unionPreview([sq(0, 0, 10, 10)], [sq(10, 0, 20, 10)])
    expect([r.joined, r.parts.length]).toEqual([true, 1])
    const xs = r.parts[0][0].map((c) => c[0])
    expect([Math.min(...xs), Math.max(...xs)]).toEqual([0, 20])
  })
  it('只碰到一角、分開的：塊數沒變少（看起來沒接上）；先選的放前面或後面都一樣', () => {
    expect(unionPreview([sq(0, 0, 10, 10)], [sq(10, 10, 20, 20)]).joined).toBe(false)
    expect(unionPreview([sq(0, 0, 10, 10)], [sq(11, 0, 20, 10)]).joined).toBe(false)
    expect(unionPreview([sq(11, 0, 20, 10)], [sq(0, 0, 10, 10)]).joined).toBe(false)
  })
  it('已經是多塊的：其中一塊接上另一筆就算接上（3 塊→2 塊）', () => {
    const r = unionPreview([sq(0, 0, 10, 10), sq(30, 0, 40, 10)], [sq(10, 0, 20, 10)])
    expect([r.joined, r.parts.length]).toEqual([true, 2])
  })
})

describe('areaMergeText', () => {
  // 建物 0080 起走通用編輯（面），說明裡的圖層名稱是「建物」
  const base: AreaMergeInfo = { mode: 'merge', kind: 'generic_area', what: '建物', joined: true, count: 1, other: { id: 9, name: '冒煙乙' }, occupants: [], children: 0 }
  it('合併面：說明會併進這一筆、不能解除；建物列出坐落於它、會搬過來的地標', () => {
    const t = areaMergeText({ ...base, occupants: [{ id: 3, name: '冒煙店' }, { id: 4, name: null }] })
    expect(t).toContain('合併後是一個面')
    expect(t).toContain('建物「冒煙乙」會併進這一筆、改為已合併')
    expect(t).toContain('不能解除')
    expect(t).toContain('坐落於它的 2 筆地標改坐落於這一筆：「冒煙店」、#4')
    expect(t).toContain('按「確定合併面」')
  })
  it('合併面看起來沒接上：提示 0.01 m 內會自動接上、沒有相接的要用併成多塊；結果說成「如果接得上」；沒有名稱的用編號；仍可送出', () => {
    const i = { ...base, kind: 'generic_area' as const, what: '水系', joined: false, other: { id: 9, name: null } }
    const t = areaMergeText(i)
    expect(t).toContain('看起來沒有相接')
    expect(t).toContain('併成多塊')
    expect(t).toContain('如果接得上，水系#9會併進這一筆')
    expect(t).not.toContain('坐落於它的')
    expect(pairBlocked(i)).toBe(false)
  })
  it('併成多塊：建物（0080 起通用編輯）的面搬過來成為另一個面、不接起來；水系的線說明屬於另一筆水系、搬成另一條線', () => {
    const t = areaMergeText({ ...base, mode: 'collect', joined: false, count: 3, occupants: [{ id: 3, name: '冒煙店' }] })
    expect(t).toContain('搬過來，成為這一筆的另一個面')
    expect(t).toContain('不接起來')
    expect(t).not.toContain('如果接得上')
    expect(t).toContain('坐落於它的 1 筆地標改坐落於這一筆')
    expect(t).toContain('按「確定併成多塊」')
    const line = areaMergeText({ ...base, mode: 'collect', kind: 'generic_line', what: '水系', joined: false, count: 2 })
    expect(line).toContain('搬過來，成為這一筆的另一條線')
    expect(line).toContain('它屬於另一筆水系「冒煙乙」')
  })
  it('併成多塊卻相接：只講原因（不說會併進來），確定不能按；相接的面用合併面、端點接上的線用接合', () => {
    const area = { ...base, mode: 'collect' as const, joined: true, occupants: [{ id: 3, name: '冒煙店' }] }
    expect(areaMergeText(area)).toBe('兩個面相接（相距 0.01 m 以內也算），不能併成多塊：相接的要用「合併面」；或點別的重選')
    const line = { ...base, mode: 'collect' as const, kind: 'generic_line' as const, joined: true }
    expect(areaMergeText(line)).toBe('兩條線的端點接在一起，不能併成多塊：頭尾相接的要用「接合」；或點別的重選')
    expect([pairBlocked(area), pairBlocked(line), pairBlocked(base), pairBlocked({ ...base, children: 1 })]).toEqual([true, true, false, true])
  })
  it('另一筆底下有 Group 子圖徵：先講會被擋', () => {
    expect(areaMergeText({ ...base, children: 2 })).toBe('「冒煙乙」底下還有 2 筆 Group 的子圖徵，不能合併掉：先把子圖徵歸到別的父圖徵')
  })
})
