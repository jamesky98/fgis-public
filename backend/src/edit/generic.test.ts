// 通用編輯的 API（全面整合 U2，generic.ts）：權限、輸入檢查、送進資料庫的參數、路由不被 /api/edit/:kind 吃掉。
// 規則本身在資料庫觸發器（冒煙測試第 234、235 項），這裡用假的 GenericRepo。
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword } from '../auth/password.js'
import { EditError, GEOM_IN, MAX_VERTICES, type Feature } from './edit.js'
import { layerLinked, parseShapeGeometry, parseShapeUpdate, PgGenericRepo, type GenericRepo } from './generic.js'
import type pg from 'pg'

const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

describe('坐標（0131：資料庫存經緯度）', () => {
  it('寫入標成 4326、不轉投影；讀取直接輸出 9 位、範圍直接用經緯度比對（包了 ST_Transform 就用不到空間索引）', async () => {
    expect(GEOM_IN('$1')).toBe('ST_SetSRID(ST_Force2D(ST_GeomFromGeoJSON($1)), 4326)')
    const sqls: string[] = []
    const query = async (sql: string) => { sqls.push(sql); return { rows: [] } }
    const pool = { query, connect: async () => ({ query, release: () => undefined }) } as unknown as pg.Pool
    const repo = new PgGenericRepo(pool)
    await repo.listShapes(['building'], [120.68, 24.13, 120.69, 24.14], false)
    await repo.getShape(1, 2)
    const reads = sqls.filter((x) => x.includes('geojson'))
    expect(reads).toHaveLength(2)
    for (const x of reads) {
      expect(x).toContain('ST_AsGeoJSON(geom, 9)')
      expect(x).not.toMatch(/ST_Transform|3826/)
    }
    // 0143：範圍比對在 edit.shapes_in_view（冒煙測試第 371 項）；view 的 layer 不能讀（每一列都呼叫函式）
    expect(reads[0]).toContain('edit.shapes_in_view($1::text[], $2, $3, $4, $5, $6, $7)')
    expect(reads[0]).toContain('k.in_layer AS layer,')
    expect(reads[0].match(/\blayer\b/g)).toHaveLength(1)
  })

  it('讀圖層：超過上限的圖層回報總數，沒超過的不列；layer_total 不進屬性', async () => {
    const row = (id: number, layer: string, total: number) => ({ id: String(id), feature_id: '9', layer, geojson: null, layer_total: total })
    const query = async () => ({ rows: [row(1, 'building', 5001), row(2, 'building', 5001), row(3, 'water', 5000)] })
    const repo = new PgGenericRepo({ query } as unknown as pg.Pool)
    const r = await repo.listShapes(['building', 'water'], [120.68, 24.13, 120.69, 24.14], false)
    expect(r.truncated).toEqual([{ layer: 'building', total: 5001 }])
    expect(r.features.map((f) => f.id)).toEqual([1, 2, 3])
    expect(r.features[0].properties).toEqual({ id: 1, featureId: 9, layer: 'building' })
  })
})

type Call = { fn: string; args: unknown[] }
let calls: Call[]
let fail: unknown
let app: FastifyInstance

const FEAT: Feature = { type: 'Feature', id: 9, geometry: null, properties: { id: 9, version: 3, typeCode: 'BND.9250000' } }
const SHAPE: Feature = { type: 'Feature', id: 70, geometry: { type: 'Point', coordinates: [120.68, 24.14] }, properties: { id: 70, featureId: 9, version: 1 } }

function fakeRepo(): GenericRepo {
  const rec = (fn: string, ret: unknown) => async (...args: unknown[]) => {
    calls.push({ fn, args })
    if (fail) throw fail
    return ret
  }
  return {
    listShapes: rec('listShapes', { features: [SHAPE], truncated: [{ layer: 'boundary', total: 6000 }] }) as GenericRepo['listShapes'],
    getShape: (async (...args: unknown[]) => (calls.push({ fn: 'getShape', args }), args[0] === 404 ? null : SHAPE)) as GenericRepo['getShape'],
    getFeature: (async (...args: unknown[]) => (calls.push({ fn: 'getFeature', args }), args[0] === 404 ? null : FEAT)) as GenericRepo['getFeature'],
    createFeature: rec('createFeature', 9) as GenericRepo['createFeature'],
    updateFeature: rec('updateFeature', undefined) as GenericRepo['updateFeature'],
    removeFeature: rec('removeFeature', undefined) as GenericRepo['removeFeature'],
    addShape: rec('addShape', 70) as GenericRepo['addShape'],
    updateShape: rec('updateShape', undefined) as GenericRepo['updateShape'],
    removeShape: rec('removeShape', undefined) as GenericRepo['removeShape'],
    cutShape: rec('cutShape', 11) as GenericRepo['cutShape'],
    joinShapes: rec('joinShapes', undefined) as GenericRepo['joinShapes'],
    pairShapes: rec('pairShapes', 2) as GenericRepo['pairShapes'],
    splitShapes: rec('splitShapes', 12) as GenericRepo['splitShapes'],
    cutJunction: rec('cutJunction', { id: 501, name: '甲路／乙路口', version: 1, geomId: 601, area: 320, face: SQUARE, roads: [] }) as GenericRepo['cutJunction'],
  }
}

