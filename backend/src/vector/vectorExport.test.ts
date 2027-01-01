import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { dirname } from 'node:path'
import { inflateRawSync, crc32 } from 'node:zlib'
import { describe, expect, it } from 'vitest'
import { castType, exportVector, friendlyWarning, parseExportRequest, selectSql, warningsOf, type ExportLayer, type ExportRequest, type Runner } from './vectorExport'
import { zipFiles } from './zip'

const PT = { type: 'Point', coordinates: [217000.123, 2672000.456] }
const POLY = { type: 'Polygon', coordinates: [[[0, 0], [1, 0], [1, 1], [0, 0]]] }
const layer = (o: Partial<ExportLayer> = {}): ExportLayer => ({
  name: '使用分區_面', located: true,
  fields: [{ name: 'ZONE_CODE', type: 'text', width: 10, precision: 0 }, { name: 'AREA', type: 'real', width: 12, precision: 2 }],
  features: [{ g: POLY, p: ['R3', 12.5] }], ...o,
})
const req = (o: Partial<ExportRequest> = {}): ExportRequest => ({ format: 'shp', from: 3826, srs: 3826, encoding: 'utf8', name: '都市計畫', layers: [layer()], ...o })

/** 讀 zip（只認自己寫的：本地檔頭接資料）：檔名、旗標、內容（解壓、核對 CRC） */
function readZip(buf: Buffer): { name: string; flags: number; data: Buffer }[] {
  const out: { name: string; flags: number; data: Buffer }[] = []
  let p = 0
  while (buf.readUInt32LE(p) === 0x04034b50) {
    const flags = buf.readUInt16LE(p + 6)
    const method = buf.readUInt16LE(p + 8)
    const crc = buf.readUInt32LE(p + 14)
    const csize = buf.readUInt32LE(p + 18)
    const nlen = buf.readUInt16LE(p + 26)
    const name = buf.subarray(p + 30, p + 30 + nlen).toString('utf8')
    const body = buf.subarray(p + 30 + nlen, p + 30 + nlen + csize)
    const data = method === 8 ? inflateRawSync(body) : Buffer.from(body)
    expect(crc32(data) >>> 0).toBe(crc)
    out.push({ name, flags, data })
    p += 30 + nlen + csize
  }
  expect(buf.readUInt32LE(buf.length - 22)).toBe(0x06054b50)
  expect(buf.readUInt16LE(buf.length - 22 + 10)).toBe(out.length)
  return out
}

/** 假的 GDAL：記下參數；照輸出檔名建出檔案（Shapefile 一組四個、其他一個） */
function fakeGdal(stderr = '') {
  const calls: string[][] = []
  const run: Runner = async (_cmd, args) => {
    calls.push(args)
    const out = args[2]
    await mkdir(dirname(out), { recursive: true })
    if (out.endsWith('.shp')) for (const ext of ['shp', 'shx', 'dbf', 'prj', 'cpg']) await writeFile(out.replace(/\.shp$/, `.${ext}`), ext)
    else await writeFile(out, `${out.split(/[\\/]/).pop()}`)
    return { stdout: '', stderr }
  }
  return { calls, run }
}
const argOf = (args: string[], flag: string) => args[args.indexOf(flag) + 1]

