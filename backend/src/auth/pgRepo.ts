// AuthRepo 的 PostgreSQL 實作（auth schema，migration 0015）。以 fgis_app 角色連線。
import { isIP } from 'node:net'
import type pg from 'pg'
import type { AuthRepo, SessionUser, UserGroupRef, UserRecord } from './service.js'

type Row = {
  id: string
  username: string
  display_name: string
  permissions: string[] | null
  groups: UserGroupRef[] | null
  status: UserRecord['status']
  must_change_password: boolean
  password_hash: string | null
  failed_count: number | null
  locked_until: Date | null
  locale: string | null
  local_srid: number | null
  email: string | null
  email_pending: string | null
  must_set_email: boolean | null
}

/** 有效權限與群組（0115）：權限展開在資料庫，這裡照讀 */
const PERM_COLS = `auth.user_permissions(u.id) AS permissions,
  (SELECT COALESCE(json_agg(json_build_object('code', g.code, 'name', g.name_zh, 'nameEn', g.name_en) ORDER BY g.builtin DESC, g.id), '[]')
   FROM auth.user_group_member m JOIN auth.user_group g ON g.id = m.group_id WHERE m.user_id = u.id) AS groups`

/** email 的狀態（0125）：確認過的、待確認的、要不要先填——規則在資料庫 auth.user_email_state */
const EMAIL_COLS = `e.email, e.pending AS email_pending, e.must_set AS must_set_email`
const EMAIL_JOIN = `CROSS JOIN LATERAL auth.user_email_state(u.id) e`

const USER_SQL = `
  SELECT u.id, u.username, u.display_name, ${PERM_COLS}, u.status, u.must_change_password, u.locale, u.local_srid, ${EMAIL_COLS},
         c.password_hash, l.failed_count, l.locked_until
  FROM auth.app_user u
  ${EMAIL_JOIN}
  LEFT JOIN auth.password_credential c ON c.user_id = u.id
  LEFT JOIN auth.login_state l ON l.user_id = u.id`

const toUser = (r: Row): UserRecord => ({
  id: Number(r.id),
  username: r.username,
  displayName: r.display_name,
  permissions: r.permissions ?? [],
  groups: r.groups ?? [],
  status: r.status,
  mustChangePassword: r.must_change_password,
  passwordHash: r.password_hash,
  failedCount: r.failed_count ?? 0,
  lockedUntil: r.locked_until,
  locale: r.locale,
  localSrid: r.local_srid,
  email: r.email,
  emailPending: r.email_pending,
  mustSetEmail: r.must_set_email === true,
})

export class PgAuthRepo implements AuthRepo {
  constructor(private pool: pg.Pool) {}

  async findUserByUsername(username: string) {
    const { rows } = await this.pool.query<Row>(`${USER_SQL} WHERE u.username = $1`, [username])
    return rows[0] ? toUser(rows[0]) : null
  }

  async findPendingApplication(username: string) {
    const { rows } = await this.pool.query<{ password_hash: string; verified: boolean }>(`SELECT * FROM auth.signup_pending($1)`, [username])
    return rows[0] ? { hash: rows[0].password_hash, verified: rows[0].verified } : null
  }

  async findUserById(id: number) {
    const { rows } = await this.pool.query<Row>(`${USER_SQL} WHERE u.id = $1`, [id])
    return rows[0] ? toUser(rows[0]) : null
  }

  async recordLoginFailure(userId: number, maxFailures: number, lockUntil: Date, now: Date) {
    // 一條 UPSERT 做完（同時送出的失敗請求不會互相蓋掉計數）；鎖定已過期就從 1 重新計數。
    // 「現在」用 service 給的 now（$4），不用資料庫的 now()：判斷鎖定與算 lockUntil 用同一個時鐘（審查 M2）
    const { rows } = await this.pool.query<{ failed_count: number }>(
      `INSERT INTO auth.login_state AS l (user_id, failed_count, locked_until)
       VALUES ($1, 1, CASE WHEN 1 >= $2 THEN $3::timestamptz END)
       ON CONFLICT (user_id) DO UPDATE SET
         failed_count = CASE WHEN l.locked_until IS NOT NULL AND l.locked_until <= $4 THEN 1 ELSE l.failed_count + 1 END,
         locked_until = CASE
           WHEN (CASE WHEN l.locked_until IS NOT NULL AND l.locked_until <= $4 THEN 1 ELSE l.failed_count + 1 END) >= $2
           THEN $3::timestamptz ELSE NULL END
       RETURNING failed_count`,
      [userId, maxFailures, lockUntil, now],
    )
    return rows[0].failed_count
  }

  async recordLoginSuccess(userId: number, at: Date) {
    await this.pool.query(
      `INSERT INTO auth.login_state (user_id, failed_count, locked_until, last_login_at) VALUES ($1, 0, NULL, $2)
       ON CONFLICT (user_id) DO UPDATE SET failed_count = 0, locked_until = NULL, last_login_at = $2`,
      [userId, at],
    )
  }

