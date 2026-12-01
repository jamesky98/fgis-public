import { describe, expect, it } from 'vitest'
import { attrCsv, csvCell } from './attrCsv'
import { Work, type FieldDef } from './vectorWork'

const FIELDS: FieldDef[] = [
  { key: 'o0', name: '名稱', type: 'text', width: 40, precision: 0 },
  { key: 'o1', name: 'AREA', type: 'real', width: 12, precision: 2 },
  { key: 'o2', name: '公告日期', type: 'date', width: 0, precision: 0 },
  { key: 'o3', name: '有效', type: 'bool', width: 0, precision: 0 },
]
const work = () => new Work(FIELDS, [
  { 名稱: '第三種住宅區', AREA: 12480.55, 公告日期: '2019/06/14', 有效: true },
  { 名稱: '有"引號",逗號\n換行', AREA: -3.5, 公告日期: null, 有效: false },
  { 名稱: '=SUM(A1)', AREA: null, 公告日期: '2021/03/02', 有效: null },
])

describe('屬性表輸出 CSV（2026-11-24 使用者要求）', () => {
  it('UTF-8 BOM、CRLF；第一欄列號、標題是欄位名稱；值照表格顯示的文字，空值空白', () => {
    const s = attrCsv(work(), [0])
    expect(s.startsWith('\uFEFF')).toBe(true)
    expect(s).toBe('\uFEFF#,名稱,AREA,公告日期,有效\r\n1,第三種住宅區,12480.55,2019-06-14,是\r\n')
  })
  it('照傳進來的列與順序（表格的排序、篩選）；列號是原本的列號', () => {
    const lines = attrCsv(work(), [2, 0]).slice(1).split('\r\n')
    expect(lines[1].startsWith('3,')).toBe(true)
    expect(lines[2].startsWith('1,')).toBe(true)
  })
  it('逗號、雙引號、換行用雙引號包起來；負數照舊；文字開頭是 = 的補單引號（不讓 Excel 當公式）', () => {
    const lines = attrCsv(work(), [1, 2]).slice(1).split('\r\n')
    expect(lines[1]).toBe('2,"有""引號"",逗號\n換行",-3.5,,否')
    expect(lines.slice(2).join('\r\n')).toBe("3,'=SUM(A1),,2021-03-02,\r\n")
    expect(csvCell('a,b')).toBe('"a,b"')
    expect(csvCell('plain')).toBe('plain')
  })
})
