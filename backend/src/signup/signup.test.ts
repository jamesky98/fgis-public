// 使用者自己申請帳號、邀請連結的 API（0124；決策紀錄第 45 條）：輸入檢查、權限、權杖只存雜湊、資料庫擋下的照轉、
// 申請中登入的訊息、用邀請後直接登入。開關、上限、名稱重複、邀請能不能用的規則在資料庫（冒煙測試第 321～325 項）。
// 0125（決策紀錄第 46 條）：申請、用邀請都要 email；申請先寄確認信（寄不出去就收回）；核准、拒絕、邀請寄信
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, LOGIN_FAILED_MESSAGE, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword, verifyPassword } from '../auth/password.js'
import { hashSessionToken } from '../auth/tokens.js'
import { parseApplication, parseInviteInput, parseToken, SignupError, type SignupRepo } from './signup.js'
import { Mailer, MemoryMailLogRepo, MemoryTransport } from '../mail/mail.js'

const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

let app: FastifyInstance
let repo: MemoryAuthRepo
let applied: { username: string; displayName: string; note: string; email: string; locale: string | null; hash: string; tokenHash: Buffer }[]
let created: { actor: string; tokenHash: Buffer; groups: number[]; note: string | null }[]
let redeemed: { tokenHash: Buffer; username: string; email: string; hash: string; emailTokenHash: Buffer; locale: string | null }[]
let approved: { actor: string; id: number }[]
let dropped: number[]
let mailed: number[]
let fail: unknown
let open: boolean
let mail: MemoryTransport
let mailLog: MemoryMailLogRepo
/** 信裡的連結 → 權杖 */
const tokenIn = (text: string, key: string) => new RegExp(`#${key}=([A-Za-z0-9_-]{43})`).exec(text)?.[1] ?? ''

beforeEach(() => {
  applied = []
  created = []
  redeemed = []
  approved = []
  dropped = []
  mailed = []
  fail = undefined
  open = true
  mail = new MemoryTransport()
  mailLog = new MemoryMailLogRepo()
  repo = new MemoryAuthRepo()
  const add = (id: number, username: string, role: 'viewer' | 'editor' | 'admin') =>
    repo.users.push({ id, username, displayName: username, role, status: 'active', mustChangePassword: false, passwordHash: pwHash, failedCount: 0, lockedUntil: null })
  add(1, 'viewer1', 'viewer')
  add(2, 'editor1', 'editor')
  add(3, 'admin1', 'admin')
  const signup: SignupRepo = {
    isOpen: async () => open,
    apply: async (a, hash, tokenHash) => {
      if (fail) throw fail
      applied.push({ ...a, hash, tokenHash })
      return 11
    },
    dropUnverified: async (id) => {
      dropped.push(id)
    },
    list: async () => ({ applications: [{ id: 7, username: 'ap1', displayName: '申請甲', note: '測試', email: 'ap1@example.com', appliedAt: '2026-11-29T01:00:00.000Z' }], pendingMax: 20, open }),
    approve: async (actor, id) => {
      if (fail) throw fail
      approved.push({ actor, id })
      return { userId: 99, username: 'ap1', displayName: '申請甲', email: 'ap1@example.com', locale: 'en' }
    },
    reject: async () => {
      if (fail) throw fail
      return { username: 'ap1', displayName: '申請甲', email: 'ap1@example.com', locale: null }
    },
    inviteMailed: async (_actor, id) => {
      mailed.push(id)
    },
    createInvite: async (actor, tokenHash, groups, note) => {
      created.push({ actor, tokenHash, groups, note })
      return { id: 5, expiresAt: '2026-12-06T01:00:00.000Z' }
    },
    listInvites: async () => [],
    revokeInvite: async () => {
      if (fail) throw fail
    },
    checkInvite: async (tokenHash) =>
      created.some((c) => c.tokenHash.equals(tokenHash)) ? { expiresAt: '2026-12-06T01:00:00.000Z', groups: [{ code: 'editor', name: '編輯者', nameEn: 'Editor' }] } : null,
    redeemInvite: async (tokenHash, u, hash, emailTokenHash, locale) => {
      if (fail) throw fail
      redeemed.push({ tokenHash, username: u.username, email: u.email, hash, emailTokenHash, locale })
      // 資料庫建好帳號：接著的登入要找得到
      repo.users.push({ id: 50, username: u.username, displayName: u.displayName, role: 'editor', status: 'active', mustChangePassword: false, passwordHash: hash, failedCount: 0, lockedUntil: null })
      return 50
    },
  }
  app = buildApp({
    auth: new AuthService(repo, { sessionTtlMs: 3600_000 }),
    search: { search: async () => [] },
    signup,
    mailer: new Mailer(mail, mailLog, { linkOrigin: 'https://map.example', from: 'me@example.com' }),
    cookieSecure: false,
    allowedOrigins: ['http://fgis.example'],
  })
})

