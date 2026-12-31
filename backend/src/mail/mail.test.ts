// 系統寄信（0125；決策紀錄第 46 條）：信件樣板、寄信紀錄、email 的填寫與確認、「先填 email」的關卡、忘記密碼。
// 規則（格式、重複、期限、只能用一次、通知寄給誰）在資料庫（冒煙測試第 326～331 項）；這裡驗 API 的接法與權杖只在信裡
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword, verifyPassword } from '../auth/password.js'
import { hashSessionToken } from '../auth/tokens.js'
import { Mailer, MemoryMailLogRepo, MemoryTransport } from './mail.js'
import { MemoryAccountMailRepo } from './account.js'
import { mailLang, mailTime, renderMail, TEMPLATES, type MailKind } from './templates.js'

const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

describe('信件樣板', () => {
  it('繁中、英文兩份的種類一樣；en 開頭用英文，其他（含沒設定、日文）用繁中', () => {
    expect(Object.keys(TEMPLATES.en).sort()).toEqual(Object.keys(TEMPLATES['zh-TW']).sort())
    expect(mailLang('en')).toBe('en')
    expect(mailLang('en-US')).toBe('en')
    expect(mailLang('zh-TW')).toBe('zh-TW')
    expect(mailLang('ja')).toBe('zh-TW')
    expect(mailLang(null)).toBe('zh-TW')
  })
  it('每一種都把參數放進內文（連結、帳號名稱不會漏）', () => {
    const P: Record<MailKind, Record<string, string>> = {
      email_verify: { name: '甲', email: 'a@example.com', link: 'https://x/#verify=T' },
      application_verify: { name: '甲', username: 'ap1', link: 'https://x/#verify=T' },
      application_new: { name: '管', username: 'ap1', displayName: '申請甲', note: '論文用', link: 'https://x/admin/#users' },
      application_approved: { name: '甲', username: 'ap1', link: 'https://x/' },
      application_rejected: { name: '甲', username: 'ap1' },
      invite: { inviter: '管理者', groups: '檢視者', until: '2026/12/06 10:00', link: 'https://x/#invite=T' },
      password_reset: { name: '甲', username: 'ap1', link: 'https://x/#reset=T' },
      test: { name: '甲', at: '2026/11/29 15:00' },
      identity_linked: { name: '甲', username: 'ap1', provider: 'Google', at: '2026/12/26 15:00', link: 'https://x/' },
      identity_unlinked: { name: '甲', username: 'ap1', provider: 'Google', at: '2026/12/26 15:00', link: 'https://x/' },
    }
    for (const lang of ['zh-TW', 'en'] as const) {
      for (const [kind, params] of Object.entries(P) as [MailKind, Record<string, string>][]) {
        const m = renderMail(kind, lang, params as never)
        expect(m.subject, `${lang} ${kind}`).toMatch(/^\[fGIS\] /)
        for (const v of Object.values(params)) expect(m.text, `${lang} ${kind} 少了 ${v}`).toContain(v)
      }
    }
  })
  it('時間用台灣時間（UTC 16:30 是台灣隔天 00:30）', () => {
    expect(mailTime(new Date('2026-12-05T16:30:00Z'), 'zh-TW')).toContain('2026/12/06')
    expect(mailTime(new Date('2026-12-05T16:30:00Z'), 'en')).toMatch(/06\/12\/2026.*Taiwan/)
  })
})

