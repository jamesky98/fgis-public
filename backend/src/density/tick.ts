// 依密度決定出現級的自動重算（0096；決策紀錄第 38 條 D3）：每分鐘呼叫資料庫 admin.density_tick() 一次。
// 要不要做、做什麼（存檔後安靜幾分鐘才重算附近、參數還沒套用先不做、每週排程或跳過）都在資料庫判斷，這裡只負責準時呼叫：
// - 上一次還沒跑完就跳過這一次（整批重算約 3 秒，不會疊起來）。
// - 有做事（重算、跳過、出錯）才寫 log；出錯的原因資料庫自己記在 core.density_state（後台「出現級」分頁看得到），
//   這裡連不上資料庫等呼叫失敗只能寫 log。
import type pg from 'pg'

export type TickLog = { info: (obj: object, msg: string) => void; error: (obj: object, msg: string) => void }
/** 資料庫回傳的結果：action 是 off、idle、waiting、pending、busy、save、schedule、skipped、error */
export type TickResult = { action: string } & Record<string, unknown>

/** 等鎖最多多久（見 densityTickOnce） */
export const LOCK_TIMEOUT = '1s'

/** 這些是「沒事」：不寫 log */
const QUIET = new Set(['off', 'idle', 'waiting', 'pending', 'busy'])

/** 呼叫一次（一個交易；異動紀錄與重算紀錄的操作者記成「自動重算」） */
export async function densityTickOnce(pool: Pick<pg.Pool, 'connect'>, log: TickLog): Promise<TickResult | null> {
  const c = await pool.connect()
  try {
    await c.query('BEGIN')
    // lock_timeout（2026-11-21）：admin.density_tick 先拿「重算中」的 advisory lock 再更新 core.density_state；
    // 別的交易（在 NAS 上跑的冒煙測試會整段鎖著那一列好幾分鐘）卡住時，這裡會一直抱著 advisory lock 等，
    // 冒煙測試第 258 項呼叫時只看得到 busy（實測：後端等 Lock:transactionid 數分鐘、第 258 項基準變紅）。
    // 卡住 1 秒就放棄（交易退回、鎖放掉），下一分鐘再試；平常沒有搶鎖，行為不變
    await c.query(`SELECT set_config('fgis.user', $1, true), set_config('fgis.reason', $2, true), set_config('lock_timeout', $3, true)`,
      ['（自動重算）', '依密度自動重算出現級', LOCK_TIMEOUT])
    const r = (await c.query(`SELECT admin.density_tick() AS r`)).rows[0].r as TickResult
    await c.query('COMMIT')
    if (r.action === 'error') log.error({ density: r }, '依密度自動重算失敗（已記在 core.density_state）')
    else if (!QUIET.has(r.action)) log.info({ density: r }, '依密度自動重算')
    return r
  } catch (e) {
    await c.query('ROLLBACK').catch(() => {})
    log.error({ err: e }, '依密度自動重算：呼叫資料庫失敗')
    return null
  } finally {
    c.release()
  }
}

/** 每 intervalMs 呼叫一次；回傳停止的函式。上一次還沒結束就跳過 */
export function startDensityTicker(
  pool: Pick<pg.Pool, 'connect'>, log: TickLog,
  opts: { intervalMs?: number; setTimer?: typeof setInterval; clearTimer?: typeof clearInterval } = {},
): () => void {
  const setTimer = opts.setTimer ?? setInterval
  const clearTimer = opts.clearTimer ?? clearInterval
  let running = false
  const timer = setTimer(() => {
    if (running) return
    running = true
    void densityTickOnce(pool, log).finally(() => {
      running = false
    })
  }, opts.intervalMs ?? 60_000)
  ;(timer as { unref?: () => void }).unref?.()
  return () => clearTimer(timer)
}
