// 編輯後清除圖磚快取（決策紀錄第 17 條）。
// 資料庫在影響圖磚的表變動並提交後發 NOTIFY fgis_tiles（migration 0018），這裡 LISTEN，
// 等一小段時間把連續的通知合併成一次，再呼叫 Martin 的 DELETE /cache/{來源} 清掉各圖磚來源（含 0118 的機敏圖磚）的記憶體快取。
// Martin 只能整個來源清除，沒有「只清某幾張圖磚」的方法。
//
// 背景作業的失敗只寫進 log 等於沒講（CLAUDE.md 驗證與回報）：最後一次的結果放進 /api/health，部署驗收會看。
import type pg from 'pg'

// 0032 加上交通、水系的四個來源（決策紀錄第 20 條補充）；0049 加上兩個單線（第 23 條）；0072 加上後台新增的圖層共用的來源（第 33 條）
const PUBLIC_SOURCES = [
  'tile_building', 'tile_landmark_point', 'tile_landmark_area',
  'tile_transport_line', 'tile_transport_area', 'tile_water_line', 'tile_water_area',
  'tile_transport_single', 'tile_water_single', 'tile_extra',
] as const
// 0118 機敏圖磚（pub.tile_r_*，只含機敏圖徵；nginx /tiles-r/ 要 view_r）：同一批來源，一起清
export const TILE_SOURCES = [...PUBLIC_SOURCES, ...PUBLIC_SOURCES.map((s) => s.replace(/^tile_/, 'tile_r_'))]
export const CHANNEL = 'fgis_tiles'

export type PurgeStatus = {
  /** 已連上資料庫並 LISTEN */
  listening: boolean
  lastPurgeAt: string | null
  lastError: string | null
  lastErrorAt: string | null
}

type Timer = ReturnType<typeof setTimeout>

export type TilePurgerOptions = {
  martinUrl: string
  /** 收到通知後等多久才清（期間的通知合併成一次） */
  debounceMs?: number
  /** 清除失敗後多久重試、最多重試幾次（Martin 重啟中連不上：部署時 deploy.sh 會在後端啟動後強制重建 Martin） */
  retryMs?: number
  maxRetries?: number
  fetch?: typeof fetch
  now?: () => Date
  setTimer?: (fn: () => void, ms: number) => Timer
  clearTimer?: (t: Timer) => void
  log?: { info: (o: object, msg: string) => void; error: (o: object, msg: string) => void }
}

export class TilePurger {
  readonly status: PurgeStatus = { listening: false, lastPurgeAt: null, lastError: null, lastErrorAt: null }
  private timer: Timer | undefined
  private retryTimer: Timer | undefined
  private retries = 0
  private running: Promise<void> | undefined
  private pendingAgain = false
  private readonly o: Required<Omit<TilePurgerOptions, 'log'>> & Pick<TilePurgerOptions, 'log'>

  constructor(opts: TilePurgerOptions) {
    this.o = {
      debounceMs: 2000,
      retryMs: 5000,
      maxRetries: 24,
      fetch: (...a) => fetch(...a),
      now: () => new Date(),
      setTimer: (fn, ms) => setTimeout(fn, ms),
      clearTimer: (t) => clearTimeout(t),
      ...opts,
      martinUrl: opts.martinUrl.replace(/\/+$/, ''),
    }
  }

  /** 收到一則通知：重新起算等待時間 */
  notify(): void {
    if (this.timer) this.o.clearTimer(this.timer)
    this.timer = this.o.setTimer(() => {
      this.timer = undefined
      void this.purgeNow()
    }, this.o.debounceMs)
  }

  /** 立刻清除（啟動時也清一次：後端停機期間的變動收不到通知）；失敗時每 retryMs 重試，最多 maxRetries 次 */
  async purgeNow(): Promise<void> {
    this.retries = 0
    return this.run()
  }

  private async run(): Promise<void> {
    // 清除進行中又來了通知：做完再清一次，不並行打 Martin
    if (this.running) {
      this.pendingAgain = true
      return this.running
    }
    this.running = this.doPurge()
    try {
      await this.running
    } finally {
      this.running = undefined
    }
    if (this.pendingAgain) {
      this.pendingAgain = false
      await this.run()
    }
  }

  private cancelRetry(): void {
    if (this.retryTimer) this.o.clearTimer(this.retryTimer)
    this.retryTimer = undefined
  }

  private async doPurge(): Promise<void> {
    this.cancelRetry()
    const failed: string[] = []
    for (const src of TILE_SOURCES) {
      try {
        const res = await this.o.fetch(`${this.o.martinUrl}/cache/${src}`, { method: 'DELETE' })
        if (!res.ok) failed.push(`${src}：HTTP ${res.status}`)
      } catch (e) {
        failed.push(`${src}：${e instanceof Error ? e.message : String(e)}`)
      }
    }
    const at = this.o.now().toISOString()
    if (failed.length) {
      this.status.lastError = `清除 Martin 快取失敗（${failed.join('；')}）`
      this.status.lastErrorAt = at
      // 重試用完就停，錯誤留在狀態裡（/api/health → 部署驗收會報）
      const retry = this.retries < this.o.maxRetries
      if (retry) {
        this.retries++
        this.retryTimer = this.o.setTimer(() => {
          this.retryTimer = undefined
          void this.run()
        }, this.o.retryMs)
      }
      this.o.log?.error({ failed, retry: retry ? this.retries : false }, '清除 Martin 圖磚快取失敗')
    } else {
      this.retries = 0
      this.status.lastPurgeAt = at
      this.status.lastError = null
      this.o.log?.info({}, '已清除 Martin 圖磚快取')
    }
  }

  /**
   * 以專用連線 LISTEN（連線池的連線會被歸還，收不到通知）。斷線時每 5 秒重試，重連後先清一次（斷線期間可能漏了通知）。
   * 回傳停止函式。
   */
  listen(connect: () => Promise<pg.Client>): () => Promise<void> {
    let client: pg.Client | undefined
    let stopped = false
    let retry: Timer | undefined
    const start = async () => {
      try {
        const c = await connect()
        client = c
        c.on('notification', (msg) => {
          if (msg.channel === CHANNEL) this.notify()
        })
        const onLost = (why: string) => {
          if (client !== c) return
          client = undefined
          this.status.listening = false
          this.status.lastError = `資料庫通知連線中斷：${why}`
          this.status.lastErrorAt = this.o.now().toISOString()
          c.end().catch(() => {})
          if (!stopped) retry = this.o.setTimer(() => void start(), 5000)
        }
        c.on('error', (e) => onLost(e.message))
        c.on('end', () => onLost('連線結束'))
        await c.query(`LISTEN ${CHANNEL}`)
        this.status.listening = true
        await this.purgeNow()
      } catch (e) {
        this.status.listening = false
        this.status.lastError = `無法監聽資料庫通知：${e instanceof Error ? e.message : String(e)}`
        this.status.lastErrorAt = this.o.now().toISOString()
        this.o.log?.error({ err: e }, '無法監聽資料庫通知，5 秒後重試')
        if (!stopped) retry = this.o.setTimer(() => void start(), 5000)
      }
    }
    void start()
    return async () => {
      stopped = true
      if (retry) this.o.clearTimer(retry)
      if (this.timer) this.o.clearTimer(this.timer)
      this.cancelRetry()
      const c = client
      client = undefined
      await c?.end().catch(() => {})
    }
  }
}
