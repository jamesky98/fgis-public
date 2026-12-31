// 分類屬性欄位的 API（0043；決策紀錄第 20 條）：權限（檢視者讀、編輯者改、管理者管欄位與代碼表）、輸入檢查、錯誤轉換。
// 資料庫換成假的 AttrRepo；型別、範圍、路徑、換分類保留、有值不能刪等規則在資料庫，由冒煙測試第 157～165 項驗
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { EditError } from '../edit/edit.js'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword } from '../auth/password.js'
import type { LegacyRole as Role } from '../auth/roles.js'
import {
  AttrError, isProblem, parseAttrDefPatch, parseAttrPatch, parseCodeItem, parseCodeList, parseIdList, parseNewAttrDef, toAttrError,
  type AttrRepo, type ClassAttrs,
} from './attrs.js'

const ORIGIN = 'https://fgis.example.com'
const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

const CLASSES: ClassAttrs[] = [{ typeCode: 'LMK.LIFE.SHOP', typeName: '商店', isPrimary: true, path: ['地標', '生活', '商店'], fields: [] }]

type Call = { op: string; actor: string; args: unknown[] }
class FakeAttrRepo implements AttrRepo {
  calls: Call[] = []
  fail: unknown = null
  private rec(op: string, actor: string, ...args: unknown[]) {
    this.calls.push({ op, actor, args })
    if (this.fail) throw this.fail
  }
  async featureAttrs(id: number, scope: 'public' | 'edit') {
    this.calls.push({ op: 'featureAttrs', actor: '', args: [id, scope] })
    return id === 404 ? null : CLASSES
  }
  async typeAttrDefs(type: string) { this.calls.push({ op: 'typeAttrDefs', actor: '', args: [type] }); return [] }
  async patch(actor: string, id: number, type: string, values: Record<string, unknown>, expected: Record<string, unknown>) {
    this.rec('patch', actor, id, type, values, expected)
    return { '12': 3 }
  }
  async adminDefs() { return [] }
  async addDef(actor: string, type: string, d: unknown) { this.rec('addDef', actor, type, d); return 21 }
  async setDef(actor: string, id: number, d: unknown) { this.rec('setDef', actor, id, d) }
  async setDefOrder(actor: string, type: string, ids: number[]) { this.rec('setDefOrder', actor, type, ids) }
  async setDefState(actor: string, id: number, st: string) { this.rec('setDefState', actor, id, st) }
  async deleteDef(actor: string, id: number) { this.rec('deleteDef', actor, id) }
  async missing() { return { items: [], total: 0 } }
  async codeLists() { return [] }
  async addCodeList(actor: string, code: string, name: string, note: string | null) { this.rec('addCodeList', actor, code, name, note) }
  async setCodeList(actor: string, code: string, name: string, note: string | null, st: string, nameEn?: string | null) {
    this.rec('setCodeList', actor, code, name, note, st, nameEn)
  }
  async deleteCodeList(actor: string, code: string) { this.rec('deleteCodeList', actor, code) }
  async setCodeItem(actor: string, list: string, code: string, name: string, so: number | null, st: string, nameEn?: string | null) {
    this.rec('setCodeItem', actor, list, code, name, so, st, nameEn)
  }
  async deleteCodeItem(actor: string, list: string, code: string) { this.rec('deleteCodeItem', actor, list, code) }
}

let repo: MemoryAuthRepo
let attrs: FakeAttrRepo
let app: FastifyInstance

function addUser(id: number, username: string, role: Role, extra: Partial<MemoryAuthRepo['users'][number]> = {}) {
  repo.users.push({ id, username, displayName: username, role, status: 'active', mustChangePassword: false, passwordHash: pwHash, failedCount: 0, lockedUntil: null, ...extra })
}

beforeEach(() => {
  repo = new MemoryAuthRepo()
  attrs = new FakeAttrRepo()
  const auth = new AuthService(repo, { now: () => new Date('2099-01-01T00:00:00Z'), sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 60_000 })
  app = buildApp({ auth, search: { search: async () => [] }, attrs, cookieSecure: true, allowedOrigins: [ORIGIN] })
  addUser(1, 'viewer1', 'viewer')
  addUser(2, 'editor1', 'editor')
  addUser(3, 'admin1', 'admin')
  addUser(4, 'freshviewer', 'viewer', { mustChangePassword: true })
})

