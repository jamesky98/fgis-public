// 篩選工具第一期（0091，決策紀錄第 37 條）：瀏覽頁、編輯頁共用的資料、API 與條件組合。
// 條件之間是「而且」、同一個條件選好幾個是「或」；組合與排序（地圖範圍內的排前面）都在資料庫，這裡只把表單變成送出的條件。
import { dbName, placeName, serverText, t } from '@/shared/i18n'
import { localizeDef, type AttrDef } from '../attrs'
import type { Bbox, FilterCond, InViewResult } from './filterMap'

export type FilterType = { code: string; name: string; parent: string | null }
export type FilterTown = { code: string; name: string; villages: { code: string; name: string | null }[] }
export type FilterOptions = { types: FilterType[]; towns: FilterTown[]; statuses: { code: string; name: string }[] | null }

export type FilterAttr = { id: number; contains?: string; min?: number; max?: number; from?: string; to?: string; value?: boolean; values?: string[] }
export type FilterQuery = {
  types: string[]; towns: string[]; villages: string[]; statuses: string[]; levels: string[]
  attrType: string | null; attrs: FilterAttr[]
  view: { bbox: [number, number, number, number]; center: [number, number] } | null
  page: number
}
export type FilterItem = {
  id: number; name: string | null; status: string; statusName: string | null; typeCode: string; typeName: string | null
  townName: string | null; villageName: string | null; lon: number | null; lat: number | null; inView: boolean
  layer: string | null; geomId: number | null
}
export type FilterResult = { total: number; page: number; perPage: number; items: FilterItem[] }

/**
 * 表單上一個屬性欄位的輸入（空字串＝不限）。min、max 綁在 type="number" 的輸入框：Vue 的 v-model 會自動轉成數字，
 * 清空時又是 ''，所以兩種都可能（對外網址登入實測抓到：當字串 .trim() 丟例外，按［篩選］沒反應）
 */
export type AttrInput = { contains: string; min: string | number; max: string | number; from: string; to: string; value: '' | 'true' | 'false'; values: string[] }
export const emptyAttrInput = (): AttrInput => ({ contains: '', min: '', max: '', from: '', to: '', value: '', values: [] })

export type FilterForm = {
  types: string[]; towns: string[]; villages: string[]; statuses: string[]; levels: string[]
  attrType: string
  /** 鍵是欄位編號 */
  attrs: Record<string, AttrInput>
}
export const emptyFilterForm = (): FilterForm => ({ types: [], towns: [], villages: [], statuses: [], levels: [], attrType: '', attrs: {} })

export const LEVEL_NAMES: Record<string, string> = { ground: t('filter.level.ground'), elevated: t('filter.level.elevated'), underground: t('filter.level.underground') }

export class FilterApiError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

/** 表單 → 送出的條件。屬性欄位沒填的不送；數字填不出來的回錯誤（不送出） */
export function buildFilterQuery(f: FilterForm, defs: AttrDef[], view: FilterQuery['view'], page = 1): FilterQuery | { error: string } {
  const attrs: FilterAttr[] = []
  if (f.attrType) {
    for (const d of defs) {
      const a = f.attrs[String(d.id)]
      if (!a) continue
      if (d.dataType === 'text' && a.contains.trim()) attrs.push({ id: d.id, contains: a.contains.trim() })
      else if (d.dataType === 'number' || d.dataType === 'integer') {
        const x: FilterAttr = { id: d.id }
        for (const k of ['min', 'max'] as const) {
          const raw = String(a[k] ?? '').trim()
          if (raw === '') continue
          const n = Number(raw)
          if (!Number.isFinite(n)) return { error: t(k === 'min' ? 'filter.minNumber' : 'filter.maxNumber', { name: d.name }) }
          x[k] = n
        }
        if (x.min !== undefined || x.max !== undefined) attrs.push(x)
      } else if (d.dataType === 'date' && (a.from || a.to)) attrs.push({ id: d.id, ...(a.from ? { from: a.from } : {}), ...(a.to ? { to: a.to } : {}) })
      else if (d.dataType === 'bool' && a.value) attrs.push({ id: d.id, value: a.value === 'true' })
      else if (d.dataType === 'code' && a.values.length) attrs.push({ id: d.id, values: [...a.values] })
    }
  }
  return {
    types: [...f.types], towns: [...f.towns], villages: [...f.villages], statuses: [...f.statuses], levels: [...f.levels],
    attrType: attrs.length ? f.attrType : null, attrs, view, page,
  }
}