async function cookie(username: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } })
  const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
  return `${SESSION_COOKIE}=${c.value}`
}
const APPLY = { username: ' New.User ', displayName: ' 新使用者 ', password: 'a-long-password-1', note: ' 測試單位 ', email: ' New.User@Example.COM ', locale: 'en' }

describe('輸入檢查', () => {
  it('申請：帳號名稱轉小寫、去空白；顯示名稱、說明要填；密碼照改密碼的規則', () => {
    expect(parseApplication(APPLY)).toEqual({
      username: 'new.user', displayName: '新使用者', password: 'a-long-password-1', note: '測試單位', email: 'new.user@example.com', locale: 'en',
    })
    expect(parseApplication({ ...APPLY, email: 'no-at-sign' })).toEqual({ error: expect.stringContaining('有效的 email') })
    expect(parseApplication({ ...APPLY, email: undefined })).toEqual({ error: expect.stringContaining('有效的 email') })
    expect(parseApplication({ ...APPLY, locale: 'x<script>' })).toMatchObject({ locale: null })
    expect(parseApplication({ ...APPLY, username: 'ab' })).toEqual({ error: expect.stringContaining('3～32') })
    expect(parseApplication({ ...APPLY, displayName: ' ' })).toEqual({ error: expect.stringContaining('顯示名稱') })
    expect(parseApplication({ ...APPLY, displayName: '字'.repeat(51) })).toEqual({ error: expect.stringContaining('50') })
    expect(parseApplication({ ...APPLY, note: '' })).toEqual({ error: expect.stringContaining('申請說明') })
    expect(parseApplication({ ...APPLY, note: '字'.repeat(201) })).toEqual({ error: expect.stringContaining('200') })
    expect(parseApplication({ ...APPLY, password: 'short' })).toEqual({ error: expect.stringContaining('10') })
    expect(parseApplication({ ...APPLY, password: 'xx-new.user-xx' })).toEqual({ error: expect.stringContaining('帳號名稱') })
  })
  it('邀請：至少一個群組、去掉重複；備註可省略', () => {
    expect(parseInviteInput({ groups: [2, 2, 3] })).toEqual({ groups: [2, 3], note: null, email: null, locale: null })
    expect(parseInviteInput({ groups: [2], note: ' 給王小明 ' })).toEqual({ groups: [2], note: '給王小明', email: null, locale: null })
    // 0125：email 選填（寄邀請信），填了要合格式
    expect(parseInviteInput({ groups: [2], email: ' Wang@Example.com ', locale: 'zh-TW' })).toMatchObject({ email: 'wang@example.com', locale: 'zh-TW' })
    expect(parseInviteInput({ groups: [2], email: '' })).toMatchObject({ email: null })
    expect(parseInviteInput({ groups: [2], email: 'wang' })).toEqual({ error: expect.stringContaining('有效的 email') })
    expect(parseInviteInput({ groups: [] })).toEqual({ error: expect.stringContaining('至少') })
    expect(parseInviteInput({ groups: ['2'] })).toEqual({ error: expect.stringContaining('至少') })
    expect(parseInviteInput({ groups: [2], note: 3 })).toEqual({ error: expect.stringContaining('文字') })
  })
  it('權杖：43 個 base64url 字元', () => {
    expect(parseToken('a'.repeat(43))).toBe('a'.repeat(43))
    expect(parseToken('a'.repeat(42))).toBeNull()
    expect(parseToken('a'.repeat(42) + '/')).toBeNull()
    expect(parseToken(undefined)).toBeNull()
  })
})

