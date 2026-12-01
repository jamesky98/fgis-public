import { describe, expect, it } from 'vitest'
import type { ClassAttrs } from '@/shared/attrs'
import type { Shape } from '@/shared/edit/api'
import { classRows, shapeNote, sharedNote, type ClassTreeInput } from './classTree'

const sh = (geomId: number, role: string, kind: Shape['kind'], extra: Partial<Shape> = {}): Shape =>
  ({ geomId, role, roleName: role, asShape: false, typeCode: 'LMK.EDU.UNIV', ownType: false, kind, parts: 1, size: null, bbox: [120, 24, 120, 24], ...extra })

const ROLES: Record<string, string[]> = {
  'LMK.EDU.UNIV': ['anchor', 'site', 'entrance'], 'LMK.PUB.PAV': ['anchor', 'entrance'], 'STR.BLD.SHED': ['anchor', 'footprint'],
  'WTR.RIVER': ['centerline', 'surface', 'anchor'],
}
const input = (more: Partial<ClassTreeInput>): ClassTreeInput => ({
  classes: [{ code: 'LMK.EDU.UNIV', label: '大專院校', isPrimary: true }], roles: (c) => ROLES[c] ?? [],
  shapes: [], attrs: [], adds: {}, closed: new Set(), isNew: false, ...more,
})
const labels = (rows: ReturnType<typeof classRows>) => rows.map((r) => '  '.repeat(r.level - 1) + r.label + (r.tag ? `［${r.tag}］` : ''))

