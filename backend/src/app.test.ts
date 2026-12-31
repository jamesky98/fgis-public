// 從 HTTP 端打 API（app.inject），資料庫換成記憶體版。真資料庫的行為要部署後以真的帳號實測（CLAUDE.md 第四節）。
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, LOGIN_FAILED_MESSAGE, SESSION_COOKIE } from './app.js'
import { AuthService } from './auth/service.js'
import { MemoryAuthRepo } from './auth/memoryRepo.js'
import { hashPassword } from './auth/password.js'
import type { LegacyRole as Role } from './auth/roles.js'

const ORIGIN = 'https://fgis.example.com'
const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

let repo: MemoryAuthRepo
let clock: Date
let app: FastifyInstance

function addUser(id: number, username: string, role: Role, extra: Partial<MemoryAuthRepo['users'][number]> = {}) {
  repo.users.push({
    id, username, displayName: username, role, status: 'active', mustChangePassword: false,
    passwordHash: pwHash, failedCount: 0, lockedUntil: null, ...extra,
  })
}

beforeEach(() => {
  repo = new MemoryAuthRepo()
  // 測試時鐘放在未來：鎖定判斷若誤用真實時鐘（而不是注入的 now），兩者判斷不同，測試才抓得到
  clock = new Date('2099-01-01T00:00:00Z')
  const auth = new AuthService(repo, { now: () => clock, sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 15 * 60_000 })
  app = buildApp({ auth, search: { search: async () => [] }, cookieSecure: true, allowedOrigins: [ORIGIN] })
  addUser(1, 'viewer1', 'viewer')
  addUser(2, 'editor1', 'editor')
  addUser(3, 'admin1', 'admin')
  addUser(4, 'newbie', 'editor', { mustChangePassword: true })
  addUser(5, 'gone', 'admin', { status: 'disabled' })
})

async function login(username: string, password = PW) {
  return app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password } })
}
function cookieOf(res: Awaited<ReturnType<typeof login>>) {
  const c = res.cookies.find((x) => x.name === SESSION_COOKIE)
  return c ? `${SESSION_COOKIE}=${c.value}` : ''
}
function check(cookie: string, require: string) {
  return app.inject({ method: 'GET', url: '/auth/check', headers: { cookie, 'x-fgis-require': require } })
}

