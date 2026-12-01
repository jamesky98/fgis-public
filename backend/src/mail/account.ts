// 帳號的 email、確認連結、忘記密碼（0125；決策紀錄第 46 條）。
// 規則（格式、重複、一分鐘與五分鐘內不重寄、連結的期限與只能用一次、通知寄給誰）都在資料庫的函式；這裡只呼叫、轉成給使用者看的錯誤。
import type pg from 'pg'
import { SignupError, toSignupError } from '../signup/signup.js'

export type Contact = { username: string; displayName: string; email: string; locale: string | null }
export type Verified = {
  purpose: 'user_email' | 'application'
  userId: number | null
  applicationId: number | null
  email: string
  username: string
  displayName: string
  note: string | null
  locale: string | null
}

export interface AccountMailRepo {
  /** 填或改 email：記下待確認的；回傳寄確認信要用的資料 */
  requestEmail(userId: number, email: string, tokenHash: Buffer): Promise<Contact>
  /** 點確認連結 */
  verifyEmail(tokenHash: Buffer): Promise<Verified>
  /** 忘記密碼：找不到帳號、email 沒確認、5 分鐘內寄過都回 null（呼叫端一律回同一個訊息） */
  requestReset(who: string, tokenHash: Buffer): Promise<(Contact & { userId: number }) | null>
  /** 重設連結還能不能用：能用回帳號名稱 */
  resetCheck(tokenHash: Buffer): Promise<{ username: string; expiresAt: string } | null>
  /** 用重設連結設新密碼：回傳帳號名稱 */
  resetConfirm(tokenHash: Buffer, passwordHash: string): Promise<string>
  /** 通知寄給誰：系統管理者（資料庫 auth.notify_recipients） */
  notifyRecipients(): Promise<Contact[]>
  /** 自己的聯絡資料（後台寄測試信給自己） */
  userContact(username: string): Promise<{ userId: number; displayName: string; email: string | null; locale: string | null } | null>
}

const iso = (d: Date | string) => (d instanceof Date ? d.toISOString() : d)
const contact = (r: Record<string, unknown>): Contact => ({
  username: r.username as string, displayName: r.display_name as string, email: r.email as string, locale: (r.locale as string | null) ?? null,
})

export class PgAccountMailRepo implements AccountMailRepo {
  constructor(private readonly pool: pg.Pool) {}

  private async q<T extends pg.QueryResultRow>(sql: string, args: unknown[]) {
    try {
      return (await this.pool.query<T>(sql, args)).rows
    } catch (e) {
      throw toSignupError(e)
    }
  }

  async requestEmail(userId: number, email: string, tokenHash: Buffer) {
    const rows = await this.q(`SELECT * FROM auth.email_request($1, $2, $3)`, [userId, email, tokenHash])
    return contact(rows[0])
  }

  async verifyEmail(tokenHash: Buffer): Promise<Verified> {
    const rows = await this.q(`SELECT * FROM auth.email_verify($1)`, [tokenHash])
    const r = rows[0]
    if (!r) throw new SignupError('這個確認連結已經失效（過期或用過）', 404)
    return {
      purpose: r.purpose, userId: r.user_id === null ? null : Number(r.user_id), applicationId: r.application_id === null ? null : Number(r.application_id),
      email: r.email, username: r.username, displayName: r.display_name, note: r.note, locale: r.locale,
    }
  }

  async requestReset(who: string, tokenHash: Buffer) {
    const rows = await this.q(`SELECT * FROM auth.reset_request($1, $2)`, [who, tokenHash])
    return rows[0] ? { ...contact(rows[0]), userId: Number(rows[0].user_id) } : null
  }

  async resetCheck(tokenHash: Buffer) {
    const rows = await this.q(`SELECT * FROM auth.reset_check($1)`, [tokenHash])
    return rows[0] ? { username: rows[0].username as string, expiresAt: iso(rows[0].expires_at as Date) } : null
  }

  async resetConfirm(tokenHash: Buffer, passwordHash: string) {
    const rows = await this.q<{ u: string }>(`SELECT auth.reset_confirm($1, $2) AS u`, [tokenHash, passwordHash])
    return rows[0].u
  }

  async notifyRecipients() {
    return (await this.q(`SELECT * FROM auth.notify_recipients()`, [])).map(contact)
  }

