// 系統寄信（0125；決策紀錄第 46 條）：用 SMTP 寄純文字信（設定見 config.ts 的 mailConfig；Gmail＋應用程式密碼）。
// 每一封都記進資料庫的寄信紀錄（auth.mail_log：只記種類、對象編號、成功與否，不記收件地址），
// 失敗不能只寫 log（使用者全域設定「驗證與回報」）：後台看得到最近的紀錄與原因，/api/health 只帶最後一次成功、失敗的時間（訪客也讀得到，不含地址與錯誤原文）。
import { createTransport } from 'nodemailer'
import type pg from 'pg'
import type { MailConfig } from '../config.js'
import { renderMail, type MailKind, type MailParams } from './templates.js'

/** 寄出一封信（測試換成記憶體版） */
export interface MailTransport {
  send(m: { to: string; subject: string; text: string }): Promise<void>
}

export class SmtpTransport implements MailTransport {
  private readonly t: ReturnType<typeof createTransport>
  constructor(private readonly cfg: MailConfig) {
    this.t = createTransport({
      host: cfg.host,
      port: cfg.port,
      secure: cfg.port === 465, // 465 一開始就加密；587 用 STARTTLS（requireTLS：沒加密就不送帳密）
      requireTLS: cfg.port !== 465,
      auth: { user: cfg.user, pass: cfg.password },
      connectionTimeout: 15_000,
      greetingTimeout: 15_000,
      socketTimeout: 30_000,
    })
  }
  async send(m: { to: string; subject: string; text: string }) {
    await this.t.sendMail({ from: { name: 'fGIS', address: this.cfg.from }, to: m.to, subject: m.subject, text: m.text })
  }
}

export class MemoryTransport implements MailTransport {
  sent: { to: string; subject: string; text: string }[] = []
  failWith: string | null = null
  async send(m: { to: string; subject: string; text: string }) {
    if (this.failWith) throw new Error(this.failWith)
    this.sent.push(m)
  }
}

/** 寄信紀錄（資料庫 auth.mail_log_add、admin.mail_log） */
export interface MailLogRepo {
  add(kind: MailKind, refId: number | null, ok: boolean, error: string | null): Promise<void>
  list(actor: string, limit: number): Promise<MailLogRow[]>
}
export type MailLogRow = { id: number; kind: MailKind; refId: number | null; ok: boolean; error: string | null; sentAt: string }

export class PgMailLogRepo implements MailLogRepo {
  constructor(private readonly pool: pg.Pool) {}
  async add(kind: MailKind, refId: number | null, ok: boolean, error: string | null) {
    await this.pool.query(`SELECT auth.mail_log_add($1, $2, $3, $4)`, [kind, refId, ok, error])
  }
  async list(actor: string, limit: number) {
    const { rows } = await this.pool.query(`SELECT * FROM admin.mail_log($1, $2)`, [actor, limit])
    return rows.map((r) => ({
      id: Number(r.id), kind: r.kind, refId: r.ref_id === null ? null : Number(r.ref_id), ok: r.ok, error: r.error,
      sentAt: (r.sent_at as Date).toISOString(),
    }))
  }
}

export class MemoryMailLogRepo implements MailLogRepo {
  rows: MailLogRow[] = []
  async add(kind: MailKind, refId: number | null, ok: boolean, error: string | null) {
    this.rows.unshift({ id: this.rows.length + 1, kind, refId, ok, error, sentAt: new Date().toISOString() })
  }
  async list(_actor: string, limit: number) {
    return this.rows.slice(0, limit)
  }
}

export type MailStatus = {
  enabled: boolean
  /** 寄件的帳號（後台顯示；不含密碼） */
  from: string | null
  lastOkAt: string | null
  lastError: string | null
  lastErrorAt: string | null
}

export type SendResult = { ok: true } | { ok: false; error: string }

/** 錯誤訊息只留第一行、截短（SMTP 的回應可能很長；不含帳密） */
const shortError = (e: unknown) => String(e instanceof Error ? e.message : e).split('\n')[0].slice(0, 300)

export class Mailer {
  private status: MailStatus
  /** 信裡連結的網址（MAIL_LINK_ORIGIN） */
  readonly linkOrigin: string

  constructor(
    private readonly transport: MailTransport | null,
    private readonly log: MailLogRepo,
    opts: { linkOrigin: string; from: string | null; onError?: (kind: MailKind, error: string) => void },
  ) {
    this.linkOrigin = opts.linkOrigin
    this.onError = opts.onError
    this.status = { enabled: transport !== null, from: transport ? opts.from : null, lastOkAt: null, lastError: null, lastErrorAt: null }
  }
  private readonly onError?: (kind: MailKind, error: string) => void

  get enabled() {
    return this.transport !== null
  }

  /** 完整的狀態：只給後台（/api/admin/mail，要管理權限） */
  getStatus(): MailStatus {
    return { ...this.status }
  }

  /** 給 /api/health（訪客也讀得到）：不含寄件地址；失敗原因也不給，SMTP 的錯誤原文常帶收件人的地址 */
  getPublicStatus(): Pick<MailStatus, 'enabled' | 'lastOkAt' | 'lastErrorAt'> {
    const { enabled, lastOkAt, lastErrorAt } = this.status
    return { enabled, lastOkAt, lastErrorAt }
  }

  /** 連結：/#<鍵>=<權杖>（權杖放在 # 後面，不會進伺服器的存取紀錄） */
  link(key: 'verify' | 'reset' | 'invite', token: string) {
    return `${this.linkOrigin}/#${key}=${token}`
  }

  /** 寄一封並記紀錄；不丟例外（呼叫端依結果決定怎麼回應） */
  async send<K extends MailKind>(kind: K, to: string, locale: string | null | undefined, params: MailParams[K], refId: number | null = null): Promise<SendResult> {
    if (!this.transport) {
      const error = '系統寄信還沒設定（SMTP_USER、SMTP_PASSWORD）'
      await this.record(kind, refId, false, error)
      return { ok: false, error }
    }
    try {
      const m = renderMail(kind, locale, params)
      await this.transport.send({ to, ...m })
      this.status.lastOkAt = new Date().toISOString()
      await this.record(kind, refId, true, null)
      return { ok: true }
    } catch (e) {
      const error = shortError(e)
      this.status.lastError = error
      this.status.lastErrorAt = new Date().toISOString()
      this.onError?.(kind, error)
      await this.record(kind, refId, false, error)
      return { ok: false, error }
    }
  }

  private async record(kind: MailKind, refId: number | null, ok: boolean, error: string | null) {
    try {
      await this.log.add(kind, refId, ok, error)
    } catch (e) {
      // 紀錄寫不進去也不能讓寄信的回應失敗；狀態仍留在 /api/health
      this.onError?.(kind, `寄信紀錄寫不進資料庫：${shortError(e)}`)
    }
  }

  async logs(actor: string, limit = 50) {
    return this.log.list(actor, limit)
  }
}