describe('寄信紀錄與狀態', () => {
  it('成功、失敗都記；失敗時狀態留著最後的錯誤；沒設定時不寄但也記', async () => {
    const t = new MemoryTransport()
    const log = new MemoryMailLogRepo()
    const m = new Mailer(t, log, { linkOrigin: 'https://map.example', from: 'me@example.com' })
    expect(await m.send('test', 'a@example.com', null, { name: '甲', at: 'now' }, 3)).toEqual({ ok: true })
    t.failWith = '535 5.7.8 Username and Password not accepted\nmore lines'
    expect(await m.send('test', 'a@example.com', null, { name: '甲', at: 'now' }, 3)).toEqual({ ok: false, error: '535 5.7.8 Username and Password not accepted' })
    expect(log.rows.map((r) => [r.kind, r.refId, r.ok])).toEqual([['test', 3, false], ['test', 3, true]])
    expect(m.getStatus()).toMatchObject({ enabled: true, from: 'me@example.com', lastError: expect.stringContaining('535') })
    expect(m.getStatus().lastOkAt).not.toBeNull()

    const off = new Mailer(null, log, { linkOrigin: 'https://map.example', from: null })
    expect(off.enabled).toBe(false)
    expect((await off.send('test', 'a@example.com', null, { name: '甲', at: 'now' })).ok).toBe(false)
    expect(log.rows[0]).toMatchObject({ ok: false, error: expect.stringContaining('還沒設定') })
  })
  it('紀錄寫不進資料庫也不讓寄信失敗', async () => {
    const errors: string[] = []
    const m = new Mailer(new MemoryTransport(), { add: async () => { throw new Error('db down') }, list: async () => [] },
      { linkOrigin: 'https://map.example', from: 'me@example.com', onError: (_k, e) => errors.push(e) })
    expect(await m.send('test', 'a@example.com', null, { name: '甲', at: 'now' })).toEqual({ ok: true })
    expect(errors[0]).toContain('db down')
  })
})

// ---------------------------------------------------------------- API
let app: FastifyInstance
let repo: MemoryAuthRepo
let acct: MemoryAccountMailRepo
let mail: MemoryTransport
let mailLog: MemoryMailLogRepo
const tokenIn = (text: string, key: string) => new RegExp(`#${key}=([A-Za-z0-9_-]{43})`).exec(text)?.[1] ?? ''

beforeEach(() => {
  repo = new MemoryAuthRepo()
  acct = new MemoryAccountMailRepo()
  const add = (id: number, username: string, role: 'viewer' | 'admin', extra: Partial<Parameters<typeof repo.users.push>[0]> = {}) => {
    repo.users.push({ id, username, displayName: username, role, status: 'active', mustChangePassword: false, passwordHash: pwHash, failedCount: 0, lockedUntil: null, ...extra })
    acct.users.set(id, { username, displayName: username, email: (extra.email as string | null | undefined) ?? null, locale: null, admin: role === 'admin' })
  }
  add(1, 'viewer1', 'viewer', { email: 'viewer1@example.com' })
  add(2, 'noemail', 'viewer', { mustSetEmail: true })
  add(3, 'admin1', 'admin', { email: 'admin1@example.com' })
  mail = new MemoryTransport()
  mailLog = new MemoryMailLogRepo()
  app = buildApp({
    auth: new AuthService(repo, { sessionTtlMs: 3600_000 }),
    search: { search: async () => [] },
    mailer: new Mailer(mail, mailLog, { linkOrigin: 'https://map.example', from: 'me@example.com' }),
    accountMail: acct,
    cookieSecure: false,
    allowedOrigins: ['http://fgis.example'],
  })
})

async function cookie(username: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } })
  const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
  return `${SESSION_COOKIE}=${c.value}`
}

describe('先填 email 的關卡', () => {
  it('還沒填：/auth/check 回 403（原因 must_set_email），其他 API 說要先填；/api/auth/me 照常回、帶 mustSetEmail', async () => {
    const c = await cookie('noemail')
    const chk = await app.inject({ method: 'GET', url: '/auth/check', headers: { cookie: c, 'x-fgis-require': 'view' } })
    expect(chk.statusCode).toBe(403)
    expect(chk.headers['x-fgis-reason']).toBe('must_set_email')
    const me = await app.inject({ method: 'GET', url: '/api/auth/me', headers: { cookie: c } })
    expect(me.json().user).toMatchObject({ username: 'noemail', mustSetEmail: true, email: null })
    // 填了 email 的照常通過
    const ok = await app.inject({ method: 'GET', url: '/auth/check', headers: { cookie: await cookie('viewer1'), 'x-fgis-require': 'view' } })
    expect(ok.statusCode).toBe(204)
  })
})

