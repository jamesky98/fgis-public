// 後台 API（決策紀錄第 19 條）：權限、輸入檢查、錯誤轉換、臨時密碼只出現一次。
// 資料庫換成假的 AdminRepo；保護規則（不能停用自己、至少留一個管理者）、參數範圍、精選對象在資料庫，由冒煙測試第 128～131 項驗
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword, verifyPassword } from '../auth/password.js'
import type { LegacyRole as Role } from '../auth/roles.js'
import {
  AdminError, parseDisplay, parseFeatured, parseFeaturedQuery, parseGroup, parseIds, parseNewType, parseNewUser, parseTypeInfo, parseUserPatch, parseViewBox,
  parseDensityBody, parseDensityRange,
  parseLayerOrder, parseMainLayer, parseMapLayer,
  PgAdminRepo,
  type AdminRepo, type AdminUser, type FeaturedQuery, type GroupInput,
} from './admin.js'

const ORIGIN = 'https://fgis.example.com'
const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

type Call = { op: string; actor: string; args: unknown[] }
class FakeAdminRepo implements AdminRepo {
  calls: Call[] = []
  fail: AdminError | null = null
  private rec(op: string, actor: string, ...args: unknown[]) {
    this.calls.push({ op, actor, args })
    if (this.fail) throw this.fail
  }
  private user(id: number, username = 'u'): AdminUser {
    return {
      id, username, displayName: username, groups: [1], permissions: ['view'], status: 'active', mustChangePassword: true, failedCount: 0,
      lockedUntil: null, lastLoginAt: null, createdAt: '2026-10-13T00:00:00Z', updatedAt: '2026-10-13T00:00:00Z', updatedBy: null,
    }
  }
  async listUsers() { return [this.user(1, 'a')] }
  async createUser(actor: string, u: { username: string }, hash: string) { this.rec('createUser', actor, u, hash); return this.user(9, u.username) }
  async updateUser(actor: string, id: number, p: unknown) { this.rec('updateUser', actor, id, p); return this.user(id) }
  async resetPassword(actor: string, id: number, hash: string) { this.rec('resetPassword', actor, id, hash) }
  async unlock(actor: string, id: number) { this.rec('unlock', actor, id) }
  async listGroups() { return [] }
  async saveGroup(actor: string, id: number | null, g: GroupInput) {
    this.rec('saveGroup', actor, id, g)
    return { id: id ?? 9, ...g, builtin: false, members: 0, updatedAt: '2026-11-25T00:00:00Z', updatedBy: actor }
  }
  async deleteGroup(actor: string, id: number) { this.rec('deleteGroup', actor, id) }
  async settings() { return [] }
  async setSetting(actor: string, key: string, value: number) { this.rec('setSetting', actor, key, value) }
  async featuredPage(q: FeaturedQuery) { this.calls.push({ op: 'featuredPage', actor: '', args: [q] }); return { items: [], total: 0 } }
  async featuredAreas() { return [] }
  async types() { return [] }
  async setTypeInfo(actor: string, code: string, i: unknown) { this.rec('setTypeInfo', actor, code, i) }
  async addType(actor: string, parent: string, segment: string) { this.rec('addType', actor, parent, segment); return `${parent}.${segment}` }
  async setTypeDisplay(actor: string, code: string, role: string, d: unknown) { this.rec('setTypeDisplay', actor, code, role, d) }
  async resetTypeDisplay(actor: string, code: string, role: string) { this.rec('resetTypeDisplay', actor, code, role) }
  async displayImpact() { return 3 }
  async setTypeHidden(actor: string, code: string, hidden: boolean) { this.rec('setTypeHidden', actor, code, hidden) }
  async mergePreview(from: string, to: string) { return { from, to, primary: 1, secondary: 0, both: 0, mappings: 0, geomConflicts: 0, problems: [] } }
  async mergeType(actor: string, from: string, to: string) { this.rec('mergeType', actor, from, to); return 1 }
  async startSplit(actor: string, code: string) { this.rec('startSplit', actor, code) }
  async cancelSplit(actor: string, code: string) { this.rec('cancelSplit', actor, code) }
  async typeFeatures() { return { items: [], total: 0 } }
  async moveFeatures(actor: string, from: string, to: string, ids: number[]) { this.rec('moveFeatures', actor, from, to, ids); return { moved: ids.length, remaining: 0, retired: true } }
  async deleteType(actor: string, code: string) { this.rec('deleteType', actor, code) }
  async styles() { return [] }
  async setStyle(actor: string, key: string, st: unknown) { this.rec('setStyle', actor, key, st) }
  async addStyle(actor: string, key: string, kind: string, st: unknown) { this.rec('addStyle', actor, key, kind, st) }
  async deleteStyle(actor: string, key: string) { this.rec('deleteStyle', actor, key) }
  async setTypeStyle(actor: string, code: string, role: string, key: string) { this.rec('setTypeStyle', actor, code, role, key) }
  async icons() { return [] }
  async saveIcon(actor: string, key: string, name: string, svg: string) { this.rec('saveIcon', actor, key, name, svg) }
  async deleteIcon(actor: string, key: string) { this.rec('deleteIcon', actor, key) }
  async featuredInView(bbox: [number, number, number, number], limit: number) { this.calls.push({ op: 'featuredInView', actor: '', args: [bbox, limit] }); return { items: [], total: 0 } }
  async landmarkBrief(id: number) { return id === 7 ? { featureId: 7, name: '臺中車站', typeName: '火車站', minZoom: 14, labelMinZoom: 15, featured: false } : null }
  async featuredIssues() { return [] }
  async setFeatured(actor: string, id: number, f: unknown) { this.rec('setFeatured', actor, id, f) }
  async removeFeatured(actor: string, id: number) { this.rec('removeFeatured', actor, id) }
  async mapLayers() { return { layers: [], mains: [] } }
  async saveMapLayer(actor: string, code: string, name: string, defaultOn: boolean) { this.rec('saveMapLayer', actor, code, name, defaultOn) }
  async setMapLayerOrder(actor: string, codes: string[]) { this.rec('setMapLayerOrder', actor, codes) }
  async setMainLayer(actor: string, main: string, layer: string | null) { this.rec('setMainLayer', actor, main, layer) }
  async setMapLayerActive(actor: string, code: string, active: boolean) { this.rec('setMapLayerActive', actor, code, active) }
  async layerLinks() { return { layers: [], links: [] } }
  async setLayerLink(actor: string, a: string, b: string, on: boolean) { this.rec('setLayerLink', actor, a, b, on) }
  async featuredCrowded() { return [] }
  async densityStatus() {
    return { algo: 1, params: { grid_px: 256 }, settings: [], needsRecompute: false, reasons: [], lastFull: null, results: 0, zoom: [] }
  }
  previews: unknown[][] = []
  async densityPreview(algo: number, params: unknown) {
    this.previews.push([algo, params])
    if (this.fail) throw this.fail
    return { algo, params: {}, items: 0, computed: 0, changed: 0, earlier: 0, later: 0, labelEarlier: 0, labelLater: 0, seconds: 0, zoom: [], changes: [] }
  }
  async densityApply(actor: string, algo: number, params: unknown) { this.rec('densityApply', actor, algo, params); return { run: 9, algo } }
  async densityRuns() { return [] }
  async setTypeDensity(actor: string, code: string, role: string, r: unknown) { this.rec('setTypeDensity', actor, code, role, r) }
}

