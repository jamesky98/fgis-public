// 編輯頁的地圖圖層：直接從後端讀可編輯的資料（含已歇業），不是圖磚。
// 編輯要用到每一筆的版本號、關係、完整形狀，圖磚裡沒有；而且圖磚有快取，存完要等清除後才會更新。
import VectorLayer from 'ol/layer/Vector'
import VectorSource from 'ol/source/Vector'
import GeoJSON from 'ol/format/GeoJSON'
import type Feature from 'ol/Feature'
import type { Geometry as OlGeometry } from 'ol/geom'
import { Circle, Fill, RegularShape, Stroke, Style } from 'ol/style'
import Point from 'ol/geom/Point'
import type { FeatureLike } from 'ol/Feature'
import { parseGenericKind, type GenericKind, type Geometry, type Kind } from '@/shared/edit/api'
import { arrowMarks, type Path } from './lineParts'
import { dimStyle } from '@/shared/map/filterMap'

/** 放大到這一級以上才讀編輯資料（一次讀的範圍上限約 3 km，後端 MAX_BBOX_DEG） */
export const EDIT_MIN_ZOOM = 17
/** 編輯頁最大縮放（使用者要求：放大看細節）。z21 以上不多要圖磚，是 z20 的圖磚放大；編輯的形狀是後端給的原始坐標，不受影響 */
export const EDIT_MAX_ZOOM = 23

const format = new GeoJSON({ dataProjection: 'EPSG:4326', featureProjection: 'EPSG:3857' })

/** OpenLayers 幾何 → 送給後端的 GeoJSON（經緯度，小數 9 位約 0.1 mm；資料庫的容許誤差是系統參數 edit.geom_moved_m，預設 1 mm） */
export function toGeoJSON(g: OlGeometry): Geometry {
  return format.writeGeometryObject(g, { decimals: 9 }) as Geometry
}

export function fromGeoJSON(features: unknown[]): Feature[] {
  return format.readFeatures({ type: 'FeatureCollection', features }) as Feature[]
}

const COLOR = { active: '#1d4ed8', inactive: '#6b7280', selected: '#d9480f', site: '#2f9e44', water: '#1971c2', transport: '#b45309', generic: '#7048e8' }

/** 選取的水系線畫出方向箭頭（23-3：反轉方向、接合時看得出流向）：每 90 px 一個，白邊實心三角形 */
const ARROW_PX = 90
function directionArrows(f: FeatureLike, resolution: number): Style[] {
  const g = f.getGeometry()
  const type = g?.getType()
  if (type !== 'LineString' && type !== 'MultiLineString') return []
  const coords = (g as unknown as { getCoordinates(): Path | Path[] }).getCoordinates()
  const paths = type === 'LineString' ? [coords as Path] : (coords as Path[])
  return paths.flatMap((p) => arrowMarks(p, ARROW_PX * resolution)).map((m) => new Style({
    geometry: new Point(m.at),
    image: new RegularShape({
      points: 3, radius: 7, rotateWithView: true,
      // 三角形預設尖端朝上（北）；OpenLayers 的 rotation 是順時針
      rotation: Math.PI / 2 - m.angle,
      fill: new Fill({ color: COLOR.selected }), stroke: new Stroke({ color: '#ffffff', width: 1.5 }),
    }),
  }))
}

function isActive(f: FeatureLike) {
  return f.get('status') === 'active'
}

/**
 * dim：篩選第二期「地圖只顯示符合的」（0092）——不符合的淡化（選到的那一筆照常）；判斷改了之後呼叫 redraw()
 */
