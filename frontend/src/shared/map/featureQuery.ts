// 點選地圖 → 以同一個 feature id 向 GeoServer 查完整屬性（WFS 2.0，GeoJSON）。
// 經 nginx，需要登入（決策紀錄第 13 條）；未登入時 GeoServer 那一段回 401。
// 地標面與交通、水系（0032）的主鍵是 (id, geom_id)，圖磚沒有 feature id，用屬性裡的 id、geom_id 以 CQL 查（tools/check/martin_geoserver.py 同一做法）。
import { shallowRef } from 'vue'
import { dbName, t } from '@/shared/i18n'
import { COMPOSITE_KEY_LAYERS, EXTRA_QUERY_LAYER, type QueryLayer } from './layers'

export type QueryTarget = { layer: QueryLayer; id: number | null; props: Record<string, unknown> }
export type QueryResult = { layer: QueryLayer; properties: Record<string, unknown> }

const WS = 'fgis'

export function buildQueryUrl(target: QueryTarget): string | null {
  const q = new URLSearchParams({
    service: 'WFS',
    version: '2.0.0',
    request: 'GetFeature',
    typeNames: `${WS}:${target.layer}`,
    outputFormat: 'application/json',
  })
  // 後台新增的圖層（0072）也是 (id, geom_id)
  if (target.layer === EXTRA_QUERY_LAYER || COMPOSITE_KEY_LAYERS.has(target.layer)) {
    const id = Number(target.props.id)
    const gid = Number(target.props.geom_id)
    // 判斷「有沒有指定 id」不用 truthy（0 會被當成沒有，CLAUDE.md 第二節）
    if (!Number.isInteger(id) || !Number.isInteger(gid) || target.props.id == null || target.props.geom_id == null) return null
    q.set('CQL_FILTER', `id=${id} AND geom_id=${gid}`)
  } else {
    if (target.id == null || !Number.isInteger(target.id)) return null
    q.set('featureID', `${target.layer}.${target.id}`)
  }
  return `/geoserver/${WS}/ows?${q.toString()}`
}

export class QueryError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

export async function queryFeature(target: QueryTarget, f: typeof fetch = (...a) => fetch(...a)): Promise<QueryResult | null> {
  const url = buildQueryUrl(target)
  if (!url) return null
  // 依身分才看得到的回應：不用快取（CLAUDE.md 第四節）
  const res = await f(url, { credentials: 'same-origin', cache: 'no-store' })
  if (res.status === 401 || res.status === 403) throw new QueryError(t('query.expired'), res.status)
  if (!res.ok) throw new QueryError(t('query.failed', { status: res.status }), res.status)
  const json = (await res.json()) as { features?: { properties?: Record<string, unknown> }[] }
  const feat = json.features?.[0]
  return feat?.properties ? { layer: target.layer, properties: feat.properties } : null
}

// 屬性面板顯示的欄位與中文名稱（依序）；不在清單裡的欄位不顯示（圖磚與樣式用的內部欄位）
export const FIELD_LABELS: [string, string][] = [
  ['name', t('query.field.name')],
  ['short_name', t('query.field.shortName')],
  ['type_code', t('query.field.typeCode')],
  ['role', t('query.field.role')],
  ['level', t('query.field.level')],
  ['house_type', t('query.field.houseType')],
  // 建物的結構、地上樓層是「房屋」的分類屬性（0044）：在查詢面板的分類屬性一段顯示（代碼換成名稱、加單位），這裡不重複列
  // 行政區顯示名稱（使用者 2026-11-25：原本顯示代碼）；名稱表還沒載入或找不到時照代碼
  ['county_code', t('query.field.county')],
  ['town_code', t('query.field.town')],
  ['village_code', t('query.field.village')],
  ['is_featured', t('query.field.isFeatured')],
  ['id', t('query.field.id')],
]

/** 行政區名稱（0114 api.place_names）：代碼 → 中文名稱。載入後查詢面板重畫（ref） */
export type PlaceNames = { counties: Record<string, string>; towns: Record<string, string>; villages: Record<string, string> }
export const placeNames = shallowRef<PlaceNames | null>(null)
let placeLoading: Promise<void> | null = null
/** 載入一次（失敗就算了：面板照代碼顯示；下次再試） */
export function loadPlaceNames(f: typeof fetch = (...a) => fetch(...a)): Promise<void> {
  if (placeNames.value) return Promise.resolve()
  placeLoading ??= f('/api/places', { credentials: 'same-origin' })
    .then((r) => (r.ok ? (r.json() as Promise<PlaceNames>) : null))
    .then((p) => { if (p) placeNames.value = p })
    .catch(() => undefined)
    .finally(() => { placeLoading = null })
  return placeLoading
}

/** 行政區代碼 → 名稱（英文介面：鄉鎮市區、村里用 0109 的英文名稱，縣市沒有英文照中文）；找不到回代碼 */
export function placeOf(key: 'county_code' | 'town_code' | 'village_code', code: string): string {
  const n = placeNames.value
  if (key === 'county_code') return n?.counties[code] ?? code
  if (key === 'town_code') return dbName('towns', code, n?.towns[code] ?? code)
  return dbName('villages', code, n?.villages[code] ?? code)
}

export function displayRows(p: Record<string, unknown>): [string, string][] {
  const rows: [string, string][] = []
  for (const [key, label] of FIELD_LABELS) {
    const v = p[key]
    if (v === null || v === undefined || v === '') continue
    if (key === 'county_code' || key === 'town_code' || key === 'village_code') {
      rows.push([label, placeOf(key, String(v))])
      continue
    }
    rows.push([label, typeof v === 'boolean' ? (v ? t('common.yes') : t('common.no')) : String(v)])
  }
  return rows
}
