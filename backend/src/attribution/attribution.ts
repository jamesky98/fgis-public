// 地圖上的資料來源標示與「關於」頁（0128；決策紀錄第 47 條決定二第 2 點）：訪客也要。
// 資料庫 api.map_attribution() 依圖徵的幾何來源與外部識別碼的來源，算出每個圖磚來源用到哪些資料來源（不依圖層寫死：
// 之後地標改成自建，OSM 的資料換掉後就不再標 OSM）。整份掃一次要掃全部圖徵，所以在這裡快取：
// 過期後下一個請求先拿舊的、背景重算（不讓瀏覽頁等），重算失敗時繼續用舊的並記在 lastError。
// 營運者、聯絡信箱、原始碼網址來自環境變數（config.ts 的 siteInfoFromEnv；決策紀錄第 47 條）。
import { createHash } from 'node:crypto'
import pg from 'pg'

export type AttributionSource = {
  code: string
  title: string
  titleEn: string | null
  version: string | null
  url: string | null
  provider: string
  providerEn: string
  year: number | null
  /** SPDX：OGDL-Taiwan-1.0（要附顯名聲明）、ODbL-1.0 */
  license: string
  label: string
  labelEn: string
}

export type AttributionData = {
  sources: AttributionSource[]
  /** 圖磚來源（tile_*；後台新增的圖層是 extra:<圖層代碼>）→ 用到的資料來源代碼 */
  layers: Record<string, string[]>
}

export type { SiteInfo } from '../config.js'

export interface AttributionRepo {
  get(): Promise<AttributionData>
}

export class PgAttributionRepo implements AttributionRepo {
  constructor(private readonly pool: pg.Pool) {}

  async get(): Promise<AttributionData> {
    const { rows } = await this.pool.query('SELECT api.map_attribution() AS a')
    const a = rows[0].a as AttributionData
    return { sources: a.sources ?? [], layers: a.layers ?? {} }
  }
}

export type CachedAttributionStatus = { computedAt: string | null; lastError: string | null }

/** 快取 ttlMs（預設 10 分鐘，index.ts 設 30 分鐘）；過期後先回舊的、背景重算。第一次（還沒有任何結果）要等算完（index.ts 啟動時先算） */
export class CachedAttribution {
  private value: { data: AttributionData; etag: string } | null = null
  private at = 0
  private pending: Promise<void> | null = null
  private lastError: string | null = null

  constructor(
    private readonly repo: AttributionRepo,
    private readonly ttlMs = 10 * 60 * 1000,
    private readonly now: () => number = Date.now,
  ) {}

  private refresh(): Promise<void> {
    if (!this.pending) {
      this.pending = this.repo.get()
        .then((data) => {
          const etag = createHash('md5').update(JSON.stringify(data)).digest('hex')
          this.value = { data, etag }
          this.at = this.now()
          this.lastError = null
        })
        .catch((e: unknown) => {
          this.lastError = e instanceof Error ? e.message : String(e)
          // 第一次（還沒有值）由 get() 丟給請求；背景重算的呼叫端會接住，舊的值照樣用
          throw e
        })
        .finally(() => { this.pending = null })
    }
    return this.pending
  }

  async get(): Promise<{ data: AttributionData; etag: string }> {
    if (!this.value) await this.refresh()
    else if (this.now() - this.at >= this.ttlMs) void this.refresh().catch(() => undefined)
    return this.value!
  }

  status(): CachedAttributionStatus {
    return { computedAt: this.value ? new Date(this.at).toISOString() : null, lastError: this.lastError }
  }
}
