// /api/edit：權限、舊路徑拿掉、錯誤訊息的對應。規則本身在資料庫觸發器（冒煙測試），這裡用假的 EditRepo。
// 圖徵與形狀的讀寫 0083 起全部走通用編輯（generic.test.ts）。
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword } from '../auth/password.js'
import { EditError, toEditError, type EditRepo, type Feature, type Relations } from './edit.js'
import type { GenericRepo } from './generic.js'
import { ExportError, type ExportRequest } from '../vector/vectorExport.js'
import { ImportError } from '../vector/vectorImport.js'
import { ROW_LIMIT, type ExportRow, type FeatureExportQuery } from '../vector/featureExport.js'

const ORIGIN = 'http://fgis.example'
const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

type Call = { fn: string; args: unknown[] }
let calls: Call[]
let fail: unknown
let app: FastifyInstance

const FEATURE: Feature = { type: 'Feature', id: 7, geometry: { type: 'Point', coordinates: [120.68, 24.14] }, properties: { id: 7, version: 2 } }

function fakeRepo(): EditRepo {
  const rec = (fn: string) => async (...args: unknown[]) => {
    calls.push({ fn, args })
    if (fail) throw fail
    return undefined
  }
  return {
    options: async () => (calls.push({ fn: 'options', args: [] }), { types: [], statuses: [], settings: {} }),
    activeParts: async (...args) => (calls.push({ fn: 'activeParts', args }), [{ id: 11, name: 'A 棟' }]),
    closeWithParts: rec('closeWithParts') as EditRepo['closeWithParts'],
    relations: async (...args) => (calls.push({ fn: 'relations', args }), args[0] === 404 ? null : RELATIONS),
    shapes: async (...args) => (calls.push({ fn: 'shapes', args }), args[0] === 404 ? null
      : [{ geomId: 70, role: 'anchor', roleName: '主點', asShape: false, typeCode: 'LMK.X', ownType: false, kind: 'pt', parts: 1, size: null, bbox: [120.6, 24.1, 120.6, 24.1] }]),
    locate: async (...args) => (calls.push({ fn: 'locate', args }), args[0] === 404 ? null
      : { id: 7, name: '甲', status: 'duplicate', statusName: '重複', version: 3, typeCode: 'LMK.X', typeName: 'X', kind: 'landmark',
          noGeom: false, duplicateOf: { id: 8, name: '乙' }, mergedInto: null, lon: 120.6, lat: 24.1, bbox: [120.6, 24.1, 120.6, 24.1] }),
    setGroup: rec('setGroup') as EditRepo['setGroup'],
    markDuplicate: rec('markDuplicate') as EditRepo['markDuplicate'],
    unmarkDuplicate: rec('unmarkDuplicate') as EditRepo['unmarkDuplicate'],
  }
}

const RELATIONS: Relations = {
  self: { id: 7, name: '冒煙', status: 'active', statusName: '使用中', version: 2, typeCode: 'LMK.LIFE.DEPT', typeName: '百貨公司', kind: 'landmark' },
  locatedIn: [], occupants: [], parents: [], children: [], history: [],
}

