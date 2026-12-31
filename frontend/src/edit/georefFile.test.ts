import { describe, expect, it } from 'vitest'
import {
  buildExchange, buildVectorExchange, displayTime, evictedNote, exchangeFileName, matchLevel, matchVector, mergePoints, parseExchange, pointsProblem, recordFromSaved, sameLayers,
  taipeiIso, vectorProblem, type ExchangeFile,
} from './georefFile'
import type { Gcp } from './georefTable'
import type { GeorefSaved } from '@/shared/edit/api'

const SHA = 'ab'.repeat(32)
const IMG = { title: 'scan.2013.jpg', size: 12345, sha256: SHA, width: 800, height: 600 }
const gcp = (no: number, x: number | null = 217000 + no, note?: string): Gcp => ({
  no, col: no * 10.5, row: no * 7, x, y: x === null ? null : 2672000 + no, enabled: no !== 2, srcFrom: 'image', dstFrom: no === 3 ? 'input' : 'map', ...(note ? { note } : {}),
})
const PTS = [gcp(1), gcp(2), gcp(3, 217003, '路口'), gcp(5, null)]
const file = (patch: Partial<ExchangeFile> | Record<string, unknown> = {}) => JSON.stringify({ ...buildExchange(IMG, 'tps', PTS, 3826, 'editor1', new Date('2026-11-19T04:30:00Z')), ...patch })

describe('時間', () => {
  it('交換檔的更新時間是台灣時間 +08:00；UTC 下午過了台灣午夜要換日', () => {
    expect(taipeiIso(new Date('2026-11-19T04:30:05Z'))).toBe('2026-11-19T12:30:05+08:00')
    expect(taipeiIso(new Date('2026-11-19T16:30:00Z'))).toBe('2026-11-20T00:30:00+08:00')
    expect(displayTime(new Date('2026-11-19T16:30:00Z'))).toBe('2026/11/20 00:30')
  })
})

describe('交換檔', () => {
  it('匯出再讀回：方法、控制點（含停用、手動輸入、還沒點目標、備註）、檔案資訊都一樣', () => {
    const x = parseExchange(file())
    if ('error' in x) throw new Error(x.error)
    expect(x.method).toBe('tps')
    expect(x.points).toEqual(PTS)
    expect(x.file).toEqual({ name: 'scan.2013.jpg', size: 12345, sha256: SHA, width: 800, height: 600 })
    expect(x.createdBy).toBe('editor1')
    expect(x.updatedAt).toBe('2026-11-19T12:30:00+08:00')
    const raw = JSON.parse(file()) as ExchangeFile
    expect(raw).toMatchObject({ format: 'fgis-georef', version: 1, kind: 'image', crs: 'EPSG:3826', pixelConvention: 'gdal' })
    expect(raw).not.toHaveProperty('residuals')
  })

  it('不認得或壞掉的檔回原因，不丟例外', () => {
    const bad: [string, string][] = [
      ['not json', '不是 JSON'],
      [JSON.stringify({ format: 'qgis' }), '不是定位檔'],
      [file({ version: 2 }), '版本 2'],
      // 3c3 起向量檔的交換檔讀得了：影像的檔只把 kind 改成 vector，缺向量檔的來源點慣例
      [file({ kind: 'vector' }), '來源點慣例'],
      [file({ crs: 'EPSG:4326' }), 'EPSG:3826'],
      [file({ crs: 'EPSG:32661' }), 'EPSG:3826'],
      [file({ crs: 3826 }), 'EPSG:3826'],
      [file({ pixelConvention: 'qgis' }), '像素坐標慣例'],
      [file({ file: { name: 'a', size: 1, sha256: 'abc', width: 1, height: 1 } }), '檔案資訊'],
      [file({ file: { name: 'a', size: 1, sha256: SHA, width: 0, height: 1 } }), '檔案資訊'],
      [file({ method: 'poly3' }), 'poly3'],
      [file({ points: [{ ...gcp(1), no: undefined }] }), '點號要是正整數'],
      [file({ points: [gcp(1), gcp(1)] }), '#1 重複'],
      [file({ points: [{ ...gcp(1), col: 800.5 }] }), '影像範圍外'],
      [file({ points: [{ ...gcp(1), y: null }] }), 'X、Y 要一起'],
      [file({ points: [{ ...gcp(1), enabled: 'yes' }] }), '「用」'],
      [file({ points: [{ ...gcp(1), dstFrom: 'gps' }] }), 'dstFrom'],
      [file({ points: [{ ...gcp(1), residual: 0.1 }] }), '不認得的欄位'],
      [file({ points: {} }), '陣列'],
    ]
    for (const [text, msg] of bad) {
      const r = parseExchange(text)
      expect(r, text.slice(0, 60)).toHaveProperty('error')
      expect((r as { error: string }).error).toContain(msg)
    }
  })

  it('交換檔的檔名：主檔名＋.georef.json', () => {
    expect(exchangeFileName('scan.2013.jpg')).toBe('scan.2013.georef.json')
    expect(exchangeFileName('scan')).toBe('scan.georef.json')
    expect(exchangeFileName('.tif')).toBe('image.georef.json')
  })
})