describe('公開申請', () => {
  it('開關照資料庫回；申請時存的是雜湊（不是密碼本身），寄確認信到申請的 email（權杖只在信裡），回 202', async () => {
    expect((await app.inject({ method: 'GET', url: '/api/auth/signup' })).json()).toEqual({ open: true })
    const res = await app.inject({ method: 'POST', url: '/api/auth/signup', payload: APPLY })
    expect(res.statusCode).toBe(202)
    expect(res.json().message).toContain('new.user@example.com')
    expect(applied).toHaveLength(1)
    expect(applied[0]).toMatchObject({ username: 'new.user', displayName: '新使用者', note: '測試單位', email: 'new.user@example.com', locale: 'en' })
    expect(applied[0].hash).not.toContain('a-long-password-1')
    expect(await verifyPassword(applied[0].hash, 'a-long-password-1')).toBe(true)
    // 確認信：英文（申請時的介面語言）、連結用 MAIL_LINK_ORIGIN、權杖的雜湊就是資料庫存的那個
    expect(mail.sent).toHaveLength(1)
    expect(mail.sent[0].to).toBe('new.user@example.com')
    expect(mail.sent[0].subject).toContain('Confirm your account application')
    expect(mail.sent[0].text).toContain('https://map.example/#verify=')
    expect(hashSessionToken(tokenIn(mail.sent[0].text, 'verify')).equals(applied[0].tokenHash)).toBe(true)
    expect(mailLog.rows[0]).toMatchObject({ kind: 'application_verify', refId: 11, ok: true })
    expect(dropped).toEqual([])
  })
  it('確認信寄不出去：收回這件申請、回 502；寄信紀錄記失敗', async () => {
    mail.failWith = '535 5.7.8 Username and Password not accepted'
    const res = await app.inject({ method: 'POST', url: '/api/auth/signup', payload: APPLY })
    expect(res.statusCode).toBe(502)
    expect(dropped).toEqual([11])
    expect(mailLog.rows[0]).toMatchObject({ kind: 'application_verify', ok: false, error: expect.stringContaining('535') })
  })
  it('輸入不對 400、不送資料庫', async () => {
    const res = await app.inject({ method: 'POST', url: '/api/auth/signup', payload: { ...APPLY, password: 'short' } })
    expect(res.statusCode).toBe(400)
    expect(applied).toHaveLength(0)
  })
  it('資料庫擋下的照轉：關閉、滿了 400；名稱重複 409', async () => {
    fail = new SignupError('目前沒有開放申請帳號', 400)
    let res = await app.inject({ method: 'POST', url: '/api/auth/signup', payload: APPLY })
    expect(res.statusCode).toBe(400)
    expect(res.json().message).toBe('目前沒有開放申請帳號')
    fail = new SignupError('這個帳號名稱已有人使用', 409)
    res = await app.inject({ method: 'POST', url: '/api/auth/signup', payload: APPLY })
    expect(res.statusCode).toBe(409)
  })
  it('申請中、密碼對：告訴他要等核准（email 還沒確認的叫他先去收信）；密碼錯：同一般的登入失敗訊息', async () => {
    repo.pendingApplications.set('ap1', pwHash)
    let res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'ap1', password: PW } })
    expect(res.statusCode).toBe(403)
    expect(res.json().message).toContain('尚待管理者核准')
    repo.unverifiedApplications.add('ap1')
    res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'ap1', password: PW } })
    expect(res.statusCode).toBe(403)
    expect(res.json().message).toContain('確認連結')
    repo.unverifiedApplications.delete('ap1')
    res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'ap1', password: 'wrong-password-123' } })
    expect(res.statusCode).toBe(401)
    expect(res.json().message).toBe(LOGIN_FAILED_MESSAGE)
    res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'nobody', password: PW } })
    expect(res.statusCode).toBe(401)
  })
})