beforeEach(() => {
  calls = []
  fail = undefined
  const repo = new MemoryAuthRepo()
  const add = (id: number, username: string, role: 'viewer' | 'editor' | 'admin', mustChangePassword = false) =>
    repo.users.push({ id, username, displayName: username, role, status: 'active', mustChangePassword, passwordHash: pwHash, failedCount: 0, lockedUntil: null })
  add(1, 'viewer1', 'viewer')
  add(2, 'editor1', 'editor')
  add(3, 'newbie', 'editor', true)
  add(4, 'admin1', 'admin')
  // 0122 一般編輯拆成四種：只有其中一種的帳號（展開後的權限，同資料庫 auth.expand_permissions）
  const addP = (id: number, username: string, permissions: string[]) =>
    repo.users.push({ id, username, displayName: username, permissions, status: 'active', mustChangePassword: false, passwordHash: pwHash, failedCount: 0, lockedUntil: null } as never)
  addP(5, 'tempedit', ['temp_edit', 'edit', 'view'])
  addP(6, 'tempexp', ['temp_export', 'edit', 'view'])
  addP(7, 'featexp', ['feat_export', 'edit', 'view', 'view_r'])
  app = buildApp({
    auth: new AuthService(repo, { sessionTtlMs: 3600_000 }),
    search: { search: async () => [] },
    edit: fakeRepo(),
    // 全部一起歇業回傳改完的那一筆（0083 起讀通用的 edit.feature）；其他通用編輯的路徑在 generic.test.ts
    generic: { getFeature: async (id: number) => (calls.push({ fn: 'getFeature', args: [id] }), FEATURE) } as unknown as GenericRepo,
    importVector: async (data, name, srs, encoding) => {
      imports.push({ size: data.length, name, srs, encoding })
      if (name === 'v8.dgn') throw new ImportError('讀不了這個 DGN：可能是 V8 版', 422)
      return { layers: [{ name: 'entities', count: 1, sourceCount: 1, srsFrom: 'chosen', geojson: { type: 'FeatureCollection', features: [] } }], warnings: [] }
    },
    exportVector: async (req) => {
      exports.push(req)
      if (req.name === 'busy') throw new ExportError('正在轉其他檔案，請稍候再試', 429)
      return { data: Buffer.from('ZIPDATA'), contentType: 'application/zip', warnings: ['使用分區：Value 第三種 truncated'] }
    },
    featureExport: {
      count: async (q) => (feCalls.push({ fn: 'count', q }), { layers: [{ key: 'building:area', count: 1 }], total: 1, features: 1, fields: [] }),
      rows: async (q, limit, _actor, from) => (feCalls.push({ fn: 'rows', q, limit, from }), feRows),
    },
    cookieSecure: false,
    allowedOrigins: [ORIGIN],
  })
  imports = []
  exports = []
  feCalls = []
  feRows = [FE_ROW]
})
let feCalls: { fn: string; q: FeatureExportQuery; limit?: number }[] = []
const FE_ROW: ExportRow = {
  feature_id: '9', layer: 'building', dim: 'area', role: 'footprint', geojson: '{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]]]}',
  name: '大樓', short_name: null, name_en: null, type_code: 'STR.BLD', type_path: '建物', status: '使用中',
  exist_from: null, exist_to: null, town: '中區', village: null, attrs: null,
}
let feRows: ExportRow[] = []
let imports: { size: number; name: string; srs: number; encoding: string }[] = []
let exports: ExportRequest[] = []

async function cookie(username: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } })
  const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
  return `${SESSION_COOKIE}=${c.value}`
}

const SQUARE = {
  type: 'Polygon',
  coordinates: [[[120.68, 24.13], [120.681, 24.13], [120.681, 24.131], [120.68, 24.131], [120.68, 24.13]]],
}

describe('權限', () => {
  it('沒登入 401、檢視者 403、還沒改臨時密碼 403；都不碰資料庫', async () => {
    const send = (headers: Record<string, string>) =>
      app.inject({ method: 'POST', url: '/api/edit/features/7/group', headers, payload: { baseVersion: 3, otherId: 9, role: 'parent', on: true } })
    expect((await send({})).statusCode).toBe(401)
    const v = await send({ cookie: await cookie('viewer1') })
    expect(v.statusCode).toBe(403)
    expect(v.json().message).toContain('只有能編輯系統圖徵')
    const n = await send({ cookie: await cookie('newbie') })
    expect(n.statusCode).toBe(403)
    expect(n.json().message).toContain('變更密碼')
    expect(calls).toEqual([])
  })

  it('選單（分類、狀態）只給編輯者；/api/edit/options 不會被當成圖層', async () => {
    expect((await app.inject({ method: 'GET', url: '/api/edit/options', headers: { cookie: await cookie('viewer1') } })).statusCode).toBe(403)
    const ok = await app.inject({ method: 'GET', url: '/api/edit/options', headers: { cookie: await cookie('editor1') } })
    expect(ok.statusCode).toBe(200)
    expect(ok.json()).toEqual({ types: [], statuses: [], settings: {} })
  })

  it('讀取（含已歇業）也只給編輯者', async () => {
    const res = await app.inject({ method: 'GET', url: '/api/edit/features/7/parts', headers: { cookie: await cookie('viewer1') } })
    expect(res.statusCode).toBe(403)
    expect(calls).toEqual([])
  })

  it('別的網站送來的寫入請求擋下（Origin 檢查）', async () => {
    const res = await app.inject({
      method: 'POST', url: '/api/edit/features/7/group', payload: { baseVersion: 3, otherId: 9, role: 'parent', on: true },
      headers: { cookie: await cookie('editor1'), origin: 'https://evil.example' },
    })
    expect(res.statusCode).toBe(403)
    expect(calls).toEqual([])
  })
})

