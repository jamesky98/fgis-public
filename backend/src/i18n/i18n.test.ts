// 介面的語言檔（0108；決策紀錄第 40 條「修改」）：內容的檢查、檢核、初始內容、API（權限、上傳照樣存但回傳問題、下載的順序）。
// 資料庫換成記憶體版；格式的 CHECK、版本號、繁中英文不能刪由冒煙測試第 280～282 項驗
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword } from '../auth/password.js'
import type { LegacyRole as Role } from '../auth/roles.js'
import {
  checkLanguage, I18nError, isProblem, namesEtag, paramsOf, parseMessages, seedBaseLanguages, seedMessages,
  parseChangeQuery, type Catalog, type I18nNames, type I18nRepo, type MessageChangeQuery, type LanguageRow, type Messages,
} from './i18n.js'

const CATALOG: Catalog = {
  rev: 'abc1234',
  keys: {
    'browse.title': { params: [], zh: '地標圖徵地圖', en: 'Landmark map' },
    'browse.zoom': { params: ['z'], zh: '縮放 {z}', en: 'Zoom {z}' },
    'common.close': { params: [], zh: '關閉', en: 'Close' },
  },
}

describe('內容與檢核', () => {
  it('參數：去重、排序', () => {
    expect(paramsOf('{b} 與 {a}，再一次 {b}')).toEqual(['a', 'b'])
    expect(paramsOf('沒有參數 {1}')).toEqual([])
  })

  it('parseMessages：格式對的照收（en 可省）；索引不分段、不是物件、多的欄位、不是字串、太長擋', () => {
    expect(parseMessages({ 'a.b': { text: 'x', en: 'y' }, 'a.c': { text: '' } })).toEqual({ 'a.b': { text: 'x', en: 'y' }, 'a.c': { text: '' } })
    const bad = [
      parseMessages([]), parseMessages({ title: { text: 'x' } }), parseMessages({ 'a.b': 'x' }),
      parseMessages({ 'a.b': { text: 'x', note: 1 } }), parseMessages({ 'a.b': { text: 3 } }), parseMessages({ 'a.b': { text: 'x', en: 3 } }),
      parseMessages({ 'a.b': { text: 'x'.repeat(2001) } }),
    ]
    expect(bad.every(isProblem)).toBe(true)
    expect(bad.map((b) => (b as { error: string }).error)).toEqual([
      '語言檔的內容要是「索引: {text: 譯文, en: 英文對照}」',
      '索引「title」的寫法不對：英文字母開頭、以點分段（如 browse.title）',
      '「a.b」要寫成 text（譯文）與 en（英文對照）兩項',
      '「a.b」只能有 text、en 兩項（多了 note）',
      '「a.b」的 text 要是文字（沒翻就留空字串）',
      '「a.b」的 en 要是文字',
      '「a.b」太長（上限 2,000 字）',
    ])
  })

  it('checkLanguage：缺的（含空字串）、多的、參數不符、英文對照過時；英文本身不比英文對照', () => {
    const ja: Messages = {
      'browse.title': { text: '地図', en: 'Map' },          // 英文改過了（現在是 Landmark map）
      'browse.zoom': { text: 'ズーム {zoom}', en: 'Zoom {z}' }, // 參數名稱不同
      'common.close': { text: '' },                           // 沒翻
      'old.key': { text: '古い' },                            // 程式沒用到
    }
    const enRef = { 'browse.title': 'Landmark map', 'browse.zoom': 'Zoom {z}', 'common.close': 'Close' }
    expect(checkLanguage('ja', ja, CATALOG, enRef)).toEqual({
      total: 3, translated: 2, missing: ['common.close'], extra: ['old.key'], params: ['browse.zoom'], staleEn: ['browse.title'],
    })
    // 英文：en 欄位不比
    expect(checkLanguage('en', { 'browse.title': { text: 'Map', en: 'x' } }, CATALOG, enRef).staleEn).toEqual([])
    // 全部都對
    expect(checkLanguage('zh-TW', seedMessages('zh-TW', CATALOG), CATALOG, enRef)).toEqual({
      total: 3, translated: 3, missing: [], extra: [], params: [], staleEn: [],
    })
  })

  it('初始內容：繁中帶英文對照、英文只有譯文', () => {
    expect(seedMessages('zh-TW', CATALOG)['browse.zoom']).toEqual({ text: '縮放 {z}', en: 'Zoom {z}' })
    expect(seedMessages('en', CATALOG)['browse.zoom']).toEqual({ text: 'Zoom {z}' })
  })
})

