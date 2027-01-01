// 檢查規則、轉檔、安全限制的測試在套件 @jamesky98/gdal-vector；這裡檢查本站的接法、上限、訊息與狀態碼。
// 訊息和語言檔一致由前端 serverText.test.ts 檢查
import { writeFile } from 'node:fs/promises'
import { describe, expect, it } from 'vitest'
import { exportVector, parseExportRequest, type ExportRequest, type Runner } from './vectorExport.js'

const PT = { type: 'Point', coordinates: [217000, 2672000] }
const field = (o: object = {}) => ({ name: 'A', type: 'text', width: 10, precision: 0, ...o })
const layer = (o: object = {}) => ({ name: '分區', located: true, fields: [field()], features: [{ g: PT, p: ['x'] }], ...o })
const req = (o: object = {}) => ({ format: 'geojson', from: 3826, srs: 3826, encoding: 'utf8', name: 't', layers: [layer()], ...o }) as unknown as ExportRequest
const fakeGdal = (stderr = ''): Runner => async (_c, args) => { await writeFile(args[2], 'DATA'); return { stdout: '', stderr } }

describe('輸出向量檔：接到套件', () => {
  it('正確的照收、轉檔', async () => {
    const r = parseExportRequest(req({ name: 'a/b', from: undefined }))
    expect(r).toMatchObject({ name: 'a_b', from: 3826, layers: [{ name: '分區' }] })
    let args: string[] = []
    const out = await exportVector(r as ExportRequest, async (c, a) => { args = a; return fakeGdal()(c, a) })
    expect([out.data.toString(), out.contentType, out.warnings]).toEqual(['DATA', 'application/geo+json', []])
    expect(args).toContain('-if')   // 限定讀取器（安全）
  })

  it.each<[string, object]>([
    ['格式只能是 Shapefile、GeoJSON、GeoPackage', { format: 'kml' }],
    ['坐標系統只能選 TWD97 TM2、TWD97 經緯度、TWD67 TM2、UTM', { srs: 3857 }],
    ['送來的坐標只能是 TWD97 TM2 或經緯度', { from: 3828 }],
    ['經緯度的坐標只能輸出成經緯度或 UTM', { from: 4326 }],
    ['GeoJSON 只能輸出經緯度、TWD97 TM2、UTM', { srs: 3828 }],
    ['文字編碼只能選 UTF-8、Big5', { encoding: 'x' }],
    ['缺少檔名', { name: 1 }],
    ['沒有要輸出的圖層', { layers: [] }],
    ['圖層太多（最多 60 個）', { layers: Array(61).fill(layer()) }],
    ['圖層的內容不完整', { layers: [layer({ name: '' })] }],
    ['圖層的坐標系統只能是 TWD97 TM2、UTM、3857', { layers: [layer({ srid: 3828 })] }],
    ['TWD67 TM2 只能由 TWD97 TM2 輸出', { format: 'gpkg', srs: 3828, layers: [layer({ srid: 32651 })] }],
    ['欄位最多 255 個', { layers: [layer({ fields: Array(256).fill(field()) })] }],
    ['欄位名稱要有 1～64 個字', { layers: [layer({ fields: [field({ name: '' })] })] }],
    ['欄位「a"b」的名稱不能有雙引號、反斜線：請先改名再輸出', { layers: [layer({ fields: [field({ name: 'a"b' })] })] }],
    ['欄位「A」的型別不對', { layers: [layer({ fields: [field({ type: 'x' })] })] }],
    ['欄位「A」的長度或小數位不對', { layers: [layer({ fields: [field({ width: -1 })] })] }],
    ['欄位「A」重複', { layers: [layer({ fields: [field(), field()] })] }],
    ['圖徵的幾何或值不對', { layers: [layer({ features: [{ g: PT, p: [] }] })] }],
    ['圖層「分區」的幾何種類混在一起：Shapefile 一個檔只能一種', { format: 'shp', layers: [layer({ features: [{ g: { type: 'GeometryCollection' }, p: ['x'] }] })] }],
    ['圖徵太多（超過 50,000 筆）：請分幾次輸出', { layers: [layer({ features: Array(50_001).fill({ g: PT, p: ['x'] }) })] }],
    ['沒有要輸出的圖徵', { layers: [layer({ features: [] })] }],
    ['圖層名稱「分區」重複', { layers: [layer(), layer()] }],
  ])('%s', (error, o) => expect(parseExportRequest(req(o))).toEqual({ error }))

  it('警告', async () => {
    const r = await exportVector(req(), fakeGdal("Warning 1: couldn't be converted correctly from UTF-8 to CP950\nWarning 1: Value x truncated\nWarning 1: z"))
    expect(r.warnings).toEqual([
      '圖層「分區」有些字 Big5 沒有（罕用字、表情符號等），這些字在檔案裡會不見；要保留請改用 UTF-8', '圖層「分區」有文字超過欄位長度，被截掉了（Value x truncated）', '圖層「分區」：z',
    ])
  })

  it('失敗的訊息與狀態碼；同時最多轉 2 個；沒裝 GDAL 照 500 處理', async () => {
    const fail = (e: object): Runner => async () => { throw Object.assign(new Error('x'), e) }
    await expect(exportVector(req(), fail({ stderr: 'ERROR 1: y' }))).rejects.toMatchObject({ message: '圖層「分區」轉不出來（ERROR 1: y）', status: 422 })
    await expect(exportVector(req(), fail({ message: '' }))).rejects.toMatchObject({ message: '圖層「分區」轉不出來', status: 422 })
    await expect(exportVector(req({ name: 1 }), fakeGdal())).rejects.toMatchObject({ message: '缺少檔名', status: 400 })
    const e = await exportVector(req(), fail({ code: 'ENOENT' })).catch((x) => x)
    expect([e.code, e.status]).toEqual(['gdalMissing', undefined])
    let go = () => {}
    const wait = new Promise<void>((r) => { go = r })
    const slow: Runner = async (c, a) => { await wait; return fakeGdal()(c, a) }
    const two = [exportVector(req(), slow), exportVector(req(), slow)]
    await expect(exportVector(req(), fakeGdal())).rejects.toMatchObject({ message: '正在轉其他檔案，請稍候再試', status: 429 })
    go()
    await Promise.all(two)
  })
})