describe('舊路徑（改走通用編輯之後拿掉）', () => {
  it('沒有幾何的圖徵的舊路徑（0078 起走通用編輯 /api/edit/features）都不在了，不碰資料庫', async () => {
    const c = await cookie('editor1')
    const res = [
      await app.inject({ method: 'POST', url: '/api/edit/bare', headers: { cookie: c }, payload: { name: '台灣大道', typeCode: 'TRN.ROAD' } }),
      await app.inject({ method: 'GET', url: '/api/edit/bare/9', headers: { cookie: c } }),
      await app.inject({ method: 'PUT', url: '/api/edit/bare/9', headers: { cookie: c }, payload: { name: '台灣大道', typeCode: 'TRN.ROAD', baseVersion: 3 } }),
      await app.inject({ method: 'DELETE', url: '/api/edit/bare/9?baseVersion=3', headers: { cookie: c } }),
    ]
    expect(res.map((r) => r.statusCode)).toEqual([404, 404, 404, 404])
    expect(calls).toEqual([])
  })

  it('地標、區塊的舊路徑（0083 起走通用編輯）與舊的全部一起歇業都不在了，不碰資料庫', async () => {
    const c = await cookie('editor1')
    const res = [
      await app.inject({ method: 'GET', url: '/api/edit/landmarks?bbox=120.68,24.13,120.69,24.14', headers: { cookie: c } }),
      await app.inject({ method: 'GET', url: '/api/edit/landmarks/7', headers: { cookie: c } }),
      await app.inject({ method: 'POST', url: '/api/edit/landmarks', headers: { cookie: c }, payload: { name: '甲', typeCode: 'LMK.LIFE.CONV' } }),
      await app.inject({ method: 'PUT', url: '/api/edit/landmarks/7', headers: { cookie: c }, payload: { name: '甲', typeCode: 'LMK.LIFE.CONV', baseVersion: 2 } }),
      await app.inject({ method: 'DELETE', url: '/api/edit/landmarks/7?baseVersion=2', headers: { cookie: c } }),
      await app.inject({ method: 'GET', url: '/api/edit/sites?bbox=120.68,24.13,120.69,24.14', headers: { cookie: c } }),
      await app.inject({ method: 'PUT', url: '/api/edit/sites/7', headers: { cookie: c }, payload: { geometry: SQUARE, baseVersion: 2 } }),
      await app.inject({ method: 'GET', url: '/api/edit/landmarks/7/parts', headers: { cookie: c } }),
      await app.inject({ method: 'POST', url: '/api/edit/landmarks/7/close-with-parts', headers: { cookie: c }, payload: { baseVersion: 2, partIds: [11] } }),
    ]
    expect(res.map((r) => r.statusCode)).toEqual([404, 404, 404, 404, 404, 404, 404, 404, 404])
    expect(calls).toEqual([])
  })
})