describe('輸出向量檔：檢查送來的內容（決策紀錄第 43 條）', () => {
  it('正確的照收；名稱裡不能用的字換掉', () => {
    const r = parseExportRequest({ ...req(), name: 'a/b', layers: [layer({ name: 'x:y' })] })
    expect(r).toMatchObject({ name: 'a_b', layers: [{ name: 'x_y' }] })
  })
  it('格式、坐標系統、編碼、GeoJSON 不能 TWD67', () => {
    expect(parseExportRequest({ ...req(), format: 'kml' })).toHaveProperty('error')
    expect(parseExportRequest({ ...req(), srs: 3857 })).toHaveProperty('error')
    expect(parseExportRequest({ ...req(), encoding: 'latin1' })).toHaveProperty('error')
    expect(parseExportRequest({ ...req(), format: 'geojson', srs: 3828 })).toHaveProperty('error')
    expect(parseExportRequest({ ...req(), srs: 32651 })).toHaveProperty('srs', 32651)
    expect(parseExportRequest({ ...req(), srs: 3857 })).toHaveProperty('error')
    expect(parseExportRequest({ ...req(), from: 4326, srs: 32651 })).toHaveProperty('srs', 32651)
  })
  it('欄位：型別、長度、重複（不分大小寫）；值的個數要跟欄位一樣、值只能是字串數字布林空值', () => {
    expect(parseExportRequest(req({ layers: [layer({ fields: [{ name: 'A', type: 'x' as 'text', width: 1, precision: 0 }], features: [{ g: PT, p: [1] }] })] }))).toHaveProperty('error')
    expect(parseExportRequest(req({ layers: [layer({ fields: [{ name: 'A', type: 'text', width: 300, precision: 0 }], features: [] })] }))).toHaveProperty('error')
    expect(parseExportRequest(req({ layers: [layer({ fields: [{ name: 'A', type: 'int', width: 1, precision: 0 }, { name: 'a', type: 'int', width: 1, precision: 0 }], features: [] })] }))).toHaveProperty('error')
    expect(parseExportRequest(req({ layers: [layer({ features: [{ g: POLY, p: ['R3'] }] })] }))).toHaveProperty('error')
    expect(parseExportRequest(req({ layers: [layer({ features: [{ g: POLY, p: ['R3', { x: 1 }] as never }] })] }))).toHaveProperty('error')
  })
  it('Shapefile 一個圖層只能一種幾何、不能有集合；GeoPackage 可以混', () => {
    const mixed = layer({ features: [{ g: POLY, p: ['a', 1] }, { g: PT, p: ['b', 2] }] })
    expect(parseExportRequest(req({ layers: [mixed] }))).toHaveProperty('error')
    expect(parseExportRequest(req({ layers: [layer({ features: [{ g: { type: 'GeometryCollection', geometries: [] }, p: ['a', 1] }] })] }))).toHaveProperty('error')
    expect(parseExportRequest(req({ format: 'gpkg', layers: [mixed] }))).not.toHaveProperty('error')
  })
  it('沒有圖徵的圖層略過；全部都沒有、圖層名稱重複擋', () => {
    expect(parseExportRequest(req({ layers: [layer({ features: [] })] }))).toHaveProperty('error')
    expect(parseExportRequest(req({ layers: [layer(), layer({ name: '使用分區_面'.toUpperCase() })] }))).toHaveProperty('error')
    const r = parseExportRequest(req({ layers: [layer(), layer({ name: 'b', features: [] })] }))
    expect('layers' in r && r.layers.length).toBe(1)
  })
})

