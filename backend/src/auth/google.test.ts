// 用 Google 帳號登入（0141；決策紀錄第 50 條）：登入、綁定、解除。ID token 驗證本身的測試在套件 @jamesky98/google-login-server。
// token 用自己產生的金鑰簽，不連 Google；驗簽章等的程式是正式用的那一份。資料庫的規則在冒煙測試第 364～367 項
import { createSign, generateKeyPairSync } from 'node:crypto'
import { beforeAll, beforeEach, describe, expect, it, onTestFinished, vi } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, GOOGLE_NONCE_COOKIE, SESSION_COOKIE } from '../app.js'
import { googleClientIdFromEnv } from '../config.js'
import { AuthService } from './service.js'
import { MemoryAuthRepo } from './memoryRepo.js'
import { hashPassword } from './password.js'
import { GoogleIdTokenVerifier, nonceOf } from '@jamesky98/google-login-server'
import { MemoryIdentityRepo } from './identity.js'
import { hashSessionToken } from './tokens.js'
import { suggestUsername } from '../signup/signup.js'
import { Mailer, MemoryMailLogRepo, MemoryTransport } from '../mail/mail.js'

const CLIENT = '123456789012-abc123.apps.googleusercontent.com'
const PW = 'correct-horse-battery'
const pair = () => generateKeyPairSync('rsa', { modulusLength: 2048, publicKeyEncoding: { type: 'spki', format: 'pem' }, privateKeyEncoding: { type: 'pkcs8', format: 'pem' } })
const good = pair()
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

const b64 = (o: unknown) => Buffer.from(JSON.stringify(o)).toString('base64url')
function idToken(claims: Record<string, unknown> = {}, key = good.privateKey) {
  const now = Math.floor(Date.now() / 1000)
  const body = `${b64({ alg: 'RS256', kid: 'k1', typ: 'JWT' })}.${b64({
    iss: 'https://accounts.google.com', aud: CLIENT, sub: 'g-1', email: 'someone@example.com', iat: now, exp: now + 3600, ...claims,
  })}`
  return `${body}.${createSign('RSA-SHA256').update(body).sign(key, 'base64url')}`
}

describe('GOOGLE_CLIENT_ID', () => {
  it('沒填是 null、前後空白去掉、格式不對報錯', () => {
    expect(googleClientIdFromEnv({})).toBeNull()
    expect(googleClientIdFromEnv({ GOOGLE_CLIENT_ID: '  ' })).toBeNull()
    expect(googleClientIdFromEnv({ GOOGLE_CLIENT_ID: ` ${CLIENT} ` })).toBe(CLIENT)
    expect(() => googleClientIdFromEnv({ GOOGLE_CLIENT_ID: 'GOCSPX-secret' })).toThrow('GOOGLE_CLIENT_ID')
  })
})

// ---------------------------------------------------------------- API
let repo: MemoryAuthRepo
let ids: MemoryIdentityRepo
let mail: MemoryTransport
let app: FastifyInstance
let logs: string

function build(google = true) {
  return buildApp({
    auth: new AuthService(repo, { sessionTtlMs: 3600_000, maxFailures: 3 }),
    search: { search: async () => [] },
    google: google ? new GoogleIdTokenVerifier(CLIENT, { certs: async () => ({ k1: good.publicKey }) }) : undefined,
    identities: ids,
    mailer: new Mailer(mail, new MemoryMailLogRepo(), { linkOrigin: 'https://map.example', from: 'me@example.com' }),
    cookieSecure: false,
    allowedOrigins: ['http://fgis.example'],
    logger: { stream: { write: (s: string) => { logs += s } } },
  })
}

beforeEach(() => {
  logs = ''
  repo = new MemoryAuthRepo()
  const add = (id: number, username: string, extra: Partial<MemoryAuthRepo['users'][number]> = {}) =>
    repo.users.push({ id, username, displayName: username, role: 'viewer', status: 'active', mustChangePassword: false, passwordHash: pwHash,
      failedCount: 0, lockedUntil: null, email: `${username}@example.com`, ...extra })
  add(1, 'viewer1')
  add(2, 'viewer2', { email: 'someone@example.com' }) // email 剛好等於 token 裡的 Google email
  add(3, 'newbie', { mustChangePassword: true })
  add(4, 'gone', { status: 'disabled' })
  ids = new MemoryIdentityRepo(undefined, (id) => repo.users.find((x) => x.id === id)?.passwordHash ?? null) // 不替呼叫端擋停用的帳號：要驗的是 loginExternal 自己也擋
  mail = new MemoryTransport()
  app = build()
})