describe('舊的合併、解除合併（0058 拿掉）', () => {
  it('合併、解除合併、列出合併、單獨合併水系的路徑都不在了，不碰資料庫', async () => {
    const c = await cookie('editor1')
    const res = [
      await app.inject({ method: 'POST', url: '/api/edit/merge', headers: { cookie: c }, payload: { keepId: 7, dropId: 8, keepBaseVersion: 2, dropBaseVersion: 5 } }),
      await app.inject({ method: 'POST', url: '/api/edit/unmerge', headers: { cookie: c }, payload: { mergeId: 3, keepBaseVersion: 6 } }),
      await app.inject({ method: 'GET', url: '/api/edit/landmarks/7/merges', headers: { cookie: c } }),
      await app.inject({ method: 'POST', url: '/api/edit/water/merge', headers: { cookie: c }, payload: { keepId: 7, dropId: 8, keepBaseVersion: 2, dropBaseVersion: 1 } }),
    ]
    expect(res.map((r) => r.statusCode)).toEqual([404, 404, 404, 404])
    expect(calls).toEqual([])
  })
  it('水系的舊路徑（0077 起走通用編輯）都不在了，不碰資料庫', async () => {
    const c = await cookie('editor1')
    const L = { type: 'LineString', coordinates: [[120.68, 24.13], [120.69, 24.13]] }
    const res = [
      await app.inject({ method: 'GET', url: '/api/edit/water?bbox=120.68,24.13,120.69,24.14', headers: { cookie: c } }),
      await app.inject({ method: 'POST', url: '/api/edit/water', headers: { cookie: c }, payload: { name: '冒煙溪', typeCode: 'WTR.9510100', newLine: L } }),
      await app.inject({ method: 'PUT', url: '/api/edit/water/9', headers: { cookie: c }, payload: { baseVersion: 3, typeCode: 'WTR.9510100' } }),
      await app.inject({ method: 'PUT', url: '/api/edit/water-lines/9', headers: { cookie: c }, payload: { baseVersion: 3, geometry: L } }),
      await app.inject({ method: 'POST', url: '/api/edit/water/7/split', headers: { cookie: c }, payload: { baseVersion: 2, take: [] } }),
      await app.inject({ method: 'POST', url: '/api/edit/water-lines/9/cut', headers: { cookie: c }, payload: { baseVersion: 3, keep: L, take: L } }),
      await app.inject({ method: 'POST', url: '/api/edit/water-lines/9/join', headers: { cookie: c }, payload: { baseVersion: 3, otherId: 8, otherVersion: 1, geometry: L } }),
      await app.inject({ method: 'POST', url: '/api/edit/water-lines/9/collect', headers: { cookie: c }, payload: { baseVersion: 3, otherId: 8 } }),
    ]
    expect(res.map((r) => r.statusCode)).toEqual([404, 404, 404, 404, 404, 404, 404, 404])
    expect(calls).toEqual([])
  })
  it('建物的舊路徑（0080 起走通用編輯）與整筆的合併面、併成多塊都不在了，不碰資料庫', async () => {
    const c = await cookie('editor1')
    const res = [
      await app.inject({ method: 'GET', url: '/api/edit/buildings?bbox=120.68,24.13,120.69,24.14', headers: { cookie: c } }),
      await app.inject({ method: 'GET', url: '/api/edit/buildings/9', headers: { cookie: c } }),
      await app.inject({ method: 'POST', url: '/api/edit/buildings', headers: { cookie: c }, payload: { geometry: SQUARE } }),
      await app.inject({ method: 'PUT', url: '/api/edit/buildings/9', headers: { cookie: c }, payload: { geometry: SQUARE, baseVersion: 2 } }),
      await app.inject({ method: 'DELETE', url: '/api/edit/buildings/9?baseVersion=2', headers: { cookie: c } }),
      await app.inject({ method: 'POST', url: '/api/edit/buildings/9/split', headers: { cookie: c }, payload: { baseVersion: 2, parts: [1] } }),
      await app.inject({ method: 'POST', url: '/api/edit/features/7/merge-area', headers: { cookie: c }, payload: { baseVersion: 3, otherId: 9, otherVersion: 5 } }),
      await app.inject({ method: 'POST', url: '/api/edit/features/7/collect-area', headers: { cookie: c }, payload: { baseVersion: 3, otherId: 9, otherVersion: 5 } }),
    ]
    expect(res.map((r) => r.statusCode)).toEqual([404, 404, 404, 404, 404, 404, 404, 404])
    expect(calls).toEqual([])
  })
})

describe('父圖徵與 Group 子圖徵一起歇業（0058 起由設施分區改成 Group；0083 起在 /api/edit/features 底下）', () => {
  it('列出使用中的子圖徵；一起歇業時把編輯者確認的清單與版本號傳下去，回傳通用的那一筆', async () => {
    const c = await cookie('editor1')
    const list = await app.inject({ method: 'GET', url: '/api/edit/features/7/parts', headers: { cookie: c } })
    expect([list.json(), list.headers['cache-control']]).toEqual([{ parts: [{ id: 11, name: 'A 棟' }] }, 'no-store'])
    const res = await app.inject({ method: 'POST', url: '/api/edit/features/7/close-with-parts', headers: { cookie: c }, payload: { baseVersion: 2, partIds: [11, 12] } })
    expect([res.statusCode, res.json()]).toEqual([200, FEATURE])
    expect(calls.slice(1)).toEqual([{ fn: 'closeWithParts', args: ['editor1', 7, 2, [11, 12]] }, { fn: 'getFeature', args: [7] }])
  })

  it('沒有清單、版本號，或是檢視者 → 不碰資料庫', async () => {
    const c = await cookie('editor1')
    for (const payload of [{ baseVersion: 2 }, { baseVersion: 2, partIds: [] }, { baseVersion: 2, partIds: ['11'] }, { partIds: [11] }]) {
      expect((await app.inject({ method: 'POST', url: '/api/edit/features/7/close-with-parts', headers: { cookie: c }, payload })).statusCode).toBe(400)
    }
    const v = await app.inject({ method: 'POST', url: '/api/edit/features/7/close-with-parts', headers: { cookie: await cookie('viewer1') }, payload: { baseVersion: 2, partIds: [11] } })
    expect(v.statusCode).toBe(403)
    expect(calls).toEqual([])
  })
})