beforeEach(() => {
  calls = []
  fail = undefined
  const repo = new MemoryAuthRepo()
  const add = (id: number, username: string, role: 'viewer' | 'editor' | 'admin') =>
    repo.users.push({ id, username, displayName: username, role, status: 'active', mustChangePassword: false, passwordHash: pwHash, failedCount: 0, lockedUntil: null })
  add(1, 'viewer1', 'viewer')
  add(2, 'editor1', 'editor')
  app = buildApp({
    auth: new AuthService(repo, { sessionTtlMs: 3600_000 }),
    search: { search: async () => [] },
    generic: fakeRepo(),
    cookieSecure: false,
    allowedOrigins: ['http://fgis.example'],
  })
})

async function cookie(username: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } })
  const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
  return `${SESSION_COOKIE}=${c.value}`
}

const SQUARE = { type: 'Polygon', coordinates: [[[120.68, 24.13], [120.681, 24.13], [120.681, 24.131], [120.68, 24.131], [120.68, 24.13]]] }
const LINE = { type: 'LineString', coordinates: [[120.68, 24.13], [120.681, 24.131]] }
const NEW = { name: '光大里', typeCode: 'BND.9250000', role: 'surface', geometry: SQUARE }

describe('權限', () => {
  it('沒登入 401、檢視者 403；都不碰資料庫', async () => {
    expect((await app.inject({ method: 'POST', url: '/api/edit/features', payload: NEW })).statusCode).toBe(401)
    const v = await app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: await cookie('viewer1') }, payload: NEW })
    expect(v.statusCode).toBe(403)
    const r = await app.inject({ method: 'GET', url: '/api/edit/shapes?layer=boundary&bbox=120.68,24.13,120.69,24.14', headers: { cookie: await cookie('viewer1') } })
    expect(r.statusCode).toBe(403)
    expect(calls).toEqual([])
  })
})

describe('讀取', () => {
  it('一個圖層範圍內的形狀：要圖層代碼與 bbox；範圍太大擋', async () => {
    const c = await cookie('editor1')
    const ok = await app.inject({ method: 'GET', url: '/api/edit/shapes?layer=boundary&bbox=120.68,24.13,120.69,24.14&inactive=1', headers: { cookie: c } })
    expect(ok.statusCode).toBe(200)
    expect(ok.headers['cache-control']).toBe('no-store')
    expect(calls).toEqual([{ fn: 'listShapes', args: [['boundary'], [120.68, 24.13, 120.69, 24.14], true, 'editor1'] }])   // 0120：以操作者身分讀
    expect(ok.json()).toEqual({ type: 'FeatureCollection', features: [SHAPE], truncated: [{ layer: 'boundary', total: 6000 }] })
    // 0143：一次讀好幾個圖層（重複的只算一次）；其中一個代碼不對整個擋
    calls = []
    const many = (l: string) => app.inject({ method: 'GET', url: `/api/edit/shapes?layer=${l}&bbox=120.68,24.13,120.69,24.14`, headers: { cookie: c } })
    expect((await many('building,water,building')).statusCode).toBe(200)
    expect(calls[0].args[0]).toEqual(['building', 'water'])
    expect((await many('building,Bad-Code')).statusCode).toBe(400)
    expect((await many('building,')).statusCode).toBe(400)
    expect((await many(Array.from({ length: 51 }, (_, i) => `l${i}`).join(','))).statusCode).toBe(400)
    expect((await app.inject({ method: 'GET', url: '/api/edit/shapes?bbox=120.68,24.13,120.69,24.14', headers: { cookie: c } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'GET', url: '/api/edit/shapes?layer=Bad-Code&bbox=120.68,24.13,120.69,24.14', headers: { cookie: c } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'GET', url: '/api/edit/shapes?layer=boundary&bbox=120,24,121,25', headers: { cookie: c } })).statusCode).toBe(400)
  })

  it('一筆的屬性、一個形狀（要 featureId）；找不到 404', async () => {
    const c = await cookie('editor1')
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/9', headers: { cookie: c } })).json()).toEqual(FEAT)
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/404', headers: { cookie: c } })).statusCode).toBe(404)
    expect((await app.inject({ method: 'GET', url: '/api/edit/shapes/70?featureId=9', headers: { cookie: c } })).statusCode).toBe(200)
    expect((await app.inject({ method: 'GET', url: '/api/edit/shapes/70', headers: { cookie: c } })).statusCode).toBe(404)
    // 舊的路由照舊（features/:id/shapes 是形狀樹，不是這裡）
    expect(calls.map((x) => x.fn)).toEqual(['getFeature', 'getFeature', 'getShape'])
  })
})

