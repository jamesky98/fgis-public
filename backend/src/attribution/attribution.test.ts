// 地圖上的資料來源標示（0128，決策紀錄第 47 條）：快取（過期先回舊的、背景重算、失敗保留舊的）、環境變數、路由。
// 哪個圖層用到哪些來源的規則在資料庫（冒煙測試第 333 項）
import { describe, expect, it } from 'vitest'
import { buildApp } from '../app.js'
import { AuthService } from '../auth/service.js'
import { MemoryAuthRepo } from '../auth/memoryRepo.js'
import { CachedAttribution, type AttributionData, type AttributionRepo } from './attribution.js'
import { siteInfoFromEnv } from '../config.js'

const OSM: AttributionData = {
  sources: [{ code: 'D03', title: 'OSM', titleEn: 'OSM', version: null, url: null, provider: 'OpenStreetMap 貢獻者', providerEn: 'OpenStreetMap contributors', year: 2026, license: 'ODbL-1.0', label: '© OpenStreetMap', labelEn: '© OpenStreetMap' }],
  layers: { tile_landmark_point: ['D03'] },
}
const SELF: AttributionData = { sources: [], layers: {} }

/** 依序回傳 results 的假資料庫；Error 就丟出。gate 沒放行前不回應（看「先回舊的」） */
function fakeRepo(results: (AttributionData | Error)[]) {
  let i = 0
  let release: () => void = () => undefined
  const state = { calls: 0, hold: false }
  const repo: AttributionRepo = {
    get: async () => {
      state.calls++
      const r = results[Math.min(i++, results.length - 1)]
      if (state.hold) await new Promise<void>((ok) => { release = ok })
      if (r instanceof Error) throw r
      return r
    },
  }
  return { repo, state, release: () => release() }
}

describe('CachedAttribution', () => {
  it('第一次等算完；期限內不重算；過期先回舊的、背景重算後換新的（OSM 換成自建）', async () => {
    let now = 1000
    const f = fakeRepo([OSM, SELF])
    const c = new CachedAttribution(f.repo, 600_000, () => now)
    expect((await c.get()).data).toEqual(OSM)
    now += 599_999
    expect((await c.get()).data).toEqual(OSM)
    expect(f.state.calls).toBe(1)
    now += 1
    f.state.hold = true
    const first = await c.get()
    expect(first.data).toEqual(OSM)            // 沒等重算
    expect(f.state.calls).toBe(2)
    await c.get()
    expect(f.state.calls).toBe(2)              // 重算中不重複送
    f.release()
    await new Promise((ok) => setTimeout(ok, 0))
    const next = await c.get()
    expect(next.data).toEqual(SELF)
    expect(next.etag).not.toBe(first.etag)
    expect(c.status().lastError).toBeNull()
  })

  it('重算失敗時保留舊的並記下錯誤；第一次就失敗時丟出', async () => {
    let now = 0
    const f = fakeRepo([OSM, new Error('逾時')])
    const c = new CachedAttribution(f.repo, 10, () => now)
    await c.get()
    now = 100
    await c.get()
    await new Promise((ok) => setTimeout(ok, 0))
    expect((await c.get()).data).toEqual(OSM)
    expect(c.status().lastError).toBe('逾時')

    const bad = new CachedAttribution(fakeRepo([new Error('連不上')]).repo)
    await expect(bad.get()).rejects.toThrow('連不上')
    expect(bad.status().computedAt).toBeNull()
  })
})

describe('siteInfoFromEnv', () => {
  it('空白當成沒設定；網址只收 http(s)、信箱要像 email', () => {
    expect(siteInfoFromEnv({ SITE_OPERATOR: '  ', SITE_CONTACT_EMAIL: '', SOURCE_CODE_URL: undefined }))
      .toEqual({ operator: null, contact: null, sourceUrl: null })
    expect(siteInfoFromEnv({ SITE_OPERATOR: ' 王小明 ', SITE_CONTACT_EMAIL: 'a+fgis@example.com', SOURCE_CODE_URL: 'https://example.com/fgis' }))
      .toEqual({ operator: '王小明', contact: 'a+fgis@example.com', sourceUrl: 'https://example.com/fgis' })
    expect(() => siteInfoFromEnv({ SOURCE_CODE_URL: 'javascript:alert(1)' })).toThrow('SOURCE_CODE_URL')
    expect(() => siteInfoFromEnv({ SOURCE_CODE_URL: 'https://x"onmouseover=' })).toThrow('SOURCE_CODE_URL')
    expect(() => siteInfoFromEnv({ SITE_CONTACT_EMAIL: 'not-an-email' })).toThrow('SITE_CONTACT_EMAIL')
  })
})

describe('/api/attribution', () => {
  const build = (attribution?: CachedAttribution) => buildApp({
    auth: new AuthService(new MemoryAuthRepo(), { sessionTtlMs: 3600_000 }),
    search: { search: async () => [] },
    attribution,
    site: { operator: '營運者', contact: null, sourceUrl: 'https://example.com/src' },
    cookieSecure: false,
    allowedOrigins: ['http://fgis.example'],
  })

  it('訪客讀得到來源、圖層與網站資訊；同一版回 304', async () => {
    const app = build(new CachedAttribution(fakeRepo([OSM]).repo))
    const r = await app.inject({ method: 'GET', url: '/api/attribution' })
    expect(r.statusCode).toBe(200)
    expect(r.json()).toEqual({ ...OSM, site: { operator: '營運者', contact: null, sourceUrl: 'https://example.com/src' } })
    const etag = r.headers.etag as string
    expect(etag).toMatch(/^"[0-9a-f]+-[0-9a-f]{8}"$/)
    const again = await app.inject({ method: 'GET', url: '/api/attribution', headers: { 'if-none-match': etag } })
    expect(again.statusCode).toBe(304)
    const health = await app.inject({ method: 'GET', url: '/api/health' })
    expect(health.json().attribution.computedAt).not.toBeNull()
  })

  it('沒有啟用時回 503', async () => {
    const r = await build().inject({ method: 'GET', url: '/api/attribution' })
    expect(r.statusCode).toBe(503)
  })
})