describe('GDAL 的指令', () => {
  it('型別：文字寬、整數寬（10 位以上 bigint）、小數寬與小數位、日期、是否；SQL 的名稱加引號（引號重複）', () => {
    expect(castType({ name: 'a', type: 'text', width: 0, precision: 0 })).toBe('character(1)')
    expect(castType({ name: 'a', type: 'int', width: 4, precision: 0 })).toBe('integer(4)')
    expect(castType({ name: 'a', type: 'int', width: 12, precision: 0 })).toBe('bigint')
    expect(castType({ name: 'a', type: 'real', width: 12, precision: 2 })).toBe('numeric(12,2)')
    expect(castType({ name: 'a', type: 'date', width: 0, precision: 0 })).toBe('date')
    expect(selectSql(layer({ fields: [{ name: '分區"名', type: 'text', width: 40, precision: 0 }] }), 'in0'))
      .toBe('SELECT CAST("f0" AS character(40)) AS "分區""名" FROM "in0"')
    expect(selectSql(layer({ fields: [] }), 'in0')).toBeNull()
  })
  it('GDAL 的警告：去掉前綴、重複的只留一次', () => {
    expect(warningsOf('Warning 1: Value x truncated\nERROR 1: y\nWarning 1: Value x truncated\nWarning 6: z')).toEqual(['Value x truncated', 'z'])
  })
  it('中繼檔只准當成 GeoJSON 讀（-if）', async () => {
    for (const format of ['shp', 'geojson', 'gpkg'] as const) {
      const calls: string[][] = []
      await exportVector(req({ format, layers: [layer(), layer({ name: 'b' })] }), async (_c, a) => { calls.push(a); throw new Error('x') }).catch(() => {})
      expect(calls.length).toBeGreaterThan(0)
      for (const a of calls) expect(a.flatMap((x, i) => (x === '-if' ? [a[i + 1]] : []))).toEqual(['GeoJSON'])
    }
  })
  it('Shapefile：編碼、由 TM2 轉選的坐標系統、名稱、SQL；整組檔打包成 zip（中文檔名標 UTF-8）；警告帶圖層名稱', async () => {
    const g = fakeGdal('Warning 1: Value 第三種 of field 名稱 truncated')
    const r = await exportVector(req({ srs: 3828, encoding: 'big5' }), g.run)
    const a = g.calls[0]
    expect(a.slice(0, 2)).toEqual(['-f', 'ESRI Shapefile'])
    expect([argOf(a, '-lco'), argOf(a, '-nln'), argOf(a, '-s_srs'), argOf(a, '-t_srs')]).toEqual(['ENCODING=CP950', '使用分區_面', 'EPSG:3826', 'EPSG:3828'])
    expect(argOf(a, '-sql')).toContain('CAST("f1" AS numeric(12,2)) AS "AREA"')
    expect(r.contentType).toBe('application/zip')
    const z = readZip(r.data)
    expect(z.map((x) => x.name)).toEqual(['使用分區_面.cpg', '使用分區_面.dbf', '使用分區_面.prj', '使用分區_面.shp', '使用分區_面.shx'])
    expect(z.every((x) => x.flags & 0x0800)).toBe(true)
    expect(r.warnings).toEqual(['圖層「使用分區_面」有文字超過欄位長度，被截掉了（Value 第三種 of field 名稱 truncated）'])
  })
  it('UTM：由 TM2 轉過去；GeoJSON 留 4 位小數（同 TM2，0.1 mm）', async () => {
    const g = fakeGdal()
    await exportVector(req({ format: 'geojson', srs: 32651 }), g.run)
    expect([argOf(g.calls[0], '-s_srs'), argOf(g.calls[0], '-t_srs')]).toEqual(['EPSG:3826', 'EPSG:32651'])
    expect(g.calls[0]).toEqual(expect.arrayContaining(['RFC7946=NO', 'COORDINATE_PRECISION=4']))
  })
  it('本地坐標（還沒對位）：不轉坐標、三種格式都用 -a_srs None（不寫錯的 .prj）', async () => {
    for (const format of ['shp', 'geojson', 'gpkg'] as const) {
      const g = fakeGdal()
      await exportVector(req({ format, srs: format === 'geojson' ? 4326 : 3826, layers: [layer({ located: false })] }), g.run)
      expect(g.calls[0]).not.toContain('-t_srs')
      expect(argOf(g.calls[0], '-a_srs')).toBe('None')
      // 經緯度的標準寫法只給有位置的
      expect(g.calls[0]).not.toContain('RFC7946=YES')
    }
    const g2 = fakeGdal()
    await exportVector(req(), g2.run)
    expect(g2.calls[0]).not.toContain('-a_srs')
  })
  it('GDAL 的警告換成看得懂的：Big5 沒有的字、文字被截；其他照原文加圖層名稱', () => {
    expect(friendlyWarning('a', "One or several characters couldn't be converted correctly from UTF-8 to CP950.  This warning will not be emitted anymore")).toContain('Big5 沒有')
    expect(friendlyWarning('a', 'Value x of field y truncated to 4 characters')).toContain('被截掉')
    expect(friendlyWarning('a', 'something else')).toBe('圖層「a」：something else')
  })
  it('文字寬度：Shapefile 最多 254，GeoPackage、GeoJSON 可以更寬', () => {
    const wide = layer({ fields: [{ name: 'T', type: 'text', width: 600, precision: 0 }], features: [{ g: POLY, p: ['x'] }] })
    expect(parseExportRequest(req({ layers: [wide] }))).toHaveProperty('error')
    expect(parseExportRequest(req({ format: 'gpkg', layers: [wide] }))).not.toHaveProperty('error')
  })
  it('點與多點混在一起：Shapefile 用多點', async () => {
    const g = fakeGdal()
    await exportVector(req({ layers: [layer({ features: [{ g: PT, p: ['a', 1] }, { g: { type: 'MultiPoint', coordinates: [[1, 2]] }, p: ['b', 2] }] })] }), g.run)
    expect(argOf(g.calls[0], '-nlt')).toBe('MULTIPOINT')
  })
  it('GeoJSON：經緯度照標準（RFC 7946、9 位小數）、TM2 帶坐標系統註記；一個圖層直接回檔、兩個打包', async () => {
    const g = fakeGdal()
    const one = await exportVector(req({ format: 'geojson', srs: 4326 }), g.run)
    expect(g.calls[0]).toEqual(expect.arrayContaining(['RFC7946=YES', 'COORDINATE_PRECISION=9']))
    expect(one.contentType).toBe('application/geo+json')
    const g2 = fakeGdal()
    const two = await exportVector(req({ format: 'geojson', srs: 3826, layers: [layer(), layer({ name: 'b' })] }), g2.run)
    expect(g2.calls[0]).toEqual(expect.arrayContaining(['RFC7946=NO', 'COORDINATE_PRECISION=4']))
    expect(readZip(two.data).map((x) => x.name)).toEqual(['b.geojson', '使用分區_面.geojson'])
  })
  it('GeoPackage：所有圖層寫進同一個檔，第二個起加 -update', async () => {
    const g = fakeGdal()
    const r = await exportVector(req({ format: 'gpkg', layers: [layer(), layer({ name: 'b' })] }), g.run)
    expect(g.calls.map((a) => a[2].split(/[\\/]/).pop())).toEqual(['都市計畫.gpkg', '都市計畫.gpkg'])
    expect([g.calls[0].includes('-update'), g.calls[1].includes('-update')]).toEqual([false, true])
    expect(r.contentType).toBe('application/geopackage+sqlite3')
  })
  it('送給 GDAL 的 GeoJSON：屬性叫 f0、f1…；有位置的帶 EPSG:3826', async () => {
    const seen: unknown[] = []
    const g = fakeGdal()
    const run: Runner = async (cmd, args) => {
      seen.push(JSON.parse(await readFile(args[3], 'utf8')))
      return g.run(cmd, args)
    }
    await exportVector(req(), run)
    expect(seen[0]).toMatchObject({ crs: { properties: { name: 'urn:ogc:def:crs:EPSG::3826' } }, features: [{ properties: { f0: 'R3', f1: 12.5 }, geometry: POLY }] })
  })
  it('經緯度送來的（系統圖徵，0131）：不帶 3826 的註記、來源是 4326；只能輸出經緯度（直接轉 TWD67 會偏約 830 m）', async () => {
    const seen: unknown[] = []
    const g = fakeGdal()
    const run: Runner = async (cmd, args) => {
      seen.push(JSON.parse(await readFile(args[3], 'utf8')))
      return g.run(cmd, args)
    }
    await exportVector(req({ from: 4326, srs: 4326 }), run)
    expect(seen[0]).not.toHaveProperty('crs')
    expect([argOf(g.calls[0], '-s_srs'), argOf(g.calls[0], '-t_srs')]).toEqual(['EPSG:4326', 'EPSG:4326'])
    for (const srs of [3826, 3828] as const) expect(parseExportRequest(req({ from: 4326, srs }))).toEqual({ error: '經緯度的坐標只能輸出成經緯度或 UTM' })
    expect(parseExportRequest(req({ from: 4326, srs: 4326 }))).toMatchObject({ from: 4326, srs: 4326 })
    const { from: _f, ...old } = req()
    expect(parseExportRequest(old)).toMatchObject({ from: 3826 })
  })
  it('圖層各自的坐標系統（F2）：檔頭與來源參數都照圖層；沒帶的照請求；TWD67 只收 3826；不認得的擋', async () => {
    const g = fakeGdal()
    const seen: { crs?: { properties: { name: string } } }[] = []
    const run: Runner = async (cmd, args) => { seen.push(JSON.parse(await readFile(args[3], 'utf8'))); return g.run(cmd, args) }
    const ls = [layer({ name: 'a', srid: 32737 }), layer({ name: 'b', srid: 3857 }), layer({ name: 'c' })]
    const p = parseExportRequest(req({ srs: 4326, layers: ls }))
    if ('error' in p) throw new Error(p.error)
    await exportVector(p, run)
    expect(g.calls.map((a) => argOf(a, '-s_srs'))).toEqual(['EPSG:32737', 'EPSG:3857', 'EPSG:3826'])
    expect(seen.map((s) => s.crs?.properties.name)).toEqual(['urn:ogc:def:crs:EPSG::32737', 'urn:ogc:def:crs:EPSG::3857', 'urn:ogc:def:crs:EPSG::3826'])
    expect(parseExportRequest(req({ srs: 3828, layers: [layer({ srid: 32651 })] }))).toEqual({ error: 'TWD67 TM2 只能由 TWD97 TM2 輸出' })
    expect(parseExportRequest(req({ srs: 3828, layers: [layer({ srid: 3826 })] }))).toHaveProperty('srs', 3828)
    for (const srid of [3828, 4326, 32661, '3826']) expect(parseExportRequest(req({ layers: [layer({ srid: srid as number })] }))).toEqual({ error: '圖層的坐標系統只能是 TWD97 TM2、UTM、3857' })
  })
  it('GDAL 失敗：說明是哪個圖層、附第一行錯誤', async () => {
    const run: Runner = async () => { throw Object.assign(new Error('x'), { stderr: 'Warning 1: a\nERROR 1: SQL Expression Parsing Error' }) }
    await expect(exportVector(req(), run)).rejects.toMatchObject({ status: 422, message: expect.stringContaining('ERROR 1: SQL Expression Parsing Error') })
  })
})

describe('zip', () => {
  it('壓縮與原樣存都讀得回來；CRC 對；結尾記錄的數量對', () => {
    const big = Buffer.from('文字'.repeat(1000))
    const tiny = Buffer.from('a')
    const z = readZip(zipFiles([{ name: '中文.txt', data: big }, { name: 'a.bin', data: tiny }]))
    expect(z.map((x) => [x.name, x.data.equals(x.name === 'a.bin' ? tiny : big)])).toEqual([['中文.txt', true], ['a.bin', true]])
  })
})