// ---------------------------------------------------------------- API

class MemoryI18nRepo implements I18nRepo {
  rows: LanguageRow[] = []
  locales: Record<string, string | null> = {}
  calls: string[] = []
  private row(code: string) {
    const r = this.rows.find((x) => x.code === code)
    if (!r) throw new I18nError(`沒有這個語言：${code}`, 404)
    return r
  }
  async languages() {
    return this.rows.map((r) => ({ code: r.code, nameEn: r.nameEn, nameNative: r.nameNative }))
  }
  async messages(code: string) {
    const r = this.rows.find((x) => x.code === code)
    if (!r) return null
    return { messages: Object.fromEntries(Object.entries(r.messages).filter(([, v]) => v.text !== '').map(([k, v]) => [k, v.text])), etag: `${code}:${r.version}` }
  }
  async setUserLocale(username: string, locale: string | null) { this.locales[username] = locale }
  nameMap: I18nNames = { types: { LMK: 'Landmarks' }, statuses: { active: 'In use' }, layers: {}, attrs: { '7': 'Floors' }, codeLists: {},
    codeItems: { structure: { RC: 'Reinforced concrete' } }, towns: { '66000010': 'Central District' }, villages: {} }
  async names() { return { names: this.nameMap, etag: namesEtag(this.nameMap) } }
  changeQueries: { code: string; query: MessageChangeQuery }[] = []
  async changes(code: string, query: MessageChangeQuery) {
    this.changeQueries.push({ code, query })
    return { items: [], total: 0, actors: ['admin1'] }
  }
  async changeCounts(_code: string, version: number) { return { added: version, changed: 2, removed: 0 } }
  async adminLanguages() { return this.rows }
  async add(actor: string, code: string, nameEn: string, nameNative: string) {
    if (this.rows.some((r) => r.code === code)) throw new I18nError(`已經有「${code}」這個語言`, 409)
    this.calls.push(`add ${actor} ${code}`)
    this.rows.push({ code, nameEn, nameNative, messages: {}, fileName: null, uploadedAt: null, uploadedBy: null, version: 1, updatedAt: '2026-11-23T00:00:00Z', updatedBy: actor })
  }
  async rename(_actor: string, code: string, nameEn: string, nameNative: string, version: number) {
    const r = this.row(code)
    if (r.version !== version) throw new I18nError('已被其他人修改', 409)
    Object.assign(r, { nameEn, nameNative, version: r.version + 1 })
  }
  async upload(actor: string, code: string, fileName: string, messages: Messages, version: number) {
    const r = this.row(code)
    if (r.version !== version) throw new I18nError('已被其他人修改', 409)
    this.calls.push(`upload ${actor} ${code} ${fileName}`)
    Object.assign(r, { messages, fileName, uploadedBy: actor, version: r.version + 1 })
    return r.version
  }
  async remove(_actor: string, code: string) {
    if (code === 'zh-TW' || code === 'en') throw new I18nError('不能刪除', 400)
    this.row(code)
    this.rows = this.rows.filter((r) => r.code !== code)
  }
  async seed(code: string, nameEn: string, nameNative: string, messages: Messages) {
    if (this.rows.some((r) => r.code === code)) return false
    this.rows.push({ code, nameEn, nameNative, messages, fileName: 'catalog.json', uploadedAt: null, uploadedBy: null, version: 1, updatedAt: '2026-11-23T00:00:00Z', updatedBy: null })
    return true
  }
}

