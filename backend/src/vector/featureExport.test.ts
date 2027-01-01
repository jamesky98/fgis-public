// 系統圖徵匯出（0112；開發期程第 12 項）：輸入檢查、資料庫的列組成輸出的圖層與欄位。選圖徵的規則在資料庫（冒煙測試第 291～294 項）
import { describe, expect, it } from 'vitest'
import type pg from 'pg'
import { BASE_FIELDS, buildExportRequest, parseFeatureExport, PgFeatureExportRepo, type ExportRow } from './featureExport'

const BBOX = [120.6, 24.1, 120.7, 24.2]
const OUT = { format: 'gpkg', srs: 3826, encoding: 'utf8', name: '匯出' }

describe('匯出的輸入檢查', () => {
  it('count：條件照篩選工具（編輯者可以選狀態）；篩選結果不帶範圍，目前畫面要有範圍', () => {
    const r = parseFeatureExport({ mode: 'count', scope: 'filter', cond: { types: ['LMK.LIFE'], statuses: ['active', 'inactive'] }, bbox: BBOX })
    expect(r).toMatchObject({ mode: 'count', query: { scope: 'filter', bbox: null, layers: null, cond: { types: ['LMK.LIFE'], statuses: ['active', 'inactive'] } } })
    expect('view' in (r as { query: { cond: object } }).query.cond).toBe(false)
    expect(parseFeatureExport({ mode: 'count', scope: 'view', bbox: BBOX, layers: ['building:area', 'transport:line'] }))
      .toMatchObject({ query: { scope: 'view', bbox: BBOX, layers: ['building:area', 'transport:line'] } })
    expect(parseFeatureExport({ mode: 'count', scope: 'view' })).toEqual({ error: '地圖範圍格式不正確' })
    expect(parseFeatureExport({ mode: 'count', scope: 'view', bbox: [120.7, 24.1, 120.6, 24.2] })).toEqual({ error: '地圖範圍格式不正確' })
  })
  it('範圍、模式、圖層的格式不對都擋；條件不對照篩選工具的訊息', () => {
    expect(parseFeatureExport({ mode: 'list', scope: 'filter' })).toHaveProperty('error')
    expect(parseFeatureExport({ mode: 'count', scope: 'all' })).toEqual({ error: '匯出的範圍只能是篩選結果或目前畫面' })
    expect(parseFeatureExport({ mode: 'count', scope: 'filter', layers: ['building'] })).toEqual({ error: '圖層格式不正確' })
    expect(parseFeatureExport({ mode: 'count', scope: 'filter', layers: ['building:polygon'] })).toEqual({ error: '圖層格式不正確' })
    expect(parseFeatureExport({ mode: 'count', scope: 'filter', cond: { types: ['bad code'] } })).toEqual({ error: '分類格式不正確' })
  })
  it('export：格式、坐標系統、編碼、檔名、圖層與欄位的輸出名稱、屬性欄位', () => {
    const ok = parseFeatureExport({ mode: 'export', scope: 'filter', ...OUT, layerNames: { 'building:area': '建物' }, fieldNames: { name: '名稱', a12: '樓層' },
      attrFields: [{ id: 12, name: '地上樓層', dataType: 'integer' }] })
    expect(ok).toMatchObject({ mode: 'export', out: { format: 'gpkg', layerNames: { 'building:area': '建物' }, fieldNames: { name: '名稱', a12: '樓層' },
      attrFields: [{ id: 12, name: '地上樓層', dataType: 'integer' }] } })
    expect(parseFeatureExport({ mode: 'export', scope: 'filter', ...OUT, format: 'kml' })).toHaveProperty('error')
    expect(parseFeatureExport({ mode: 'export', scope: 'filter', ...OUT, srs: 3857 })).toHaveProperty('error')
    expect(parseFeatureExport({ mode: 'export', scope: 'filter', ...OUT, fieldNames: { geom: 'x' } })).toEqual({ error: '欄位名稱格式不正確' })
    expect(parseFeatureExport({ mode: 'export', scope: 'filter', ...OUT, fieldNames: { error: 'x' } })).toEqual({ error: '欄位名稱格式不正確' })
    expect(parseFeatureExport({ mode: 'export', scope: 'filter', ...OUT, layerNames: { building: 'x' } })).toEqual({ error: '圖層名稱格式不正確' })
    expect(parseFeatureExport({ mode: 'export', scope: 'filter', ...OUT, attrFields: [{ id: 1, name: 'x', dataType: 'geometry' }] })).toEqual({ error: '屬性欄位格式不正確' })
  })
})

