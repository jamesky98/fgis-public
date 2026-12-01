import { describe, expect, it } from 'vitest'
import { byteLength, coerce, fieldOf, inferFields, nameProblem, parseInput, visibleRows, widthProblem, Work, type FieldDef } from './vectorWork'

const FIELDS: FieldDef[] = [
  { key: 'o0', name: 'ZONE_CODE', type: 'text', width: 10, precision: 0 },
  { key: 'o1', name: '分區名稱', type: 'text', width: 40, precision: 0 },
  { key: 'o2', name: 'AREA', type: 'real', width: 12, precision: 2 },
  { key: 'o3', name: '公告日期', type: 'date', width: 0, precision: 0 },
]
const PROPS = [
  { ZONE_CODE: 'R3', 分區名稱: '第三種住宅區', AREA: 12480.55, 公告日期: '2019/06/14' },
  { ZONE_CODE: 'C2', 分區名稱: '第二種商業區', AREA: 3215.2, 公告日期: '2019/06/14' },
  { ZONE_CODE: 'P', 分區名稱: null, AREA: 5602.1, 公告日期: null },
]
const work = () => new Work(FIELDS, PROPS)

describe('欄位定義與值（決策紀錄第 43 條 V1）', () => {
  it('GDAL 的型別換成自己的：Integer64 是整數、子型別 Boolean 是是否、日期時間照文字；文字寬度最多 254', () => {
    expect(fieldOf({ name: 'A', type: 'Integer64', width: 18 }, 0)).toEqual({ key: 'o0', name: 'A', type: 'int', width: 18, precision: 0 })
    expect(fieldOf({ name: 'B', type: 'Integer', subType: 'Boolean', width: 1 }, 1).type).toBe('bool')
    expect(fieldOf({ name: 'C', type: 'DateTime' }, 2).type).toBe('text')
    expect(fieldOf({ name: 'D', type: 'Real', width: 12, precision: 2 }, 3)).toMatchObject({ type: 'real', width: 12, precision: 2 })
    expect(fieldOf({ name: 'E', type: 'String', width: 500 }, 4).width).toBe(254)
  })
  it('沒有欄位定義時從值推：全是整數、全是數字、全是布林、其他是文字；空值不影響', () => {
    const f = inferFields([{ a: 1, b: 1.5, c: true, d: 'x' }, { a: null, b: 2, c: false, d: 3 }])
    expect(f.map((x) => [x.name, x.type])).toEqual([['a', 'int'], ['b', 'real'], ['c', 'bool'], ['d', 'text']])
  })
  it('讀進來的值照型別存：日期換成 YYYY-MM-DD、布林的 0／1、數字字串', () => {
    expect(coerce('date', '2019/06/14')).toBe('2019-06-14')
    expect(coerce('bool', 1)).toBe(true)
    expect(coerce('bool', '0')).toBe(false)
    expect(coerce('int', '42')).toBe(42)
    expect(coerce('text', 7)).toBe('7')
    expect(coerce('real', undefined)).toBeNull()
  })
  it('位元組：UTF-8 中文 3、Big5 估 2', () => {
    expect(byteLength('公告日期')).toBe(12)
    expect(byteLength('公告日期', 'big5')).toBe(8)
    expect(byteLength('AB公', 'big5')).toBe(4)
  })
})

