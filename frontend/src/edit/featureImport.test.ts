import { describe, expect, it } from 'vitest'
import type { AttrDef } from '@/shared/attrs'
import { attrValue, buildRows, checkSummary, chunks, conflictValue, distinctValues, emptyMapping, extsOf, loadMapping, parseDate, reasonCounts, saveMapping, type ImportMapping } from './featureImport'
import { Work, type FieldDef } from './vectorWork'

const f = (key: string, name: string): FieldDef => ({ key, name, type: 'text', width: 20, precision: 0 })
const sq = (x: number) => ({ type: 'Polygon', coordinates: [[[x, 0], [x + 10, 0], [x + 10, 10], [x, 10], [x, 0]]] })
const props = [
  { NAME: '甲', KIND: 'B', YEAR: '2020', FLOORS: '3' },
  { NAME: '乙', KIND: 'L', YEAR: '2021/5/3', FLOORS: 'x' },
  { NAME: '丙', KIND: 'Z', YEAR: '', FLOORS: '' },
  { NAME: '丁', KIND: 'B', YEAR: '2020-02-30', FLOORS: '' },
]
function layer(geoms = true) {
  const feats = props.map((p, i) => ({ type: 'Feature', geometry: geoms || i !== 1 ? sq(i * 20) : null, properties: p }))
  return { feats, work: new Work([f('o0', 'NAME'), f('o1', 'KIND'), f('o2', 'YEAR'), f('o3', 'FLOORS')], props, feats as never) }
}
const def = (o: Partial<AttrDef>): AttrDef => ({
  id: 9, ownerCode: 'STR.BLD', ownerName: '建物', code: 'x', name: '樓層', dataType: 'integer', codeList: null, required: false, unit: null,
  minValue: null, maxValue: null, maxLength: null, note: null, items: null, ...o,
})

describe('parseDate', () => {
  it('年、年月、年月日（各種分隔）', () => {
    expect(parseDate('2020')).toEqual({ date: '2020-01-01', prec: 'Y' })
    expect(parseDate('2020/5')).toEqual({ date: '2020-05-01', prec: 'M' })
    expect(parseDate('2021/5/3')).toEqual({ date: '2021-05-03', prec: 'D' })
    expect(parseDate('20210503')).toEqual({ date: '2021-05-03', prec: 'D' })
    expect(parseDate(2019)).toEqual({ date: '2019-01-01', prec: 'Y' })
  })
  it('空白是 null；不存在的日期、看不懂的是錯誤', () => {
    expect(parseDate('  ')).toBeNull()
    expect(parseDate(null)).toBeNull()
    expect(parseDate('2020-02-30')).toHaveProperty('error')
    expect(parseDate('2020-13')).toHaveProperty('error')
    expect(parseDate('去年')).toHaveProperty('error')
  })
})

describe('attrValue', () => {
  it('整數、數字（千分位）、是否、代碼（代碼或名稱都認得）', () => {
    expect(attrValue(def({}), '3')).toBe(3)
    expect(attrValue(def({}), '3.5')).toHaveProperty('error')
    expect(attrValue(def({ dataType: 'number' }), '1,234.5')).toBe(1234.5)
    expect(attrValue(def({ dataType: 'bool' }), '是')).toBe(true)
    expect(attrValue(def({ dataType: 'bool' }), 'N')).toBe(false)
    expect(attrValue(def({ dataType: 'bool' }), '也許')).toHaveProperty('error')
    const code = def({ dataType: 'code', items: [{ code: 'RC', name: '鋼筋混凝土' }, { code: 'B', name: '磚造' }] })
    expect(attrValue(code, '磚造')).toBe('B')
    expect(attrValue(code, 'RC')).toBe('RC')
    expect(attrValue(code, '木造')).toHaveProperty('error')
    expect(attrValue(def({}), '')).toBeNull()
  })
})