describe('填或改 email、確認連結', () => {
  it('要登入；格式不對 400；寄確認信到新的 email（權杖只在信裡），點了才生效、只能用一次', async () => {
    expect((await app.inject({ method: 'POST', url: '/api/auth/email', payload: { email: 'a@example.com' } })).statusCode).toBe(401)
    const c = await cookie('noemail')
    expect((await app.inject({ method: 'POST', url: '/api/auth/email', payload: { email: 'nope' }, headers: { cookie: c } })).statusCode).toBe(400)
    const res = await app.inject({ method: 'POST', url: '/api/auth/email', payload: { email: ' NoEmail@Example.com ' }, headers: { cookie: c } })
    expect(res.statusCode).toBe(202)
    expect(res.json()).toMatchObject({ sent: true, message: expect.stringContaining('noemail@example.com') })
    expect(mail.sent[0].to).toBe('noemail@example.com')
    const token = tokenIn(mail.sent[0].text, 'verify')
    expect(acct.tokens[0].hash.equals(hashSessionToken(token))).toBe(true)
    expect(acct.users.get(2)!.email).toBeNull()

    const v = await app.inject({ method: 'POST', url: '/api/auth/email/verify', payload: { token } })
    expect(v.statusCode).toBe(200)
    expect(v.json()).toMatchObject({ purpose: 'user_email', message: expect.stringContaining('noemail@example.com') })
    expect(acct.users.get(2)!.email).toBe('noemail@example.com')
    expect((await app.inject({ method: 'POST', url: '/api/auth/email/verify', payload: { token } })).statusCode).toBe(404)
    expect((await app.inject({ method: 'POST', url: '/api/auth/email/verify', payload: { token: 'x' } })).statusCode).toBe(404)
  })
  it('別的帳號用過的 email：409 照轉；寄不出去：照樣記下（關卡解除）、回應說明', async () => {
    const c = await cookie('noemail')
    const dup = await app.inject({ method: 'POST', url: '/api/auth/email', payload: { email: 'viewer1@example.com' }, headers: { cookie: c } })
    expect(dup.statusCode).toBe(409)
    mail.failWith = 'connect ETIMEDOUT'
    const res = await app.inject({ method: 'POST', url: '/api/auth/email', payload: { email: 'noemail@example.com' }, headers: { cookie: c } })
    expect(res.statusCode).toBe(202)
    expect(res.json()).toMatchObject({ sent: false, message: expect.stringContaining('ETIMEDOUT') })
    expect(acct.tokens).toHaveLength(1)
  })
  it('申請的確認連結：通知寄給系統管理者（在背景）、連到後台的帳號分頁', async () => {
    acct.applications.set(11, { username: 'ap1', displayName: '申請甲', note: '論文用', email: 'ap1@example.com', locale: null, verified: false })
    acct.tokens.push({ purpose: 'application', hash: hashSessionToken('t'.repeat(43)), applicationId: 11, used: false, expiresAt: new Date(Date.now() + 3600_000) })
    const v = await app.inject({ method: 'POST', url: '/api/auth/email/verify', payload: { token: 't'.repeat(43) } })
    expect(v.json()).toMatchObject({ purpose: 'application', message: expect.stringContaining('送給管理者') })
    await new Promise((r) => setTimeout(r, 20))
    expect(mail.sent.map((m) => m.to)).toEqual(['admin1@example.com'])
    expect(mail.sent[0].text).toContain('ap1')
    expect(mail.sent[0].text).toContain('論文用')
    expect(mail.sent[0].text).toContain('https://map.example/admin/#users')
    expect(mailLog.rows[0]).toMatchObject({ kind: 'application_new', refId: 11, ok: true })
  })
})