const row = (o: Partial<ExportRow>): ExportRow => ({
  feature_id: '1', layer: 'landmark_point', dim: 'point', role: 'anchor', geojson: '{"type":"Point","coordinates":[217000,2670000]}',
  name: null, short_name: null, name_en: null, type_code: 'LMK.X', type_path: '地標 › X', status: '使用中',
  exist_from: null, exist_to: null, town: '中區', village: null, attrs: null, ...o,
})

describe('資料庫的列組成輸出的圖層與欄位', () => {
  // 反過來排：建物先出現、地標的第二筆才有屬性，免得「第一筆」蒙對
  const rows: ExportRow[] = [
    row({ feature_id: '30', layer: 'building', dim: 'area', role: 'footprint', name: '大樓',
      geojson: '{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]]]}' }),
    row({ feature_id: '10', name: '甲', attrs: null }),
    row({ feature_id: '20', name: '乙乙乙乙', short_name: '乙', exist_from: '2020-05', attrs: { 5: 7, 6: '甲型', 9: 'x' } }),
  ]
  const out = {
    format: 'gpkg' as const, srs: 3826 as const, encoding: 'utf8' as const, name: '匯出',
    layerNames: { 'landmark_point:point': '地標' }, fieldNames: { name: 'NAME' },
    attrFields: [{ id: 5, name: '數', dataType: 'integer' }, { id: 6, name: '型', dataType: 'code' }, { id: 7, name: '沒人用', dataType: 'text' }],
  }
  it('每個「圖層:點線面」一層；名稱照給的、沒給的用圖層與點線面；基本欄位＋這一層有值的屬性欄位', () => {
    const r = buildExportRequest(rows, out)
    if ('error' in r) throw new Error(r.error)
    expect(r.layers.map((l) => l.name)).toEqual(['building_area', '地標'])
    const [b, l] = r.layers
    expect(b.fields.map((f) => f.name)).toEqual(BASE_FIELDS.map((f) => (f.key === 'name' ? 'NAME' : f.key)))
    expect(l.fields.slice(BASE_FIELDS.length).map((f) => [f.name, f.type])).toEqual([['數', 'int'], ['型', 'text']])
    // 沒列在 attrFields 的（9）不輸出；沒值的列留空
    expect(l.features.map((f) => f.p.slice(BASE_FIELDS.length))).toEqual([[null, null], [7, '甲型']])
    expect(l.features[1].p.slice(0, 8)).toEqual([20, '乙乙乙乙', '乙', null, 'LMK.X', '地標 › X', '使用中', '2020-05'])
    expect(b.features[0].g).toEqual({ type: 'Polygon', coordinates: [[[0, 0], [1, 0], [1, 1], [0, 0]]] })
    expect(r.layers.every((x) => x.located)).toBe(true)
  })
  it('分類路徑的「›」Big5 沒有：只有 Big5 的 Shapefile 換成「＞」，每一層都換；名稱裡的不動', () => {
    const typeOf = (format: 'gpkg' | 'shp', encoding: 'utf8' | 'big5', type_path: string | null = '建物 › 建物 › 大廈') => {
      const r = buildExportRequest([row({ type_path, name: '甲 › 乙' })], { ...out, format, encoding })
      if ('error' in r) throw new Error(r.error)
      return [r.layers[0].features[0].p[5], r.layers[0].features[0].p[1]]
    }
    expect(typeOf('shp', 'big5')).toEqual(['建物 ＞ 建物 ＞ 大廈', '甲 › 乙'])
    expect(typeOf('shp', 'utf8')).toEqual(['建物 › 建物 › 大廈', '甲 › 乙'])
    expect(typeOf('gpkg', 'big5')).toEqual(['建物 › 建物 › 大廈', '甲 › 乙'])
    expect(typeOf('shp', 'big5', null)[0]).toBeNull()
  })
  it('文字寬度（位元組；GDAL 的 character(n) 照 UTF-8 的位元組截）：中文一律算 3，選 Big5 也是；型別不合的值當成沒有值', () => {
    const nameW = (fmt: 'gpkg' | 'shp', enc: 'utf8' | 'big5') => {
      const r = buildExportRequest(rows, { ...out, format: fmt, encoding: enc, layerNames: { 'landmark_point:point': '地標', 'building:area': '建物' } })
      if ('error' in r) throw new Error(r.error)
      return r.layers[1].fields[1].width
    }
    expect([nameW('gpkg', 'utf8'), nameW('shp', 'utf8'), nameW('shp', 'big5')]).toEqual([12, 12, 12])
    const long = buildExportRequest([row({ name: '字'.repeat(100) })], { ...out, format: 'shp' })
    if ('error' in long) throw new Error(long.error)
    expect(long.layers[0].fields[1].width).toBe(254)   // DBF 的上限
    const r = buildExportRequest([row({ attrs: { 5: 'abc', 6: 3 } })], out)
    if ('error' in r) throw new Error(r.error)
    expect(r.layers[0].features[0].p.slice(BASE_FIELDS.length)).toEqual([null, '3'])
  })
  it('坐標系統可以選 UTM，不在清單的擋下', () => {
    const body = { mode: 'export', scope: 'filter', format: 'gpkg', encoding: 'utf8', name: 'x' }
    expect(parseFeatureExport({ ...body, srs: 32651 })).toMatchObject({ out: { srs: 32651 } })
    for (const srs of [32661, 3857]) expect(parseFeatureExport({ ...body, srs })).toEqual({ error: expect.stringContaining('坐標系統') })
  })
  it('輸出的坐標來源（0131）：輸出經緯度、UTM 時是 4326，TM2、TWD67 由資料庫先轉 3826', async () => {
    const from = ([4326, 3826, 3828, 32737] as const).map((srs) => { const r = buildExportRequest(rows, { ...out, srs }); return 'error' in r ? r.error : r.from })
    expect(from).toEqual([4326, 3826, 3826, 4326])
    const sqls: string[] = []
    const query = async (sql: string) => { sqls.push(sql); return { rows: sql.includes('export_features') ? [{ feature_id: 1, geojson: 'LL', ...(sql.includes('geojson_tm2') ? { geojson_tm2: 'TM' } : {}) }] : [] } }
    const repo = new PgFeatureExportRepo({ connect: async () => ({ query, release: () => undefined }) } as unknown as pg.Pool)
    const q = { scope: 'filter' as const, cond: {}, bbox: null, layers: null } as never
    expect(await repo.rows(q, 5, 'a', 4326)).toEqual([{ feature_id: 1, geojson: 'LL' }])
    expect(await repo.rows(q, 5, 'a', 3826)).toEqual([{ feature_id: 1, geojson: 'TM' }])
    expect(sqls.filter((x) => x.includes('3826'))).toHaveLength(1)
  })
  it('輸出的檢查照向量檔輸出（parseExportRequest）：Shapefile 欄位寬度、名稱重複都擋', () => {
    expect(buildExportRequest(rows, { ...out, fieldNames: { name: 'id' } })).toHaveProperty('error')
  })
})