let repo: MemoryAuthRepo
let admin: FakeAdminRepo
let app: FastifyInstance
let lines: string[]

function addUser(id: number, username: string, role: Role, extra: Partial<MemoryAuthRepo['users'][number]> = {}) {
  repo.users.push({
    id, username, displayName: username, role, status: 'active', mustChangePassword: false,
    passwordHash: pwHash, failedCount: 0, lockedUntil: null, ...extra,
  })
}

beforeEach(() => {
  repo = new MemoryAuthRepo()
  admin = new FakeAdminRepo()
  lines = []
  const auth = new AuthService(repo, { now: () => new Date('2099-01-01T00:00:00Z'), sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 60_000 })
  const logger = { level: 'info', stream: { write: (s: string) => lines.push(s) } }
  app = buildApp({ auth, search: { search: async () => [] }, admin, cookieSecure: true, allowedOrigins: [ORIGIN], logger })
  addUser(1, 'viewer1', 'viewer')
  addUser(2, 'editor1', 'editor')
  addUser(3, 'admin1', 'admin')
  addUser(4, 'newadmin', 'admin', { mustChangePassword: true })
  // 一般管理者（0115 的內建群組「管理者」：edit、admin，展開後含 view）：沒有 admin_r，不能管帳號與群組
  addUser(5, 'plainadmin', 'viewer', { permissions: ['admin', 'edit', 'view'] })
})

async function cookieFor(username: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } })
  const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
  return `${SESSION_COOKIE}=${c.value}`
}