describe('忘記密碼', () => {
  it('有沒有這個帳號都回同一個 202；有的才寄（背景）；用連結設新密碼後全部登出、舊密碼不能用', async () => {
    const a = await app.inject({ method: 'POST', url: '/api/auth/password-reset', payload: { who: 'nobody' } })
    const b = await app.inject({ method: 'POST', url: '/api/auth/password-reset', payload: { who: 'Viewer1@Example.com' } })
    expect(a.statusCode).toBe(202)
    expect(b.statusCode).toBe(202)
    expect(a.json()).toEqual(b.json())
    expect((await app.inject({ method: 'POST', url: '/api/auth/password-reset', payload: { who: '' } })).statusCode).toBe(400)
    await new Promise((r) => setTimeout(r, 20))
    expect(mail.sent.map((m) => m.to)).toEqual(['viewer1@example.com'])
    const token = tokenIn(mail.sent[0].text, 'reset')

    const chk = await app.inject({ method: 'POST', url: '/api/auth/password-reset/check', payload: { token } })
    expect(chk.json()).toMatchObject({ username: 'viewer1' })
    // 密碼規則照改密碼的（不能含帳號名稱）
    const weak = await app.inject({ method: 'POST', url: '/api/auth/password-reset/confirm', payload: { token, password: 'xx-viewer1-xx' } })
    expect(weak.statusCode).toBe(400)
    const ok = await app.inject({ method: 'POST', url: '/api/auth/password-reset/confirm', payload: { token, password: 'a-new-password-9' } })
    expect(ok.statusCode).toBe(204)
    expect(await verifyPassword(acct.passwords.get(1)!, 'a-new-password-9')).toBe(true)
    expect((await app.inject({ method: 'POST', url: '/api/auth/password-reset/confirm', payload: { token, password: 'a-new-password-9' } })).statusCode).toBe(404)
    expect((await app.inject({ method: 'POST', url: '/api/auth/password-reset/check', payload: { token: 'x' } })).statusCode).toBe(404)
  })
})

describe('後台：寄信的狀態、測試信', () => {
  it('只有進階管理者；看得到設定與紀錄；測試信寄到自己確認過的 email', async () => {
    expect((await app.inject({ method: 'GET', url: '/api/admin/mail' })).statusCode).toBe(401)
    expect((await app.inject({ method: 'GET', url: '/api/admin/mail', headers: { cookie: await cookie('viewer1') } })).statusCode).toBe(403)
    const c = await cookie('admin1')
    const t = await app.inject({ method: 'POST', url: '/api/admin/mail/test', headers: { cookie: c } })
    expect(t.statusCode).toBe(200)
    expect(mail.sent[0].to).toBe('admin1@example.com')
    const s = await app.inject({ method: 'GET', url: '/api/admin/mail', headers: { cookie: c } })
    expect(s.json()).toMatchObject({ enabled: true, from: 'me@example.com', linkOrigin: 'https://map.example', log: [{ kind: 'test', ok: true }] })
    mail.failWith = '550 no such user: someone@example.net'
    const f = await app.inject({ method: 'POST', url: '/api/admin/mail/test', headers: { cookie: c } })
    expect(f.statusCode).toBe(502)
    expect(f.json().message).toContain('550')
    // 後台看得到原因；/api/health 訪客也讀得到：只有時間，沒有寄件地址、也沒有錯誤原文（可能帶收件人的地址）
    const s2 = await app.inject({ method: 'GET', url: '/api/admin/mail', headers: { cookie: c } })
    expect(s2.json()).toMatchObject({ from: 'me@example.com', lastError: '550 no such user: someone@example.net' })
    const h = await app.inject({ method: 'GET', url: '/api/health' })
    expect(h.json().mail).toEqual({ enabled: true, lastOkAt: expect.any(String), lastErrorAt: expect.any(String) })
    expect(h.body).not.toContain('@')
    // 寄件帳號的密碼不會出現在任何回應
    expect(JSON.stringify(s.json()) + JSON.stringify(h.json())).not.toMatch(/password/i)
  })
})
