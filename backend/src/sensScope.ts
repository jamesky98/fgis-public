// 機敏的讀取範圍（0118 core.sens_scope()；決策紀錄第 44 條 P3）。
// 資料庫預設「只有公開的」：沒設 fgis.sens_scope 時，api 函式與 pub view 看不到機敏圖徵、受限欄位沒有值。
// 有進階檢視（view_r）的請求要看得到全部：在交易裡 set_config(..., true)，交易結束就失效，不會留在連線池的連線上。
import type pg from 'pg'

/** all＝看得到機敏圖徵與受限欄位（有 view_r 的請求）；undefined＝只有公開的（預設） */
export type SensScope = 'all' | undefined

export const SET_SENS_ALL = "SELECT set_config('fgis.sens_scope', 'all', true)"

/** 依範圍查詢：all 時開唯讀交易、先設範圍再查；否則照舊直接查 */
export async function scopedQuery<R extends pg.QueryResultRow = pg.QueryResultRow>(
  pool: pg.Pool,
  scope: SensScope,
  text: string,
  values?: unknown[],
): Promise<pg.QueryResult<R>> {
  if (scope !== 'all') return pool.query<R>(text, values)
  const c = await pool.connect()
  try {
    await c.query('BEGIN READ ONLY')
    await c.query(SET_SENS_ALL)
    const r = await c.query<R>(text, values)
    await c.query('COMMIT')
    return r
  } catch (e) {
    await c.query('ROLLBACK').catch(() => undefined)
    throw e
  } finally {
    c.release()
  }
}

/**
 * 以操作者身分讀（0120 core.set_actor：依他有沒有 view_r 設定看得到機敏的範圍）。編輯頁的讀取用：沒給 actor 時照舊直接查（只有公開的）
 */
export async function readAs<R extends pg.QueryResultRow = pg.QueryResultRow>(
  pool: pg.Pool,
  actor: string | undefined,
  text: string,
  values?: unknown[],
): Promise<pg.QueryResult<R>> {
  if (!actor) return pool.query<R>(text, values)
  const c = await pool.connect()
  try {
    await c.query('BEGIN READ ONLY')
    await c.query('SELECT core.set_actor($1)', [actor])
    const r = await c.query<R>(text, values)
    await c.query('COMMIT')
    return r
  } catch (e) {
    await c.query('ROLLBACK').catch(() => undefined)
    throw e
  } finally {
    c.release()
  }
}
