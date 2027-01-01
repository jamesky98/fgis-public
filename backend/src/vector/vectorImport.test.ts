// 轉檔、坐標、編碼、安全限制的測試在套件 @jamesky98/gdal-vector；這裡檢查本站的接法、上限、訊息與狀態碼。
// 訊息和語言檔一致由前端 serverText.test.ts 檢查
import { describe, expect, it } from 'vitest'
import { importVector, type ImportSrs, type Runner } from './vectorImport.js'

const feature = (...coordinates: number[]) => ({ type: 'Feature', properties: { Layer: 'BLD' }, geometry: { type: 'Point', coordinates } })
const OK = feature(120.68, 24.14)
type L = { name: string; crs?: boolean }

/** 假的 GDAL：ogrinfo 回指定的圖層；讀回中繼檔時帶 -t_srs 的是經緯度、沒帶的是平面坐標 */
function fakeGdal(layers: L[], lonLat: unknown[] = [OK], plane: unknown[] = lonLat) {
  const calls: string[][] = []
  const run: Runner = async (cmd, args) => {
    calls.push(args)
    const reply = (x: unknown) => ({ stdout: JSON.stringify(x), stderr: '' })
    if (cmd === 'ogrinfo') return reply({ layers: layers.map((l) => ({ name: l.name, featureCount: 1, geometryFields: [l.crs ? { coordinateSystem: { wkt: 'X' } } : {}] })) })
    return args[2] === '/vsistdout/' ? reply({ features: args.includes('-t_srs') ? lonLat : plane }) : reply({})
  }
  return { calls, run }
}
const load = (run: Runner, name = 'a.dxf', srs: ImportSrs = 3826, data = 'x') => importVector(Buffer.from(data), name, srs, 'auto', run)
const fail = (e: object): Runner => async () => { throw Object.assign(new Error('x'), e) }
const many = (n: number, name = '') => Array.from({ length: n }, (_, i) => ({ name: name + i }))

describe('讀入向量檔：接到套件', () => {
  it('檔名、坐標系統、編碼照傳；回傳圖層與警告', async () => {
    const g = fakeGdal([{ name: 'entities' }])
    const r = await importVector(Buffer.from('x'), 'a.dxf', 3828, 'big5', g.run)
    expect(r).toMatchObject({ warnings: [], layers: [{ name: 'entities', count: 1, srsFrom: 'chosen', planeSrid: 3826 }] })
    expect(g.calls[1]).toEqual(expect.arrayContaining(['-s_srs', 'EPSG:3828', 'DXF_ENCODING', 'CP950']))
    for (const a of g.calls) expect(a).toContain('-if')   // 限定讀取器（安全）
  })

  it.each<[string, number, () => Promise<unknown>]>([
    ['只能讀 DGN、DXF、GeoJSON、KML、KMZ、Shapefile（壓成 zip）', 400, () => load(fakeGdal([]).run, 'a.shp')],
    ['檔案是空的', 400, () => load(fakeGdal([]).run, 'a.dxf', 3826, '')],
    ['讀不了這個 DGN：可能是 V8 版（開放的轉檔工具只讀得了 V7）。請在 MicroStation 另存成 DXF 或 V7 的 DGN 再讀', 422, () => load(fail({ stderr: 'ERROR 4: y' }), 'a.dgn')],
    ['讀不了這個檔案（ERROR 4: y）', 422, () => load(fail({ stderr: 'ERROR 4: y' }), 'a.kml')],
    ['讀不了這個檔案', 422, () => load(fail({ message: '' }), 'a.kml')],
    ['zip 裡沒有 Shapefile（要把 .shp、.shx、.dbf，有的話連 .prj 一起壓進去）', 422, () => load(fakeGdal([]).run, 'a.zip')],
    ['檔案裡沒有圖層', 422, () => load(fakeGdal([]).run, 'a.kml')],
    ['沒有可以顯示的圖層', 422, () => load(fakeGdal([{ name: 'a' }], []).run)],
    ['圖徵太多（超過 50,000 筆）：請先在 CAD／GIS 軟體裡裁成小範圍再讀', 422, () => load(fakeGdal([{ name: 'a' }], Array(50_001).fill(OK)).run)],
    ['圖層「a」的坐標不是合理的經緯度，沒有載入：可能坐標系統選錯了；圖層「b」的坐標不是合理的經緯度，沒有載入：檔案記錄的坐標系統可能不對', 422,
      () => load(fakeGdal([{ name: 'a' }, { name: 'b', crs: true }], [feature(215000, 2675000)]).run, 'a.zip')],
  ])('%s', async (message, status, go) => {
    await expect(go()).rejects.toMatchObject({ message, status })
  })

  it('警告', async () => {
    const warn = async (run: Runner, name = 'a.kml') => (await load(run, name)).warnings
    expect(await warn(fakeGdal(many(21)).run)).toEqual(['圖層太多：只讀前 20 個（共 21 個）'])
    expect(await warn(fakeGdal([{ name: '-x' }, { name: 'b' }]).run)).toEqual(['圖層「-x」的名稱以減號開頭，沒有載入：請改名再讀'])
    expect(await warn(fakeGdal([{ name: 'a' }], [OK, { ...OK, geometry: null }]).run)).toEqual(['圖層「a」有 1 筆坐標轉換失敗，沒有載入：可能坐標系統選錯了'])
    const bad = (word: string, e: object): Runner => { const g = fakeGdal([{ name: 'a' }, { name: 'b' }]); return async (c, a) => { if (a.includes(word)) throw Object.assign(new Error('x'), e); return g.run(c, a) } }
    expect(await warn(bad('a', { stderr: 'ERROR 1: y' }))).toEqual(['圖層「a」轉不出來：ERROR 1: y'])
    expect(await warn(bad('a', { message: '' }))).toEqual(['圖層「a」轉不出來：原因不明'])
    expect(await warn(bad('-sql', { stderr: 'ERROR 1: y' }), 'a.dxf')).toEqual(['圖層「a」讀不到 CAD 顏色：ERROR 1: y', '圖層「b」讀不到 CAD 顏色：ERROR 1: y'])
    await expect(load(fakeGdal([{ name: 'a' }], [OK], [OK, OK]).run)).rejects.toMatchObject({ message: '圖層「a」轉不出來：平面坐標與經緯度的筆數不同（2／1）' })
  })

  it('同時最多轉 2 個；沒裝 GDAL 不當成使用者的錯（沒有狀態碼，照 500 處理）', async () => {
    let go = () => {}
    const wait = new Promise<void>((r) => { go = r })
    const g = fakeGdal([{ name: 'a' }])
    const slow: Runner = async (c, a) => { await wait; return g.run(c, a) }
    const two = [load(slow), load(slow)]
    await expect(load(g.run)).rejects.toMatchObject({ message: '正在轉其他檔案，請稍候再試', status: 429 })
    go()
    await Promise.all(two)
    const e = await load(fail({ code: 'ENOENT' })).catch((x) => x)
    expect([e.code, e.status]).toEqual(['gdalMissing', undefined])
  })
})
