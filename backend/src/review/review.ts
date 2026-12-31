// 審查流程 R2（0137；決策紀錄第 49 條）：編輯交易的包裝與審查 API 的資料庫存取。
//
// 開關 review.required 打開時，編輯頁的每一次存檔是一個交易（0144；第 15 點）：
//   BEGIN → 操作者 → 鎖住自己的草稿 → SAVEPOINT → 套上存好的草稿 → edit.review_begin_op → 執行（同一套觸發器）
//   → 延後的檢查立刻做 → edit.review_end_op（新編號、動到的圖徵、變動的列）→ 退回 SAVEPOINT → edit.review_save_op 記操作與草稿 → COMMIT。
// 存好的草稿過期（別人改了同一筆、設定改過）時先在另一個交易重建再來一次。開關關著時照舊 COMMIT。
// 規則（誰能審、狀態怎麼轉、上限、能不能用存好的）只寫在資料庫，這裡只負責照順序呼叫、記下執行過的語句。
import type pg from 'pg'
import { EditError, toEditError, toFeature, type Feature } from '../edit/edit.js'
import { FEATURE_COLS, SHAPE_COLS } from '../edit/generic.js'

/** 參數照 node-postgres 送給資料庫的文字形式存（陣列 → {…}、物件 → JSON），重播時由 core.review_inline 換成字面值 */
export function pgParam(v: unknown): string | null {
  if (v === null || v === undefined) return null
  if (v instanceof Date) return v.toISOString()
  if (Array.isArray(v)) return pgArray(v)
  if (Buffer.isBuffer(v)) throw new Error('審查流程不支援二進位參數')
  if (typeof v === 'object') return JSON.stringify(v)
  return String(v)
}

function pgArray(a: unknown[]): string {
  const el = (x: unknown): string => {
    if (x === null || x === undefined) return 'NULL'
    if (Array.isArray(x)) return pgArray(x)
    const s = (pgParam(x) as string).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
    return '"' + s + '"'
  }
  return `{${a.map(el).join(',')}}`
}

export type RecordedStmt = { sql: string; params: (string | null)[] }

/** 寫入之前先讀的 edit 函式：不是操作本身，不能拿來當名稱（跨圖層一起改共端點時，先讀連動設定才寫形狀） */
const READ_FNS = new Set(['layer_links'])

