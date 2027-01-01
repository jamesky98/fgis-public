import { describe, expect, it } from 'vitest'
import { t } from '@/shared/i18n'
import { cutBytes, exportLayerOf, exportRows, layerOutName, safeName, shpNameProblems, shpNames, textWidths } from './vectorExport'
import { Work, type FieldDef } from './vectorWork'

const f = (key: string, name: string, type: FieldDef['type'] = 'text', width = 0): FieldDef => ({ key, name, type, width, precision: 0 })

describe('Shapefile 的欄位名稱（決策紀錄第 43 條）', () => {
  it('依位元組截短、不切半個字：UTF-8 中文 3 個字、Big5 5 個字', () => {
    expect(cutBytes('公告發布日期', 10, 'utf8')).toBe('公告發')
    expect(cutBytes('公告發布日期', 10, 'big5')).toBe('公告發布日')
    expect(cutBytes('PLAN_AREA_M2', 10, 'utf8')).toBe('PLAN_AREA_')
  })
  it('沒超過的照原名；超過的截短；截短後撞名的尾巴換成 _1（不分大小寫，也避開沒截的名稱）', () => {
    const names = shpNames([f('a', 'PLAN_AREA_M2'), f('b', 'PLAN_AREA_HA'), f('c', 'plan_area_'), f('d', '公告發布日期'), f('e', 'OK')], 'utf8')
    expect(names.map((n) => n.out)).toEqual(['PLAN_ARE_1', 'PLAN_ARE_2', 'plan_area_', '公告發', 'OK'])
    expect(names[3]).toMatchObject({ name: '公告發布日期', bytes: 18 })
  })
  it('換成 Big5 時中文名稱可以留比較長', () => {
    expect(shpNames([f('d', '公告發布日期')], 'big5')[0].out).toBe('公告發布日')
  })
  it('使用者改過的名稱照用、先佔名字', () => {
    const names = shpNames([f('a', 'PLAN_AREA_M2'), f('b', 'PLAN_AREA_HA')], 'utf8', { b: 'PLAN_AREA_' })
    expect(names.map((n) => n.out)).toEqual(['PLAN_ARE_1', 'PLAN_AREA_'])
  })
  it('問題：空白、太長、撞名', () => {
    const p = shpNameProblems([
      { key: 'a', name: 'A', bytes: 1, out: '' },
      { key: 'b', name: 'B', bytes: 1, out: '這個名稱太長了' },
      { key: 'c', name: 'C', bytes: 1, out: 'x' },
      { key: 'd', name: 'D', bytes: 1, out: 'X' },
    ], 'utf8')
    expect(p).toEqual([t('edit.vexport.nameEmpty', { name: 'A' }), t('edit.vexport.nameTooLong', { name: '這個名稱太長了', n: 21 }), t('edit.vexport.nameDuplicate', { name: 'X' })])
    expect(new Set(p).size).toBe(3)
    expect(shpNameProblems(shpNames([f('a', '公告發布日期'), f('b', '公告發布時間')], 'utf8'), 'utf8')).toEqual([])
  })
})