describe('buildRows', () => {
  const base = (m: Partial<ImportMapping>): ImportMapping => ({ ...emptyMapping(), ...m })
  it('整個圖層一個分類：名稱、時間、屬性照對應；看不懂的時間、屬性那筆標出來，序號只算送出的', () => {
    const { feats, work } = layer()
    const r = buildRows({
      mapping: base({ type: 'STR.BLD', name: 'o0', existFrom: 'o2', attrs: { 9: 'o3' } }), work, plane: { features: feats },
      planeRows: [0, 1, 2, 3], forward: null, srid: 3826, defs: [def({})],
    })
    expect(r.rows.map((x) => [x.row, x.name, x.exist_from ?? null, x.exist_from_prec ?? null, x.attrs ?? null])).toEqual([
      [0, '甲', '2020-01-01', 'Y', { 9: 3 }],
      [1, '丙', null, null, null],
    ])
    expect(r.planeOf).toEqual([0, 2])
    expect(r.skipped.map((s) => s.plane)).toEqual([1, 3])
    expect(r.rows[1].g).toEqual(sq(40))
  })
  it('依欄位的值對應分類：沒對應的值不送；倒過來的順序序號照樣從 0 起', () => {
    const { feats, work } = layer()
    const r = buildRows({
      mapping: base({ typeMode: 'field', typeField: 'o1', typeMap: { B: 'STR.BLD', L: 'LMK.LIFE.DEPT' } }), work, plane: { features: feats },
      planeRows: [3, 2, 1, 0], forward: null, srid: 3826, defs: [],
    })
    expect(r.rows.map((x) => [x.row, x.type])).toEqual([[0, 'STR.BLD'], [1, 'LMK.LIFE.DEPT'], [2, 'STR.BLD']])
    expect(r.planeOf).toEqual([3, 1, 0])
    expect(r.skipped).toEqual([{ plane: 2, reason: expect.stringContaining('Z') }])
  })
  it('沒有幾何的列標出來，其他的幾何不會錯位', () => {
    const { feats, work } = layer(false)
    const r = buildRows({ mapping: base({ type: 'STR.BLD' }), work, plane: { features: feats }, planeRows: [0, 1, 2], forward: null, srid: 3826, defs: [] })
    expect(r.planeOf).toEqual([0, 2])
    expect(r.rows[1].g).toEqual(sq(40))
    expect(r.skipped.map((s) => s.plane)).toEqual([1])
  })
  it('對位過的套用轉換', () => {
    const { feats, work } = layer()
    const r = buildRows({ mapping: base({ type: 'STR.BLD' }), work, plane: { features: feats }, planeRows: [0], forward: ([x, y]) => [x + 1000, y], srid: 3826, defs: [] })
    expect((r.rows[0].g.coordinates as number[][][])[0][0]).toEqual([1000, 0])
  })
})

describe('外部識別碼', () => {
  it('同一批裡重複的只送第一筆，其他標出來；空白的不算', () => {
    const { feats, work } = layer()
    const r = buildRows({ mapping: { ...emptyMapping(), type: 'STR.BLD', ext: 'o1', scheme: 'X' }, work, plane: { features: feats }, planeRows: [3, 2, 1, 0], forward: null, srid: 3826, defs: [] })
    expect(r.rows.map((x) => x.ext)).toEqual(['B', 'Z', 'L'])
    expect(r.planeOf).toEqual([3, 2, 1])
    expect(r.skipped).toEqual([{ plane: 0, reason: expect.stringContaining('B') }])
  })
})

describe('其他', () => {
  it('distinctValues 多的在前；chunks；reasonCounts', () => {
    const { work } = layer()
    expect(distinctValues(work, 'o1', [0, 1, 2, 3])).toEqual([{ value: 'B', n: 2 }, { value: 'L', n: 1 }, { value: 'Z', n: 1 }])
    expect(chunks([1, 2, 3, 4, 5], 2)).toEqual([[1, 2], [3, 4], [5]])
    expect(reasonCounts(['a', 'b', 'b'])).toEqual([{ reason: 'b', n: 2 }, { reason: 'a', n: 1 }])
  })
  it('對應設定依欄位名稱存取（順序不同也算同一種檔）', () => {
    const mem = new Map<string, string>()
    const store = { getItem: (k: string) => mem.get(k) ?? null, setItem: (k: string, v: string) => void mem.set(k, v) }
    saveMapping(['A', 'B'], { ...emptyMapping(), type: 'STR.BLD', name: 'o1' }, store)
    expect(loadMapping(['B', 'A'], store)).toMatchObject({ type: 'STR.BLD', name: 'o1', typeMap: {} })
    expect(loadMapping(['A'], store)).toBeNull()
  })
})

describe('重新匯入（0136）', () => {
  it('checkSummary：被擋的不算；沒有 action 的當新增；差異算筆數與欄位數', () => {
    expect(checkSummary([
      { ok: true, action: 'update', conflicts: 2 }, { ok: true, action: 'same', conflicts: 1 }, { ok: true },
      { ok: true, action: 'new', conflicts: 0 }, { ok: false, action: 'update', conflicts: 5 },
    ])).toEqual({ new: 2, update: 1, same: 1, conflictRows: 2, conflicts: 3 })
  })
  it('extsOf 去掉空白與重複', () => {
    expect(extsOf([{ ext: ' A ' }, { ext: '' }, { ext: null }, {}, { ext: 'A' }, { ext: 'B' }])).toEqual(['A', 'B'])
  })
  it('conflictValue：名稱、時間依精度、分類換名稱、空的顯示空白', () => {
    const tn = (c: string) => `[${c}]`
    expect(conflictValue('name', { name: '甲' }, tn)).toBe('甲')
    expect(conflictValue('name_en', { name_en: null }, tn)).toBe(conflictValue('x', null, tn))
    expect(conflictValue('exist_from', { exist_from: '2020-05-01', exist_from_prec: 'M' }, tn)).toBe('2020-05')
    expect(conflictValue('exist_from', { exist_from: '2020-01-01', exist_from_prec: 'Y' }, tn)).toBe('2020')
    expect(conflictValue('type', 'STR.BLD', tn)).toBe('[STR.BLD]')
    expect(conflictValue('attrs.9', 6, tn)).toBe('6')
  })
})