async function cookieFor(username: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } })
  return `${SESSION_COOKIE}=${res.cookies.find((x) => x.name === SESSION_COOKIE)!.value}`
}
const go = (method: string, url: string, cookie?: string, payload?: unknown) =>
  app.inject({ method: method as 'GET', url, payload: payload as object, headers: cookie ? { cookie } : {} })

const PATCH = { typeCode: 'LMK.LIFE.SHOP', values: { '12': 3, '13': null }, expected: { '12': 2 } }
const EDITOR_ROUTES: [string, string, unknown?][] = [
  ['GET', '/api/edit/features/5/attrs'],
  ['GET', '/api/edit/types/LMK.LIFE.SHOP/attr-defs'],
  ['PATCH', '/api/edit/features/5/attrs', PATCH],
]
const ADMIN_ROUTES: [string, string, unknown?][] = [
  ['GET', '/api/admin/types/LMK.LIFE/attrs'],
  ['POST', '/api/admin/types/LMK.LIFE/attrs', { code: 'area', name: '面積', dataType: 'number', unit: 'm²', minValue: 0 }],
  ['PUT', '/api/admin/types/LMK.LIFE/attrs/order', { ids: [3, 1, 2] }],
  ['PATCH', '/api/admin/attrs/3', { dataType: 'number', name: '樓地板面積', required: true, unit: 'm²', minValue: 0, maxValue: 100000 }],
  ['PUT', '/api/admin/attrs/3/state', { state: 'retired' }],
  ['DELETE', '/api/admin/attrs/3'],
  ['GET', '/api/admin/attrs/3/missing?limit=20'],
  ['GET', '/api/admin/code-lists'],
  ['POST', '/api/admin/code-lists', { code: 'structure', name: '構造' }],
  ['PATCH', '/api/admin/code-lists/structure', { name: '建物構造', state: 'active' }],
  ['PUT', '/api/admin/code-lists/structure/items/RC', { name: '鋼筋混凝土', sortOrder: 10 }],
  ['DELETE', '/api/admin/code-lists/structure/items/RC'],
  ['DELETE', '/api/admin/code-lists/structure'],
]

describe('屬性 API 的權限', () => {
  it('查詢面板：沒登入 401、未改密碼 403；檢視者以上可讀，只讀地圖上看得到的（public）；看不到回 404', async () => {
    expect((await go('GET', '/api/features/5/attrs')).statusCode).toBe(401)
    expect((await go('GET', '/api/features/5/attrs', await cookieFor('freshviewer'))).statusCode).toBe(403)
    expect(attrs.calls).toEqual([])
    const v = await cookieFor('viewer1')
    const r = await go('GET', '/api/features/5/attrs', v)
    expect(r.statusCode).toBe(200)
    expect(r.json().classes).toEqual(CLASSES)
    expect(r.headers['cache-control']).toBe('no-store')
    expect(attrs.calls[0]).toEqual({ op: 'featureAttrs', actor: '', args: [5, 'public'] })
    expect((await go('GET', '/api/features/404/attrs', v)).statusCode).toBe(404)
    expect((await go('GET', '/api/features/abc/attrs', v)).statusCode).toBe(404)
  })

  it('編輯：沒登入 401、檢視者 403；編輯者可讀任何狀態的圖徵（edit）、改屬性，操作者是登入的帳號', async () => {
    const viewer = await cookieFor('viewer1')
    for (const [m, u, p] of EDITOR_ROUTES) {
      expect((await go(m, u, undefined, p)).statusCode, `${m} ${u} 沒登入`).toBe(401)
      expect((await go(m, u, viewer, p)).statusCode, `${m} ${u} 檢視者`).toBe(403)
    }
    expect(attrs.calls).toEqual([])
    const e = await cookieFor('editor1')
    for (const [m, u, p] of EDITOR_ROUTES) expect((await go(m, u, e, p)).statusCode, `${m} ${u}`).toBe(200)
    expect(attrs.calls.find((c) => c.op === 'featureAttrs')!.args).toEqual([5, 'edit'])
    expect(attrs.calls.find((c) => c.op === 'patch')).toEqual({ op: 'patch', actor: 'editor1', args: [5, 'LMK.LIFE.SHOP', PATCH.values, PATCH.expected] })
  })

  it('改屬性被審查流程擋下（EditError）：回原因，不是 500', async () => {
    attrs.fail = new EditError('這一批已經送審：要繼續改，先撤回送審', 409)
    const r = await go('PATCH', '/api/edit/features/5/attrs', await cookieFor('editor1'), PATCH)
    expect([r.statusCode, r.json().message]).toEqual([409, '這一批已經送審：要繼續改，先撤回送審'])
  })

  it('後台：沒登入 401、檢視者與編輯者 403，都沒碰到資料；管理者每一支都通，操作者是登入的帳號', async () => {
    const viewer = await cookieFor('viewer1')
    const editor = await cookieFor('editor1')
    for (const [m, u, p] of ADMIN_ROUTES) {
      expect((await go(m, u, undefined, p)).statusCode, `${m} ${u} 沒登入`).toBe(401)
      expect((await go(m, u, viewer, p)).statusCode, `${m} ${u} 檢視者`).toBe(403)
      expect((await go(m, u, editor, p)).statusCode, `${m} ${u} 編輯者`).toBe(403)
    }
    expect(attrs.calls).toEqual([])
    // 管理者：沒有給 admin repo 也能管屬性（屬性有自己的 repo）
    const a = await cookieFor('admin1')
    for (const [m, u, p] of ADMIN_ROUTES) expect((await go(m, u, a, p)).statusCode, `${m} ${u}`).toBeLessThan(300)
    expect(attrs.calls.map((c) => c.op)).toEqual([
      'addDef', 'setDefOrder', 'setDef', 'setDefState', 'deleteDef', 'addCodeList', 'setCodeList', 'setCodeItem', 'deleteCodeItem', 'deleteCodeList',
    ])
    expect(attrs.calls.every((c) => c.actor === 'admin1')).toBe(true)
  })
})

