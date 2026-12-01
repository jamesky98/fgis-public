import { describe, expect, it } from 'vitest'
import { crossSegments, drawMark, MARK_COLOR, MARK_HIGHLIGHT, MARK_SIZE, markStyle } from './georefMark'

/** 記錄畫了什麼的假畫布 */
function fakeCtx() {
  const lines: { pts: [number, number][]; color: string; width: number; dash: number[] }[] = []
  const texts: { text: string; x: number; y: number; fill: boolean }[] = []
  let cur: [number, number][] = []
  let dash: number[] = []
  const ctx = {
    strokeStyle: '' as unknown, fillStyle: '' as unknown, lineWidth: 1, lineCap: 'butt', lineJoin: 'miter', font: '', textAlign: 'left', textBaseline: 'alphabetic',
    save() {}, restore() {},
    beginPath() { cur = [] },
    moveTo(x: number, y: number) { cur.push([x, y]) },
    lineTo(x: number, y: number) { cur.push([x, y]) },
    stroke() { lines.push({ pts: cur, color: String(ctx.strokeStyle), width: ctx.lineWidth, dash }) },
    setLineDash(d: number[]) { dash = d },
    strokeText(t: string, x: number, y: number) { texts.push({ text: t, x, y, fill: false }) },
    fillText(t: string, x: number, y: number) { texts.push({ text: t, x, y, fill: true }) },
  }
  return { ctx, lines, texts }
}
const centroid = (pts: [number, number][]) => [pts.reduce((a, p) => a + p[0], 0) / pts.length, pts.reduce((a, p) => a + p[1], 0) / pts.length]

describe('crossSegments', () => {
  it('四支臂對稱：十字中心就是點的位置，中心留空（看得到底下的像素）', () => {
    for (const [x, y, r] of [[100, 50, 1], [333.7, 12.25, 2], [0.5, 999.5, 1.5]]) {
      const s = crossSegments(x, y, r)
      expect(s).toHaveLength(4)
      // 左右、上下兩兩對稱於 (x, y)
      for (const [a, b] of [[0, 1], [2, 3]]) {
        expect((s[a][0] + s[b][0]) / 2).toBeCloseTo(x, 9)
        expect((s[a][1] + s[b][1]) / 2).toBeCloseTo(y, 9)
        expect((s[a][2] + s[b][2]) / 2).toBeCloseTo(x, 9)
        expect((s[a][3] + s[b][3]) / 2).toBeCloseTo(y, 9)
      }
      // 每支臂從離中心 gap 畫到 arm（乘上 devicePixelRatio）
      for (const [x1, y1, x2, y2] of s) {
        expect(Math.hypot(x1 - x, y1 - y)).toBeCloseTo(MARK_SIZE.gap * r, 9)
        expect(Math.hypot(x2 - x, y2 - y)).toBeCloseTo(MARK_SIZE.arm * r, 9)
      }
    }
    expect(MARK_SIZE.gap).toBeGreaterThan(0)
    expect(MARK_SIZE.arm).toBeGreaterThan(MARK_SIZE.gap)
  })
})

describe('drawMark／markStyle', () => {
  it('白邊與彩色線都畫在點的位置上；號碼在右上角，不蓋住中心', () => {
    const { ctx, lines, texts } = fakeCtx()
    drawMark(ctx as never, 200, 120, 2, 7, 'on')
    expect(lines).toHaveLength(2)
    expect(lines[0]).toMatchObject({ width: MARK_SIZE.halo * 2 })
    expect(lines[1]).toMatchObject({ width: MARK_SIZE.line * 2, color: MARK_COLOR.on, dash: [] })
    for (const l of lines) {
      expect(l.pts).toHaveLength(8)
      const [cx, cy] = centroid(l.pts)
      expect(cx).toBeCloseTo(200, 9)
      expect(cy).toBeCloseTo(120, 9)
    }
    const label = texts.find((t) => t.fill)!
    expect(label.text).toBe('7')
    expect(label.x).toBeGreaterThan(200)
    expect(label.y).toBeLessThan(120)
  })

  it('停用是灰色；點了來源還沒點目標是橘色虛線', () => {
    const off = fakeCtx()
    drawMark(off.ctx as never, 0, 0, 1, 1, 'off')
    expect(off.lines[1].color).toBe(MARK_COLOR.off)
    const pend = fakeCtx()
    drawMark(pend.ctx as never, 0, 0, 1, 1, 'pending')
    expect(pend.lines[1].color).toBe(MARK_COLOR.pending)
    expect(pend.lines[1].dash.length).toBeGreaterThan(0)
    expect(pend.lines[0].dash).toEqual([])   // 白邊是實線
  })

  it('控制點表選取中的那一點：外面加一圈黃色亮顯環，圓心就是點的位置；沒選取的不畫', () => {
    const arcs: { x: number; y: number; r: number; color: string }[] = []
    const sel = fakeCtx()
    let cur = { x: 0, y: 0, r: 0 }
    const ctx = Object.assign(sel.ctx, {
      arc(x: number, y: number, r: number) { cur = { x, y, r } },
      stroke() { if (cur.r) arcs.push({ ...cur, color: String(ctx.strokeStyle) }); cur = { x: 0, y: 0, r: 0 } },
    })
    drawMark(ctx as never, 50, 60, 2, 1, 'on', true)
    expect(arcs.map((a) => a.color)).toContain(MARK_HIGHLIGHT)
    for (const a of arcs) expect(a).toMatchObject({ x: 50, y: 60, r: MARK_SIZE.ring * 2 })
    expect(MARK_SIZE.ring).toBeGreaterThan(MARK_SIZE.arm)   // 環在十字外面，不蓋住中心
    const plain = fakeCtx()
    let called = false
    drawMark(Object.assign(plain.ctx, { arc() { called = true } }) as never, 50, 60, 1, 1, 'on')
    expect(called).toBe(false)
    // renderer 也帶著選取
    const viaStyle = fakeCtx()
    let ring = false
    markStyle(1, 'off', true).getRenderer()!([5, 5], { context: Object.assign(viaStyle.ctx, { arc() { ring = true } }), pixelRatio: 1 } as never)
    expect(ring).toBe(true)
  })

  it('OpenLayers 的 renderer 拿到的像素坐標就是十字中心', () => {
    const { ctx, lines } = fakeCtx()
    const render = markStyle(3, 'on').getRenderer()!
    render([412.3, 87.6], { context: ctx, pixelRatio: 1 } as never)
    const [cx, cy] = centroid(lines[1].pts)
    expect(cx).toBeCloseTo(412.3, 9)
    expect(cy).toBeCloseTo(87.6, 9)
  })
})