describe('登入', () => {
  it('成功：回使用者，設 HttpOnly、SameSite=Lax、Secure 的 session cookie', async () => {
    const res = await login('Editor1 ') // 大小寫與空白不影響
    expect(res.statusCode).toBe(200)
    expect(res.json().user).toEqual({
      username: 'editor1', displayName: 'editor1', permissions: ['temp_edit', 'temp_export', 'feat_edit', 'feat_export', 'edit', 'view'], groups: [{ code: 'editor', name: 'editor', nameEn: null }],
      mustChangePassword: false, locale: null, localSrid: null, email: null, emailPending: null, mustSetEmail: false,
    })
    const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
    expect(c.httpOnly).toBe(true)
    expect(String(c.sameSite).toLowerCase()).toBe('lax')
    expect(c.secure).toBe(true)
    expect(repo.sessions).toHaveLength(1)
    expect(repo.sessions[0].tokenHash.toString('base64url')).not.toBe(c.value) // 資料庫只存雜湊
  })

  it('當地坐標系統存在帳號：me 讀得到、可以改回自動；不在清單的與沒登入的擋下', async () => {
    const put = (cookie: string, srid: unknown) => app.inject({ method: 'PUT', url: '/api/auth/local-crs', headers: { cookie }, payload: { srid } })
    const me = async (cookie: string) => (await app.inject({ method: 'GET', url: '/api/auth/me', headers: { cookie } })).json().user.localSrid
    expect((await put('', 3826)).statusCode).toBe(401)
    const c = cookieOf(await login('editor1'))
    for (const srid of [32651, 3828, 32760, 3826]) {
      expect((await put(c, srid)).statusCode).toBe(204)
      expect(await me(c)).toBe(srid)
    }
    for (const bad of [4326, 3857, 32600, 32661, 32761, '3826', 32651.5]) expect((await put(c, bad)).statusCode, String(bad)).toBe(400)
    expect(await me(c)).toBe(3826)
    expect((await put(c, null)).statusCode).toBe(204)
    expect(await me(c)).toBeNull()
  })

  it('密碼錯、帳號不存在、帳號停用（密碼正確）：同一個訊息，不洩漏是哪一種', async () => {
    const msgs = await Promise.all([login('editor1', 'wrong-password'), login('nobody'), login('gone')])
    for (const r of msgs) {
      expect(r.statusCode).toBe(401)
      expect(r.json().message).toBe(LOGIN_FAILED_MESSAGE)
      expect(cookieOf(r)).toBe('')
    }
  })

  it('連續失敗 5 次鎖定：鎖定期間密碼正確也不能登入；15 分鐘後恢復', async () => {
    for (let i = 0; i < 5; i++) expect((await login('editor1', 'wrong-password')).statusCode).toBe(401)
    const locked = await login('editor1')
    // 鎖定中的回應與「帳號不存在」完全相同（不透露帳號是否存在；使用者決定）
    expect(locked.statusCode).toBe(401)
    expect(locked.json().message).toBe(LOGIN_FAILED_MESSAGE)
    expect(locked.json()).toEqual((await login('nobody')).json())
    expect(cookieOf(locked)).toBe('')
    clock = new Date(clock.getTime() + 15 * 60_000 + 1)
    expect((await login('editor1')).statusCode).toBe(200)
  })

  it('鎖定過期後再錯一次：從 1 重新計數、不會馬上又鎖；再連錯 4 次才再鎖', async () => {
    for (let i = 0; i < 5; i++) await login('editor1', 'wrong-password')
    const u = repo.users.find((x) => x.username === 'editor1')!
    expect(u.lockedUntil).not.toBeNull()
    clock = new Date(clock.getTime() + 15 * 60_000 + 1)
    await login('editor1', 'wrong-password')
    expect(u.failedCount).toBe(1)
    expect(u.lockedUntil).toBeNull()
    for (let i = 0; i < 3; i++) await login('editor1', 'wrong-password')
    expect(u.lockedUntil).toBeNull()                       // 第 4 次
    await login('editor1', 'wrong-password')
    expect(u.lockedUntil).not.toBeNull()                   // 第 5 次
  })

  it('只信任 nginx 一層：使用者自己帶的 X-Forwarded-For 不會被採用', async () => {
    const res = await app.inject({
      method: 'POST', url: '/api/auth/login', payload: { username: 'editor1', password: PW },
      remoteAddress: '172.18.0.5',                        // nginx（compose 內部網路）
      headers: { 'x-forwarded-for': '6.6.6.6, 203.0.113.7' }, // 使用者偽造 6.6.6.6，nginx 附上真實來源 203.0.113.7
    })
    expect(res.statusCode).toBe(200)
    expect(repo.sessions[0].ip).toBe('203.0.113.7')
  })

  it('失敗 4 次後成功登入，失敗次數歸零', async () => {
    for (let i = 0; i < 4; i++) await login('editor1', 'wrong-password')
    expect((await login('editor1')).statusCode).toBe(200)
    expect(repo.users.find((u) => u.username === 'editor1')!.failedCount).toBe(0)
  })

  it('其他網站來源的 POST 被拒（第二道 CSRF 防護）', async () => {
    const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'editor1', password: PW }, headers: { origin: 'https://evil.example' } })
    expect(res.statusCode).toBe(403)
    const ok = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'editor1', password: PW }, headers: { origin: ORIGIN } })
    expect(ok.statusCode).toBe(200)
  })

  it('同源（Origin 與 Host 相同）就放行，不在允許清單也可以：外部 IP、No-IP、Cloudflare Tunnel 的網域', async () => {
    for (const [origin, host] of [['http://203.0.113.7:8088', '203.0.113.7:8088'], ['https://map.example.org', 'map.example.org']]) {
      const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'editor1', password: PW }, headers: { origin, host } })
      expect(res.statusCode, origin).toBe(200)
    }
    // Host 是自己、Origin 是別人：擋
    const bad = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'editor1', password: PW }, headers: { origin: 'https://evil.example', host: 'map.example.org' } })
    expect(bad.statusCode).toBe(403)
  })

  it("cookieSecure 'auto'：依 nginx 轉來的協定，https 加 Secure、http 不加（區網 http 與外部 https 都能登入）", async () => {
    const auth = new AuthService(repo, { now: () => clock, sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 15 * 60_000 })
    const auto = buildApp({ auth, search: { search: async () => [] }, cookieSecure: 'auto', allowedOrigins: [] })
    const secureOf = async (proto: string) => {
      const res = await auto.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'editor1', password: PW }, headers: { 'x-forwarded-proto': proto } })
      expect(res.statusCode).toBe(200)
      return res.cookies.find((x) => x.name === SESSION_COOKIE)!.secure ?? false
    }
    expect(await secureOf('https')).toBe(true)
    expect(await secureOf('http')).toBe(false)
  })
})

