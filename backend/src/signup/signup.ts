// 使用者自己申請帳號、邀請連結（0124；決策紀錄第 45 條）。0125 起申請與用邀請都要填 email（決策紀錄第 46 條）。
// 規則（開關、待核准上限、帳號名稱的格式與重複、邀請能不能用、email 的格式與重複）都在資料庫的函式裡；這裡只先擋輸入的形狀與密碼規則、算雜湊。
import type pg from 'pg'
import { passwordProblem } from '../auth/password.js'

export class SignupError extends Error {
  constructor(message: string, readonly status: 400 | 403 | 404 | 409 | 502 | 503) {
    super(message)
  }
}

export type Application = { id: number; username: string; displayName: string; note: string; email: string; appliedAt: string }
/** 核准、拒絕後寄通知用（email 確認過的才有） */
export type Applicant = { username: string; displayName: string; email: string | null; locale: string | null }
export type Invite = {
  id: number
  note: string | null
  groups: number[]
  createdBy: string
  createdAt: string
  expiresAt: string
  usedAt: string | null
  usedBy: string | null
  revokedAt: string | null
  revokedBy: string | null
  /** 邀請信寄出的時間（0125；email 不存） */
  mailedAt: string | null
}
export type InviteInfo = { expiresAt: string; groups: { code: string; name: string; nameEn: string | null }[] }

export interface SignupRepo {
  /** 公開申請有沒有打開（瀏覽頁要不要顯示「申請帳號」） */
  isOpen(): Promise<boolean>
  /** 申請（0125：要 email，確認信的權杖由呼叫端產生）；回傳申請的編號 */
  apply(a: NewApplication, passwordHash: string, tokenHash: Buffer): Promise<number>
  /** 確認信寄不出去時收回（還沒確認的才刪） */
  dropUnverified(id: number): Promise<void>
  list(actor: string): Promise<{ applications: Application[]; pendingMax: number; open: boolean }>
  /** 核准：回傳新帳號與寄通知要用的資料 */
  approve(actor: string, id: number): Promise<Applicant & { userId: number }>
  reject(actor: string, id: number): Promise<Applicant>
  /** 邀請信寄出了（只記時間） */
  inviteMailed(actor: string, id: number): Promise<void>
  createInvite(actor: string, tokenHash: Buffer, groups: number[], note: string | null): Promise<{ id: number; expiresAt: string }>
  listInvites(actor: string): Promise<Invite[]>
  revokeInvite(actor: string, id: number): Promise<void>
  /** 還能用的邀請；不能用回 null */
  checkInvite(tokenHash: Buffer): Promise<InviteInfo | null>
  /** 用邀請建帳號，同一個交易裡記下待確認的 email（0125）；回傳帳號編號 */
  redeemInvite(tokenHash: Buffer, u: { username: string; displayName: string; email: string }, passwordHash: string, emailTokenHash: Buffer, locale: string | null): Promise<number>
}
export type NewApplication = { username: string; displayName: string; note: string; email: string; locale: string | null }

// ---------------------------------------------------------------- 輸入
const USERNAME = /^[a-z0-9][a-z0-9._-]{2,31}$/ // 與 auth.app_user、auth.signup_application 的 CHECK 相同
type Problem = { error: string }
const problem = (error: string): Problem => ({ error })
export const isSignupProblem = (x: unknown): x is Problem => typeof x === 'object' && x !== null && 'error' in x

const text = (v: unknown, max: number): string | null => {
  if (typeof v !== 'string') return null
  const s = v.trim()
  return s && s.length <= max ? s : null
}

export type NewAccount = { username: string; displayName: string; password: string; email: string }

/** email 的形狀（細的規則在資料庫 auth.email_ok）：小寫、去頭尾空白 */
export function parseEmail(v: unknown): string | null {
  if (typeof v !== 'string') return null
  const e = v.trim().toLowerCase()
  return e.length <= 254 && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e) ? e : null
}
/** 介面語言（同資料庫 core.ui_locale_ok 的形狀）；不合就當沒給 */
export function parseLocale(v: unknown): string | null {
  return typeof v === 'string' && v.length <= 35 && /^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$/.test(v) ? v : null
}

/** 帳號名稱、顯示名稱（申請、邀請、用 Google 建立共用） */
export function parseNames(b: Record<string, unknown> | null | undefined): { username: string; displayName: string } | Problem {
  const username = typeof b?.username === 'string' ? b.username.trim().toLowerCase() : ''
  if (!USERNAME.test(username)) return problem('帳號名稱要 3～32 個字元，只能用小寫英文、數字與 . _ -，開頭要是英文或數字')
  const displayName = text(b?.displayName, 50)
  if (!displayName) return problem('顯示名稱要填，最多 50 個字')
  return { username, displayName }
}

