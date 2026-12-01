import { describe, expect, it } from 'vitest'
import { analyze, analyzeVector, flipMessage, foldMessage, methodName, type Gcp } from './georefTable'
import type { Pt } from './georef'

// 真值：每像素 0.5 m、沒有旋轉的平面圖（像素平面 → 3826）
const truth = ([x, y]: Pt): Pt => [217000 + 0.5 * x, 2672000 + 0.5 * y]
const SIZE = { width: 4000, height: 3000 }
const gcp = (no: number, col: number, row: number, d: Pt = [0, 0], patch: Partial<Gcp> = {}): Gcp => {
  const [x, y] = truth([col, -row])
  return { no, col, row, x: x + d[0], y: y + d[1], enabled: true, srcFrom: 'image', dstFrom: 'map', ...patch }
}
const FIVE = [gcp(1, 200, 150), gcp(2, 3800, 200), gcp(3, 3700, 2800), gcp(4, 300, 2900), gcp(5, 2100, 1400)]
const fileT = { forward: truth, inverse: ([x, y]: Pt): Pt => [(x - 217000) / 0.5, (y - 2672000) / 0.5] }

describe('analyze', () => {
  it('TPS 五點：殘差為零、偏離算得出來、沒有翻摺', () => {
    const a = analyze('tps', FIVE, null, 1, SIZE)
    expect(a.methodUsed).toBe('tps')
    expect(a.used).toEqual([1, 2, 3, 4, 5])
    expect(Math.max(...Object.values(a.res).map((v) => v ?? 99))).toBeLessThan(1e-6)
    expect(Object.values(a.dev).every((v) => v !== null && v < 1e-3)).toBe(true)
    expect(a.over).toEqual([])
    expect(a.foldNote).toBe('翻摺：沒有')
    expect(a.countText).toContain('TPS 的殘差一律為零')
  })

  it('點錯一點：只列出那一點（TPS 也一樣，趨勢用仿射）；門檻調大就不列', () => {
    const pts = FIVE.map((g) => (g.no === 3 ? gcp(3, 3700, 2800, [6, -4]) : g))
    for (const m of ['affine', 'tps', 'helmert'] as const) {
      const a = analyze(m, pts, null, 1)
      expect(a.over).toEqual([3])
      expect(a.dev[3]).toBeCloseTo(Math.hypot(6, 4), 6)
      expect(a.devNote).toContain('#3 偏離多數點的仿射趨勢')
    }
    expect(analyze('affine', pts, null, 50).over).toEqual([])
    expect(analyze('affine', pts, null, 50).devNote).toContain('都在 50.00 m 以內')
    // 點錯的是第一點
    const first = FIVE.map((g) => (g.no === 1 ? gcp(1, 200, 150, [-5, 2]) : g))
    expect(analyze('tps', first, null, 1).over).toEqual([1])
  })

  it('停用的點、還沒點目標的點不參與；停用的點沒有殘差', () => {
    const pts = [...FIVE.map((g) => (g.no === 2 ? { ...g, enabled: false } : g)), { ...gcp(6, 1000, 1000), x: null, y: null }]
    const a = analyze('tps', pts, null, 1, SIZE)
    expect(a.used).toEqual([1, 3, 4, 5])
    expect(a.res[2]).toBeNull()
    expect(a.res[6]).toBeNull()
    expect(a.countText).toContain('另有 1 點還沒點目標')
  })

  it('點數不夠：2 點先用相似；1 點時有檔案坐標就用它、沒有就不能預覽', () => {
    expect(analyze('tps', FIVE.slice(0, 2), null, 1).methodUsed).toBe('helmert')
    expect(analyze('tps', FIVE.slice(0, 2), null, 1).countText).toContain('先用相似轉換預覽')
    expect(analyze('tps', FIVE.slice(0, 1), fileT, 1).methodUsed).toBe('file')
    const none = analyze('tps', FIVE.slice(0, 1), null, 1)
    expect(none.transform).toBeNull()
    expect(none.countText).toContain('至少要 2 點才能預覽')
    // 偏離：仿射趨勢要 5 點、投影要 6 點
    expect(analyze('tps', FIVE.slice(0, 4), null, 1).devNote).toBe('偏離：啟用 5 點以上才算得出來（目前 4 點）')
    expect(analyze('projective', FIVE, null, 1).devNote).toBe('偏離：啟用 6 點以上才算得出來（目前 5 點）')
    expect(analyze('tps', FIVE, null, 1).devNote).toContain('都在 1.00 m 以內')
  })

  it('檔案坐標：不擬合，殘差是檔案坐標和控制點差多少；沒有坐標的影像不能選', () => {
    const pts = FIVE.map((g) => (g.no === 4 ? gcp(4, 300, 2900, [3, 4]) : g))
    const a = analyze('file', pts, fileT, 1)
    expect(a.methodUsed).toBe('file')
    expect(a.res[4]).toBeCloseTo(5, 6)
    expect(a.res[1]).toBeCloseTo(0, 6)
    expect(analyze('file', pts, null, 1).error).toContain('沒有坐標')
  })

  it('兩點的目標對調：翻摺，錯誤訊息寫出附近的兩個點號', () => {
    const pts = [...FIVE, gcp(6, 1000, 700), gcp(7, 1300, 950)]
    const swapped = pts.map((g) => (g.no === 6 ? { ...g, x: pts[6].x, y: pts[6].y } : g.no === 7 ? { ...g, x: pts[5].x, y: pts[5].y } : g))
    const a = analyze('tps', swapped, null, 1, SIZE)
    expect(a.fold?.folded).toBe(true)
    expect(a.foldNear).toEqual([6, 7])
    expect(foldMessage(a).title).toBe('影像在 #6、#7 之間折疊')
  })

  it('錯誤點檢查的彙整：點數、偏離、翻摺各一行，問題數只算 warn；方法提醒只在有轉換時', () => {
    const ok = analyze('tps', FIVE, null, 1, SIZE).summary
    expect(ok.count).toEqual({ state: 'ok', text: '啟用 5 點（TPS至少 3 點）' })
    expect(ok.dev.state).toBe('ok')
    expect(ok.fold).toEqual({ state: 'ok', text: '沒有' })
    expect(ok.foldLabel).toBe('翻摺')
    expect(ok.tip).toBe('TPS 的殘差一律為零，點錯要看偏離')
    expect(ok.problems).toBe(0)
    // 點錯第 3 點、第 6 點還沒點目標、第 2 點停用
    const pts = [...FIVE.map((g) => (g.no === 3 ? gcp(3, 3700, 2800, [6, -4]) : g.no === 2 ? { ...g, enabled: false } : g)), gcp(7, 2600, 900), { ...gcp(6, 1000, 1000), x: null, y: null }]
    const bad = analyze('affine', pts, null, 1, SIZE).summary
    expect(bad.count.text).toBe('啟用 5 點（共 6 點）（仿射至少 3 點）；#6 還沒點目標')
    expect(bad.dev.state).toBe('warn')
    expect(bad.dev.text).toMatch(/^#3 差 7\.21 m（門檻 1\.00 m）/)
    expect(bad.problems).toBe(1)
    // 點數不夠：灰色、不算問題、沒有方法提醒
    const few = analyze('tps', FIVE.slice(0, 1), null, 1, SIZE).summary
    expect(few.count.state).toBe('wait')
    expect(few.fold.state).toBe('wait')
    expect(few.tip).toBeNull()
    expect(few.problems).toBe(0)
    // 算不出轉換：點數那一行是錯誤、算一個問題
    const line = analyze('tps', [gcp(1, 0, 0), gcp(2, 1000, 1000), gcp(3, 2000, 2000)], null, 1, SIZE).summary
    expect(line.count.state).toBe('warn')
    expect(line.count.text).toContain('一直線')
    expect(line.problems).toBe(1)
    expect(line.tip).toBeNull()   // 算不出轉換時不提 TPS 的殘差
    expect(analyze('file', FIVE, null, 1, SIZE).summary.tip).toBeNull()   // 沒有坐標的影像選檔案坐標
  })

  it('點排成一直線：顯示原因、沒有轉換', () => {
    const line = [gcp(1, 0, 0), gcp(2, 1000, 1000), gcp(3, 2000, 2000)]
    const a = analyze('tps', line, null, 1, SIZE)
    expect(a.transform).toBeNull()
    expect(a.error).toContain('一直線')
  })
})

describe('向量檔的控制點表（分段仿射，3c2）', () => {
  // 本地坐標（y 向上）→ 3826：平移加 0.5 倍以外沒有變形
  const vt = ([x, y]: Pt): Pt => [215000 + x, 2670000 + y]
  const v = (no: number, x: number, y: number, d: Pt = [0, 0], patch: Partial<Gcp> = {}): Gcp => {
    const [X, Y] = vt([x, y])
    return { no, col: x, row: y, x: X + d[0], y: Y + d[1], enabled: true, srcFrom: 'image', dstFrom: 'map', ...patch }
  }
  const BOX: [number, number, number, number] = [0, 0, 200, 100]
  const SIX = [v(1, 10, 10), v(2, 190, 15), v(3, 180, 90), v(4, 20, 85), v(5, 100, 50), v(6, 60, 30)]

  it('來源點是平面坐標（col＝x、row＝y，不是像素的 y 向下）；殘差為零、有三角網、方法是分段仿射', () => {
    const a = analyzeVector(SIX, 1, BOX)
    expect(a.methodUsed).toBe('pwaffine')
    expect(methodName(a.methodUsed!)).toBe('分段仿射')
    expect(a.transform!.forward([10, 10])[1]).toBeCloseTo(2670010, 6)
    expect(Object.values(a.res).every((r) => r !== null && r < 1e-6)).toBe(true)
    expect(a.mesh!.realNos).toEqual([1, 2, 3, 4, 5, 6])
    expect(a.mesh!.src).toHaveLength(14)
    expect(a.fold!.folded).toBe(false)
    expect(a.foldNote).toBe('翻面：沒有')
    expect(a.countText).toContain('殘差一律為零')
  })

  it('少於 3 點不預覽；停用的、還沒點目標的不算', () => {
    const a = analyzeVector([SIX[0], SIX[1], { ...SIX[2], enabled: false }, { ...SIX[3], x: null, y: null }], 1, BOX)
    expect(a.transform).toBeNull()
    expect(a.used).toEqual([1, 2])
    expect(a.countText).toBe('控制點 3 點（另有 1 點還沒點目標），啟用 2 點；分段仿射至少要 3 點才能預覽')
    expect(a.foldNote).toBe('翻面：還沒有轉換')
  })

  it('來源點重疊：說是哪兩點；點的順序反過來也找對', () => {
    for (const list of [[...SIX, v(7, 190, 15)], [v(7, 190, 15), ...SIX]]) {
      const a = analyzeVector(list, 1, BOX)
      expect(a.transform).toBeNull()
      expect(a.error).toMatch(/#(2|7)、#(2|7) 的來源點在同一個位置/)
      expect(a.foldNote).toBe('翻面：算不出轉換')
    }
  })

  it('點錯一點：偏離只有那一點超過門檻（同影像的最小中位數法）', () => {
    const list = [...SIX.slice(0, 4), v(5, 100, 50, [4, -3]), SIX[5], v(7, 140, 70), v(8, 40, 60)]
    const a = analyzeVector(list, 1, BOX)
    expect(a.over).toEqual([5])
    expect(a.devNote).toContain('#5 偏離')
  })

  it('翻面：說附近的兩點、含外圍時另外說明；執行的錯誤訊息', () => {
    const list = [...SIX, v(7, 199, 50, [61, 0])]   // 靠右邊外框的點被拉到越過虛擬點
    const a = analyzeVector(list, 1, BOX)
    expect(a.fold!.folded).toBe(true)
    expect(a.foldNote).toMatch(/^⚠ 翻面：#\d+、#\d+ 附近有 \d+ 個三角形翻面（含外圍/)
    expect(a.foldNear).toContain(7)
    expect(flipMessage(a).title).toBe(`向量在 #${a.foldNear[0]}、#${a.foldNear[1]} 附近翻面`)
  })

  it('錯誤點檢查的彙整（向量檔）：點數含虛擬點、翻面是 warn', () => {
    const ok = analyzeVector(SIX, 1, BOX).summary
    expect(ok.count).toEqual({ state: 'ok', text: '啟用 6 點（至少 3 點）＋8 個虛擬點' })
    expect(ok.foldLabel).toBe('翻面')
    expect(ok.tip).toBe('分段仿射的殘差一律為零，點錯要看偏離')
    const flip = analyzeVector([...SIX, v(7, 199, 50, [61, 0])], 1, BOX).summary
    expect(flip.fold.state).toBe('warn')
    expect(flip.fold.text).toMatch(/三角形翻面/)
    expect(flip.problems).toBeGreaterThanOrEqual(1)
    const few = analyzeVector(SIX.slice(0, 2), 1, BOX).summary
    expect(few.count).toEqual({ state: 'wait', text: '啟用 2 點；分段仿射至少要 3 點才能預覽' })
    expect(few.tip).toBeNull()
  })

  it('影像不能用分段仿射（交換檔帶進來時擋下）', () => {
    const a = analyze('pwaffine', FIVE, null, 1, SIZE)
    expect(a.transform).toBeNull()
    expect(a.error).toBe('分段仿射只用在向量檔')
  })
})