describe('/auth/check（nginx auth_request）', () => {
  it('沒登入 401', async () => {
    expect((await check('', 'viewer')).statusCode).toBe(401)
    expect((await check(`${SESSION_COOKIE}=forged`, 'viewer')).statusCode).toBe(401)
  })

  it('權限足夠 204，帶使用者與展開後的權限；不夠 403', async () => {
    const c = cookieOf(await login('editor1'))
    const ok = await check(c, 'view')
    expect(ok.statusCode).toBe(204)
    expect(ok.headers['x-fgis-user']).toBe('editor1')
    expect(ok.headers['x-fgis-permissions']).toBe('temp_edit,temp_export,feat_edit,feat_export,edit,view')
    expect(ok.headers['x-fgis-role']).toBeUndefined()
    expect((await check(c, 'edit')).statusCode).toBe(204)
    for (const p of ['admin', 'edit_r', 'view_r', 'review', 'admin_r']) {
      const no = await check(c, p)
      expect(no.statusCode, p).toBe(403)
      expect(no.headers['x-fgis-reason']).toBe('forbidden')
    }
  })

  it('舊的角色名稱（0115 以前的 nginx 設定）照舊接受：viewer＝view、editor＝edit、admin＝admin；不認得的 500', async () => {
    const c = cookieOf(await login('editor1'))
    expect((await check(c, 'viewer')).statusCode).toBe(204)
    expect((await check(c, 'editor')).statusCode).toBe(204)
    expect((await check(c, 'admin')).statusCode).toBe(403)
    expect((await check(c, 'root')).statusCode).toBe(500)
  })

  it('權限只看群組給的（展開後）：只有 view_r 的帳號可以 view、不能 edit；只有 admin 的不能 admin_r', async () => {
    addUser(10, 'secret1', 'viewer', { permissions: ['view', 'view_r'] })
    addUser(11, 'plainadmin', 'viewer', { permissions: ['admin', 'view'] })
    const s = cookieOf(await login('secret1'))
    expect((await check(s, 'view_r')).statusCode).toBe(204)
    expect((await check(s, 'view')).statusCode).toBe(204)
    expect((await check(s, 'edit')).statusCode).toBe(403)
    const a = cookieOf(await login('plainadmin'))
    expect((await check(a, 'admin')).statusCode).toBe(204)
    expect((await check(a, 'admin_r')).statusCode).toBe(403)
    expect((await check(a, 'edit')).statusCode).toBe(403)
    // GIS 運算（0116）：只有授權的帳號有；編輯者沒有
    addUser(12, 'analyst', 'viewer', { permissions: ['gis', 'view'] })
    const g = cookieOf(await login('analyst'))
    expect((await check(g, 'gis')).statusCode).toBe(204)
    expect((await check(g, 'gis_r')).statusCode).toBe(403)
    expect((await check(cookieOf(await login('editor1')), 'gis')).statusCode).toBe(403)
  })

  it('最低權限（檢視者）只能做檢視者的事', async () => {
    const c = cookieOf(await login('viewer1'))
    expect((await check(c, 'viewer')).statusCode).toBe(204)
    expect((await check(c, 'editor')).statusCode).toBe(403)
    expect((await check(c, 'admin')).statusCode).toBe(403)
  })

  it('須改密碼的帳號：可以登入，但改密碼前什麼都不能做（後端擋，不只擋畫面）', async () => {
    const res = await login('newbie')
    expect(res.statusCode).toBe(200)
    expect(res.json().user.mustChangePassword).toBe(true)
    const r = await check(cookieOf(res), 'viewer')
    expect(r.statusCode).toBe(403)
    expect(r.headers['x-fgis-reason']).toBe('must_change_password')
  })

  it('session 過期 401', async () => {
    const c = cookieOf(await login('admin1'))
    clock = new Date(clock.getTime() + 3600_000 + 1)
    expect((await check(c, 'viewer')).statusCode).toBe(401)
  })

  it('登入後帳號被停用：立即 401', async () => {
    const c = cookieOf(await login('admin1'))
    repo.users.find((u) => u.username === 'admin1')!.status = 'disabled'
    expect((await check(c, 'viewer')).statusCode).toBe(401)
  })

  it('登出後 session 失效', async () => {
    const c = cookieOf(await login('admin1'))
    const out = await app.inject({ method: 'POST', url: '/api/auth/logout', headers: { cookie: c } })
    expect(out.statusCode).toBe(204)
    expect((await check(c, 'viewer')).statusCode).toBe(401)
  })

  it('nginx 沒設 X-Fgis-Require 是設定錯誤：500，不放行', async () => {
    const c = cookieOf(await login('admin1'))
    expect((await app.inject({ method: 'GET', url: '/auth/check', headers: { cookie: c } })).statusCode).toBe(500)
    expect((await check(c, 'superuser')).statusCode).toBe(500)
  })
})

