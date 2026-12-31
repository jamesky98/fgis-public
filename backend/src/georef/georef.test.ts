// 定位檔 API（0098；決策紀錄第 35 條 3b2）：權限、擁有者＝登入者、輸入檢查、資料庫的格式錯誤照轉。
// 一人一份、格式檢查本身在資料庫（冒煙測試第 259～261 項）；這裡的記憶體版只照「擁有者＋種類＋SHA」存
import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp, SESSION_COOKIE } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { hashPassword } from '../auth/password.js'
import { GeorefError, MAX_POINTS, parseGeorefInput, type GeorefInput, type GeorefRecord, type GeorefRepo } from './georef.js'

const PW = 'correct-horse-battery'
let pwHash: string
beforeAll(async () => {
  pwHash = await hashPassword(PW)
})

const SHA = 'ab'.repeat(32)
const PT = { no: 1, col: 10, row: 20, x: 217000, y: 2672000, enabled: true, srcFrom: 'image', dstFrom: 'map' }
const BODY = { kind: 'image', fileName: 'a.jpg', fileSize: 1234, width: 800, height: 600, method: 'tps', points: [PT] }

let app: FastifyInstance
let puts: { owner: string; rec: GeorefInput }[]
let lists: { owner: string; kind: string }[]
let deletes: { owner: string; kind: string; sha: string }[]
let fail: unknown
const store = new Map<string, GeorefRecord>()

beforeEach(() => {
  puts = []
  lists = []
  deletes = []
  fail = undefined
  store.clear()
  const repo = new MemoryAuthRepo()
  const add = (id: number, username: string, role: 'viewer' | 'editor' | 'admin') =>
    repo.users.push({ id, username, displayName: username, role, status: 'active', mustChangePassword: false, passwordHash: pwHash, failedCount: 0, lockedUntil: null })
  add(1, 'viewer1', 'viewer')
  add(2, 'editor1', 'editor')
  add(3, 'editor2', 'editor')
  const georef: GeorefRepo = {
    get: async (owner, kind, sha) => store.get(`${owner}|${kind}|${sha}`) ?? null,
    put: async (owner, rec) => {
      puts.push({ owner, rec })
      if (fail) throw fail
      const key = `${owner}|${rec.kind}|${rec.sha256}`
      const old = store.get(key)
      const r: GeorefRecord = { ...rec, origin: 'origin' in rec ? rec.origin ?? null : old?.origin ?? null, owner, createdAt: old?.createdAt ?? '2026-11-19T10:00:00+08:00', updatedAt: '2026-11-19T10:05:00+08:00' }
      store.set(key, r)
      return r
    },
    // 0105：清單只有自己的（不帶控制點）、刪除只刪得到自己的
    list: async (owner, kind) => {
      lists.push({ owner, kind })
      return [...store.values()].filter((r) => r.owner === owner && r.kind === kind)
        .map(({ points, owner: _o, ...rest }) => ({ ...rest, pointCount: points.length, enabledCount: points.length }))
    },
    delete: async (owner, kind, sha) => {
      deletes.push({ owner, kind, sha })
      if (fail) throw fail
      return store.delete(`${owner}|${kind}|${sha}`)
    },
  }
  app = buildApp({
    auth: new AuthService(repo, { sessionTtlMs: 3600_000 }),
    search: { search: async () => [] },
    georef,
    cookieSecure: false,
    allowedOrigins: ['http://fgis.example'],
  })
})

async function cookie(username: string) {
  const res = await app.inject({ method: 'POST', url: '/api/auth/login', payload: { username, password: PW } })
  const c = res.cookies.find((x) => x.name === SESSION_COOKIE)!
  return `${SESSION_COOKIE}=${c.value}`
}
const put = async (sha: string, payload: Record<string, unknown>, who?: string) =>
  app.inject({ method: 'PUT', url: `/api/edit/georef/${sha}`, payload, headers: who ? { cookie: await cookie(who) } : {} })
const get = async (sha: string, who?: string, q = '') =>
  app.inject({ method: 'GET', url: `/api/edit/georef/${sha}${q}`, headers: who ? { cookie: await cookie(who) } : {} })