describe('新增、修改、刪除一筆', () => {
  it('新增沒有幾何的（0078，原 /api/edit/bare）：不帶形狀；可以同時收一個子圖徵（要帶它的版本號）；帶形狀、子圖徵缺版本號擋', async () => {
    const c = await cookie('editor1')
    const base = { name: '台灣大道', typeCode: 'TRN.ROAD', extraTypes: [], status: 'active', noGeom: true }
    const post = (payload: Record<string, unknown>) => app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: c }, payload })
    expect((await post(base)).statusCode).toBe(201)
    expect(calls[0]).toEqual({ fn: 'createFeature', args: ['editor1', {
      name: '台灣大道', shortName: null, typeCode: 'TRN.ROAD', extraTypes: [], status: 'active',
      existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, noGeom: true, child: null,
    }] })
    calls = []
    expect((await post({ ...base, childId: 12, childVersion: 3 })).statusCode).toBe(201)
    expect((calls[0].args[1] as Record<string, unknown>).child).toEqual({ id: 12, version: 3 })
    calls = []
    const bad = [
      await post({ ...base, role: 'surface', geometry: SQUARE }),
      await post({ ...base, childId: 12 }),
      await post({ ...base, childId: 0, childVersion: 3 }),
    ]
    expect(bad.map((r) => [r.statusCode, r.json().message])).toEqual([
      [400, '沒有幾何的圖徵不能帶形狀'], [400, '缺少子圖徵的版本號（請重新載入）'], [400, '子圖徵編號不正確'],
    ])
    expect(calls).toEqual([])
  })

  it('新增：帶第一個形狀（角色與點線面要相符）', async () => {
    const c = await cookie('editor1')
    const res = await app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: c }, payload: NEW })
    expect(res.statusCode).toBe(201)
    expect(calls[0]).toEqual({ fn: 'createFeature', args: ['editor1', {
      name: '光大里', shortName: null, typeCode: 'BND.9250000', extraTypes: [], status: 'active',
      existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, noGeom: false, role: 'surface', geometry: SQUARE, linked: [],
    }] })
    calls = []
    // 0080：吸附到相鄰形狀的邊上加的頂點一起傳下去（建物原本就有）；重複的擋
    const lk = [{ id: 71, featureId: 10, baseVersion: 2, geometry: SQUARE }]
    expect((await app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: c }, payload: { ...NEW, linked: lk } })).statusCode).toBe(201)
    expect((calls[0].args[1] as { linked: unknown }).linked).toEqual(lk)
    calls = []
    const dup = await app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: c }, payload: { ...NEW, linked: [...lk, ...lk] } })
    expect([dup.statusCode, dup.json().message]).toEqual([400, '相鄰形狀重複，或包含這個形狀自己'])
    const bad = await app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: c }, payload: { ...NEW, role: 'centerline' } })
    expect([bad.statusCode, bad.json().message]).toEqual([400, '形狀必須是線'])
    const role = await app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: c }, payload: { ...NEW, role: 'nope' } })
    expect([role.statusCode, role.json().message]).toEqual([400, '形狀的角色不正確'])
    const cls = await app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: c }, payload: { ...NEW, typeCode: '' } })
    expect([cls.statusCode, cls.json().message]).toEqual([400, '請選擇主分類'])
    expect(calls).toEqual([])
  })

  it('修改：要 baseVersion；換成面的級別 undefined 不改、null 改回自動、0 擋', async () => {
    const c = await cookie('editor1')
    const body = { ...NEW, baseVersion: 3 }
    expect((await app.inject({ method: 'PUT', url: '/api/edit/features/9', headers: { cookie: c }, payload: body })).statusCode).toBe(200)
    expect((calls[0].args[3] as { shapeZoom?: unknown }).shapeZoom).toBeUndefined()
    calls = []
    await app.inject({ method: 'PUT', url: '/api/edit/features/9', headers: { cookie: c }, payload: { ...body, shapeZoom: null } })
    expect(calls[0].args.slice(0, 3)).toEqual(['editor1', 9, 3])
    expect((calls[0].args[3] as { shapeZoom?: unknown }).shapeZoom).toBeNull()
    calls = []
    expect((await app.inject({ method: 'PUT', url: '/api/edit/features/9', headers: { cookie: c }, payload: { ...body, shapeZoom: 0 } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'PUT', url: '/api/edit/features/9', headers: { cookie: c }, payload: NEW })).statusCode).toBe(400)
    expect(calls).toEqual([])
  })

  it('修改時一起解除坐落於的地標（0061；0080 由建物的 PUT 搬過來）：傳下去；沒帶＝空；重複、缺版本號 400', async () => {
    const c = await cookie('editor1')
    const put = (unlinkOccupants: unknown) =>
      app.inject({ method: 'PUT', url: '/api/edit/features/9', headers: { cookie: c }, payload: { ...NEW, baseVersion: 3, unlinkOccupants } })
    expect((await put([{ id: 11, baseVersion: 3 }, { id: 12, baseVersion: 1 }])).statusCode).toBe(200)
    expect(calls[0].args[4]).toEqual([{ id: 11, baseVersion: 3 }, { id: 12, baseVersion: 1 }])
    calls = []
    expect((await put(undefined)).statusCode).toBe(200)
    expect(calls[0].args[4]).toEqual([])
    calls = []
    const bad = [await put([{ id: 11, baseVersion: 3 }, { id: 11, baseVersion: 3 }]), await put([{ id: 11 }]), await put('11')]
    expect(bad.map((r) => r.statusCode)).toEqual([400, 400, 400])
    expect(calls).toEqual([])
  })

  it('坐落於（0082，地標改走通用編輯）：新增、修改帶建物 id 傳下去；null＝解除；沒帶＝不改；0、字串 400', async () => {
    const c = await cookie('editor1')
    const post = (locatedIn: unknown) => app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: c }, payload: { ...NEW, locatedIn } })
    const put = (locatedIn: unknown) =>
      app.inject({ method: 'PUT', url: '/api/edit/features/9', headers: { cookie: c }, payload: { ...NEW, baseVersion: 3, locatedIn } })
    expect((await post(210887)).statusCode).toBe(201)
    expect((calls[0].args[1] as { locatedIn?: unknown }).locatedIn).toBe(210887)
    calls = []
    expect((await put(210888)).statusCode).toBe(200)
    expect((calls[0].args[3] as { locatedIn?: unknown }).locatedIn).toBe(210888)
    calls = []
    expect((await put(null)).statusCode).toBe(200)
    expect((calls[0].args[3] as { locatedIn?: unknown }).locatedIn).toBeNull()
    calls = []
    expect((await put(undefined)).statusCode).toBe(200)
    expect('locatedIn' in (calls[0].args[3] as object)).toBe(false)
    calls = []
    const bad = [await post(0), await put('210887'), await put(-1), await put(1.5)]
    expect(bad.map((r) => [r.statusCode, r.json().message])).toEqual(Array(4).fill([400, '坐落於的建物編號不正確']))
    expect(calls).toEqual([])
  })

  it('英文名稱（0107）：新增、修改帶字串傳下去；null＝清掉；沒帶＝不改；不是字串、太長 400', async () => {
    const c = await cookie('editor1')
    const post = (nameEn: unknown) => app.inject({ method: 'POST', url: '/api/edit/features', headers: { cookie: c }, payload: { ...NEW, nameEn } })
    const put = (nameEn: unknown) =>
      app.inject({ method: 'PUT', url: '/api/edit/features/9', headers: { cookie: c }, payload: { ...NEW, baseVersion: 3, nameEn } })
    expect((await post('Guangda Village')).statusCode).toBe(201)
    expect((calls[0].args[1] as { nameEn?: unknown }).nameEn).toBe('Guangda Village')
    calls = []
    expect((await put('Taichung Station')).statusCode).toBe(200)
    expect((calls[0].args[3] as { nameEn?: unknown }).nameEn).toBe('Taichung Station')
    calls = []
    expect((await put(null)).statusCode).toBe(200)
    expect((calls[0].args[3] as { nameEn?: unknown }).nameEn).toBeNull()
    calls = []
    expect((await put(undefined)).statusCode).toBe(200)
    expect('nameEn' in (calls[0].args[3] as object)).toBe(false)
    calls = []
    const bad = [await post(12), await put('x'.repeat(201))]
    expect(bad.map((r) => [r.statusCode, r.json().message])).toEqual([[400, '文字欄位格式不正確'], [400, '文字太長（上限 200 字）']])
    expect(calls).toEqual([])
  })

  it('刪除要 baseVersion；資料庫擋下的訊息原樣轉出（409／422）', async () => {
    const c = await cookie('editor1')
    expect((await app.inject({ method: 'DELETE', url: '/api/edit/features/9', headers: { cookie: c } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'DELETE', url: '/api/edit/features/9?baseVersion=3', headers: { cookie: c } })).statusCode).toBe(200)
    expect(calls[0]).toEqual({ fn: 'removeFeature', args: ['editor1', 9, 3] })
    fail = new EditError('還有使用中的圖徵坐落在這一筆，請先處理', 422)
    const r = await app.inject({ method: 'DELETE', url: '/api/edit/features/9?baseVersion=3', headers: { cookie: c } })
    expect([r.statusCode, r.json().message]).toEqual([422, '還有使用中的圖徵坐落在這一筆，請先處理'])
  })
})

