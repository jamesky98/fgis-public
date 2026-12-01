// 屬性表輸出成 CSV（使用者 2026-11-24：屬性表的［輸出］應該輸出屬性表格、格式是 CSV；輸出圖檔是圖層清單那一列的輸出鈕）。
// 輸出的是表格上看得到的列（搜尋、只顯示選到的、排序都照表格；刪除的列只在打開「顯示刪除的」時才有）。
// 第一欄是列號（#），之後照欄位順序；值照表格顯示的文字（日期 YYYY-MM-DD、是否寫「是／否」），空值是空白。
// UTF-8 加 BOM、換行 CRLF：Excel 直接打開中文不會變亂碼。
import { formatValue, type Work } from './vectorWork'

/** Excel 會把開頭是這些字元的文字當公式（CSV injection）：文字欄前面補一個單引號 */
const FORMULA_START = /^[=+\-@\t\r]/

/** 一格：有逗號、雙引號、換行的用雙引號包起來，裡面的雙引號寫兩次 */
export function csvCell(s: string): string {
  return /[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s
}

/** 表格的列 → CSV 文字（含 BOM）。rows：要輸出的列號（照順序）；rowHeader：列號欄的標題 */
export function attrCsv(w: Work, rows: number[], rowHeader = '#'): string {
  const head = [rowHeader, ...w.fields.map((f) => f.name)].map(csvCell).join(',')
  const lines = rows.map((r) => [
    String(r + 1),
    ...w.fields.map((f) => {
      const v = w.rows[r]?.[f.key] ?? null
      const s = formatValue(f, v)
      return csvCell(f.type === 'text' && FORMULA_START.test(s) ? `'${s}` : s)
    }),
  ].join(','))
  return `\uFEFF${[head, ...lines].join('\r\n')}\r\n`
}
