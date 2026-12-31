// 登入、session、權限檢查的邏輯（不直接碰資料庫：資料庫存取經 AuthRepo，測試時換成記憶體版）。
import { burnPasswordCheck, hashPassword, passwordProblem, verifyPassword } from './password.js'
import { hasPermission, type Permission } from './roles.js'
import { hashSessionToken, newSessionToken } from './tokens.js'

export type UserRecord = {
  id: number
  username: string
  displayName: string
  /** 有效權限（展開後；0115 的 auth.user_permissions） */
  permissions: string[]
  /** 所屬的群組（顯示用：帳號選單、說明） */
  groups: UserGroupRef[]
  status: 'active' | 'disabled'
  mustChangePassword: boolean
  passwordHash: string | null // 外部帳號登入的人可以沒有密碼
  failedCount: number
  lockedUntil: Date | null
  /** 介面語言（0108；null＝依瀏覽器） */
  locale?: string | null
  /** 操作用的當地坐標系統（0130；null＝自動） */
  localSrid?: number | null
  /** 確認過的 email（0125；決策紀錄第 46 條） */
  email?: string | null
  /** 待確認的 email（最新一封確認信） */
  emailPending?: string | null
  /** 還沒填 email（確認過的、待確認的都沒有）：登入後只能先填（資料庫 auth.user_email_state） */
  mustSetEmail?: boolean
}

export type UserGroupRef = { code: string; name: string; nameEn: string | null }

export type SessionUser = Pick<UserRecord, 'id' | 'username' | 'displayName' | 'permissions' | 'groups' | 'status' | 'mustChangePassword' | 'locale' | 'localSrid'
  | 'email' | 'emailPending' | 'mustSetEmail'>

export interface AuthRepo {
  findUserByUsername(username: string): Promise<UserRecord | null>
  findUserById(id: number): Promise<UserRecord | null>
  /** 失敗次數 +1；達上限就鎖定到 lockUntil；鎖定已過期（以 now 判斷）就從 1 重新計數。回傳新的失敗次數 */
  recordLoginFailure(userId: number, maxFailures: number, lockUntil: Date, now: Date): Promise<number>
  recordLoginSuccess(userId: number, at: Date): Promise<void>
  /** 外部帳號登入：只記最後登入時間，不清密碼的失敗次數與鎖定（鎖定是防猜密碼，不能靠另一種登入方式解開） */
  recordExternalLogin(userId: number, at: Date): Promise<void>
  createSession(s: { userId: number; tokenHash: Buffer; expiresAt: Date; userAgent?: string; ip?: string }): Promise<void>
  /** 沒過期的 session 與它的使用者；過期或不存在回傳 null */
  findSession(tokenHash: Buffer, now: Date): Promise<SessionUser | null>
  deleteSession(tokenHash: Buffer): Promise<void>
  /** 刪除這個使用者的 session（keep 給定時保留那一個：改密碼後讓其他裝置登出、自己這台不登出） */
  deleteUserSessions(userId: number, keep?: Buffer): Promise<void>
  /** 設定新密碼、清除「須改密碼」、刪除 keep 以外的 session——同一個交易；actor 記進異動紀錄 */
  setPassword(userId: number, passwordHash: string, actor: string, keep?: Buffer): Promise<void>
  setLocalSrid(username: string, srid: number | null): Promise<void>
  /** 還在申請中（0124：核准前沒有帳號）的密碼雜湊與 email 確認過沒有（0125）；沒有這件申請回 null */
  findPendingApplication(username: string): Promise<{ hash: string; verified: boolean } | null>
}

export type AuthOptions = {
  sessionTtlMs: number
  maxFailures: number
  lockMs: number
  now: () => Date
}

export const DEFAULT_AUTH_OPTIONS: AuthOptions = {
  sessionTtlMs: 12 * 3600 * 1000,
  maxFailures: 5,
  lockMs: 15 * 60 * 1000,
  now: () => new Date(),
}