describe('資料庫的錯誤轉成狀態碼、原樣轉出訊息', () => {
  it('別人改過（P0001「已被其他人修改」）409；值不合規則 422；找不到 404', async () => {
    const e = await cookieFor('editor1')
    attrs.fail = toAttrError({ code: 'P0001', message: '「面積」已被其他人修改，請重新載入後再改' }, 422)
    let r = await go('PATCH', '/api/edit/features/5/attrs', e, PATCH)
    expect([r.statusCode, r.json().message]).toEqual([409, '「面積」已被其他人修改，請重新載入後再改'])
    attrs.fail = toAttrError({ code: '23514', message: '「面積」不能大於 1000（收到 1500）' }, 422)
    r = await go('PATCH', '/api/edit/features/5/attrs', e, PATCH)
    expect([r.statusCode, r.json().message]).toEqual([422, '「面積」不能大於 1000（收到 1500）'])
    attrs.fail = toAttrError({ code: 'P0002', message: '圖徵 5 沒有分類「LMK.LIFE.SHOP」' }, 422)
    expect((await go('PATCH', '/api/edit/features/5/attrs', e, PATCH)).statusCode).toBe(404)
  })

  it('後台：保護規則 400、代碼重複 409；不認得的錯誤不吞掉（500）', async () => {
    const a = await cookieFor('admin1')
    attrs.fail = toAttrError({ code: '23514', message: '欄位「面積」已有圖徵填了值，不能刪除；請改成停用（值會保留）' }, 400)
    let r = await go('DELETE', '/api/admin/attrs/3', a)
    expect([r.statusCode, r.json().message]).toEqual([400, '欄位「面積」已有圖徵填了值，不能刪除；請改成停用（值會保留）'])
    attrs.fail = toAttrError({ code: '23505', constraint: 'code_list_pkey', message: 'duplicate key' }, 400)
    expect((await go('POST', '/api/admin/code-lists', a, { code: 'structure', name: '構造' })).statusCode).toBe(409)
    attrs.fail = toAttrError({ code: '23505', constraint: 'code_list_item_name_uq', message: 'duplicate key' }, 400)
    r = await go('PUT', '/api/admin/code-lists/structure/items/RC', a, { name: '鋼筋混凝土' })
    expect([r.statusCode, r.json().message]).toEqual([409, '同一個代碼表已經有這個名稱的選項'])
    attrs.fail = new Error('connection lost')
    expect((await go('DELETE', '/api/admin/attrs/3', a)).statusCode).toBe(500)
  })

  it('後台的英文名稱（0109）：沒帶＝不動（停用、改排序不會清掉）、空白＝清掉、太長 400；欄位定義也一樣', async () => {
    const a = await cookieFor('admin1')
    const last = () => attrs.calls[attrs.calls.length - 1].args
    expect((await go('PUT', '/api/admin/code-lists/structure/items/RC', a, { name: '鋼筋混凝土', sortOrder: 5, state: 'retired' })).statusCode).toBe(204)
    expect(last().at(-1)).toBeUndefined()
    await go('PUT', '/api/admin/code-lists/structure/items/RC', a, { name: '鋼筋混凝土', nameEn: ' Reinforced concrete ' })
    expect(last().at(-1)).toBe('Reinforced concrete')
    await go('PUT', '/api/admin/code-lists/structure/items/RC', a, { name: '鋼筋混凝土', nameEn: '' })
    expect(last().at(-1)).toBeNull()
    expect((await go('PUT', '/api/admin/code-lists/structure/items/RC', a, { name: '鋼筋混凝土', nameEn: 'x'.repeat(101) })).statusCode).toBe(400)
    await go('PATCH', '/api/admin/code-lists/structure', a, { name: '建物構造', state: 'retired' })
    expect(last().at(-1)).toBeUndefined()
    await go('PATCH', '/api/admin/attrs/3', a, { dataType: 'integer', name: '地上樓層', nameEn: 'Floors above ground' })
    expect((last().at(-1) as { nameEn: unknown }).nameEn).toBe('Floors above ground')
    await go('PATCH', '/api/admin/attrs/3', a, { dataType: 'integer', name: '地上樓層' })
    expect((last().at(-1) as { nameEn: unknown }).nameEn).toBeUndefined()
  })

  it('toAttrError：已經是 AttrError 的照舊；死結與序列化衝突 409', () => {
    const x = new AttrError('x', 422)
    expect(toAttrError(x, 400)).toBe(x)
    expect((toAttrError({ code: '40P01' }, 422) as AttrError).status).toBe(409)
    expect((toAttrError({ code: '22P02', message: 'invalid input' }, 422) as AttrError).status).toBe(400)
  })
})