describe('classRows（0063：屬性頁籤第 2 區的分類與形狀樹）', () => {
  it('只列分類允許的形狀種類；形狀標角色、面寫幾塊與面積；沒有的寫「還沒有」；「＋」只在主分類', () => {
    const attrs: ClassAttrs[] = [{ typeCode: 'LMK.EDU.UNIV', typeName: '大專院校', isPrimary: true, path: ['大專院校'],
      fields: [{ id: 5, code: 'school_code', name: '學校代碼', dataType: 'text' } as ClassAttrs['fields'][number]] }]
    const rows = classRows(input({
      shapes: [sh(70, 'anchor', 'pt'), sh(71, 'site', 'ar', { parts: 2, size: 520000 })], attrs, adds: { pt: '＋ 加出入口' },
    }))
    expect(labels(rows)).toEqual([
      '主分類', '  點', '    #70［主點］', '  面', '    #71［區塊］', '  屬性', '    學校代碼',
    ])
    expect(rows.find((r) => r.tag === '區塊')!.note).toBe('2 塊・520,000 m²')
    expect(rows.find((r) => r.label === '點')!.add).toBe('＋ 加出入口')
    expect(rows.find((r) => r.label === '屬性')!.count).toBe(1)
  })

  it('形狀依有效分類放：自己設了分類的（湖心亭的棚架面）放在那個次要分類底下；其餘跟著主分類', () => {
    const rows = classRows(input({
      classes: [{ code: 'LMK.PUB.PAV', label: '亭', isPrimary: true }, { code: 'STR.BLD.SHED', label: '棚架', isPrimary: false }],
      shapes: [sh(80, 'anchor', 'pt', { typeCode: 'LMK.PUB.PAV' }), sh(81, 'footprint', 'ar', { typeCode: 'STR.BLD.SHED', ownType: true })],
      adds: { ar: '＋ 不該出現' },
    }))
    expect(labels(rows)).toEqual([
      '主分類', '  點', '    #80［主點］', '  屬性',
      '次要分類', '  點', '  面', '    #81［建物面］', '  屬性',
    ])
    expect(rows.filter((r) => r.add).length).toBe(0)   // 主分類沒有面，次要分類不放「＋」
  })

  it('主分類改了還沒存：形狀跟著新的主分類；自己設的分類不在表單上了也跟著主分類；屬性說明存檔後才出現', () => {
    const rows = classRows(input({
      classes: [{ code: 'WTR.RIVER', label: '河川', isPrimary: true }],
      shapes: [sh(90, 'centerline', 'ln', { typeCode: 'WTR.CANAL', size: 1234 }), sh(91, 'centerline', 'ln', { typeCode: 'WTR.CANAL', asShape: true }),
               sh(92, 'surface', 'ar', { typeCode: 'WTR.OLD', ownType: true })],
    }))
    expect(labels(rows)).toEqual(['主分類', '  點', '  線', '    #90［一般］', '    #91［單線］', '  面', '    #92［河道面］', '  屬性'])
    expect(rows.find((r) => r.label === '屬性')!.note).toBe('分類改了：存檔後才出現')
  })

  it('新增中：不列形狀、群組寫「存檔後列出」、沒有「＋」；沒選主分類先提示', () => {
    const rows = classRows(input({ isNew: true, shapes: null, attrs: null, adds: { ar: '＋ 增加區塊' } }))
    expect(rows.find((r) => r.label === '面')!.note).toBe('存檔後列出')
    expect(rows.some((r) => r.add)).toBe(false)
    const none = classRows(input({ classes: [{ code: '', label: '', isPrimary: true }], isNew: true, shapes: null, attrs: null }))
    expect(none.map((r) => r.label)).toEqual(['主分類', '先選主分類：選了才列出能有的形狀與屬性'])
    expect(none[0].cls?.isPrimary).toBe(true)   // 主分類那一列照樣在（畫面放選單）
  })

  it('點到的形狀標出來；可以拿掉的形狀標 removable（a3：地標的區塊）', () => {
    const rows = classRows(input({ shapes: [sh(70, 'anchor', 'pt'), sh(71, 'site', 'ar', { size: 100 })], highlight: 71, removable: (s) => s.role === 'site' }))
    const site = rows.find((r) => r.tag === '區塊')!
    const anchor = rows.find((r) => r.tag === '主點')!
    expect([site.hit, site.removable, site.note]).toEqual([true, true, '點到的・100 m²'])
    expect([anchor.hit, anchor.removable]).toEqual([false, false])
  })

  it('共用的路口面（0088）：道路底下寫由誰畫、只能看；路口自己的寫幾條道路連結；沒有共用的沒有說明', () => {
    const road = sh(9, 'surface', 'ar', { size: 320, drawn: false, sharedWith: [{ id: 3, name: '甲路', drawn: false }, { id: 7, name: '甲路／乙路口', drawn: true }] })
    expect(sharedNote(road)).toBe('共用：「甲路／乙路口」的路口面，這裡只能看（按眼睛換選它）')
    const jx = sh(9, 'surface', 'ar', { drawn: true, sharedWith: [{ id: 3, name: '甲路', drawn: false }, { id: 4, name: '乙路', drawn: false }] })
    expect(sharedNote(jx)).toBe('共用：2 條道路一起連結，可以改頂點、不能做形狀操作')
    expect(sharedNote(sh(10, 'surface', 'ar', { drawn: true, sharedWith: null }))).toBe('')
    const rows = classRows(input({ classes: [{ code: 'WTR.RIVER', label: '', isPrimary: true }], shapes: [{ ...road, typeCode: 'WTR.RIVER' }] }))
    expect(rows.find((r) => r.kind === 'shape')!.note).toBe('320 m²・共用：「甲路／乙路口」的路口面，這裡只能看（按眼睛換選它）')
  })

  it('說明：線寫段數與長度；點沒有說明；收合的節點不列下層', () => {
    expect(shapeNote(sh(1, 'centerline', 'ln', { parts: 2, size: 1500 }))).toBe('2 段・1,500 m')
    expect(shapeNote(sh(2, 'anchor', 'pt'))).toBe('')
    const rows = classRows(input({ shapes: [sh(70, 'anchor', 'pt')], closed: new Set(['LMK.EDU.UNIV:pt']) }))
    expect(rows.some((r) => r.kind === 'shape')).toBe(false)
    expect(rows.find((r) => r.label === '點')!.expandable).toBe(true)
  })
})