describe('權限', () => {
  it('未登入 401、檢視者 403；編輯者才能讀寫', async () => {
    expect((await get(SHA)).statusCode).toBe(401)
    expect((await put(SHA, BODY)).statusCode).toBe(401)
    expect((await get(SHA, 'viewer1')).statusCode).toBe(403)
    expect((await put(SHA, BODY, 'viewer1')).statusCode).toBe(403)
    expect(puts).toHaveLength(0)
    expect((await get(SHA, 'editor1')).statusCode).toBe(200)
  })

  it('擁有者是登入者，不是請求裡帶的；別人讀不到我的', async () => {
    const res = await put(SHA, { ...BODY, owner: 'editor2' }, 'editor1')
    expect(res.statusCode).toBe(200)
    expect(puts[0].owner).toBe('editor1')
    expect(res.json().record.owner).toBe('editor1')
    expect((await get(SHA, 'editor1')).json().record.points).toEqual([PT])
    expect((await get(SHA, 'editor2')).json()).toEqual({ record: null })
  })

  it('沒接定位檔功能時 503', async () => {
    const users = new MemoryAuthRepo()
    users.users.push({ id: 2, username: 'editor1', displayName: 'e', role: 'editor', status: 'active', mustChangePassword: false, passwordHash: pwHash, failedCount: 0, lockedUntil: null })
    const bare = buildApp({ auth: new AuthService(users, { sessionTtlMs: 3600_000 }), search: { search: async () => [] }, cookieSecure: false, allowedOrigins: [] })
    const login = await bare.inject({ method: 'POST', url: '/api/auth/login', payload: { username: 'editor1', password: PW } })
    const c = `${SESSION_COOKIE}=${login.cookies.find((x) => x.name === SESSION_COOKIE)!.value}`
    expect((await bare.inject({ method: 'GET', url: `/api/edit/georef/${SHA}`, headers: { cookie: c } })).statusCode).toBe(503)
    expect((await bare.inject({ method: 'PUT', url: `/api/edit/georef/${SHA}`, payload: BODY, headers: { cookie: c } })).statusCode).toBe(503)
  })
})

describe('輸入', () => {
  it('SHA 大寫轉小寫；種類預設 image；回應不快取', async () => {
    const res = await put(SHA.toUpperCase(), { ...BODY, kind: undefined }, 'editor1')
    expect(res.statusCode).toBe(200)
    expect(res.headers['cache-control']).toBe('no-store')
    expect(puts[0].rec).toMatchObject({ sha256: SHA, kind: 'image' })
    const g = await get(SHA.toUpperCase(), 'editor1')
    expect(g.json().record.sha256).toBe(SHA)
    expect(g.headers['cache-control']).toBe('no-store')
  })

  it('出處：沒帶就不送（不動）、帶 null 是清掉、帶物件照送', async () => {
    await put(SHA, BODY, 'editor1')
    await put(SHA, { ...BODY, origin: null }, 'editor1')
    await put(SHA, { ...BODY, origin: { createdBy: 'x' } }, 'editor1')
    expect('origin' in puts[0].rec).toBe(false)
    expect(puts[1].rec.origin).toBeNull()
    expect(puts[2].rec.origin).toEqual({ createdBy: 'x' })
    expect((await put(SHA, { ...BODY, origin: [1] }, 'editor1')).statusCode).toBe(400)
  })

  it('形狀不對的擋在後端（400、不呼叫資料庫）', async () => {
    const bad: [string, Record<string, unknown>][] = [
      ['abc', BODY],
      [SHA, { ...BODY, kind: 'raster' }],
      [SHA, { ...BODY, method: 'poly3' }],
      [SHA, { ...BODY, points: {} }],
      [SHA, { ...BODY, points: Array.from({ length: MAX_POINTS + 1 }, () => PT) }],
      [SHA, { ...BODY, width: undefined }],
      [SHA, { ...BODY, height: 0 }],
      [SHA, { ...BODY, width: 1.5 }],
      [SHA, { ...BODY, fileName: '' }],
      [SHA, { ...BODY, fileSize: -1 }],
    ]
    for (const [sha, b] of bad) {
      const res = await put(sha, b, 'editor1')
      expect(res.statusCode, JSON.stringify(b).slice(0, 80)).toBe(400)
    }
    expect(puts).toHaveLength(0)
    expect((await get('abc', 'editor1')).statusCode).toBe(400)
    expect((await get(SHA, 'editor1', '?kind=raster')).statusCode).toBe(400)
  })

  it('向量檔（3c）可以沒有寬高；剛好 1000 點可以', async () => {
    // 0106 起向量檔要用分段仿射、帶檔案資訊（原本這一項只帶 kind 就過，是 3c3 還沒定規則前寫的）
    const vec = { ...BODY, kind: 'vector', width: null, height: null, method: 'pwaffine', vector: { srs: 'local', encoding: 'auto', layers: [{ name: 'a', count: 1 }] } }
    expect((await put(SHA, vec, 'editor1')).statusCode).toBe(200)
    expect((await put(SHA, { ...vec, vector: undefined }, 'editor1')).statusCode).toBe(400)
    expect((await put(SHA, { ...BODY, points: Array.from({ length: MAX_POINTS }, (_, i) => ({ ...PT, no: i + 1 })) }, 'editor1')).statusCode).toBe(200)
  })

  it('資料庫的格式檢查（GeorefError）照轉成 400 與訊息；其他錯誤是 500', async () => {
    fail = new GeorefError('控制點：點號 #1 重複')
    const res = await put(SHA, BODY, 'editor1')
    expect(res.statusCode).toBe(400)
    expect(res.json().message).toBe('控制點：點號 #1 重複')
    fail = new Error('connection lost')
    expect((await put(SHA, BODY, 'editor1')).statusCode).toBe(500)
  })
})

