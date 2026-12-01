import { describe, expect, it } from 'vitest'
import type { AttrDef } from '../attrs'
import { buildFilterQuery, createFilterApi, emptyAttrInput, emptyFilterForm, itemSubtitle, typeChoices, type FilterItem } from './filter'

const def = (id: number, dataType: AttrDef['dataType'], name = `欄位${id}`): AttrDef =>
  ({ id, ownerCode: 'STR.BLD', ownerName: '建物', code: `f${id}`, name, dataType, codeList: null, required: false, unit: null,
    minValue: null, maxValue: null, maxLength: null, note: null, items: null })
const VIEW = { bbox: [120.68, 24.13, 120.69, 24.14] as [number, number, number, number], center: [120.685, 24.135] as [number, number] }

describe('buildFilterQuery（0091：表單 → 送出的條件）', () => {
  it('屬性依型別：空白的不送；沒有屬性條件時不送分類', () => {
    const f = { ...emptyFilterForm(), types: ['STR.BLD'], attrType: 'STR.BLD', attrs: {
      1: { ...emptyAttrInput(), contains: ' 大樓 ' }, 2: { ...emptyAttrInput(), min: '5' }, 3: { ...emptyAttrInput(), from: '2020-01-01' },
      4: { ...emptyAttrInput(), value: 'false' as const }, 5: { ...emptyAttrInput(), values: ['4'] }, 6: emptyAttrInput(),
    } }
    const defs = [def(1, 'text'), def(2, 'integer'), def(3, 'date'), def(4, 'bool'), def(5, 'code'), def(6, 'number')]
    expect(buildFilterQuery(f, defs, VIEW, 2)).toEqual({
      types: ['STR.BLD'], towns: [], villages: [], statuses: [], levels: [], attrType: 'STR.BLD', view: VIEW, page: 2,
      attrs: [{ id: 1, contains: '大樓' }, { id: 2, min: 5 }, { id: 3, from: '2020-01-01' }, { id: 4, value: false }, { id: 5, values: ['4'] }],
    })
    const noAttr = buildFilterQuery({ ...f, attrs: { 6: emptyAttrInput() } }, defs, null)
    expect(['attrType' in noAttr && noAttr.attrType, 'attrs' in noAttr && noAttr.attrs]).toEqual([null, []])
  })
  it('數字欄位的值是數字（v-model 綁 type="number" 會自動轉）：照收，0 也算條件', () => {
    const f = { ...emptyFilterForm(), attrType: 'STR.BLD', attrs: { 2: { ...emptyAttrInput(), min: 10, max: 0 } } }
    const q = buildFilterQuery(f, [def(2, 'integer', '地上樓層')], null)
    expect('attrs' in q && q.attrs).toEqual([{ id: 2, min: 10, max: 0 }])
  })
  it('數字填不出來：回錯誤、不送', () => {
    const f = { ...emptyFilterForm(), attrType: 'STR.BLD', attrs: { 2: { ...emptyAttrInput(), max: '五' } } }
    expect(buildFilterQuery(f, [def(2, 'integer', '地上樓層')], null)).toEqual({ error: '「地上樓層」的最大值要是數字' })
  })
})

describe('typeChoices、itemSubtitle', () => {
  it('分類樹：上層在前、縮排、路徑名稱；上層不在清單時當最上層', () => {
    const t = typeChoices([
      { code: 'LMK', name: '地標', parent: null }, { code: 'LMK.LIFE', name: '生活機能', parent: 'LMK' },
      { code: 'STR', name: '人工構造物', parent: null }, { code: 'LMK.LIFE.CONV', name: '便利商店', parent: 'LMK.LIFE' },
      { code: 'X.ORPHAN', name: '孤兒', parent: 'X' },
    ])
    expect(t.map((x) => [x.code, x.depth, x.path])).toEqual([
      ['LMK', 0, '地標'], ['LMK.LIFE', 1, '地標 › 生活機能'], ['LMK.LIFE.CONV', 2, '地標 › 生活機能 › 便利商店'],
      ['STR', 0, '人工構造物'], ['X.ORPHAN', 0, '孤兒'],
    ])
  })
  it('清單說明：分類・行政區；編輯頁加不是使用中的狀態', () => {
    const i: FilterItem = { id: 7, name: null, status: 'inactive', statusName: '停用／歇業', typeCode: 'LMK.LIFE.CONV', typeName: '便利商店',
      townName: '中區', villageName: '大誠里', lon: 120.6, lat: 24.1, inView: true, layer: null, geomId: null }
    expect([itemSubtitle(i, false), itemSubtitle(i, true)]).toEqual(['便利商店・中區大誠里', '便利商店・中區大誠里・停用／歇業'])
  })
})

describe('createFilterApi', () => {
  it('瀏覽頁走 /api/filter、編輯頁走 /api/edit/filter；錯誤帶後端訊息', async () => {
    const urls: string[] = []
    const f = (async (url: string) => {
      urls.push(url)
      return url.includes('fail') || url.endsWith('/api/edit/filter')
        ? new Response(JSON.stringify({ message: '狀態只能在編輯頁篩選' }), { status: 400 })
        : new Response(JSON.stringify({ total: 0, page: 1, perPage: 50, items: [] }))
    }) as unknown as typeof fetch
    await createFilterApi(false, f).filter(buildFilterQuery(emptyFilterForm(), [], null) as never)
    await createFilterApi(false, f).attrDefs('STR.BLD').catch(() => undefined)
    await expect(createFilterApi(true, f).filter(buildFilterQuery(emptyFilterForm(), [], null) as never)).rejects.toThrow('狀態只能在編輯頁篩選')
    expect(urls).toEqual(['/api/filter', '/api/types/STR.BLD/attr-defs', '/api/edit/filter'])
  })
})
