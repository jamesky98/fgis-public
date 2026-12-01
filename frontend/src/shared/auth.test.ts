import { describe, expect, it } from 'vitest'
import { accountLabel, can, canQuery, createAuthApi, safeNext, splitHashToken, splitInviteHash, type User } from './auth'

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

describe('safeNext（登入後回到的頁面，防開放重導向）', () => {
  it('站內路徑可以', () => {
    expect(safeNext('/edit/')).toBe('/edit/')
    expect(safeNext('/admin/?x=1')).toBe('/admin/?x=1')
  })
  it('外部網址、協定相對網址、反斜線、換行一律不行', () => {
    for (const bad of ['//evil.example', 'https://evil.example', '/\\evil.example', 'evil', '', null, undefined, '/edit/\r\nX: y']) {
      expect(safeNext(bad as string), String(bad)).toBeNull()
    }
  })
})

describe('canQuery', () => {
  const u: User = { username: 'v', displayName: 'v', permissions: ['view'], groups: [{ code: 'viewer', name: '檢視者', nameEn: 'Viewer' }], mustChangePassword: false }
  it('有檢視權限且改過臨時密碼才能查', () => {
    expect(canQuery(null)).toBe(false)
    expect(canQuery(u)).toBe(true)
    expect(canQuery({ ...u, mustChangePassword: true })).toBe(false)
    // 還沒填 email（0125）：後端也擋，畫面先說要填
    expect(canQuery({ ...u, mustSetEmail: true })).toBe(false)
    expect(canQuery({ ...u, mustSetEmail: false, emailPending: 'v@example.com' })).toBe(true)
    // 登入了但沒有任何群組（沒有權限）：跟訪客一樣不能查
    expect(canQuery({ ...u, permissions: [], groups: [] })).toBe(false)
  })
  it('權限照後端給的（已展開），不在前端另推', () => {
    expect(can(u, 'view')).toBe(true)
    expect(can(u, 'view_r')).toBe(false)
    expect(can({ ...u, permissions: ['edit_r'] }, 'edit')).toBe(false)
    expect(can(null, 'view')).toBe(false)
  })
  it('身分顯示群組名稱；沒有群組時說明', () => {
    expect(accountLabel({ ...u, groups: [{ code: 'a', name: '甲', nameEn: null }, { code: 'b', name: '乙', nameEn: null }] })).toBe('甲、乙')
    expect(accountLabel({ ...u, groups: [] })).not.toBe('')
  })
})

describe('createAuthApi', () => {
  it('me：401 是「沒登入」，不是錯誤；不用快取', async () => {
    let init: RequestInit | undefined
    const api = createAuthApi(async (_u, i) => ((init = i), json(401, { message: '尚未登入' })))
    await expect(api.me()).resolves.toBeNull()
    expect(init?.cache).toBe('no-store')
    expect(init?.credentials).toBe('same-origin')
  })

  it('login：失敗時丟出後端的訊息（不自己編造「帳號不存在」之類的說法）', async () => {
    const api = createAuthApi(async () => json(401, { message: '帳號或密碼不正確；連續失敗多次時請稍候 15 分鐘再試' }))
    await expect(api.login('a', 'b')).rejects.toThrow('帳號或密碼不正確')
  })

  it('login：成功回使用者；以 JSON POST 帳密', async () => {
    let body = ''
    const api = createAuthApi(async (_u, i) => {
      body = String(i?.body)
      return json(200, { user: { username: 'a', displayName: 'A', role: 'viewer', mustChangePassword: true } })
    })
    const u = await api.login('a', 'pw')
    expect(u.mustChangePassword).toBe(true)
    expect(JSON.parse(body)).toEqual({ username: 'a', password: 'pw' })
  })

  it('changePassword：400 時丟出後端的說明', async () => {
    const api = createAuthApi(async () => json(400, { message: '密碼至少 10 個字元' }))
    await expect(api.changePassword('x', 'y')).rejects.toThrow('密碼至少 10 個字元')
  })
})