describe('形狀：加、改、拿掉', () => {
  it('加一個形狀：圖徵的版本號、角色、點線面', async () => {
    const c = await cookie('editor1')
    const ok = await app.inject({ method: 'POST', url: '/api/edit/features/9/shapes', headers: { cookie: c }, payload: { baseVersion: 3, role: 'centerline', geometry: LINE } })
    expect(ok.statusCode).toBe(201)
    // 沒帶單線標記＝null（資料庫依分類的顯示設定決定預設，0077）；帶了照送
    expect(calls[0]).toEqual({ fn: 'addShape', args: ['editor1', 9, 3, { role: 'centerline', geometry: LINE, asShape: null, linked: [] }] })
    calls = []
    const lk = [{ id: 71, featureId: 10, baseVersion: 2, geometry: LINE }]
    await app.inject({ method: 'POST', url: '/api/edit/features/9/shapes', headers: { cookie: c }, payload: { baseVersion: 3, role: 'centerline', geometry: LINE, asShape: false, linked: lk } })
    expect(calls[0]).toEqual({ fn: 'addShape', args: ['editor1', 9, 3, { role: 'centerline', geometry: LINE, asShape: false, linked: lk }] })
    calls = []
    expect((await app.inject({ method: 'POST', url: '/api/edit/features/9/shapes', headers: { cookie: c },
      payload: { baseVersion: 3, role: 'centerline', geometry: LINE, linked: [{ id: 71, featureId: 10, geometry: LINE }] } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'POST', url: '/api/edit/features/9/shapes', headers: { cookie: c }, payload: { role: 'centerline', geometry: LINE } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'POST', url: '/api/edit/features/9/shapes', headers: { cookie: c }, payload: { baseVersion: 3, role: 'anchor', geometry: LINE } })).statusCode).toBe(400)
    expect(calls).toEqual([])
  })

  it('改形狀：要 featureId 與形狀的版本號；相鄰形狀不能重複、不能是自己', async () => {
    const c = await cookie('editor1')
    const body = { featureId: 9, baseVersion: 1, geometry: SQUARE, linked: [{ id: 71, featureId: 10, baseVersion: 2, geometry: SQUARE }] }
    const ok = await app.inject({ method: 'PUT', url: '/api/edit/shapes/70', headers: { cookie: c }, payload: body })
    expect(ok.statusCode).toBe(200)
    expect(calls[0]).toEqual({ fn: 'updateShape', args: ['editor1', 70, { featureId: 9, baseVersion: 1, geometry: SQUARE, linked: body.linked }] })
    expect(calls[1]).toEqual({ fn: 'getShape', args: [70, 9, 'editor1'] })
    calls = []
    const self = await app.inject({ method: 'PUT', url: '/api/edit/shapes/70', headers: { cookie: c },
      payload: { ...body, linked: [{ id: 70, featureId: 9, baseVersion: 1, geometry: SQUARE }] } })
    expect([self.statusCode, self.json().message]).toEqual([400, '相鄰形狀重複，或包含這個形狀自己'])
    // 同一個形狀共用在別筆底下（同 id、不同 featureId）不算自己
    expect((await app.inject({ method: 'PUT', url: '/api/edit/shapes/70', headers: { cookie: c },
      payload: { ...body, linked: [{ id: 70, featureId: 10, baseVersion: 1, geometry: SQUARE }] } })).statusCode).toBe(200)
    expect((await app.inject({ method: 'PUT', url: '/api/edit/shapes/70', headers: { cookie: c }, payload: { ...body, featureId: undefined } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'PUT', url: '/api/edit/shapes/70', headers: { cookie: c }, payload: { ...body, asShape: 'yes' } })).statusCode).toBe(400)
  })

  it('拿掉一個形狀：圖徵、形狀兩個版本號都要', async () => {
    const c = await cookie('editor1')
    expect((await app.inject({ method: 'DELETE', url: '/api/edit/shapes/70?featureId=9&baseVersion=3', headers: { cookie: c } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'DELETE', url: '/api/edit/shapes/70?featureId=9&baseVersion=3&geomVersion=1', headers: { cookie: c } })).statusCode).toBe(200)
    expect(calls[0]).toEqual({ fn: 'removeShape', args: ['editor1', 9, 3, 70, 1] })
  })
})

