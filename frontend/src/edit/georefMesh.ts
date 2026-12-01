// 向量檔對位的三角網與虛擬控制點（3c2；決策紀錄第 35 條「顯示三角網」）：左邊的來源窗格與主地圖共用。
// 虛擬控制點一律畫（空心灰色圓圈，不列進表格）；三角網在「顯示三角網」勾起來時才畫：細線，連到虛擬點的邊用虛線（外插的範圍），
// 翻面的三角形填紅色（翻面是錯誤，同影像的翻摺）。
import Feature from 'ol/Feature'
import LineString from 'ol/geom/LineString'
import Point from 'ol/geom/Point'
import Polygon from 'ol/geom/Polygon'
import { Circle, Fill, Stroke, Style } from 'ol/style'
import type { FeatureLike } from 'ol/Feature'
import type { Pt } from './georef'
import type { Mesh } from './georefTable'

export const VIRTUAL_COLOR = '#8c929c'
const EDGE = new Style({ stroke: new Stroke({ color: '#4a505c', width: 1 }) })
const EDGE_VIRTUAL = new Style({ stroke: new Stroke({ color: '#4a505c', width: 1, lineDash: [5, 4] }) })
const FLIPPED = new Style({ fill: new Fill({ color: 'rgba(209, 36, 47, 0.35)' }), stroke: new Stroke({ color: '#d1242f', width: 1.5 }) })
const VIRTUAL = new Style({ image: new Circle({ radius: 6, stroke: new Stroke({ color: VIRTUAL_COLOR, width: 2 }) }) })

export function meshStyle(f: FeatureLike): Style {
  const k = f.get('meshKind') as string
  return k === 'virtual' ? VIRTUAL : k === 'flipped' ? FLIPPED : k === 'edge-virtual' ? EDGE_VIRTUAL : EDGE
}

/** 三角網一條邊（不重複）：兩端點的索引，碰到虛擬點的是外插的範圍 */
export function meshEdges(m: Mesh): { a: number; b: number; virtual: boolean }[] {
  const seen = new Set<string>()
  const out: { a: number; b: number; virtual: boolean }[] = []
  for (const t of m.tris) {
    for (let k = 0; k < 3; k++) {
      const a = Math.min(t[k], t[(k + 1) % 3])
      const b = Math.max(t[k], t[(k + 1) % 3])
      const key = `${a},${b}`
      if (seen.has(key)) continue
      seen.add(key)
      out.push({ a, b, virtual: a >= m.nReal || b >= m.nReal })
    }
  }
  return out
}

/**
 * 畫在某一邊的圖徵：side＝src（來源坐標）或 dst（3826）；toMap 把那一邊的坐標換成窗格的坐標（來源窗格不換，主地圖換成 3857）。
 * withMesh：畫三角網（邊與翻面）；虛擬控制點一律畫
 */
export function meshFeatures(m: Mesh | null | undefined, side: 'src' | 'dst', toMap: (p: Pt) => number[], withMesh: boolean): Feature[] {
  if (!m) return []
  const P = (side === 'src' ? m.src : m.dst).map(toMap)
  const out: Feature[] = []
  if (withMesh) {
    for (const i of m.flipped) {
      const t = m.tris[i]
      const f = new Feature(new Polygon([[P[t[0]], P[t[1]], P[t[2]], P[t[0]]]]))
      f.set('meshKind', 'flipped')
      out.push(f)
    }
    for (const e of meshEdges(m)) {
      const f = new Feature(new LineString([P[e.a], P[e.b]]))
      f.set('meshKind', e.virtual ? 'edge-virtual' : 'edge')
      out.push(f)
    }
  }
  for (let i = m.nReal; i < P.length; i++) {
    const f = new Feature(new Point(P[i]))
    f.set('meshKind', 'virtual')
    out.push(f)
  }
  return out
}
