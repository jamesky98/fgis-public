import { describe, expect, it } from 'vitest'
import { alignedNote, checkAlign, foldFailure } from './georefApply'
import type { Gcp } from './georefTable'
import type { Pt } from './georef'

// 真值：每像素 0.5 m、沒有旋轉（同 georefTable.test.ts）
const truth = ([x, y]: Pt): Pt => [217000 + 0.5 * x, 2672000 + 0.5 * y]
const W = 4000
const H = 3000
const gcp = (no: number, col: number, row: number, patch: Partial<Gcp> = {}): Gcp => {
  const [x, y] = truth([col, -row])
  return { no, col, row, x, y, enabled: true, srcFrom: 'image', dstFrom: 'map', ...patch }
}
const FIVE = [gcp(1, 200, 150), gcp(2, 3800, 200), gcp(3, 3700, 2800), gcp(4, 300, 2900), gcp(5, 2100, 1400)]
const swapped = () => {
  const pts = [...FIVE, gcp(6, 1000, 700), gcp(7, 1300, 950)]
  return pts.map((g) => (g.no === 6 ? { ...g, x: pts[6].x, y: pts[6].y } : g.no === 7 ? { ...g, x: pts[5].x, y: pts[5].y } : g))
}
const fileT = { forward: truth, inverse: ([x, y]: Pt): Pt => [(x - 217000) / 0.5, (y - 2672000) / 0.5] }

describe('checkAlign（執行對位與載入時自動接回共用）', () => {
  it('五點 TPS：放得上去，轉換把來源點送到目標點', () => {
    const r = checkAlign('tps', FIVE, null, W, H)
    if ('step' in r) throw new Error(r.title)
    expect(r.methodUsed).toBe('tps')
    const [x, y] = r.transform.forward([2100, -1400])
    expect(x).toBeCloseTo(FIVE[4].x!, 6)
    expect(y).toBeCloseTo(FIVE[4].y!, 6)
  })

  it('點數不夠退回相似；一點也沒有又沒有坐標：算不出轉換（step＝fit）', () => {
    const two = checkAlign('tps', FIVE.slice(0, 2), null, W, H)
    expect('step' in two ? two.step : two.methodUsed).toBe('helmert')
    const none = checkAlign('tps', [], null, W, H)
    expect(none).toMatchObject({ step: 'fit', title: '算不出轉換' })
  })

  it('沒有控制點但影像帶坐標：用檔案坐標放上去', () => {
    const r = checkAlign('tps', [], fileT, W, H)
    expect('step' in r ? r.title : r.methodUsed).toBe('file')
  })

  it('兩點目標對調：翻摺（step＝fold），寫出附近的兩個點號；停用其中一點就放得上去', () => {
    const r = checkAlign('tps', swapped(), null, W, H)
    expect(r).toMatchObject({ step: 'fold', title: '影像在 #6、#7 之間折疊' })
    const off = swapped().map((g) => (g.no === 7 ? { ...g, enabled: false } : g))
    expect('step' in checkAlign('tps', off, null, W, H)).toBe(false)
  })

  it('翻摺檢查不看停用、沒有目標的點', () => {
    const r = checkAlign('tps', FIVE, null, W, H)
    if ('step' in r) throw new Error(r.title)
    expect(foldFailure(r.transform, [...FIVE, gcp(8, 10, 10, { x: null, y: null })], W, H)).toBeNull()
    // 停用的點剛好在折疊處（#6、#7 中間）：錯誤訊息仍寫 #6、#7，不寫停用的 #9
    const withOff = [...swapped(), gcp(9, 1150, 825, { enabled: false })]
    expect(checkAlign('tps', withOff, null, W, H)).toMatchObject({ step: 'fold', title: '影像在 #6、#7 之間折疊' })
  })
})

describe('alignedNote', () => {
  it('寫寬高、方法、啟用且有目標的點數、儲存時間', () => {
    const pts = [...FIVE, gcp(6, 1, 1, { enabled: false }), gcp(7, 2, 2, { x: null, y: null })]
    expect(alignedNote(W, H, 'tps', pts, '2026/11/19 12:40')).toBe('4000×3000；控制點對位（TPS，5 點；2026/11/19 12:40）')
    expect(alignedNote(W, H, 'file', [], 't')).toBe('4000×3000；控制點對位（檔案坐標，0 點；t）')
  })
})