describe('形狀操作（U3，0076）', () => {
  const LINE2 = { type: 'LineString', coordinates: [[120.681, 24.131], [120.682, 24.132]] }
  it('截斷：要 featureId、形狀版本號，keep、take 都要是線；回傳新的一筆', async () => {
    const c = await cookie('editor1')
    const ok = await app.inject({ method: 'POST', url: '/api/edit/shapes/70/cut', headers: { cookie: c }, payload: { featureId: 9, baseVersion: 1, keep: LINE, take: LINE2 } })
    expect(ok.statusCode).toBe(200)
    expect(calls[0]).toEqual({ fn: 'cutShape', args: ['editor1', 9, 70, 1, LINE, LINE2] })
    expect(calls[1]).toEqual({ fn: 'getFeature', args: [11, 'editor1'] })
    calls = []
    expect((await app.inject({ method: 'POST', url: '/api/edit/shapes/70/cut', headers: { cookie: c }, payload: { baseVersion: 1, keep: LINE, take: LINE2 } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'POST', url: '/api/edit/shapes/70/cut', headers: { cookie: c }, payload: { featureId: 9, baseVersion: 1, keep: SQUARE, take: LINE2 } })).statusCode).toBe(400)
    expect(calls).toEqual([])
  })

  it('接合：兩個形狀與兩筆圖徵的版本號都要；自己接自己擋', async () => {
    const c = await cookie('editor1')
    const body = { featureId: 9, baseVersion: 1, otherId: 71, otherFeatureId: 10, otherVersion: 2, geometry: LINE, keepBaseVersion: 3, dropBaseVersion: 4 }
    expect((await app.inject({ method: 'POST', url: '/api/edit/shapes/70/join', headers: { cookie: c }, payload: body })).statusCode).toBe(200)
    expect(calls[0]).toEqual({ fn: 'joinShapes', args: ['editor1', 70, body] })
    calls = []
    expect((await app.inject({ method: 'POST', url: '/api/edit/shapes/70/join', headers: { cookie: c }, payload: { ...body, dropBaseVersion: undefined } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'POST', url: '/api/edit/shapes/70/join', headers: { cookie: c }, payload: { ...body, otherId: 70, otherFeatureId: 9 } })).statusCode).toBe(400)
    expect(calls).toEqual([])
  })

  it('合併面、併成多塊：路徑決定哪一種；其他路徑 404', async () => {
    const c = await cookie('editor1')
    const body = { featureId: 9, baseVersion: 3, otherId: 71, otherFeatureId: 10, otherVersion: 2 }
    const m = await app.inject({ method: 'POST', url: '/api/edit/shapes/70/merge-area', headers: { cookie: c }, payload: body })
    expect([m.statusCode, m.json()]).toEqual([200, { movedLocatedIn: 2 }])
    await app.inject({ method: 'POST', url: '/api/edit/shapes/70/collect', headers: { cookie: c }, payload: body })
    expect(calls.map((x) => x.args.slice(1, 3))).toEqual([['merge', 70], ['collect', 70]])
    expect((await app.inject({ method: 'POST', url: '/api/edit/shapes/70/explode', headers: { cookie: c }, payload: body })).statusCode).toBe(404)
  })

  it('拆開：段（塊）編號 1 起算、不重複；切斷過的形狀一起送', async () => {
    const c = await cookie('editor1')
    const take = [{ geomId: 70, version: 1, parts: [2], geometry: { type: 'MultiLineString', coordinates: [LINE.coordinates, LINE2.coordinates] } }]
    expect((await app.inject({ method: 'POST', url: '/api/edit/features/9/split', headers: { cookie: c }, payload: { baseVersion: 3, take } })).statusCode).toBe(200)
    expect(calls[0]).toEqual({ fn: 'splitShapes', args: ['editor1', 9, 3, take] })
    calls = []
    expect((await app.inject({ method: 'POST', url: '/api/edit/features/9/split', headers: { cookie: c }, payload: { baseVersion: 3, take: [{ geomId: 70, version: 1, parts: [0] }] } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'POST', url: '/api/edit/features/9/split', headers: { cookie: c }, payload: { baseVersion: 3, take: [{ geomId: 70, version: 1, parts: [1, 1] }] } })).statusCode).toBe(400)
    expect(calls).toEqual([])
  })
})