  async userContact(username: string) {
    const rows = await this.q(`SELECT * FROM auth.user_contact($1)`, [username])
    const r = rows[0]
    return r ? { userId: Number(r.user_id), displayName: r.display_name, email: r.email, locale: r.locale } : null
  }
}

/** 測試用：行為對應資料庫的函式（只做測試會走到的部分） */
export class MemoryAccountMailRepo implements AccountMailRepo {
  /** 帳號：編號 → 資料（email 是確認過的） */
  users = new Map<number, { username: string; displayName: string; email: string | null; locale: string | null; admin?: boolean }>()
  tokens: { purpose: 'user_email' | 'application' | 'reset'; hash: Buffer; userId?: number; applicationId?: number; email?: string; used: boolean; expiresAt: Date }[] = []
  applications = new Map<number, { username: string; displayName: string; note: string; email: string; locale: string | null; verified: boolean }>()
  passwords = new Map<number, string>()

  async requestEmail(userId: number, email: string, tokenHash: Buffer) {
    const u = this.users.get(userId)
    if (!u) throw new SignupError('找不到這個帳號', 404)
    const e = email.trim().toLowerCase()
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e)) throw new SignupError('請填有效的 email（例如 name@example.com）', 400)
    if ([...this.users].some(([id, x]) => id !== userId && x.email === e)) throw new SignupError('這個 email 已有其他帳號使用', 409)
    this.tokens = this.tokens.filter((t) => !(t.purpose === 'user_email' && t.userId === userId && !t.used))
    this.tokens.push({ purpose: 'user_email', hash: tokenHash, userId, email: e, used: false, expiresAt: new Date(Date.now() + 86400_000) })
    return { username: u.username, displayName: u.displayName, email: e, locale: u.locale }
  }

  async verifyEmail(tokenHash: Buffer): Promise<Verified> {
    const t = this.tokens.find((x) => x.hash.equals(tokenHash) && x.purpose !== 'reset')
    if (!t || t.used || t.expiresAt <= new Date()) throw new SignupError('這個確認連結已經失效（過期或用過）', 404)
    t.used = true
    if (t.purpose === 'user_email') {
      const u = this.users.get(t.userId!)!
      u.email = t.email!
      return { purpose: 'user_email', userId: t.userId!, applicationId: null, email: t.email!, username: u.username, displayName: u.displayName, note: null, locale: u.locale }
    }
    const a = this.applications.get(t.applicationId!)!
    a.verified = true
    return { purpose: 'application', userId: null, applicationId: t.applicationId!, email: a.email, username: a.username, displayName: a.displayName, note: a.note, locale: a.locale }
  }

  async requestReset(who: string, tokenHash: Buffer) {
    const w = who.trim().toLowerCase()
    const hit = [...this.users].find(([, u]) => u.email && (u.username === w || u.email === w))
    if (!hit) return null
    const [userId, u] = hit
    this.tokens.push({ purpose: 'reset', hash: tokenHash, userId, used: false, expiresAt: new Date(Date.now() + 3600_000) })
    return { userId, username: u.username, displayName: u.displayName, email: u.email!, locale: u.locale }
  }

  private usableReset(tokenHash: Buffer) {
    return this.tokens.find((x) => x.hash.equals(tokenHash) && x.purpose === 'reset' && !x.used && x.expiresAt > new Date())
  }

  async resetCheck(tokenHash: Buffer) {
    const t = this.usableReset(tokenHash)
    return t ? { username: this.users.get(t.userId!)!.username, expiresAt: t.expiresAt.toISOString() } : null
  }

  async resetConfirm(tokenHash: Buffer, passwordHash: string) {
    const t = this.usableReset(tokenHash)
    if (!t) throw new SignupError('這個重設密碼的連結已經失效（過期或用過）', 404)
    t.used = true
    this.passwords.set(t.userId!, passwordHash)
    return this.users.get(t.userId!)!.username
  }

  async notifyRecipients() {
    return [...this.users.values()].filter((u) => u.admin && u.email).map((u) => ({ username: u.username, displayName: u.displayName, email: u.email!, locale: u.locale }))
  }

  async userContact(username: string) {
    const hit = [...this.users].find(([, u]) => u.username === username)
    return hit ? { userId: hit[0], displayName: hit[1].displayName, email: hit[1].email, locale: hit[1].locale } : null
  }
}