describe('三級比對', () => {
  it('SHA-256 相同（大小寫不論）→ same；不同但寬高相同 → similar；寬高不同（含寬高對調）→ different', () => {
    expect(matchLevel({ sha256: SHA.toUpperCase(), width: 1, height: 1 }, IMG)).toBe('same')
    expect(matchLevel({ sha256: 'cd'.repeat(32), width: 800, height: 600 }, IMG)).toBe('similar')
    expect(matchLevel({ sha256: 'cd'.repeat(32), width: 600, height: 800 }, IMG)).toBe('different')
    expect(matchLevel({ sha256: 'cd'.repeat(32), width: 800, height: 601 }, IMG)).toBe('different')
  })
})

describe('合併', () => {
  it('匯入的點接在現有最大號後面，依原順序重新編號；現有的點號不動', () => {
    const merged = mergePoints([gcp(1), gcp(2), gcp(5)], [gcp(3), gcp(1)])
    expect(merged.map((p) => p.no)).toEqual([1, 2, 5, 6, 7])
    expect(merged[3].col).toBe(gcp(3).col)   // 原 #3 → #6
    expect(merged[4].col).toBe(gcp(1).col)   // 原 #1 → #7
    expect(mergePoints([], [gcp(4)]).map((p) => p.no)).toEqual([1])
  })
})

describe('系統存的一份', () => {
  const saved = (patch: Partial<GeorefSaved> = {}): GeorefSaved => ({
    kind: 'image', sha256: SHA, fileName: 'a.jpg', fileSize: 1, width: 800, height: 600, method: 'affine', points: PTS, origin: null,
    owner: 'editor1', createdAt: '2026-11-19T10:00:00+08:00', updatedAt: '2026-11-20T00:05:00+08:00', ...patch,
  })
  it('轉成這次編輯的紀錄：時間顯示台灣時間', () => {
    expect(recordFromSaved(saved())).toEqual({ method: 'affine', srid: 3826, points: PTS, savedAt: '2026/11/20 00:05' })
  })
  it('目標坐標系統（F2）：交換檔與系統都記；舊的沒有記就是 TWD97 TM2，不認得的擋下', () => {
    for (const n of [32654, 32737, 3857]) {
      const x = parseExchange(JSON.stringify(buildExchange(IMG, 'tps', PTS, n, 'editor1')))
      expect('error' in x ? x.error : x.srid).toBe(n)
      expect(recordFromSaved(saved({ srid: n }))).toMatchObject({ srid: n })
    }
    expect(recordFromSaved(saved({ srid: undefined }))).toMatchObject({ srid: 3826 })
    expect(recordFromSaved(saved({ srid: 4326 }))).toHaveProperty('error')
  })
  it('壞掉的回原因', () => {
    expect(recordFromSaved(saved({ method: 'x' }))).toHaveProperty('error')
    expect(recordFromSaved(saved({ points: [{ ...gcp(1), col: -1 }] }))).toHaveProperty('error')
  })
  it('向量檔沒有寬高時不檢查範圍', () => {
    expect(pointsProblem([{ ...gcp(1), col: 99999 }], null, null)).toBeNull()
  })
})

