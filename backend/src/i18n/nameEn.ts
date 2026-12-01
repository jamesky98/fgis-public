// 資料庫裡名稱的英文（0109；決策紀錄第 40 條 L3）：後台寫入時「沒帶」「清掉」「改成」三種意思要分開
// （CLAUDE.md 第二節：undefined、null、空字串不要一次吃掉）。

/** 輸入：沒帶＝不動（undefined）、null 或空白＝清掉（null）、文字＝改成它（前後空白去掉，100 字以內） */
export function nameEnOf(v: unknown): string | null | undefined | { error: string } {
  if (v === undefined) return undefined
  if (v === null || (typeof v === 'string' && v.trim() === '')) return null
  if (typeof v !== 'string' || v.trim().length > 100) return { error: '英文名稱 100 字以內' }
  return v.trim()
}

/** 給 admin.* 的 p_name_en：NULL＝不動、空字串＝清掉（0109 admin._name_en_set） */
export const nameEnArg = (v: string | null | undefined): string | null => (v === undefined ? null : (v ?? ''))
