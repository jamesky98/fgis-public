// 外部登入的綁定（0141；決策紀錄第 50 條）。規則（一個外部帳號只綁一人、停用的找不到、唯一的登入方式不能解除）
// 都在資料庫的 auth.identity_*；這裡只呼叫、轉成給使用者看的錯誤。
import type pg from 'pg'
import { SignupError, toSignupError } from '../signup/signup.js'

/** 之後加其他登入方式：這裡、資料庫的 external_identity_provider_ck、各自的 token 驗證 */
export type Provider = 'google'
export type Identity = { provider: Provider; email: string | null; linkedAt: string }

/** 用外部帳號建立帳號（0142；決策紀錄第 50 條第 5 節） */
export type NewIdentityUser = {
  provider: Provider; subject: string; email: string | null; emailTrusted: boolean
  username: string; displayName: string; locale: string | null; emailTokenHash: Buffer
}
export type SignupState = 'ok' | 'closed' | 'bound' | 'email_taken'

export interface IdentityRepo {
  /** 能不能建立帳號；email 只給能擔保的（不能擔保的給 null，不拿來試有沒有這個帳號） */
  signupState(provider: Provider, subject: string, trustedEmail: string | null): Promise<SignupState>
  /** 建立檢視者帳號並綁定；回帳號編號。開關、上限、名稱、email 重複都由資料庫擋 */
  signup(a: NewIdentityUser): Promise<number>
  /** 這個外部帳號綁的使用中帳號；沒綁、停用都回 null */
  findUser(provider: Provider, subject: string): Promise<number | null>
  list(userId: number): Promise<Identity[]>
  /** passwordHash：剛驗過的那一份；資料庫鎖住帳號後再比，密碼被換過就擋 */
  link(userId: number, provider: Provider, subject: string, email: string | null, passwordHash: string): Promise<void>
  unlink(userId: number, provider: Provider): Promise<void>
}

export class PgIdentityRepo implements IdentityRepo {
  constructor(private readonly pool: pg.Pool) {}

  private async q<T extends pg.QueryResultRow>(sql: string, args: unknown[]) {
    try {
      return (await this.pool.query<T>(sql, args)).rows
    } catch (e) {
      throw toSignupError(e)
    }
  }

  async findUser(provider: Provider, subject: string) {
    const [r] = await this.q<{ id: string | null }>(`SELECT auth.identity_user($1, $2) AS id`, [provider, subject])
    return r?.id == null ? null : Number(r.id)
  }

  async signupState(provider: Provider, subject: string, trustedEmail: string | null) {
    const [r] = await this.q<{ s: SignupState }>(`SELECT auth.identity_signup_state($1, $2, $3) AS s`, [provider, subject, trustedEmail])
    return r!.s
  }

  async signup(a: NewIdentityUser) {
    const [r] = await this.q<{ id: string }>(`SELECT auth.identity_signup($1, $2, $3, $4, $5, $6, $7, $8) AS id`,
      [a.provider, a.subject, a.email, a.emailTrusted, a.username, a.displayName, a.locale, a.emailTokenHash])
    return Number(r!.id)
  }

  async list(userId: number) {
    const rows = await this.q<{ provider: Provider; email: string | null; linked_at: Date }>(`SELECT * FROM auth.identity_list($1)`, [userId])
    return rows.map((r) => ({ provider: r.provider, email: r.email, linkedAt: r.linked_at.toISOString() }))
  }

  async link(userId: number, provider: Provider, subject: string, email: string | null, passwordHash: string) {
    await this.q(`SELECT auth.identity_link($1, $2, $3, $4, $5)`, [userId, provider, subject, email, passwordHash])
  }

  async unlink(userId: number, provider: Provider) {
    await this.q(`SELECT auth.identity_unlink($1, $2)`, [userId, provider])
  }
}

/** 測試用：行為對應資料庫的函式（只做測試會走到的部分） */
export class MemoryIdentityRepo implements IdentityRepo {
  rows: { userId: number; provider: Provider; subject: string; email: string | null }[] = []
  constructor(private readonly isActive: (userId: number) => boolean = () => true, private readonly hashOf?: (userId: number) => string | null) {}

  async findUser(provider: Provider, subject: string) {
    const r = this.rows.find((x) => x.provider === provider && x.subject === subject)
    return r && this.isActive(r.userId) ? r.userId : null
  }
  /** 建立帳號（0142）：open 是開關；create 由測試把帳號放進記憶體版的 AuthRepo */
  open = false
  takenEmails: string[] = []
  created: NewIdentityUser[] = []
  create?: (a: NewIdentityUser) => number
  async signupState(provider: Provider, subject: string, trustedEmail: string | null): Promise<SignupState> {
    if (!this.open) return 'closed'
    if (this.rows.some((x) => x.provider === provider && x.subject === subject)) return 'bound'
    return trustedEmail && this.takenEmails.includes(trustedEmail) ? 'email_taken' : 'ok'
  }
  async signup(a: NewIdentityUser) {
    const s = await this.signupState(a.provider, a.subject, a.email)
    if (s === 'closed') throw new SignupError('目前沒有開放用 Google 建立帳號', 400)
    if (s === 'bound') throw new SignupError('這個外部帳號已經綁定其他使用者', 409)
    if (s === 'email_taken') throw new SignupError('這個 Google 帳號的 email 已有帳號使用：請先用原本的帳號登入，再從帳號選單的「登入方式」綁定', 409)
    this.created.push(a)
    const userId = this.create!(a)
    this.rows.push({ userId, provider: a.provider, subject: a.subject, email: a.email })
    return userId
  }
  async list(userId: number) {
    return this.rows.filter((x) => x.userId === userId).map((x) => ({ provider: x.provider, email: x.email, linkedAt: '2026-12-26T00:00:00.000Z' }))
  }
  async link(userId: number, provider: Provider, subject: string, email: string | null, passwordHash: string) {
    if (this.hashOf && this.hashOf(userId) !== passwordHash) throw new SignupError('密碼剛剛換過，請重新登入再綁定', 403)
    if (this.rows.some((x) => x.userId === userId && x.provider === provider)) throw new SignupError('已經綁定過這種登入方式：要換帳號請先解除', 409)
    if (this.rows.some((x) => x.provider === provider && x.subject === subject)) throw new SignupError('這個外部帳號已經綁定其他使用者', 409)
    this.rows.push({ userId, provider, subject, email })
  }
  async unlink(userId: number, provider: Provider) {
    const i = this.rows.findIndex((x) => x.userId === userId && x.provider === provider)
    if (i < 0) throw new SignupError('沒有綁定這種登入方式', 404)
    this.rows.splice(i, 1)
  }
}