const ROUTES: [string, string, unknown?][] = [
  ['GET', '/api/admin/users'],
  ['POST', '/api/admin/users', { username: 'someone', displayName: '某人', groups: [1] }],
  ['PATCH', '/api/admin/users/2', { groups: [3, 3] }],
  ['POST', '/api/admin/users/2/reset-password'],
  ['POST', '/api/admin/users/2/unlock'],
  ['GET', '/api/admin/groups'],
  ['POST', '/api/admin/groups', { code: 'field', name: '外業', permissions: ['view', 'feat_edit'] }],
  ['PUT', '/api/admin/groups/5', { code: 'field', name: '外業', nameEn: 'Field', permissions: ['view_r'] }],
  ['DELETE', '/api/admin/groups/5'],
  ['GET', '/api/admin/settings'],
  ['PUT', '/api/admin/settings/edit.snap_px', { value: 12 }],
  ['GET', '/api/admin/featured'],
  ['GET', '/api/admin/featured/areas'],
  ['GET', '/api/admin/featured/issues'],
  ['GET', '/api/admin/featured/crowded'],
  ['GET', '/api/admin/density'],
  ['GET', '/api/admin/density/runs'],
  ['POST', '/api/admin/density/preview', { algo: 1, params: { grid_icons: 8 } }],
  ['POST', '/api/admin/density/apply', { algo: 1, params: {} }],
  ['PUT', '/api/admin/types/LMK.LIFE.CONV/display/anchor/density', { autoMinZoom: 13, autoMaxZoom: 16, autoLabelMaxZoom: 17 }],
  ['GET', '/api/admin/featured/in-view?bbox=120.6,24.1,120.7,24.2'],
  ['GET', '/api/admin/landmarks/7/brief'],
  ['GET', '/api/admin/types'],
  ['POST', '/api/admin/types', { parent: 'LMK.LIFE', segment: 'NEW', nameZh: '新類' }],
  ['PATCH', '/api/admin/types/LMK.LIFE.CONV', { nameZh: '便利商店' }],
  ['PUT', '/api/admin/types/LMK.LIFE.CONV/display/anchor', { minZoom: 15, maxZoom: 24, labelMinZoom: 16, sortKey: 100 }],
  ['DELETE', '/api/admin/types/LMK.LIFE.CONV/display/anchor'],
  ['GET', '/api/admin/types/LMK.LIFE.CONV/display/anchor/impact'],
  ['PUT', '/api/admin/types/LMK.LIFE.CONV/hidden', { hidden: true }],
  ['GET', '/api/admin/types/LMK.LIFE.A/merge-preview?to=LMK.LIFE.B'],
  ['POST', '/api/admin/types/LMK.LIFE.A/merge', { to: 'LMK.LIFE.B' }],
  ['POST', '/api/admin/types/LMK.LIFE.A/split'],
  ['DELETE', '/api/admin/types/LMK.LIFE.A/split'],
  ['GET', '/api/admin/types/LMK.LIFE.A/features?town=66000010'],
  ['POST', '/api/admin/types/LMK.LIFE.A/move', { to: 'LMK.LIFE.B', ids: [1, 2, 2] }],
  ['DELETE', '/api/admin/types/LMK.LIFE.TYPO'],
  ['GET', '/api/admin/styles'],
  ['POST', '/api/admin/styles', { key: 'lmk.point.school', kind: 'symbol', style: { icon: 'dot', color: '#112233' } }],
  ['PUT', '/api/admin/styles/lmk.point.default', { style: { icon: 'dot', color: '#112233' } }],
  ['DELETE', '/api/admin/styles/lmk.point.school'],
  ['PUT', '/api/admin/types/LMK.LIFE.CONV/display/anchor/style', { styleKey: 'lmk.point.major' }],
  ['GET', '/api/admin/icons'],
  ['PUT', '/api/admin/icons/gas_station', { name: '加油站', svg: '<svg viewBox="0 0 24 24"><script>x</script><path d="M1 1h2" fill="#f00"/></svg>' }],
  ['DELETE', '/api/admin/icons/gas_station'],
  ['PUT', '/api/admin/featured/5', { minZoom: 11, reason: '測試' }],
  ['DELETE', '/api/admin/featured/5'],
  ['GET', '/api/admin/map-layers'],
  ['PUT', '/api/admin/map-layers/boundary', { name: '界線', defaultOn: true }],
  ['PUT', '/api/admin/map-layers/order', { codes: ['water_area', 'boundary', 'landmark_point'] }],
  ['PUT', '/api/admin/mains/BND/layer', { layer: 'boundary' }],
  ['PUT', '/api/admin/mains/BND/layer', { layer: null }],
  ['PUT', '/api/admin/map-layers/boundary/active', { active: false }],
  ['GET', '/api/admin/layer-links'],
  ['PUT', '/api/admin/layer-links', { a: 'water', b: 'building', on: false }],
]