const cookieOf = (res: { cookies: { name: string; value: string }[] }, name: string) => {
  const c = res.cookies.find((x) => x.name === name && x.value)
  return c ? `${name}=${c.value}` : ''
}
/** 拿 nonce：回 [cookie, nonce] */
async function nonce(cookie = ''): Promise<[string, string]> {
  const res = await app.inject({ method: 'GET', url: '/api/auth/google', headers: { cookie } })
  return [cookieOf(res, GOOGLE_NONCE_COOKIE), res.json().nonce]
}
async function gLogin(claims: Record<string, unknown> = {}) {
  const [c, n] = await nonce()
  return app.inject({ method: 'POST', url: '/api/auth/google/login', headers: { cookie: c }, payload: { credential: idToken({ nonce: n, ...claims }) } })
}
async function session(username: string) {
  return cookieOf(await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } }), SESSION_COOKIE)
}
async function link(username: string, password: unknown = PW, claims: Record<string, unknown> = {}) {
  const s = await session(username)
  const [c, n] = await nonce()
  return app.inject({ method: 'POST', url: '/api/auth/google/link', headers: { cookie: `${s}; ${c}` }, payload: { credential: idToken({ nonce: n, ...claims }), password } })
}

describe('GET /api/auth/google', () => {
  it('回 Client ID 與 nonce；cookie 是 HttpOnly、SameSite=Strict，nonce 是它的雜湊；再問一次沿用同一個', async () => {
    const res = await app.inject({ method: 'GET', url: '/api/auth/google' })
    const c = res.cookies.find((x) => x.name === GOOGLE_NONCE_COOKIE)!
    expect(c).toMatchObject({ httpOnly: true, sameSite: 'Strict', path: '/api/auth/google' })
    expect(res.json()).toEqual({ enabled: true, clientId: CLIENT, nonce: nonceOf(c.value) })
    expect(res.headers['cache-control']).toContain('no-store')
    expect((await nonce(`${GOOGLE_NONCE_COOKIE}=${c.value}`))[1]).toBe(nonceOf(c.value))
  })
  it('沒設定 Client ID：說沒有啟用，登入回 503；帳號密碼照常', async () => {
    app = build(false)
    expect((await app.inject({ method: 'GET', url: '/api/auth/google' })).json()).toEqual({ enabled: false })
    expect((await app.inject({ method: 'POST', url: '/api/auth/google/login', payload: { credential: 'x' } })).statusCode).toBe(503)
    expect(await session('viewer1')).not.toBe('')
  })
})