export type LoginResult =
  | { ok: true; token: string; expiresAt: Date; user: PublicUser }
  | { ok: false; reason: 'invalid' | 'locked' | 'pending' | 'unverified' }

export type PublicUser = {
  username: string; displayName: string; permissions: string[]; groups: UserGroupRef[]; mustChangePassword: boolean; locale: string | null; localSrid: number | null
  email: string | null; emailPending: string | null; mustSetEmail: boolean
}

export type CheckResult =
  | { status: 204; user: string; permissions: string[] }
  | { status: 401 }
  | { status: 403; reason: 'must_change_password' | 'must_set_email' | 'forbidden' }

const toPublic = (u: SessionUser): PublicUser => ({
  username: u.username,
  displayName: u.displayName,
  permissions: u.permissions,
  groups: u.groups,
  mustChangePassword: u.mustChangePassword,
  locale: u.locale ?? null,
  localSrid: u.localSrid ?? null,
  email: u.email ?? null,
  emailPending: u.emailPending ?? null,
  mustSetEmail: u.mustSetEmail === true,
})

export class AuthService {
  private opts: AuthOptions

  constructor(private repo: AuthRepo, opts: Partial<AuthOptions> = {}) {
    this.opts = { ...DEFAULT_AUTH_OPTIONS, ...opts }
  }

  /**
   * 登入。帳號不存在、停用、密碼錯回 invalid；鎖定中回 locked（鎖定期間密碼對了也不能登入）。
   * 對外 app.ts 把兩者回成同一個狀態碼與訊息：不同的回應會透露帳號是否存在（審查 L9，使用者決定一律同一個訊息）。
   */
  async login(usernameRaw: string, password: string, meta: { userAgent?: string; ip?: string } = {}): Promise<LoginResult> {
    const username = usernameRaw.trim().toLowerCase()
    const now = this.opts.now()
    const user = await this.repo.findUserByUsername(username)
    if (!user) {
      // 還在申請中（0124）：密碼也對才說「尚待核准」（email 還沒確認的說「先去收信」，0125）——
      // 密碼錯的照舊同一個訊息，不透露這個名稱有沒有人申請過
      const pending = await this.repo.findPendingApplication(username)
      if (pending && (await verifyPassword(pending.hash, password))) return { ok: false, reason: pending.verified ? 'pending' : 'unverified' }
      if (!pending) await burnPasswordCheck(password)
      return { ok: false, reason: 'invalid' }
    }
    if (!user.passwordHash) {
      await burnPasswordCheck(password)
      return { ok: false, reason: 'invalid' }
    }
    if (user.lockedUntil && user.lockedUntil > now) {
      await burnPasswordCheck(password)
      return { ok: false, reason: 'locked' }
    }
    const good = await verifyPassword(user.passwordHash, password)
    if (!good || user.status !== 'active') {
      if (!good) await this.repo.recordLoginFailure(user.id, this.opts.maxFailures, new Date(now.getTime() + this.opts.lockMs), now)
      return { ok: false, reason: 'invalid' }
    }
    await this.repo.recordLoginSuccess(user.id, now)
    return this.openSession(user, now, meta)
  }

  private async openSession(user: UserRecord, now: Date, meta: { userAgent?: string; ip?: string }) {
    const token = newSessionToken()
    const expiresAt = new Date(now.getTime() + this.opts.sessionTtlMs)
    await this.repo.createSession({ userId: user.id, tokenHash: hashSessionToken(token), expiresAt, ...meta })
    return { ok: true as const, token, expiresAt, user: toPublic(user) }
  }

  /**
   * 外部帳號（Google）登入：呼叫端已驗過 ID token、找到綁定的帳號（決策紀錄第 50 條）。session、權限、
   * 「先改密碼」「先填 email」的關卡都和密碼登入相同。密碼鎖定中也能登入（鎖定是防猜密碼）
   */
  async loginExternal(userId: number, meta: { userAgent?: string; ip?: string } = {}): Promise<LoginResult> {
    const user = await this.repo.findUserById(userId)
    if (!user || user.status !== 'active') return { ok: false, reason: 'invalid' }
    const now = this.opts.now()
    await this.repo.recordExternalLogin(user.id, now)
    return this.openSession(user, now, meta)
  }