describe('改密碼', () => {
  const change = (cookie: string, current: string, next: string) =>
    app.inject({ method: 'POST', url: '/api/auth/password', headers: { cookie }, payload: { current, next } })

  it('目前密碼錯、太短、包含帳號、與舊密碼相同：400', async () => {
    const c = cookieOf(await login('newbie'))
    expect((await change(c, 'wrong-password', 'a-brand-new-pass')).statusCode).toBe(400)
    expect((await change(c, PW, 'short')).statusCode).toBe(400)
    expect((await change(c, PW, 'my-newbie-password')).statusCode).toBe(400)
    expect((await change(c, PW, PW)).statusCode).toBe(400)
  })

  it('成功：清除須改密碼、可以使用；其他裝置登出，這一台保留；記錄操作者', async () => {
    const other = cookieOf(await login('newbie'))
    const c = cookieOf(await login('newbie'))
    expect((await change(c, PW, 'a-brand-new-pass')).statusCode).toBe(204)
    expect((await check(c, 'viewer')).statusCode).toBe(204)
    expect((await check(other, 'viewer')).statusCode).toBe(401)
    expect(repo.passwordChangesBy).toEqual(['newbie'])
    expect((await login('newbie', 'a-brand-new-pass')).statusCode).toBe(200)
    expect((await login('newbie', PW)).statusCode).toBe(401)
  })

  it('沒登入不能改', async () => {
    expect((await change('', PW, 'a-brand-new-pass')).statusCode).toBe(401)
  })
})

describe('/api/auth/me', () => {
  it('登入前 401、登入後回使用者', async () => {
    expect((await app.inject({ method: 'GET', url: '/api/auth/me' })).statusCode).toBe(401)
    const c = cookieOf(await login('viewer1'))
    const me = await app.inject({ method: 'GET', url: '/api/auth/me', headers: { cookie: c } })
    expect(me.json().user.permissions).toEqual(['view'])
  })
})

describe('記錄：高頻路由不逐筆寫（容器記錄由 dockerd 代寫，會讓 NAS 硬碟一直寫）', () => {
  let lines: { level: number; msg: string }[]
  const logger = { level: 'info', stream: { write: (s: string) => lines.push(JSON.parse(s)) } }
  const logged = (auth: AuthService) => buildApp({ auth, search: { search: async () => [] }, cookieSecure: true, allowedOrigins: [ORIGIN], logger })
  beforeEach(() => { lines = [] })

  it('健康檢查、/auth/check（204／401／403）一行都不記；其他路由照常記（對照組）', async () => {
    const a = logged(new AuthService(repo, { now: () => clock, sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 15 * 60_000 }))
    const res = await a.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'editor1', password: PW } })
    const c = cookieOf(res)
    lines = []
    expect((await a.inject({ method: 'GET', url: '/api/health' })).statusCode).toBe(200)
    for (const [cookie, require, code] of [[c, 'viewer', 204], ['', 'viewer', 401], [c, 'admin', 403]] as const) {
      expect((await a.inject({ method: 'GET', url: '/auth/check', headers: { cookie, 'x-fgis-require': require } })).statusCode).toBe(code)
    }
    expect(lines).toEqual([])
    await a.inject({ method: 'GET', url: '/api/auth/me', headers: { cookie: c } })
    expect(lines.length).toBeGreaterThan(0)
  })

  it('/auth/check 出錯照樣記：nginx 沒設 X-Fgis-Require、後端拋例外（如資料庫斷線）', async () => {
    const a = logged(new AuthService(repo, { now: () => clock, sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 15 * 60_000 }))
    expect((await a.inject({ method: 'GET', url: '/auth/check' })).statusCode).toBe(500)
    expect(lines.filter((l) => l.level >= 50).map((l) => l.msg)).toEqual(['nginx 沒有設定 X-Fgis-Require'])
    lines = []
    const broken = logged({ check: async () => { throw new Error('資料庫斷線') } } as unknown as AuthService)
    expect((await broken.inject({ method: 'GET', url: '/auth/check', headers: { 'x-fgis-require': 'viewer' } })).statusCode).toBe(500)
    expect(lines.some((l) => l.level >= 50 && l.msg.includes('資料庫斷線'))).toBe(true)
  })
})

