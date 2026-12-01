// 地圖上的資料來源標示（0128；決策紀錄第 47 條決定二第 2 點）。
// 後端 /api/attribution 依資料算出每個圖磚來源用到哪些資料來源（tile_*；後台新增的圖層是 extra:<圖層代碼>），
// 這裡把它設成各圖磚來源的 attributions：OpenLayers 的 Attribution 控制項只列出顯示中的圖層的來源，關掉圖層就不列。
// OSM 照它的標示指引連到授權頁；政府資料寫提供機關、連到「關於」頁的資料來源（完整的顯名聲明在那裡）。
// 地圖左下的「fGIS・關於・原始碼」是另一個固定的控制項（AGPL 第 7 條的附加條件：畫面上的標示與原始碼連結要保留）。
import Control from 'ol/control/Control'
import type VectorTileLayer from 'ol/layer/VectorTile'
import type VectorTileSource from 'ol/source/VectorTile'
import { englishNames, t } from '@/shared/i18n'

export type AttributionSource = {
  code: string
  title: string
  titleEn: string | null
  version: string | null
  url: string | null
  provider: string
  providerEn: string
  year: number | null
  license: string
  label: string
  labelEn: string
}
export type SiteInfo = { operator: string | null; contact: string | null; sourceUrl: string | null }
export type Attribution = { sources: AttributionSource[]; layers: Record<string, string[]>; site: SiteInfo }

export const OSM_COPYRIGHT_URL = 'https://www.openstreetmap.org/copyright'
export const ABOUT_URL = '/about/'

let loading: Promise<Attribution | null> | null = null
/** 讀一次（三個頁面共用）；失敗回 null（地圖照常，只是沒有自家圖層的來源） */
export function loadAttribution(f: typeof fetch = (...a) => fetch(...a)): Promise<Attribution | null> {
  loading ??= f('/api/attribution', { credentials: 'same-origin' })
    .then((r) => (r.ok ? (r.json() as Promise<Attribution>) : null))
    .catch(() => null)
  return loading
}
export function resetAttributionForTest() {
  loading = null
}

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!)

/** 一個資料來源在地圖上的那一段（HTML）：ODbL 連到 OSM 的授權頁，其他連到「關於」頁的資料來源 */
export function sourceHtml(s: AttributionSource, english: boolean): string {
  const href = s.license === 'ODbL-1.0' ? OSM_COPYRIGHT_URL : `${ABOUT_URL}#sources`
  return `<a href="${esc(href)}" target="_blank" rel="noopener">${esc(english ? s.labelEn : s.label)}</a>`
}

/** 幾個圖磚來源用到的資料來源（去重、依代碼排序）→ 地圖上的文字。同一段文字只列一次（OpenLayers 也會去重） */
export function attributionHtml(keys: readonly string[], a: Pick<Attribution, 'sources' | 'layers'>, english: boolean): string[] {
  const codes = [...new Set(keys.flatMap((k) => a.layers[k] ?? []))].sort()
  const byCode = new Map(a.sources.map((s) => [s.code, s]))
  return [...new Set(codes.map((c) => byCode.get(c)).filter((s): s is AttributionSource => !!s).map((s) => sourceHtml(s, english)))]
}

/** 圖磚來源的網址 → 圖磚函式名稱（/tiles/tile_building/{z}/{x}/{y} → tile_building） */
export function tileFunctionOf(url: string | undefined): string | null {
  return url?.match(/\/tiles\/(tile_[a-z0-9_]+)\//)?.[1] ?? null
}

/**
 * 把來源設到每個圖磚來源上。後台新增的圖層共用一個來源（tile_extra）：依目前顯示中的那幾個圖層算
 * （attributions 給函式，每次重畫時 OpenLayers 會問）
 */
export function applyAttribution(layers: Iterable<VectorTileLayer>, a: Attribution, english = englishNames()): void {
  const bySource = new Map<VectorTileSource, VectorTileLayer[]>()
  for (const l of layers) {
    const s = l.getSource()
    if (!s) continue
    bySource.set(s, [...(bySource.get(s) ?? []), l])
  }
  for (const [s, ls] of bySource) {
    const fn = tileFunctionOf(s.getUrls()?.[0])
    if (!fn) continue
    if (fn === 'tile_extra') {
      s.setAttributions(() =>
        attributionHtml(ls.filter((l) => l.getVisible()).map((l) => `extra:${String(l.get('extraCode'))}`), a, english))
    } else {
      s.setAttributions(attributionHtml([fn], a, english))
    }
  }
}

/** 地圖左下角固定的「fGIS・關於・原始碼」（原始碼網址沒設定時不列那一項） */
export class FgisMarkControl extends Control {
  private readonly box: HTMLDivElement
  private readonly src: HTMLAnchorElement
  private readonly srcSep: HTMLSpanElement

  constructor() {
    const el = document.createElement('div')
    el.className = 'fgis-mark ol-unselectable ol-control'
    super({ element: el })
    this.box = el
    const about = document.createElement('a')
    about.href = ABOUT_URL
    about.target = '_blank'
    about.rel = 'noopener'
    about.textContent = t('about.mark')
    about.dataset.testid = 'fgis-mark-about'
    this.srcSep = document.createElement('span')
    this.srcSep.textContent = t('common.sep')
    this.src = document.createElement('a')
    this.src.target = '_blank'
    this.src.rel = 'noopener'
    this.src.textContent = t('about.sourceCode')
    this.src.dataset.testid = 'fgis-mark-source'
    el.append(about)
    this.setSourceUrl(null)
  }

  setSourceUrl(url: string | null) {
    if (url) {
      this.src.href = url
      if (this.src.parentNode !== this.box) this.box.append(this.srcSep, this.src)
    } else {
      this.srcSep.remove()
      this.src.remove()
    }
  }
}