const ORIGIN = 'https://fgis.example.com'
const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})
let users: MemoryAuthRepo
let i18n: MemoryI18nRepo
let catalog: Catalog | null
let app: FastifyInstance
function addUser(id: number, username: string, role: Role) {
  users.users.push({ id, username, displayName: username, role, status: 'active', mustChangePassword: false, passwordHash: pwHash, failedCount: 0, lockedUntil: null })
}
beforeEach(() => {
  users = new MemoryAuthRepo()
  i18n = new MemoryI18nRepo()
  catalog = CATALOG
  const auth = new AuthService(users, { now: () => new Date('2099-01-01T00:00:00Z'), sessionTtlMs: 3600_000, maxFailures: 5, lockMs: 60_000 })
  app = buildApp({ auth, search: { search: async () => [] }, i18n, i18nCatalog: async () => catalog, cookieSecure: true, allowedOrigins: [ORIGIN] })
  addUser(1, 'viewer1', 'viewer')
  addUser(3, 'admin1', 'admin')
})
async function cookieFor(username: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } })
  return `${SESSION_COOKIE}=${res.cookies.find((x) => x.name === SESSION_COOKIE)!.value}`
}
const go = (method: string, url: string, cookie?: string, payload?: unknown) =>
  app.inject({ method: method as 'GET', url, payload: payload as object, headers: cookie ? { cookie } : {} })

