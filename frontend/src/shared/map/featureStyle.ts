// style_key → OpenLayers Style。
// 「出不出現、標不標名稱」由資料庫決定（圖磚裡有沒有這個圖徵、有沒有 label 屬性），前端不再判斷比例尺。
// 0048（決策紀錄第 19 條 2026-10-23 補充、第 23 條）：線型、填充透明度、下層寬線（雙線）、流向箭頭、上傳的 SVG 圖示與圖示外框色。
import { Circle, Fill, Icon, RegularShape, Stroke, Style, Text } from 'ol/style'
import type { FeatureLike } from 'ol/Feature'
import type { ArrowStyle, DashKind, MapStyleConfig, FillStyle, LineStyle, SymbolStyle } from './mapStyle'
import { composeIconSvg, iconDataUrl } from './svgIcon'

const FONT_FAMILY = '"Microsoft JhengHei", "Noto Sans TC", "PingFang TC", sans-serif'
/** 名稱外框（halo）寬度 */
const HALO_WIDTH = 3

// 樣式表裡找不到 style_key 時用的樣式：刻意醒目（洋紅），一眼看得出「這個 style_key 沒設定」，不會默默畫成看不見
export const MISSING_COLOR = '#ff00ff'

/** #rrggbb 加上不透明度（0～1）→ OpenLayers 的 [r, g, b, a]；不透明時照原本的字串 */
export function withOpacity(hex: string, opacity: number | undefined): string | number[] {
  if (opacity === undefined || opacity >= 1 || !/^#[0-9a-fA-F]{6}$/.test(hex)) return hex
  const n = parseInt(hex.slice(1), 16)
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255, Math.max(0, opacity)]
}

/**
 * 線型（0048；使用者：實線、虛線、點線、一長一短）的 lineDash，跟著線寬放大（細線、粗線看起來比例一樣）。
 * 點線是長度 0 的段配圓頭：每一段畫成一個圓點
 */
export function lineDash(dash: DashKind | undefined, width: number): number[] | undefined {
  const w = Math.max(1, width)
  switch (dash) {
    case 'dash': return [5 * w, 3 * w]
    case 'dot': return [0, 2.5 * w]
    case 'dashdot': return [8 * w, 3 * w, 0, 3 * w]
    default: return undefined
  }
}

/** 面、線的樣式；有下層寬線（casing）時回兩層，下層先畫（第 23 條：中心線＝下層白實線＋上層細虛線） */
export function shapeStyles(s: FillStyle | LineStyle): Style[] {
  const width = s.strokeWidth ?? 1
  const round = s.dash === 'dot' || s.dash === 'dashdot'
  const top = new Style({
    fill: s.fill ? new Fill({ color: withOpacity(s.fill, s.fillOpacity) }) : undefined,
    stroke: s.stroke ? new Stroke({ color: s.stroke, width, lineDash: lineDash(s.dash, width), lineCap: round ? 'round' : 'butt' }) : undefined,
  })
  if (!s.casing) return [top]
  return [new Style({ stroke: new Stroke({ color: s.casing.color, width: s.casing.width ?? width + 2 }) }), top]
}

/**
 * 流向箭頭（0048；決策紀錄第 23 條「畫法」）：OpenLayers 的沿線文字，箭頭字元沿線重複、往旁邊偏移。
 * 字元用 ➝（使用者 2026-10-24 指定；原本是 ›）；
 * 不為了讓字正立而翻轉（keepUpright: false），箭頭才一直指向畫線方向；外框（halo）讓箭頭在水域面上也看得清楚
 */
export function arrowText(a: ArrowStyle): Text {
  return new Text({
    text: '➝',
    placement: 'line',
    repeat: a.spacing ?? 120,
    offsetY: a.offset ?? 0,
    keepUpright: false,
    font: `bold ${a.size ?? 14}px ${FONT_FAMILY}`,
    fill: new Fill({ color: a.color }),
    stroke: a.halo ? new Stroke({ color: a.halo, width: 3 }) : undefined,
    overflow: true,
  })
}

/** 圖示半徑（px）；名稱的位置依它計算，見 labelOffsetY。size（0048）是圖示的邊長；上傳的圖示沒設時邊長 20 */
export function iconRadius(icon: string, featured: boolean, size?: number): number {
  const scale = featured ? 1.5 : 1
  if (size) return (size / 2) * scale
  if (icon.startsWith('svg:')) return 10 * scale
  return (icon === 'star' ? 7 : icon === 'building' ? 6 : 4) * scale
}

