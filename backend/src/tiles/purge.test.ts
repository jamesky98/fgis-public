// 清除圖磚快取的合併、失敗狀態與 LISTEN 重連。真的 Martin、真的資料庫通知要部署後實測（決策紀錄第 17 條）。
import { EventEmitter } from 'node:events'
import { describe, expect, it } from 'vitest'
import type pg from 'pg'
import { CHANNEL, TILE_SOURCES, TilePurger } from './purge.js'

// 手動推進的計時器：測試決定「時間到了」
function fakeTimers() {
  let seq = 0
  const pending = new Map<number, { fn: () => void; ms: number }>()
  return {
    setTimer: (fn: () => void, ms: number) => {
      const id = ++seq
      pending.set(id, { fn, ms })
      return id as unknown as ReturnType<typeof setTimeout>
    },
    clearTimer: (t: ReturnType<typeof setTimeout>) => void pending.delete(t as unknown as number),
    /** 執行目前所有到期的計時器 */
    fire: () => {
      const all = [...pending.values()]
      pending.clear()
      for (const p of all) p.fn()
    },
    count: () => pending.size,
    delays: () => [...pending.values()].map((p) => p.ms),
  }
}

function recorder(status = 200) {
  const calls: { url: string; method?: string }[] = []
  const f = (async (url: string, init?: RequestInit) => {
    calls.push({ url, method: init?.method })
    return new Response(null, { status })
  }) as unknown as typeof fetch
  return { calls, f }
}

const flush = () => new Promise((r) => setTimeout(r, 0))

