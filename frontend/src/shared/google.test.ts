// Google 登入的前端（0141；決策紀錄第 50 條）：送給後端的內容。按鈕與載入 Google 程式的測試在套件 @jamesky98/google-login-vue
import { describe, expect, it } from 'vitest'
import { createAuthApi, GoogleSignupNeeded } from './auth'

const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

describe('Google 登入', () => {
  it('googleConfig：沒啟用、舊後端是 null；其他錯誤要丟出來，不當成沒啟用', async () => {
    const at = (r: Response) => createAuthApi(async () => r).googleConfig()
    await expect(at(json(200, { enabled: true, clientId: 'c', nonce: 'n' }))).resolves.toEqual({ clientId: 'c', nonce: 'n' })
    await expect(at(json(200, { enabled: false }))).resolves.toBeNull()
    await expect(at(json(404, {}))).resolves.toBeNull()
    await expect(at(json(500, { message: '壞了' }))).rejects.toThrow('壞了')
  })
  it('沒有帳號：後端帶預填的內容時丟 GoogleSignupNeeded，沒帶時是一般的錯誤（0142）', async () => {
    const signup = { username: 'wang', displayName: '王', email: 'a@example.com' }
    const at = (body: unknown) => createAuthApi(async () => json(403, body)).googleLogin('tok').catch((e: unknown) => e)
    const e = await at({ message: '沒有帳號', signup })
    expect(e).toBeInstanceOf(GoogleSignupNeeded)
    expect((e as GoogleSignupNeeded).signup).toEqual(signup)
    const no = await at({ message: '不能登入' })
    expect(no).not.toBeInstanceOf(GoogleSignupNeeded)
    expect((no as Error).message).toBe('不能登入')
  })
  it('建立帳號：同一個 token 與填的名稱、介面語言一起送（0142）', async () => {
    let sent: unknown
    const api = createAuthApi(async (u, i) => {
      sent = [String(u), JSON.parse(String(i?.body))]
      return json(201, { user: { username: 'wang' } })
    })
    expect((await api.googleSignup('tok', { username: 'wang', displayName: '王' }))?.username).toBe('wang')
    expect(sent).toEqual(['/api/auth/google/signup', { credential: 'tok', username: 'wang', displayName: '王', locale: expect.any(String) }])
  })
  it('登入、綁定、解除送對的方法與內容', async () => {
    const calls: [string, string, unknown][] = []
    const api = createAuthApi(async (u, i) => {
      calls.push([String(u), i?.method ?? 'GET', i?.body ? JSON.parse(String(i.body)) : null])
      return json(200, { user: { username: 'a' }, identities: [] })
    })
    expect((await api.googleLogin('tok')).username).toBe('a')
    await api.linkGoogle('tok', 'pw')
    await api.unlinkGoogle()
    expect(calls).toEqual([
      ['/api/auth/google/login', 'POST', { credential: 'tok' }],
      ['/api/auth/google/link', 'POST', { credential: 'tok', password: 'pw' }],
      ['/api/auth/google/link', 'DELETE', null],
    ])
  })
})