describe('parseGeorefInput', () => {
  it('不是物件、陣列都擋', () => {
    expect(parseGeorefInput(SHA, null)).toHaveProperty('error')
    expect(parseGeorefInput(SHA, [] as never)).toHaveProperty('error')
    expect(parseGeorefInput(SHA, BODY)).toMatchObject({ sha256: SHA, method: 'tps', width: 800, height: 600 })
  })
  it('目標坐標系統（0134）：沒帶是 3826；UTM、3857 可以；其他擋下', () => {
    expect(parseGeorefInput(SHA, BODY)).toHaveProperty('srid', 3826)
    for (const srid of [3826, 3857, 32654, 32737]) expect(parseGeorefInput(SHA, { ...BODY, srid })).toHaveProperty('srid', srid)
    for (const srid of [3828, 4326, 32661, null, '3826']) expect(parseGeorefInput(SHA, { ...BODY, srid })).toEqual({ error: '目標坐標系統要是 3826、UTM（326xx、327xx）、3857 其中之一' })
  })
})

describe('向量檔的定位檔（0106）', () => {
  const INFO = { srs: 'local', encoding: 'big5', layers: [{ name: 'BLD', count: 12 }] }
  const VEC = { kind: 'vector', fileName: 'plan.dxf', fileSize: 99, method: 'pwaffine', points: [PT], vector: INFO }
  it('分段仿射、帶檔案資訊；沒有像素寬高（帶了也不用）', () => {
    expect(parseGeorefInput(SHA, VEC)).toEqual({ kind: 'vector', sha256: SHA, fileName: 'plan.dxf', fileSize: 99, width: null, height: null, method: 'pwaffine', points: [PT], srid: 3826, vector: INFO })
    expect(parseGeorefInput(SHA, { ...VEC, width: 10, height: 10 })).toMatchObject({ width: null, height: null })
  })
  it('方法分種類：向量檔只能分段仿射、影像不能用分段仿射', () => {
    expect(parseGeorefInput(SHA, { ...VEC, method: 'tps' })).toEqual({ error: '向量檔的演算方法要是 pwaffine 其中之一' })
    expect(parseGeorefInput(SHA, { ...BODY, method: 'pwaffine' })).toHaveProperty('error')
  })
  it('沒有檔案資訊、形狀不對都擋；影像不帶檔案資訊', () => {
    for (const v of [undefined, null, [], { ...INFO, srs: 3826 }, { ...INFO, layers: 'x' }, { ...INFO, layers: Array.from({ length: 21 }, () => INFO.layers[0]) }]) {
      expect(parseGeorefInput(SHA, { ...VEC, vector: v })).toEqual({ error: '向量檔要有檔案資訊（讀入的坐標系統、文字編碼、各圖層的名稱與筆數）' })
    }
    expect(parseGeorefInput(SHA, { ...BODY, vector: INFO })).not.toHaveProperty('vector')
  })
})