describe('後台 API 的權限（四層把關：登入、功能權限）', () => {
  it('沒登入 401；檢視者、編輯者 403；管理者還沒改密碼 403（請先變更密碼）；都沒有碰到資料', async () => {
    const viewer = await cookieFor('viewer1')
    const editor = await cookieFor('editor1')
    const fresh = await cookieFor('newadmin')
    for (const [method, url, payload] of ROUTES) {
      const go = (cookie?: string) => app.inject({ method: method as 'GET', url, payload: payload as object, headers: cookie ? { cookie } : {} })
      expect((await go()).statusCode, `${method} ${url} 沒登入`).toBe(401)
      expect((await go(viewer)).statusCode, `${method} ${url} 檢視者`).toBe(403)
      expect((await go(editor)).statusCode, `${method} ${url} 編輯者`).toBe(403)
      const r = await go(fresh)
      expect(r.statusCode, `${method} ${url} 未改密碼的管理者`).toBe(403)
      expect(r.json().message).toBe('請先變更密碼')
    }
    expect(admin.calls).toEqual([])
  })

  it('一般管理者（沒有進階管理 admin_r）：帳號與群組的 API 403，其他後台功能照常', async () => {
    const c = await cookieFor('plainadmin')
    const account = (url: string) => url.startsWith('/api/admin/users') || url.startsWith('/api/admin/groups')
    expect(ROUTES.filter(([, url]) => account(url))).toHaveLength(9)
    for (const [method, url, payload] of ROUTES) {
      const r = await app.inject({ method: method as 'GET', url, payload: payload as object, headers: { cookie: c } })
      if (account(url)) {
        expect(r.statusCode, `${method} ${url}`).toBe(403)
        expect(r.json().message).toBe('帳號與群組只有進階管理者能管理')
      } else {
        expect(r.statusCode, `${method} ${url}`).toBeLessThan(300)
      }
    }
    expect(admin.calls.filter((x) => ['createUser', 'updateUser', 'resetPassword', 'unlock', 'saveGroup', 'deleteGroup'].includes(x.op))).toEqual([])
  })

  it('管理者：每一支都通，操作者記成登入的帳號；回應不讓瀏覽器留存', async () => {
    const c = await cookieFor('admin1')
    for (const [method, url, payload] of ROUTES) {
      const r = await app.inject({ method: method as 'GET', url, payload: payload as object, headers: { cookie: c } })
      expect(r.statusCode, `${method} ${url}`).toBeLessThan(300)
      if (method === 'GET' || url.endsWith('/users') || url.endsWith('reset-password')) expect(r.headers['cache-control']).toBe('no-store')
    }
    const writes = admin.calls.filter((x) => x.op !== 'featuredPage' && x.op !== 'featuredInView')
    expect(writes.map((x) => x.actor).every((a) => a === 'admin1')).toBe(true)
    // 群組（0115）：重複的群組編號只送一次；新增的 id 是 null（不是 0）
    expect(writes.find((x) => x.op === 'updateUser')!.args).toEqual([2, { groups: [3] }])
    expect(writes.filter((x) => x.op === 'saveGroup').map((x) => x.args)).toEqual([
      [null, { code: 'field', name: '外業', nameEn: null, note: null, permissions: ['view', 'feat_edit'] }],
      [5, { code: 'field', name: '外業', nameEn: 'Field', note: null, permissions: ['view_r'] }],
    ])
    expect(writes.map((x) => x.op)).toEqual([
      'createUser', 'updateUser', 'resetPassword', 'unlock', 'saveGroup', 'saveGroup', 'deleteGroup', 'setSetting', 'densityApply', 'setTypeDensity',
      'addType', 'setTypeInfo', 'setTypeDisplay', 'resetTypeDisplay', 'setTypeHidden', 'mergeType', 'startSplit', 'cancelSplit',
      'moveFeatures', 'deleteType', 'addStyle', 'setStyle', 'deleteStyle', 'setTypeStyle', 'saveIcon', 'deleteIcon', 'setFeatured', 'removeFeatured',
      'saveMapLayer', 'setMapLayerOrder', 'setMainLayer', 'setMainLayer', 'setMapLayerActive', 'setLayerLink',
    ])
    // 圖層（0072）：「order」走排序那一支，不是代碼叫 order 的圖層；取消指定送 null（不是空字串）
    expect(writes.filter((x) => x.op.includes('Layer')).map((x) => x.args)).toEqual([
      ['boundary', '界線', true], [['water_area', 'boundary', 'landmark_point']], ['BND', 'boundary'], ['BND', null], ['boundary', false],
      ['water', 'building', false],   // 圖層連動（0079）：順序照送來的，資料庫排
    ])
    // 存進資料庫的是清理過的 SVG（script 拿掉、顏色改 currentColor），不是原文
    expect(writes.find((x) => x.op === 'saveIcon')!.args).toEqual(['gas_station', '加油站',
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M1 1h2" fill="currentColor"/></svg>'])
    // 重複的圖徵編號只送一次
    expect(writes.find((x) => x.op === 'moveFeatures')!.args[2]).toEqual([1, 2])
  })
})

describe('臨時密碼', () => {
  it('新增帳號：回應帶一次臨時密碼，存的是它的雜湊；記錄裡沒有臨時密碼', async () => {
    const c = await cookieFor('admin1')
    lines = []
    const r = await app.inject({ method: 'POST', url: '/api/admin/users', headers: { cookie: c }, payload: { username: ' New.User ', displayName: ' 新人 ', groups: [2] } })
    expect(r.statusCode).toBe(201)
    const { tempPassword } = r.json() as { tempPassword: string }
    expect(tempPassword).toMatch(/^[A-Za-z0-9_-]{16}$/)
    const call = admin.calls[0]
    expect(call.args[0]).toEqual({ username: 'new.user', displayName: '新人', groups: [2] })
    expect(call.args[1]).not.toBe(tempPassword)
    expect(await verifyPassword(call.args[1] as string, tempPassword)).toBe(true)
    expect(lines.join('\n')).not.toContain(tempPassword)
  })

  it('重設密碼：每次產生不同的臨時密碼', async () => {
    const c = await cookieFor('admin1')
    const a = (await app.inject({ method: 'POST', url: '/api/admin/users/2/reset-password', headers: { cookie: c } })).json().tempPassword
    const b = (await app.inject({ method: 'POST', url: '/api/admin/users/2/reset-password', headers: { cookie: c } })).json().tempPassword
    expect(a).not.toBe(b)
  })
})

describe('管理者重設密碼（0141）', () => {
  it('同一個交易裡解除綁定的外部帳號，帶操作者（誰能清由資料庫擋，冒煙測試第 367 項）', async () => {
    const calls: [string, unknown[] | undefined][] = []
    const client = { query: async (sql: string, args?: unknown[]) => (calls.push([sql, args]), { rows: [], rowCount: 1 }), release: () => {} }
    await new PgAdminRepo({ connect: async () => client } as never).resetPassword('boss', 7, 'hash')
    const at = (s: string) => calls.findIndex(([q]) => q.includes(s))
    expect(calls[at('admin.identity_clear')]?.[1]).toEqual(['boss', 7])
    expect(at('BEGIN')).toBeLessThan(at('admin.identity_clear'))
    expect(at('admin.identity_clear')).toBeLessThan(at('COMMIT'))
  })
})

describe('資料庫擋下的錯誤原樣轉給使用者', () => {
  it('保護規則（400）、找不到（404）、帳號重複（409）', async () => {
    const c = await cookieFor('admin1')
    for (const [err, code] of [[new AdminError('不能停用或降級自己的帳號', 400), 400], [new AdminError('找不到這個帳號', 404), 404], [new AdminError('這個帳號已經有人用了', 409), 409]] as const) {
      admin.fail = err
      const r = await app.inject({ method: 'PATCH', url: '/api/admin/users/3', headers: { cookie: c }, payload: { status: 'disabled' } })
      expect(r.statusCode).toBe(code)
      expect(r.json().message).toBe(err.message)
    }
  })

  it('不是 AdminError 的例外不吞掉（500）', async () => {
    const c = await cookieFor('admin1')
    admin.fail = new Error('資料庫斷線') as AdminError
    const r = await app.inject({ method: 'POST', url: '/api/admin/users/2/unlock', headers: { cookie: c } })
    expect(r.statusCode).toBe(500)
  })
})

describe('輸入檢查', () => {
  it('依密度（0095）：算法 0～2、參數只收認得的鍵與數字；分類範圍三個都填 11～17 或三個都空白', async () => {
    expect(parseDensityBody({ algo: 1 })).toEqual({ algo: 1, params: {} })
    expect(parseDensityBody({ algo: 0, params: { grid_icons: 8, dist_px: 40 } })).toEqual({ algo: 0, params: { grid_icons: 8, dist_px: 40 } })
    for (const bad of [{}, { algo: 3 }, { algo: '1' }, { algo: 1, params: [] }, { algo: 1, params: { grid: 8 } }, { algo: 1, params: { grid_icons: '8' } },
                       { algo: 1, params: { grid_icons: Number.NaN } }]) {
      expect(parseDensityBody(bad as Record<string, unknown>), JSON.stringify(bad)).toHaveProperty('error')
    }
    expect(parseDensityRange({ autoMinZoom: 13, autoMaxZoom: 16, autoLabelMaxZoom: 17 })).toEqual({ autoMinZoom: 13, autoMaxZoom: 16, autoLabelMaxZoom: 17 })
    expect(parseDensityRange({ autoMinZoom: null, autoMaxZoom: null, autoLabelMaxZoom: null })).toEqual({ autoMinZoom: null, autoMaxZoom: null, autoLabelMaxZoom: null })
    for (const bad of [{}, { autoMinZoom: 13, autoMaxZoom: null, autoLabelMaxZoom: 17 }, { autoMinZoom: 10, autoMaxZoom: 16, autoLabelMaxZoom: 17 },
                       { autoMinZoom: 13, autoMaxZoom: 18, autoLabelMaxZoom: 17 }, { autoMinZoom: 13.5, autoMaxZoom: 16, autoLabelMaxZoom: 17 }]) {
      expect(parseDensityRange(bad as Record<string, unknown>), JSON.stringify(bad)).toHaveProperty('error')
    }
    // 預覽要選算法（關閉不能預覽）；參數原樣交給資料庫（上下限在那裡檢查）
    const c = await cookieFor('admin1')
    const r0 = await app.inject({ method: 'POST', url: '/api/admin/density/preview', headers: { cookie: c }, payload: { algo: 0 } })
    expect(r0.statusCode).toBe(400)
    const r1 = await app.inject({ method: 'POST', url: '/api/admin/density/preview', headers: { cookie: c }, payload: { algo: 2, params: { dist_px: 40 } } })
    expect(r1.statusCode).toBe(200)
    expect(admin.previews).toEqual([[2, { dist_px: 40 }]])
    expect(admin.calls).toEqual([])
  })
  it('新增帳號：帳號格式、顯示名稱、群組', () => {
    expect(parseNewUser({ username: 'ab', displayName: 'x', groups: [1] })).toHaveProperty('error')
    expect(parseNewUser({ username: '-abc', displayName: 'x', groups: [1] })).toHaveProperty('error')
    expect(parseNewUser({ username: 'abc', displayName: '  ', groups: [1] })).toHaveProperty('error')
    for (const groups of [undefined, 'admin', [0], [1.5], ['1'], [-2]]) {
      expect(parseNewUser({ username: 'abc', displayName: 'x', groups }), JSON.stringify(groups)).toHaveProperty('error')
    }
    // 舊的 role 不再接受（沒帶群組就報錯，不會默默建一個沒有權限的帳號）
    expect(parseNewUser({ username: 'abc', displayName: 'x', role: 'admin' })).toHaveProperty('error')
    expect(parseNewUser({ username: 'ABC', displayName: 'x', groups: [4, 1, 4] })).toEqual({ username: 'abc', displayName: 'x', groups: [4, 1] })
    // 空陣列＝沒有群組（只能看訪客看得到的）；是明確的選擇，不是「全部」
    expect(parseNewUser({ username: 'abc', displayName: 'x', groups: [] })).toEqual({ username: 'abc', displayName: 'x', groups: [] })
  })
  it('群組：代碼格式、名稱、權限只收可以授權的', () => {
    const ok = { code: 'field_a', name: ' 外業 ', permissions: ['view', 'feat_edit', 'feat_edit'] }
    expect(parseGroup(ok)).toEqual({ code: 'field_a', name: '外業', nameEn: null, note: null, permissions: ['view', 'feat_edit'] })
    expect(parseGroup({ ...ok, nameEn: ' Field ', note: '說明' })).toEqual({ code: 'field_a', name: '外業', nameEn: 'Field', note: '說明', permissions: ['view', 'feat_edit'] })
    // 0122 一般編輯拆成四種；edit 是算出來的（能進編輯頁），不能授權
    expect(parseGroup({ ...ok, permissions: ['temp_edit', 'temp_export', 'feat_edit', 'feat_export'] })).toMatchObject({ permissions: ['temp_edit', 'temp_export', 'feat_edit', 'feat_export'] })
    expect(parseGroup({ ...ok, permissions: ['edit'] })).toHaveProperty('error')
    expect(parseGroup({ ...ok, permissions: [] })).toMatchObject({ permissions: [] })
    // GIS 運算（0116）
    expect(parseGroup({ ...ok, permissions: ['gis', 'gis_r'] })).toMatchObject({ permissions: ['gis', 'gis_r'] })
    for (const bad of [{ ...ok, code: 'A' }, { ...ok, code: '1ab' }, { ...ok, code: 'Field' }, { ...ok, name: ' ' }, { ...ok, permissions: ['root'] },
                       { ...ok, permissions: 'view' }, { ...ok, permissions: undefined }, { ...ok, nameEn: 3 }]) {
      expect(parseGroup(bad as Record<string, unknown>), JSON.stringify(bad)).toHaveProperty('error')
    }
  })
  it('修改帳號：沒帶到的欄位不動（不是改成空）；全部沒帶要報錯', () => {
    expect(parseUserPatch({ groups: [2] })).toEqual({ groups: [2] })
    expect(parseUserPatch({ groups: [] })).toEqual({ groups: [] })
    expect(parseUserPatch({ role: 'editor' })).toHaveProperty('error')
    expect(parseUserPatch({})).toHaveProperty('error')
    expect(parseUserPatch({ status: 'deleted' })).toHaveProperty('error')
    expect(parseUserPatch({ displayName: '' })).toHaveProperty('error')
  })
  it('精選：0 級是有效的（不能當成沒填）；兩項都空、超出範圍、沒有理由要報錯', () => {
    expect(parseFeatured({ minZoom: 0, labelMinZoom: null, reason: '全市地標' })).toEqual({ minZoom: 0, labelMinZoom: null, reason: '全市地標' })
    expect(parseFeatured({ minZoom: null, labelMinZoom: null, reason: 'x' })).toHaveProperty('error')
    expect(parseFeatured({ minZoom: 25, reason: 'x' })).toHaveProperty('error')
    expect(parseFeatured({ minZoom: 11.5, reason: 'x' })).toHaveProperty('error')
    expect(parseFeatured({ minZoom: 11, reason: '  ' })).toHaveProperty('error')
  })
  it('參數值要是數字（字串不收）', async () => {
    const c = await cookieFor('admin1')
    const r = await app.inject({ method: 'PUT', url: '/api/admin/settings/edit.snap_px', headers: { cookie: c }, payload: { value: '12' } })
    expect(r.statusCode).toBe(400)
    expect(admin.calls).toEqual([])
  })
  it('精選清單的查詢條件：預設第一頁 50 筆、依級數排；代碼格式、問題種類、排序、每頁筆數不對要報錯', async () => {
    expect(parseFeaturedQuery({})).toEqual({ county: null, town: null, q: null, issue: null, sort: 'zoom', limit: 50, offset: 0 })
    expect(parseFeaturedQuery({ county: '66000', town: '66000010', q: ' 車站 ', issue: 'any', sort: 'name', limit: '20', offset: '40' }))
      .toEqual({ county: '66000', town: '66000010', q: '車站', issue: 'any', sort: 'name', limit: 20, offset: 40 })
    for (const bad of [{ county: '660' }, { town: '6600001' }, { issue: 'crowded' }, { sort: 'id' }, { limit: '0' }, { limit: '201' }, { offset: '-1' }, { limit: '1.5' }]) {
      expect(parseFeaturedQuery(bad as Record<string, unknown>), JSON.stringify(bad)).toHaveProperty('error')
    }
    const c = await cookieFor('admin1')
    const r = await app.inject({ method: 'GET', url: '/api/admin/featured?town=abc', headers: { cookie: c } })
    expect(r.statusCode).toBe(400)
    const ok = await app.inject({ method: 'GET', url: '/api/admin/featured?town=66000010&issue=later&offset=50', headers: { cookie: c } })
    expect(ok.statusCode).toBe(200)
    expect((admin.calls.at(-1)!.args[0] as FeaturedQuery)).toMatchObject({ town: '66000010', issue: 'later', offset: 50, limit: 50 })
  })
})

describe('地圖模式（0025）', () => {
  it('範圍：格式、方向、合理的經緯度（全世界都可以）、大小', () => {
    expect(parseViewBox('120.6,24.1,120.7,24.2')).toEqual([120.6, 24.1, 120.7, 24.2])
    expect(parseViewBox('-0.2,51.4,0.1,51.6')).toEqual([-0.2, 51.4, 0.1, 51.6])
    for (const bad of [undefined, '120.6,24.1,120.7', '120.7,24.1,120.6,24.2', '120.6,24.2,120.7,24.1', '180,24,181,25', '100,89,101,91', '119,22,121.5,23', 'a,b,c,d']) {
      expect(parseViewBox(bad), String(bad)).toHaveProperty('error')
    }
  })
  it('範圍內精選：一次最多 500 筆；點到的地標不在地圖上回 404', async () => {
    const c = await cookieFor('admin1')
    const r = await app.inject({ method: 'GET', url: '/api/admin/featured/in-view?bbox=120.6,24.1,120.7,24.2', headers: { cookie: c } })
    expect(r.statusCode).toBe(200)
    expect(admin.calls.at(-1)).toMatchObject({ op: 'featuredInView', args: [[120.6, 24.1, 120.7, 24.2], 500] })
    expect((await app.inject({ method: 'GET', url: '/api/admin/featured/in-view?bbox=1,2', headers: { cookie: c } })).statusCode).toBe(400)
    expect((await app.inject({ method: 'GET', url: '/api/admin/landmarks/7/brief', headers: { cookie: c } })).json().landmark.name).toBe('臺中車站')
    expect((await app.inject({ method: 'GET', url: '/api/admin/landmarks/8/brief', headers: { cookie: c } })).statusCode).toBe(404)
    expect((await app.inject({ method: 'GET', url: '/api/admin/landmarks/abc/brief', headers: { cookie: c } })).statusCode).toBe(404)
  })
})

describe('分類（後台第 2 階段）', () => {
  it('代碼與角色格式不對回 400，不呼叫資料庫', async () => {
    const c = await cookieFor('admin1')
    for (const [method, url, payload] of [
      ['PATCH', '/api/admin/types/STRX.BLD', { nameZh: 'x' }],
      ['PATCH', '/api/admin/types/lmk.life', { nameZh: 'x' }],
      ['PATCH', '/api/admin/types/LMK.', { nameZh: 'x' }],
      ['PUT', '/api/admin/types/LMK.LIFE/display/point', { minZoom: 1, maxZoom: 2, sortKey: 1 }],
      ['POST', '/api/admin/types/LMK.LIFE.A/merge', { to: 'X' }],
      ['POST', '/api/admin/types/LMK.LIFE.A/move', { to: 'LMK.LIFE.B', ids: [] }],
      ['PUT', '/api/admin/types/LMK.LIFE/hidden', { hidden: 'yes' }],
    ] as const) {
      const r = await app.inject({ method: method as 'GET', url, payload: payload as object, headers: { cookie: c } })
      expect(r.statusCode, `${method} ${url}`).toBe(400)
    }
    expect(admin.calls).toEqual([])
  })
  it('輸入檢查：名稱、代碼末段、顯示設定（0 級有效、出現級不大於最大級）、圖徵編號', () => {
    expect(parseTypeInfo({ nameZh: ' 便利商店 ', sortOrder: 0 })).toEqual({ nameZh: '便利商店', nameEn: null, sortOrder: 0, note: null })
    expect(parseTypeInfo({ nameZh: '' })).toHaveProperty('error')
    expect(parseNewType({ parent: 'LMK.LIFE', segment: 'conv2', nameZh: 'x' })).toMatchObject({ segment: 'CONV2' })
    expect(parseNewType({ parent: 'LMK.LIFE', segment: 'A.B', nameZh: 'x' })).toHaveProperty('error')
    // 0031：整棵樹都能管（建物、交通…），代碼可以是「主要分類＋地形 7 碼」
    expect(parseNewType({ parent: 'STR.BLD', segment: 'X1', nameZh: 'x' })).toMatchObject({ parent: 'STR.BLD' })
    expect(parseNewType({ parent: 'LMK.9950100', segment: 'X1', nameZh: 'x' })).toMatchObject({ parent: 'LMK.9950100' })
    expect(parseNewType({ parent: 'TRN', segment: 'X1', nameZh: 'x' })).toMatchObject({ parent: 'TRN' })
    expect(parseDisplay({ minZoom: 0, maxZoom: 24, labelMinZoom: null, sortKey: 0 })).toEqual({ minZoom: 0, maxZoom: 24, labelMinZoom: null, sortKey: 0 })
    expect(parseDisplay({ minZoom: 16, maxZoom: 15, sortKey: 1 })).toHaveProperty('error')
    expect(parseDisplay({ minZoom: 1, maxZoom: 2, sortKey: 1.5 })).toHaveProperty('error')
    expect(parseIds([1, 1, 2])).toEqual([1, 2])
    expect(parseIds([0])).toHaveProperty('error')
    expect(parseIds(new Array(501).fill(1))).toHaveProperty('error')
  })
})

describe('地圖樣式（0030）', () => {
  it('公開的 /api/map-style：訪客可讀、帶 ETag 且 no-cache；If-None-Match 相同回 304；沒設定時 503', async () => {
    const layers = [{ code: 'water_area', name: '水系（面）', order: 10, defaultOn: true, builtin: true, mains: [] },
      { code: 'boundary', name: '界線', order: 70, defaultOn: true, builtin: false, mains: ['BND'] }]
    const doc = { styles: { 'bld.default': { kind: 'fill', style: { fill: '#d9d0c9' } } }, icons: { gas: '<svg viewBox="0 0 1 1"><path d="M0 0"/></svg>' }, layers, etag: 'abc123' }
    const auth = new AuthService(repo, { now: () => new Date('2099-01-01T00:00:00Z'), sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 60_000 })
    const withStyle = buildApp({ auth, search: { search: async () => [] }, style: { get: async () => doc }, cookieSecure: true, allowedOrigins: [ORIGIN] })
    const r = await withStyle.inject({ method: 'GET', url: '/api/map-style' })
    expect(r.statusCode).toBe(200)
    expect(r.headers.etag).toBe('"abc123"')
    expect(r.headers['cache-control']).toBe('no-cache')
    // 0072：圖層清單與套疊順序一起回傳
    expect(r.json()).toEqual({ styles: doc.styles, icons: doc.icons, layers })
    const again = await withStyle.inject({ method: 'GET', url: '/api/map-style', headers: { 'if-none-match': '"abc123"' } })
    expect(again.statusCode).toBe(304)
    const changed = await withStyle.inject({ method: 'GET', url: '/api/map-style', headers: { 'if-none-match': '"old"' } })
    expect(changed.statusCode).toBe(200)
    expect((await app.inject({ method: 'GET', url: '/api/map-style' })).statusCode).toBe(503)
  })
  it('後台樣式的輸入檢查：代碼格式、種類、內容要是物件', async () => {
    const c = await cookieFor('admin1')
    for (const [method, url, payload] of [
      ['POST', '/api/admin/styles', { key: 'Bad Key', kind: 'symbol', style: {} }],
      ['POST', '/api/admin/styles', { key: 'lmk.x', kind: 'circle', style: {} }],
      ['PUT', '/api/admin/styles/lmk.point.default', { style: 'red' }],
      ['PUT', '/api/admin/types/LMK.LIFE/display/anchor/style', { styleKey: 'BAD' }],
      ['PUT', '/api/admin/icons/Bad Key', { name: '壞', svg: '<svg viewBox="0 0 1 1"><path d="M0 0"/></svg>' }],
      ['PUT', '/api/admin/icons/gas', { name: '', svg: '<svg viewBox="0 0 1 1"><path d="M0 0"/></svg>' }],
      ['PUT', '/api/admin/icons/gas', { name: '加油站', svg: '<div>不是 svg</div>' }],
      ['PUT', '/api/admin/icons/gas', { name: '加油站' }],
    ] as const) {
      const r = await app.inject({ method: method as 'GET', url, payload: payload as object, headers: { cookie: c } })
      expect(r.statusCode, `${method} ${url}`).toBe(400)
    }
    expect(admin.calls).toEqual([])
  })
})

describe('圖層（0072）', () => {
  it('輸入檢查：名稱 1～30 字、預設開關要是布林；順序要是代碼清單；主要分類的圖層是代碼或 null', () => {
    expect(parseMapLayer({ name: ' 界線 ', defaultOn: false })).toEqual({ name: '界線', defaultOn: false })
    expect(parseMapLayer({ name: '', defaultOn: true })).toHaveProperty('error')
    expect(parseMapLayer({ name: '界'.repeat(31), defaultOn: true })).toHaveProperty('error')
    expect(parseMapLayer({ name: '界線' })).toHaveProperty('error')
    // 英文名稱（0109）：沒帶＝不動、空白＝清掉、太長擋
    expect(parseMapLayer({ name: '界線', defaultOn: true })).toHaveProperty('nameEn', undefined)
    expect(parseMapLayer({ name: '界線', defaultOn: true, nameEn: ' Boundaries ' })).toHaveProperty('nameEn', 'Boundaries')
    expect(parseMapLayer({ name: '界線', defaultOn: true, nameEn: ' ' })).toHaveProperty('nameEn', null)
    expect(parseMapLayer({ name: '界線', defaultOn: true, nameEn: 'x'.repeat(101) })).toHaveProperty('error')
    expect(parseLayerOrder({ codes: ['water_area', 'boundary'] })).toEqual(['water_area', 'boundary'])
    expect(parseLayerOrder({ codes: [] })).toHaveProperty('error')
    expect(parseLayerOrder({ codes: ['Boundary'] })).toHaveProperty('error')
    expect(parseLayerOrder({ codes: 'boundary' })).toHaveProperty('error')
    expect(parseMainLayer({ layer: null })).toBeNull()
    expect(parseMainLayer({ layer: 'boundary' })).toBe('boundary')
    // 沒帶到不是「取消指定」：不能把 undefined 當成 null
    expect(parseMainLayer({})).toHaveProperty('error')
    expect(parseMainLayer({ layer: '' })).toHaveProperty('error')
  })
  it('格式不對回 400，不呼叫資料庫', async () => {
    const c = await cookieFor('admin1')
    for (const [method, url, payload] of [
      ['PUT', '/api/admin/map-layers/Bad', { name: '界線', defaultOn: true }],
      ['PUT', '/api/admin/map-layers/boundary', { name: '', defaultOn: true }],
      ['PUT', '/api/admin/map-layers/order', { codes: [] }],
      ['PUT', '/api/admin/map-layers/boundary/active', { active: 'no' }],
      ['PUT', '/api/admin/mains/bnd/layer', { layer: 'boundary' }],
      ['PUT', '/api/admin/mains/BND/layer', {}],
      ['PUT', '/api/admin/layer-links', { a: 'building', b: 'building', on: true }],
      ['PUT', '/api/admin/layer-links', { a: 'Bad', b: 'water', on: true }],
      ['PUT', '/api/admin/layer-links', { a: 'building', b: 'water', on: 'yes' }],
      ['PUT', '/api/admin/layer-links', { a: 'building', on: true }],
    ] as const) {
      const r = await app.inject({ method: method as 'GET', url, payload: payload as object, headers: { cookie: c } })
      expect(r.statusCode, `${method} ${url}`).toBe(400)
    }
    expect(admin.calls).toEqual([])
  })
})