describe('輸入檢查', () => {
  it('改屬性：分類代碼、欄位編號、值的型別；至少一個要改的；編輯前的值只給要改的欄位', () => {
    expect(parseAttrPatch(PATCH)).toEqual({ typeCode: 'LMK.LIFE.SHOP', values: { '12': 3, '13': null }, expected: { '12': 2 } })
    expect(parseAttrPatch({ ...PATCH, expected: undefined })).toEqual({ typeCode: 'LMK.LIFE.SHOP', values: PATCH.values, expected: {} })
    expect(isProblem(parseAttrPatch({ ...PATCH, typeCode: 'lmk' }))).toBe(true)
    expect(isProblem(parseAttrPatch({ ...PATCH, values: {} }))).toBe(true)
    expect(isProblem(parseAttrPatch({ ...PATCH, values: { area: 3 } }))).toBe(true)
    expect(isProblem(parseAttrPatch({ ...PATCH, values: { '0': 3 } }))).toBe(true)
    expect(isProblem(parseAttrPatch({ ...PATCH, values: { '12': [1] } }))).toBe(true)
    expect(isProblem(parseAttrPatch({ ...PATCH, values: { '12': Number.NaN } }))).toBe(true)
    expect(isProblem(parseAttrPatch({ ...PATCH, values: { '12': 'x'.repeat(2001) } }))).toBe(true)
    expect(isProblem(parseAttrPatch({ ...PATCH, expected: { '99': 1 } }))).toBe(true)
    // false、0、空字串都是合法的值（不能用 truthy 判斷：0 層樓、否、清空）
    expect(parseAttrPatch({ typeCode: 'LMK', values: { '1': false, '2': 0, '3': '' } })).toMatchObject({ values: { '1': false, '2': 0, '3': '' } })
  })

  it('新欄位：代碼格式、型別、代碼型要選代碼表、單位與上下限只給數字、字數上限只給文字、下限不能大於上限', () => {
    expect(parseNewAttrDef({ code: 'floors', name: ' 地上樓層 ', dataType: 'integer', minValue: 0, maxValue: 200 })).toEqual({
      code: 'floors', name: '地上樓層', dataType: 'integer', codeList: null, required: false, unit: null, minValue: 0, maxValue: 200, maxLength: null, note: null,
    })
    expect(parseNewAttrDef({ code: 'structure', name: '構造', dataType: 'code', codeList: 'structure', required: true })).toMatchObject({ codeList: 'structure', required: true })
    const bad = [
      { code: 'Floors', name: 'x', dataType: 'integer' },
      { code: '1floors', name: 'x', dataType: 'integer' },
      { code: 'f', name: '', dataType: 'integer' },
      { code: 'f', name: 'x'.repeat(31), dataType: 'integer' },
      { code: 'f', name: 'x', dataType: 'float' },
      { code: 'f', name: 'x', dataType: 'code' },
      { code: 'f', name: 'x', dataType: 'text', codeList: 'structure' },
      { code: 'f', name: 'x', dataType: 'text', unit: 'm' },
      { code: 'f', name: 'x', dataType: 'date', minValue: 0 },
      { code: 'f', name: 'x', dataType: 'number', maxLength: 10 },
      { code: 'f', name: 'x', dataType: 'number', minValue: 5, maxValue: 1 },
      { code: 'f', name: 'x', dataType: 'text', maxLength: 0 },
      { code: 'f', name: 'x', dataType: 'bool', required: 'yes' },
    ]
    for (const b of bad) expect(isProblem(parseNewAttrDef(b)), JSON.stringify(b)).toBe(true)
    // 下限 0 不能被當成沒填（Number(null) 是 0 的反面：0 是有效值）
    expect(parseNewAttrDef({ code: 'f', name: 'x', dataType: 'number', minValue: 0, maxValue: 0 })).toMatchObject({ minValue: 0, maxValue: 0 })
  })

  it('改欄位、排序、代碼表與選項', () => {
    expect(parseAttrDefPatch({ name: '面積', unit: 'm²' }, 'number')).toMatchObject({ name: '面積', unit: 'm²' })
    expect(isProblem(parseAttrDefPatch({ name: '面積', unit: 'm²' }, 'text'))).toBe(true)
    expect(parseIdList([3, 1, 2])).toEqual([3, 1, 2])
    expect(isProblem(parseIdList([3, 3]))).toBe(true)
    expect(isProblem(parseIdList([]))).toBe(true)
    expect(parseCodeList({ code: 'structure', name: '構造' }, true)).toEqual({ code: 'structure', name: '構造', note: null, state: 'active' })
    expect(isProblem(parseCodeList({ code: 'S', name: '構造' }, true))).toBe(true)
    expect(isProblem(parseCodeList({ name: '構造', state: 'gone' }, false))).toBe(true)
    expect(parseCodeItem({ name: '鋼筋混凝土', sortOrder: 0 })).toEqual({ name: '鋼筋混凝土', sortOrder: 0, state: 'active' })
    expect(isProblem(parseCodeItem({ name: '' }))).toBe(true)
  })

  it('路由的參數：欄位編號、分類代碼、代碼表與選項代碼不對就 400，不碰資料', async () => {
    const a = await cookieFor('admin1')
    expect((await go('DELETE', '/api/admin/attrs/0', a)).statusCode).toBe(400)
    expect((await go('GET', '/api/admin/types/lmk/attrs', a)).statusCode).toBe(400)
    expect((await go('PUT', '/api/admin/code-lists/structure/items/R%20C', a, { name: 'x' })).statusCode).toBe(400)
    expect((await go('GET', '/api/admin/attrs/3/missing?limit=500', a)).statusCode).toBe(400)
    expect((await go('PATCH', '/api/admin/attrs/3', a, { name: '面積' })).statusCode).toBe(400)
    const e = await cookieFor('editor1')
    expect((await go('GET', '/api/edit/types/bad/attr-defs', e)).statusCode).toBe(400)
    expect((await go('PATCH', '/api/edit/features/5/attrs', e, { typeCode: 'LMK', values: {} })).statusCode).toBe(400)
    expect(attrs.calls).toEqual([])
  })
})
