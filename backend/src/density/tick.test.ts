// 自動重算的呼叫（0096）：交易與操作者、log 只記有做事的、失敗回滾、上一次沒跑完不疊上去。
// 要不要重算的規則在資料庫，由冒煙測試第 258 項驗
import { describe, expect, it } from 'vitest'
import type pg from 'pg'
import { densityTickOnce, startDensityTicker, type TickLog } from './tick.js'

function fakePool(result: unknown, opts: { fail?: boolean; hold?: Promise<void> } = {}) {
  const queries: string[] = []
  const full: { sql: string; params?: unknown[] }[] = []
  let released = 0
  const client = {
    query: async (sql: string, params?: unknown[]) => {
      queries.push(sql.trim().split(/\s+/).slice(0, 2).join(' '))
      full.push({ sql, params })
      if (sql.includes('admin.density_tick')) {
        if (opts.hold) await opts.hold
        if (opts.fail) throw new Error('連不上')
        return { rows: [{ r: result }] }
      }
      return { rows: [] }
    },
    release: () => void released++,
  }
  return { pool: { connect: async () => client } as unknown as Pick<pg.Pool, 'connect'>, queries, full, released: () => released }
}

function fakeLog() {
  const lines: { level: string; msg: string }[] = []
  const log: TickLog = { info: (_o, msg) => lines.push({ level: 'info', msg }), error: (_o, msg) => lines.push({ level: 'error', msg }) }
  return { log, lines }
}

describe('densityTickOnce', () => {
  it('交易裡設 lock_timeout＝1s（被別的交易卡住時不抱著「重算中」的鎖一直等；冒煙測試第 258 項）', async () => {
    const p = fakePool({ action: 'idle' })
    await densityTickOnce(p.pool, fakeLog().log)
    const set = p.full.find((q) => q.sql.includes('set_config'))
    expect(set?.sql).toContain("set_config('lock_timeout', $3, true)")
    expect(set?.params?.[2]).toBe('1s')
    // 在呼叫 density_tick 之前、BEGIN 之後設（is_local＝true，只在這個交易）
    expect(p.full.findIndex((q) => q.sql.includes('set_config'))).toBeLessThan(p.full.findIndex((q) => q.sql.includes('admin.density_tick')))
    expect(p.full[0].sql).toBe('BEGIN')
  })

  it('一個交易：設定操作者、呼叫、提交；沒事（idle、waiting、pending…）不寫 log', async () => {
    for (const action of ['off', 'idle', 'waiting', 'pending', 'busy']) {
      const p = fakePool({ action })
      const l = fakeLog()
      expect(await densityTickOnce(p.pool, l.log)).toEqual({ action })
      expect(p.queries).toEqual(['BEGIN', 'SELECT set_config(\'fgis.user\',', 'SELECT admin.density_tick()', 'COMMIT'])
      expect(l.lines).toEqual([])
      expect(p.released()).toBe(1)
    }
  })

  it('有重算、跳過寫 info；資料庫回報錯誤寫 error（原因資料庫自己記了）', async () => {
    for (const [action, level] of [['save', 'info'], ['schedule', 'info'], ['skipped', 'info'], ['error', 'error']]) {
      const l = fakeLog()
      await densityTickOnce(fakePool({ action }).pool, l.log)
      expect(l.lines.map((x) => x.level)).toEqual([level])
    }
  })

  it('呼叫失敗：回滾、寫 error、連線歸還、不丟出去（計時器繼續跑）', async () => {
    const p = fakePool(null, { fail: true })
    const l = fakeLog()
    expect(await densityTickOnce(p.pool, l.log)).toBeNull()
    expect(p.queries.at(-1)).toBe('ROLLBACK')
    expect(l.lines.map((x) => x.level)).toEqual(['error'])
    expect(p.released()).toBe(1)
  })
})

describe('startDensityTicker', () => {
  it('上一次還沒跑完就跳過；跑完之後下一次照常；停止後不再呼叫', async () => {
    let fire: () => void = () => {}
    let cleared = false
    let release: () => void = () => {}
    const hold = new Promise<void>((r) => (release = r))
    const p = fakePool({ action: 'idle' }, { hold })
    const stop = startDensityTicker(p.pool, fakeLog().log, {
      setTimer: ((fn: () => void) => { fire = fn; return 1 }) as unknown as typeof setInterval,
      clearTimer: (() => { cleared = true }) as unknown as typeof clearInterval,
    })
    fire()
    fire()
    await new Promise((r) => setTimeout(r, 0))
    expect(p.queries.filter((q) => q === 'BEGIN')).toHaveLength(1)
    release()
    await new Promise((r) => setTimeout(r, 0))
    fire()
    await new Promise((r) => setTimeout(r, 0))
    expect(p.queries.filter((q) => q === 'BEGIN')).toHaveLength(2)
    stop()
    expect(cleared).toBe(true)
  })
})