describe('文字欄寬與要送的內容', () => {
  const work = () => new Work([f('o0', 'NAME', 'text', 4), f('o1', 'N', 'int', 4)], [
    { NAME: 'AB', N: 1 }, { NAME: '第三種住宅區', N: 2 }, { NAME: null, N: null },
  ])
  it('寬度取原本與內容最長的大者，一律照 UTF-8 算（GDAL 的 CAST 照 UTF-8 截，Big5 輸出也一樣）；只看要輸出的列', () => {
    const w = work()
    expect(textWidths(w, [0, 1, 2], 'shp').widths).toEqual({ o0: 18 })
    expect(textWidths(w, [0], 'shp').widths).toEqual({ o0: 4 })
  })
  it('Shapefile 超過 254 位元組的列出來（會被截掉）；GeoPackage 可以更寬、不列', () => {
    const w = work()
    w.setCells([{ row: 0, key: 'o0', value: '字'.repeat(100) }])
    const r = textWidths(w, [0], 'shp')
    expect(r.widths.o0).toBe(254)
    expect(r.over).toEqual([{ name: 'NAME', bytes: 300 }])
    expect(textWidths(w, [0], 'gpkg')).toEqual({ widths: { o0: 300 }, over: [] })
  })
  it('每筆的幾何從平面坐標來、對位過的套轉換；值照欄位順序；沒有幾何的略過；名稱與寬度照給的', () => {
    const w = work()
    w.moveField(1, 0)
    const plane = { features: [
      { geometry: { type: 'Point', coordinates: [100, 200] } },
      { geometry: { type: 'LineString', coordinates: [[1, 2], [3, 4]] } },
      { geometry: null },
    ] }
    const l = exportLayerOf({ name: 'x', work: w, plane, rows: [1, 0, 2], located: true, forward: ([x, y]) => [x + 1000, y + 2000], srid: 3826, outSrs: 3826, names: { o0: '名稱' }, widths: { o0: 18 } })
    expect(l.fields).toEqual([{ name: 'N', type: 'int', width: 4, precision: 0 }, { name: '名稱', type: 'text', width: 18, precision: 0 }])
    expect(l.features).toEqual([
      { g: { type: 'LineString', coordinates: [[1001, 2002], [1003, 2004]] }, p: [2, '第三種住宅區'] },
      { g: { type: 'Point', coordinates: [1100, 2200] }, p: [1, 'AB'] },
    ])
    // 沒對位過：原值
    expect(exportLayerOf({ name: 'x', work: w, plane, rows: [0], located: false, forward: null, srid: 3826, outSrs: 3826 }).features[0].g).toEqual({ type: 'Point', coordinates: [100, 200] })
  })
  it('坐標系統（F2）：UTM 圖層照 UTM 送；輸出 TWD67 的先換成 TWD97 TM2（GDAL 直接轉會偏約 830 m）', () => {
    const w = work()
    const plane = { features: [{ geometry: { type: 'Point', coordinates: [265781.7, 2669820.9] } }, { geometry: null }, { geometry: null }] }
    const go = (srid: number, outSrs: number, located = true) => exportLayerOf({ name: 'x', work: w, plane, rows: [0], located, forward: null, srid, outSrs })
    expect([go(32651, 32651).srid, go(32651, 32651).features[0].g.coordinates]).toEqual([32651, [265781.7, 2669820.9]])
    expect(go(32651, 4326).srid).toBe(32651)
    const b = go(32651, 3828)
    const c = b.features[0].g.coordinates as number[]
    expect(b.srid).toBe(3826)
    expect(Math.hypot(c[0] - 219042.31, c[1] - 2668729.34)).toBeLessThan(0.1)
    expect(go(32651, 3828, false).features[0].g.coordinates).toEqual([265781.7, 2669820.9])   // 沒對位的照原值
  })
  it('檔名：不能用的字換成底線；單一圖層用檔名、多圖層加圖層名', () => {
    expect(safeName('a/b:c*?"<>|d')).toBe('a_b_c______d')
    expect(safeName('   ')).toBe('export')
    expect(layerOutName('都市計畫.shp', 'x', true)).toBe('都市計畫')
    expect(layerOutName('地形圖.dxf', '道路', false)).toBe('地形圖_道路')
  })
})

describe('Shapefile 依幾何分檔', () => {
  const SUF = { point: '_點', line: '_線', polygon: '_面' }
  it('點與多點、線與多線、面與多面各一組；集合略過並回筆數；沒有的不產生', async () => {
    const { splitByFamily } = await import('./vectorExport')
    const l = { name: '地形圖_0', located: true, fields: [], features: [
      { g: { type: 'Point' }, p: [] }, { g: { type: 'MultiPoint' }, p: [] }, { g: { type: 'MultiLineString' }, p: [] },
      { g: { type: 'GeometryCollection' }, p: [] },
    ] }
    const r = splitByFamily(l, SUF)
    expect(r.layers.map((x) => [x.name, x.features.length])).toEqual([['地形圖_0_點', 2], ['地形圖_0_線', 1]])
    expect(r.skipped).toBe(1)
  })
  it('名稱不重複（不分大小寫）、副檔名', async () => {
    const { outputExt, uniqueNames } = await import('./vectorExport')
    expect(uniqueNames([{ name: 'A' }, { name: 'a' }, { name: 'A' }]).map((x) => x.name)).toEqual(['A', 'a_2', 'A_3'])
    expect([outputExt('shp', 1), outputExt('geojson', 1), outputExt('geojson', 2), outputExt('gpkg', 3)]).toEqual(['.zip', '.geojson', '.zip', '.gpkg'])
  })
})

describe('輸出的列（V2）', () => {
  it('刪除的不輸出；選到的照列號排；新增的列照樣輸出', () => {
    const plane = { features: [{ geometry: null }, { geometry: null, deleted: true }, { geometry: null }, { geometry: null }] }
    expect(exportRows(plane, new Set(), 'all')).toEqual([0, 2, 3])
    expect(exportRows(plane, new Set([3, 1, 0]), 'selected')).toEqual([0, 3])
    // 選取裡留著已經不存在的列（復原了新增）也不輸出
    expect(exportRows(plane, new Set([9]), 'selected')).toEqual([])
  })
})