describe('資料庫的錯誤訊息', () => {
  it('觸發器擋下：原樣轉給編輯者（版本衝突 409、其他 422）', async () => {
    const c = await cookie('editor1')
    fail = new EditError('這筆資料已被其他人修改（目前版本 4，你編輯的是版本 3），請重新載入後再編輯', 409)
    const close = () => app.inject({ method: 'POST', url: '/api/edit/features/7/close-with-parts', headers: { cookie: c }, payload: { baseVersion: 3, partIds: [11] } })
    const r1 = await close()
    expect(r1.statusCode).toBe(409)
    expect(r1.json().message).toContain('已被其他人修改')
    fail = new Error('connection terminated')
    const r2 = await close()
    expect(r2.statusCode).toBe(500) // 不是編輯規則的錯誤：不把內部訊息當成編輯提示
  })

  it('關係樹（0061）：編輯者讀得到、no-store；找不到 404；檢視者 403', async () => {
    const c = await cookie('editor1')
    const ok = await app.inject({ method: 'GET', url: '/api/edit/features/7/relations', headers: { cookie: c } })
    expect([ok.statusCode, ok.headers['cache-control'], ok.json().self.id]).toEqual([200, 'no-store', 7])
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/404/relations', headers: { cookie: c } })).statusCode).toBe(404)
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/7/relations', headers: { cookie: await cookie('viewer1') } })).statusCode).toBe(403)
  })

  it('形狀（0063）：編輯者讀得到、no-store；找不到 404；檢視者 403', async () => {
    const c = await cookie('editor1')
    const ok = await app.inject({ method: 'GET', url: '/api/edit/features/7/shapes', headers: { cookie: c } })
    expect([ok.statusCode, ok.headers['cache-control'], ok.json().shapes[0].role]).toEqual([200, 'no-store', 'anchor'])
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/404/shapes', headers: { cookie: c } })).statusCode).toBe(404)
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/7/shapes', headers: { cookie: await cookie('viewer1') } })).statusCode).toBe(403)
  })

  it('用編號找一筆（0065）：編輯者讀得到、no-store、任何狀態都回；找不到 404；檢視者 403', async () => {
    const c = await cookie('editor1')
    const ok = await app.inject({ method: 'GET', url: '/api/edit/features/7/locate', headers: { cookie: c } })
    expect([ok.statusCode, ok.headers['cache-control'], ok.json().status, ok.json().duplicateOf.id]).toEqual([200, 'no-store', 'duplicate', 8])
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/404/locate', headers: { cookie: c } })).statusCode).toBe(404)
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/abc/locate', headers: { cookie: c } })).statusCode).toBe(404)
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/7/locate', headers: { cookie: await cookie('viewer1') } })).statusCode).toBe(403)
  })

  it('Group（0061）：role＝parent 時這一筆是子圖徵、child 時是父圖徵；只比對這一筆的版本號；格式不對 400', async () => {
    const c = await cookie('editor1')
    const post = (payload: Record<string, unknown>) => app.inject({ method: 'POST', url: '/api/edit/features/7/group', headers: { cookie: c }, payload })
    expect((await post({ baseVersion: 3, otherId: 9, role: 'parent', on: true })).statusCode).toBe(200)
    expect((await post({ baseVersion: 3, otherId: 9, role: 'child', on: false })).statusCode).toBe(200)
    expect(calls.filter((x) => x.fn === 'setGroup').map((x) => x.args)).toEqual([
      ['editor1', 7, 9, true, 7, 3],
      ['editor1', 9, 7, false, 7, 3],
    ])
    calls = []
    const bad = [
      await post({ otherId: 9, role: 'parent', on: true }),
      await post({ baseVersion: 3, otherId: 7, role: 'parent', on: true }),
      await post({ baseVersion: 3, otherId: 9, role: 'sibling', on: true }),
      await post({ baseVersion: 3, otherId: 9, role: 'parent' }),
    ]
    expect(bad.map((r) => r.statusCode)).toEqual([400, 400, 400, 400])
    expect(calls).toEqual([])
  })

  it('標為重複、取消重複（0061）：保留的不能是自己、要版本號；資料庫擋下的照訊息回 422', async () => {
    const c = await cookie('editor1')
    const ok = await app.inject({ method: 'POST', url: '/api/edit/features/7/duplicate', headers: { cookie: c }, payload: { baseVersion: 3, keepId: 9 } })
    const un = await app.inject({ method: 'POST', url: '/api/edit/features/7/unduplicate', headers: { cookie: c }, payload: { baseVersion: 4 } })
    expect([ok.statusCode, un.statusCode]).toEqual([200, 200])
    expect(calls.filter((x) => x.fn === 'markDuplicate' || x.fn === 'unmarkDuplicate').map((x) => [x.fn, ...x.args])).toEqual([
      ['markDuplicate', 'editor1', 7, 3, 9], ['unmarkDuplicate', 'editor1', 7, 4],
    ])
    calls = []
    const bad = [
      await app.inject({ method: 'POST', url: '/api/edit/features/7/duplicate', headers: { cookie: c }, payload: { baseVersion: 3, keepId: 7 } }),
      await app.inject({ method: 'POST', url: '/api/edit/features/7/duplicate', headers: { cookie: c }, payload: { keepId: 9 } }),
      await app.inject({ method: 'POST', url: '/api/edit/features/7/unduplicate', headers: { cookie: c }, payload: {} }),
    ]
    expect(bad.map((r) => r.statusCode)).toEqual([400, 400, 400])
    expect(calls).toEqual([])
    fail = new EditError('這一筆底下還有 2 筆 Group 的子圖徵', 422)
    const blocked = await app.inject({ method: 'POST', url: '/api/edit/features/7/duplicate', headers: { cookie: c }, payload: { baseVersion: 3, keepId: 9 } })
    expect([blocked.statusCode, blocked.json().message]).toEqual([422, '這一筆底下還有 2 筆 Group 的子圖徵'])
  })

  it('toEditError：P0001 依訊息分 409／422；資料檢查 23xxx → 422；其他原樣丟出', () => {
    const e1 = toEditError({ code: 'P0001', message: '這筆資料已被其他人修改（…）' }) as EditError
    expect([e1 instanceof EditError, e1.status]).toEqual([true, 409])
    const e2 = toEditError({ code: 'P0001', message: '這棟建物已是「萬家福」的範圍' }) as EditError
    expect(e2.status).toBe(422)
    expect((toEditError({ code: '23514', message: 'check' }) as EditError).status).toBe(422)
    // 唯一索引照原本的訊息（0074 起同一種形狀的數量由完整性檢查擋，訊息是 P0001）
    expect((toEditError({ code: '23505', constraint: 'other_uq', message: 'dup' }) as EditError).message).toBe('資料不符合規則：dup')
    expect((toEditError({ code: '40P01', message: 'deadlock detected' }) as EditError).status).toBe(409)
    const raw = { code: '57014', message: 'canceling statement due to statement timeout' }
    expect(toEditError(raw)).toBe(raw)
  })
})