/** 用 Google 建立帳號時預填的名稱（0142）：email 的 @ 前面換成能用的字元；湊不成就空白給使用者自己填 */
export function suggestUsername(email: string | null): string {
  const s = (email ?? '').split('@')[0]!.toLowerCase().replace(/\+.*$/, '').replace(/[^a-z0-9._-]/g, '').replace(/^[._-]+/, '').slice(0, 32)
  return USERNAME.test(s) ? s : ''
}

/** 帳號名稱、顯示名稱、密碼、email（申請與用邀請共用） */
export function parseNewAccount(b: Record<string, unknown> | undefined): NewAccount | Problem {
  const n = parseNames(b)
  if (isSignupProblem(n)) return n
  const { username, displayName } = n
  const password = typeof b?.password === 'string' ? b.password : ''
  const bad = passwordProblem(password, username)
  if (bad) return problem(bad)
  const email = parseEmail(b?.email)
  if (!email) return problem('請填有效的 email（例如 name@example.com）')
  return { username, displayName, password, email }
}

export function parseApplication(b: Record<string, unknown> | undefined): (NewAccount & { note: string; locale: string | null }) | Problem {
  const a = parseNewAccount(b)
  if (isSignupProblem(a)) return a
  const note = text(b?.note, 200)
  if (!note) return problem('申請說明要填（單位或用途），最多 200 個字')
  return { ...a, note, locale: parseLocale(b?.locale) }
}

/** 邀請的權杖：產生時是 32 bytes 的 base64url（43 個字元） */
export function parseToken(v: unknown): string | null {
  return typeof v === 'string' && /^[A-Za-z0-9_-]{43}$/.test(v) ? v : null
}

export type InviteInput = { groups: number[]; note: string | null; email: string | null; locale: string | null }
export function parseInviteInput(b: Record<string, unknown> | undefined): InviteInput | Problem {
  const g = b?.groups
  if (!Array.isArray(g) || g.length === 0 || g.length > 50 || !g.every((x) => Number.isSafeInteger(x) && x > 0)) {
    return problem('邀請至少要選一個群組')
  }
  const raw = b?.note
  if (raw !== undefined && raw !== null && typeof raw !== 'string') return problem('備註要是文字')
  const note = typeof raw === 'string' && raw.trim() ? raw.trim() : null
  if (note && note.length > 200) return problem('備註最多 200 個字')
  // 寄邀請信（0125）：email 選填、寄完不存
  const rawEmail = b?.email
  let email: string | null = null
  if (rawEmail !== undefined && rawEmail !== null && rawEmail !== '') {
    email = parseEmail(rawEmail)
    if (!email) return problem('請填有效的 email（例如 name@example.com）')
  }
  return { groups: [...new Set(g as number[])], note, email, locale: parseLocale(b?.locale) }
}

// ---------------------------------------------------------------- 資料庫
/** 資料庫擋下的（RAISE 的訊息直接給使用者看；唯一索引自己的英文訊息換成帳號名稱重複） */
export function toSignupError(e: unknown): unknown {
  const err = e as { code?: string; message?: string }
  const msg = err?.message ?? '資料不符合規則'
  if (err?.code === '23505') return new SignupError(/[一-鿿]/.test(msg) ? msg : '這個帳號名稱已有人使用', 409)
  if (err?.code === '42501') return new SignupError(msg, 403)
  if (err?.code === '23514' || err?.code === 'P0001') return new SignupError(msg, 400)
  if (err?.code === 'P0002') return new SignupError(msg, 404)
  return e
}

const iso = (d: Date | string | null): string | null => (d === null ? null : d instanceof Date ? d.toISOString() : d)

export class PgSignupRepo implements SignupRepo {
  constructor(private readonly pool: pg.Pool) {}