/** 分類樹 → 下拉選單的順序與縮排（上層在前；資料庫已依 sort_order 排） */
export function typeChoices(types: FilterType[]): { code: string; name: string; depth: number; path: string }[] {
  const byCode = new Map(types.map((t) => [t.code, t]))
  const kids = new Map<string | null, FilterType[]>()
  for (const t of types) {
    const p = t.parent && byCode.has(t.parent) ? t.parent : null
    kids.set(p, [...(kids.get(p) ?? []), t])
  }
  const out: { code: string; name: string; depth: number; path: string }[] = []
  const walk = (p: string | null, d: number, path: string[]) => {
    for (const t of kids.get(p) ?? []) {
      const pp = [...path, t.name]
      out.push({ code: t.code, name: t.name, depth: d, path: pp.join(' › ') })
      walk(t.code, d + 1, pp)
    }
  }
  walk(null, 0, [])
  return out
}

/** 清單一筆的說明：分類・行政區（編輯頁加狀態） */
export function itemSubtitle(i: FilterItem, withStatus: boolean): string {
  return [dbName('types', i.typeCode, i.typeName) ?? i.typeCode, placeName(i.townName, i.villageName),
    withStatus && i.status !== 'active' ? dbName('statuses', i.status, i.statusName) ?? i.status : '']
    .filter(Boolean).join(t('common.sep'))
}

/** 英文介面：選項（分類、鄉鎮市區、村里、狀態）的名稱換成英文（0109） */
export function localizeOptions(o: FilterOptions): FilterOptions {
  return {
    types: o.types.map((ty) => ({ ...ty, name: dbName('types', ty.code, ty.name) })),
    towns: o.towns.map((tw) => ({
      ...tw, name: dbName('towns', tw.code, tw.name), villages: tw.villages.map((v) => ({ ...v, name: dbName('villages', v.code, v.name) })),
    })),
    statuses: o.statuses ? o.statuses.map((s) => ({ ...s, name: dbName('statuses', s.code, s.name) })) : null,
  }
}

export function createFilterApi(edit: boolean, f: typeof fetch = (...a) => fetch(...a)) {
  async function call<T>(url: string, init: RequestInit = {}): Promise<T> {
    const res = await f(url, { credentials: 'same-origin', cache: 'no-store', ...init,
      headers: init.body ? { 'Content-Type': 'application/json' } : undefined })
    if (!res.ok) {
      let message = res.status === 429 ? t('filter.tooMany') : t('filter.failed', { status: res.status })
      try {
        message = serverText(((await res.json()) as { message?: string }).message ?? message)
      } catch {
        // 不是 JSON（nginx 的錯誤頁）
      }
      throw new FilterApiError(message, res.status)
    }
    return (await res.json()) as T
  }
  const pre = edit ? '/api/edit' : '/api'
  return {
    options: () => call<FilterOptions>(`${pre}/filter/options`).then(localizeOptions),
    filter: (q: FilterQuery) => call<FilterResult>(`${pre}/filter`, { method: 'POST', body: JSON.stringify(q) }),
    /** 畫面內符合的（第二期，0092）：地圖只顯示符合的 */
    inView: (q: FilterCond & { bbox: Bbox }) => call<InViewResult>(`${pre}/filter/in-view`, { method: 'POST', body: JSON.stringify(q) }),
    /** 分類路徑上的屬性欄位（瀏覽頁要登入；編輯頁用編輯的 API） */
    attrDefs: (code: string) => call<{ defs: AttrDef[] }>(`${pre}/types/${encodeURIComponent(code)}/attr-defs`).then((r) => r.defs.map(localizeDef)),
  }
}