describe('向量檔的定位檔（3c3）', () => {
  const META = { srs: 'local', encoding: 'big5', layers: [{ name: 'BLD', count: 12 }, { name: 'RD', count: 3 }] }
  const VF = { title: 'plan.dxf', size: 99, sha256: SHA, meta: META }
  // 平面坐標：可以是負的、可以很大
  const VPTS: Gcp[] = [{ ...gcp(1), col: -40.5, row: 55 }, { ...gcp(2), col: 215000.123, row: -3 }]
  const vfile = (patch: Record<string, unknown> = {}) => JSON.stringify({ ...buildVectorExchange(VF, 'pwaffine', VPTS, 3826, 'editor1', new Date('2026-11-22T10:00:00Z')), ...patch })

  it('匯出再讀回：種類、檔案資訊（沒有像素寬高）、方法、負的來源點都一樣', () => {
    const x = parseExchange(vfile())
    if ('error' in x) throw new Error(x.error)
    expect(x.kind).toBe('vector')
    expect(x.file).toEqual({ name: 'plan.dxf', size: 99, sha256: SHA, width: null, height: null })
    expect(x.vector).toEqual(META)
    expect(x.method).toBe('pwaffine')
    expect(x.points).toEqual(VPTS)
    expect(JSON.parse(vfile())).toMatchObject({ kind: 'vector', sourceConvention: 'plane', crs: 'EPSG:3826' })
    expect(exchangeFileName('plan.dxf')).toBe('plan.georef.json')
  })

  it('方法分種類：向量檔只認分段仿射、影像不認分段仿射', () => {
    expect(parseExchange(vfile({ method: 'tps' }))).toEqual({ error: '演算方法 tps 不認得' })
    expect(parseExchange(file({ method: 'pwaffine' }))).toEqual({ error: '演算方法 pwaffine 不認得' })
  })

  it('檔案資訊的格式（同資料庫 core.georef_vector_problem）', () => {
    expect(vectorProblem(META)).toBeNull()
    const bad: [unknown, string][] = [
      [null, '要是物件'], [[], '要是物件'], [{ ...META, x: 1 }, '不認得的欄位'], [{ ...META, srs: 3826 }, '坐標系統'], [{ ...META, srs: '3857' }, '坐標系統'],
      [{ ...META, encoding: 'latin1' }, '文字編碼'], [{ ...META, layers: [] }, '1～20'], [{ ...META, layers: Array.from({ length: 21 }, () => META.layers[0]) }, '1～20'],
      [{ ...META, layers: [{ name: '', count: 1 }] }, '名稱'], [{ ...META, layers: [{ name: 'a', count: -1 }] }, '筆數'], [{ ...META, layers: [{ name: 'a', count: 1.5 }] }, '筆數'],
      [{ ...META, layers: [{ name: 'a', count: 1, z: 0 }] }, '不認得的欄位'],
    ]
    for (const [v, msg] of bad) expect(vectorProblem(v), JSON.stringify(v)).toContain(msg)
    expect(parseExchange(vfile({ vector: { ...META, srs: 3826 } }))).toHaveProperty('error')
    expect(vectorProblem({ ...META, srs: '32651' })).toBeNull()
    expect(vectorProblem({ ...META, srs: '32661' })).toContain('坐標系統')
    expect(parseExchange(vfile({ sourceConvention: 'gdal' }))).toEqual({ error: '來源點慣例要是 plane' })
  })

  it('來源點的範圍：沒有像素寬高（向量檔）可以是負的；影像照舊不行', () => {
    expect(pointsProblem(VPTS, null, null)).toBeNull()
    expect(pointsProblem(VPTS, 800, 600)).toContain('影像範圍外')
  })

  it('比對：坐標系統不同一律擋；SHA-256 相同直接用；不同但圖層名稱與筆數相同要確認；圖層不同擋', () => {
    const cur = { sha256: SHA, meta: META }
    expect(matchVector({ sha256: SHA.toUpperCase(), vector: META }, cur)).toBe('same')
    expect(matchVector({ sha256: SHA, vector: { ...META, srs: '3826' } }, cur)).toBe('different')
    expect(matchVector({ sha256: 'cd'.repeat(32), vector: { ...META, encoding: 'utf8' } }, cur)).toBe('similar')
    expect(matchVector({ sha256: 'cd'.repeat(32), vector: { ...META, layers: [...META.layers].reverse() } }, cur)).toBe('different')
    expect(matchVector({ sha256: 'cd'.repeat(32), vector: { ...META, layers: [META.layers[0], { name: 'RD', count: 4 }] } }, cur)).toBe('different')
    expect(sameLayers(META.layers, [...META.layers])).toBe(true)
  })

  it('系統回來的一份：向量檔認分段仿射、負的來源點；影像的不認分段仿射', () => {
    const saved = { kind: 'vector', sha256: SHA, fileName: 'plan.dxf', fileSize: 99, width: null, height: null, vector: META, method: 'pwaffine', points: VPTS,
      origin: null, owner: 'editor1', createdAt: '2026-11-22T18:00:00+08:00', updatedAt: '2026-11-22T18:00:00+08:00' } as GeorefSaved
    expect(recordFromSaved(saved)).toMatchObject({ method: 'pwaffine', points: VPTS, savedAt: '2026/11/22 18:00' })
    expect(recordFromSaved({ ...saved, kind: 'image', width: 800, height: 600 })).toHaveProperty('error')
  })
})

describe('每人保留的份數（0106）', () => {
  it('存檔回來帶著自動刪掉的：說是哪幾份、向量檔另外標；沒有就不說', () => {
    expect(evictedNote([{ kind: 'image', fileName: 'a.jpg' }, { kind: 'vector', fileName: 'b.dxf' }])).toBe('超過每人保留的份數，自動刪掉最久沒儲存的 2 份定位檔：a.jpg、b.dxf（向量檔）')
    expect(evictedNote([])).toBeNull()
    expect(evictedNote(undefined)).toBeNull()
  })
  it('系統回來的一份：evicted 照帶（只留種類與檔名）；沒有的不加這個欄位', () => {
    const saved = { kind: 'image', sha256: SHA, fileName: 'scan.jpg', fileSize: 1, width: 800, height: 600, method: 'tps', points: [], origin: null, owner: 'e',
      createdAt: '2026-11-22T18:00:00+08:00', updatedAt: '2026-11-22T18:00:00+08:00' } as GeorefSaved
    expect(recordFromSaved({ ...saved, evicted: [{ kind: 'vector', fileName: 'old.dxf', sha256: 'cd'.repeat(32) }] })).toMatchObject({ evicted: [{ kind: 'vector', fileName: 'old.dxf' }] })
    expect(recordFromSaved(saved)).not.toHaveProperty('evicted')
  })
})
