// 手機點地標（使用者 2026-11-25「使用手機在瀏覽模式下，使用者想點選地標，目前很難點中要嘗試好幾次或要點很準」）：
// 手指點的位置誤差比滑鼠大很多，容許範圍原本固定 4 px。觸控時放寬；放寬後一次會點到好幾個點，同一層的照離手指的距離排（最近的先選）。

/** 點選的容許範圍（CSS 像素）：滑鼠、觸控筆 4；手指 12（地標圖示約 16～20 px，手指的落點常偏 5～10 px） */
export const MOUSE_HIT_PX = 4
export const TOUCH_HIT_PX = 12
export function hitToleranceFor(pointerType: string | undefined): number {
  return pointerType === 'touch' ? TOUCH_HIT_PX : MOUSE_HIT_PX
}

/** 點到的候選依離點擊處的距離排（穩定排序；距離不知道的排最後、彼此照原順序）。之後的疊放規則（點、線優先）照舊在 overlapItems 排 */
export function nearestFirst<T extends { dist?: number | null }>(list: T[]): T[] {
  return list
    .map((x, i) => ({ x, i, d: x.dist ?? Number.POSITIVE_INFINITY }))
    .sort((a, b) => a.d - b.d || a.i - b.i)
    .map((y) => y.x)
}

/** 點（或多點）離點擊處的距離（像素）；flat＝[x0, y0, x1, y1, …] 的地圖坐標，toPixel 換成畫面像素 */
export function pointDistance(flat: ArrayLike<number>, stride: number, click: [number, number], toPixel: (c: [number, number]) => number[] | null): number | null {
  let best: number | null = null
  for (let i = 0; i + 1 < flat.length; i += Math.max(2, stride)) {
    const px = toPixel([flat[i], flat[i + 1]])
    if (!px) continue
    const d = Math.hypot(px[0] - click[0], px[1] - click[1])
    if (best === null || d < best) best = d
  }
  return best
}