  /** 有沒有密碼：用 Google 建立的帳號（0142）還沒設過密碼時沒有 */
  async hasPassword(userId: number): Promise<boolean> {
    return !!(await this.repo.findUserById(userId))?.passwordHash
  }

  /** 已登入的人再輸入一次目前的密碼（綁定外部帳號前）；錯的次數和登入一起算、一起鎖定。
   *  對的話回剛驗過的雜湊：綁定時資料庫再比一次，中間密碼被重設就不綁 */
  async confirmPassword(userId: number, password: string): Promise<string | null> {
    const now = this.opts.now()
    const user = await this.repo.findUserById(userId)
    if (!user?.passwordHash || (user.lockedUntil && user.lockedUntil > now)) {
      await burnPasswordCheck(password)
      return null
    }
    if (await verifyPassword(user.passwordHash, password)) return user.passwordHash
    await this.repo.recordLoginFailure(user.id, this.opts.maxFailures, new Date(now.getTime() + this.opts.lockMs), now)
    return null
  }

  async logout(token: string | undefined): Promise<void> {
    if (token) await this.repo.deleteSession(hashSessionToken(token))
  }

  /** 目前登入的使用者；沒登入、session 過期、帳號停用都回傳 null */
  async currentUser(token: string | undefined): Promise<SessionUser | null> {
    if (!token) return null
    const u = await this.repo.findSession(hashSessionToken(token), this.opts.now())
    if (!u || u.status !== 'active') return null
    return u
  }

  async me(token: string | undefined): Promise<PublicUser | null> {
    const u = await this.currentUser(token)
    return u ? toPublic(u) : null
  }

  setLocalSrid(username: string, srid: number | null): Promise<void> {
    return this.repo.setLocalSrid(username, srid)
  }

  /**
   * 給 nginx auth_request 與各 API 的檢查：這個 session 有沒有 required 這種權限（0115 起看群組給的權限）。
   * 「必須先改密碼」「必須先填 email」（0125）在這裡擋（不是只擋畫面，CLAUDE.md 第四節）。
   */
  /** required 給陣列時，有其中任一種就算（0122：臨時圖層的讀入要 temp_edit 或 temp_export） */
  async check(token: string | undefined, required: Permission | readonly Permission[]): Promise<CheckResult> {
    const u = await this.currentUser(token)
    if (!u) return { status: 401 }
    if (u.mustChangePassword) return { status: 403, reason: 'must_change_password' }
    if (u.mustSetEmail) return { status: 403, reason: 'must_set_email' }
    if (!hasPermission(u.permissions, required)) return { status: 403, reason: 'forbidden' }
    return { status: 204, user: u.username, permissions: u.permissions }
  }

  /** 改密碼：要提供目前的密碼；成功後其他裝置的 session 全部登出，這一台保留 */
  async changePassword(
    token: string | undefined,
    current: string,
    next: string,
  ): Promise<{ ok: true } | { ok: false; status: 401 | 400; message: string }> {
    const s = await this.currentUser(token)
    if (!s) return { ok: false, status: 401, message: '尚未登入' }
    const user = await this.repo.findUserById(s.id)
    if (user && !user.passwordHash) return { ok: false, status: 400, message: '這個帳號還沒有密碼：請登出後用登入視窗的「忘記密碼？」設定' }
    if (!user?.passwordHash || !(await verifyPassword(user.passwordHash, current))) {
      return { ok: false, status: 400, message: '目前的密碼不正確' }
    }
    const problem = passwordProblem(next, user.username)
    if (problem) return { ok: false, status: 400, message: problem }
    if (await verifyPassword(user.passwordHash, next)) return { ok: false, status: 400, message: '新密碼不可與目前的密碼相同' }
    await this.repo.setPassword(user.id, await hashPassword(next), user.username, hashSessionToken(token!))
    return { ok: true }
  }
}
