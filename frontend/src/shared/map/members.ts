// 沒有幾何的圖徵的成員（0070，決策紀錄第 32 條；使用者 2026-11-01 決定）：瀏覽頁搜尋選到 kind＝group 時，查詢面板列出成員
// （使用中的 Group 子圖徵、地圖上看得到的）與它們經過的鄉鎮市區（村里代碼留空）。訪客也看得到（成員本來就在地圖上）
import { dbName, placeName, t } from '@/shared/i18n'
export type Members = {
  id: number
  name: string | null
  typeCode: string
  typeName: string | null
  noGeom: boolean
  members: { id: number; name: string | null; typeName: string | null }[]
  towns: string[]
}

export class MembersError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

/** 取成員；地圖上看不到的回 null */
export async function fetchMembers(id: number, opts: { fetch?: typeof fetch } = {}): Promise<Members | null> {
  const f = opts.fetch ?? ((...a: Parameters<typeof fetch>) => fetch(...a))
  const res = await f(`/api/features/${id}/members`)
  if (res.status === 404) return null
  if (!res.ok) throw new MembersError(t('members.failed', { status: res.status }), res.status)
  const m = (await res.json()) as Members
  return { ...m, typeName: dbName('types', m.typeCode, m.typeName) }
}

/** 查詢面板的摘要：沒有幾何的說明、經過的區、成員筆數（成員清單另列） */
export function membersSummary(m: Members): string[] {
  const out: string[] = []
  if (m.noGeom) out.push(t('members.noGeom'))
  if (m.towns.length) out.push(t('members.towns', { towns: m.towns.map((tw) => placeName(tw)).join(t('common.listSep')) }))
  out.push(m.members.length ? t('members.count', { n: m.members.length }) : t('members.none'))
  return out
}

/** 路口的分類（0087；決策紀錄第 36 條）：路口面是共用的面，點到它時重疊清單也列出連結它的道路（0088） */
export const JUNCTION_TYPE = 'TRN.9420000'

/** 連結同一個形狀的其他圖徵（0088，api.feature_sharers）：地圖上看得到的；layer、geomId 是查詢用的圖層與形狀 */
export type Sharer = { id: number; name: string | null; typeCode: string; typeName: string | null; layer: string; geomId: number }

/** 取共用者（路口面 → 連結它的道路）；沒有時回 [] */
export async function fetchSharers(id: number, opts: { fetch?: typeof fetch } = {}): Promise<Sharer[]> {
  const f = opts.fetch ?? ((...a: Parameters<typeof fetch>) => fetch(...a))
  const res = await f(`/api/features/${id}/sharers`)
  if (!res.ok) throw new MembersError(t('members.sharersFailed', { status: res.status }), res.status)
  return ((await res.json()) as { sharers: Sharer[] }).sharers
}