/**
 * 點的名稱放在圖示上方：文字以下緣對齊（textBaseline: bottom），下緣離圖示上緣「外框寬＋3 px」，不蓋住自己的圖示。
 * （圖示曾設為名稱的障礙物，名稱只要壓到自己的圖示就會被藏掉；現已改為不參與避讓，但仍保持這個間距。）
 * 2026-10-08 瀏覽器實測（踩過的坑第七節）：
 *   - 固定 -14 px、「半徑＋字級一半＋3」：z15 的名稱全部消失（文字框含行高，比字級高）
 *   - 以下緣對齊、離圖示 3 px：仍全部消失——OpenLayers 計算避讓範圍時把外框寬整個加在文字框外
 *   - 再上移 2 px 起名稱就出現；取外框寬＋3 px
 */
export function labelOffsetY(radius: number): number {
  return -(radius + HALO_WIDTH + 3)
}

/** 選到時的凸顯（0067，使用者 2026-11-01）：圖示放大 scale 倍，外框（下層）換成 outline 色、寬 width px */
export type SymbolEmphasis = { scale: number; outline: string; width: number }

export function symbolImage(s: SymbolStyle, featured: boolean, icons: Record<string, string>, em?: SymbolEmphasis) {
  const fill = new Fill({ color: s.color })
  // 外框：樣式的 outline（0048，圖示外框色），沒設是白色；精選地標的外框加粗，和一般地標區分（is_featured，決策紀錄第 12 條）
  const outline = em?.outline ?? s.outline ?? '#ffffff'
  const stroke = new Stroke({ color: outline, width: em?.width ?? (featured ? 2 : 1) })
  // 圖示一律畫出，而且不參與避讓（none）：
  //   - 預設的 declutter 會把重疊的圖示也藏掉，密集處看起來像資料少了；
  //   - 當障礙物（obstacle）則會擋住別人的名稱：2026-10-08 瀏覽器實測 z14（一張圖磚 100 多個點）名稱全部消失，
  //     只畫名稱時則有。名稱可能壓到旁邊的圖示，但重要地標的名稱一定看得到（精選、sort_key 小的先畫先保留）。
  const declutterMode = 'none' as const
  const radius = iconRadius(s.icon, featured, s.size) * (em?.scale ?? 1)
  if (s.icon.startsWith('svg:')) {
    // 上傳的圖示（0048）：找不到或格式不對時畫成醒目的洋紅圓點（同找不到樣式），不要靜靜消失
    const px = Math.round(radius * 2)
    const svg = icons[s.icon.slice(4)]
    const composed = svg ? composeIconSvg(svg, { color: s.color, outline, px, outlinePx: em?.width ?? (featured ? 2 : 1.5) }) : null
    if (!composed) return new Circle({ radius: 5, fill: new Fill({ color: MISSING_COLOR }), declutterMode })
    // 組出來的 SVG 自己帶 width、height（＝px），圖片的原始大小就是要畫的大小，不必再給 Icon 縮放
    return new Icon({ src: iconDataUrl(composed), declutterMode })
  }
  switch (s.icon) {
    case 'star':
      return new RegularShape({ points: 5, radius, radius2: radius * (3 / 7), fill, stroke, declutterMode })
    case 'building':
      return new RegularShape({ points: 4, radius, angle: Math.PI / 4, fill, stroke, declutterMode })
    default:
      return new Circle({ radius, fill, stroke, declutterMode })
  }
}

function labelText(label: string, s: SymbolStyle | undefined, opts: { point: boolean; featured: boolean }): Text {
  const t = s?.text
  const size = (t?.size ?? 12) + (opts.featured ? 1 : 0)
  return new Text({
    text: label,
    font: `${opts.featured ? 'bold ' : ''}${size}px ${FONT_FAMILY}`,
    fill: new Fill({ color: t?.color ?? '#1f2933' }),
    stroke: new Stroke({ color: t?.halo ?? '#ffffff', width: HALO_WIDTH }),
    offsetY: opts.point ? labelOffsetY(iconRadius(s?.icon ?? 'dot', opts.featured, s?.size)) : 0,
    textBaseline: opts.point ? 'bottom' : 'middle',
    overflow: false,
  })
}