describe('後台：核准、拒絕、邀請', () => {
  it('只有進階管理者：訪客 401、編輯者 403', async () => {
    expect((await app.inject({ method: 'GET', url: '/api/admin/signups' })).statusCode).toBe(401)
    for (const [method, url] of [['GET', '/api/admin/signups'], ['POST', '/api/admin/signups/7/approve'], ['DELETE', '/api/admin/signups/7'],
      ['GET', '/api/admin/invites'], ['POST', '/api/admin/invites'], ['DELETE', '/api/admin/invites/5']] as const) {
      const res = await app.inject({ method, url, payload: method === 'POST' ? { groups: [1] } : undefined, headers: { cookie: await cookie('editor1') } })
      expect(res.statusCode, `${method} ${url}`).toBe(403)
    }
    expect(approved).toHaveLength(0)
    expect(created).toHaveLength(0)
  })
  it('核准：操作者是登入的管理者、寄信通知申請者（申請時的語言）；拒絕也寄；找不到 404 照轉', async () => {
    const c = await cookie('admin1')
    let res = await app.inject({ method: 'POST', url: '/api/admin/signups/7/approve', headers: { cookie: c } })
    expect(res.statusCode).toBe(200)
    expect(res.json()).toEqual({ userId: 99, mailed: true, mailError: null })
    expect(approved).toEqual([{ actor: 'admin1', id: 7 }])
    expect(res.headers['cache-control']).toBe('no-store')
    expect(mail.sent[0]).toMatchObject({ to: 'ap1@example.com', subject: expect.stringContaining('approved') })
    res = await app.inject({ method: 'DELETE', url: '/api/admin/signups/7', headers: { cookie: c } })
    expect(res.statusCode).toBe(200)
    expect(mail.sent[1]).toMatchObject({ to: 'ap1@example.com', subject: expect.stringContaining('沒有通過') })
    // 寄不出去不影響核准，回應說明
    mail.failWith = 'connect ETIMEDOUT'
    res = await app.inject({ method: 'POST', url: '/api/admin/signups/7/approve', headers: { cookie: c } })
    expect(res.json()).toMatchObject({ userId: 99, mailed: false, mailError: 'connect ETIMEDOUT' })
    mail.failWith = null
    fail = new SignupError('找不到這件申請（可能已經處理過）', 404)
    res = await app.inject({ method: 'POST', url: '/api/admin/signups/7/approve', headers: { cookie: c } })
    expect(res.statusCode).toBe(404)
    res = await app.inject({ method: 'DELETE', url: '/api/admin/signups/7', headers: { cookie: c } })
    expect(res.statusCode).toBe(404)
  })
  it('產生邀請：權杖只在回應出現一次，資料庫存的是它的雜湊', async () => {
    const res = await app.inject({ method: 'POST', url: '/api/admin/invites', payload: { groups: [2], note: '給王小明' }, headers: { cookie: await cookie('admin1') } })
    expect(res.statusCode).toBe(201)
    const body = res.json()
    expect(body).toMatchObject({ id: 5, expiresAt: '2026-12-06T01:00:00.000Z' })
    expect(parseToken(body.token)).toBe(body.token)
    expect(created[0]).toMatchObject({ actor: 'admin1', groups: [2], note: '給王小明' })
    expect(created[0].tokenHash.equals(hashSessionToken(body.token))).toBe(true)
    expect(res.headers['cache-control']).toBe('no-store')
    expect(body.mail).toBeNull()
    expect(mail.sent).toHaveLength(0)
  })
  it('填了 email 就寄邀請信：連結是同一個權杖、群組名稱照信的語言；寄出只記時間', async () => {
    const res = await app.inject({ method: 'POST', url: '/api/admin/invites', payload: { groups: [2], email: 'Wang@Example.com', locale: 'en' },
      headers: { cookie: await cookie('admin1') } })
    expect(res.statusCode).toBe(201)
    const body = res.json()
    expect(body.mail).toEqual({ sent: true, error: null })
    expect(mail.sent[0].to).toBe('wang@example.com')
    expect(mail.sent[0].text).toContain('Editor')
    expect(tokenIn(mail.sent[0].text, 'invite')).toBe(body.token)
    expect(mailed).toEqual([5])
    // 寄不出去：回應說明，不記寄出
    mail.failWith = '550 no such user'
    const r2 = await app.inject({ method: 'POST', url: '/api/admin/invites', payload: { groups: [2], email: 'x@example.com' }, headers: { cookie: await cookie('admin1') } })
    expect(r2.json().mail).toEqual({ sent: false, error: '550 no such user' })
    expect(mailed).toEqual([5])
  })
})

