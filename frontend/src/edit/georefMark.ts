// 控制點標記（開發期程第 4 項 3b；決策紀錄第 35 條 3b1「控制點標記改成十字準心」）：主地圖與左邊的來源影像共用。
// 十字準心：四支短臂，中心留空，看得到底下的像素，方便瞄準；十字中心就是控制點的位置（點的時候游標所在的那一點）。
// 用 OpenLayers 的自訂 renderer 直接在畫布上畫，中心就是點的像素坐標，不經過圖示的錨點換算。
// 號碼標在右上角，不蓋住中心。
import { Style } from 'ol/style'

export type MarkKind = 'on' | 'off' | 'pending'
/** 紅色＝啟用、灰色＝停用、橘色虛線＝點了來源還沒點目標 */
export const MARK_COLOR: Record<MarkKind, string> = { on: '#d1242f', off: '#8c929c', pending: '#c2410c' }
/** 尺寸（CSS 像素）：臂從中心算起 gap～arm；線寬 line，外圍白邊 halo */
export const MARK_SIZE = { arm: 14, gap: 4, line: 2, halo: 4, ring: 19 } as const
/** 控制點表選取中的那一點：十字外面加一圈黃色亮顯環（不蓋住中心） */
export const MARK_HIGHLIGHT = '#f5b800'

type Seg = [number, number, number, number]
/** 十字的四段線（畫布像素；ratio 是 devicePixelRatio）：左、右、上、下，各段從靠中心的一端畫到外端 */
export function crossSegments(x: number, y: number, ratio = 1): Seg[] {
  const a = MARK_SIZE.arm * ratio
  const g = MARK_SIZE.gap * ratio
  return [
    [x - g, y, x - a, y],
    [x + g, y, x + a, y],
    [x, y - g, x, y - a],
    [x, y + g, x, y + a],
  ]
}

type Ctx = Pick<CanvasRenderingContext2D, 'save' | 'restore' | 'beginPath' | 'moveTo' | 'lineTo' | 'arc' | 'stroke' | 'setLineDash' | 'strokeText' | 'fillText'> & {
  strokeStyle: string | CanvasGradient | CanvasPattern
  fillStyle: string | CanvasGradient | CanvasPattern
  lineWidth: number
  lineCap: CanvasLineCap
  lineJoin: CanvasLineJoin
  font: string
  textAlign: CanvasTextAlign
  textBaseline: CanvasTextBaseline
}

/** 在畫布上畫一個十字準心（renderer 與單元測試共用） */
export function drawMark(ctx: Ctx, x: number, y: number, ratio: number, no: number, kind: MarkKind, selected = false) {
  const segs = crossSegments(x, y, ratio)
  const path = () => {
    ctx.beginPath()
    for (const [x1, y1, x2, y2] of segs) { ctx.moveTo(x1, y1); ctx.lineTo(x2, y2) }
  }
  ctx.save()
  ctx.lineCap = 'butt'
  if (selected) {
    ctx.setLineDash([])
    for (const [color, w] of [['rgba(255,255,255,0.95)', 6], [MARK_HIGHLIGHT, 3]] as const) {
      ctx.beginPath()
      ctx.arc(x, y, MARK_SIZE.ring * ratio, 0, Math.PI * 2)
      ctx.strokeStyle = color
      ctx.lineWidth = w * ratio
      ctx.stroke()
    }
  }
  // 白邊：在深色或花的影像上也看得見
  ctx.setLineDash([])
  ctx.strokeStyle = 'rgba(255,255,255,0.95)'
  ctx.lineWidth = MARK_SIZE.halo * ratio
  path()
  ctx.stroke()
  ctx.strokeStyle = MARK_COLOR[kind]
  ctx.lineWidth = MARK_SIZE.line * ratio
  ctx.setLineDash(kind === 'pending' ? [3 * ratio, 2 * ratio] : [])
  path()
  ctx.stroke()
  // 號碼：右上角
  ctx.setLineDash([])
  ctx.font = `bold ${12 * ratio}px system-ui, sans-serif`
  ctx.textAlign = 'left'
  ctx.textBaseline = 'bottom'
  ctx.lineJoin = 'round'
  ctx.strokeStyle = '#ffffff'
  ctx.lineWidth = 3 * ratio
  const tx = x + (MARK_SIZE.gap + 2) * ratio
  const ty = y - (MARK_SIZE.gap + 2) * ratio
  ctx.strokeText(String(no), tx, ty)
  ctx.fillStyle = kind === 'pending' ? '#9a3412' : MARK_COLOR[kind]
  ctx.fillText(String(no), tx, ty)
  ctx.restore()
}

/** 控制點標記的樣式：中心就是點的位置；selected＝控制點表選取中的那一點 */
export function markStyle(no: number, kind: MarkKind, selected = false): Style {
  return new Style({
    renderer: (coords, state) => {
      const [x, y] = coords as number[]
      drawMark(state.context, x, y, state.pixelRatio, no, kind, selected)
    },
  })
}