export function createEditLayers(dim?: (f: FeatureLike) => boolean) {
  // 每一種形狀（x:圖層:點線面）一個圖層，第一次用到時建立（ensureGeneric）：0083 起地標點、區塊也是（全面整合 U6b）
  const sources = {} as Record<Kind, VectorSource>
  let selectedId: string | null = null
  const isSelected = (f: FeatureLike) => selectedId !== null && `${f.get('__kind')}:${f.getId()}` === selectedId

  // 通用編輯的圖層（全面整合 U2）：每個新圖層的點、線、面各一個，第一次用到時建立（ensureGeneric）。
  // 內建的照原本的顏色：水系（0077 起）、建物（0080 起）、地標點與區塊（0083 起）；
  // 疊放順序由呼叫端給（水系面 → 地標範圍 → 建物 → 交通 → 水系線 → 地標點，第 20 條補充）
  const generic = new Map<GenericKind, VectorLayer>()
  function genericStyle(kind: GenericKind) {
    const { layer, dim } = parseGenericKind(kind)
    // 地標點（0083 起走通用編輯）：照原本的藍點白邊、歇業的白點灰邊
    if (layer === 'landmark_point') {
      return (f: FeatureLike) => {
        const sel = isSelected(f)
        return new Style({
          image: new Circle({
            radius: sel ? 8 : 6,
            fill: new Fill({ color: isActive(f) ? COLOR.active : '#ffffff' }),
            stroke: new Stroke({ color: sel ? COLOR.selected : isActive(f) ? '#ffffff' : COLOR.inactive, width: sel ? 3 : 2 }),
          }),
        })
      }
    }
    // 地標的區塊（0046；0083 起走通用編輯）：綠色虛線，與建物的藍色分開；在建物底下（點區塊裡的建物先選到建物）
    if (layer === 'landmark_area') {
      return (f: FeatureLike) => {
        const sel = isSelected(f)
        const color = sel ? COLOR.selected : isActive(f) ? COLOR.site : COLOR.inactive
        return new Style({
          stroke: new Stroke({ color, width: sel ? 3 : 1.5, lineDash: isActive(f) ? [8, 3] : [6, 4] }),
          fill: new Fill({ color: sel ? 'rgba(217,72,15,0.10)' : 'rgba(47,158,68,0.05)' }),
        })
      }
    }
    // 交通（0085）：琥珀色，與水系的藍、建物的藍、新圖層的紫分開
    const base = layer === 'water' ? COLOR.water : layer === 'building' ? COLOR.active : layer === 'transport' ? COLOR.transport : COLOR.generic
    const tint = layer === 'water' ? 'rgba(25,113,194,0.10)' : layer === 'building' ? 'rgba(29,78,216,0.06)'
      : layer === 'transport' ? 'rgba(180,83,9,0.08)' : 'rgba(112,72,232,0.05)'
    return (f: FeatureLike, resolution: number) => {
      const sel = isSelected(f)
      const color = sel ? COLOR.selected : isActive(f) ? base : COLOR.inactive
      if (dim === 'point') {
        return new Style({
          image: new Circle({ radius: sel ? 7 : 5, fill: new Fill({ color: isActive(f) ? base : '#ffffff' }), stroke: new Stroke({ color: sel ? COLOR.selected : '#ffffff', width: 2 }) }),
        })
      }
      if (dim === 'line') {
        const line = new Style({ stroke: new Stroke({ color, width: sel ? 4 : 2, lineDash: isActive(f) ? undefined : [6, 4] }) })
        return sel ? [line, ...directionArrows(f, resolution)] : line
      }
      return new Style({
        stroke: new Stroke({ color, width: sel ? 3 : 1.5, lineDash: isActive(f) ? undefined : [6, 4] }),
        fill: new Fill({ color: sel ? 'rgba(217,72,15,0.10)' : tint }),
      })
    }
  }

  return {
    sources,
    generic,
    /** 通用編輯的一種形狀（x:圖層:點線面）的圖層；沒有就建立（呼叫端加到地圖上）。回傳 [圖層, 是不是新建的] */
    ensureGeneric(kind: GenericKind, zIndex: number): [VectorLayer, boolean] {
      const had = generic.get(kind)
      if (had) {
        had.setZIndex(zIndex)
        return [had, false]
      }
      sources[kind] = new VectorSource()
      const base = genericStyle(kind)
      const style = dim ? (f: FeatureLike, r: number) => (dim(f) && !isSelected(f) ? dimStyle(f) : base(f, r)) : base
      const layer = new VectorLayer({ source: sources[kind], zIndex, properties: { editKind: kind }, style })
      generic.set(kind, layer)
      return [layer, true]
    },
    /**
     * 換掉某一類的資料（每次重新讀範圍時）。keep 裡的圖徵（正在編輯的那一筆、一起連動的鄰棟）原物件留著不換，
     * 新讀到的同 id 那一筆丟掉：選取、修改形狀、連動都拿著這些物件，換掉會讓還沒存的修改消失
     */
    replace(kind: Kind, features: unknown[], keep: ReadonlySet<Feature> = new Set()) {
      const kept = sources[kind].getFeatures().filter((f) => keep.has(f))
      const keptIds = new Set(kept.map((f) => f.getId()))
      const fs = fromGeoJSON(features).filter((f) => !keptIds.has(f.getId()))
      for (const f of fs) f.set('__kind', kind)
      sources[kind].clear()
      sources[kind].addFeatures([...kept, ...fs])
    },
    /** 存完後換掉一筆（其餘不動） */
    upsert(kind: Kind, feature: unknown) {
      const [f] = fromGeoJSON([feature])
      f.set('__kind', kind)
      const old = sources[kind].getFeatureById(f.getId()!)
      if (old) sources[kind].removeFeature(old)
      sources[kind].addFeature(f)
      return f
    },
    /** 淡化的判斷改了：重畫 */
    redraw() {
      for (const l of generic.values()) l.changed()
    },
    select(kind: Kind | null, id: number | null) {
      selectedId = kind && id !== null ? `${kind}:${id}` : null
      for (const l of generic.values()) l.changed()
    },
  }
}

export type EditLayers = ReturnType<typeof createEditLayers>