/**
 * 圖徵要標的名稱（0107；決策紀錄第 40 條「已定」第 4 點）：圖磚帶 label（主要名稱）與 label_en（英文名稱）。
 * 英文介面標英文名稱、沒有用主要名稱；其他語言標主要名稱、沒有用英文名稱。避讓（declutter）就照畫出來的這一個算
 */
export function pickLabel(feature: FeatureLike, english: boolean): string | undefined {
  const ok = (v: unknown): v is string => typeof v === 'string' && v !== ''
  const main = feature.get('label')
  const en = feature.get('label_en')
  if (english) return ok(en) ? en : ok(main) ? main : undefined
  return ok(main) ? main : ok(en) ? en : undefined
}

/**
 * 依樣式表建立圖層的 style function；同一 style_key（與精選與否、點或線面）的幾何樣式只建一次。
 * part（0049，第 23 條）：shape＝只畫形狀不標名稱（中心線圖層）、label＝只標名稱（名稱圖層，與中心線共用圖磚）；沒給＝都畫
 */
export function createStyleFunction(config: MapStyleConfig, opts: { part?: 'shape' | 'label'; english?: boolean } = {}) {
  const shapeCache = new Map<string, Style[]>()
  const icons = config.icons ?? {}

  return (feature: FeatureLike): Style[] => {
    const key = String(feature.get('style_key') ?? '')
    const featured = feature.get('is_featured') === true
    const label = pickLabel(feature, opts.english === true)
    const entry = config.styles[key]
    const geomType = feature.getGeometry()?.getType()
    const isPoint = geomType === 'Point' || geomType === 'MultiPoint'
    const isLine = geomType === 'LineString' || geomType === 'MultiLineString'
    // 0072：面的名稱另外送一個點（label_only；面跨好幾張圖磚時名稱不重複，名稱級可以早於形狀級）：只標名稱、置中、不畫圖示
    if (feature.get('label_only') === true) {
      if (opts.part === 'shape' || typeof label !== 'string' || label === '') return []
      return [new Style({ text: labelText(label, entry?.kind === 'symbol' ? entry.style : undefined, { point: false, featured }) })]
    }

    const cacheKey = `${key}|${featured ? 1 : 0}|${isPoint ? 'p' : isLine ? 'l' : 'a'}`
    let shape = shapeCache.get(cacheKey)
    if (!shape) {
      if (!entry) {
        shape = [isPoint
          ? new Style({ image: new Circle({ radius: 5, fill: new Fill({ color: MISSING_COLOR }) }) })
          : new Style({ fill: new Fill({ color: MISSING_COLOR }), stroke: new Stroke({ color: MISSING_COLOR }) })]
      } else if (entry.kind === 'symbol') {
        shape = [new Style({ image: symbolImage(entry.style, featured, icons) })]
      } else {
        shape = shapeStyles(entry.style)
        // 流向箭頭只畫在線上（0048；第 23 條：水系中心線）
        if (entry.kind === 'line' && entry.style.arrow && isLine) shape = [...shape, new Style({ text: arrowText(entry.style.arrow) })]
      }
      shapeCache.set(cacheKey, shape)
    }

    const hasLabel = typeof label === 'string' && label !== ''
    if (opts.part === 'label') {
      if (!hasLabel) return []
    } else if (opts.part === 'shape' || !hasLabel) {
      return shape
    }
    const symbol = entry?.kind === 'symbol' ? entry.style : undefined
    const text = labelText(label, symbol, { point: isPoint, featured })
    // 線狀圖徵（道路、河川）的名稱沿線排（使用者決定，0032）
    if (isLine) text.setPlacement('line')
    return opts.part === 'label' ? [new Style({ text })] : [...shape, new Style({ text })]
  }
}

/** 地標點的繪製順序：精選先、再依 sort_key 由小到大。OpenLayers 的避讓（declutter）中，先畫的優先保留 */
export function landmarkRenderOrder(a: FeatureLike, b: FeatureLike): number {
  const fa = a.get('is_featured') === true ? 0 : 1
  const fb = b.get('is_featured') === true ? 0 : 1
  if (fa !== fb) return fa - fb
  return (Number(a.get('sort_key')) || 0) - (Number(b.get('sort_key')) || 0)
}
