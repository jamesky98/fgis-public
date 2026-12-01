// 篩選工具第二期：地圖只顯示符合的（0092；決策紀錄第 37 條「第二期」，使用者 2026-11-15 決定）。
// 圖磚只帶分類與少數屬性：每次移動地圖向後端要畫面內符合的圖徵編號（api.filter_in_view），
// 不符合的淡化（灰、半透明、不畫名稱，點得到）；條件有分類時只判斷那些主要分類的圖徵，其他圖層照常；
// 符合的在代表點畫小圓點（還沒到出現級的也看得到）。
import { locale, t } from '@/shared/i18n'
import { Fill, Stroke, Style, Circle as CircleStyle } from 'ol/style'
import type { FeatureLike } from 'ol/Feature'
import type { FilterQuery } from './filter'

/** 送出的條件：清單的條件，不帶 view、page */
export type FilterCond = Omit<FilterQuery, 'view' | 'page'>
export type Bbox = [number, number, number, number]
export type InViewResult = { count: number; truncated: boolean; ids: number[] | null; points: number[] | null; pointsTruncated: boolean }

/**
 * 地圖上目前的比對結果。ids＝null：符合的太多（超過 20,000 筆），不淡化；mains＝null：所有圖徵都判斷。
 * points：小圓點（超過 5,000 個時空的，pointsTruncated）
 */
export type MapMatch = {
  ids: ReadonlySet<number> | null
  mains: ReadonlySet<string> | null
  points: { id: number; lon: number; lat: number }[]
  count: number
  truncated: boolean
  pointsTruncated: boolean
}

export const condOf = (q: FilterQuery): FilterCond => {
  const { view: _v, page: _p, ...c } = q
  void _v
  void _p
  return c
}

/**
 * 條件涉及哪些主要分類（分類代碼的第一段）：分類條件、有屬性條件時的屬性分類。都沒有＝null（所有圖層都照條件）。
 * 使用者 2026-11-15：條件有分類時，條件沒涉及的圖層照常顯示
 */
export function filterMains(c: Pick<FilterCond, 'types' | 'attrType' | 'attrs'>): Set<string> | null {
  const codes = [...c.types, ...(c.attrType && c.attrs.length ? [c.attrType] : [])]
  return codes.length ? new Set(codes.map((x) => x.split('.')[0])) : null
}

/**
 * 圖徵編號：圖磚的建物、地標點是 feature id，主鍵 id＋geom_id 的圖層在屬性 id；
 * 編輯頁的圖層是一個一個形狀（id 是形狀編號），圖徵編號在 featureId（本機假後端實測抓到：符合的那筆也被淡化）
 */
export function featureIdOf(f: FeatureLike): number | null {
  const raw = f.get('featureId') ?? f.get('id') ?? f.getId()
  const n = raw == null ? NaN : Number(raw)
  return Number.isSafeInteger(n) ? n : null
}

/** 要不要淡化：有比對結果、編號清單沒有超過上限、圖徵的主要分類在條件裡，而且不在符合的清單裡 */
export function isDimmed(m: MapMatch | null, f: FeatureLike): boolean {
  if (!m || !m.ids) return false
  if (m.mains) {
    const tc = (f.get('type_code') ?? f.get('typeCode')) as string | undefined
    const main = tc?.split('.')[0]
    if (!main || !m.mains.has(main)) return false
  }
  const id = featureIdOf(f)
  return id !== null && !m.ids.has(id)
}

/** 淡化的樣式：依形狀的點線面，灰色半透明；不畫名稱。label＝只畫名稱的圖層（交通、水系的名稱）：什麼都不畫 */
const DIM_FILL = new Fill({ color: 'rgba(120, 120, 120, 0.12)' })
const DIM_STROKE = new Stroke({ color: 'rgba(120, 120, 120, 0.4)', width: 1 })
const DIM = {
  area: new Style({ fill: DIM_FILL, stroke: DIM_STROKE }),
  line: new Style({ stroke: new Stroke({ color: 'rgba(120, 120, 120, 0.4)', width: 1.5 }) }),
  point: new Style({ image: new CircleStyle({ radius: 3, fill: new Fill({ color: 'rgba(120, 120, 120, 0.45)' }) }) }),
}
export function dimStyle(f: FeatureLike, part: 'all' | 'shape' | 'label' = 'all'): Style[] {
  if (part === 'label') return []
  const t = f.getGeometry()?.getType() ?? ''
  return [t.endsWith('Point') ? DIM.point : t.endsWith('LineString') ? DIM.line : DIM.area]
}

/** 小圓點：符合的代表點（在地標點圖層底下：到了出現級，地標圖示蓋住它） */
export const MATCH_DOT_STYLE = new Style({
  image: new CircleStyle({ radius: 4, fill: new Fill({ color: '#d9480f' }), stroke: new Stroke({ color: '#ffffff', width: 1.5 }) }),
})

/** [編號, 經度, 緯度, …] → 小圓點 */
export function decodePoints(flat: number[] | null): MapMatch['points'] {
  const out: MapMatch['points'] = []
  if (!flat) return out
  for (let i = 0; i + 2 < flat.length; i += 3) out.push({ id: flat[i], lon: flat[i + 1], lat: flat[i + 2] })
  return out
}