describe('語言 API', () => {
  it('語言清單：繁中、英文還沒有就依索引目錄補建；譯文只送有翻的，帶版本標記、沒變回 304', async () => {
    const res = await go('GET', '/api/i18n/languages')
    expect(res.json().languages.map((l: { code: string }) => l.code)).toEqual(['zh-TW', 'en'])
    const m = await go('GET', '/api/i18n/messages/en')
    expect(m.json()).toEqual({ code: 'en', messages: { 'browse.title': 'Landmark map', 'browse.zoom': 'Zoom {z}', 'common.close': 'Close' } })
    const again = await app.inject({ method: 'GET', url: '/api/i18n/messages/en', headers: { 'if-none-match': m.headers.etag as string } })
    expect(again.statusCode).toBe(304)
    expect((await go('GET', '/api/i18n/messages/ja')).statusCode).toBe(404)
    expect((await go('GET', '/api/i18n/messages/..%2Fx')).statusCode).toBe(400)
  })

  it('資料庫裡名稱的英文：訪客可讀、帶版本標記，沒變回 304，內容改了標記跟著變', async () => {
    const r = await go('GET', '/api/i18n/names')
    expect(r.statusCode).toBe(200)
    expect(r.json().towns).toEqual({ '66000010': 'Central District' })
    expect(r.json().codeItems.structure.RC).toBe('Reinforced concrete')
    const tag = r.headers.etag as string
    expect((await app.inject({ method: 'GET', url: '/api/i18n/names', headers: { 'if-none-match': tag } })).statusCode).toBe(304)
    i18n.nameMap = { ...i18n.nameMap, statuses: { active: 'Active' } }
    const r2 = await app.inject({ method: 'GET', url: '/api/i18n/names', headers: { 'if-none-match': tag } })
    expect(r2.statusCode).toBe(200)
    expect(r2.headers.etag).not.toBe(tag)
  })

  it('已經有的繁中不會被索引目錄覆蓋', async () => {
    await i18n.seed('zh-TW', 'Chinese (Traditional)', '繁體中文', { 'browse.title': { text: '管理者改過的' } })
    expect(await seedBaseLanguages(i18n, async () => catalog)).toEqual(['en'])
    expect(i18n.rows.find((r) => r.code === 'zh-TW')!.messages).toEqual({ 'browse.title': { text: '管理者改過的' } })
  })

  it('帳號記住語言：登入才能設；null＝依瀏覽器；寫法錯 400；/api/auth/me 帶回 locale', async () => {
    expect((await go('PUT', '/api/auth/locale', undefined, { locale: 'en' })).statusCode).toBe(401)
    const c = await cookieFor('viewer1')
    expect((await go('PUT', '/api/auth/locale', c, { locale: 'en' })).statusCode).toBe(204)
    expect(i18n.locales.viewer1).toBe('en')
    expect((await go('PUT', '/api/auth/locale', c, { locale: null })).statusCode).toBe(204)
    expect(i18n.locales.viewer1).toBeNull()
    expect((await go('PUT', '/api/auth/locale', c, { locale: 'English' })).statusCode).toBe(400)
    expect((await go('GET', '/api/auth/me', c)).json().user.locale).toBeNull()
  })

  it('後台只有管理者', async () => {
    const v = await cookieFor('viewer1')
    for (const [m, u] of [['GET', '/api/admin/languages'], ['POST', '/api/admin/languages'], ['PUT', '/api/admin/languages/ja/file'],
      ['GET', '/api/admin/languages/ja/file'], ['DELETE', '/api/admin/languages/ja'], ['GET', '/api/admin/languages/ja/changes']]) {
      expect((await go(m, u)).statusCode).toBe(401)
      expect((await go(m, u, v, {})).statusCode).toBe(403)
    }
  })

  it('新增、上傳（檢核沒過照樣存、回傳問題）、表格的檢核、下載的順序、刪除', async () => {
    const c = await cookieFor('admin1')
    await go('GET', '/api/i18n/languages')   // 建立繁中、英文
    expect((await go('POST', '/api/admin/languages', c, { code: 'ja', nameEn: 'Japanese', nameNative: '日本語' })).statusCode).toBe(201)
    expect((await go('POST', '/api/admin/languages', c, { code: 'JA', nameEn: 'x', nameNative: 'y' })).statusCode).toBe(400)
    expect((await go('POST', '/api/admin/languages', c, { code: 'ko', nameEn: ' ', nameNative: '한국어' })).json().message).toBe('英文語言名稱要填（1～60 字）')
    expect((await go('POST', '/api/admin/languages', c, { code: 'ja', nameEn: 'Japanese', nameNative: '日本語' })).statusCode).toBe(409)
    const up = await go('PUT', '/api/admin/languages/ja/file', c, {
      fileName: 'ja.yaml', version: 1,
      messages: { 'browse.title': { text: '地図', en: 'Landmark map' }, 'browse.zoom': { text: 'ズーム', en: 'Zoom {z}' }, 'old.key': { text: '古い' } },
    })
    expect(up.statusCode).toBe(200)
    expect(up.json()).toEqual({ version: 2, counts: { added: 2, changed: 2, removed: 0 }, report: { total: 3, translated: 2, missing: ['common.close'], extra: ['old.key'], params: ['browse.zoom'], staleEn: [] } })
    expect(i18n.calls).toContain('upload admin1 ja ja.yaml')
    // 舊版本、格式錯、一個索引都對不上：擋
    expect((await go('PUT', '/api/admin/languages/ja/file', c, { version: 1, messages: { 'browse.title': { text: 'x' } } })).statusCode).toBe(409)
    expect((await go('PUT', '/api/admin/languages/ja/file', c, { version: 2, messages: { 'browse.title': 'x' } })).statusCode).toBe(400)
    const none = await go('PUT', '/api/admin/languages/ja/file', c, { version: 2, messages: { 'other.app': { text: 'x' } } })
    expect([none.statusCode, none.json().message]).toEqual([400, '語言檔裡沒有一個索引是程式用到的：請確認是不是這個系統的語言檔（索引如 browse.title）'])
    // 表格：每一種語言的檢核
    const list = (await go('GET', '/api/admin/languages', c)).json()
    expect(list.catalog).toEqual({ rev: 'abc1234', total: 3 })
    expect(list.languages.map((l: { code: string; base: boolean; keys: number; report: { translated: number } }) => [l.code, l.base, l.keys, l.report.translated]))
      .toEqual([['zh-TW', true, 3, 3], ['en', true, 3, 3], ['ja', false, 3, 2]])
    expect(list.languages[0].messages).toBeUndefined()
    // 下載：程式的索引依目錄順序（沒翻的留空、en 是英文的譯文），後面接多的
    const dl = (await go('GET', '/api/admin/languages/ja/file', c)).json()
    expect(dl.entries).toEqual([
      { key: 'browse.title', text: '地図', en: 'Landmark map' },
      { key: 'browse.zoom', text: 'ズーム', en: 'Zoom {z}' },
      { key: 'common.close', text: '', en: 'Close' },
      { key: 'old.key', text: '古い', en: '', extra: true },
    ])
    expect((await go('GET', '/api/admin/languages/en/file', c)).json().entries[0]).toEqual({ key: 'browse.title', text: 'Landmark map' })
    // 名詞變更紀錄（0110）：篩選條件照傳、頁數換成位移；條件不對 400
    const ch = await go('GET', '/api/admin/languages/ja/changes?q=%20%E5%9C%B0%E5%9B%B3%20&by=admin1&page=3', c)
    expect([ch.statusCode, ch.json().actors]).toEqual([200, ['admin1']])
    expect(i18n.changeQueries.at(-1)).toEqual({ code: 'ja', query: { q: '地図', by: 'admin1', limit: 50, offset: 100 } })
    await go('GET', '/api/admin/languages/ja/changes', c)
    expect(i18n.changeQueries.at(-1)!.query).toEqual({ q: '', by: '', limit: 50, offset: 0 })
    expect((await go('GET', '/api/admin/languages/ja/changes?page=0', c)).statusCode).toBe(400)
    expect((await go('GET', `/api/admin/languages/ja/changes?q=${'x'.repeat(101)}`, c)).statusCode).toBe(400)
    expect((await go('GET', '/api/admin/languages/..%2Fx/changes', c)).statusCode).toBe(400)
    // 刪除
    expect((await go('DELETE', '/api/admin/languages/en', c)).statusCode).toBe(400)
    expect((await go('DELETE', '/api/admin/languages/ja', c)).statusCode).toBe(204)
    expect((await go('DELETE', '/api/admin/languages/ja', c)).statusCode).toBe(404)
  })

  it('改了英文：其他語言的英文對照標成過時', async () => {
    const c = await cookieFor('admin1')
    await go('GET', '/api/i18n/languages')
    const en = await go('PUT', '/api/admin/languages/en/file', c, {
      version: 1, messages: { 'browse.title': { text: 'Landmark Feature Map' }, 'browse.zoom': { text: 'Zoom {z}' }, 'common.close': { text: 'Close' } },
    })
    expect(en.json().report.staleEn).toEqual([])
    const zh = (await go('GET', '/api/admin/languages', c)).json().languages[0]
    expect(zh.report.staleEn).toEqual(['browse.title'])
  })

  it('讀不到索引目錄：檢核標成 null、照樣能上傳', async () => {
    const c = await cookieFor('admin1')
    catalog = null
    await i18n.seed('zh-TW', 'Chinese (Traditional)', '繁體中文', {})
    const up = await go('PUT', '/api/admin/languages/zh-TW/file', c, { version: 1, messages: { 'x.y': { text: '甲' } } })
    expect(up.json()).toEqual({ version: 2, counts: { added: 2, changed: 2, removed: 0 }, report: null })
    expect((await go('GET', '/api/admin/languages', c)).json()).toMatchObject({ catalog: null, languages: [{ code: 'zh-TW', report: null }] })
  })
})
