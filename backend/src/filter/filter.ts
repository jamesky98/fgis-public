// 篩選工具：第一期依條件列出清單、第二期地圖只顯示符合的（開發期程第 10 項的 22-5；決策紀錄第 37 條，使用者 2026-11-13、11-15 決定）。
// 條件的組合、權限（訪客不能用屬性、只有編輯者能篩狀態）、排序（地圖範圍內的排前面）都在資料庫（0091 api.filter_features；
// 0092 條件抽成 api.filter_where、畫面內符合的 api.filter_in_view）；這裡只檢查輸入格式、依登入身分決定角色，並把資料庫擋下的訊息轉成 422。
import type pg from 'pg'
import { scopedQuery, type SensScope } from '../sensScope.js'

/** guest：瀏覽頁沒登入；viewer：瀏覽頁登入（檢視者以上）；editor：編輯頁 */
export type FilterRole = 'guest' | 'viewer' | 'editor'

/** 一個屬性條件：依欄位型別用其中一組（文字 contains、數字 min／max、日期 from／to、是否 value、代碼 values） */
export type FilterAttr = {
  id: number
  contains?: string
  min?: number
  max?: number
  from?: string
  to?: string
  value?: boolean
  values?: string[]
}

export type FilterQuery = {
  types: string[]
  towns: string[]
  villages: string[]
  statuses: string[]
  /** 交通的層級（feature.attrs.level；空＝地面） */
  levels: string[]
  attrType: string | null
  attrs: FilterAttr[]
  /** 按［篩選］時的地圖範圍與中心（經緯度）：範圍內的排前面 */
  view: { bbox: [number, number, number, number]; center: [number, number] } | null
  page: number
}

export type FilterItem = {
  id: number; name: string | null; status: string; statusName: string | null; typeCode: string; typeName: string | null
  townName: string | null; villageName: string | null; lon: number | null; lat: number | null; inView: boolean
  /** 查詢用的圖層與形狀（同搜尋；地圖上沒有的是 null） */
  layer: string | null; geomId: number | null
}
export type FilterResult = { total: number; page: number; perPage: number; items: FilterItem[] }
export type FilterOptions = {
  types: { code: string; name: string; parent: string | null }[]
  towns: { code: string; name: string; villages: { code: string; name: string | null }[] }[]
  /** 只給編輯者 */
  statuses: { code: string; name: string }[] | null
}

/** 畫面內符合的（第二期，0092）：條件同清單，範圍換成目前畫面（經緯度 [西, 南, 東, 北]） */
export type FilterInViewQuery = Omit<FilterQuery, 'view' | 'page'> & { bbox: [number, number, number, number] }
/**
 * count：畫面內符合的筆數（超過上限時是上限＋1）；truncated：超過編號上限（20,000），ids、points 都是 null。
 * points：代表點在畫面內的 [編號, 經度, 緯度, …]（攤平）；超過小圓點上限（5,000）時 null 且 pointsTruncated
 */
export type FilterInViewResult = { count: number; truncated: boolean; ids: number[] | null; points: number[] | null; pointsTruncated: boolean }

/** 行政區名稱（0114）：代碼 → 中文名稱（縣市 5 碼、鄉鎮市區 8 碼、村里 11 碼）；查詢面板顯示名稱用 */
export type PlaceNames = { counties: Record<string, string>; towns: Record<string, string>; villages: Record<string, string> }

export interface FilterRepo {
  options(role: FilterRole, scope?: SensScope): Promise<FilterOptions>
  /** 行政區名稱（0114；訪客也可以讀） */
  places(): Promise<PlaceNames>
  // scope：all＝有進階檢視（view_r），看得到機敏圖徵與受限欄位（0118；sensScope.ts）
  filter(q: FilterQuery, role: FilterRole, scope?: SensScope): Promise<FilterResult>
  inView(q: FilterInViewQuery, role: FilterRole, scope?: SensScope): Promise<FilterInViewResult>
}

/** 資料庫擋下的條件（權限、欄位不在分類路徑上、沒填值） */
export class FilterError extends Error {
  constructor(message: string, readonly status: 400 | 401 | 422) {
    super(message)
  }
}

