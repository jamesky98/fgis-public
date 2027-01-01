import { existsSync, writeFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { cadColors, cadStyleSql, dxfIsUtf8, fieldsOf, fileKindOf, importVector, isLonLat, lonLatBox, MAX_FEATURES, styleColor, styleLabelAngle, type Runner } from './vectorImport'
import { planeSridFor } from '../crs'

const LINE = { type: 'Feature', properties: { Layer: 'BLD' }, geometry: { type: 'LineString', coordinates: [[120.68, 24.14], [120.681, 24.14]] } }

const PLANE = { type: 'Feature', properties: { Layer: 'BLD' }, geometry: { type: 'LineString', coordinates: [[215000.123, 2670000.456], [215100.5, 2670000.456]] } }

/**
 * 假的 GDAL：記下每次的參數；ogrinfo 回指定的圖層清單。輸出到 /vsistdout/ 的 ogr2ogr 有三種：
 * 轉經緯度（有 -t_srs）回 features、讀 3826 檔（沒有 -t_srs）回 plane、本地坐標（直接讀原檔、帶圖層名稱）回 plane
 */
function fakeGdal(layers: { name: string; featureCount?: number; crs?: boolean; fields?: unknown[] }[], features: (layer: number) => unknown[] = () => [LINE],
  plane: (layer: number) => unknown[] = (i) => features(i).map((f) => ((f as { geometry: unknown }).geometry ? PLANE : { ...PLANE, geometry: null }))) {
  const calls: { cmd: string; args: string[] }[] = []
  const run: Runner = async (cmd, args) => {
    calls.push({ cmd, args })
    if (cmd === 'ogrinfo') {
      return { stdout: JSON.stringify({ layers: layers.map((l) => ({ name: l.name, featureCount: l.featureCount ?? 1, geometryFields: [l.crs ? { coordinateSystem: { wkt: 'X' } } : {}], fields: l.fields })) }), stderr: '' }
    }
    if (args[2] === '/vsistdout/') {
      const m = /layer(\d+)\.geojson$/.exec(args[3])
      const i = m ? Number(m[1]) : layers.findIndex((l) => l.name === args[4])
      const out = m && args.includes('-t_srs') ? features(i) : plane(i)
      return { stdout: JSON.stringify({ type: 'FeatureCollection', features: out }), stderr: '' }
    }
    return { stdout: '', stderr: '' }
  }
  return { calls, run }
}
const step1 = (calls: { cmd: string; args: string[] }[]) => calls.filter((c) => c.cmd === 'ogr2ogr' && c.args[2] !== '/vsistdout/')

describe('讀入向量檔（決策紀錄第 17 條 2026-10-20 補充）', () => {
  it('每次叫 GDAL 開檔都限定讀取器（-if）', async () => {
    const only = (args: string[]) => args.flatMap((a, i) => (a === '-if' ? [args[i + 1]] : []))
    const want: Record<string, string> = { 'a.json': 'GeoJSON', 'a.GeoJSON': 'GeoJSON', 'a.kml': 'KML', 'a.kmz': 'KML', 'a.dxf': 'DXF', 'a.dgn': 'DGN', 'a.zip': 'ESRI Shapefile' }
    for (const [name, driver] of Object.entries(want)) {
      for (const srs of [4326, 'local'] as const) {
        const g = fakeGdal([{ name: 'x' }])
        await importVector(Buffer.from('x'), name, srs, 'auto', g.run)
        expect(g.calls.length).toBe(srs === 'local' ? 2 : 5)
        // 讀原檔的照副檔名；讀自己寫的中繼檔（layerN.geojson）只准 GeoJSON
        for (const c of g.calls) expect([name, srs, only(c.args)]).toEqual([name, srs, [/layer\d+\.geojson$/.test(c.args[3] ?? '') ? 'GeoJSON' : driver]])
      }
    }
  })

  it('CAD 讀不到顏色、改用原本方式重讀的那一次也限定讀取器', async () => {
    const g = fakeGdal([{ name: 'x' }])
    const calls: string[][] = []
    await importVector(Buffer.from('x'), 'a.dxf', 'local', 'auto', async (cmd, args) => {
      calls.push(args)
      if (args.includes('-sql')) throw Object.assign(new Error('x'), { stderr: 'ERROR 1: y' })
      return g.run(cmd, args)
    })
    expect(calls).toHaveLength(3)
    for (const a of calls) expect(a[a.indexOf('-if') + 1]).toBe('DXF')
  })

  it('副檔名決定格式；不支援的擋', async () => {
    expect(['a.DGN', 'b.dxf', 'c.geojson', 'd.json', 'e.kml', 'f.KMZ', 'g.zip'].map(fileKindOf)).toEqual(['cad', 'cad', 'geojson', 'geojson', 'kml', 'kmz', 'zip'])
    expect(fileKindOf('h.shp')).toBeNull()
    await expect(importVector(Buffer.from('x'), 'h.shp', 3826, 'auto', fakeGdal([]).run)).rejects.toMatchObject({ status: 400 })
  })

  it('DXF：照讀入時選的坐標系統；先轉 TWD97 TM2 再轉經緯度（兩步）', async () => {
    const g = fakeGdal([{ name: 'entities', featureCount: 3 }])
    const r = await importVector(Buffer.from('x'), 'a.dxf', 3828, 'auto', g.run)
    const s = step1(g.calls)[0].args
    expect(s.slice(s.indexOf('-t_srs'), s.indexOf('-t_srs') + 2)).toEqual(['-t_srs', 'EPSG:3826'])
    expect(s.slice(s.indexOf('-s_srs'), s.indexOf('-s_srs') + 2)).toEqual(['-s_srs', 'EPSG:3828'])
    const s2 = g.calls.find((c) => c.args[2] === '/vsistdout/' && c.args.includes('-t_srs'))!.args
    expect(s2).toEqual(expect.arrayContaining(['-s_srs', 'EPSG:3826', '-t_srs', 'EPSG:4326']))
    expect(r.layers).toEqual([{ name: 'entities', fields: [], count: 1, sourceCount: 3, srsFrom: 'chosen', geojson: { type: 'FeatureCollection', features: [LINE] },
      plane: { type: 'FeatureCollection', features: [PLANE] }, planeSrid: 3826 }])
    // 選的是 TWD67：不看位置、不多跑一次（兩步＋讀平面坐標）
    expect(g.calls.filter((c) => c.cmd === 'ogr2ogr')).toHaveLength(3)
  })

  it('DGN、DXF 就算 GDAL 回報有坐標系統（DXF 的檔頭變數）也照選的：CAD 檔的坐標系統常是預設值、不可靠', async () => {
    const g = fakeGdal([{ name: 'elements', crs: true }])
    const r = await importVector(Buffer.from('x'), 'a.dgn', 3828, 'auto', g.run)
    expect(step1(g.calls)[0].args).toEqual(expect.arrayContaining(['-s_srs', 'EPSG:3828']))
    expect(r.layers[0].srsFrom).toBe('chosen')
  })

  it('Shapefile（zip）：每個 shp 一個圖層；有 .prj 的照檔案、沒有的照選的；用 /vsizip/ 開', async () => {
    const g = fakeGdal([{ name: 'a', crs: true }, { name: 'b' }])
    const r = await importVector(Buffer.from('x'), 's.zip', 3826, 'auto', g.run)
    expect(g.calls[0].args.at(-1)).toMatch(/^\/vsizip\/.*input\.zip$/)
    const [a, b] = step1(g.calls).map((c) => c.args)
    expect(a).not.toContain('-s_srs')
    expect(b).toEqual(expect.arrayContaining(['-s_srs', 'EPSG:3826']))
    expect(r.layers.map((l) => [l.name, l.srsFrom])).toEqual([['a', 'file'], ['b', 'chosen']])
  })

  it('編碼選 Big5：Shapefile、DXF 都照 CP950 讀；自動不帶', async () => {
    const g = fakeGdal([{ name: 'a' }])
    await importVector(Buffer.from('x'), 'a.dxf', 3826, 'big5', g.run)
    expect(step1(g.calls)[0].args).toEqual(expect.arrayContaining(['SHAPE_ENCODING', 'CP950', 'DXF_ENCODING', 'CP950']))
    const g2 = fakeGdal([{ name: 'a' }])
    await importVector(Buffer.from('x'), 'a.dxf', 3826, 'auto', g2.run)
    expect(step1(g2.calls)[0].args).not.toContain('SHAPE_ENCODING')
  })

  it('自動：AutoCAD 2007 以後的 DXF 照 UTF-8（檔頭的 ANSI_950 不算）；更舊的、選了 Big5 的照舊', async () => {
    const dxf = (ver: string) => Buffer.from(`  0\r\nSECTION\r\n  2\r\nHEADER\r\n  9\r\n$ACADVER\r\n  1\r\n${ver}\r\n  9\r\n$DWGCODEPAGE\r\n  3\r\nANSI_950\r\n`)
    expect([dxfIsUtf8(dxf('AC1024')), dxfIsUtf8(dxf('AC1021')), dxfIsUtf8(dxf('AC1018')), dxfIsUtf8(Buffer.from('x'))]).toEqual([true, true, false, false])
    const g = fakeGdal([{ name: 'a' }])
    await importVector(dxf('AC1024'), 'a.dxf', 3826, 'auto', g.run)
    expect(g.calls[0].args).toEqual(expect.arrayContaining(['DXF_ENCODING', 'UTF-8']))
    expect(g.calls[0].args).not.toContain('SHAPE_ENCODING')
    const old = fakeGdal([{ name: 'a' }])
    await importVector(dxf('AC1018'), 'a.dxf', 3826, 'auto', old.run)
    expect(old.calls[0].args).not.toContain('DXF_ENCODING')
    const b5 = fakeGdal([{ name: 'a' }])
    await importVector(dxf('AC1024'), 'a.dxf', 3826, 'big5', b5.run)
    expect(b5.calls[0].args).toEqual(expect.arrayContaining(['DXF_ENCODING', 'CP950']))
  })

  it('DGN 讀不了（V8）：說明原因、請另存 DXF；其他讀不了的附 GDAL 的第一行訊息', async () => {
    const fail: Runner = async () => { throw Object.assign(new Error('x'), { stderr: 'Warning 1: x\nERROR 4: not recognized\n' }) }
    await expect(importVector(Buffer.from('x'), 'a.dgn', 3826, 'auto', fail)).rejects.toMatchObject({ status: 422, message: expect.stringContaining('V8') })
    await expect(importVector(Buffer.from('x'), 'a.kml', 3826, 'auto', fail)).rejects.toMatchObject({ message: expect.stringContaining('ERROR 4: not recognized') })
  })

  it('坐標不是合理經緯度的圖層不載入、說明可能選錯；全部都不行時整個擋', async () => {
    const far = { ...LINE, geometry: { type: 'LineString', coordinates: [[215000, 2675000], [215010, 2675000]] } }
    const g = fakeGdal([{ name: 'ok' }, { name: 'far' }], (i) => (i === 0 ? [LINE] : [far]))
    const r = await importVector(Buffer.from('x'), 'a.dxf', 4326, 'auto', g.run)
    expect(r.layers.map((l) => l.name)).toEqual(['ok'])
    expect(r.warnings[0]).toContain('坐標系統選錯')
    await expect(importVector(Buffer.from('x'), 'b.dxf', 4326, 'auto', fakeGdal([{ name: 'far' }], () => [far]).run))
      .rejects.toMatchObject({ status: 422, message: expect.stringContaining('不是合理的經緯度') })
  })

  it('坐標轉換失敗（GDAL 留下幾何是 null 的圖徵）：那幾筆不載入、說明；整個圖層都失敗時說明可能選錯並擋下', async () => {
    const nul = { ...LINE, geometry: null }
    const g = fakeGdal([{ name: 'a' }], () => [LINE, nul])
    const r = await importVector(Buffer.from('x'), 'a.dxf', 3826, 'auto', g.run)
    expect(r.layers[0].count).toBe(1)
    expect(r.warnings[0]).toContain('1 筆坐標轉換失敗')
    await expect(importVector(Buffer.from('x'), 'b.dxf', 4326, 'auto', fakeGdal([{ name: 'a' }], () => [nul]).run))
      .rejects.toMatchObject({ status: 422, message: expect.stringContaining('坐標系統選錯') })
  })

  it('圖徵超過上限擋下；暫存資料夾一定刪掉（成功、失敗都是）', async () => {
    const many = Array.from({ length: MAX_FEATURES + 1 }, () => LINE)
    const g = fakeGdal([{ name: 'a' }], () => many)
    await expect(importVector(Buffer.from('x'), 'a.dxf', 3826, 'auto', g.run)).rejects.toMatchObject({ message: expect.stringContaining('太多') })
    const dirOf = (calls: { args: string[] }[]) => /(.*)[\\/]input\.dxf$/.exec(calls[0].args.at(-1)!)![1]
    expect(existsSync(dirOf(g.calls))).toBe(false)
    const ok = fakeGdal([{ name: 'a' }])
    await importVector(Buffer.from('x'), 'a.dxf', 3826, 'auto', ok.run)
    expect(existsSync(dirOf(ok.calls))).toBe(false)
  })

  it('本地坐標（3c1）：照原值輸出（不轉換、不帶坐標系統參數）、不檢查經緯度；沒有經緯度、平面坐標是原值', async () => {
    const LOCAL = { ...LINE, geometry: { type: 'LineString', coordinates: [[12.5, -3.25], [999999, 0]] } }
    const g = fakeGdal([{ name: 'entities', featureCount: 2 }], () => [LINE], () => [LOCAL, { ...LOCAL, geometry: null }])
    const r = await importVector(Buffer.from('x'), 'a.dxf', 'local', 'auto', g.run)
    const o = g.calls.filter((c) => c.cmd === 'ogr2ogr')
    expect(o).toHaveLength(1)
    expect(o[0].args).not.toContain('-t_srs')
    expect(o[0].args).not.toContain('-s_srs')
    expect(o[0].args.slice(0, 4)).toEqual(['-f', 'GeoJSON', '/vsistdout/', expect.stringMatching(/input\.dxf$/)])
    // CAD：帶 OGR_STYLE 的 SQL 取代圖層名稱（V3 的顏色）
    expect(o[0].args).toEqual(expect.arrayContaining(['-sql', 'SELECT *, OGR_STYLE AS fgis_cad_style FROM "entities"']))
    // 沒有幾何的那一筆不載入；範圍外的坐標照樣載入（還沒有位置，談不上範圍）
    expect(r.layers).toEqual([{ name: 'entities', fields: [], count: 1, sourceCount: 2, srsFrom: 'local', geojson: null, plane: { type: 'FeatureCollection', features: [LOCAL] }, planeSrid: null }])
    expect(r.warnings).toEqual([])
  })

  it('本地坐標只用在檔案沒記錄坐標系統的圖層：有 .prj 的照檔案轉、有經緯度', async () => {
    const g = fakeGdal([{ name: 'a', crs: true }, { name: 'b' }])
    const r = await importVector(Buffer.from('x'), 's.zip', 'local', 'auto', g.run)
    expect(r.layers.map((l) => [l.name, l.srsFrom, l.geojson !== null])).toEqual([['a', 'file', true], ['b', 'local', false]])
    expect(step1(g.calls).map((c) => c.args.includes('-s_srs'))).toEqual([false])
  })

  it('有坐標的：平面坐標（3826）從同一個 3826 檔讀、和經緯度一筆對一筆；任一邊沒有幾何就兩邊都不載入', async () => {
    const P2 = { ...PLANE, properties: { Layer: 'RD' } }
    const g = fakeGdal([{ name: 'a' }], () => [LINE, LINE, { ...LINE, geometry: null }], () => [PLANE, { ...P2, geometry: null }, P2])
    const r = await importVector(Buffer.from('x'), 'a.dxf', 3826, 'auto', g.run)
    const reads = g.calls.filter((c) => c.args[2] === '/vsistdout/')
    expect(reads.map((c) => c.args[3])).toEqual([expect.stringMatching(/layer0\.geojson$/), expect.stringMatching(/layer0\.geojson$/)])
    expect(reads[0].args).not.toContain('-t_srs')
    expect(r.layers[0].plane.features).toEqual([PLANE])
    expect(r.layers[0].geojson!.features).toEqual([LINE])
    expect(r.warnings[0]).toContain('2 筆坐標轉換失敗')
  })

  it('平面坐標與經緯度筆數不同：那個圖層不載入、說明（不能讓對位的來源點對錯圖徵）', async () => {
    const g = fakeGdal([{ name: 'a' }, { name: 'b' }], () => [LINE], (i) => (i === 0 ? [PLANE, PLANE] : [PLANE]))
    const r = await importVector(Buffer.from('x'), 'a.dxf', 3826, 'auto', g.run)
    expect(r.layers.map((l) => l.name)).toEqual(['b'])
    expect(r.warnings[0]).toContain('筆數不同')
  })

  it('原檔的欄位定義（決策紀錄第 43 條）：只留名稱、型別、子型別、寬度、小數位；寬度 0 不帶、壞掉的略過', async () => {
    const raw = [
      { name: 'ZONE_CODE', type: 'String', width: 10, nullable: true },
      { name: 'AREA', type: 'Real', width: 12, precision: 2 },
      { name: 'OK', type: 'Integer', subType: 'Boolean', width: 0 },
      { type: 'String' },
    ]
    expect(fieldsOf(raw)).toEqual([
      { name: 'ZONE_CODE', type: 'String', width: 10 },
      { name: 'AREA', type: 'Real', width: 12, precision: 2 },
      { name: 'OK', type: 'Integer', subType: 'Boolean' },
    ])
    expect(fieldsOf(undefined)).toEqual([])
    const g = fakeGdal([{ name: 'a', crs: true, fields: raw }])
    const r = await importVector(Buffer.from('x'), 'a.zip', 3826, 'auto', g.run)
    expect(r.layers[0].fields.map((f) => f.name)).toEqual(['ZONE_CODE', 'AREA', 'OK'])
    // 本地坐標（DXF 選沒有坐標）走另一條路，也要帶欄位
    const g2 = fakeGdal([{ name: 'entities', fields: [{ name: 'Layer', type: 'String' }, { name: 'Text', type: 'String' }] }])
    const r2 = await importVector(Buffer.from('x'), 'a.dxf', 'local', 'auto', g2.run)
    expect([r2.layers[0].srsFrom, r2.layers[0].fields.map((f) => f.name)]).toEqual(['local', ['Layer', 'Text']])
  })

  it('平面坐標照資料的位置選（F2）：臺灣 3826、國外 UTM、跨太寬 3857；檔案記錄是 TWD97 的不看位置', async () => {
    const at = (...c: number[][]) => [{ ...LINE, geometry: { type: 'LineString', coordinates: c } }]
    const go = async (feats: unknown[], crs: unknown, srs: 4326 | 3826 = 4326) => {
      const g = fakeGdal([{ name: 'a' }], () => feats)
      const calls: string[][] = []
      const run: Runner = async (cmd, args) => {
        calls.push(args)
        if (cmd === 'ogrinfo') return { stdout: JSON.stringify({ layers: [{ name: 'a', featureCount: 1, geometryFields: [crs ? { coordinateSystem: { wkt: crs } } : {}] }] }), stderr: '' }
        if (args.includes('-select')) return { stdout: JSON.stringify({ features: feats }), stderr: '' }
        return g.run(cmd, args)
      }
      const r = await importVector(Buffer.from('x'), 'a.geojson', srs, 'auto', run)
      const to = calls.find((a) => a[0] === '-f' && a[2] !== '/vsistdout/')!
      const back = calls.find((a) => a[2] === '/vsistdout/' && a.includes('-t_srs') && !a.includes('-select'))!
      const srid = r.layers[0].planeSrid
      // 寫平面檔與讀回經緯度用的是同一個坐標系統
      expect([to[to.indexOf('-t_srs') + 1], back[back.indexOf('-s_srs') + 1]]).toEqual([`EPSG:${srid}`, `EPSG:${srid}`])
      return { srid, probes: calls.filter((a) => a.includes('-select')).length }
    }
    const nairobi = at([36.82, -1.29], [36.83, -1.28])
    expect(await go(nairobi, null)).toEqual({ srid: 32737, probes: 1 })
    expect(await go(nairobi, 'GEOGCS["WGS 84"]')).toEqual({ srid: 32737, probes: 1 })
    expect(await go(at([120.6, 24.1], [120.7, 24.2]), null)).toEqual({ srid: 3826, probes: 1 })
    expect(await go(at([-120, 40], [100, 30]), null)).toEqual({ srid: 3857, probes: 1 })
    expect(await go(nairobi, 'PROJCS["TWD97 / TM2 zone 121"]')).toEqual({ srid: 3826, probes: 0 })
    expect(await go(nairobi, null, 3826)).toEqual({ srid: 3826, probes: 0 })
  })

  it('範圍與平面坐標系統（和前端 localCoord.test.ts 同一組例子）', () => {
    expect(lonLatBox([LINE, { geometry: null }, { geometry: { geometries: [{ coordinates: [100, -5] }] } }, { geometry: { coordinates: [215000, 2675000] } }])).toEqual([100, -5, 120.681, 24.14])
    expect(lonLatBox([{ geometry: { coordinates: [215000, 2675000] } }])).toBeNull()
    expect(([[120, 22, 122, 25], [139, 35, 140, 36], [36, -2, 37, -1], [110, 20, 131, 27], [-180, -60, 180, 80], [-7, 50, 5.9, 52], [-12.1, 50, 6, 52], [-6.2, 50, 6.1, 52]]).map(planeSridFor))
      .toEqual([3826, 32654, 32737, 3857, 3857, 32630, 3857, 3857])
  })

  it('合理的經緯度：點、線、面、集合都看每一點；國外的也可以', () => {
    expect(isLonLat([LINE, { geometry: { type: 'Point', coordinates: [-70.65, -33.45] } }, { geometry: { type: 'Polygon', coordinates: [[[120, 24], [121, 24], [121, 25], [120, 24]]] } }])).toBe(true)
    expect(isLonLat([{ geometry: { type: 'GeometryCollection', geometries: [{ coordinates: [120, 24] }, { coordinates: [130, 91] }] } }])).toBe(false)
  })

  it('CAD 的顏色（V3）：樣式字串的 c:（PEN、LABEL、SYMBOL），沒有就 BRUSH 的 fc:；換成隱藏屬性 _cad_color，fgis_cad_style 拿掉', () => {
    expect(styleColor('PEN(c:#FF0000,w:0.35mm)')).toBe('#ff0000')
    expect(styleColor('LABEL(f:"Arial",t:"P200-1",s:2.5g,c:#ffff00)')).toBe('#ffff00')
    expect(styleColor('SYMBOL(id:"ogr-sym-0",c:#00ff00)')).toBe('#00ff00')
    expect(styleColor('BRUSH(fc:#0000ff)')).toBe('#0000ff')
    // fc 不能被當成 c（BRUSH 在前、PEN 在後時取 PEN 的 c）
    expect(styleColor('BRUSH(fc:#0000ff);PEN(c:#ff0000)')).toBe('#ff0000')
    expect(styleColor(null)).toBeNull()
    expect(styleColor('PEN(w:1px)')).toBeNull()
    const fs = cadColors([{ geometry: {}, properties: { Layer: 'A', fgis_cad_style: 'PEN(c:#ff0000)' } }, { geometry: {}, properties: { Layer: 'B', fgis_cad_style: null } }, { geometry: {}, properties: { Layer: 'C' } }])
    expect(fs.map((f) => f.properties)).toEqual([{ Layer: 'A', _cad_color: '#ff0000' }, { Layer: 'B' }, { Layer: 'C' }])
    expect(cadStyleSql('a"b')).toEqual(['-dialect', 'OGRSQL', '-sql', 'SELECT *, OGR_STYLE AS fgis_cad_style FROM "a""b"'])
  })

  it('CAD 的文字（使用者 2026-11-25「直接將 DXF 的 Text 值 label 在地圖上」）：樣式是 LABEL 的帶 _cad_label（角度，沒寫是 0），其他不帶', () => {
    expect(styleLabelAngle('LABEL(f:"Arial",t:"P200-1",a:30,s:0.1g,c:#000000,p:5)')).toBe(30)
    expect(styleLabelAngle('LABEL(f:"Arial",t:"x",a:-12.5,c:#000000)')).toBe(-12.5)
    expect(styleLabelAngle('LABEL(f:"Arial",t:"3-19-1F1",s:0.3g,c:#ff0000)')).toBe(0)
    // 文字內容裡的 a: 不算角度
    expect(styleLabelAngle('LABEL(f:"Arial",t:"ta:45",c:#ff0000)')).toBe(0)
    expect(styleLabelAngle('PEN(c:#ff0000)')).toBeNull()
    expect(styleLabelAngle('SYMBOL(a:30,c:#ff0000)')).toBeNull()
    expect(styleLabelAngle(null)).toBeNull()
    const fs = cadColors([
      { geometry: {}, properties: { Layer: 'T', Text: 'P200-1', fgis_cad_style: 'LABEL(f:"Arial",t:"P200-1",a:90,c:#000000)' } },
      { geometry: {}, properties: { Layer: 'P', Text: null, fgis_cad_style: 'PEN(c:#ff0000)' } },
    ])
    expect(fs.map((f) => f.properties)).toEqual([
      { Layer: 'T', Text: 'P200-1', _cad_color: '#000000', _cad_label: 90 },
      { Layer: 'P', Text: null, _cad_color: '#ff0000' },
    ])
  })

  it('CAD：帶樣式的那一步失敗就照原本的方式讀（顏色沒有、讀入照常）；不是 CAD 的不帶樣式', async () => {
    const g = fakeGdal([{ name: 'entities' }])
    // 真的 GDAL：失敗的那一次已經開了輸出檔，重試寫同一個檔時 GeoJSON 驅動程式不覆寫（2026-11-25 部署後實測）
    const run: Runner = async (cmd, args) => {
      const out = cmd === 'ogr2ogr' && args[2] !== '/vsistdout/' ? args[2] : null
      if (out && existsSync(out)) throw Object.assign(new Error('x'), { stderr: 'ERROR 6: The GeoJSON driver does not overwrite existing files.' })
      if (args.includes('-sql')) {
        if (out) writeFileSync(out, '{')
        throw Object.assign(new Error('x'), { stderr: 'ERROR 1: SQL Expression Parsing Error' })
      }
      return g.run(cmd, args)
    }
    const r = await importVector(Buffer.from('x'), 'a.dxf', 3826, 'auto', run)
    expect(r.layers).toHaveLength(1)
    expect(step1(g.calls)[0].args).toContain('entities')
    // 讀不到顏色的原因寫進說明（部署後才看得到 GDAL 回什麼）
    expect(r.warnings).toEqual(['圖層「entities」讀不到 CAD 顏色：ERROR 1: SQL Expression Parsing Error'])
    const s = fakeGdal([{ name: 'a', crs: true }])
    await importVector(Buffer.from('x'), 's.zip', 3826, 'auto', s.run)
    expect(s.calls.some((c) => c.args.includes('-sql'))).toBe(false)
  })
})