describe('輸入檢查', () => {
  const f = (type: FieldDef['type'], width = 0, precision = 0): FieldDef => ({ key: 'x', name: 'x', type, width, precision })
  it('空白＝沒有值', () => {
    expect(parseInput(f('int'), '  ')).toEqual({ value: null })
  })
  it('整數：不是整數、位數超過擋', () => {
    expect(parseInput(f('int', 4), '1234')).toEqual({ value: 1234 })
    expect(parseInput(f('int', 4), '-123')).toEqual({ value: -123 })
    expect(parseInput(f('int', 4), '12345')).toHaveProperty('error')
    expect(parseInput(f('int'), '1.5')).toHaveProperty('error')
    expect(parseInput(f('int'), 'abc')).toHaveProperty('error')
  })
  it('小數：整數部分最多 總位數 − 小數位 − 1', () => {
    expect(parseInput(f('real', 6, 2), '123.456')).toEqual({ value: 123.456 })
    expect(parseInput(f('real', 6, 2), '1234.5')).toHaveProperty('error')
    expect(parseInput(f('real'), '1e3')).toEqual({ value: 1000 })
    expect(parseInput(f('real'), '1,000')).toHaveProperty('error')
  })
  it('日期：YYYY-MM-DD 或斜線，不存在的日子擋', () => {
    expect(parseInput(f('date'), '2024/02/29')).toEqual({ value: '2024-02-29' })
    expect(parseInput(f('date'), '2023-02-29')).toHaveProperty('error')
    expect(parseInput(f('date'), '20230101')).toHaveProperty('error')
  })
  it('文字：照 UTF-8 位元組算長度；保留原本的前後空白以外的內容', () => {
    expect(parseInput(f('text', 9), '第三種')).toEqual({ value: '第三種' })
    expect(parseInput(f('text', 8), '第三種')).toHaveProperty('error')
  })
  it('是否：true／false、1／0', () => {
    expect(parseInput(f('bool'), 'TRUE')).toEqual({ value: true })
    expect(parseInput(f('bool'), '0')).toEqual({ value: false })
    expect(parseInput(f('bool'), 'maybe')).toHaveProperty('error')
  })
  it('欄位名稱：空白、太長、重複（不分大小寫，改名時不算自己）', () => {
    expect(nameProblem(' ', FIELDS)).not.toBeNull()
    expect(nameProblem('zone_code', FIELDS)).not.toBeNull()
    expect(nameProblem('ZONE_CODE', FIELDS, 'o0')).toBeNull()
    expect(nameProblem('x'.repeat(65), FIELDS)).not.toBeNull()
    expect(nameProblem('新欄位', FIELDS)).toBeNull()
  })
  it('欄位長度範圍', () => {
    expect(widthProblem('text', 254, 0)).toBeNull()
    expect(widthProblem('text', 255, 0)).not.toBeNull()
    expect(widthProblem('int', 19, 0)).not.toBeNull()
    expect(widthProblem('real', 12, 11)).not.toBeNull()
    expect(widthProblem('real', 12, 10)).toBeNull()
    expect(widthProblem('date', 0, 0)).toBeNull()
  })
})