describe('讀入向量檔（決策紀錄第 17 條 2026-10-20 補充）', () => {
  const send = (url: string, headers: Record<string, string>, body = Buffer.from('DXF-SAMPLE')) =>
    app.inject({ method: 'POST', url, headers: { 'content-type': 'application/octet-stream', ...headers }, payload: body })
  it('編輯者送檔案內容：照查詢參數的檔名、坐標系統、編碼轉；回應不快取', async () => {
    const c = await cookie('editor1')
    const r = await send('/api/edit/vector-import?name=a.dxf&srs=3828&encoding=big5', { cookie: c })
    expect(r.statusCode).toBe(200)
    expect(r.headers['cache-control']).toBe('no-store')
    expect(r.json().layers[0].name).toBe('entities')
    expect(imports).toEqual([{ size: 10, name: 'a.dxf', srs: 3828, encoding: 'big5' }])
    expect((await send('/api/edit/vector-import?name=a.dxf&srs=32651', { cookie: c })).statusCode).toBe(200)
    expect(imports[1]).toMatchObject({ srs: 32651 })
    expect((await send('/api/edit/vector-import?name=a.dxf&srs=32661', { cookie: c })).statusCode).toBe(400)
  })
  it('沒帶坐標系統、編碼用預設（TWD97 TM2、自動）；轉檔的錯誤照狀態碼回', async () => {
    const c = await cookie('editor1')
    expect((await send('/api/edit/vector-import?name=a.kml', { cookie: c })).statusCode).toBe(200)
    expect(imports[0]).toMatchObject({ srs: 3826, encoding: 'auto' })
    // 沒有坐標（本地坐標，3c1）：照字串 local 傳給轉檔
    expect((await send('/api/edit/vector-import?name=a.dxf&srs=local', { cookie: c })).statusCode).toBe(200)
    expect(imports[1]).toMatchObject({ srs: 'local' })
    const v8 = await send('/api/edit/vector-import?name=v8.dgn', { cookie: c })
    expect(v8.statusCode).toBe(422)
    expect(v8.json().message).toContain('V8')
  })
  it('沒登入 401、檢視者 403、坐標系統或編碼不對 400；都不轉檔', async () => {
    expect((await send('/api/edit/vector-import?name=a.dxf', {})).statusCode).toBe(401)
    expect((await send('/api/edit/vector-import?name=a.dxf', { cookie: await cookie('viewer1') })).statusCode).toBe(403)
    const c = await cookie('editor1')
    const bad = [await send('/api/edit/vector-import?name=a.dxf&srs=3857', { cookie: c }), await send('/api/edit/vector-import?name=a.dxf&encoding=latin1', { cookie: c })]
    expect(bad.map((r) => r.statusCode)).toEqual([400, 400])
    expect(imports).toEqual([])
  })
})

