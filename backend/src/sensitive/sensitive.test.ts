// 機敏設定的 API（0117；決策紀錄第 44 條 P2）：權限、輸入檢查、資料庫錯誤的對應。資料庫換成記憶體版，規則本身由冒煙測試第 302～305 項驗
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword } from '../auth/password.js'
import { EditError } from '../edit/edit.js'
import { parseOn, parseSensitiveTarget, SensitiveError, type SensitiveRepo } from './sensitive.js'

const ORIGIN = 'https://fgis.example.com'
const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => { pwHash = await hashPassword(PW) })

let repo: MemoryAuthRepo
let app: FastifyInstance
let calls: string[]
beforeEach(() => {
  repo = new MemoryAuthRepo()
  calls = []
  const auth = new AuthService(repo, { now: () => new Date('2099-01-01T00:00:00Z'), sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 900_000 })
  const sensitive: SensitiveRepo = {
    settings: async () => ({ types: [], layers: [], attrs: [], features: 0, fields: [] }),
    impact: async (k, c) => { calls.push(`impact ${k} ${c}`); return { features: 3, otherLayers: ['water_area'] } },
    set: async (a, k, c, on) => {
      calls.push(`set ${a} ${k} ${c} ${on}`)
      if (c === 'ZZZ') throw new SensitiveError('找不到分類「ZZZ」', 404)
    },
    feature: async (id) => (id === 404 ? null : { mark: false, effective: false, types: [], layers: [] }),
    setFeature: async (a, id, on) => { calls.push(`feature ${a} ${id} ${on}`); if (id === 409) throw new EditError('這一批已經送審：要繼續改，先撤回送審', 409); return on },
  }
  app = buildApp({ auth, search: { search: async () => [] }, sensitive, cookieSecure: true, allowedOrigins: [ORIGIN] })
  const add = (id: number, username: string, permissions: string[]) => repo.users.push({
    id, username, displayName: username, role: 'viewer', status: 'active', mustChangePassword: false,
    passwordHash: pwHash, failedCount: 0, lockedUntil: null, permissions,
  } as MemoryAuthRepo['users'][number])
  add(1, 'adminr', ['admin_r', 'admin', 'view_r', 'view'])
  add(2, 'plainadmin', ['admin', 'view'])
  add(3, 'editorr', ['edit_r', 'edit', 'view_r', 'view'])
  add(4, 'editor', ['edit', 'view'])
})
async function cookie(u: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: u, password: PW } })
  return `${SESSION_COOKIE}=${res.cookies.find((x) => x.name === SESSION_COOKIE)!.value}`
}
const put = async (u: string | null, url: string, payload: unknown) =>
  app.inject({ method: 'PUT', url, headers: { origin: ORIGIN, ...(u ? { cookie: await cookie(u) } : {}) }, payload: payload as object })

describe('輸入檢查', () => {
  it('種類與代碼', () => {
    expect(parseSensitiveTarget('type', 'LMK.LIFE')).toEqual({ kind: 'type', code: 'LMK.LIFE' })
    expect(parseSensitiveTarget('layer', 'water_line')).toEqual({ kind: 'layer', code: 'water_line' })
    expect(parseSensitiveTarget('attr', '12')).toEqual({ kind: 'attr', code: '12' })
    for (const [k, c] of [['type', 'lmk'], ['layer', 'Water'], ['attr', '0'], ['attr', '1.5'], ['feature', '1']]) {
      expect(parseSensitiveTarget(k, c)).toHaveProperty('error')
    }
  })
  it('on 要明確給布林值（沒帶不能當成關掉）', () => {
    expect(parseOn({ on: true })).toBe(true)
    expect(parseOn({ on: false })).toBe(false)
    for (const b of [{}, null, { on: 'false' }, { on: 0 }]) expect(parseOn(b)).toHaveProperty('error')
  })
})

describe('分類、圖層、受限欄位：只有進階管理者', () => {
  it('進階管理者可以設、看影響筆數；一般管理者、進階編輯者、未登入都不行', async () => {
    expect((await put('adminr', '/api/admin/sensitive/type/LMK.LIFE', { on: true })).statusCode).toBe(200)
    expect((await put('adminr', '/api/admin/sensitive/attr/7', { on: false })).statusCode).toBe(200)
    const imp = await app.inject({ method: 'GET', url: '/api/admin/sensitive/impact?kind=layer&code=water_line', headers: { cookie: await cookie('adminr') } })
    expect(imp.json()).toEqual({ features: 3, otherLayers: ['water_area'] })
    expect(calls).toEqual(['set adminr type LMK.LIFE true', 'set adminr attr 7 false', 'impact layer water_line'])
    calls = []
    expect((await put('plainadmin', '/api/admin/sensitive/type/LMK.LIFE', { on: true })).statusCode).toBe(403)
    expect((await put('editorr', '/api/admin/sensitive/layer/water_line', { on: true })).statusCode).toBe(403)
    expect((await put(null, '/api/admin/sensitive/type/LMK.LIFE', { on: true })).statusCode).toBe(401)
    expect((await app.inject({ method: 'GET', url: '/api/admin/sensitive', headers: { cookie: await cookie('plainadmin') } })).statusCode).toBe(403)
    expect(calls).toEqual([])
  })
  it('輸入不對 400、資料庫找不到 404', async () => {
    expect((await put('adminr', '/api/admin/sensitive/type/LMK.LIFE', {})).statusCode).toBe(400)
    expect((await put('adminr', '/api/admin/sensitive/route/x', { on: true })).statusCode).toBe(400)
    const r = await put('adminr', '/api/admin/sensitive/type/ZZZ', { on: true })
    expect(r.statusCode).toBe(404)
    expect(r.json().message).toContain('ZZZ')
    const imp = await app.inject({ method: 'GET', url: '/api/admin/sensitive/impact?kind=attr&code=7', headers: { cookie: await cookie('adminr') } })
    expect(imp.statusCode).toBe(400)
  })
})

describe('逐筆：編輯者看得到狀態，改要進階編輯者', () => {
  it('進階編輯者可以改；一般編輯者只能看', async () => {
    expect((await put('editorr', '/api/edit/features/5/sensitive', { on: true })).statusCode).toBe(200)
    expect(calls).toEqual(['feature editorr 5 true'])
    calls = []
    // 審查流程擋下的（EditError）：回原因，不是 500
    const sub = await put('editorr', '/api/edit/features/409/sensitive', { on: true })
    expect([sub.statusCode, sub.json().message]).toEqual([409, '這一批已經送審：要繼續改，先撤回送審'])
    calls.pop()
    expect((await put('editor', '/api/edit/features/5/sensitive', { on: true })).statusCode).toBe(403)
    expect((await put('adminr', '/api/edit/features/5/sensitive', { on: true })).statusCode).toBe(403)
    expect(calls).toEqual([])
    const g = await app.inject({ method: 'GET', url: '/api/edit/features/5/sensitive', headers: { cookie: await cookie('editor') } })
    expect(g.statusCode).toBe(200)
    expect((await app.inject({ method: 'GET', url: '/api/edit/features/404/sensitive', headers: { cookie: await cookie('editor') } })).statusCode).toBe(404)
  })
})