/** 操作的名稱：第一個 edit 函式或 edit view 的寫入。編輯頁 `edit/reviewDiff.ts` 的 opLabelText 換成畫面上的文字，新增操作要一起加 */
export function opLabel(stmts: RecordedStmt[]): string {
  for (const s of stmts) {
    const m = /\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+edit\.(\w+)/i.exec(s.sql)
    if (m) return `${m[0].split(/\s+/)[0].toUpperCase()} edit.${m[1]}`
    const f = /\bedit\.(\w+)\s*\(/.exec(s.sql)
    if (f && !READ_FNS.has(f[1])) return `edit.${f[1]}`
  }
  return 'edit'
}

/** 包一個 client：經過它的 query 都記下來（只支援「文字＋參數」的呼叫，其他形式直接擋，免得漏記） */
function recording(c: pg.PoolClient, log: RecordedStmt[]): pg.PoolClient {
  const query = ((text: unknown, values?: unknown) => {
    if (typeof text !== 'string' || (values !== undefined && !Array.isArray(values))) {
      throw new Error('審查流程：編輯交易裡的查詢要用「文字＋參數陣列」（才能記下來重播）')
    }
    log.push({ sql: text, params: ((values as unknown[] | undefined) ?? []).map(pgParam) })
    return c.query(text, values as unknown[] | undefined)
  }) as pg.PoolClient['query']
  return new Proxy(c, { get: (t, k) => (k === 'query' ? query : Reflect.get(t, k)) })
}

/** 重建存好的草稿最多幾次；還是過期（別人一直在改）就這一次整批重做，不存 */
const MAX_REBUILD = 2

/**
 * 打開草稿的結果。applied＝這個交易裡已經看得到草稿（或沒有草稿）；conflict＝草稿和正式資料衝突、沒有套上，看到的是正式資料
 */
type Draft = { on: boolean; batch: { id: number; status: string } | null; conflict: string | null }

/** 暫時的狀況（互鎖、等鎖逾時、資源不足）：不是草稿的問題，不能當成衝突 */
const transient = (e: unknown): boolean => /^(40|53|55|57|08)/.test((e as { code?: string })?.code ?? '')

/**
 * 開一個交易、設操作者、套上草稿（0144 edit.review_load）。過期就在另一個交易重建再套；不能存的批次（匯入、寫到沒登記的表）整批重做。
 * batch：指定批次（前後對照；重做以編輯者身分）；沒給＝自己開著的那一批。
 * lock：存檔用——先鎖住自己的草稿（在 savepoint 之前拿，退回時才不會放開），已送審的不套、直接回。
 * savepoint：套上之前的存檔點名稱。錯誤時的 ROLLBACK 與 release 由呼叫的人負責。
 */
async function openDraft(c: pg.PoolClient, actor: string, o: { batch?: number; lock?: boolean; savepoint?: string } = {}): Promise<Draft> {
  for (let rebuilt = 0; ; rebuilt++) {
    await c.query('BEGIN')
    await c.query('SELECT core.set_actor($1)', [actor])   // 0120
    let batch: Draft['batch'] = o.batch === undefined ? null : { id: o.batch, status: '' }
    if (o.batch === undefined) {
      const { rows } = await c.query(o.lock
        ? 'SELECT core.review_on() AS on, CASE WHEN core.review_on() THEN edit.review_lock() END AS m'
        : 'SELECT core.review_on() AS on, CASE WHEN core.review_on() THEN edit.review_mine() END AS m')
      if (rows[0]?.on !== true) return { on: false, batch: null, conflict: null }
      const m = rows[0].m as { id: number | string; status: string } | null
      batch = m ? { id: Number(m.id), status: m.status } : null
      if (o.lock && batch?.status === 'submitted') return { on: true, batch, conflict: null }
    }
    if (o.savepoint) await c.query(`SAVEPOINT ${o.savepoint}`)
    if (!batch) return { on: true, batch, conflict: null }

    const l = (await c.query('SELECT edit.review_load($1) AS j', [batch.id])).rows[0].j as { how: string; seq?: number; error?: string }
    if (l.how === 'stale' && rebuilt < MAX_REBUILD) {
      await c.query('ROLLBACK')
      await c.query('BEGIN')
      await c.query('SELECT core.set_actor($1)', [actor])
      const r = (await c.query('SELECT edit.review_rebuild($1) AS j', [batch.id])).rows[0].j as { differs?: number } | null
      await c.query('COMMIT')
      if (r?.differs) logCacheDiffers(batch.id, r.differs)
      continue
    }
    if (l.how === 'conflict') return { on: true, batch, conflict: conflictText(l.seq, l.error) }
    if (l.how === 'closed' && o.batch !== undefined) throw new EditError('這一批已經核可或放棄了', 409)
    if (l.how === 'stale' || l.how === 'replay') {
      await c.query('SAVEPOINT review_redo')
      try {
        await c.query(o.batch === undefined ? 'SELECT edit.review_replay($1)' : 'SELECT edit.review_replay_as_editor($1)', [batch.id])
      } catch (e) {
        if (transient(e)) throw e
        await c.query('ROLLBACK TO SAVEPOINT review_redo')
        return { on: true, batch, conflict: conflictText(undefined, (e as Error).message) }
      }
    }
    return { on: true, batch, conflict: null }   // empty、cache、closed（剛核可或放棄：正式資料就是全部）、重做好了
  }
}

function conflictText(seq: number | undefined, error: string | undefined): string {
  return seq ? `第 ${seq} 次修改和目前的資料衝突：${error ?? ''}` : `你的修改和目前的資料衝突：${error ?? ''}`
}

/** 存好的草稿和整批重做的不一樣：應該不會發生（以重做的為準），發生了就是漏存了什麼，要查 */
function logCacheDiffers(batch: number, differs: number): void {
  console.warn(JSON.stringify({ msg: 'review cache differs', reviewBatch: batch, differs }))
}

/** 審查函式的錯誤：沒有這一批 → 404、狀態不對或缺原因（check_violation）→ 409，其他照編輯的規則 */
export function toReviewError(e: unknown): unknown {
  const err = e as { code?: string; message?: string }
  if (err?.code === 'P0002' && err.message) return new EditError(err.message, 404)
  if (err?.code === '23514' && err.message) return new EditError(err.message, 409)
  if (err?.code === 'P0137' && err.message) return new EditError(err.message, 409)
  return toEditError(e)
}

/**
 * 以編輯者身分在一個交易內執行編輯。開關打開時記成待審的一個操作、不寫入正式資料（回傳值照樣是執行結果：新編號與核可後一樣）。
 * reason：異動紀錄的原因（attrs 用）；記成第一條語句，核可時一起重播。
 */
export async function editTx<T>(
  pool: pg.Pool,
  actor: string,
  fn: (c: pg.PoolClient) => Promise<T>,
  opts: { reason?: string; toError?: (e: unknown) => unknown } = {},
): Promise<T> {
  const toError = opts.toError ?? toReviewError
  const c = await pool.connect()
  try {
    return await editOn(c, actor, fn, opts.reason, toError)
  } finally {
    c.release()   // 只在這裡歸還：每一條路（開關關著直接提交、記操作、出錯）都會經過
  }
}

async function editOn<T>(
  c: pg.PoolClient,
  actor: string,
  fn: (c: pg.PoolClient) => Promise<T>,
  reason: string | undefined,
  toError: (e: unknown) => unknown,
): Promise<T> {
  let running = false   // 錯誤是編輯本身的（照原本的規則轉換），還是審查流程的
  try {
    const d = await openDraft(c, actor, { lock: true, savepoint: 'review_edit' })
    if (!d.on) {
      running = true
      if (reason !== undefined) await c.query(`SELECT set_config('fgis.reason', $1, true)`, [reason])
      const r = await fn(c)
      await c.query('COMMIT')
      return r
    }
    if (d.batch?.status === 'submitted') throw new EditError('這一批已經送審：要繼續改，先撤回送審', 409)
    if (d.conflict !== null) throw new EditError(d.conflict, 409)
    const log: RecordedStmt[] = []
    const rc = recording(c, log)
    await c.query('SELECT edit.review_begin_op()')
    running = true
    if (reason !== undefined) await rc.query(`SELECT set_config('fgis.reason', $1, true)`, [reason])
    const result = await fn(rc)
    // 延後到提交才做的檢查（t95_integrity）在這裡就做，錯誤照舊回給編輯者
    // 只指定這一個，不能用 ALL：套上草稿的交易帶著「不能提交」的防護（0144 core.review_guard），ALL 會先觸發它
    await c.query('SET CONSTRAINTS core.t95_integrity IMMEDIATE')
    running = false
    const end = (await c.query('SELECT edit.review_end_op() AS e')).rows[0].e as unknown
    // 退回到套上草稿之前（草稿的列、這次的修改、防護都不見），再把操作和變動的列一起記下
    await c.query('ROLLBACK TO SAVEPOINT review_edit')
    await c.query('SELECT edit.review_save_op($1, $2::jsonb, $3::jsonb)', [opLabel(log), JSON.stringify(log), JSON.stringify(end)])
    await c.query('COMMIT')
    return result   // 新編號與核可後一樣
  } catch (e) {
    await c.query('ROLLBACK').catch(() => {})
    throw toError(running ? e : toReviewError(e))
  }
}

/**
 * 在自己的草稿上讀、讀完退回。編輯頁的讀取（sensScope.readAs）用。
 * 草稿和正式資料衝突時讀正式資料（編輯頁由「我的修改」的 conflict 知道），不能讓整個編輯頁讀不到東西。
 * 呼叫的人負責錯誤時 ROLLBACK 與 release。
 */
export async function readDraft<T>(c: pg.PoolClient, actor: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
  await openDraft(c, actor)
  const r = await fn(c)
  await c.query('ROLLBACK')
  return r
}

/**
 * 預覽一個會寫入的編輯（截路口）：在自己的草稿上執行、讀出結果就退回，不記操作。
 * 開關打開時要先開始記操作，否則 edit.require_actor 會擋下寫入（2026-12-29 線上實測：預覽一律 422）。錯誤時的 ROLLBACK 與 release 由呼叫的人負責。
 */
export async function previewDraft<T>(c: pg.PoolClient, actor: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
  const d = await openDraft(c, actor)
  if (d.conflict !== null) throw new EditError(d.conflict, 409)   // 存檔也會被擋，預覽就先說
  if (d.on) await c.query('SELECT edit.review_begin_op()')
  const r = await fn(c)
  await c.query('ROLLBACK')
  return r
}

// ---------------------------------------------------------------- 前後對照（R3；決策紀錄第 49 條第 7 節）

/** 一個圖徵在某一刻的樣子：基本資料、形狀（GeoJSON Feature）、分類屬性；不存在或看不到時 null */
export type FeatureState = { feature: Feature; shapes: Feature[]; attrs: unknown } | null
/** mergedInto：這一批把它併進哪一筆（接合、合併面；after 是 null 時才有） */
export type FeatureDiff = { id: number; before: FeatureState; after: FeatureState; mergedInto?: { id: number; name: string | null } }

/** 一次最多比對幾個圖徵（一批的操作上限 review.max_ops 之內，通常遠少於這個數） */
export const DIFF_MAX_FEATURES = 500

async function readStates(c: pg.PoolClient, ids: number[]): Promise<Map<number, FeatureState>> {
  const out = new Map<number, FeatureState>()
  if (!ids.length) return out
  const fs = await c.query(`SELECT ${FEATURE_COLS} FROM edit.feature WHERE id = ANY($1::bigint[])`, [ids])
  const ss = await c.query(
    `SELECT ${SHAPE_COLS}, ST_AsGeoJSON(geom, 9) AS geojson FROM edit.shape WHERE feature_id = ANY($1::bigint[]) ORDER BY feature_id, id`,
    [ids],
  )
  const as = await c.query('SELECT x AS id, edit.feature_attrs(x) AS j FROM unnest($1::bigint[]) x', [fs.rows.map((r) => Number(r.id))])
  const attrs = new Map(as.rows.map((r) => [Number(r.id), r.j ?? null]))
  for (const r of fs.rows) out.set(Number(r.id), { feature: toFeature(r), shapes: [], attrs: attrs.get(Number(r.id)) ?? null })
  for (const r of ss.rows) out.get(Number(r.feature_id))?.shapes.push(toFeature(r))
  return out
}

/**
 * 一批動到的圖徵在正式資料（before）與這一批之後（after）的樣子。同一個交易：套上（匯入的整批重做）→ 找出動到的圖徵 → 讀 → 退回到套上之前 → 讀。
 * 先套上才找圖徵是為了匯入（0139）：新增的圖徵記操作時不知道編號，要重做之後才查得到（edit.review_batch_features）。
 * 不能重做兩次：匯入新增的圖徵照序列取號，第二次的編號和第一次不同，讀不到（0139 部署後實測）。
 * 重做以編輯者身分執行（只有 review 的帳號也能看），讀取以呼叫者的機敏範圍（看不到的圖徵兩邊都是 null）。本人或審查者才讀得到（資料庫檢查）。
 */
export async function reviewDiff(c: pg.PoolClient, actor: string, batch: number): Promise<{ features: FeatureDiff[]; truncated: boolean }> {
  try {
    const d = await openDraft(c, actor, { batch, savepoint: 'review_diff' })
    if (d.conflict !== null) throw new EditError(d.conflict, 409)
    const found = ((await c.query('SELECT edit.review_batch_features($1) AS a', [batch])).rows[0]?.a ?? []) as (number | string)[]
    const all = [...new Set(found.map(Number))].sort((a, b) => a - b)
    const ids = all.slice(0, DIFF_MAX_FEATURES)
    const after = await readStates(c, ids)
    // 之後讀不到的：是不是被合併了（草稿還套著時才查得到；看不到的機敏圖徵回 null）
    const gone = ids.filter((id) => !after.has(id))
    const merged = new Map<number, { id: number; name: string | null }>()
    if (gone.length) {
      const { rows } = await c.query(`SELECT x AS id, edit.locate_feature(x) -> 'mergedInto' AS m FROM unnest($1::bigint[]) x`, [gone])
      for (const r of rows) if (r.m) merged.set(Number(r.id), { id: Number(r.m.id), name: r.m.name ?? null })
    }
    await c.query('ROLLBACK TO SAVEPOINT review_diff')
    const before = await readStates(c, ids)
    return { features: ids.map((id) => ({ id, before: before.get(id) ?? null, after: after.get(id) ?? null, ...(merged.has(id) ? { mergedInto: merged.get(id) } : {}) })), truncated: all.length > ids.length }
  } finally {
    await c.query('ROLLBACK').catch(() => {})
  }
}

// ---------------------------------------------------------------- 審查 API

export type ReviewBatch = Record<string, unknown> & { id: number; status: string }

export interface ReviewRepo {
  /** 開關是否打開 */
  enabled(): Promise<boolean>
  /** 自己還沒結束的批次（含操作清單）；沒有回 null */
  mine(actor: string): Promise<{ batch: ReviewBatch; ops: unknown[] } | null>
  submit(actor: string, id: number, note: string | null): Promise<ReviewBatch>
  withdraw(actor: string, id: number): Promise<ReviewBatch>
  discard(actor: string, id: number): Promise<ReviewBatch>
  /** 移除第 seq 次起的修改（和目前的資料衝突時用；0144） */
  dropFrom(actor: string, id: number, seq: number): Promise<ReviewBatch>
  /** 審查者：待審清單（資料庫依權限過濾） */
  queue(actor: string): Promise<unknown[]>
  ops(actor: string, id: number): Promise<unknown[] | null>
  returnBatch(actor: string, id: number, reason: string): Promise<ReviewBatch>
  /** 前後對照：動到的圖徵在正式資料與重做之後的樣子（本人或審查者） */
  diff(actor: string, id: number): Promise<{ features: FeatureDiff[]; truncated: boolean }>
  /** 核可：成功 {ok:true}；重做失敗時資料庫已退回並寫原因，回 {ok:false, error} */
  approve(actor: string, id: number): Promise<{ ok: boolean; error?: string; ms: number; batch?: Record<string, unknown> }>
  /** 自己還沒結束的匯入批次（匯入、撤銷匯入、處理差異；0139） */
  imports(actor: string): Promise<ReviewBatch[]>
  /** 這一批的通知寄給誰（edit.review_mail_to；0139） */
  mailTo(id: number, event: ReviewMailEvent): Promise<MailContact[]>
}

export type ReviewMailEvent = 'submitted' | 'approved' | 'returned'
export type MailContact = { username: string; displayName: string; email: string; locale: string | null }

const num = (b: Record<string, unknown>): ReviewBatch => ({ ...b, id: Number(b.id), status: String(b.status) })

export class PgReviewRepo implements ReviewRepo {
  constructor(private readonly pool: pg.Pool) {}

  private async tx<T>(actor: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      await c.query('SELECT core.set_actor($1)', [actor])
      const r = await fn(c)
      await c.query('COMMIT')
      return r
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      throw toReviewError(e)
    } finally {
      c.release()
    }
  }

  private async one(actor: string, sql: string, args: unknown[]): Promise<ReviewBatch> {
    return this.tx(actor, async (c) => num((await c.query(sql, args)).rows[0].j))
  }

  async enabled(): Promise<boolean> {
    return (await this.pool.query('SELECT core.review_on() AS on')).rows[0].on === true
  }

  async mine(actor: string) {
    return this.tx(actor, async (c) => {
      const m = (await c.query('SELECT edit.review_mine() AS j')).rows[0].j as Record<string, unknown> | null
      if (!m) return null
      const ops = (await c.query('SELECT edit.review_op_list($1) AS j', [m.id])).rows[0].j as unknown[] | null
      return { batch: num(m), ops: ops ?? [] }
    })
  }

  // 0144：資料庫先整批重做一次（做不出來就不讓送），順便和存好的比對
  async submit(actor: string, id: number, note: string | null) {
    const { cacheDiffers, ...b } = await this.one(actor, 'SELECT edit.review_submit($1, $2) AS j', [id, note])
    if (Number(cacheDiffers) > 0) logCacheDiffers(id, Number(cacheDiffers))
    return b as ReviewBatch
  }

  dropFrom(actor: string, id: number, seq: number) {
    return this.one(actor, 'SELECT edit.review_drop_from($1, $2) AS j', [id, seq])
  }

  withdraw(actor: string, id: number) {
    return this.one(actor, 'SELECT edit.review_withdraw($1) AS j', [id])
  }

  discard(actor: string, id: number) {
    return this.one(actor, 'SELECT edit.review_discard($1) AS j', [id])
  }

  async queue(actor: string) {
    return this.tx(actor, async (c) => ((await c.query('SELECT edit.review_queue() AS j')).rows[0].j as unknown[] | null) ?? [])
  }

  async ops(actor: string, id: number) {
    return this.tx(actor, async (c) => (await c.query('SELECT edit.review_op_list($1) AS j', [id])).rows[0].j as unknown[] | null)
  }

  returnBatch(actor: string, id: number, reason: string) {
    return this.one(actor, 'SELECT edit.review_return($1, $2) AS j', [id, reason])
  }

  async diff(actor: string, id: number) {
    const c = await this.pool.connect()
    try {
      return await reviewDiff(c, actor, id)
    } catch (e) {
      throw toReviewError(e)
    } finally {
      c.release()
    }
  }

  async imports(actor: string) {
    return this.tx(actor, async (c) => (((await c.query('SELECT edit.review_mine_imports() AS j')).rows[0].j as Record<string, unknown>[] | null) ?? []).map(num))
  }

  async mailTo(id: number, event: ReviewMailEvent) {
    const { rows } = await this.pool.query('SELECT * FROM edit.review_mail_to($1, $2)', [id, event])
    return rows.map((r) => ({ username: r.username, displayName: r.display_name, email: r.email, locale: r.locale }))
  }

  async approve(actor: string, id: number) {
    const t0 = Date.now()
    const r = await this.tx(actor, async (c) => (await c.query('SELECT edit.review_approve($1) AS j', [id])).rows[0].j as { ok: boolean; error?: string; batch?: Record<string, unknown> })
    return { ...r, ms: Date.now() - t0 }
  }
}