describe('切路口（0088，T2b：先預覽再確認）', () => {
  const AT = [120.6466, 24.1636]
  const post = async (url: string, payload: Record<string, unknown>, who = 'editor1') =>
    app.inject({ method: 'POST', url, headers: { cookie: await cookie(who) }, payload })

  it('預覽：只要交會點，expect 是 null（資料庫切了就退回）；回 200', async () => {
    const r = await post('/api/edit/junctions/preview', { at: AT, expect: { roads: [1, 2], face: SQUARE } })
    expect([r.statusCode, r.json().id]).toEqual([200, 501])
    expect(calls).toEqual([{ fn: 'cutJunction', args: ['editor1', AT, null] }])
  })

  it('確認：送回預覽看到的道路與路口面；回 201', async () => {
    const r = await post('/api/edit/junctions', { at: AT, expect: { roads: [11, 12], face: SQUARE } })
    expect(r.statusCode).toBe(201)
    expect(calls).toEqual([{ fn: 'cutJunction', args: ['editor1', AT, { roads: [11, 12], face: SQUARE }] }])
  })

  it('輸入不對擋、檢視者 403；都不碰資料庫', async () => {
    const bad = [
      await post('/api/edit/junctions/preview', { at: [190, 24] }),
      await post('/api/edit/junctions', { at: AT }),
      await post('/api/edit/junctions', { at: AT, expect: { roads: [11], face: SQUARE } }),
      await post('/api/edit/junctions', { at: AT, expect: { roads: [11, 0], face: SQUARE } }),
      await post('/api/edit/junctions', { at: AT, expect: { roads: [11, 12], face: LINE } }),
    ]
    expect(bad.map((r) => [r.statusCode, r.json().message])).toEqual([
      [400, '請在地圖上點道路的交會點（坐標不正確）'], [400, '缺少預覽的結果：請先預覽再確認'],
      [400, '預覽的道路清單不正確：請重新預覽'], [400, '預覽的道路清單不正確：請重新預覽'], [400, '預覽的路口面不正確：請重新預覽'],
    ])
    expect((await post('/api/edit/junctions/preview', { at: AT }, 'viewer1')).statusCode).toBe(403)
    expect(calls).toEqual([])
  })

  it('資料庫擋（不是路口、預覽之後被改過）：回 422 與資料庫的訊息', async () => {
    fail = new EditError('這裡不是路口：交會的道路只有 2 個方向（同一條路的接續或轉彎）', 422)
    const r = await post('/api/edit/junctions/preview', { at: AT })
    expect([r.statusCode, r.json().message]).toEqual([422, '這裡不是路口：交會的道路只有 2 個方向（同一條路的接續或轉彎）'])
  })
})