const TYPE_CODE = /^[A-Z0-9_]+(\.[A-Z0-9_]+)*$/
const LEVELS = new Set(['ground', 'elevated', 'underground'])
const DATE = /^\d{4}-\d{2}-\d{2}$/

function strList(v: unknown, re: RegExp, max: number, what: string): string[] | { error: string } {
  if (v === undefined || v === null) return []
  if (!Array.isArray(v) || v.length > max || !v.every((x) => typeof x === 'string' && re.test(x))) return { error: `${what}格式不正確` }
  return [...new Set(v as string[])]
}
const okLon = (n: unknown) => typeof n === 'number' && n >= 118 && n <= 124
const okLat = (n: unknown) => typeof n === 'number' && n >= 21 && n <= 27
const num = (v: unknown) => (typeof v === 'number' && Number.isFinite(v) ? v : undefined)

/** 檢查篩選條件的格式；角色的限制（訪客不能用屬性、只有編輯者能篩狀態）也先擋一次 */
export function parseFilterQuery(b: Record<string, unknown>, role: FilterRole): FilterQuery | { error: string; status: 400 | 401 } {
  const lists = {
    types: strList(b.types, TYPE_CODE, 200, '分類'),
    towns: strList(b.towns, /^\d{8}$/, 50, '鄉鎮市區'),
    villages: strList(b.villages, /^\d{11}$/, 500, '村里'),
    statuses: strList(b.statuses, /^[a-z_]{1,30}$/, 20, '狀態'),
    levels: strList(b.levels, /^[a-z]+$/, 3, '層級'),
  }
  for (const v of Object.values(lists)) if ('error' in v) return { error: v.error, status: 400 }
  const l = lists as { [K in keyof typeof lists]: string[] }
  if (l.levels.some((x) => !LEVELS.has(x))) return { error: '層級只能是地面、高架、地下', status: 400 }
  const attrType = b.attrType === undefined || b.attrType === null || b.attrType === '' ? null : b.attrType
  if (attrType !== null && (typeof attrType !== 'string' || !TYPE_CODE.test(attrType))) return { error: '屬性的分類格式不正確', status: 400 }
  const rawAttrs = b.attrs ?? []
  if (!Array.isArray(rawAttrs) || rawAttrs.length > 20) return { error: '屬性條件格式不正確', status: 400 }
  const attrs: FilterAttr[] = []
  for (const a of rawAttrs as Record<string, unknown>[]) {
    if (typeof a !== 'object' || a === null || !Number.isSafeInteger(a.id) || (a.id as number) <= 0) return { error: '屬性欄位編號不正確', status: 400 }
    const x: FilterAttr = { id: a.id as number }
    if (a.contains !== undefined) {
      if (typeof a.contains !== 'string' || [...a.contains].length > 100) return { error: '文字條件最多 100 個字', status: 400 }
      x.contains = a.contains.trim()
    }
    for (const k of ['min', 'max'] as const) {
      if (a[k] === undefined || a[k] === null) continue
      const n = num(a[k])
      if (n === undefined) return { error: '數字條件要是數字', status: 400 }
      x[k] = n
    }
    for (const k of ['from', 'to'] as const) {
      if (a[k] === undefined || a[k] === null || a[k] === '') continue
      if (typeof a[k] !== 'string' || !DATE.test(a[k] as string)) return { error: '日期條件格式是 YYYY-MM-DD', status: 400 }
      x[k] = a[k] as string
    }
    if (a.value !== undefined) {
      if (typeof a.value !== 'boolean') return { error: '是否條件要是 true 或 false', status: 400 }
      x.value = a.value
    }
    if (a.values !== undefined) {
      if (!Array.isArray(a.values) || a.values.length > 50 || !a.values.every((v) => typeof v === 'string' && v.length <= 50)) {
        return { error: '代碼條件格式不正確', status: 400 }
      }
      x.values = a.values as string[]
    }
    attrs.push(x)
  }
  let view: FilterQuery['view'] = null
  if (b.view !== undefined && b.view !== null) {
    const v = b.view as { bbox?: unknown; center?: unknown }
    const bb = v.bbox, c = v.center
    if (!Array.isArray(bb) || bb.length !== 4 || !okLon(bb[0]) || !okLat(bb[1]) || !okLon(bb[2]) || !okLat(bb[3])
        || !Array.isArray(c) || c.length !== 2 || !okLon(c[0]) || !okLat(c[1])) {
      return { error: '地圖範圍格式不正確', status: 400 }
    }
    view = { bbox: bb as [number, number, number, number], center: c as [number, number] }
  }
  const page = b.page === undefined ? 1 : b.page
  if (!Number.isSafeInteger(page) || (page as number) < 1 || (page as number) > 2000) return { error: '頁數要是 1～2000 的整數', status: 400 }
  if (role === 'guest' && (attrs.length || l.levels.length)) return { error: '登入後才能用屬性條件', status: 401 }
  if (role !== 'editor' && l.statuses.length) return { error: '狀態只能在編輯頁篩選', status: 400 }
  if (attrs.length && !attrType) return { error: '屬性條件要先選一個分類', status: 400 }
  return { ...l, attrType: attrType as string | null, attrs, view, page: page as number }
}