  async recordExternalLogin(userId: number, at: Date) {
    await this.pool.query(
      `INSERT INTO auth.login_state (user_id, last_login_at) VALUES ($1, $2)
       ON CONFLICT (user_id) DO UPDATE SET last_login_at = $2`,
      [userId, at],
    )
  }

  async createSession(s: { userId: number; tokenHash: Buffer; expiresAt: Date; userAgent?: string; ip?: string }) {
    await this.pool.query(
      `INSERT INTO auth.session (token_hash, user_id, expires_at, user_agent, ip) VALUES ($1, $2, $3, $4, $5::inet)`,
      // IP 格式不合（代理送來 unknown 等）就存 NULL，不讓 ::inet 轉型失敗變成登入 500；user_agent 截斷
      [s.tokenHash, s.userId, s.expiresAt, s.userAgent?.slice(0, 512) ?? null, s.ip && isIP(s.ip) ? s.ip : null],
    )
  }

  async findSession(tokenHash: Buffer, now: Date): Promise<SessionUser | null> {
    // 每個 /auth/check（地圖的每個 WFS 請求）都會走這裡：只讀需要的欄位，不讀密碼雜湊與登入狀態（審查 L7）
    const { rows } = await this.pool.query<Row>(
      `SELECT u.id, u.username, u.display_name, ${PERM_COLS}, u.status, u.must_change_password, u.locale, u.local_srid, ${EMAIL_COLS},
              NULL AS password_hash, NULL AS failed_count, NULL AS locked_until
       FROM auth.session s JOIN auth.app_user u ON u.id = s.user_id
       ${EMAIL_JOIN}
       WHERE s.token_hash = $1 AND s.expires_at > $2`,
      [tokenHash, now],
    )
    if (!rows[0]) return null
    // 最後使用時間：每 5 分鐘最多更新一次，不讓每個圖磚／WFS 請求都寫資料庫
    await this.pool.query(
      `UPDATE auth.session SET last_seen_at = now() WHERE token_hash = $1 AND last_seen_at < now() - interval '5 minutes'`,
      [tokenHash],
    )
    const u = toUser(rows[0])
    return {
      id: u.id, username: u.username, displayName: u.displayName, permissions: u.permissions, groups: u.groups, status: u.status,
      mustChangePassword: u.mustChangePassword, locale: u.locale, localSrid: u.localSrid, email: u.email, emailPending: u.emailPending, mustSetEmail: u.mustSetEmail,
    }
  }

  async deleteSession(tokenHash: Buffer) {
    await this.pool.query(`DELETE FROM auth.session WHERE token_hash = $1`, [tokenHash])
  }

  async deleteUserSessions(userId: number, keep?: Buffer) {
    await this.pool.query(`DELETE FROM auth.session WHERE user_id = $1 AND ($2::bytea IS NULL OR token_hash <> $2)`, [userId, keep ?? null])
  }

  async setLocalSrid(username: string, srid: number | null) {
    const client = await this.pool.connect()
    try {
      await client.query('BEGIN')
      await client.query(`SELECT set_config('fgis.user', $1, true), set_config('fgis.reason', '設定當地坐標系統', true)`, [username])
      await client.query('UPDATE auth.app_user SET local_srid = $2 WHERE username = $1', [username, srid])
      await client.query('COMMIT')
    } catch (e) {
      await client.query('ROLLBACK')
      throw e
    } finally {
      client.release()
    }
  }

  async setPassword(userId: number, passwordHash: string, actor: string, keep?: Buffer) {
    const client = await this.pool.connect()
    try {
      await client.query('BEGIN')
      // 異動紀錄的操作者（core.current_actor 讀 fgis.user）
      await client.query(`SELECT set_config('fgis.user', $1, true), set_config('fgis.reason', '改密碼', true)`, [actor])
      await client.query(
        `INSERT INTO auth.password_credential (user_id, password_hash, changed_at) VALUES ($1, $2, now())
         ON CONFLICT (user_id) DO UPDATE SET password_hash = EXCLUDED.password_hash, changed_at = now()`,
        [userId, passwordHash],
      )
      await client.query(`UPDATE auth.app_user SET must_change_password = false WHERE id = $1 AND must_change_password`, [userId])
      // 其他裝置登出：與改密碼同一個交易，不會「密碼改了、舊 session 還在」（審查 M6）
      await client.query(`DELETE FROM auth.session WHERE user_id = $1 AND ($2::bytea IS NULL OR token_hash <> $2)`, [userId, keep ?? null])
      await client.query('COMMIT')
    } catch (e) {
      await client.query('ROLLBACK')
      throw e
    } finally {
      client.release()
    }
  }
}