describe('PgGenericRepo.cutJunction（送進資料庫的語句）', () => {
  // 假的連線：模擬 STABLE 函式的快照——edit.junction_info 和 edit.cut_junction 寫在同一條語句時看不到剛切出來的路口（回 NULL）
  // （2026-11-13 部署後實測抓到：預覽回 500）
  function fakePool(reviewOn = false) {
    const sqls: string[] = []
    const cut = new Set<number>()
    const client = {
      async query(sql: string, params: unknown[] = []) {
        sqls.push(sql)
        if (sql.includes('core.review_on()')) return { rows: [{ on: reviewOn, m: null }] }
        if (sql.includes('cut_junction') && sql.includes('junction_info')) return { rows: [{ j: null }] }
        if (sql.includes('cut_junction')) { cut.add(501); return { rows: [{ id: 501 }] } }
        if (sql.includes('junction_info')) {
          return { rows: [{ j: cut.has(Number(params[0])) ? { id: '501', name: '甲路／乙路口', version: 1, geomId: '601', area: '320.0', face: SQUARE, roads: [{ id: '11', name: '甲路', typeName: null }] } : null }] }
        }
        return { rows: [] }
      },
      release() {},
    }
    return { pool: { connect: async () => client } as unknown as pg.Pool, sqls }
  }
  it('預覽：切和讀分兩條語句，讀得到剛切的路口；最後退回', async () => {
    const { pool, sqls } = fakePool()
    const j = await new PgGenericRepo(pool).cutJunction('editor1', [120.65, 24.16], null)
    expect([j.id, j.geomId, j.area, j.roads[0].id]).toEqual([501, 601, 320, 11])
    expect(sqls.at(-1)).toBe('ROLLBACK')
  })
  it('審查開關打開：預覽也要先開始記操作（否則資料庫擋寫入），最後退回', async () => {
    const { pool, sqls } = fakePool(true)
    expect((await new PgGenericRepo(pool).cutJunction('editor1', [120.65, 24.16], null)).id).toBe(501)
    const at = (k: string) => sqls.findIndex((x) => x.includes(k))
    expect(at('review_begin_op')).toBeGreaterThan(-1)
    expect(at('review_begin_op')).toBeLessThan(at('cut_junction'))
    expect(at('review_save_op')).toBe(-1)
    expect(sqls.at(-1)).toBe('ROLLBACK')
  })
  it('確認：最後提交', async () => {
    const { pool, sqls } = fakePool()
    await new PgGenericRepo(pool).cutJunction('editor1', [120.65, 24.16], { roads: [11, 12], face: SQUARE as never })
    expect(sqls.at(-1)).toBe('COMMIT')
  })
})