  private async tx<T>(actor: string, reason: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      await c.query(`SELECT set_config('fgis.user', $1, true), set_config('fgis.reason', $2, true)`, [actor, reason])
      const r = await fn(c)
      await c.query('COMMIT')
      return r
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      throw toSignupError(e)
    } finally {
      c.release()
    }
  }

  async isOpen() {
    const { rows } = await this.pool.query<{ open: boolean }>(`SELECT auth.signup_is_open() AS open`)
    return rows[0]?.open === true
  }

  async apply(a: NewApplication, passwordHash: string, tokenHash: Buffer) {
    return this.tx('', '申請帳號', async (c) => {
      const { rows } = await c.query<{ id: string }>(`SELECT auth.signup_apply($1, $2, $3, $4, $5, $6, $7) AS id`,
        [a.username, a.displayName, a.note, passwordHash, a.email, a.locale, tokenHash])
      return Number(rows[0].id)
    })
  }

  async dropUnverified(id: number) {
    await this.pool.query(`SELECT auth.signup_drop_unverified($1)`, [id])
  }

  async list(actor: string) {
    return this.tx(actor, '後台：列出帳號申請', async (c) => {
      const { rows } = await c.query(`SELECT * FROM admin.signup_list($1)`, [actor])
      const s = await c.query<{ key: string; value: string }>(
        `SELECT key, value FROM admin.settings() WHERE key IN ('auth.signup_open', 'auth.signup_pending_max')`,
      )
      const v = (k: string) => Number(s.rows.find((r) => r.key === k)?.value ?? 0)
      return {
        applications: rows.map((r) => ({
          id: Number(r.id), username: r.username, displayName: r.display_name, note: r.note, email: r.email, appliedAt: iso(r.applied_at)!,
        })),
        pendingMax: v('auth.signup_pending_max'),
        open: v('auth.signup_open') === 1,
      }
    })
  }

  async approve(actor: string, id: number) {
    return this.tx(actor, '後台：核准帳號申請', async (c) => {
      const { rows } = await c.query(`SELECT * FROM admin.signup_approve($1, $2)`, [actor, id])
      const r = rows[0]
      return { userId: Number(r.user_id), username: r.username, displayName: r.display_name, email: r.email, locale: r.locale }
    })
  }

  async reject(actor: string, id: number) {
    return this.tx(actor, '後台：拒絕帳號申請', async (c) => {
      const { rows } = await c.query(`SELECT * FROM admin.signup_reject($1, $2)`, [actor, id])
      const r = rows[0]
      return { username: r.username, displayName: r.display_name, email: r.email, locale: r.locale }
    })
  }

  async inviteMailed(actor: string, id: number) {
    await this.tx(actor, '後台：寄出邀請信', (c) => c.query(`SELECT admin.invite_mailed($1, $2)`, [actor, id]))
  }

  async createInvite(actor: string, tokenHash: Buffer, groups: number[], note: string | null) {
    return this.tx(actor, '後台：產生邀請連結', async (c) => {
      const { rows } = await c.query(`SELECT * FROM admin.invite_create($1, $2, $3::bigint[], $4)`, [actor, tokenHash, groups, note])
      return { id: Number(rows[0].id), expiresAt: iso(rows[0].expires_at)! }
    })
  }

  async listInvites(actor: string) {
    return this.tx(actor, '後台：列出邀請連結', async (c) => {
      const { rows } = await c.query(`SELECT * FROM admin.invite_list($1)`, [actor])
      return rows.map((r) => ({
        id: Number(r.id),
        note: r.note,
        groups: (r.group_ids as string[]).map(Number),
        createdBy: r.created_by,
        createdAt: iso(r.created_at)!,
        expiresAt: iso(r.expires_at)!,
        usedAt: iso(r.used_at),
        usedBy: r.used_by,
        revokedAt: iso(r.revoked_at),
        revokedBy: r.revoked_by,
        mailedAt: iso(r.mailed_at),
      }))
    })
  }

  async revokeInvite(actor: string, id: number) {
    await this.tx(actor, '後台：作廢邀請連結', (c) => c.query(`SELECT admin.invite_revoke($1, $2)`, [actor, id]))
  }

  async checkInvite(tokenHash: Buffer) {
    const { rows } = await this.pool.query(`SELECT * FROM auth.invite_check($1)`, [tokenHash])
    return rows[0] ? { expiresAt: iso(rows[0].expires_at)!, groups: rows[0].groups } : null
  }

  async redeemInvite(tokenHash: Buffer, u: { username: string; displayName: string; email: string }, passwordHash: string, emailTokenHash: Buffer, locale: string | null) {
    // 操作者由資料庫設成新帳號自己（auth.invite_redeem）；email 不合規則時帳號也不建（同一個交易）；
    // 介面語言記進帳號（0126：之後寄給這個帳號的信照它）
    return this.tx('', '用邀請連結建立帳號', async (c) => {
      const { rows } = await c.query<{ id: string }>(`SELECT auth.invite_redeem($1, $2, $3, $4, $5) AS id`, [tokenHash, u.username, u.displayName, passwordHash, locale])
      const uid = Number(rows[0].id)
      await c.query(`SELECT * FROM auth.email_request($1, $2, $3)`, [uid, u.email, emailTokenHash])
      return uid
    })
  }
}