describe('輸出向量檔（決策紀錄第 43 條）', () => {
  const BODY = {
    format: 'shp', srs: 3826, encoding: 'utf8', name: '都市計畫',
    layers: [{ name: '使用分區_面', located: true, fields: [{ name: 'ZONE', type: 'text', width: 10, precision: 0 }],
      features: [{ g: { type: 'Polygon', coordinates: [[[0, 0], [1, 0], [1, 1], [0, 0]]] }, p: ['R3'] }] }],
  }
  const send = (body: unknown, headers: Record<string, string>) =>
    app.inject({ method: 'POST', url: '/api/edit/vector-export', headers: { 'content-type': 'application/json', ...headers }, payload: JSON.stringify(body) })
  it('編輯者：回檔案內容與型別、不快取；GDAL 的警告放在 X-Fgis-Warnings（URL 編碼的 JSON）', async () => {
    const r = await send(BODY, { cookie: await cookie('editor1') })
    expect(r.statusCode).toBe(200)
    expect(r.headers['content-type']).toBe('application/zip')
    expect(r.headers['cache-control']).toBe('no-store')
    expect(r.rawPayload.toString()).toBe('ZIPDATA')
    expect(JSON.parse(decodeURIComponent(String(r.headers['x-fgis-warnings'])))).toEqual(['使用分區：Value 第三種 truncated'])
    expect(exports[0]).toMatchObject({ format: 'shp', name: '都市計畫', layers: [{ name: '使用分區_面' }] })
  })
  it('沒登入 401、檢視者 403、內容不對 400；都不轉檔。忙碌時照狀態碼回', async () => {
    expect((await send(BODY, {})).statusCode).toBe(401)
    expect((await send(BODY, { cookie: await cookie('viewer1') })).statusCode).toBe(403)
    const c = await cookie('editor1')
    const bad = await send({ ...BODY, format: 'kml' }, { cookie: c })
    expect(bad.statusCode).toBe(400)
    expect(exports).toEqual([])
    expect((await send({ ...BODY, name: 'busy' }, { cookie: c })).statusCode).toBe(429)
  })
})

describe('系統圖徵匯出（0112；開發期程第 12 項）', () => {
  const send = (body: unknown, headers: Record<string, string>) =>
    app.inject({ method: 'POST', url: '/api/edit/feature-export', headers: { 'content-type': 'application/json', ...headers }, payload: JSON.stringify(body) })
  const EXPORT = { mode: 'export', scope: 'filter', cond: { types: ['STR.BLD'] }, format: 'gpkg', srs: 3826, encoding: 'utf8', name: '建物', layerNames: { 'building:area': '建物' } }
  it('沒登入 401、檢視者 403；都不查資料庫', async () => {
    expect((await send({ mode: 'count', scope: 'filter' }, {})).statusCode).toBe(401)
    expect((await send({ mode: 'count', scope: 'filter' }, { cookie: await cookie('viewer1') })).statusCode).toBe(403)
    expect(feCalls).toEqual([])
  })
  it('count：把條件交給資料庫、回各圖層筆數；格式不對 400', async () => {
    const c = await cookie('editor1')
    const r = await send({ mode: 'count', scope: 'view', bbox: [120.6, 24.1, 120.7, 24.2], cond: { statuses: ['inactive'] } }, { cookie: c })
    expect(r.statusCode).toBe(200)
    expect(r.json()).toMatchObject({ total: 1, layers: [{ key: 'building:area', count: 1 }] })
    expect(feCalls[0]).toMatchObject({ fn: 'count', q: { scope: 'view', bbox: [120.6, 24.1, 120.7, 24.2], cond: { statuses: ['inactive'] } } })
    expect((await send({ mode: 'count', scope: 'view' }, { cookie: c })).statusCode).toBe(400)
  })
  it('export：多要一列（上限 5 萬＋1）、組成圖層交給轉檔，回檔案', async () => {
    const r = await send(EXPORT, { cookie: await cookie('editor1') })
    expect(r.statusCode).toBe(200)
    expect(r.rawPayload.toString()).toBe('ZIPDATA')
    expect(feCalls[0]).toMatchObject({ fn: 'rows', limit: ROW_LIMIT, from: 3826 })
    expect(exports[0]).toMatchObject({ format: 'gpkg', name: '建物', layers: [{ name: '建物', located: true }] })
    expect(exports[0].layers[0].features[0].p[0]).toBe(9)
    await send({ ...EXPORT, srs: 4326 }, { cookie: await cookie('editor1') })
    expect([(feCalls[1] as { from?: number }).from, exports[1].from]).toEqual([4326, 4326])
  })
  it('export：超過上限、沒有圖徵都回 422，不轉檔', async () => {
    const c = await cookie('editor1')
    feRows = Array.from({ length: ROW_LIMIT }, () => FE_ROW)
    const over = await send(EXPORT, { cookie: c })
    expect(over.statusCode).toBe(422)
    expect(over.json().message).toContain('50,000')
    feRows = []
    expect((await send(EXPORT, { cookie: c })).statusCode).toBe(422)
    expect(exports).toEqual([])
  })
})

