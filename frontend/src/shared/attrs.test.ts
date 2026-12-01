import { describe, expect, it } from 'vitest'
import { displayValue, filledGroups, formFromClasses, fromInput, missingRequired, patchesFrom, queryAttrs, toInput, type AttrField, type ClassAttrs } from './attrs'

const base = { ownerCode: 'LMK.LIFE', ownerName: '生活機能', codeList: null, required: false, unit: null, minValue: null, maxValue: null, maxLength: null, note: null, items: null, label: null }
const f = (id: number, dataType: AttrField['dataType'], value: AttrField['value'], extra: Partial<AttrField> = {}): AttrField =>
  ({ ...base, id, code: `f${id}`, name: `欄位${id}`, dataType, value, ...extra })

const CLASSES: ClassAttrs[] = [{
  typeCode: 'LMK.LIFE.SHOP', typeName: '商店', isPrimary: true, path: ['地標', '生活機能', '商店'],
  fields: [
    f(1, 'number', 120.5, { unit: 'm²', minValue: 0, maxValue: 1000, required: true }),
    f(2, 'integer', 0),
    f(3, 'bool', false),
    f(4, 'code', 'RC', { codeList: 'structure', label: '鋼筋混凝土', items: [{ code: 'RC', name: '鋼筋混凝土' }, { code: 'BR', name: '磚造' }] }),
    f(5, 'date', null, { ownerCode: 'LMK.LIFE.SHOP', ownerName: '商店' }),
    f(6, 'text', null, { ownerCode: 'LMK.LIFE.SHOP', ownerName: '商店', maxLength: 5 }),
  ],
}]

describe('查詢面板的顯示', () => {
  it('數字加單位、是否、代碼顯示名稱、0 與 false 照樣顯示；沒填的不列', () => {
    expect(CLASSES[0].fields.map(displayValue)).toEqual(['120.5 m²', '0', '否', '鋼筋混凝土', null, null])
    expect(displayValue(f(9, 'code', 'OLD'))).toBe('OLD（已停用的選項）')
  })
  it('依所屬分類分段（上層在前），段內照欄位順序', () => {
    const c: ClassAttrs = { ...CLASSES[0], fields: [...CLASSES[0].fields.slice(0, 2), f(7, 'text', '冒煙', { ownerName: '商店' })] }
    expect(filledGroups(c)).toEqual([
      { owner: '生活機能', rows: [['欄位1', '120.5 m²'], ['欄位2', '0']] },
      { owner: '商店', rows: [['欄位7', '冒煙']] },
    ])
  })
})

describe('表單的值轉換', () => {
  it('toInput：null 是空字串、是否是 true／false、0 不是空', () => {
    expect([toInput(null), toInput(true), toInput(false), toInput(0), toInput('x')]).toEqual(['', 'true', 'false', '0', 'x'])
  })
  it('fromInput：空白＝沒填；型別、整數、上下限、日期、字數', () => {
    const [num, int, bool, code, date, text] = CLASSES[0].fields
    expect(fromInput(num, ' 12.5 ')).toEqual({ value: 12.5 })
    expect(fromInput(num, '0')).toEqual({ value: 0 })
    expect(fromInput(num, '')).toEqual({ value: null })
    expect('error' in fromInput(num, '1001')).toBe(true)
    expect('error' in fromInput(num, '-1')).toBe(true)
    expect('error' in fromInput(num, '12a')).toBe(true)
    expect('error' in fromInput(int, '3.5')).toBe(true)
    expect(fromInput(bool, 'false')).toEqual({ value: false })
    expect(fromInput(code, 'BR')).toEqual({ value: 'BR' })
    expect(fromInput(date, '2026-02-28')).toEqual({ value: '2026-02-28' })
    expect('error' in fromInput(date, '2026-02-30')).toBe(true)
    expect('error' in fromInput(date, '2026/02/28')).toBe(true)
    expect('error' in fromInput(text, '六個字六個字')).toBe(true)
  })
})

describe('找出改了哪些欄位', () => {
  it('沒改就沒有要送的', () => {
    expect(patchesFrom(CLASSES, formFromClasses(CLASSES))).toEqual({ patches: [], errors: [] })
  })
  it('只送改了的欄位，附上載入時看到的值；清空＝null；0 改成空白是清除、不是沒改', () => {
    const form = formFromClasses(CLASSES)
    form['LMK.LIFE.SHOP']['1'] = '300'
    form['LMK.LIFE.SHOP']['2'] = ''
    form['LMK.LIFE.SHOP']['3'] = 'true'
    form['LMK.LIFE.SHOP']['5'] = '2026-01-31'
    expect(patchesFrom(CLASSES, form)).toEqual({
      patches: [{
        typeCode: 'LMK.LIFE.SHOP',
        values: { '1': 300, '2': null, '3': true, '5': '2026-01-31' },
        expected: { '1': 120.5, '2': 0, '3': false, '5': null },
      }],
      errors: [],
    })
  })
  it('任何一個格式不對：回錯誤，整批不送（不會只存一半）', () => {
    const form = formFromClasses(CLASSES)
    form['LMK.LIFE.SHOP']['1'] = '300'
    form['LMK.LIFE.SHOP']['2'] = '1.5'
    const r = patchesFrom(CLASSES, form)
    expect(r.errors).toEqual(['「欄位2」要是整數'])
  })
  it('必填沒填：只標示（清單），0 不算沒填', () => {
    const form = formFromClasses(CLASSES)
    expect(missingRequired(CLASSES, form)).toEqual([])
    form['LMK.LIFE.SHOP']['1'] = ' '
    expect(missingRequired(CLASSES, form)).toEqual(['欄位1'])
  })
})

describe('查詢屬性的 API', () => {
  const res = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
  it('200 回分類清單；404（地圖上看不到）回 null；其他錯誤丟出後端的訊息；不讓瀏覽器沿用快取', async () => {
    let init: RequestInit | undefined
    expect(await queryAttrs(5, async (_u, i) => ((init = i), res(200, { classes: CLASSES })))).toEqual(CLASSES)
    expect(init?.cache).toBe('no-store')
    expect(await queryAttrs(5, async () => res(404, { message: '地圖上沒有這筆資料' }))).toBeNull()
    await expect(queryAttrs(5, async () => res(401, { message: '登入後才能查詢屬性' }))).rejects.toThrow('登入後才能查詢屬性')
  })
})