describe('沒有設定寄信', () => {
  it('公開申請當成沒開放；送出 503', async () => {
    const noMail = buildApp({
      auth: new AuthService(repo, { sessionTtlMs: 3600_000 }),
      search: { search: async () => [] },
      signup: { isOpen: async () => true } as unknown as SignupRepo,
      mailer: new Mailer(null, mailLog, { linkOrigin: 'https://map.example', from: null }),
      cookieSecure: false,
      allowedOrigins: ['http://fgis.example'],
    })
    expect((await noMail.inject({ method: 'GET', url: '/api/auth/signup' })).json()).toEqual({ open: false })
    expect((await noMail.inject({ method: 'POST', url: '/api/auth/signup', payload: APPLY })).statusCode).toBe(503)
  })
})

describe('用邀請連結', () => {
  async function invite() {
    const res = await app.inject({ method: 'POST', url: '/api/admin/invites', payload: { groups: [2] }, headers: { cookie: await cookie('admin1') } })
    return res.json().token as string
  }
  it('查：能用回到期與群組；權杖不對 404', async () => {
    const token = await invite()
    let res = await app.inject({ method: 'POST', url: '/api/auth/invite/check', payload: { token } })
    expect(res.statusCode).toBe(200)
    expect(res.json().groups[0].code).toBe('editor')
    res = await app.inject({ method: 'POST', url: '/api/auth/invite/check', payload: { token: 'b'.repeat(43) } })
    expect(res.statusCode).toBe(404)
    res = await app.inject({ method: 'POST', url: '/api/auth/invite/check', payload: { token: 'x' } })
    expect(res.statusCode).toBe(404)
  })
  it('用：建好帳號就登入（帶 session）；送的是權杖的雜湊', async () => {
    const token = await invite()
    const res = await app.inject({ method: 'POST', url: '/api/auth/invite/accept',
      payload: { token, username: 'Invited1', displayName: '受邀者', password: 'a-long-password-2', email: 'Invited1@Example.com' } })
    expect(res.statusCode).toBe(201)
    expect(res.json().user.username).toBe('invited1')
    expect(res.json().emailSent).toBe(true)
    expect(res.cookies.some((x) => x.name === SESSION_COOKIE)).toBe(true)
    expect(redeemed[0].tokenHash.equals(hashSessionToken(token))).toBe(true)
    expect(redeemed[0]).toMatchObject({ username: 'invited1', email: 'invited1@example.com' })
    // email 的確認信：權杖的雜湊就是同一個交易記下的那個
    expect(mail.sent[0].to).toBe('invited1@example.com')
    expect(hashSessionToken(tokenIn(mail.sent[0].text, 'verify')).equals(redeemed[0].emailTokenHash)).toBe(true)
    // 沒送介面語言：帳號不記（NULL）
    expect(redeemed[0].locale).toBeNull()
  })
  it('介面語言記進帳號（0126）：英文介面建的帳號是 en、確認信是英文；不合格式的當沒給', async () => {
    let token = await invite()
    await app.inject({ method: 'POST', url: '/api/auth/invite/accept',
      payload: { token, username: 'invited5', displayName: '受邀者', password: 'a-long-password-2', email: 'invited5@example.com', locale: 'en' } })
    expect(redeemed[0].locale).toBe('en')
    expect(mail.sent[0].subject).toMatch(/^\[fGIS\] Confirm/)
    token = await invite()
    await app.inject({ method: 'POST', url: '/api/auth/invite/accept',
      payload: { token, username: 'invited6', displayName: '受邀者', password: 'a-long-password-2', email: 'invited6@example.com', locale: 'EN; drop' } })
    expect(redeemed[1].locale).toBeNull()
  })
  it('沒填 email：400、不建帳號', async () => {
    const token = await invite()
    const res = await app.inject({ method: 'POST', url: '/api/auth/invite/accept',
      payload: { token, username: 'invited3', displayName: '受邀者', password: 'a-long-password-2' } })
    expect(res.statusCode).toBe(400)
    expect(redeemed).toHaveLength(0)
  })
  it('資料庫說失效：照轉、沒有 session', async () => {
    const token = await invite()
    fail = new SignupError('這個邀請連結已經失效（過期、用過或作廢）', 400)
    const res = await app.inject({ method: 'POST', url: '/api/auth/invite/accept',
      payload: { token, username: 'invited2', displayName: '受邀者', password: 'a-long-password-2', email: 'invited2@example.com' } })
    expect(res.statusCode).toBe(400)
    expect(res.json().message).toContain('已經失效')
    expect(res.cookies.some((x) => x.name === SESSION_COOKIE)).toBe(false)
  })
})