describe('用 Google 登入', () => {
  it('綁定過的：建立一樣的 session，權限照帳號的', async () => {
    ids.rows.push({ userId: 1, provider: 'google', subject: 'g-1', email: null })
    const res = await gLogin()
    expect(res.statusCode).toBe(200)
    expect(res.json().user).toMatchObject({ username: 'viewer1', permissions: ['view'] })
    const s = cookieOf(res, SESSION_COOKIE)
    expect((await app.inject({ method: 'GET', url: '/auth/check', headers: { cookie: s, 'x-fgis-require': 'view' } })).statusCode).toBe(204)
    expect((await app.inject({ method: 'GET', url: '/auth/check', headers: { cookie: s, 'x-fgis-require': 'edit' } })).statusCode).toBe(403)
  })
  it('沒綁定：不能登入，即使 email 和某個帳號一樣；不建帳號、不自動綁', async () => {
    const res = await gLogin()
    expect(res.statusCode).toBe(403)
    expect(cookieOf(res, SESSION_COOKIE)).toBe('')
    expect(repo.users).toHaveLength(4)
    expect(repo.sessions).toHaveLength(0)
    expect(ids.rows).toHaveLength(0)
  })
  it('停用的帳號：和沒綁定同一句', async () => {
    const none = await gLogin()
    ids.rows.push({ userId: 4, provider: 'google', subject: 'g-1', email: null })
    const res = await gLogin()
    expect(res.statusCode).toBe(403)
    expect(res.json()).toEqual(none.json())
    expect(repo.sessions).toHaveLength(0)
  })
  it('別處拿到的 token（沒有這個瀏覽器的 nonce cookie、或 nonce 不同）不能用', async () => {
    ids.rows.push({ userId: 1, provider: 'google', subject: 'g-1', email: null })
    const [, n] = await nonce()
    const credential = idToken({ nonce: n })
    const post = (cookie: string) => app.inject({ method: 'POST', url: '/api/auth/google/login', headers: { cookie }, payload: { credential } })
    expect((await post('')).statusCode).toBe(401)
    expect((await post((await nonce())[0])).statusCode).toBe(401)
  })
  it('須改密碼的帳號：登入後照樣被擋在外面', async () => {
    ids.rows.push({ userId: 3, provider: 'google', subject: 'g-1', email: null })
    const res = await gLogin()
    expect(res.json().user.mustChangePassword).toBe(true)
    const chk = await app.inject({ method: 'GET', url: '/auth/check', headers: { cookie: cookieOf(res, SESSION_COOKIE), 'x-fgis-require': 'view' } })
    expect(chk.statusCode).toBe(403)
  })
  it('密碼鎖定中也能用 Google 登入，但不解開鎖定', async () => {
    ids.rows.push({ userId: 1, provider: 'google', subject: 'g-1', email: null })
    const until = new Date(Date.now() + 600_000)
    Object.assign(repo.users[0], { failedCount: 3, lockedUntil: until })
    expect((await gLogin()).statusCode).toBe(200)
    expect(repo.users[0]).toMatchObject({ failedCount: 3, lockedUntil: until })
  })
  it('別的網站送來的（Origin 不同）擋下', async () => {
    const res = await app.inject({ method: 'POST', url: '/api/auth/google/login', headers: { origin: 'https://evil.example', host: 'fgis.example' }, payload: { credential: 'x' } })
    expect(res.statusCode).toBe(403)
    expect(res.json().message).toContain('來源')
  })
})

