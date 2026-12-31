import { describe, expect, it } from 'vitest'
import type { ReviewFeatureDiff, ReviewFeatureState } from '@/shared/edit/api'
import { attrChanges, diffKind, diffSummary, fieldChanges, opLabelText, overlayItems, shapeChanges } from './reviewDiff'

const pt = (x: number) => ({ type: 'Point' as const, coordinates: [x, 24] })
function state(p: Record<string, unknown>, shapes: [number, number, string?][] = [[10, 120]], attrs: [string, number, unknown][] = []): ReviewFeatureState {
  return {
    feature: { type: 'Feature', id: 1, geometry: null, properties: { name: '甲', typeCode: 'LMK.A', extraTypes: [], status: 'active', ...p } },
    shapes: shapes.map(([id, x, role]) => ({ type: 'Feature', id, geometry: pt(x), properties: { id, role: role ?? 'anchor', asShape: null } })),
    attrs: attrs.length
      ? [{ typeCode: 'LMK.A', typeName: '甲類', isPrimary: true, path: [], fields: attrs.map(([name, id, value]) => ({ id, name, value, label: null })) }]
      : null,
  } as unknown as ReviewFeatureState
}
const d = (before: ReviewFeatureState, after: ReviewFeatureState): ReviewFeatureDiff => ({ id: 1, before, after })

describe('diffKind', () => {
  it('新增、結束、讀不到、修改、沒變', () => {
    expect(diffKind(d(null, state({})))).toBe('added')
    expect(diffKind(d(state({}), state({ status: 'closed' })))).toBe('ended')
    expect(diffKind(d(state({}), null))).toBe('removed')
    expect(diffKind({ ...d(state({}), null), mergedInto: { id: 5, name: null } })).toBe('merged')
    expect(diffKind(d(state({}), state({ name: '乙' })))).toBe('modified')
    expect(diffKind(d(state({}), state({})))).toBe('same')
  })
  it('原本就不是使用中、之後也不是：算修改不算結束', () => {
    expect(diffKind(d(state({ status: 'closed' }), state({ status: 'closed', name: '乙' })))).toBe('modified')
  })
  it('只有形狀或只有分類屬性變了也是修改', () => {
    expect(diffKind(d(state({}), state({}, [[10, 121]])))).toBe('modified')
    expect(diffKind(d(state({}, undefined, [['樓層', 5, 3]]), state({}, undefined, [['樓層', 5, 4]])))).toBe('modified')
  })
})

describe('fieldChanges', () => {
  it('只列有變的欄位；陣列、null 與沒有的欄位比內容', () => {
    const c = fieldChanges(d(state({ extraTypes: ['B'], shortName: null }), state({ extraTypes: ['B'], name: '乙', locatedIn: 5 })))
    expect(c).toEqual([{ key: 'name', before: '甲', after: '乙' }, { key: 'locatedIn', before: null, after: 5 }])
  })
  it('空陣列、空字串與沒有值算同一個；0 不是沒有值', () => {
    expect(fieldChanges(d(state({ extraTypes: [], shortName: '' }), state({ extraTypes: null, shortName: null })))).toEqual([])
    expect(fieldChanges(d(state({ shapeZoom: null }), state({ shapeZoom: 0 })))).toHaveLength(1)
  })
  it('新增的一筆：每個有值的欄位都列（前面是 null）', () => {
    const c = fieldChanges(d(null, state({})))
    expect(c.map((x) => x.key)).toEqual(['name', 'typeCode', 'status'])   // 次要分類是空的：不列
    expect(c.every((x) => x.before === null)).toBe(true)
  })
})

describe('attrChanges', () => {
  it('改值、新填、清掉；沒變的不列', () => {
    const c = attrChanges(d(state({}, undefined, [['樓層', 5, 3], ['結構', 6, 'RC'], ['用途', 7, null]]), state({}, undefined, [['樓層', 5, 4], ['結構', 6, 'RC'], ['用途', 7, '住宅']])))
    expect(c.map((x) => [x.name, x.before, x.after])).toEqual([['樓層', 3, 4], ['用途', null, '住宅']])
  })
  it('換了分類、舊分類的欄位不見了：列出舊值 → 沒有值', () => {
    const c = attrChanges(d(state({}, undefined, [['樓層', 5, 3]]), state({ typeCode: 'LMK.B' })))
    expect(c.map((x) => [x.name, x.before, x.after])).toEqual([['樓層', 3, null]])
  })
  it('0 與 false 不是「沒有值」', () => {
    expect(attrChanges(d(state({}, undefined, [['樓層', 5, null]]), state({}, undefined, [['樓層', 5, 0]])))).toHaveLength(1)
    expect(attrChanges(d(state({}, undefined, [['樓層', 5, 0]]), state({}, undefined, [['樓層', 5, 0]])))).toHaveLength(0)
  })
})

