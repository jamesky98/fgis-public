// 篩選工具（0091，決策紀錄第 37 條）：輸入格式、角色（訪客、檢視者、編輯者）、路由與權限。條件的組合與排序在資料庫（冒煙測試第 248 項）
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword } from '../auth/password.js'
import { FilterError, parseFilterInView, parseFilterQuery, type FilterInViewQuery, type FilterQuery, type FilterRepo, type FilterRole } from './filter.js'

const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

let calls: { fn: string; role: FilterRole; q?: FilterQuery | FilterInViewQuery }[]
let fail: unknown
let app: FastifyInstance

beforeEach(() => {
  calls = []
  fail = undefined
  const repo = new MemoryAuthRepo()
  const add = (id: number, username: string, role: 'viewer' | 'editor' | 'admin') =>
    repo.users.push({ id, username, displayName: username, role, status: 'active', mustChangePassword: false, passwordHash: pwHash, failedCount: 0, lockedUntil: null })
  add(1, 'viewer1', 'viewer')
  add(2, 'editor1', 'editor')
  const filter: FilterRepo = {
    options: async (role) => (calls.push({ fn: 'options', role }), { types: [], towns: [], statuses: role === 'editor' ? [] : null }),
    places: async () => (calls.push({ fn: 'places' }), { counties: { '66000': '臺中市' }, towns: { '66000010': '中區' }, villages: {} }),
    filter: async (q, role) => {
      calls.push({ fn: 'filter', role, q })
      if (fail) throw fail
      return { total: 0, page: q.page, perPage: 50, items: [] }
    },
    inView: async (q, role) => {
      calls.push({ fn: 'inView', role, q })
      if (fail) throw fail
      return { count: 1, truncated: false, ids: [7], points: [7, 120.685, 24.135], pointsTruncated: false }
    },
  }
  app = buildApp({
    auth: new AuthService(repo, { sessionTtlMs: 3600_000 }),
    search: { search: async () => [] },
    filter,
    attrs: { typeAttrDefs: async () => [] } as never,
    cookieSecure: false,
    allowedOrigins: ['http://fgis.example'],
  })
})

async function cookie(username: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } })
  const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
  return `${SESSION_COOKIE}=${c.value}`
}
const post = async (url: string, payload: Record<string, unknown>, who?: string) =>
  app.inject({ method: 'POST', url, payload, headers: who ? { cookie: await cookie(who) } : {} })

const VIEW = { bbox: [120.68, 24.13, 120.69, 24.14], center: [120.685, 24.135] }

describe('parseFilterQuery', () => {
  it('整理條件：去重、預設第 1 頁；格式不對的擋', () => {
    expect(parseFilterQuery({ types: ['LMK', 'LMK'], towns: ['66000010'], view: VIEW }, 'guest')).toEqual({
      types: ['LMK'], towns: ['66000010'], villages: [], statuses: [], levels: [], attrType: null, attrs: [], view: VIEW, page: 1,
    })
    const bad = [
      parseFilterQuery({ types: ['lmk'] }, 'guest'),
      parseFilterQuery({ towns: ['6600'] }, 'guest'),
      parseFilterQuery({ levels: ['sky'] }, 'viewer'),
      parseFilterQuery({ view: { bbox: [0, 0, 181, 1], center: [0, 0] } }, 'guest'),
      parseFilterQuery({ page: 0 }, 'guest'),
      parseFilterQuery({ attrType: 'STR.BLD', attrs: [{ id: 6, min: 'x' }] }, 'viewer'),
      parseFilterQuery({ attrType: 'STR.BLD', attrs: [{ id: 6, from: '2026/1/1' }] }, 'viewer'),
    ]
    expect(bad.map((x) => ('error' in x ? x.status : 'ok'))).toEqual([400, 400, 400, 400, 400, 400, 400])
  })

  it('角色：訪客不能用屬性與層級（401）、不是編輯者不能篩狀態、屬性要先選分類', () => {
    const attrs = { attrType: 'STR.BLD', attrs: [{ id: 6, values: ['4'] }] }
    expect(parseFilterQuery(attrs, 'guest')).toEqual({ error: '登入後才能用屬性條件', status: 401 })
    expect(parseFilterQuery({ levels: ['elevated'] }, 'guest')).toEqual({ error: '登入後才能用屬性條件', status: 401 })
    expect('error' in parseFilterQuery(attrs, 'viewer')).toBe(false)
    expect(parseFilterQuery({ statuses: ['inactive'] }, 'viewer')).toEqual({ error: '狀態只能在編輯頁篩選', status: 400 })
    expect('error' in parseFilterQuery({ statuses: ['inactive'] }, 'editor')).toBe(false)
    expect(parseFilterQuery({ attrs: [{ id: 6, values: ['4'] }] }, 'viewer')).toEqual({ error: '屬性條件要先選一個分類', status: 400 })
  })
})

