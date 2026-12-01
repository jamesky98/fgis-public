// 資料庫裡名稱的英文（0109；決策紀錄第 40 條 L3）：英文介面有英文就用、沒有用中文；其他語言一律中文
import { afterEach, describe, expect, it } from 'vitest'
import zhTW from '@/locales/zh-TW.yaml'
import { codeItemName, dbName, joinPlace, placeName, setDbNamesForTest, setMessagesForTest, typePathNames } from './i18n'
import { localizeClasses, localizeDef, type ClassAttrs } from './attrs'
import { itemSubtitle, localizeOptions, type FilterItem } from './map/filter'
import { describeHit, type SearchHit } from './map/search'

const NAMES = {
  types: { LMK: 'Landmarks', 'LMK.LIFE': 'Daily life', 'LMK.9950100': 'Shopping', 'LMK.LIFE.HYPER': 'Hypermarkets' },
  // 代碼與階層脫鉤（0031）：LMK.LIFE.HYPER 的上層是 LMK.9950100，不是 LMK.LIFE
  typeParents: { 'LMK.LIFE': 'LMK', 'LMK.9950100': 'LMK', 'LMK.LIFE.HYPER': 'LMK.9950100' },
  statuses: { inactive: 'Closed' },
  attrs: { '7': 'Floors' },
  codeItems: { structure: { RC: 'Reinforced concrete' } },
  towns: { '66000010': 'Central District' },
  villages: { '66000010005': 'Guangfu Vil.' },
  placeCodes: { 中區: '66000010', '中區|光復里': '66000010005' },
}
const EN = { 'common.sep': ' · ' }

afterEach(() => {
  setMessagesForTest('zh-TW', zhTW)
  setDbNamesForTest({})
})

describe('資料庫裡的名稱', () => {
  it('有英文就用、沒有照中文；沒有代碼照中文', () => {
    setMessagesForTest('en', EN)
    setDbNamesForTest(NAMES)
    expect(dbName('types', 'LMK', '地標')).toBe('Landmarks')
    expect(dbName('types', 'LMK.GOV', '政府機關')).toBe('政府機關')
    expect(dbName('attrs', 7, '地上樓層')).toBe('Floors')
    expect(dbName('statuses', null, '停用')).toBe('停用')
    expect(codeItemName('structure', 'RC', '鋼筋混凝土')).toBe('Reinforced concrete')
    expect(codeItemName('structure', 'SRC', '鋼骨')).toBe('鋼骨')
  })

  it('分類路徑依上層的對照找代碼（不是代碼切段）；層數對不上照中文', () => {
    setMessagesForTest('en', EN)
    setDbNamesForTest(NAMES)
    expect(typePathNames('LMK.LIFE.HYPER', ['地標', '購物', '量販店'])).toEqual(['Landmarks', 'Shopping', 'Hypermarkets'])
    expect(typePathNames('LMK.LIFE.HYPER', ['地標', '量販店'])).toEqual(['地標', '量販店'])
  })

  it('鄉鎮市區與村里：英文是「村里, 鄉鎮市區」；繁中照原樣接；同名查不到的照中文', () => {
    expect(placeName('中區', '光復里')).toBe('中區光復里')
    expect(joinPlace('中區', '光復里')).toBe('中區光復里')
    setMessagesForTest('en', EN)
    setDbNamesForTest(NAMES)
    expect(placeName('中區', '光復里')).toBe('Guangfu Vil., Central District')
    expect(placeName('中區', null)).toBe('Central District')
    expect(placeName('中區', '柳川里')).toBe('柳川里, Central District')
    expect(placeName(null, null)).toBe('')
  })

  it('其他語言（如日文）沒有載入英文名稱：一律中文', () => {
    setMessagesForTest('ja', {})
    expect(placeName('中區', '光復里')).toBe('中區光復里')
    expect(dbName('types', 'LMK', '地標')).toBe('地標')
  })

  it('屬性：分類路徑、欄位名稱、所屬分類、代碼型的值與選項換成英文', () => {
    setMessagesForTest('en', EN)
    setDbNamesForTest(NAMES)
    const field = {
      id: 7, ownerCode: 'LMK', ownerName: '地標', code: 'floors', name: '地上樓層', dataType: 'code' as const, codeList: 'structure',
      required: false, unit: null, minValue: null, maxValue: null, maxLength: null, note: null,
      items: [{ code: 'RC', name: '鋼筋混凝土' }, { code: 'SRC', name: '鋼骨' }], value: 'RC', label: '鋼筋混凝土',
    }
    const cs: ClassAttrs[] = [{ typeCode: 'LMK.LIFE.HYPER', typeName: '量販店', isPrimary: true, path: ['地標', '購物', '量販店'], fields: [field] }]
    const [c] = localizeClasses(cs)
    expect([c.typeName, c.path, c.fields[0].name, c.fields[0].ownerName, c.fields[0].label]).toEqual(
      ['Hypermarkets', ['Landmarks', 'Shopping', 'Hypermarkets'], 'Floors', 'Landmarks', 'Reinforced concrete'])
    expect(localizeDef(field).items).toEqual([{ code: 'RC', name: 'Reinforced concrete' }, { code: 'SRC', name: '鋼骨' }])
    expect(cs[0].fields[0].name).toBe('地上樓層')   // 原本的不動
  })

  it('篩選：選項與清單的說明換成英文', () => {
    setMessagesForTest('en', EN)
    setDbNamesForTest(NAMES)
    const o = localizeOptions({
      types: [{ code: 'LMK', name: '地標', parent: null }],
      towns: [{ code: '66000010', name: '中區', villages: [{ code: '66000010005', name: '光復里' }] }],
      statuses: [{ code: 'inactive', name: '停用／歇業' }],
    })
    expect([o.types[0].name, o.towns[0].name, o.towns[0].villages[0].name, o.statuses![0].name])
      .toEqual(['Landmarks', 'Central District', 'Guangfu Vil.', 'Closed'])
    const item = { typeCode: 'LMK', typeName: '地標', townName: '中區', villageName: '光復里', status: 'inactive', statusName: '停用／歇業' } as FilterItem
    expect(itemSubtitle(item, true)).toBe('Landmarks · Guangfu Vil., Central District · Closed')
  })

  it('搜尋結果的說明換成英文', () => {
    setMessagesForTest('en', EN)
    setDbNamesForTest(NAMES)
    const hit = { id: 1, name: 'A', match: 'name', matchedName: null, typeCode: 'LMK', typeName: '地標', townName: '中區', villageName: '光復里' } as unknown as SearchHit
    expect(describeHit(hit).subtitle).toBe('Landmarks · Guangfu Vil., Central District')
  })
})
