// 選到的圖徵畫形狀外框（0066；使用者 2026-11-01 決定）：瀏覽頁地圖點選、搜尋選到時，向後端 /api/features/:id/outline 取形狀，
// 線、面畫外框；Group 的子圖徵用另一種外框。顏色、粗細、線型是後台「樣式」分頁的兩個系統樣式
// sys.select、sys.select_group（線樣式；casing 是下層的白色襯底）。之後重疊選取的清單滑過時也用同一套（開發期程第 12 項）。
// 地標點（0067，使用者 2026-11-01 改）：不畫圈，照它在地圖上的圖示放大畫，圖示的外框（下層）換成凸顯色、寬度用它的粗細：
// 選到的那一筆用 sys.select_point（預設亮黃；橘紅色在紅色星形外面看不出來），Group 子圖徵用 sys.select_group。
import { t } from '@/shared/i18n'
import Feature from 'ol/Feature'
import GeoJSON from 'ol/format/GeoJSON'
import type { Geometry } from 'ol/geom'
import { Circle, Stroke, Style } from 'ol/style'
import type { FeatureLike } from 'ol/Feature'
import { lineDash, shapeStyles, symbolImage } from './featureStyle'
import type { LineStyle, MapStyleConfig } from './mapStyle'

export type OutlinePart = 'self' | 'child'
/**
 * 後端回應（api.feature_outline）：geom 是經緯度 GeoJSON。
 * 地圖上畫的點（0067，取自 pub.landmark_point）帶 styleKey、featured，前端照那個圖示放大畫；沒有的點（主點的分類不是地標等）畫圈
 */
export type Outline = {
  id: number
  shapes: { part: OutlinePart; id: number; role: string; geom: { type: string; coordinates: unknown }; styleKey?: string; featured?: boolean }[]
}

export const SELECT_STYLE_KEYS: Record<OutlinePart, string> = { self: 'sys.select', child: 'sys.select_group' }
/** 地標點的凸顯色（0067）：選到的那一筆另設；子圖徵的點照舊用 sys.select_group */
export const POINT_STYLE_KEYS: Record<OutlinePart, string> = { self: 'sys.select_point', child: 'sys.select_group' }
/** 系統樣式的用途（後台「樣式」分頁顯示；只能改、不能刪，資料庫 admin.delete_style 擋） */
export const SYSTEM_STYLE_USES: Record<string, string> = {
  'sys.select': t('outline.outlineFeatureSelectedMapLines'),
  'sys.select_group': t('outline.outlineGroupChildFeaturesSelected'),
  'sys.select_point': t('outline.selectedLandmarkPointEnlargedIcon'),
}
/** 資料庫還沒有系統樣式時（0066、0067 之前）的預設：與 migration 寫進去的值相同 */
const FALLBACK: Record<string, LineStyle> = {
  'sys.select': { stroke: '#d9480f', strokeWidth: 3, casing: { color: '#ffffff', width: 6 } },
  'sys.select_group': { stroke: '#1971c2', strokeWidth: 2, dash: 'dash', casing: { color: '#ffffff', width: 5 } },
  'sys.select_point': { stroke: '#ffd43b', strokeWidth: 4 },
}
/** 點的圈（沒有圖示可放大時）：選到的那一筆跟原本搜尋的圈一樣大，子圖徵小一點 */
const RADIUS: Record<OutlinePart, number> = { self: 16, child: 11 }
/** 地標點的圖示放大倍數（0067）：子圖徵小一點 */
export const ICON_SCALE: Record<OutlinePart, number> = { self: 1.6, child: 1.3 }

export class OutlineError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

/** 取外框；地圖上看不到的（歇業、不顯示的分類）回 null */
export async function fetchOutline(id: number, opts: { signal?: AbortSignal; fetch?: typeof fetch } = {}): Promise<Outline | null> {
  const f = opts.fetch ?? ((...a: Parameters<typeof fetch>) => fetch(...a))
  const res = await f(`/api/features/${id}/outline`, { signal: opts.signal })
  if (res.status === 404) return null
  if (!res.ok) throw new OutlineError(t('outline.couldNotLoadOutline', { status: res.status }), res.status)
  return (await res.json()) as Outline
}

