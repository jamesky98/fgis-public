// 跨兩筆的形狀操作（22-4b；決策紀錄第 26 條 2026-10-29 補充、第 31 條）：
// - 合併面（0068）：兩個面 dissolve 成一個，要相接（通用編輯 0076：水系 0077、建物 0080 起也是）。
// - 併成多塊（0069）：要分開（相接的面用合併面、頭尾相接的線用接合）；另一筆的面、線搬過來成為另一個形狀
//   （0076，依角色數量規則；水系 0077、建物 0079 起不限個數）。
// 這裡只算預覽與說明；真正的判斷（含 0.01 m 內的縫、相接）由資料庫 edit.shape_merge_area／shape_collect 做，
// 畫面上看起來不符的也照樣送，資料庫說了算（相鄰的面常差 1e-6 m，這裡的聯集會當成沒接上）
import { t } from '@/shared/i18n'
import polygonClipping, { type MultiPolygon as PcMulti } from 'polygon-clipping'
import type { Part } from './parts'

/** 兩個面（各自的塊）聯集的預覽：parts 是合併後的塊；joined＝塊數變少（看起來有相接） */
export function unionPreview(a: Part[], b: Part[]): { parts: Part[]; joined: boolean } {
  const parts = polygonClipping.union(a as PcMulti, b as PcMulti) as Part[]
  return { parts, joined: parts.length < a.length + b.length }
}

export type PairMode = 'merge' | 'collect'
/** 通用編輯的面、線（全面整合 U3，0076；水系 0077、建物 0080 起也是。併成多塊時搬過來成為另一個形狀） */
export type PairKind = 'generic_area' | 'generic_line'

export type AreaMergeInfo = {
  mode: PairMode
  kind: PairKind
  /** 合併面：看起來有相接；併成多塊：看起來相接（面相接、線的端點接上） */
  joined: boolean
  /** 預覽的塊數（段數） */
  count: number
  /** 另一筆（會被合併掉的那筆）的名稱與編號 */
  other: { id: number; name: string | null }
  /** 坐落於另一筆的地標（會改坐落於這一筆；目前只有建物有） */
  occupants: { id: number; name: string | null }[]
  /** 另一筆底下的 Group 子圖徵（有的話資料庫會擋） */
  children: number
  /** 圖層名稱（說明裡的「建物」「水系」「界線」） */
  what?: string
}

export const PAIR_NAME: Record<PairMode, string> = { merge: t('edit.shape.mergeFaces2'), collect: t('edit.shape.combineIntoParts2') }
const label = (x: { id: number; name: string | null }) => (x.name ? t('common.quoted', { text: x.name }) : `#${x.id}`)

/**
 * 一定會被擋下、確定按鈕不能按的情況：另一筆底下有 Group 子圖徵；併成多塊卻看起來相接（畫面上相接，資料庫的容許距離只會更寬，一定擋）。
 * 合併面看起來沒接上的不算：可能只差 0.01 m 內的縫，資料庫吸附後接得上（2026-11-01 部署後實測發現說明互相矛盾後改）
 */
export function pairBlocked(i: AreaMergeInfo): boolean {
  return i.children > 0 || (i.mode === 'collect' && i.joined)
}

/** 確定前的說明（提示列）：會發生什麼、會被擋的原因先講；一定會被擋的只講原因 */
export function areaMergeText(i: AreaMergeInfo): string {
  const what = i.what ?? t('edit.shape.layer')
  const isLine = i.kind === 'generic_line'
  if (i.children > 0) {
    return t('edit.shape.stillHasGroupChildFeatures', { other: label(i.other), children: i.children })
  }
  if (pairBlocked(i)) {
    return isLine
      ? t('edit.shape.endpointsTwoLinesTouchSo')
      : t('edit.shape.twoFacesTouchWithin0')
  }
  const unsure = i.mode === 'merge' && !i.joined
  const first = i.mode === 'merge'
    ? (i.joined ? t('edit.shape.afterMergingOneFaceOrange') : t('edit.shape.twoFacesDoNotSeem'))
    : t('edit.shape.otherFeatureSOrangeMoves', { isLine: isLine ? t('edit.class.line') : t('edit.class.face'), isLine2: isLine ? t('edit.line') : t('edit.shape.face') })
  const then = unsure ? t('edit.shape.ifTheyCanJoined') : ''
  const parts = [first, t('edit.shape.willMergedIntoFeatureBecome', { then, what, other: label(i.other) })]
  if (isLine) parts[1] = t('edit.shape.belongsAnotherFeatureWhichWill', { what, other: label(i.other) })
  if (i.occupants.length) parts.push(t('edit.shape.landmarksLocatedWillLocatedOne', { n: i.occupants.length, label: i.occupants.map(label).join(t('common.listSep')) }))
  return t('edit.shape.pressConfirmClickAnotherOne', { parts: parts.join(t('common.semi')), mode: PAIR_NAME[i.mode] })
}