describe('splitInviteHash（邀請連結 /#invite=…，0124）', () => {
  const T = 'A'.repeat(20) + '_-' + 'b'.repeat(21) // 43 個 base64url 字元
  it('取出權杖、拿掉它；地圖畫面的 hash 照留（放前面、放後面都一樣）', () => {
    expect(splitInviteHash(`#invite=${T}`)).toEqual({ token: T, rest: '' })
    expect(splitInviteHash(`#invite=${T}&map=15/24.1/120.6`)).toEqual({ token: T, rest: '#map=15/24.1/120.6' })
    expect(splitInviteHash(`#map=15/24.1/120.6&invite=${T}`)).toEqual({ token: T, rest: '#map=15/24.1/120.6' })
  })
  it('沒有權杖、長度不對、多了字元：不當成邀請，hash 不動', () => {
    expect(splitInviteHash('#map=15/24.1/120.6')).toEqual({ token: null, rest: '#map=15/24.1/120.6' })
    expect(splitInviteHash(`#invite=${T.slice(1)}`)).toEqual({ token: null, rest: `#invite=${T.slice(1)}` })
    expect(splitInviteHash(`#invite=${T}x`)).toEqual({ token: null, rest: `#invite=${T}x` })
    expect(splitInviteHash('')).toEqual({ token: null, rest: '' })
  })
})

describe('splitHashToken（信裡的連結 /#verify=…、/#reset=…，0125）', () => {
  const T = 'A'.repeat(42) + '_'
  it('只取指定的那一種，其他留在 hash', () => {
    expect(splitHashToken(`#verify=${T}&map=15/24.1/120.6`, 'verify')).toEqual({ token: T, rest: '#map=15/24.1/120.6' })
    expect(splitHashToken(`#reset=${T}`, 'reset')).toEqual({ token: T, rest: '' })
    expect(splitHashToken(`#reset=${T}`, 'verify')).toEqual({ token: null, rest: `#reset=${T}` })
    expect(splitHashToken(`#invite=${T}`, 'invite')).toEqual(splitInviteHash(`#invite=${T}`))
  })
})

describe('createAuthApi：email 與忘記密碼（0125）', () => {
  it('申請、用邀請送出介面語言；填 email 回寄出了沒有；後端的訊息照轉', async () => {
    const calls: { url: string; body: Record<string, unknown> }[] = []
    const api = createAuthApi(async (u, i) => {
      calls.push({ url: String(u), body: JSON.parse(String(i?.body ?? '{}')) })
      if (String(u) === '/api/auth/email') return json(202, { sent: false, message: '已記下 a@example.com，但確認信寄不出去（x）；可以稍後從帳號選單重寄' })
      if (String(u) === '/api/auth/password-reset') return json(202, { message: '如果有這個帳號、而且 email 確認過，重設密碼的信已經寄出；請在 1 小時內點信裡的連結' })
      if (String(u) === '/api/auth/invite/accept') return json(201, { user: null, emailSent: true })
      return json(202, { message: 'ok' })
    })
    await api.apply({ username: 'a', displayName: 'a', password: 'p', email: 'a@example.com', note: 'n' })
    expect(calls[0].body).toMatchObject({ email: 'a@example.com', locale: expect.any(String) })
    expect(await api.inviteAccept('t', { username: 'a', displayName: 'a', password: 'p', email: 'a@example.com' })).toEqual({ user: null, emailSent: true })
    expect(calls[1].body).toMatchObject({ token: 't', email: 'a@example.com', locale: expect.any(String) })
    expect(await api.setEmail('a@example.com')).toMatchObject({ sent: false, message: expect.stringContaining('a@example.com') })
    expect(await api.forgotPassword('a')).toContain('1 小時')
  })
  it('連結失效：丟出後端的說明', async () => {
    const api = createAuthApi(async () => json(404, { message: '這個重設密碼的連結已經失效（過期或用過）' }))
    await expect(api.resetCheck('t')).rejects.toThrow('已經失效')
    await expect(api.verifyEmail('t')).rejects.toThrow('已經失效')
  })
})
