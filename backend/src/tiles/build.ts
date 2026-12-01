// 預先做好的向量圖磚（0100；決策紀錄第 39 條）：背景用幾條連線輪流呼叫資料庫 tile.build_next()，一次做一格（10 層）。
// 要做哪幾格由資料庫決定（有變動時觸發器排進 tile.queue；全面性的設定與部署時 tile.invalidate_all() 要求全部重做），這裡只負責一直做：
// - 每條連線做到佇列空了（回 NULL）就休息 idleMs，再看一次；出錯寫 log、休息 errorMs 再繼續（連不上資料庫時不會狂刷）。
// - 用自己的小連線池（預設 3 條），不和 API 搶連線。
// - 進度（佇列、已做好的格、最後一次做好的時間）每 statusMs 向資料庫問一次放在記憶體，/api/health 直接回（健康檢查不碰資料庫）。
// 背景的失敗只寫 log 等於沒講（CLAUDE.md 驗證與回報）：最後一次錯誤放進狀態，部署驗收會看。
import type pg from 'pg'

export type BuildLog = { info: (obj: object, msg: string) => void; error: (obj: object, msg: string) => void }
type Queryable = Pick<pg.Pool, 'query'>

export type TileBuildStatus = {
  workers: number
  /** 這次啟動以來做好的格（含空的格） */
  builtSinceStart: number
  lastBuiltAt: string | null
  /** 目前的錯誤：之後成功一次（做好一格或讀到進度）就清掉，時間留在 lastErrorAt（0102：權限修好後狀態才不會一直顯示舊錯誤） */
  lastError: string | null
  lastErrorAt: string | null
  /** 資料庫的進度（tile.status()）：queued、allRequestedAt、cachedCells、lastBuiltAt；還沒問到時是 null */
  db: Record<string, unknown> | null
  dbCheckedAt: string | null
}

export type TileBuilderOptions = {
  workers?: number
  idleMs?: number
  errorMs?: number
  statusMs?: number
  now?: () => Date
  sleep?: (ms: number, signal: AbortSignal) => Promise<void>
  log?: BuildLog
}

const defaultSleep = (ms: number, signal: AbortSignal) =>
  new Promise<void>((resolve) => {
    if (signal.aborted) return resolve()
    const t = setTimeout(resolve, ms)
    signal.addEventListener('abort', () => {
      clearTimeout(t)
      resolve()
    }, { once: true })
  })

export class TileBuilder {
  readonly status: TileBuildStatus
  private readonly o: Required<Omit<TileBuilderOptions, 'log'>> & Pick<TileBuilderOptions, 'log'>
  private readonly stop = new AbortController()
  private loops: Promise<void>[] = []

  constructor(private readonly pool: Queryable, opts: TileBuilderOptions = {}) {
    this.o = { workers: 3, idleMs: 5000, errorMs: 10_000, statusMs: 30_000, now: () => new Date(), sleep: defaultSleep, ...opts }
    this.status = { workers: this.o.workers, builtSinceStart: 0, lastBuiltAt: null, lastError: null, lastErrorAt: null, db: null, dbCheckedAt: null }
  }

  /** 做一格；回傳做了哪一格（資料庫回的說明），沒有要做的回 null。出錯丟出去 */
  async buildOnce(): Promise<string | null> {
    const r = await this.pool.query<{ r: string | null }>('SELECT tile.build_next() AS r')
    const done = r.rows[0]?.r ?? null
    this.status.lastError = null
    if (done !== null) {
      this.status.builtSinceStart++
      this.status.lastBuiltAt = this.o.now().toISOString()
    }
    return done
  }

  /** 向資料庫問進度（失敗只記錯誤，不丟出去） */
  async refreshStatus(): Promise<void> {
    try {
      const r = await this.pool.query<{ s: Record<string, unknown> }>('SELECT tile.status() AS s')
      this.status.db = r.rows[0]?.s ?? null
      this.status.dbCheckedAt = this.o.now().toISOString()
      this.status.lastError = null
    } catch (e) {
      this.fail(e, '預先做圖磚：讀進度失敗')
    }
  }

  private fail(e: unknown, msg: string) {
    this.status.lastError = `${msg}：${e instanceof Error ? e.message : String(e)}`
    this.status.lastErrorAt = this.o.now().toISOString()
    this.o.log?.error({ err: e }, msg)
  }

  private async worker(): Promise<void> {
    const signal = this.stop.signal
    while (!signal.aborted) {
      try {
        const done = await this.buildOnce()
        if (done === null) await this.o.sleep(this.o.idleMs, signal)
        else if (done.startsWith('全部')) this.o.log?.info({ tile: done }, '預先做圖磚：全部重做')
      } catch (e) {
        this.fail(e, '預先做圖磚：做一格失敗')
        await this.o.sleep(this.o.errorMs, signal)
      }
    }
  }

  private async statusLoop(): Promise<void> {
    const signal = this.stop.signal
    while (!signal.aborted) {
      await this.refreshStatus()
      await this.o.sleep(this.o.statusMs, signal)
    }
  }

  /** 開始（背景）；回傳停止的函式（等手上這一格做完） */
  start(): () => Promise<void> {
    this.loops = [...Array.from({ length: this.o.workers }, () => this.worker()), this.statusLoop()]
    return async () => {
      this.stop.abort()
      await Promise.all(this.loops)
    }
  }
}
