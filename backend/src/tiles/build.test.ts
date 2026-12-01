// 預先做圖磚的背景工作（0100；決策紀錄第 39 條）：一直做到佇列空、空了休息、出錯記下並休息、進度放記憶體、停止時等手上的做完。
// 要做哪幾格、做出來對不對在資料庫，由冒煙測試第 264～268 項驗
import { describe, expect, it } from 'vitest'
import { TileBuilder, type BuildLog } from './build.js'

/** 假的資料庫：build_next 依序回 results 裡的值（用完回 null）；status 回固定值 */
function fakePool(results: (string | null | Error)[], status: Record<string, unknown> = { queued: 0 }) {
  const calls: string[] = []
  let i = 0
  return {
    calls,
    pool: {
      query: async (sql: string) => {
        calls.push(sql.includes('build_next') ? 'build' : sql.includes('status') ? 'status' : sql)
        if (sql.includes('tile.status()')) return { rows: [{ s: status }] }
        const v = i < results.length ? results[i++] : null
        if (v instanceof Error) throw v
        return { rows: [{ r: v }] }
      },
    } as never,
  }
}

function fakeLog() {
  const lines: { level: string; msg: string }[] = []
  const log: BuildLog = { info: (_o, msg) => lines.push({ level: 'info', msg }), error: (_o, msg) => lines.push({ level: 'error', msg }) }
  return { log, lines }
}

/** 休息時記下時間長度（進度的 statusMs＝30 秒不算）；休息到第 maxSleeps 次時 reached 完成 */
function fakeSleep(maxSleeps: number) {
  const slept: number[] = []
  let done!: () => void
  const reached = new Promise<void>((r) => (done = r))
  const sleep = async (ms: number) => {
    if (ms !== 30_000) {
      slept.push(ms)
      if (slept.length >= maxSleeps) done()
    }
    await new Promise((r) => setTimeout(r, 0))
  }
  return { slept, sleep, reached }
}

describe('TileBuilder', () => {
  it('buildOnce：做到一格就計數、記時間；沒有要做的回 null、不計數', async () => {
    const p = fakePool(['15/27369/14118', null])
    const b = new TileBuilder(p.pool, { now: () => new Date('2026-11-20T01:00:00Z') })
    expect(await b.buildOnce()).toBe('15/27369/14118')
    expect(await b.buildOnce()).toBeNull()
    expect(b.status.builtSinceStart).toBe(1)
    expect(b.status.lastBuiltAt).toBe('2026-11-20T01:00:00.000Z')
  })

  it('一直做到佇列空才休息（idleMs）；全部重做寫 info；停止時等手上的做完', async () => {
    const p = fakePool(['全部排進佇列 3 格', '11/1710/882', '12/3420/1764 空', '13/6842/3528'])
    const l = fakeLog()
    const s = fakeSleep(1)
    const b = new TileBuilder(p.pool, { workers: 1, idleMs: 5000, statusMs: 30_000, sleep: s.sleep, log: l.log })
    const stop = b.start()
    await s.reached
    await stop()
    // 4 格做完、第 5 次回 null 才休息
    expect(p.calls.filter((c) => c === 'build').length).toBe(5)
    expect(b.status.builtSinceStart).toBe(4)
    expect(s.slept).toContain(5000)
    expect(l.lines).toEqual([{ level: 'info', msg: '預先做圖磚：全部重做' }])
  })

  it('一直出錯：記下錯誤（/api/health 看得到）、寫 error、每次休息 errorMs 再試，不丟出去', async () => {
    const p = fakePool([new Error('連不上資料庫'), new Error('連不上資料庫')])
    const l = fakeLog()
    const s = fakeSleep(2)
    const b = new TileBuilder(p.pool, { workers: 1, errorMs: 10_000, idleMs: 5000, sleep: s.sleep, log: l.log, now: () => new Date('2026-11-20T02:00:00Z') })
    const stop = b.start()
    await s.reached
    await stop()
    expect(b.status.lastError).toBe('預先做圖磚：做一格失敗：連不上資料庫')
    expect(b.status.lastErrorAt).toBe('2026-11-20T02:00:00.000Z')
    expect(s.slept).toEqual([10_000, 10_000])
    expect(l.lines.filter((x) => x.level === 'error').length).toBe(2)
  })

  it('出錯之後成功：繼續做；目前的錯誤清掉、出錯的時間留著（0102：權限修好後 /api/health 不會一直是舊錯誤）', async () => {
    const p = fakePool([new Error('permission denied for schema tile'), '15/1/1'])
    const l = fakeLog()
    const s = fakeSleep(2)
    const b = new TileBuilder(p.pool, { workers: 1, errorMs: 10_000, idleMs: 5000, sleep: s.sleep, log: l.log, now: () => new Date('2026-11-20T02:00:00Z') })
    const stop = b.start()
    await s.reached
    await stop()
    expect(b.status.builtSinceStart).toBe(1)
    expect(b.status.lastError).toBeNull()
    expect(b.status.lastErrorAt).toBe('2026-11-20T02:00:00.000Z')
    expect(l.lines.some((x) => x.level === 'error')).toBe(true)
  })

  it('進度：向資料庫問 tile.status() 放在記憶體', async () => {
    const p = fakePool([], { queued: 12, cachedCells: 340 })
    const b = new TileBuilder(p.pool, { now: () => new Date('2026-11-20T03:00:00Z') })
    await b.refreshStatus()
    expect(b.status.db).toEqual({ queued: 12, cachedCells: 340 })
    expect(b.status.dbCheckedAt).toBe('2026-11-20T03:00:00.000Z')
  })

  it('幾條連線同時做（預設 3）', async () => {
    const p = fakePool(['a', 'b', 'c', 'd', 'e', 'f'])
    const s = fakeSleep(3)
    const b = new TileBuilder(p.pool, { sleep: s.sleep })
    expect(b.status.workers).toBe(3)
    const stop = b.start()
    await s.reached
    await stop()
    expect(b.status.builtSinceStart).toBe(6)
  })
})