describe('清單與刪除（0105）', () => {
  const list = async (who?: string, q = '') => app.inject({ method: 'GET', url: `/api/edit/georef${q}`, headers: who ? { cookie: await cookie(who) } : {} })
  const del = async (sha: string, who?: string, q = '') => app.inject({ method: 'DELETE', url: `/api/edit/georef/${sha}${q}`, headers: who ? { cookie: await cookie(who) } : {} })

  it('未登入 401、檢視者 403；沒有呼叫資料庫', async () => {
    expect((await list()).statusCode).toBe(401)
    expect((await del(SHA)).statusCode).toBe(401)
    expect((await list('viewer1')).statusCode).toBe(403)
    expect((await del(SHA, 'viewer1')).statusCode).toBe(403)
    expect(lists).toHaveLength(0)
    expect(deletes).toHaveLength(0)
  })

  it('清單：擁有者是登入者，只有自己的；不帶控制點、帶點數；不快取', async () => {
    await put(SHA, BODY, 'editor1')
    await put('cd'.repeat(32), BODY, 'editor2')
    const res = await list('editor1')
    expect(res.statusCode).toBe(200)
    expect(res.headers['cache-control']).toBe('no-store')
    const recs = res.json().records
    expect(recs).toHaveLength(1)
    expect(recs[0].sha256).toBe(SHA)
    expect(recs[0].points).toBeUndefined()
    expect(recs[0].pointCount).toBe(1)
    expect(lists).toEqual([{ owner: 'editor1', kind: 'image' }])
    expect((await list('editor1', '?kind=vector')).json().records).toEqual([])
    expect((await list('editor1', '?kind=raster')).statusCode).toBe(400)
  })

  it('刪除：只刪得到自己的（別人的回 404、對方的還在）；SHA 大寫也認得；刪過再刪 404', async () => {
    await put(SHA, BODY, 'editor1')
    const other = await del(SHA, 'editor2')
    expect(other.statusCode).toBe(404)
    expect(deletes.at(-1)).toEqual({ owner: 'editor2', kind: 'image', sha: SHA })
    expect((await get(SHA, 'editor1')).json().record).not.toBeNull()
    const own = await del(SHA.toUpperCase(), 'editor1')
    expect(own.statusCode).toBe(200)
    expect(own.json()).toEqual({ deleted: true })
    expect(deletes.at(-1)).toEqual({ owner: 'editor1', kind: 'image', sha: SHA })
    expect((await get(SHA, 'editor1')).json().record).toBeNull()
    expect((await del(SHA, 'editor1')).statusCode).toBe(404)
  })

  it('資料庫的第二道擋下（0123：沒有 temp_edit，23514 → GeorefError 403）：存、刪都回 403 與訊息', async () => {
    fail = new GeorefError('只有能編輯臨時圖層的帳號能改定位檔', 403)
    const p = await put(SHA, BODY, 'editor1')
    expect(p.statusCode).toBe(403)
    expect(p.json().message).toBe('只有能編輯臨時圖層的帳號能改定位檔')
    const d = await del(SHA, 'editor1')
    expect(d.statusCode).toBe(403)
    expect(d.json().message).toBe('只有能編輯臨時圖層的帳號能改定位檔')
  })

  it('刪除：SHA、種類不對 400，不呼叫資料庫', async () => {
    expect((await del('xyz', 'editor1')).statusCode).toBe(400)
    expect((await del(SHA, 'editor1', '?kind=raster')).statusCode).toBe(400)
    expect(deletes).toHaveLength(0)
  })
})