describe('輸入檢查（函式）', () => {
  it('圖層連動（0079）：同一個圖層一律可以；不同圖層看設定，順序不拘', () => {
    const links: [string, string][] = [['building', 'water']]
    expect(layerLinked(links, 'water', 'water')).toBe(true)
    expect(layerLinked(links, 'building', 'water')).toBe(true)
    expect(layerLinked(links, 'water', 'building')).toBe(true)
    expect(layerLinked(links, 'building', 'landmark_area')).toBe(false)
    expect(layerLinked([], 'building', 'water')).toBe(false)
  })
  it('形狀：依型別判斷點線面、地圖的範圍（全世界都可以）、頂點上限', () => {
    expect(parseShapeGeometry({ type: 'Point', coordinates: [120.6, 24.1, 30] })).toEqual({ type: 'Point', coordinates: [120.6, 24.1] })
    expect(parseShapeGeometry({ type: 'Point', coordinates: [180.1, 24.1] })).toEqual({ error: '點的坐標超出地圖的範圍（經度 ±180、緯度 ±85）' })
    expect(parseShapeGeometry({ type: 'Point', coordinates: [10, -85.1] })).toHaveProperty('error')
    expect(parseShapeGeometry({ type: 'Point', coordinates: [NaN, 10] })).toHaveProperty('error')
    for (const c of [[139.767, 35.681], [-0.1246, 51.5007], [-70.65, -33.45], [179.9, -85]]) expect(parseShapeGeometry({ type: 'Point', coordinates: c })).toEqual({ type: 'Point', coordinates: c })
    expect(parseShapeGeometry(LINE, 'area')).toEqual({ error: '形狀必須是面' })
    expect(parseShapeGeometry({ type: 'LineString', coordinates: [[120.6, 24.1]] })).toEqual({ error: '線的坐標不正確或超出地圖的範圍（每一段至少兩個點）' })
    expect(parseShapeGeometry({ type: 'MultiPolygon', coordinates: [SQUARE.coordinates] })).toEqual({ type: 'MultiPolygon', coordinates: [SQUARE.coordinates] })
    const many = Array.from({ length: MAX_VERTICES + 1 }, (_, i) => [120.6 + i * 1e-6, 24.1])
    expect(parseShapeGeometry({ type: 'LineString', coordinates: many })).toEqual({ error: `形狀的頂點太多（${MAX_VERTICES + 1} 個，上限 ${MAX_VERTICES}）` })
    expect(parseShapeGeometry({ type: 'GeometryCollection', coordinates: [] })).toEqual({ error: '形狀必須是點、線或面' })
  })

  it('改形狀：單線標記只有給了才帶', () => {
    expect(parseShapeUpdate({ featureId: 9, baseVersion: 1, geometry: LINE }, 70)).toEqual({ featureId: 9, baseVersion: 1, geometry: LINE, linked: [] })
    expect(parseShapeUpdate({ featureId: 9, baseVersion: 1, geometry: LINE, asShape: true }, 70)).toEqual({ featureId: 9, baseVersion: 1, geometry: LINE, linked: [], asShape: true })
  })
})
