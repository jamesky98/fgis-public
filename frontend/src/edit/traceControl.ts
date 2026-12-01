// 沿邊描繪（OpenLayers Draw 的 trace）的補強（2026-10-11 使用者回報）：
// 1. 起點點在既有建物的邊上（想做共點）就開始描繪，之後游標一直被拉回那條邊、拉不開——OpenLayers 的 trace
//    沒有距離上限，描繪中游標永遠投影到描繪對象上，要再點一下才結束。
// 2. 描繪中取消「沿著隔壁的邊描繪」也拉不開：setTrace(false) 只改「能不能開始描繪」的條件，進行中的描繪不會結束，
//    而且條件變成 never 之後連點擊都無法結束它。
// OpenLayers 沒有公開「結束描繪」的方法，這裡用它的內部成員 traceState_、deactivateTrace_（10.11）。
// 升級 OpenLayers 時 traceControl.test.ts 會檢查這兩個成員還在；不在時這裡什麼都不做（退回原本的行為，不會出錯）。
import type Draw from 'ol/interaction/Draw'

type TraceInternals = {
  traceState_?: { active?: boolean; targetIndex?: number; targets?: { coordinates?: number[][] }[] }
  deactivateTrace_?: () => void
}

/**
 * 正在沿著哪一條描（OpenLayers 選定的描繪對象的坐標）；還沒選定（起點附近還沒移開）或內部結構不同時回 null。
 * 「拉開就放開」要量到「正在描的這一條」的距離：2026-10-12 NAS 真資料實測，原本量到「任何一棟建物」的距離，
 * 密集街廓裡 40 px 內幾乎都有別棟的邊，從來不放開，之後點的角全被拉回邊上
 */
export function currentTracePath(draw: Draw): number[][] | null {
  const st = (draw as unknown as TraceInternals).traceState_
  if (!st?.active || st.targetIndex === undefined || st.targetIndex < 0) return null
  return st.targets?.[st.targetIndex]?.coordinates ?? null
}

/** 路徑上離 at 最近的點 */
export function closestOnPath(path: number[][], at: number[]): number[] | null {
  let best: number[] | null = null
  let bd = Infinity
  for (let i = 0; i + 1 < path.length; i++) {
    const a = path[i]
    const b = path[i + 1]
    const dx = b[0] - a[0]
    const dy = b[1] - a[1]
    const len2 = dx * dx + dy * dy
    const t = len2 === 0 ? 0 : Math.max(0, Math.min(1, ((at[0] - a[0]) * dx + (at[1] - a[1]) * dy) / len2))
    const p = [a[0] + t * dx, a[1] + t * dy]
    const d = Math.hypot(p[0] - at[0], p[1] - at[1])
    if (d < bd) {
      bd = d
      best = p
    }
  }
  return best
}

/** 正在沿邊描繪嗎 */
export function isTracing(draw: Draw): boolean {
  return !!(draw as unknown as TraceInternals).traceState_?.active
}

/** 結束進行中的描繪（已描進來的頂點保留）；有結束回 true */
export function endTrace(draw: Draw): boolean {
  const d = draw as unknown as TraceInternals
  if (!d.traceState_?.active || typeof d.deactivateTrace_ !== 'function') return false
  d.deactivateTrace_()
  return true
}

/** 游標離可描繪的邊超過這麼多像素就放開：想從邊上的起點往垂直方向畫時，拉開就能自由畫 */
export const TRACE_RELEASE_PX = 40

/**
 * 游標拉開了嗎。cursor：滑鼠的像素位置；nearest：可描繪的邊上離游標最近的點（像素）。
 * 注意：地圖的 pointermove 監聽在互動（Draw、Snap）之前執行，事件裡的位置還是滑鼠原本的位置，
 * 不能拿「Draw 投影後的位置」來比（2026-10-11 第一版就是這樣比，兩者永遠相同，從來沒放開過）
 */
export function pulledAway(cursor: number[], nearest: number[], limit = TRACE_RELEASE_PX): boolean {
  return Math.hypot(cursor[0] - nearest[0], cursor[1] - nearest[1]) > limit
}