describe('parseFilterInView（第二期）', () => {
  const BB = [120.68, 24.13, 120.69, 24.14]
  it('條件照清單整理、不帶 view 與 page；要有畫面範圍', () => {
    expect(parseFilterInView({ types: ['LMK', 'LMK'], bbox: BB, view: VIEW, page: 3 }, 'guest')).toEqual({
      types: ['LMK'], towns: [], villages: [], statuses: [], levels: [], attrType: null, attrs: [], bbox: BB,
    })
    expect(parseFilterInView({ bbox: [-0.2, 51.4, 0.1, 51.6] }, 'guest')).toMatchObject({ bbox: [-0.2, 51.4, 0.1, 51.6] })   // 國外也可以
    const bad = [
      parseFilterInView({ types: ['LMK'] }, 'guest'),
      parseFilterInView({ bbox: [120.69, 24.13, 120.68, 24.14] }, 'guest'),
      parseFilterInView({ bbox: [0, 0, 1, 91] }, 'guest'),
      parseFilterInView({ bbox: [120.68, 24.13, 120.69] }, 'guest'),
      parseFilterInView({ towns: ['6600'], bbox: BB }, 'guest'),
    ]
    expect(bad.map((x) => ('error' in x ? x.status : 'ok'))).toEqual([400, 400, 400, 400, 400])
  })
  it('角色的限制和清單一樣：訪客不能用屬性（401）、不是編輯者不能篩狀態', () => {
    expect(parseFilterInView({ attrType: 'STR.BLD', attrs: [{ id: 6, values: ['4'] }], bbox: BB }, 'guest'))
      .toEqual({ error: '登入後才能用屬性條件', status: 401 })
    expect(parseFilterInView({ statuses: ['inactive'], bbox: BB }, 'viewer')).toEqual({ error: '狀態只能在編輯頁篩選', status: 400 })
    expect('error' in parseFilterInView({ statuses: ['inactive'], bbox: BB }, 'editor')).toBe(false)
  })
})

describe('路由', () => {
  it('畫面內符合的：瀏覽頁依登入決定角色、編輯頁要編輯者；不快取；訪客送屬性不碰資料庫', async () => {
    const BB = [120.68, 24.13, 120.69, 24.14]
    const g = await post('/api/filter/in-view', { types: ['LMK'], bbox: BB })
    expect([g.statusCode, g.headers['cache-control'], g.json().ids]).toEqual([200, 'no-store', [7]])
    expect((await post('/api/filter/in-view', { types: ['LMK'], bbox: BB }, 'viewer1')).statusCode).toBe(200)
    expect((await post('/api/filter/in-view', { attrType: 'STR.BLD', attrs: [{ id: 6, values: ['4'] }], bbox: BB })).statusCode).toBe(401)
    expect((await post('/api/edit/filter/in-view', { statuses: ['inactive'], bbox: BB })).statusCode).toBe(401)
    expect((await post('/api/edit/filter/in-view', { statuses: ['inactive'], bbox: BB }, 'viewer1')).statusCode).toBe(403)
    expect((await post('/api/edit/filter/in-view', { statuses: ['inactive'], bbox: BB }, 'editor1')).statusCode).toBe(200)
    expect(calls.map((c) => [c.fn, c.role])).toEqual([['inView', 'guest'], ['inView', 'viewer'], ['inView', 'editor']])
    fail = new FilterError('篩選太久沒有結果（超過 3 秒）：請多加條件縮小範圍', 422)
    expect((await post('/api/filter/in-view', { types: ['LMK'], bbox: BB })).statusCode).toBe(422)
  })

  it('瀏覽頁：沒登入是訪客、登入是檢視者；選項也依角色', async () => {
    expect((await post('/api/filter', { types: ['LMK'] })).statusCode).toBe(200)
    expect((await post('/api/filter', { types: ['LMK'] }, 'viewer1')).statusCode).toBe(200)
    await app.inject({ method: 'GET', url: '/api/filter/options' })
    expect(calls.map((c) => [c.fn, c.role])).toEqual([['filter', 'guest'], ['filter', 'viewer'], ['options', 'guest']])
  })

  it('訪客送屬性條件 401、不碰資料庫；檢視者送狀態 400', async () => {
    const r = await post('/api/filter', { attrType: 'STR.BLD', attrs: [{ id: 6, values: ['4'] }] })
    expect([r.statusCode, r.json().message]).toEqual([401, '登入後才能用屬性條件'])
    expect((await post('/api/filter', { statuses: ['inactive'] }, 'viewer1')).statusCode).toBe(400)
    expect(calls).toEqual([])
  })

  it('編輯頁：要編輯者；角色是 editor、可以篩狀態', async () => {
    expect((await post('/api/edit/filter', { statuses: ['inactive'] })).statusCode).toBe(401)
    expect((await post('/api/edit/filter', { statuses: ['inactive'] }, 'viewer1')).statusCode).toBe(403)
    const ok = await post('/api/edit/filter', { statuses: ['inactive'], page: 2 }, 'editor1')
    expect([ok.statusCode, ok.headers['cache-control'], ok.json().page]).toEqual([200, 'no-store', 2])
    expect(calls.map((c) => [c.fn, c.role, c.q?.statuses])).toEqual([['filter', 'editor', ['inactive']]])
  })

  it('資料庫擋下（欄位不在分類路徑上、太久）回 422 與訊息', async () => {
    fail = new FilterError('屬性欄位 99 不在分類 STR.BLD 的路徑上', 422)
    const r = await post('/api/filter', { attrType: 'STR.BLD', attrs: [{ id: 99, min: 1 }] }, 'viewer1')
    expect([r.statusCode, r.json().message]).toEqual([422, '屬性欄位 99 不在分類 STR.BLD 的路徑上'])
  })

  it('屬性欄位定義：檢視者以上', async () => {
    expect((await app.inject({ method: 'GET', url: '/api/types/STR.BLD/attr-defs' })).statusCode).toBe(401)
    const ok = await app.inject({ method: 'GET', url: '/api/types/STR.BLD/attr-defs', headers: { cookie: await cookie('viewer1') } })
    expect([ok.statusCode, ok.json()]).toEqual([200, { defs: [] }])
  })
})

describe('行政區名稱（0114）', () => {
  it('訪客也可以讀，回代碼對名稱', async () => {
    const r = await app.inject({ method: 'GET', url: '/api/places' })
    expect(r.statusCode).toBe(200)
    expect(r.json()).toEqual({ counties: { '66000': '臺中市' }, towns: { '66000010': '中區' }, villages: {} })
    expect(calls).toEqual([{ fn: 'places' }])
  })
})
