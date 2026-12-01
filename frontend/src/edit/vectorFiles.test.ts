import { describe, expect, it } from 'vitest'
import { unzipSync } from 'fflate'
import { groupVectorFiles, MAX_BYTES, packShapefile } from './vectorFiles'

const f = (name: string, size = 10) => ({ name, size })
const names = (xs: { name: string }[]) => xs.map((x) => x.name)

describe('groupVectorFiles', () => {
  it('Shapefile 依主檔名配成一組，單一檔各自一列（依名稱排序）', () => {
    const p = groupVectorFiles([f('road.dxf'), f('a.dbf'), f('a.prj'), f('a.shp'), f('a.shx'), f('a.cpg')])
    expect(names(p.groups)).toEqual(['a.shp', 'road.dxf'])
    const g = p.groups[0]
    expect(g.kind).toBe('shp')
    if (g.kind !== 'shp') return
    expect(Object.fromEntries(Object.entries(g.parts).map(([k, v]) => [k, v!.name]))).toEqual({ shx: 'a.shx', dbf: 'a.dbf', prj: 'a.prj', cpg: 'a.cpg' })
    expect(g.size).toBe(50)
    expect(g.error).toBeNull()
    expect(p.groups[1]).toMatchObject({ kind: 'single', error: null })
    expect(p.leftovers).toEqual([])
    expect(p.ignored).toEqual([])
  })

  it('主檔名大小寫不同也配得到；放進來的順序反過來結果一樣', () => {
    const list = [f('Roads.SHP'), f('roads.shx'), f('ROADS.dbf'), f('b.shp'), f('b.shx'), f('b.dbf')]
    for (const input of [list, [...list].reverse()]) {
      const p = groupVectorFiles(input)
      expect(names(p.groups)).toEqual(['b.shp', 'Roads.SHP'])
      const g = p.groups.find((x) => x.name === 'Roads.SHP')!
      expect(g.error).toBeNull()
      if (g.kind === 'shp') expect([g.parts.shx?.name, g.parts.dbf?.name]).toEqual(['roads.shx', 'ROADS.dbf'])
      // b 的附屬檔不會配給 Roads
      const b = p.groups.find((x) => x.name === 'b.shp')!
      if (b.kind === 'shp') expect([b.parts.shx?.name, b.parts.dbf?.name]).toEqual(['b.shx', 'b.dbf'])
      expect(p.leftovers).toEqual([])
    }
  })

  it('缺 .shx 或 .dbf 時那一列有錯誤、寫出要找的檔名；.prj 沒有不算錯', () => {
    const p = groupVectorFiles([f('a.shp'), f('a.dbf'), f('b.shp'), f('b.shx'), f('c.shp'), f('c.shx'), f('c.dbf')])
    expect(p.groups.map((g) => g.error)).toEqual([
      expect.stringContaining('缺 a.shx'),
      expect.stringContaining('缺 b.dbf'),
      null,
    ])
    expect(p.groups[0].error).not.toContain('a.dbf')
  })

  it('沒有 .shp 的附屬檔列在沒配到；索引、詮釋資料與其他格式列在不載入', () => {
    const p = groupVectorFiles([f('x.dbf'), f('x.prj'), f('a.shp'), f('a.shx'), f('a.dbf'), f('a.sbn'), f('a.shp.xml'), f('photo.jpg')])
    expect(names(p.groups)).toEqual(['a.shp'])
    expect(names(p.leftovers).sort()).toEqual(['x.dbf', 'x.prj'])
    expect(p.ignored.map((x) => [x.file.name, x.reason.slice(0, 10)])).toEqual([
      ['a.sbn', 'Shapefile '],
      ['a.shp.xml', 'Shapefile '],
      ['photo.jpg', '不是能讀的向量格式'],
    ])
  })

  it('大小：Shapefile 看一組的合計；單一檔超過上限、空檔都擋', () => {
    const half = MAX_BYTES / 2
    const p = groupVectorFiles([f('a.shp', half), f('a.shx', 1), f('a.dbf', half), f('big.dxf', MAX_BYTES + 1), f('ok.dxf', MAX_BYTES), f('empty.kml', 0), f('e.shp', 0), f('e.shx'), f('e.dbf')])
    const err = Object.fromEntries(p.groups.map((g) => [g.name, g.error]))
    expect(err['a.shp']).toContain('檔案太大')
    expect(err['big.dxf']).toContain('檔案太大')
    expect(err['ok.dxf']).toBeNull()
    expect(err['empty.kml']).toBe('檔案是空的')
    expect(err['e.shp']).toBe('.shp 是空的')
  })

  it('同名（不分大小寫）的檔，後放的取代先放的', () => {
    const p = groupVectorFiles([f('a.dxf', 0), f('A.DXF', 5)])
    expect(p.groups).toHaveLength(1)
    expect(p.groups[0]).toMatchObject({ name: 'A.DXF', size: 5, error: null })
  })
})

describe('packShapefile', () => {
  it('裝成 zip，檔名一律 shape.*，內容不變', async () => {
    const file = (name: string, text: string) => new File([text], name)
    const z = await packShapefile({ main: file('道路 Roads.SHP', 'shp'), parts: { shx: file('道路 roads.shx', 'shx'), dbf: file('道路 ROADS.dbf', 'dbf'), cpg: file('道路 roads.cpg', 'UTF-8') } })
    expect(z.name).toBe('shapefile.zip')
    const out = unzipSync(new Uint8Array(await z.arrayBuffer()))
    const dec = new TextDecoder()
    expect(Object.fromEntries(Object.entries(out).map(([k, v]) => [k, dec.decode(v)]))).toEqual({
      'shape.shp': 'shp', 'shape.shx': 'shx', 'shape.dbf': 'dbf', 'shape.cpg': 'UTF-8',
    })
  })
  it('同一組檔隔一段時間再打包，位元組完全相同（SHA-256 才認得出是同一份，3c1）', async () => {
    const file = (name: string, text: string) => new File([text], name)
    const g = () => ({ main: file('a.shp', 'shp'), parts: { shx: file('a.shx', 'shx'), dbf: file('a.dbf', 'dbf') } })
    const a = new Uint8Array(await (await packShapefile(g())).arrayBuffer())
    await new Promise((r) => setTimeout(r, 2100))   // zip 的時間精度是 2 秒
    const b = new Uint8Array(await (await packShapefile(g())).arrayBuffer())
    expect(b).toEqual(a)
  })
})