describe('綁定與解除', () => {
  it('要先登入；密碼要對；綁好後能用 Google 登入，並寄信通知本人', async () => {
    const [c, n] = await nonce()
    const anon = await app.inject({ method: 'POST', url: '/api/auth/google/link', headers: { cookie: c }, payload: { credential: idToken({ nonce: n }), password: PW } })
    expect(anon.statusCode).toBe(401)
    expect((await link('viewer1', 'wrong-password')).statusCode).toBe(400)
    expect((await link('viewer1', null)).statusCode).toBe(400)
    expect(ids.rows).toHaveLength(0)
    const ok = await link('viewer1')
    expect(ok.statusCode).toBe(200)
    expect(ok.json().identities).toMatchObject([{ provider: 'google', email: 'someone@example.com' }])
    expect(ids.rows).toMatchObject([{ userId: 1, subject: 'g-1' }])
    expect((await gLogin()).json().user.username).toBe('viewer1')
    expect(mail.sent.map((m) => m.to)).toEqual(['viewer1@example.com'])
    expect(mail.sent[0].text).toContain('viewer1')
  })
  it('驗完密碼、綁定之前密碼被重設了：不綁（資料庫比對的是剛驗過的那一份雜湊）', async () => {
    const orig = AuthService.prototype.confirmPassword
    const spy = vi.spyOn(AuthService.prototype, 'confirmPassword').mockImplementation(async function (this: AuthService, id, pw) {
      const r = await orig.call(this, id, pw)
      repo.users[0]!.passwordHash = 'reset-by-owner'
      return r
    })
    onTestFinished(() => spy.mockRestore())
    expect((await link('viewer1')).statusCode).toBe(403)
    expect(ids.rows).toHaveLength(0)
  })
  it('密碼錯太多次會鎖定，之後對的也不行', async () => {
    const s = await session('viewer1')
    const [c, n] = await nonce()
    const go = (password: string) => app.inject({ method: 'POST', url: '/api/auth/google/link', headers: { cookie: `${s}; ${c}` }, payload: { credential: idToken({ nonce: n }), password } })
    for (let i = 0; i < 3; i++) expect((await go('wrong-password')).statusCode).toBe(400)
    expect((await go(PW)).statusCode).toBe(400)
    expect(ids.rows).toHaveLength(0)
  })
  it('須改密碼的帳號不能綁；別人綁過的 409', async () => {
    expect((await link('newbie')).statusCode).toBe(403)
    await link('viewer1')
    const dup = await link('viewer2')
    expect(dup.statusCode).toBe(409)
    expect(ids.rows).toHaveLength(1)
  })
  it('清單與解除只動自己的；解除後不能再用 Google 登入，並寄信', async () => {
    await link('viewer1')
    const s2 = await session('viewer2')
    expect((await app.inject({ method: 'GET', url: '/api/auth/identities', headers: { cookie: s2 } })).json()).toEqual({ identities: [], hasPassword: true })
    expect((await app.inject({ method: 'DELETE', url: '/api/auth/google/link', headers: { cookie: s2 } })).statusCode).toBe(404)
    expect((await app.inject({ method: 'DELETE', url: '/api/auth/google/link' })).statusCode).toBe(401)
    const res = await app.inject({ method: 'DELETE', url: '/api/auth/google/link', headers: { cookie: await session('viewer1') } })
    expect(res.json()).toEqual({ identities: [] })
    expect((await gLogin()).statusCode).toBe(403)
    expect(mail.sent).toHaveLength(2)
  })
  it('紀錄裡沒有 token、識別碼、Google 的 email', async () => {
    await link('viewer1', PW, { sub: 'subject-secret-1' })
    await gLogin({ aud: 'x', sub: 'subject-secret-2' })
    expect(logs).toContain('驗證失敗')
    expect(logs).not.toMatch(/subject-secret|someone@example|eyJ/)
  })
})