/** 畫面內符合的：條件照清單檢查（parseFilterQuery），另外要有畫面範圍 */
export function parseFilterInView(b: Record<string, unknown>, role: FilterRole): FilterInViewQuery | { error: string; status: 400 | 401 } {
  const q = parseFilterQuery({ ...b, view: undefined, page: undefined }, role)
  if ('error' in q) return q
  const bb = b.bbox
  if (!Array.isArray(bb) || bb.length !== 4 || !okLon(bb[0]) || !okLat(bb[1]) || !okLon(bb[2]) || !okLat(bb[3]) || bb[0] >= bb[2] || bb[1] >= bb[3]) {
    return { error: '地圖範圍格式不正確', status: 400 }
  }
  return { types: q.types, towns: q.towns, villages: q.villages, statuses: q.statuses, levels: q.levels, attrType: q.attrType, attrs: q.attrs,
    bbox: bb as [number, number, number, number] }
}

/** 資料庫擋下的條件（P0001）與值的格式（22P02 數字、22007／22008 日期）回 422、逾時回 422，其他照舊丟（500） */
function dbError(e: unknown): unknown {
  const err = e as { code?: string; message?: string }
  if (err.code === 'P0001' || err.code === '22P02' || err.code === '22007' || err.code === '22008') {
    return new FilterError(err.message ?? '篩選條件不正確', 422)
  }
  if (err.code === '57014') return new FilterError('篩選太久沒有結果（超過 3 秒）：請多加條件縮小範圍', 422)
  return e
}

export class PgFilterRepo implements FilterRepo {
  constructor(private readonly pool: pg.Pool) {}

  async options(role: FilterRole, scope?: SensScope): Promise<FilterOptions> {
    const { rows } = await scopedQuery(this.pool, scope, 'SELECT api.filter_options($1) AS o', [role])
    return rows[0].o as FilterOptions
  }

  async places(): Promise<PlaceNames> {
    const { rows } = await this.pool.query('SELECT api.place_names() AS p')
    return rows[0].p as PlaceNames
  }

  async filter(q: FilterQuery, role: FilterRole, scope?: SensScope): Promise<FilterResult> {
    try {
      const { rows } = await scopedQuery(this.pool, scope, 'SELECT api.filter_features($1::jsonb, $2) AS r', [JSON.stringify(q), role])
      const r = rows[0].r as FilterResult
      return {
        ...r, total: Number(r.total),
        items: r.items.map((i) => ({ ...i, id: Number(i.id), geomId: i.geomId == null ? null : Number(i.geomId) })),
      }
    } catch (e) {
      throw dbError(e)
    }
  }

  async inView(q: FilterInViewQuery, role: FilterRole, scope?: SensScope): Promise<FilterInViewResult> {
    try {
      const { rows } = await scopedQuery(this.pool, scope, 'SELECT api.filter_in_view($1::jsonb, $2) AS r', [JSON.stringify(q), role])
      const r = rows[0].r as FilterInViewResult
      return { ...r, count: Number(r.count) }
    } catch (e) {
      throw dbError(e)
    }
  }
}
