// 審查流程 R2（0137）：編輯交易的包裝送進資料庫的語句、參數的文字形式、審查 API 的權限。
// 重播與核可的規則在資料庫（冒煙測試第 354～357 項），這裡只驗後端有沒有照順序呼叫、記下的東西對不對。
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type pg from 'pg'
import type { FastifyInstance } from 'fastify'
import { DIFF_MAX_FEATURES, editTx, opLabel, pgParam, previewDraft, readDraft, reviewDiff, type ReviewRepo } from './review.js'
import { EditError } from '../edit/edit.js'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword } from '../auth/password.js'
import { Mailer, MemoryMailLogRepo, MemoryTransport } from '../mail/mail.js'

type Batch = { id: number; status: string } | null

type Load = { how: string; seq?: number; error?: string }
/** loads：每次 edit.review_load 依序回什麼（最後一個重複用）；failOn／failCode：碰到這段 SQL 就丟錯 */
function fakePool(on: boolean, batch: Batch, opts: { failOn?: string; failCode?: string; loads?: Load[]; differs?: number } = {}) {
  const sqls: { sql: string; params: unknown[] }[] = []
  const held = { n: 0, released: 0 }   // 借出還沒還的連線數、還過幾次
  const loads = [...(opts.loads ?? [{ how: 'cache' }])]
  const client = {
    async query(sql: string, params: unknown[] = []) {
      sqls.push({ sql, params })
      if (opts.failOn && sql.includes(opts.failOn)) throw Object.assign(new Error('這筆資料已被其他人修改'), { code: opts.failCode ?? 'P0001' })
      if (sql.includes('core.review_on()') && /review_(mine|lock)\(/.test(sql)) return { rows: [{ on, m: on ? batch : null }] }
      if (sql.includes('review_load')) return { rows: [{ j: loads.length > 1 ? loads.shift() : loads[0] }] }
      if (sql.includes('review_rebuild')) return { rows: [{ j: { how: 'cache', differs: opts.differs ?? 0 } }] }
      if (sql.includes('review_end_op')) return { rows: [{ e: END }] }
      if (sql.includes('INSERT INTO edit.feature')) return { rows: [{ id: 77 }] }
      return { rows: [] }
    },
    release() { held.n--; held.released++ },
  }
  return { pool: { connect: async () => { held.n++; return client } } as unknown as pg.Pool, sqls, held, list: () => sqls.map((s) => s.sql) }
}
const END = { ids: [['feature', 77]], features: [77], sensitive: false, rows: [{ t: 'feature', k: ['77'], b: null, r: '(77)' }], unsaved: [], base: '2|1/0144' }

const write = (c: pg.PoolClient) =>
  c.query(`INSERT INTO edit.feature (name, type_code) VALUES ($1, $2) RETURNING id`, ['甲$1', 'STR.BLD']).then((r) => Number(r.rows[0].id))

describe('editTx：每一條路都歸還連線，而且只還一次', () => {
  // 2026-12-29：開關關著時提交後直接 return、沒有歸還，存檔 10 次連線池就用光，登入與編輯全部卡住
  const run = async (on: boolean, batch: Batch, failOn?: string) => {
    const { pool, held } = fakePool(on, batch, { failOn })
    await editTx(pool, 'ed', write).catch(() => undefined)
    return held
  }
  it.each([
    ['開關關著、成功', false, null, undefined],
    ['開關關著、執行失敗', false, null, 'INSERT INTO edit.feature'],
    ['開關打開、成功', true, null, undefined],
    ['開關打開、執行失敗', true, null, 'INSERT INTO edit.feature'],
    ['開關打開、記操作失敗', true, null, 'review_save_op'],
    ['套草稿失敗', true, { id: 5, status: 'draft' }, 'review_load'],
    ['已經送審', true, { id: 5, status: 'submitted' }, undefined],
  ] as [string, boolean, Batch, string | undefined][])('%s', async (_n, on, batch, failOn) => {
    expect(await run(on, batch, failOn)).toEqual({ n: 0, released: 1 })
  })
})

describe('editTx：開關關著照舊提交', () => {
  it('不記操作、最後 COMMIT', async () => {
    const { pool, list } = fakePool(false, null)
    expect(await editTx(pool, 'ed', write)).toBe(77)
    const s = list()
    expect(s.at(-1)).toBe('COMMIT')
    expect(s.some((x) => /review_(begin_op|save_op|load|replay|rebuild)|SAVEPOINT/.test(x))).toBe(false)
  })
})

describe('editTx：開關打開時記成待審的操作', () => {
  it('一個交易：鎖 → 存檔點 → 套草稿 → 記 → 延後的檢查 → 退回存檔點 → 操作與草稿一起存 → 提交', async () => {
    const { pool, sqls, list } = fakePool(true, { id: 5, status: 'draft' })
    expect(await editTx(pool, 'ed', write)).toBe(77)   // 回傳值照樣是執行結果（新編號與核可後一樣）
    const s = list()
    const order = ['BEGIN', 'core.set_actor', 'review_lock()', 'SAVEPOINT review_edit', 'review_load', 'review_begin_op', 'INSERT INTO edit.feature',
      'SET CONSTRAINTS core.t95_integrity IMMEDIATE', 'review_end_op', 'ROLLBACK TO SAVEPOINT review_edit', 'review_save_op', 'COMMIT']
    expect(s).toHaveLength(order.length)
    order.forEach((k, i) => expect(s[i]).toContain(k))
    expect(sqls[4].params).toEqual([5])
    // 記下的語句：只有 fn 裡的，參數照送給資料庫的文字形式；end_op 的結果原封不動交給 save_op
    const [label, stmts, end] = sqls[10].params as [string, string, string]
    expect(label).toBe('INSERT edit.feature')
    expect(JSON.parse(stmts)).toEqual([{ sql: `INSERT INTO edit.feature (name, type_code) VALUES ($1, $2) RETURNING id`, params: ['甲$1', 'STR.BLD'] }])
    expect(JSON.parse(end)).toEqual(END)
  })
  it('還沒有批次：不套草稿，照樣退回存檔點再記', async () => {
    const f = fakePool(true, null)
    await editTx(f.pool, 'ed', write)
    const s = f.list()
    expect(s.some((x) => x.includes('review_load'))).toBe(false)
    expect(s.indexOf('ROLLBACK TO SAVEPOINT review_edit')).toBeGreaterThan(s.findIndex((x) => x.includes('INSERT INTO edit.feature')))
    expect(s.at(-2)).toContain('review_save_op')
  })
  it('存好的草稿過期：全部退回 → 另一個交易重建並提交 → 重新來過', async () => {
    const { pool, sqls, list } = fakePool(true, { id: 5, status: 'draft' }, { loads: [{ how: 'stale' }, { how: 'cache' }] })
    expect(await editTx(pool, 'ed', write)).toBe(77)
    const s = list()
    const i = s.findIndex((x) => x.includes('review_rebuild'))
    expect(s.slice(i - 3, i + 3)).toEqual(['ROLLBACK', 'BEGIN', 'SELECT core.set_actor($1)', s[i], 'COMMIT', 'BEGIN'])
    expect(sqls[i].params).toEqual([5])
    expect(s.filter((x) => x.includes('review_lock()'))).toHaveLength(2)
    expect(s.filter((x) => x.includes('INSERT INTO edit.feature'))).toHaveLength(1)   // 編輯只執行一次
    expect(s.some((x) => x.includes('review_replay'))).toBe(false)
  })
  it('一直過期：重建兩次就不再等，這一次整批重做', async () => {
    const { pool, list } = fakePool(true, { id: 5, status: 'draft' }, { loads: [{ how: 'stale' }] })
    expect(await editTx(pool, 'ed', write)).toBe(77)
    const s = list()
    expect(s.filter((x) => x.includes('review_rebuild'))).toHaveLength(2)
    expect(s.findIndex((x) => x.includes('review_replay'))).toBeLessThan(s.findIndex((x) => x.includes('INSERT INTO edit.feature')))
    expect(s.filter((x) => x.includes('review_replay'))).toHaveLength(1)
  })
  it('草稿和目前的資料衝突：擋下（409、說第幾次），不執行', async () => {
    const { pool, list } = fakePool(true, { id: 5, status: 'draft' }, { loads: [{ how: 'conflict', seq: 6, error: '這筆資料已被其他人修改' }] })
    await expect(editTx(pool, 'ed', write)).rejects.toMatchObject({ status: 409, message: '第 6 次修改和目前的資料衝突：這筆資料已被其他人修改' })
    expect(list().some((x) => x.includes('INSERT INTO edit.feature'))).toBe(false)
    expect(list().at(-1)).toBe('ROLLBACK')
  })
  it('審查流程擋的不受各處自訂的錯誤轉換影響；編輯本身的錯誤照自訂的轉', async () => {
    const mine = new Error('自訂')
    const toError = (e: unknown) => (e instanceof EditError ? e : mine)
    const tab = fakePool(true, null, { failOn: 'review_save_op', failCode: '23514' })
    await expect(editTx(tab.pool, 'ed', write, { toError })).rejects.toMatchObject({ status: 409 })
    const own = fakePool(true, null, { failOn: 'INSERT INTO edit.feature' })
    await expect(editTx(own.pool, 'ed', write, { toError })).rejects.toBe(mine)
  })
  it('理由（屬性的修改）記成第一條語句，核可時一起重播', async () => {
    const { pool, sqls } = fakePool(true, null)
    await editTx(pool, 'ed', write, { reason: '編輯：修改屬性' })
    const add = sqls.find((x) => x.sql.includes('review_save_op'))!
    const stmts = JSON.parse(add.params[1] as string) as { sql: string; params: string[] }[]
    expect(stmts[0]).toEqual({ sql: `SELECT set_config('fgis.reason', $1, true)`, params: ['編輯：修改屬性'] })
    expect(stmts).toHaveLength(2)
  })
  it('已送審：擋下（409），不執行', async () => {
    const { pool, list } = fakePool(true, { id: 5, status: 'submitted' })
    await expect(editTx(pool, 'ed', write)).rejects.toMatchObject({ status: 409 })
    expect(list().some((x) => x.includes('INSERT INTO edit.feature') || x.includes('review_load'))).toBe(false)
    expect(list().at(-1)).toBe('ROLLBACK')
  })
  it('執行失敗：照舊回原因、不記', async () => {
    const { pool, list } = fakePool(true, null, { failOn: 'INSERT INTO edit.feature' })
    await expect(editTx(pool, 'ed', write)).rejects.toBeInstanceOf(EditError)
    expect(list().some((x) => x.includes('review_save_op'))).toBe(false)
  })
})

describe('readDraft：讀自己的草稿', () => {
  const read = async (opts: Parameters<typeof fakePool>[2], batch: Batch = { id: 9, status: 'returned' }) => {
    const { pool, list } = fakePool(true, batch, opts)
    const c = await pool.connect()
    const p = readDraft(c, 'ed', (cc) => cc.query('SELECT name FROM edit.feature WHERE id = $1', [1]))
    return { p, list }
  }
  const at = (s: string[], k: string) => s.findIndex((x) => x.includes(k))
  it('套上存好的草稿、讀完退回；不整批重做', async () => {
    const { p, list } = await read({})
    await p
    const s = list()
    expect(at(s, 'review_load')).toBeGreaterThan(at(s, 'core.set_actor'))
    expect(at(s, 'SELECT name')).toBeGreaterThan(at(s, 'review_load'))
    expect(at(s, 'review_replay')).toBe(-1)
    expect(at(s, 'review_lock')).toBe(-1)   // 沒有草稿的人讀圖層不必排隊：鎖由 review_load 拿
    expect(s.at(-1)).toBe('ROLLBACK')
    expect(s).not.toContain('COMMIT')
  })
  it('已送審的照樣看得到自己的草稿', async () => {
    const { p, list } = await read({}, { id: 9, status: 'submitted' })
    await p
    expect(at(list(), 'review_load')).toBeGreaterThan(-1)
  })
  it('不能存的批次：整批重做', async () => {
    const { p, list } = await read({ loads: [{ how: 'replay' }] })
    await p
    expect(at(list(), 'review_replay($1)')).toBeGreaterThan(at(list(), 'review_load'))
    expect(at(list(), 'review_replay($1)')).toBeLessThan(at(list(), 'SELECT name'))
  })
  it.each([
    ['資料庫說衝突', { loads: [{ how: 'conflict', seq: 2, error: 'x' }] }],
    ['重做失敗', { loads: [{ how: 'replay' }], failOn: 'review_replay' }],
    ['剛核可或放棄', { loads: [{ how: 'closed' }] }],
  ] as [string, Parameters<typeof fakePool>[2]][])('%s：讀正式資料，不丟錯誤', async (_n, opts) => {
    const { p, list } = await read(opts)
    await p
    const s = list()
    expect(at(s, 'SELECT name')).toBeGreaterThan(-1)
    if (opts?.failOn) {
      expect(at(s, 'ROLLBACK TO SAVEPOINT review_redo')).toBeGreaterThan(at(s, 'review_replay'))   // 不退回，後面的查詢全部失敗
      expect(at(s, 'SELECT name')).toBeGreaterThan(at(s, 'ROLLBACK TO SAVEPOINT review_redo'))
    }
  })
  it('重做時互鎖：不是草稿的問題，照樣丟出去（不能當成衝突）', async () => {
    const { p } = await read({ loads: [{ how: 'replay' }], failOn: 'review_replay', failCode: '40P01' })
    await expect(p).rejects.toMatchObject({ code: '40P01' })
  })
})

describe('previewDraft：預覽會寫入的編輯（截路口）', () => {
  it('草稿衝突：先說（409），不執行', async () => {
    const { pool, list } = fakePool(true, { id: 9, status: 'draft' }, { loads: [{ how: 'conflict', seq: 1, error: 'x' }] })
    await expect(previewDraft(await pool.connect(), 'ed', write)).rejects.toMatchObject({ status: 409 })
    expect(list().some((x) => x.includes('INSERT INTO edit.feature'))).toBe(false)
  })
  const run = async (on: boolean) => {
    const { pool, list } = fakePool(on, { id: 9, status: 'draft' })
    await previewDraft(await pool.connect(), 'ed', write)
    return list()
  }
  it('開關打開：套上草稿之後先開始記操作（否則資料庫擋寫入），做完退回、不記進批次', async () => {
    const s = await run(true)
    const at = (k: string) => s.findIndex((x) => x.includes(k))
    expect(at('review_begin_op')).toBeGreaterThan(at('review_load'))
    expect(at('INSERT INTO edit.feature')).toBeGreaterThan(at('review_begin_op'))
    expect(s.at(-1)).toBe('ROLLBACK')
    expect(at('review_save_op')).toBe(-1)
    expect(s).not.toContain('COMMIT')
  })
  it('開關關著：不開始記操作，照樣退回', async () => {
    const s = await run(false)
    expect(s.some((x) => x.includes('review_begin_op'))).toBe(false)
    expect(s.at(-1)).toBe('ROLLBACK')
  })
})

describe('pgParam：參數照 node-postgres 的文字形式', () => {
  it('陣列、物件、NULL、日期', () => {
    expect(pgParam([1, 2, 3])).toBe('{"1","2","3"}')
    expect(pgParam(['a"b', null, 'c\\d'])).toBe('{"a\\"b",NULL,"c\\\\d"}')
    expect(pgParam({ a: 1 })).toBe('{"a":1}')
    expect(pgParam(null)).toBeNull()
    expect(pgParam(undefined)).toBeNull()
    expect(pgParam(true)).toBe('true')
    expect(pgParam(new Date('2026-12-14T00:00:00Z'))).toBe('2026-12-14T00:00:00.000Z')
  })
  it('操作名稱', () => {
    expect(opLabel([{ sql: 'SELECT edit.set_group($1)', params: [] }])).toBe('edit.set_group')
    expect(opLabel([{ sql: `SELECT set_config('fgis.reason', $1, true)`, params: [] }, { sql: 'UPDATE edit.shape SET x = 1', params: [] }])).toBe('UPDATE edit.shape')
    // 跨圖層一起改共端點：先讀連動設定，名稱仍是修改形狀
    expect(opLabel([{ sql: 'SELECT edit.layer_links() AS links', params: [] }, { sql: 'UPDATE edit.shape SET geom = 1', params: [] }])).toBe('UPDATE edit.shape')
  })
})

// ---------------------------------------------------------------- API 的權限（最低權限的帳號實際打）
const ORIGIN = 'https://fgis.example.com'
const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

describe('審查 API', () => {
  let app: FastifyInstance
  let calls: string[]
  let sent: MemoryTransport
  let approveOk: boolean
  beforeEach(() => {
    const repo = new MemoryAuthRepo()
    const add = (id: number, username: string, permissions: string[]) =>
      repo.users.push({
        id, username, displayName: username, role: 'viewer', status: 'active', mustChangePassword: false,
        passwordHash: pwHash, failedCount: 0, lockedUntil: null, permissions,
      } as never)
    add(1, 'ed', ['feat_edit', 'edit', 'view'])
    add(2, 'rev', ['review', 'edit', 'view'])   // 0138：review 展開後含 edit（能進編輯頁），不含 feat_edit
    add(3, 'temponly', ['temp_edit', 'edit', 'view'])
    calls = []
    approveOk = true
    const b = (status: string) => ({ id: 5, status, editor: 'ed', note: '改了三棟', nOps: 2, reviewedBy: 'rev', returnReason: '位置不對' })
    const review: ReviewRepo = {
      enabled: async () => true,
      mine: async (a) => (calls.push(`mine:${a}`), null),
      submit: async (a, id, note) => (calls.push(`submit:${a}:${id}:${note}`), b('submitted')),
      withdraw: async (a) => (calls.push(`withdraw:${a}`), b('draft')),
      discard: async (a) => (calls.push(`discard:${a}`), b('discarded')),
      dropFrom: async (a, id, seq) => (calls.push(`drop:${a}:${id}:${seq}`), b('draft')),
      queue: async (a) => (calls.push(`queue:${a}`), []),
      ops: async (a, id) => (calls.push(`ops:${a}:${id}`), []),
      returnBatch: async (a, id, r) => (calls.push(`return:${a}:${id}:${r}`), b('returned')),
      approve: async (a, id) => (calls.push(`approve:${a}:${id}`),
        approveOk ? { ok: true, ms: 1, batch: b('approved') } : { ok: false, error: '重做失敗', ms: 1, batch: b('returned') }),
      diff: async (a, id) => (calls.push(`diff:${a}:${id}`), { features: [], truncated: false }),
      imports: async (a) => (calls.push(`imports:${a}`), []),
      // 收件人由資料庫決定：送審寄給審查者、結果寄給編輯者
      mailTo: async (id, ev) => ev === 'submitted'
        ? [{ username: 'rev', displayName: '審查甲', email: 'rev@example.com', locale: null }]
        : [{ username: 'ed', displayName: '編輯甲', email: 'ed@example.com', locale: 'en' }],
    }
    const auth = new AuthService(repo, { sessionTtlMs: 3600_000 })
    sent = new MemoryTransport()
    const mailer = new Mailer(sent, new MemoryMailLogRepo(), { linkOrigin: 'https://map.example', from: 'me@example.com' })
    app = buildApp({ auth, search: { search: async () => [] }, cookieSecure: true, allowedOrigins: [ORIGIN], review, mailer })
  })
  const login = async (u: string) => {
    const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username: u, password: PW } })
    const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
    return { cookie: `${SESSION_COOKIE}=${c.value}`, origin: ORIGIN }
  }

  it('編輯者：送審（說明去頭尾空白）、撤回、放棄', async () => {
    const h = await login('ed')
    expect((await app.inject({ method: 'POST', url: '/api/edit/review/5/submit', headers: h, payload: { note: ' 改了三棟 ' } })).statusCode).toBe(200)
    expect((await app.inject({ method: 'POST', url: '/api/edit/review/5/withdraw', headers: h })).statusCode).toBe(200)
    expect((await app.inject({ method: 'POST', url: '/api/edit/review/5/discard', headers: h })).statusCode).toBe(200)
    expect((await app.inject({ method: 'POST', url: '/api/edit/review/5/approvex', headers: h })).statusCode).toBe(404)
    expect(calls).toEqual(['submit:ed:5:改了三棟', 'withdraw:ed', 'discard:ed'])
  })
  it('編輯者：移除第幾次起的修改（0144）；次數不對擋下；沒有編輯權限的不能', async () => {
    const drop = async (u: string, payload: object) => (await app.inject({ method: 'POST', url: '/api/edit/review/5/drop', headers: await login(u), payload })).statusCode
    expect(await drop('ed', { seq: 3 })).toBe(200)
    for (const seq of [0, 1.5, '3', null]) expect(await drop('ed', { seq })).toBe(400)
    expect(await drop('ed', {})).toBe(400)
    expect(await drop('rev', { seq: 3 })).toBe(403)
    expect(calls).toEqual(['drop:ed:5:3'])
  })
  it('只有臨時圖層權限的人不能送審', async () => {
    const r = await app.inject({ method: 'POST', url: '/api/edit/review/5/submit', headers: await login('temponly'), payload: {} })
    expect(r.statusCode).toBe(403)
    expect(calls).toEqual([])
  })
  it('編輯者不能看待審清單、核可、退回', async () => {
    const h = await login('ed')
    for (const [method, url] of [['GET', '/api/edit/review/queue'], ['POST', '/api/edit/review/5/approve'], ['POST', '/api/edit/review/5/return']] as const) {
      const r = await app.inject({ method, url, headers: h, payload: method === 'POST' ? { reason: '不對' } : undefined })
      expect(r.statusCode).toBe(403)
    }
    expect(calls).toEqual([])
  })
  it('審查者：清單、退回（要原因）、核可', async () => {
    const h = await login('rev')
    expect((await app.inject({ method: 'GET', url: '/api/edit/review/queue', headers: h })).statusCode).toBe(200)
    const noReason = await app.inject({ method: 'POST', url: '/api/edit/review/5/return', headers: h, payload: { reason: '  ' } })
    expect(noReason.statusCode).toBe(400)
    expect(noReason.json().message).toBe('退回要寫原因')
    expect((await app.inject({ method: 'POST', url: '/api/edit/review/5/return', headers: h, payload: { reason: '位置不對' } })).statusCode).toBe(200)
    expect((await app.inject({ method: 'POST', url: '/api/edit/review/5/approve', headers: h })).json()).toMatchObject({ ok: true, ms: 1 })
    expect(calls).toEqual(['queue:rev', 'return:rev:5:位置不對', 'approve:rev:5'])
  })
  it('寄信（0139）：送審寄給審查者；退回、核可寄給編輯者（依收件人的語言）；核可時重做失敗寄退回', async () => {
    const flush = () => new Promise((r) => setTimeout(r, 20))
    await app.inject({ method: 'POST', url: '/api/edit/review/5/submit', headers: await login('ed'), payload: { note: '改了三棟' } })
    await flush()
    expect(sent.sent.map((m) => [m.to, m.subject])).toEqual([['rev@example.com', '[fGIS] 待審：第 5 批（ed）']])
    expect(sent.sent[0].text).toContain('改了三棟')
    expect(sent.sent[0].text).toContain('https://map.example/edit/')
    const h = await login('rev')
    sent.sent = []
    await app.inject({ method: 'POST', url: '/api/edit/review/5/return', headers: h, payload: { reason: '位置不對' } })
    await app.inject({ method: 'POST', url: '/api/edit/review/5/approve', headers: h })
    approveOk = false
    await app.inject({ method: 'POST', url: '/api/edit/review/5/approve', headers: h })
    await flush()
    expect(sent.sent.map((m) => [m.to, m.subject])).toEqual([
      ['ed@example.com', '[fGIS] Batch 5 was returned'],
      ['ed@example.com', '[fGIS] Batch 5 was approved'],
      ['ed@example.com', '[fGIS] Batch 5 was returned'],
    ])
    expect(sent.sent[0].text).toContain('位置不對')
  })
  it('「我的修改」帶自己的匯入批次（0139）', async () => {
    const r = await app.inject({ method: 'GET', url: '/api/edit/review/mine', headers: await login('ed') })
    expect(r.json()).toEqual({ enabled: true, mine: null, imports: [] })
    expect(calls).toEqual(['mine:ed', 'imports:ed'])
  })
  it('前後對照：未登入擋下；編輯者、審查者都交給資料庫判斷是不是本人或審查者', async () => {
    expect((await app.inject({ method: 'GET', url: '/api/edit/review/5/diff' })).statusCode).toBe(401)
    expect((await app.inject({ method: 'GET', url: '/api/edit/review/x/diff', headers: await login('ed') })).statusCode).toBe(404)
    const r = await app.inject({ method: 'GET', url: '/api/edit/review/5/diff', headers: await login('ed') })
    expect(r.statusCode).toBe(200)
    expect(r.headers['cache-control']).toBe('no-store')
    expect((await app.inject({ method: 'GET', url: '/api/edit/review/5/diff', headers: await login('rev') })).statusCode).toBe(200)
    expect(calls).toEqual(['diff:ed:5', 'diff:rev:5'])
  })
})