describe('機敏的讀取範圍（0118；決策紀錄第 44 條 P3）：有 view_r 的請求才看得到機敏的', () => {
  // 記下每次呼叫拿到的範圍（undefined＝只有公開的）
  let seen: string[]
  const rec = (name: string, scope: unknown) => { seen.push(`${name}:${scope ?? '-'}`) }
  let sapp: FastifyInstance
  beforeEach(() => {
    seen = []
    const auth = new AuthService(repo, { now: () => clock, sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 15 * 60_000 })
    sapp = buildApp({
      auth, cookieSecure: true, allowedOrigins: [ORIGIN],
      search: {
        search: async (_q, s) => { rec('search', s); return [] },
        outline: async (_id, s) => { rec('outline', s); return { id: 1, shapes: [] } as never },
        members: async (_id, s) => { rec('members', s); return { members: [], towns: [] } as never },
        sharers: async (_id, s) => { rec('sharers', s); return [] },
      },
      filter: {
        options: async (_r, s) => { rec('options', s); return {} as never },
        places: async () => ({}) as never,
        filter: async (_q, _r, s) => { rec('filter', s); return { total: 0, items: [] } as never },
        inView: async (_q, _r, s) => { rec('inView', s); return { count: 0 } as never },
      },
      attrs: {
        featureAttrs: async (_id, _sc, s) => { rec('attrs', s); return [] },
        typeAttrDefs: async (_t, s) => { rec('defs', s); return [] },
      } as never,
      featureExport: {
        count: async (_q, actor) => { seen.push(`export:${actor}`); return { total: 0, features: 0, layers: [] } as never },
        rows: async () => [],
      },
    })
    addUser(20, 'secret2', 'viewer', { permissions: ['view', 'view_r'] })
    addUser(21, 'secreted', 'viewer', { permissions: ['feat_export', 'edit', 'view', 'view_r'] })
    addUser(23, 'temponly', 'viewer', { permissions: ['temp_edit', 'temp_export', 'edit', 'view', 'view_r'] })
  })
  const hit = async (cookie: string) => {
    const h = cookie ? { cookie } : {}
    const post = { ...h, origin: ORIGIN }
    await sapp.inject({ method: 'GET', url: '/api/search?q=abc', headers: h })
    await sapp.inject({ method: 'GET', url: '/api/features/1/outline', headers: h })
    await sapp.inject({ method: 'GET', url: '/api/features/1/members', headers: h })
    await sapp.inject({ method: 'GET', url: '/api/features/1/sharers', headers: h })
    await sapp.inject({ method: 'GET', url: '/api/filter/options', headers: h })
    await sapp.inject({ method: 'POST', url: '/api/filter', headers: post, payload: { types: ['LMK'] } })
    await sapp.inject({ method: 'GET', url: '/api/features/1/attrs', headers: h })
    await sapp.inject({ method: 'GET', url: '/api/types/LMK/attr-defs', headers: h })
    const r = [...seen]
    seen = []
    return r
  }
  const sapLogin = async (u: string) => {
    const res = await sapp.inject({ method: 'POST', url: '/api/auth/login', payload: { username: u, password: PW } })
    const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
    return `${SESSION_COOKIE}=${c.value}`
  }

  it('訪客、檢視者（沒有 view_r）：每一支都只有公開的', async () => {
    expect(await hit('')).toEqual(['search:-', 'outline:-', 'members:-', 'sharers:-', 'options:-', 'filter:-'])
    expect(await hit(await sapLogin('viewer1'))).toEqual(
      ['search:-', 'outline:-', 'members:-', 'sharers:-', 'options:-', 'filter:-', 'attrs:-', 'defs:-'])
  })
  it('有 view_r：每一支都看得到全部', async () => {
    expect(await hit(await sapLogin('secret2'))).toEqual(
      ['search:all', 'outline:all', 'members:all', 'sharers:all', 'options:all', 'filter:all', 'attrs:all', 'defs:all'])
  })
  // 0122：機敏的範圍改由資料庫 api.export_begin 依操作者決定（有 edit_r 才含機敏），後端只把操作者交下去；沒有 feat_export 的擋在這裡
  it('系統圖徵匯出：要 feat_export；範圍交給資料庫依操作者決定', async () => {
    const body = { mode: 'count', scope: 'filter', cond: { types: ['LMK'] } }
    for (const u of ['editor1', 'secreted']) {
      const r = await sapp.inject({ method: 'POST', url: '/api/edit/feature-export', headers: { cookie: await sapLogin(u), origin: ORIGIN }, payload: body })
      expect(r.statusCode).toBe(200)
      expect(seen).toEqual([`export:${u}`])
      seen = []
    }
    const t = await sapp.inject({ method: 'POST', url: '/api/edit/feature-export', headers: { cookie: await sapLogin('temponly'), origin: ORIGIN }, payload: body })
    expect(t.statusCode).toBe(403)
    expect(t.json().message).toBe('只有能匯出系統圖徵的帳號能匯出')
    expect(seen).toEqual([])
  })
  it('要先改密碼的帳號即使有 view_r 也只有公開的', async () => {
    addUser(22, 'secretnew', 'viewer', { permissions: ['view', 'view_r'], mustChangePassword: true })
    await hit(await sapLogin('secretnew'))
    const c = await sapLogin('secretnew')
    await sapp.inject({ method: 'GET', url: '/api/search?q=abc', headers: { cookie: c } })
    expect(seen).toEqual(['search:-'])
  })
})