describe('工作資料：改值、欄位、復原、差異', () => {
  it('讀進來照型別存，跟原檔一樣（沒有改過）', () => {
    const w = work()
    expect(w.rows[0]).toEqual({ o0: 'R3', o1: '第三種住宅區', o2: 12480.55, o3: '2019-06-14' })
    expect(w.pristine()).toBe(true)
    expect(w.modifiedCount()).toBe(0)
  })
  it('改值：改過的格標出來；改回原值就不算；一批是一步，復原整批', () => {
    const w = work()
    const v0 = w.version
    expect(w.setCells([{ row: 0, key: 'o1', value: '第二種商業區' }, { row: 2, key: 'o1', value: '公園用地' }])).toBe(2)
    expect(w.version).toBe(v0 + 1)
    expect([w.isModified(0, 'o1'), w.isModified(1, 'o1'), w.modifiedCount()]).toEqual([true, false, 2])
    w.setCells([{ row: 0, key: 'o1', value: '第三種住宅區' }])
    expect(w.isModified(0, 'o1')).toBe(false)
    w.undo()
    w.undo()
    expect(w.rows[0].o1).toBe('第三種住宅區')
    expect(w.rows[2].o1).toBeNull()
    expect(w.canUndo).toBe(false)
  })
  it('值沒變的不算一步', () => {
    const w = work()
    expect(w.setCells([{ row: 0, key: 'o0', value: 'R3' }])).toBe(0)
    expect(w.canUndo).toBe(false)
  })
  it('新增、改名、調順序、刪除欄位都能復原；刪除的復原值也回來', () => {
    const w = work()
    const f = w.addField({ name: ' 審查狀態 ', type: 'text', width: 20, precision: 0 })
    expect(f).toMatchObject({ key: 'a1', name: '審查狀態' })
    expect(w.rows.every((r) => r.a1 === null)).toBe(true)
    w.setCells([{ row: 1, key: 'a1', value: '通過' }])
    w.renameField('o0', '分區代碼')
    w.moveField(4, 0)
    expect(w.fields.map((x) => x.name)).toEqual(['審查狀態', '分區代碼', '分區名稱', 'AREA', '公告日期'])
    w.removeField('o2')
    expect('o2' in w.rows[0]).toBe(false)
    w.undo()
    expect(w.rows[0].o2).toBe(12480.55)
    expect(w.fields.map((x) => x.key)).toEqual(['a1', 'o0', 'o1', 'o2', 'o3'])
    w.undo()
    w.undo()
    expect(w.fields[0].name).toBe('ZONE_CODE')
    w.undo()
    w.undo()
    expect(w.fields.map((x) => x.key)).toEqual(['o0', 'o1', 'o2', 'o3'])
    expect(w.pristine()).toBe(true)
  })
  it('差異只存改過的格；接回另一份同樣的原檔後內容一樣（含新增、刪除、改名的欄位）', () => {
    const w = work()
    w.addField({ name: '審查狀態', type: 'text', width: 20, precision: 0 })
    w.setCells([{ row: 1, key: 'a1', value: '通過' }, { row: 2, key: 'o0', value: 'P2' }])
    w.renameField('o1', '名稱')
    w.removeField('o3')
    const d = JSON.parse(JSON.stringify(w.diff()))
    expect(d.cells).toEqual([[1, 'a1', '通過'], [2, 'o0', 'P2']])
    const w2 = work()
    w2.applyDiff(d)
    expect(w2.fields).toEqual(w.fields)
    expect(w2.rows).toEqual(w.rows)
    expect(w2.canUndo).toBe(false)
    // 接回後再新增欄位，代號不會跟存過的撞
    expect(w2.addField({ name: '另一欄', type: 'int', width: 4, precision: 0 }).key).toBe('a2')
  })
  it('接回時不收對不上的：超出筆數的格、不認得的欄位代號', () => {
    const w = work()
    w.applyDiff({ fields: [...FIELDS, { key: 'zz', name: '怪', type: 'text', width: 1, precision: 0 }], cells: [[9, 'o0', 'X'], [0, 'zz', 'Y']], nextKey: 1 })
    expect(w.fields.map((f) => f.key)).toEqual(['o0', 'o1', 'o2', 'o3'])
    expect(w.pristine()).toBe(true)
  })
})

describe('表格的篩選與排序', () => {
  const base = { q: '', onlySelected: false, selected: new Set<number>(), sortKey: null, sortDir: 1 as const }
  it('篩選所有欄位、不分大小寫；只顯示選到的', () => {
    const w = work()
    expect(visibleRows(w, { ...base, q: '商業' })).toEqual([1])
    expect(visibleRows(w, { ...base, q: 'r3' })).toEqual([0])
    expect(visibleRows(w, { ...base, onlySelected: true, selected: new Set([2, 0]) })).toEqual([0, 2])
  })
  it('排序：數字照大小、空值排最後（正反都是）；同值照列號', () => {
    const w = work()
    expect(visibleRows(w, { ...base, sortKey: 'o2' })).toEqual([1, 2, 0])
    expect(visibleRows(w, { ...base, sortKey: 'o2', sortDir: -1 })).toEqual([0, 2, 1])
    expect(visibleRows(w, { ...base, sortKey: 'o1' }).at(-1)).toBe(2)
    expect(visibleRows(w, { ...base, sortKey: 'o1', sortDir: -1 }).at(-1)).toBe(2)
    expect(visibleRows(w, { ...base, sortKey: 'o3' })).toEqual([0, 1, 2])
  })
})