describe('一般編輯拆成四種（0122；決策紀錄第 44 條第 17 節）', () => {
  const VEC = {
    format: 'geojson', srs: 3826, encoding: 'utf8', name: 'a',
    layers: [{ name: 'a', located: true, fields: [], features: [{ g: { type: 'Point', coordinates: [0, 0] }, p: [] }] }],
  }
  const req = async (u: string, method: 'GET' | 'POST' | 'PUT', url: string, payload?: unknown, raw = false) =>
    app.inject({
      method, url,
      headers: { cookie: await cookie(u), origin: ORIGIN, 'content-type': raw ? 'application/octet-stream' : 'application/json' },
      payload: raw ? Buffer.from('x') : payload === undefined ? undefined : JSON.stringify(payload),
    })
  const group = (u: string) => req(u, 'POST', '/api/edit/features/7/group', { baseVersion: 3, otherId: 9, role: 'parent', on: true })
  const imp = (u: string) => req(u, 'POST', '/api/edit/vector-import?name=a.kml', undefined, true)
  const vexp = (u: string) => req(u, 'POST', '/api/edit/vector-export', VEC)
  const fexp = (u: string) => req(u, 'POST', '/api/edit/feature-export', { mode: 'count', scope: 'filter', cond: { types: ['STR.BLD'] } })
  const gput = (u: string) => req(u, 'PUT', `/api/edit/georef/${'a'.repeat(64)}`, {})
  const gget = (u: string) => req(u, 'GET', `/api/edit/georef/${'a'.repeat(64)}?kind=image`)

  it('四種任一都能進編輯頁的讀取（選單）', async () => {
    for (const u of ['tempedit', 'tempexp', 'featexp']) {
      expect((await req(u, 'GET', '/api/edit/options')).statusCode, u).toBe(200)
    }
  })
  it('系統圖徵的寫入要 feat_edit：只有臨時圖層、匯出的權限都 403，不碰資料庫', async () => {
    for (const u of ['tempedit', 'tempexp', 'featexp']) {
      const r = await group(u)
      expect(r.statusCode, u).toBe(403)
      expect(r.json().message).toBe('只有能編輯系統圖徵的帳號能改')
    }
    expect(calls.filter((c) => c.fn === 'setGroup')).toEqual([])
    expect((await group('editor1')).statusCode).toBeLessThan(300)
  })
  it('讀入向量檔：temp_edit 或 temp_export 都可以；只有 feat_export 不行', async () => {
    expect((await imp('tempedit')).statusCode).toBe(200)
    expect((await imp('tempexp')).statusCode).toBe(200)
    const r = await imp('featexp')
    expect(r.statusCode).toBe(403)
    expect(r.json().message).toBe('只有能使用臨時圖層的帳號能讀入')
    expect(imports).toHaveLength(2)
  })
  it('輸出向量檔要 temp_export', async () => {
    const r = await vexp('tempedit')
    expect(r.statusCode).toBe(403)
    expect(r.json().message).toBe('只有能匯出臨時圖層的帳號能輸出')
    expect(exports).toEqual([])
    expect((await vexp('tempexp')).statusCode).toBe(200)
  })
  it('系統圖徵匯出要 feat_export；操作者交給資料庫決定範圍', async () => {
    for (const u of ['tempedit', 'tempexp']) {
      const r = await fexp(u)
      expect(r.statusCode, u).toBe(403)
      expect(r.json().message).toBe('只有能匯出系統圖徵的帳號能匯出')
    }
    expect(feCalls).toEqual([])
    expect((await fexp('featexp')).statusCode).toBe(200)
  })
  it('定位檔：存要 temp_edit；看 temp_edit 或 temp_export 都可以（這裡沒接定位檔功能：過了權限就是 503）', async () => {
    const no = await gput('tempexp')
    expect(no.statusCode).toBe(403)
    expect(no.json().message).toBe('只有能編輯臨時圖層的帳號能改定位檔')
    expect((await gput('tempedit')).statusCode).toBe(503)
    expect((await gget('tempexp')).statusCode).toBe(503)
    const f = await gget('featexp')
    expect(f.statusCode).toBe(403)
    expect(f.json().message).toBe('只有能使用臨時圖層的帳號能讀入')
  })
})
