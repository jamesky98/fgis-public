// /api/search 的輸入檢查與回應形狀。比對、排序在資料庫（冒煙測試第 84～89 項），這裡用假的 SearchRepo。
import { beforeEach, describe, expect, it } from 'vitest'
import type { FastifyInstance } from 'fastify'
import { buildApp } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { MAX_LIMIT, parseSearchQuery, toHit, type Row, type SearchHit, type SearchQuery } from './search.js'

const HIT: SearchHit = {
  kind: 'landmark', id: 42, name: '臺中車站', matchedName: null, match: 'name', typeCode: 'LMK.TRANS.RAIL',
  typeName: '火車站', townName: '中區', villageName: '綠川里', lon: 120.6866, lat: 24.1371, minZoom: 11, labelMinZoom: 12,
  layer: 'landmark_point', queryId: 42, geomId: null, bbox: null,
}

let calls: SearchQuery[]
let app: FastifyInstance

beforeEach(() => {
  calls = []
  const auth = new AuthService(new MemoryAuthRepo(), { sessionTtlMs: 3600_000 })
  app = buildApp({
    auth,
    search: {
      search: async (q) => (calls.push(q), [HIT]),
      outline: async (id) => (id === 404 ? null : { id, shapes: [{ part: 'self', id, role: 'anchor', geom: { type: 'Point', coordinates: [120.6, 24.1] } }] }),
      members: async (id) => (id === 404 ? null : { id, name: '台灣大道', typeCode: 'TRN.ROAD', typeName: '道路', noGeom: true,
        members: [{ id: 11, name: '台灣大道一段', typeName: '道路' }], towns: ['中區', '西區'] }),
      sharers: async (id) => (id === 7 ? [{ id: 11, name: '台灣大道一段', typeCode: 'TRN.9420600.LV1', typeName: '市區道路一級', layer: 'transport_line', geomId: 21 }] : []),
    },
    cookieSecure: false,
    allowedOrigins: ['http://localhost'],
  })
})

const get = (url: string) => app.inject({ method: 'GET', url })

describe('GET /api/search', () => {
  it('訪客（沒帶 cookie）可以搜尋；回傳結果、不快取舊結果', async () => {
    const res = await get(`/api/search?q=${encodeURIComponent('車站')}`)
    expect(res.statusCode).toBe(200)
    expect(res.json()).toEqual({ results: [HIT] })
    expect(res.headers['cache-control']).toBe('no-cache')
    expect(calls).toEqual([{ q: '車站', near: null, limit: 10 }])
  })

  it('near、limit 傳給資料庫；查詢字去掉前後空白', async () => {
    await get(`/api/search?q=${encodeURIComponent('  全聯 ')}&near=120.68,24.14&limit=5`)
    expect(calls).toEqual([{ q: '全聯', near: { lon: 120.68, lat: 24.14 }, limit: 5 }])
  })

  it('不合法的輸入回 400，不查資料庫', async () => {
    for (const url of [
      '/api/search',
      '/api/search?q=',
      `/api/search?q=${encodeURIComponent('   ')}`,
      `/api/search?q=${'字'.repeat(51)}`,
      '/api/search?q=a&near=120.68',
      '/api/search?q=a&near=120.68,',
      '/api/search?q=a&near=120.68,24.14,5',
      '/api/search?q=a&near=abc,24',
      '/api/search?q=a&limit=0',
      `/api/search?q=a&limit=${MAX_LIMIT + 1}`,
      '/api/search?q=a&limit=2.5',
      '/api/search?q=a&q=b', // 重複參數（陣列）
    ]) {
      const res = await get(url)
      expect(res.statusCode, url).toBe(400)
      expect(res.json().message, url).toBeTruthy()
    }
    expect(calls).toEqual([])
  })
})

describe('parseSearchQuery', () => {
  it('長度以字元數計：50 個字可以、51 個不行（含罕用字：一個字佔兩個 UTF-16 單位）', () => {
    expect(parseSearchQuery({ q: '𥚃'.repeat(50) })).toMatchObject({ q: '𥚃'.repeat(50) })
    expect(parseSearchQuery({ q: '𥚃'.repeat(51) })).toHaveProperty('error')
  })
})

describe('toHit（資料列 → API 的形狀，0041）', () => {
  const row: Row = {
    kind: 'transport', id: '9000000001', name: '中山高速公路(國1)', matched_name: null, match: 'name',
    type_code: 'TRN.9420100', type_name: '國道', town_name: '北屯區', village_name: null, lon: 120.7, lat: 24.2,
    min_zoom: 11, label_min_zoom: 15, layer: 'transport_line', query_id: '9000000001', geom_id: '9000000003',
    min_lon: 120.6, min_lat: 24.1, max_lon: 120.8, max_lat: 24.3,
  }
  it('bigint 的 id 轉成數字（0060 起路線停用，queryId 都是圖徵自己）；外接範圍依西南東北', () => {
    const h = toHit(row)
    expect(h).toMatchObject({ kind: 'transport', id: 9000000001, queryId: 9000000001, geomId: 9000000003, layer: 'transport_line' })
    expect(h.bbox).toEqual([120.6, 24.1, 120.8, 24.3])
  })
  it('點（地標、建物）沒有 geom_id、沒有外接範圍', () => {
    const h = toHit({ ...row, kind: 'landmark', layer: 'landmark_point', geom_id: null, min_lon: null, min_lat: null, max_lon: null, max_lat: null })
    expect(h.geomId).toBeNull()
    expect(h.bbox).toBeNull()
  })
  it('外接範圍缺任何一個值就是 null（不拼出半個範圍）', () => {
    expect(toHit({ ...row, max_lat: null }).bbox).toBeNull()
  })
})

describe('GET /api/features/:id/outline（0066）', () => {
  it('訪客拿得到外框、每次都問；地圖上沒有的、編號不對的 404', async () => {
    const ok = await get('/api/features/7/outline')
    expect([ok.statusCode, ok.headers['cache-control'], ok.json().shapes[0].role]).toEqual([200, 'no-cache', 'anchor'])
    expect((await get('/api/features/404/outline')).statusCode).toBe(404)
    expect((await get('/api/features/abc/outline')).statusCode).toBe(404)
  })
})

describe('GET /api/features/:id/members（0070）', () => {
  it('訪客拿得到成員與經過的區、每次都問；地圖上沒有的、編號不對的 404', async () => {
    const ok = await get('/api/features/7/members')
    expect([ok.statusCode, ok.headers['cache-control'], ok.json().members[0].name, ok.json().towns]).toEqual([200, 'no-cache', '台灣大道一段', ['中區', '西區']])
    expect((await get('/api/features/404/members')).statusCode).toBe(404)
    expect((await get('/api/features/0/members')).statusCode).toBe(404)
  })
})

describe('GET /api/features/:id/sharers（0088）', () => {
  it('訪客拿得到連結同一個形狀的道路、每次都問；沒有的、編號不對的回空清單', async () => {
    const ok = await get('/api/features/7/sharers')
    expect([ok.statusCode, ok.headers['cache-control'], ok.json().sharers[0].layer]).toEqual([200, 'no-cache', 'transport_line'])
    expect((await get('/api/features/8/sharers')).json()).toEqual({ sharers: [] })
    expect((await get('/api/features/abc/sharers')).json()).toEqual({ sharers: [] })
  })
})
