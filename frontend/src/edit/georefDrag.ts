// 拖曳已經放好的控制點（開發期程第 4 項 3b1「還沒做的」；使用者 2026-11-22「依照你的建議依序做」）：主地圖與左邊的來源影像共用。
// 不用 OpenLayers 的 Translate：標記是自訂 renderer 畫的十字（中心留空），靠畫出來的像素找不準；
// 按下時直接比游標和每個標記中心的螢幕距離，最近且在容許距離內的那一個才開始拖。
// 拖曳中只移動畫面上的標記；放開時交給呼叫的人寫回控制點表（主地圖那邊順便吸附），表格一變標記就照表重畫。
import PointerInteraction from 'ol/interaction/Pointer'
import type MapBrowserEvent from 'ol/MapBrowserEvent'
import type VectorSource from 'ol/source/Vector'
import type Feature from 'ol/Feature'
import type Point from 'ol/geom/Point'

/** 標記要帶點號（`gcpNo`）才拖得動；待配對的那一點不帶 */
export const GCP_NO = 'gcpNo'
/** 按下的位置離標記中心多少螢幕像素以內算按到（十字臂長 14） */
export const DRAG_PX = 10

/** 最近的標記（螢幕像素距離 ≤ tol）；一樣近時取點號小的。沒有回 null */
export function nearestMark(marks: { no: number; pixel: number[] }[], at: number[], tol = DRAG_PX): number | null {
  let best: { no: number; d: number } | null = null
  for (const m of marks) {
    const d = Math.hypot(m.pixel[0] - at[0], m.pixel[1] - at[1])
    if (d > tol) continue
    if (!best || d < best.d || (d === best.d && m.no < best.no)) best = { no: m.no, d }
  }
  return best?.no ?? null
}

export type MarkDragOptions = {
  source: VectorSource
  /** 拖曳中：回傳標記要畫在哪（主地圖用來吸附）；沒給就照游標 */
  moving?: (coord: number[], pixel: number[]) => number[]
  /** 放開：移動過才呼叫 */
  end: (no: number, coord: number[], pixel: number[]) => void
  /** 游標停在標記上時的游標樣式；離開時還原成 rest() */
  rest: () => string
}

export function createMarkDrag(o: MarkDragOptions): PointerInteraction {
  let dragging: { no: number; feature: Feature<Point>; moved: boolean } | null = null
  const target = (e: MapBrowserEvent) => e.map.getTargetElement() as HTMLElement | null
  const hit = (e: MapBrowserEvent): Feature<Point> | null => {
    const feats = o.source.getFeatures().filter((f) => typeof f.get(GCP_NO) === 'number') as Feature<Point>[]
    const marks = feats.map((f) => ({ no: f.get(GCP_NO) as number, pixel: e.map.getPixelFromCoordinate(f.getGeometry()!.getCoordinates()) }))
    const no = nearestMark(marks, e.pixel)
    return no === null ? null : feats.find((f) => f.get(GCP_NO) === no) ?? null
  }
  return new PointerInteraction({
    handleDownEvent(e) {
      const f = hit(e)
      if (!f) return false
      dragging = { no: f.get(GCP_NO) as number, feature: f, moved: false }
      const t = target(e)
      if (t) t.style.cursor = 'grabbing'
      return true // 拿走這次按下：地圖不跟著平移
    },
    handleDragEvent(e) {
      if (!dragging) return
      dragging.moved = true
      dragging.feature.getGeometry()!.setCoordinates(o.moving ? o.moving(e.coordinate, e.pixel) : e.coordinate)
    },
    handleUpEvent(e) {
      const d = dragging
      dragging = null
      const t = target(e)
      if (t) t.style.cursor = hit(e) ? 'grab' : o.rest()
      if (d?.moved) o.end(d.no, e.coordinate, e.pixel)
      return false
    },
    handleMoveEvent(e) {
      if (dragging) return
      const t = target(e)
      if (t) t.style.cursor = hit(e) ? 'grab' : o.rest()
    },
  })
}