/** 外框的線樣式：系統樣式不是線樣式、不存在時用預設；point＝地標點的凸顯色（0067） */
export function outlineLineStyle(config: MapStyleConfig, part: OutlinePart, point = false): LineStyle {
  const key = (point ? POINT_STYLE_KEYS : SELECT_STYLE_KEYS)[part]
  const e = config.styles[key]
  return e && e.kind === 'line' ? e.style : FALLBACK[key]
}

/** 點的圈（同一組顏色、粗細、線型；casing 畫在下層當襯底） */
export function outlineCircleStyles(s: LineStyle, radius: number): Style[] {
  const width = s.strokeWidth ?? 1
  const top = new Style({ image: new Circle({ radius, stroke: new Stroke({ color: s.stroke, width, lineDash: lineDash(s.dash, width) }) }) })
  if (!s.casing) return [top]
  return [new Style({ image: new Circle({ radius, stroke: new Stroke({ color: s.casing.color, width: s.casing.width ?? width + 2 }) }) }), top]
}

/** 外框圖層的樣式函式：依 feature 的 part 屬性（self／child）與幾何種類；線、面只畫線不填色；地標點畫放大的圖示 */
export function createOutlineStyle(config: MapStyleConfig) {
  const cache = new Map<string, Style[]>()
  const icons = config.icons ?? {}
  return (feature: FeatureLike): Style[] => {
    const part: OutlinePart = feature.get('part') === 'child' ? 'child' : 'self'
    const isPoint = feature.getGeometry()?.getType().includes('Point') ?? false
    const styleKey = isPoint ? String(feature.get('style_key') ?? '') : ''
    const symbol = styleKey ? config.styles[styleKey] : undefined
    const featured = feature.get('is_featured') === true
    const key = `${part}:${isPoint ? 'pt' : 'shape'}:${symbol?.kind === 'symbol' ? `${styleKey}:${featured ? 1 : 0}` : ''}`
    let st = cache.get(key)
    if (!st) {
      const s = outlineLineStyle(config, part)
      if (symbol?.kind === 'symbol') {
        const p = outlineLineStyle(config, part, true)
        const em = { scale: ICON_SCALE[part], outline: p.stroke, width: p.strokeWidth ?? 2 }
        st = [new Style({ image: symbolImage(symbol.style, featured, icons, em) })]
      } else {
        st = isPoint ? outlineCircleStyles(s, RADIUS[part]) : shapeStyles({ ...s, fill: undefined, fillOpacity: undefined })
      }
      cache.set(key, st)
    }
    return st
  }
}

/**
 * 地圖上已有的幾何（地圖坐標）做成外框：編輯頁滑過重疊清單時，後端沒有外框（歇業、已消失的圖徵地圖上看不到）就畫它自己的形狀。
 * 點沒有樣式代碼，畫圈
 */
export function geometryOutline(id: number, geom: Geometry): Outline {
  const g = new GeoJSON().writeGeometryObject(geom, { dataProjection: 'EPSG:4326', featureProjection: 'EPSG:3857', decimals: 7 })
  return { id, shapes: [{ part: 'self', id, role: 'shape', geom: g as Outline['shapes'][number]['geom'] }] }
}

/** 外框 → OpenLayers 的 Feature（地圖坐標 EPSG:3857）；子圖徵在前、自己在後（自己畫在上面），同一部分裡點在線、面之後（圖示不被外框壓住） */
export function outlineFeatures(o: Outline): Feature<Geometry>[] {
  const fmt = new GeoJSON({ dataProjection: 'EPSG:4326', featureProjection: 'EPSG:3857' })
  const order = (s: Outline['shapes'][number]) => (s.part === 'child' ? 0 : 2) + (s.geom.type.includes('Point') ? 1 : 0)
  return [...o.shapes]
    .sort((a, b) => order(a) - order(b))
    .map((s) => {
      const f = new Feature(fmt.readGeometry(s.geom) ?? undefined)
      f.setProperties({ part: s.part, featureId: s.id, role: s.role })
      // 與圖磚同名的屬性，樣式函式照地圖上的圖示畫
      if (s.styleKey) f.setProperties({ style_key: s.styleKey, is_featured: s.featured === true })
      return f
    })
}