describe('reviewDiff：前後對照', () => {
  // 假資料庫：重做之前名稱是「舊」、之後是「新」；#9 是這一批新增的（之前沒有）。
  // 新增的照序列取號：第二次重做會拿到 #10，#9 就讀不到（0139 部署後實測的缺陷）
  function fake(features: number[][], load = 'replay') {
    const sqls: string[] = []
    let replayed = false
    let replays = 0
    const visible = (id: number) => id !== 9 || (replayed && replays === 1)
    const c = {
      async query(sql: string, params: unknown[] = []) {
        sqls.push(sql)
        // 動到的圖徵要重做之後才查（匯入新增的編號那時才有）；退回到重做前就回到正式資料
        if (sql.includes('review_load')) { if (load === 'cache') { replayed = true; replays++ } return { rows: [{ j: { how: load, seq: 2, error: '已被修改' } }] } }
        if (sql.includes('review_batch_features')) return { rows: [{ a: replayed ? [...new Set(features.flat())] : [] }] }
        if (sql.includes('review_replay_as_editor')) { replayed = true; replays++; return { rows: [] } }
        if (sql === 'ROLLBACK TO SAVEPOINT review_diff') { replayed = false; return { rows: [] } }
        const ids = (params[0] as number[]) ?? []
        if (sql.includes('FROM edit.feature')) {
          return { rows: ids.filter(visible).map((id) => ({ id, name: replayed ? '新' : '舊', version: 1 })) }
        }
        if (sql.includes('FROM edit.shape')) {
          return { rows: ids.filter(visible).map((id) => ({ id: id * 10, feature_id: id, geojson: '{"type":"Point","coordinates":[120,24]}' })) }
        }
        if (sql.includes('feature_attrs')) return { rows: ids.map((id) => ({ id, j: [{ typeCode: replayed ? 'B' : 'A' }] })) }
        return { rows: [] }
      },
    }
    return { c: c as unknown as pg.PoolClient, sqls }
  }

  it('存好的草稿能用：直接套上、不重做；分類屬性一次查', async () => {
    const { c, sqls } = fake([[5, 9]], 'cache')
    const r = await reviewDiff(c, 'rev', 3)
    expect(r.features.map((f) => [f.before?.feature.properties.name ?? null, f.after?.feature.properties.name])).toEqual([['舊', '新'], [null, '新']])
    expect(r.features[0].before?.attrs).toEqual([{ typeCode: 'A' }])
    expect(sqls.some((x) => x.includes('review_replay'))).toBe(false)
    expect(sqls.filter((x) => x.includes('feature_attrs'))).toHaveLength(2)
    expect(sqls.some((x) => x.includes('review_mine') || x.includes('review_lock'))).toBe(false)   // 看指定的那一批，不是自己的
  })
  it.each([['conflict', '第 2 次修改和目前的資料衝突：已被修改'], ['closed', '這一批已經核可或放棄了']])('%s：回 409 與原因', async (how, message) => {
    await expect(reviewDiff(fake([[5]], how).c, 'rev', 3)).rejects.toMatchObject({ status: 409, message })
  })

  it('被合併掉的一筆帶「併入哪一筆」：趁草稿還套著時查；單純讀不到的不帶', async () => {
    const at: string[] = []
    let applied = false
    const c = {
      async query(sql: string, params: unknown[] = []) {
        if (sql.includes('review_load')) { applied = true; return { rows: [{ j: { how: 'cache' } }] } }
        if (sql === 'ROLLBACK TO SAVEPOINT review_diff') { applied = false; return { rows: [] } }
        if (sql.includes('review_batch_features')) return { rows: [{ a: [5, 6, 7] }] }
        const ids = (params[0] as number[]) ?? []
        if (sql.includes('locate_feature')) {
          at.push(`${applied}:${ids.join()}`)
          return { rows: ids.map((id) => ({ id: String(id), m: id === 6 ? { id: 5, name: '甲' } : null })) }
        }
        if (sql.includes('FROM edit.feature')) return { rows: ids.filter((id) => !applied || id === 5).map((id) => ({ id, name: '某', version: 1 })) }
        return { rows: [] }
      },
    }
    const r = await reviewDiff(c as unknown as pg.PoolClient, 'rev', 3)
    expect(at).toEqual(['true:6,7'])
    expect(r.features.map((f) => [f.id, f.after === null, f.mergedInto])).toEqual([[5, false, undefined], [6, true, { id: 5, name: '甲' }], [7, true, undefined]])
  })

  it('匯入的批次：讀正式資料 → 重做 → 讀 → 退回；新增的那一筆 before 是 null', async () => {
    const { c, sqls } = fake([[5, 9], [5]])
    const r = await reviewDiff(c, 'rev', 3)
    expect(r.truncated).toBe(false)
    expect(r.features.map((f) => f.id)).toEqual([5, 9])   // 去重、排序
    const f5 = r.features[0]
    expect(f5.before?.feature.properties.name).toBe('舊')
    expect(f5.after?.feature.properties.name).toBe('新')
    expect(f5.before?.shapes).toHaveLength(1)
    expect(f5.after?.attrs).toEqual([{ typeCode: 'B' }])
    expect(r.features[1].before).toBeNull()
    expect(r.features[1].after?.feature.properties.name).toBe('新')
    const at = (k: string) => sqls.findIndex((x) => x.includes(k))
    const last = (k: string) => sqls.findLastIndex((x) => x.includes(k))
    expect(at('core.set_actor')).toBeGreaterThan(at('BEGIN'))
    // 重做一次 → 找動到的圖徵 → 讀 after → 退回到重做前 → 讀 before
    expect(sqls.filter((x) => x.includes('review_replay_as_editor'))).toHaveLength(1)
    expect(at('review_replay_as_editor')).toBeGreaterThan(at('SAVEPOINT review_diff'))
    expect(at('review_batch_features')).toBeGreaterThan(at('review_replay_as_editor'))
    expect(at('FROM edit.feature')).toBeGreaterThan(at('review_batch_features'))
    expect(at('ROLLBACK TO SAVEPOINT review_diff')).toBeGreaterThan(at('FROM edit.feature'))
    expect(last('FROM edit.feature')).toBeGreaterThan(at('ROLLBACK TO SAVEPOINT review_diff'))
    expect(sqls.filter((x) => x.includes('review_replay')).every((x) => x.includes('review_replay_as_editor'))).toBe(true)   // 以編輯者身分重做
    expect(sqls.at(-1)).toBe('ROLLBACK')
    expect(sqls).not.toContain('COMMIT')
  })

  it('超過上限只比前面的、標 truncated', async () => {
    const many = Array.from({ length: DIFF_MAX_FEATURES + 3 }, (_, i) => i + 1)
    const r = await reviewDiff(fake([many]).c, 'rev', 3)
    expect(r.features).toHaveLength(DIFF_MAX_FEATURES)
    expect(r.truncated).toBe(true)
  })

  it('看不到這一批（不是本人也不是審查者）：錯誤照樣退回', async () => {
    const sqls: string[] = []
    const c = { async query(sql: string) { sqls.push(sql); if (sql.includes('review_load')) throw Object.assign(new Error('沒有這個待審批次'), { code: 'P0002' }); return { rows: [] } } }
    await expect(reviewDiff(c as unknown as pg.PoolClient, 'x', 3)).rejects.toThrow('沒有這個待審批次')
    expect(sqls.at(-1)).toBe('ROLLBACK')
    expect(sqls.some((x) => x.includes('FROM edit.feature'))).toBe(false)
  })
})
