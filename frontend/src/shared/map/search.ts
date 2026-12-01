// 地圖搜尋（決策紀錄第 16 條）：後端 /api/search，訪客可用。比對、正規化（台／臺、全形）、排序都在資料庫。
// 結果的 layer／queryId（＋geomId）就是 GeoServer 的圖層與 feature：登入後可直接以 featureQuery 查完整屬性。
// 0041 起含交通、水系：線、面帶外接範圍（縮放到整條）。公路路線 0060 停用，不再回傳。
import { dbName, placeName, serverText, t } from '@/shared/i18n'
import type { QueryLayer } from './layers'

/** id：以「#編號」找到（0065） */
export type SearchMatch = 'name' | 'short' | 'alias' | 'historical' | 'brand' | 'en' | 'class' | 'id'

/** 編輯頁用編號找到的那一筆的狀態（0065；任何狀態都找得到）。瀏覽頁的結果沒有這一欄（都是地圖上看得到的） */
export type HitState = {
  status: string
  statusName: string | null
  duplicateOf: { id: number; name: string | null } | null
  mergedInto: { id: number; name: string | null } | null
}

export type SearchHit = {
  /** group：沒有幾何的圖徵（0070；成員在地圖上看得到才回，沒有圖層）；extra：後台新增的圖層（0072，界線、控制點、管線…） */
  kind: 'landmark' | 'building' | 'transport' | 'water' | 'group' | 'extra'
  id: number
  name: string | null
  matchedName: string | null
  match: SearchMatch
  typeCode: string
  typeName: string | null
  townName: string | null
  villageName: string | null
  lon: number
  lat: number
  minZoom: number | null
  labelMinZoom: number | null
  /** 點選與查詢用的圖層（後台新增的圖層都是 extra_feature，0072） */
  layer: Extract<QueryLayer, 'landmark_point' | 'building' | 'transport_line' | 'transport_area' | 'water_line' | 'water_area' | 'extra_feature'> | null
  /** GeoServer 查詢用的 feature id */
  queryId: number
  /** 主鍵 (id, geom_id) 的圖層才有 */
  geomId: number | null
  /** 線、面的外接範圍 [西, 南, 東, 北]（經緯度）；點為 null */
  bbox: [number, number, number, number] | null
  state?: HitState
}

/**
 * 「#編號」：# 或全形＃接數字（前後可有空白）才當編號；純數字照舊比對名稱（門牌、名稱裡的數字；使用者 2026-11-01 決定）。
 * 資料庫 api.search_features 用同一個寫法判斷（0065）
 */
export function parseIdQuery(q: string): number | null {
  const m = /^\s*[#＃]\s*(\d{1,15})\s*$/.exec(q)
  return m ? Number(m[1]) : null
}

/** 編號找到的那一筆不是使用中的狀態、重複於誰、接合到誰（使用中、沒有關係時是空字串） */
export function hitStateText(st: HitState | undefined): string {
  if (!st) return ''
  const ref = (r: { id: number; name: string | null }) => `#${r.id}${r.name ? t('common.quoted', { text: r.name }) : ''}`
  return [
    st.status !== 'active' ? dbName('statuses', st.status, st.statusName) ?? st.status : null,
    st.duplicateOf ? t('search.duplicateOf', { ref: ref(st.duplicateOf) }) : null,
    st.mergedInto ? t('search.mergedInto', { ref: ref(st.mergedInto) }) : null,
  ].filter((s): s is string => !!s).join(t('common.sep'))
}

export class SearchError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

export type SearchOptions = { near?: [number, number]; limit?: number; signal?: AbortSignal; fetch?: typeof fetch }
type Options = SearchOptions

export async function searchFeatures(q: string, opts: Options = {}): Promise<SearchHit[]> {
  const params = new URLSearchParams({ q })
  if (opts.near) params.set('near', `${opts.near[0].toFixed(6)},${opts.near[1].toFixed(6)}`)
  if (opts.limit !== undefined) params.set('limit', String(opts.limit))
  const f = opts.fetch ?? ((...a: Parameters<typeof fetch>) => fetch(...a))
  const res = await f(`/api/search?${params.toString()}`, { signal: opts.signal })
  if (res.status === 429) throw new SearchError(t('search.tooMany'), 429)
  if (!res.ok) {
    let message = t('search.failed', { status: res.status })
    try {
      message = serverText(((await res.json()) as { message?: string }).message ?? message)
    } catch {
      // 不是 JSON（例如 nginx 的錯誤頁）：用預設訊息
    }
    throw new SearchError(message, res.status)
  }
  return ((await res.json()) as { results: SearchHit[] }).results
}

/** 搜尋結果對應的圖磚／GeoServer 圖層（由資料庫決定：主點的分類是地標的建物算地標）；沒有幾何的圖徵（0070）是 null */
export function hitLayer(hit: SearchHit): QueryLayer | null {
  return hit.layer
}

/**
 * 點選查詢的目標（與地圖點選同一個形狀）：主鍵 (id, geom_id) 的圖層以屬性裡的 id、geom_id 查。
 * 沒有圖層（0070 沒有幾何的圖徵）回 null，改查成員（members.ts）
 */
export function hitPick(hit: SearchHit): { layer: QueryLayer; id: number; props: Record<string, unknown> } | null {
  if (!hit.layer) return null
  return { layer: hit.layer, id: hit.queryId, props: hit.geomId == null ? {} : { id: hit.queryId, geom_id: hit.geomId } }
}

/**
 * 定位時的縮放等級：要放大到看得到它的名稱（label_min_zoom），至少 16、最多 19；
 * 目前已經比這更近就不拉遠。
 */
export function targetZoom(hit: SearchHit, current: number): number {
  const want = Math.min(19, Math.max(16, hit.labelMinZoom ?? hit.minZoom ?? 17))
  return Math.max(current, want)
}

const MATCH_LABEL: Record<Exclude<SearchMatch, 'name' | 'id'>, string> = {
  short: t('search.match.short'),
  alias: t('search.match.alias'),
  historical: t('search.match.historical'),
  brand: t('search.match.brand'),
  en: t('search.match.en'),
  class: t('search.match.class'),
}

/** 結果清單的顯示文字：標題、說明（分類、行政區）、比對依據（不是主名稱比對到時） */
export function describeHit(hit: SearchHit): { title: string; subtitle: string; note: string | null } {
  const place = placeName(hit.townName, hit.villageName)
  const typeName = dbName('types', hit.typeCode, hit.typeName)
  if (hit.match === 'id') {
    // 編號找到的：說明寫編號，編輯頁另寫不是使用中的狀態、重複於誰、接合到誰
    const note = [t('search.byId', { id: hit.id }), hitStateText(hit.state)].filter((s) => !!s).join(t('common.sep'))
    return { title: hit.name ?? t('common.noName'), subtitle: [typeName, place].filter((s): s is string => !!s).join(t('common.sep')), note }
  }
  return {
    title: hit.name ?? hit.matchedName ?? t('common.noName'),
    subtitle: [typeName, place].filter((s): s is string => !!s).join(t('common.sep')),
    note: hit.match === 'name' || !hit.matchedName ? null : t('search.matchedBy', { what: MATCH_LABEL[hit.match], name: hit.matchedName }),
  }
}
