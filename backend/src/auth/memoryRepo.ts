// 測試用：記憶體版 AuthRepo（行為對應 pgRepo.ts）。
// 帳號可以照舊給原本的角色（role）：沒給權限時換成 0115 的內建群組那一組展開後的權限（LEGACY_ROLE_PERMISSIONS）
import { LEGACY_ROLE_PERMISSIONS, type LegacyRole } from './roles.js'
import type { AuthRepo, SessionUser, UserRecord } from './service.js'

export type MemoryUser = Omit<UserRecord, 'permissions' | 'groups'> & {
  role?: LegacyRole
  permissions?: string[]
  groups?: UserRecord['groups']
}
const full = (u: MemoryUser): UserRecord => ({
  ...u,
  permissions: u.permissions ?? (u.role ? LEGACY_ROLE_PERMISSIONS[u.role] : []),
  groups: u.groups ?? (u.role ? [{ code: u.role === 'admin' ? 'sysadmin' : u.role, name: u.role, nameEn: null }] : []),
})

type Session = { tokenHash: Buffer; userId: number; expiresAt: Date; ip?: string }

export class MemoryAuthRepo implements AuthRepo {
  users: MemoryUser[] = []
  sessions: Session[] = []
  passwordChangesBy: string[] = []
  /** 申請中（0124）：帳號名稱 → 密碼雜湊；email 還沒確認的（0125）放 unverifiedApplications */
  pendingApplications = new Map<string, string>()
  unverifiedApplications = new Set<string>()

  async findPendingApplication(username: string) {
    const hash = this.pendingApplications.get(username)
    return hash ? { hash, verified: !this.unverifiedApplications.has(username) } : null
  }

  async findUserByUsername(username: string) {
    const u = this.users.find((x) => x.username === username)
    return u ? full(u) : null
  }

  async findUserById(id: number) {
    const u = this.users.find((x) => x.id === id)
    return u ? full(u) : null
  }

  async recordLoginFailure(userId: number, maxFailures: number, lockUntil: Date, now: Date) {
    const u = this.users.find((x) => x.id === userId)!
    const expired = u.lockedUntil !== null && u.lockedUntil <= now
    u.failedCount = expired ? 1 : u.failedCount + 1
    u.lockedUntil = u.failedCount >= maxFailures ? lockUntil : null
    return u.failedCount
  }

  async recordLoginSuccess(userId: number) {
    const u = this.users.find((x) => x.id === userId)!
    u.failedCount = 0
    u.lockedUntil = null
  }

  async recordExternalLogin() {
    // 記憶體版沒有最後登入時間；失敗次數與鎖定不動
  }

  async createSession(s: { userId: number; tokenHash: Buffer; expiresAt: Date; ip?: string }) {
    this.sessions.push({ tokenHash: s.tokenHash, userId: s.userId, expiresAt: s.expiresAt, ip: s.ip })
  }

  async findSession(tokenHash: Buffer, now: Date): Promise<SessionUser | null> {
    const s = this.sessions.find((x) => x.tokenHash.equals(tokenHash) && x.expiresAt > now)
    if (!s) return null
    const u = full(this.users.find((x) => x.id === s.userId)!)
    return {
      id: u.id, username: u.username, displayName: u.displayName, permissions: u.permissions, groups: u.groups, status: u.status,
      mustChangePassword: u.mustChangePassword, locale: u.locale ?? null, localSrid: u.localSrid ?? null,
      email: u.email ?? null, emailPending: u.emailPending ?? null, mustSetEmail: u.mustSetEmail === true,
    }
  }

  async deleteSession(tokenHash: Buffer) {
    this.sessions = this.sessions.filter((x) => !x.tokenHash.equals(tokenHash))
  }

  async deleteUserSessions(userId: number, keep?: Buffer) {
    this.sessions = this.sessions.filter((x) => x.userId !== userId || (keep !== undefined && x.tokenHash.equals(keep)))
  }

  async setLocalSrid(username: string, srid: number | null) {
    this.users.find((x) => x.username === username)!.localSrid = srid
  }

  async setPassword(userId: number, passwordHash: string, actor: string, keep?: Buffer) {
    const u = this.users.find((x) => x.id === userId)!
    u.passwordHash = passwordHash
    u.mustChangePassword = false
    this.passwordChangesBy.push(actor)
    await this.deleteUserSessions(userId, keep)
  }
}