describe('shapeChanges', () => {
  it('新增、拿掉、移動；沒動的不列（依形狀編號配對，與順序無關）', () => {
    const c = shapeChanges(d(state({}, [[11, 1], [10, 120], [12, 5]]), state({}, [[13, 9], [10, 120], [11, 2]])))
    expect(c.map((x) => [x.id, x.change])).toEqual([[11, 'changed'], [12, 'removed'], [13, 'added']])
  })
  it('角色改了也算變', () => {
    expect(shapeChanges(d(state({}, [[10, 1, 'anchor']]), state({}, [[10, 1, 'entrance']])))).toHaveLength(1)
  })
})

describe('overlayItems', () => {
  it('新增：草稿的形狀標 added；正式資料沒有', () => {
    expect(overlayItems([d(null, state({}))]).map((o) => o.mode)).toEqual(['added'])
  })
  it('移動一個形狀：舊位置 before、新位置 modified；沒動的形狀不畫', () => {
    const o = overlayItems([d(state({}, [[10, 1], [11, 5]]), state({}, [[10, 2], [11, 5]]))])
    expect(o.map((x) => [x.shapeId, x.mode, (x.geometry as { coordinates: number[] }).coordinates[0]])).toEqual([[10, 'before', 1], [10, 'modified', 2]])
  })
  it('只改屬性：畫草稿的全部形狀（看得到是哪一筆）', () => {
    expect(overlayItems([d(state({}, [[10, 1], [11, 5]]), state({ name: '乙' }, [[10, 1], [11, 5]]))]).map((x) => x.mode)).toEqual(['modified', 'modified'])
  })
  it('結束：只畫正式資料的位置，標 ended；沒變的不畫', () => {
    expect(overlayItems([d(state({}), state({ status: 'closed' }))]).map((x) => x.mode)).toEqual(['ended'])
    expect(overlayItems([d(state({}), state({}))])).toEqual([])
  })
  it('被合併、讀不到的：畫正式資料的位置，標 ended（不是「修改前」）', () => {
    expect(overlayItems([{ ...d(state({}), null), mergedInto: { id: 5, name: '甲' } }]).map((x) => x.mode)).toEqual(['ended'])
    expect(overlayItems([d(state({}), null)]).map((x) => x.mode)).toEqual(['ended'])
  })
})

it('diffSummary', () => {
  expect(diffSummary([d(null, state({})), d(state({}), state({ name: '乙' })), d(state({}), state({})), d(state({}), state({ status: 'x' }))]))
    .toEqual({ added: 1, ended: 1, merged: 0, removed: 0, modified: 1 })
})

describe('opLabelText', () => {
  it('一般的存檔照語句的種類', () => {
    expect(opLabelText('INSERT edit.feature')).toBe('新增圖徵')
  })
  it('形狀操作、群組、重複、屬性、機敏', () => {
    const want: Record<string, string> = {
      set_group: '加入或移出群組',
      mark_duplicate: '標為重複',
      unmark_duplicate: '取消重複',
      close_with_parts: '連同子圖徵一起結束',
      shape_cut: '截斷',
      shape_join: '接合',
      shape_merge_area: '合併面',
      shape_collect: '併成多塊',
      shape_split: '拆開',
      cut_junction: '截路口',
      patch_class_attrs: '修改屬性欄位',
      set_feature_sensitive: '標記或取消機敏',
      remove_shape: '拿掉形狀',
    }
    for (const [fn, text] of Object.entries(want)) expect(opLabelText(`edit.${fn}`)).toBe(text)
  })
  it('後端編輯會呼叫的 edit 函式都有名稱（新增操作時不會露出函式名稱）', () => {
    // 只讀的，或跟在別的寫入後面、不會當成名稱的
    const notOps = new Set(['feature_relations', 'feature_shapes', 'locate_feature', 'active_parts_of', 'options', 'shapes_in_view', 'layer_links',
      'reject_occupant', 'junction_info', 'feature_attrs', 'feature_sensitive'])
    const src = Object.values(import.meta.glob(['../../../backend/src/{edit/edit,edit/generic,attrs/attrs,sensitive/sensitive}.ts'],
      { query: '?raw', import: 'default', eager: true }) as Record<string, string>)
    expect(src.length).toBe(4)
    const fns = new Set(src.flatMap((s) => [...s.matchAll(/SELECT edit\.(\w+)\s*\(|FROM edit\.(\w+)\s*\(|'edit\.(\w+)'/g)].map((m) => m[1] ?? m[2] ?? m[3])))
    const ops = [...fns].filter((f) => !notOps.has(f))
    expect(ops.length).toBeGreaterThanOrEqual(13)
    expect(ops.filter((f) => opLabelText(`edit.${f}`).startsWith('其他操作'))).toEqual([])
  })
  it('匯入相關（0139）：資料庫記代碼與數量，依語言顯示', () => {
    expect(opLabelText('import_run:12')).toBe('匯入 12 列')
    expect(opLabelText('import_undo')).toBe('撤銷匯入')
    expect(opLabelText('import_resolve_take:3')).toBe('匯入的差異：採用新值（3 筆）')
    expect(opLabelText('import_resolve_keep:1')).toBe('匯入的差異：保留現值（1 筆）')
    expect(opLabelText('import_bogus')).toBe('其他操作（import_bogus）')
  })
})