describe('向量檔整批匯入（0135）', () => {
  let iapp: FastifyInstance
  let seen: string[]
  const g = { type: 'Polygon', coordinates: [[[0, 0], [1, 0], [1, 1], [0, 0]]] }
  beforeEach(() => {
    seen = []
    const auth = new AuthService(repo, { now: () => clock, sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 15 * 60_000 })
    const info = { id: 7, status: 'done' } as never
    iapp = buildApp({
      auth, search: { search: async () => [] }, cookieSecure: true, allowedOrigins: [ORIGIN],
      featureImport: {
        check: async (a, srid, scheme, rows) => { seen.push(`check:${a}:${srid}:${scheme}:${rows.length}`); return [] },
        begin: async (a, b) => { seen.push(`begin:${a}:${b.nRows}`); return 7 },
        rows: async (a, id, rows) => { seen.push(`rows:${a}:${id}:${rows.map((r) => r.row).join(',')}`); return [] },
        finish: async (a, id) => { seen.push(`finish:${a}:${id}`); return info },
        list: async (a) => { seen.push(`list:${a}`); return [] },
        problems: async () => [],
        undo: async (a, id) => { seen.push(`undo:${a}:${id}`); return info },
        missing: async (a, scheme, exts) => { seen.push(`missing:${a}:${scheme}:${exts.join(',')}`); return { n: 0, items: [] } },
        conflicts: async (a, id) => { seen.push(`conflicts:${a}:${id}`); return [] },
        resolve: async (a, id, ids, take) => { seen.push(`resolve:${a}:${id}:${ids.join(',')}:${take}`); return { results: [] } },
      },
    })
  })
  const as = async (u: string) => cookieOf(await iapp.inject({ method: 'POST', url: '/api/auth/login', payload: { username: u, password: PW } }))
  const post = async (u: string, url: string, payload: unknown = {}) =>
    iapp.inject({ method: 'POST', url, headers: { cookie: await as(u), origin: ORIGIN }, payload: payload as object })

  it('要 feat_edit：檢視者被擋，資料庫不會被叫到', async () => {
    const r = await post('viewer1', '/api/edit/import/check', { srid: 3826, rows: [{ row: 0, type: 'STR.BLD', g }] })
    expect(r.statusCode).toBe(403)
    expect(seen).toEqual([])
  })
  it('試算、開始、寫入、結束、撤銷都以操作者身分呼叫', async () => {
    expect((await post('editor1', '/api/edit/import/check', { srid: 3826, scheme: ' OSM ', rows: [{ row: 0, type: 'STR.BLD', g }] })).statusCode).toBe(200)
    expect((await post('editor1', '/api/edit/import/batches', { fileName: 'a.shp', srid: 3826, nRows: 2 })).json()).toEqual({ id: 7 })
    expect((await post('editor1', '/api/edit/import/batches/7/rows', { rows: [{ row: 1, type: 'STR.BLD', g }, { row: 0, type: 'STR.BLD', g }] })).statusCode).toBe(200)
    expect((await post('editor1', '/api/edit/import/batches/7/finish')).statusCode).toBe(200)
    expect((await post('editor1', '/api/edit/import/batches/7/undo')).statusCode).toBe(200)
    expect(seen).toEqual(['check:editor1:3826:OSM:1', 'begin:editor1:2', 'rows:editor1:7:1,0', 'finish:editor1:7', 'undo:editor1:7'])
  })
  it('輸入的形狀不對就擋下：坐標系統、列號重複、形狀種類、日期、批次編號', async () => {
    const bad: [string, unknown][] = [
      ['/api/edit/import/check', { srid: 3828, rows: [{ row: 0, type: 'STR.BLD', g }] }],
      ['/api/edit/import/check', { srid: 3826, rows: [{ row: 0, type: 'STR.BLD', g }, { row: 0, type: 'STR.BLD', g }] }],
      ['/api/edit/import/check', { srid: 3826, rows: [{ row: 0, type: 'STR.BLD', g: { type: 'GeometryCollection', coordinates: [] } }] }],
      ['/api/edit/import/check', { srid: 3826, rows: [{ row: 0, type: 'STR.BLD', exist_from: '2020/1/1', g }] }],
      ['/api/edit/import/check', { srid: 3826, rows: [{ row: 0, type: 'STR.BLD', attrs: { name: 'x' }, g }] }],
      ['/api/edit/import/batches', { fileName: 'a.shp', srid: 3826, nRows: 50001 }],
    ]
    for (const [url, p] of bad) expect((await post('editor1', url, p)).statusCode, JSON.stringify(p)).toBe(400)
    expect((await post('editor1', '/api/edit/import/batches/0/undo')).statusCode).toBe(404)
    expect(seen).toEqual([])
  })
  it('重新匯入（0136）：新版沒有的、差異的列表與決定都以操作者身分呼叫；輸入不對擋下', async () => {
    expect((await post('editor1', '/api/edit/import/missing', { scheme: 'OSM', exts: ['a', 'b'] })).statusCode).toBe(200)
    const c = await iapp.inject({ method: 'GET', url: '/api/edit/import/batches/7/conflicts', headers: { cookie: await as('editor1') } })
    expect(c.statusCode).toBe(200)
    expect((await post('editor1', '/api/edit/import/batches/7/resolve', { ids: [3, 4], take: false })).statusCode).toBe(200)
    expect(seen).toEqual(['missing:editor1:OSM:a,b', 'conflicts:editor1:7', 'resolve:editor1:7:3,4:false'])
    seen = []
    for (const [url, p] of [
      ['/api/edit/import/missing', { exts: ['a'] }],
      ['/api/edit/import/missing', { scheme: 'OSM', exts: [1] }],
      ['/api/edit/import/batches/7/resolve', { ids: [], take: true }],
      ['/api/edit/import/batches/7/resolve', { ids: [1.5], take: true }],
      ['/api/edit/import/batches/7/resolve', { ids: [1], take: 'yes' }],
    ] as [string, unknown][]) expect((await post('editor1', url, p)).statusCode, JSON.stringify(p)).toBe(400)
    expect((await post('viewer1', '/api/edit/import/batches/7/resolve', { ids: [1], take: true })).statusCode).toBe(403)
    expect(seen).toEqual([])
  })
})
