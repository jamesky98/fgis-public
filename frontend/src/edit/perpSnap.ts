// 吸附到垂足（使用者要求，2026-10-11）：畫線時從上一個頂點往某條邊畫，游標靠近「從上一點到那條邊的垂足」就吸過去，
// 畫出與邊垂直的線。CAD 的「垂足」吸附。
// 做成一個 OpenLayers 互動：在 Draw 之前改事件的坐標（與 Snap 相同的做法）。加入順序在 Snap 之後＝先處理，
// 之後 Snap 遇到附近的角仍會改吸到角（角優先）。
import Interaction from 'ol/interaction/Interaction'
import type MapBrowserEvent from 'ol/MapBrowserEvent'
import type VectorSource from 'ol/source/Vector'
import type { Geometry } from 'ol/geom'
import { pickPerpendicular, type Coord } from './topology'

const EVENTS = new Set(['pointermove', 'pointerdown', 'pointerup', 'pointerdrag', 'click', 'singleclick', 'dblclick'])

type Nested = Coord | Nested[]
const isCoord = (x: Nested): x is Coord => typeof x[0] === 'number'

/** 幾何裡與 box 相交的線段 */
function segmentsIn(g: Geometry, box: number[]): [Coord, Coord][] {
  const out: [Coord, Coord][] = []
  const visit = (c: Nested) => {
    if (isCoord(c)) return
    if (c.length && isCoord(c[0] as Nested)) {
      const path = c as Coord[]
      for (let i = 0; i + 1 < path.length; i++) {
        const a = path[i]
        const b = path[i + 1]
        if (Math.max(a[0], b[0]) < box[0] || Math.min(a[0], b[0]) > box[2] || Math.max(a[1], b[1]) < box[1] || Math.min(a[1], b[1]) > box[3]) continue
        out.push([a, b])
      }
      return
    }
    for (const x of c) visit(x)
  }
  const coords = (g as unknown as { getCoordinates?: () => Nested }).getCoordinates?.()
  if (coords) visit(coords)
  return out
}

/** 畫圖中的形狀（Draw 的 sketch）最後一個已點下的頂點：面＝[...已點, 游標, 起點]，線＝[...已點, 游標] */
export function lastFixedVertex(g: Geometry | undefined): Coord | null {
  if (!g) return null
  const type = g.getType()
  const coords = (g as unknown as { getCoordinates(): Nested }).getCoordinates()
  if (type === 'Polygon') {
    const ring = (coords as Coord[][])[0] ?? []
    return ring.length >= 3 ? ring[ring.length - 3] : null
  }
  if (type === 'LineString') {
    const line = coords as Coord[]
    return line.length >= 2 ? line[line.length - 2] : null
  }
  return null
}

export class PerpendicularSnap extends Interaction {
  constructor(
    private readonly opts: {
      sources: () => VectorSource[]
      /** 上一個頂點；沒在畫線時回 null（不吸） */
      from: () => Coord | null
      pixelTolerance: () => number
      enabled: () => boolean
      /** 吸到垂足時給垂足，沒吸到給 null（顯示 ⊥ 記號用） */
      onSnap?: (foot: Coord | null) => void
    },
  ) {
    super()
  }

  override handleEvent(evt: MapBrowserEvent): boolean {
    if (!EVENTS.has(evt.type)) return true
    const from = this.opts.enabled() ? this.opts.from() : null
    if (!from) {
      this.opts.onSnap?.(null)
      return true
    }
    const tol = this.opts.pixelTolerance() * (evt.map.getView().getResolution() ?? 1)
    const c = evt.coordinate
    const box = [c[0] - tol, c[1] - tol, c[0] + tol, c[1] + tol]
    const segs: [Coord, Coord][] = []
    for (const src of this.opts.sources()) {
      src.forEachFeatureInExtent(box, (f) => {
        const g = f.getGeometry()
        if (g) segs.push(...segmentsIn(g, box))
      })
    }
    const foot = pickPerpendicular(from, c, segs, tol)
    this.opts.onSnap?.(foot)
    if (foot) {
      evt.coordinate = foot
      const px = evt.map.getPixelFromCoordinate(foot)
      evt.pixel = [px[0], px[1]]
    }
    return true
  }
}