/** 臺灣附近（後端只收這個範圍：經度 118～124、緯度 21～27） */
const LIMIT: Bbox = [118, 21, 124, 27]
/** 畫面範圍向四周各多取半個畫面（小幅移動、放大不用再問），夾在臺灣附近 */
export function fetchExtent(v: Bbox, pad = 0.5): Bbox {
  const dx = (v[2] - v[0]) * pad
  const dy = (v[3] - v[1]) * pad
  return [Math.max(v[0] - dx, LIMIT[0]), Math.max(v[1] - dy, LIMIT[1]), Math.min(v[2] + dx, LIMIT[2]), Math.min(v[3] + dy, LIMIT[3])]
}
export const clampBbox = (v: Bbox): Bbox => fetchExtent(v, 0)
export const containsBbox = (outer: Bbox, inner: Bbox) =>
  inner[0] >= outer[0] && inner[1] >= outer[1] && inner[2] <= outer[2] && inner[3] <= outer[3]

/** 後端一次最多給的編號、小圓點（0092 的 api.filter_in_view） */
export const ID_CAP = 20000
export const POINT_CAP = 5000

export type MapFilterState = { kind: 'off' } | { kind: 'loading' } | { kind: 'ok'; match: MapMatch } | { kind: 'error'; message: string }

/**
 * 控制器：set（條件換了、打開或關掉）、moved（地圖停下來）。
 * - 移出取過的範圍（或上次超過上限）才重新要；停 delay 毫秒才送（拖動地圖時不連發），晚回來的舊結果丟掉。
 * - 多取的範圍超過上限（編號或小圓點）時，改用剛好畫面的範圍再問一次（畫面內其實沒超過）。
 *   小圓點也算（對外網址登入實測抓到：z16 多取的範圍小圓點超過 5,000，放大到 z17 時取過的範圍包含畫面而沒有重問，
 *   說明一直寫「放大才會畫」卻永遠不畫）。
 * - 失敗時留著上一次的結果、顯示錯誤，下次移動再試。
 */
export function createMapFilter(deps: {
  fetch: (q: FilterCond & { bbox: Bbox }) => Promise<InViewResult>
  apply: (m: MapMatch | null) => void
  state: (s: MapFilterState) => void
  delay?: number
}) {
  let cond: FilterCond | null = null
  let mains: Set<string> | null = null
  let fetched: { extent: Bbox; exact: boolean; truncated: boolean } | null = null
  // 上一次多取的範圍超過上限：下次直接用剛好畫面的範圍（不然每次移動都先白問一次）；畫面內少到四倍也不到上限時再改回多取
  let preferExact = false
  let seq = 0
  let timer: ReturnType<typeof setTimeout> | undefined
  const delay = deps.delay ?? 300

  async function load(view: Bbox, s: number) {
    if (!cond) return
    let exact = preferExact
    let extent = exact ? clampBbox(view) : fetchExtent(view)
    try {
      let r = await deps.fetch({ ...cond, bbox: extent })
      if (s !== seq) return
      if ((r.truncated || r.pointsTruncated) && !exact) {   // 改壞開關（前端單元測試）：拿掉 || r.pointsTruncated
        extent = clampBbox(view)
        exact = true
        r = await deps.fetch({ ...cond, bbox: extent })
        if (s !== seq) return
      }
      // 多取的範圍小圓點被截掉時已經改成剛好畫面，剛好畫面的結果任何移動都重問（放大也會）
      fetched = { extent, exact, truncated: r.truncated }
      // 畫面內的四倍（多取的範圍）會超過上限：下次直接用剛好畫面
      preferExact = exact && (r.truncated || r.count * 4 > ID_CAP || r.count * 4 > POINT_CAP)   // 改壞開關：拿掉 || r.count * 4 > POINT_CAP
      const match: MapMatch = {
        ids: r.truncated || !r.ids ? null : new Set(r.ids), mains, points: decodePoints(r.points),
        count: r.count, truncated: r.truncated, pointsTruncated: r.pointsTruncated,
      }
      deps.apply(match)
      deps.state({ kind: 'ok', match })
    } catch (e) {
      if (s !== seq) return
      fetched = null
      deps.state({ kind: 'error', message: e instanceof Error ? e.message : String(e) })
    }
  }
  function schedule(view: Bbox, wait: number) {
    clearTimeout(timer)
    const s = ++seq
    deps.state({ kind: 'loading' })
    timer = setTimeout(() => void load(view, s), wait)
  }

  return {
    /** 條件換了（null＝關掉「只顯示符合的」）；view＝目前畫面 */
    set(c: FilterCond | null, view: Bbox | undefined) {
      cond = c
      mains = c ? filterMains(c) : null
      fetched = null
      preferExact = false
      if (!c) {
        clearTimeout(timer)
        seq++
        deps.apply(null)
        deps.state({ kind: 'off' })
        return
      }
      if (view) schedule(view, 0)
    },
    /** 地圖停下來：移出取過的範圍才重新要 */
    moved(view: Bbox | undefined) {
      if (!cond || !view) return
      if (fetched && !fetched.truncated && !fetched.exact && containsBbox(fetched.extent, view)) return
      schedule(view, delay)
    },
    dispose() {
      clearTimeout(timer)
      seq++
    },
  }
}

/** 地圖上「篩選中」的說明 */
export function mapFilterText(s: MapFilterState): string {
  switch (s.kind) {
    case 'off': return ''
    case 'loading': return t('filterMap.loading')
    case 'error': return t('filterMap.error', { message: s.message })
    case 'ok':
      if (s.match.truncated) return t('filterMap.truncated')
      if (s.match.pointsTruncated) return t('filterMap.pointsTruncated', { n: s.match.count.toLocaleString(locale()) })
      return t('filterMap.count', { n: s.match.count.toLocaleString(locale()) })
  }
}