describe('沒有帳號的人用 Google 建立檢視者帳號（0142）', () => {
  const NEW = { sub: 'g-new', email: 'Wang.Da+x@corp.example', email_verified: true, hd: 'corp.example', name: '王大' }
  beforeEach(() => {
    ids.open = true
    ids.create = (a) => {
      repo.users.push({ id: 50, username: a.username, displayName: a.displayName, role: 'viewer', status: 'active', mustChangePassword: false, passwordHash: null,
        failedCount: 0, lockedUntil: null, email: a.emailTrusted ? a.email : null, emailPending: a.emailTrusted ? null : a.email })
      return 50
    }
  })
  /** 登入一次（拿預填）再建立：同一個 token、同一個 cookie */
  async function signup(claims: Record<string, unknown>, body: Record<string, unknown> = { username: 'wang', displayName: '王大' }) {
    const [c, n] = await nonce()
    const credential = idToken({ nonce: n, ...claims })
    const post = (url: string, payload: object) => app.inject({ method: 'POST', url, headers: { cookie: c }, payload })
    return { first: await post('/api/auth/google/login', { credential }), res: await post('/api/auth/google/signup', { credential, locale: 'en', ...body }) }
  }

  it('先回預填的內容、還沒建立；按建立後直接登入，只有檢視', async () => {
    const pre = await gLogin(NEW)
    expect(pre.statusCode).toBe(403)
    expect(pre.json().signup).toEqual({ username: 'wang.da', displayName: '王大', email: 'Wang.Da+x@corp.example' })
    expect(repo.users).toHaveLength(4)
    const { first, res } = await signup(NEW)
    expect(first.statusCode).toBe(403)
    expect(res.statusCode).toBe(201)
    expect(res.json().user).toMatchObject({ username: 'wang', permissions: ['view'], email: 'wang.da+x@corp.example' })
    expect(ids.created).toMatchObject([{ subject: 'g-new', email: 'wang.da+x@corp.example', emailTrusted: true, locale: 'en' }])
    expect(mail.sent).toHaveLength(0) // Google 能擔保的不用再寄確認信
    const s = cookieOf(res, SESSION_COOKIE)
    expect((await app.inject({ method: 'GET', url: '/auth/check', headers: { cookie: s, 'x-fgis-require': 'view' } })).statusCode).toBe(204)
    expect((await app.inject({ method: 'GET', url: '/auth/check', headers: { cookie: s, 'x-fgis-require': 'edit' } })).statusCode).toBe(403)
    expect((await gLogin(NEW)).json().user.username).toBe('wang')
  })
  it('沒開放：和沒綁定一樣，不帶預填；直接打建立的 API 也擋', async () => {
    ids.open = false
    const { first, res } = await signup(NEW)
    expect(first.json()).toEqual({ message: expect.stringContaining('不能登入') })
    expect(res.statusCode).toBe(400)
    expect(repo.users).toHaveLength(4)
  })
  it('能擔保的 email 已有帳號：說明先登入再綁定，不建立', async () => {
    ids.takenEmails = ['wang.da+x@corp.example']
    const { first, res } = await signup(NEW)
    expect([first.statusCode, res.statusCode]).toEqual([409, 409])
    expect(first.json().message).toContain('先用原本的帳號登入')
    expect(repo.users).toHaveLength(4)
  })
  it('不能擔保的 email：登入那一步不說有沒有人用；建立後寄確認信', async () => {
    ids.takenEmails = ['someone@example.com']
    expect((await gLogin({ sub: 'g-new' })).json().signup).toBeTruthy()
    ids.takenEmails = []
    const { res } = await signup({ sub: 'g-new', email: 'free@example.com', email_verified: true })
    expect(res.json()).toMatchObject({ emailSent: true, user: { email: null, emailPending: 'free@example.com' } })
    expect(ids.created[0]!.emailTrusted).toBe(false)
    expect(mail.sent.map((m) => m.to)).toEqual(['free@example.com'])
    expect(hashSessionToken(/verify=([A-Za-z0-9_-]{43})/.exec(mail.sent[0]!.text)![1]!)).toEqual(ids.created[0]!.emailTokenHash)
  })
  it('停用的帳號：同一個 Google 不能再建一個，也不提示可以建立', async () => {
    ids.rows.push({ userId: 4, provider: 'google', subject: 'g-new', email: null })
    const { first, res } = await signup(NEW)
    expect(first.json().signup).toBeUndefined()
    expect(res.statusCode).toBe(409)
    expect(repo.sessions).toHaveLength(0)
  })
  it('token 不對、名稱不合規則都不建立', async () => {
    expect((await signup({ ...NEW, aud: 'x' })).res.statusCode).toBe(401)
    expect((await signup(NEW, { username: 'A B', displayName: 'x' })).res.statusCode).toBe(400)
    expect((await signup(NEW, { username: 'wang', displayName: ' ' })).res.statusCode).toBe(400)
    expect(ids.created).toHaveLength(0)
  })
  it('沒有密碼的帳號：登入方式說明沒有密碼；改密碼時說明怎麼設', async () => {
    const s = cookieOf((await signup(NEW)).res, SESSION_COOKIE)
    expect((await app.inject({ method: 'GET', url: '/api/auth/identities', headers: { cookie: s } })).json()).toMatchObject({ hasPassword: false })
    const r = await app.inject({ method: 'POST', url: '/api/auth/password', headers: { cookie: s }, payload: { current: 'x', next: 'long-enough-pass-1' } })
    expect(r.statusCode).toBe(400)
    expect(r.json().message).toContain('忘記密碼')
  })
  it('預填的帳號名稱', () => {
    expect(suggestUsername('Wang.Da+tag@x.example')).toBe('wang.da')
    expect(suggestUsername('_ab.c@x.example')).toBe('ab.c')
    expect(suggestUsername('王@x.example')).toBe('')
    expect(suggestUsername('ab@x.example')).toBe('')
    expect(suggestUsername(`${'a'.repeat(40)}@x.example`)).toHaveLength(32)
    expect(suggestUsername(null)).toBe('')
  })
  it('紀錄裡沒有 token、識別碼、email', async () => {
    await signup({ ...NEW, sub: 'subject-secret-3' })
    expect(logs).toContain('用 Google 建立帳號')
    expect(logs).not.toMatch(/subject-secret|corp\.example|eyJ/)
  })
})