describe('TilePurger', () => {
  it('0118 的機敏圖磚（tile_r_*）一起清：每個公開來源都有對應的機敏來源', () => {
    const pub = TILE_SOURCES.filter((s) => !s.startsWith('tile_r_'))
    expect(pub).toContain('tile_landmark_point')
    expect(TILE_SOURCES.filter((s) => s.startsWith('tile_r_')).sort()).toEqual(pub.map((s) => s.replace(/^tile_/, 'tile_r_')).sort())
  })
  it('連續通知合併成一次，等滿 debounce 才清；三個來源都清', async () => {
    const t = fakeTimers()
    const r = recorder()
    const p = new TilePurger({ martinUrl: 'http://martin:3000/', debounceMs: 2000, fetch: r.f, ...t })
    p.notify()
    p.notify()
    p.notify()
    expect(t.count()).toBe(1) // 每次通知重新起算，只留一個計時器
    expect(t.delays()).toEqual([2000])
    expect(r.calls).toEqual([])
    t.fire()
    await flush()
    expect(r.calls).toEqual(TILE_SOURCES.map((s) => ({ url: `http://martin:3000/cache/${s}`, method: 'DELETE' })))
    expect(p.status.lastPurgeAt).not.toBeNull()
    expect(p.status.lastError).toBeNull()
  })

  it('Martin 回錯誤：狀態記下失敗（不能只寫 log）；下次成功後清掉錯誤', async () => {
    const t = fakeTimers()
    let status = 404
    const calls: string[] = []
    const f = (async (url: string) => (calls.push(url), new Response(null, { status }))) as unknown as typeof fetch
    const p = new TilePurger({ martinUrl: 'http://martin:3000', fetch: f, now: () => new Date('2099-01-01T00:00:00Z'), ...t })
    await p.purgeNow()
    expect(p.status.lastError).toContain('HTTP 404')
    expect(p.status.lastErrorAt).toBe('2099-01-01T00:00:00.000Z')
    expect(p.status.lastPurgeAt).toBeNull()
    status = 200
    await p.purgeNow()
    expect(p.status.lastError).toBeNull()
    expect(p.status.lastPurgeAt).toBe('2099-01-01T00:00:00.000Z')
  })

  it('清除進行中又要求清除：做完再清一次，不並行', async () => {
    let inflight = 0
    let maxInflight = 0
    let n = 0
    const f = (async () => {
      inflight++
      maxInflight = Math.max(maxInflight, inflight)
      await flush()
      inflight--
      n++
      return new Response(null, { status: 200 })
    }) as unknown as typeof fetch
    const p = new TilePurger({ martinUrl: 'http://m', fetch: f })
    const a = p.purgeNow()
    const b = p.purgeNow()
    await Promise.all([a, b])
    await flush()
    expect(maxInflight).toBe(1)
    expect(n).toBe(TILE_SOURCES.length * 2)
  })

  it('LISTEN：連上後先清一次；收到 fgis_tiles 通知才排程；斷線後 5 秒重連', async () => {
    const t = fakeTimers()
    const r = recorder()
    const clients: (EventEmitter & { query: (q: string) => Promise<unknown>; end: () => Promise<void>; queries: string[] })[] = []
    const connect = async () => {
      const c = Object.assign(new EventEmitter(), {
        queries: [] as string[],
        query: async (q: string) => (c.queries.push(q), {}),
        end: async () => {},
      })
      clients.push(c)
      return c as unknown as pg.Client
    }
    const p = new TilePurger({ martinUrl: 'http://m', fetch: r.f, ...t })
    const stop = p.listen(connect)
    await flush()
    await flush()
    expect(clients[0].queries).toEqual([`LISTEN ${CHANNEL}`])
    expect(p.status.listening).toBe(true)
    expect(r.calls).toHaveLength(TILE_SOURCES.length) // 啟動時清一次

    clients[0].emit('notification', { channel: 'other' })
    expect(t.count()).toBe(0)
    clients[0].emit('notification', { channel: CHANNEL })
    expect(t.delays()).toEqual([2000])

    clients[0].emit('error', new Error('connection reset'))
    expect(p.status.listening).toBe(false)
    expect(p.status.lastError).toContain('connection reset')
    expect(t.delays()).toContain(5000)
    t.fire() // 2 秒的清除與 5 秒的重連都到期
    await flush()
    await flush()
    expect(clients).toHaveLength(2)
    expect(p.status.listening).toBe(true)
    await stop()
  })

  // 部署時後端先啟動、清快取，deploy.sh 接著強制重建 Martin：清除剛好落在 Martin 停機的幾秒（2026-10-12 部署驗收實際失敗：fetch failed）
  describe('清除失敗時重試', () => {
    function flaky() {
      let down = true
      const calls: string[] = []
      const f = (async (url: string) => {
        calls.push(url)
        if (down) throw new TypeError('fetch failed')
        return new Response(null, { status: 200 })
      }) as unknown as typeof fetch
      return { calls, f, up: () => void (down = false) }
    }

    it('Martin 重啟中連不上：每 5 秒重試，連上後狀態恢復正常、不再排程', async () => {
      const t = fakeTimers()
      const m = flaky()
      const p = new TilePurger({ martinUrl: 'http://m', fetch: m.f, ...t })
      await p.purgeNow()
      expect(p.status.lastError).toContain('fetch failed')
      expect(t.delays()).toEqual([5000])
      t.fire() // 還沒起來：再排一次
      await flush()
      expect(t.delays()).toEqual([5000])
      m.up()
      t.fire()
      await flush()
      expect(p.status.lastError).toBeNull()
      expect(p.status.lastPurgeAt).not.toBeNull()
      expect(t.count()).toBe(0)
      expect(m.calls).toHaveLength(TILE_SOURCES.length * 3)
    })

    it('重試有上限：用完就停，錯誤留在狀態裡給部署驗收看；之後的清除要求重新起算', async () => {
      const t = fakeTimers()
      const m = flaky()
      const p = new TilePurger({ martinUrl: 'http://m', fetch: m.f, maxRetries: 3, ...t })
      await p.purgeNow()
      for (let i = 0; i < 3; i++) {
        expect(t.count()).toBe(1)
        t.fire()
        await flush()
      }
      expect(t.count()).toBe(0)
      expect(m.calls).toHaveLength(TILE_SOURCES.length * 4)
      expect(p.status.lastError).toContain('fetch failed')
      await p.purgeNow()
      expect(t.count()).toBe(1)
    })

    it('重試等待中另有清除成功：取消待重試，不多打一次', async () => {
      const t = fakeTimers()
      const m = flaky()
      const p = new TilePurger({ martinUrl: 'http://m', fetch: m.f, ...t })
      await p.purgeNow()
      expect(t.count()).toBe(1)
      m.up()
      await p.purgeNow()
      expect(t.count()).toBe(0)
    })

    it('停止監聽時取消待重試', async () => {
      const t = fakeTimers()
      const m = flaky()
      const connect = async () =>
        Object.assign(new EventEmitter(), { query: async () => ({}), end: async () => {} }) as unknown as pg.Client
      const p = new TilePurger({ martinUrl: 'http://m', fetch: m.f, ...t })
      const stop = p.listen(connect)
      await flush()
      await flush()
      expect(t.delays()).toEqual([5000])
      await stop()
      expect(t.count()).toBe(0)
    })
  })
})
