// 登入狀態（決策紀錄第 13、15 條）。
// 訪客與登入者看同一套圖磚；登入（有檢視權限）才能查詢屬性。
// 權限（0115；決策紀錄第 44 條）：帳號加入群組，有效權限＝所屬群組給的（後端展開過隱含關係，這裡照用）。
// 真正的權限在 nginx（auth_request）與後端擋，這裡只決定畫面上顯示什麼——前端藏起來不算數（CLAUDE.md 第四節）。
// session 放在 HttpOnly cookie：前端讀不到也不存權杖，請求同源會自動帶上。
import { englishNames, locale, serverText, t } from '@/shared/i18n'
import { readonly, ref, watch } from 'vue'
import { localPref } from './localPref'

/** 可以授權給群組的權限（後台群組頁的清單與順序；0122 一般編輯拆成四種，edit 不在這裡） */
export const PERMISSIONS = [
  'view', 'view_r', 'temp_edit', 'temp_export', 'feat_edit', 'feat_export', 'edit_r',
  'review', 'review_r', 'admin', 'admin_r', 'gis', 'gis_r',
] as const
/** 有效權限：可以授權的，加上算出來的 edit（四種編輯任一＝能進編輯頁；資料庫 auth.expand_permissions） */
export type Permission = (typeof PERMISSIONS)[number] | 'edit'
export type GroupRef = { code: string; name: string; nameEn: string | null }
export type User = {
  username: string; displayName: string
  /** 有效權限（展開後） */
  permissions: readonly string[]
  groups: readonly GroupRef[]
  mustChangePassword: boolean
  /** 操作用的當地坐標系統（0130；null＝自動）；舊後端沒有這一欄 */
  localSrid?: number | null
  /** 確認過的 email、待確認的（0125；決策紀錄第 46 條）；舊後端沒有這幾欄 */
  email?: string | null
  emailPending?: string | null
  /** 還沒填 email：登入後只能先填（後端也擋） */
  mustSetEmail?: boolean
}

/** 這個帳號有沒有這種權限（只決定畫面；真正的權限在 nginx 與後端） */
export function can(u: User | null | undefined, p: Permission): boolean {
  return !!u && u.permissions.includes(p)
}

/** 權限的名稱（語言檔 perm.*） */
export function permName(p: string): string {
  switch (p) {
    case 'view': return t('perm.view')
    case 'view_r': return t('perm.viewR')
    case 'edit': return t('perm.edit')
    case 'edit_r': return t('perm.editR')
    case 'temp_edit': return t('perm.tempEdit')
    case 'temp_export': return t('perm.tempExport')
    case 'feat_edit': return t('perm.featEdit')
    case 'feat_export': return t('perm.featExport')
    case 'review': return t('perm.review')
    case 'review_r': return t('perm.reviewR')
    case 'admin': return t('perm.admin')
    case 'admin_r': return t('perm.adminR')
    case 'gis': return t('perm.gis')
    case 'gis_r': return t('perm.gisR')
    default: return p
  }
}

/** 群組的名稱：英文介面用英文名稱（沒有就用中文） */
export const groupName = (g: { name: string; nameEn: string | null }) => (englishNames() && g.nameEn ? g.nameEn : g.name)

/** 帳號選單、頁首顯示的身分：所屬群組的名稱；沒有群組時說明 */
export function accountLabel(u: User): string {
  return u.groups.length ? u.groups.map(groupName).join(t('common.listSep')) : t('perm.noGroup')
}

type Fetch = typeof fetch

const user = ref<User | null>(null)
const ready = ref(false)
// 登入、登出、改設定都經過 user：當地坐標系統跟著它（沒登入＝自動）
watch(user, (u) => { localPref.value = u?.localSrid ?? null }, { flush: 'sync' })

async function readMessage(res: Response): Promise<string> {
  try {
    const j = (await res.json()) as { message?: string }
    return j.message ? serverText(j.message) : t('common.error', { status: res.status })
  } catch {
    return t('common.error', { status: res.status })
  }
}

/** 建立一組登入操作；f 可換成假的 fetch 供測試 */
export function createAuthApi(f: Fetch = (...a) => fetch(...a)) {
  const post = (url: string, body?: unknown) =>
    f(url, {
      method: 'POST',
      credentials: 'same-origin',
      headers: body === undefined ? {} : { 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    })

  return {
    /** 目前登入的使用者；沒登入回 null */
    async me(): Promise<User | null> {
      const res = await f('/api/auth/me', { credentials: 'same-origin', cache: 'no-store' })
      if (res.status === 401) return null
      if (!res.ok) throw new Error(await readMessage(res))
      return ((await res.json()) as { user: User }).user
    },
    async login(username: string, password: string): Promise<User> {
      const res = await post('/api/auth/login', { username, password })
      if (!res.ok) throw new Error(await readMessage(res))
      return ((await res.json()) as { user: User }).user
    },
    async logout(): Promise<void> {
      await post('/api/auth/logout')
    },
    async setLocalSrid(srid: number | null): Promise<void> {
      const res = await f('/api/auth/local-crs', {
        method: 'PUT', credentials: 'same-origin', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ srid }),
      })
      if (!res.ok) throw new Error(await readMessage(res))
    },
    async changePassword(current: string, next: string): Promise<void> {
      const res = await post('/api/auth/password', { current, next })
      if (!res.ok) throw new Error(await readMessage(res))
    },
    /** 公開申請有沒有打開（0124）；問不到（舊後端、網路）當成沒打開 */
    async signupOpen(): Promise<boolean> {
      try {
        const res = await f('/api/auth/signup', { credentials: 'same-origin', cache: 'no-store' })
        return res.ok && ((await res.json()) as { open?: boolean }).open === true
      } catch {
        return false
      }
    },
    /** 送出申請；成功回後端的說明（0125：確認信寄到哪裡）。介面語言一起送：確認信、核准通知用這個語言 */
    async apply(a: SignupInput & { note: string }): Promise<string> {
      const res = await post('/api/auth/signup', { ...a, locale: locale() })
      if (!res.ok) throw new Error(await readMessage(res))
      return serverText(((await res.json()) as { message: string }).message)
    },
    /** 邀請連結還能不能用：能用回到期時間與會給的群組，不能用丟出後端的說明 */
    async inviteCheck(token: string): Promise<InviteInfo> {
      const res = await post('/api/auth/invite/check', { token })
      if (!res.ok) throw new Error(await readMessage(res))
      return (await res.json()) as InviteInfo
    },
    /** 用邀請連結建帳號，建好就登入；回傳登入的使用者與 email 的確認信寄出了沒有 */
    async inviteAccept(token: string, a: SignupInput): Promise<{ user: User | null; emailSent: boolean }> {
      const res = await post('/api/auth/invite/accept', { token, ...a, locale: locale() })
      if (!res.ok) throw new Error(await readMessage(res))
      const j = (await res.json()) as { user: User | null; emailSent?: boolean }
      return { user: j.user, emailSent: j.emailSent === true }
    },
    /** 填或改 email（0125）：寄確認信；sent＝false 是記下了但信寄不出去（帳號照常能用） */
    async setEmail(email: string): Promise<{ sent: boolean; message: string }> {
      const res = await post('/api/auth/email', { email })
      if (!res.ok) throw new Error(await readMessage(res))
      const j = (await res.json()) as { sent: boolean; message: string }
      return { sent: j.sent, message: serverText(j.message) }
    },
    /** 點信裡的確認連結 */
    async verifyEmail(token: string): Promise<{ purpose: 'user_email' | 'application'; message: string }> {
      const res = await post('/api/auth/email/verify', { token })
      if (!res.ok) throw new Error(await readMessage(res))
      const j = (await res.json()) as { purpose: 'user_email' | 'application'; message: string }
      return { purpose: j.purpose, message: serverText(j.message) }
    },
    /** 忘記密碼：有沒有這個帳號都回同一句 */
    async forgotPassword(who: string): Promise<string> {
      const res = await post('/api/auth/password-reset', { who })
      if (!res.ok) throw new Error(await readMessage(res))
      return serverText(((await res.json()) as { message: string }).message)
    },
    /** 重設連結還能不能用：能用回帳號名稱 */
    async resetCheck(token: string): Promise<{ username: string; expiresAt: string }> {
      const res = await post('/api/auth/password-reset/check', { token })
      if (!res.ok) throw new Error(await readMessage(res))
      return (await res.json()) as { username: string; expiresAt: string }
    },
    /** Google 登入（0141；決策紀錄第 50 條）：Client ID 與這個瀏覽器的 nonce；沒啟用回 null。問不到時丟錯 */
    async googleConfig(): Promise<{ clientId: string; nonce: string } | null> {
      const res = await f('/api/auth/google', { credentials: 'same-origin', cache: 'no-store' })
      if (res.status === 404) return null // 舊後端
      if (!res.ok) throw new Error(await readMessage(res))
      const j = (await res.json()) as { enabled?: boolean; clientId?: string; nonce?: string }
      return j.enabled && j.clientId && j.nonce ? { clientId: j.clientId, nonce: j.nonce } : null
    },
    async googleLogin(credential: string): Promise<User> {
      const res = await post('/api/auth/google/login', { credential })
      if (!res.ok) {
        // 沒有帳號、但可以用 Google 建立（0142）：後端帶預填的內容，登入對話窗換成建立帳號的表單
        const { signup } = (await res.clone().json().catch(() => ({}))) as { signup?: GoogleSignup }
        const message = await readMessage(res)
        throw signup ? new GoogleSignupNeeded(message, signup) : new Error(message)
      }
      return ((await res.json()) as { user: User }).user
    },
    /** 用 Google 建立檢視者帳號（0142），建好就登入 */
    async googleSignup(credential: string, a: { username: string; displayName: string }): Promise<User | null> {
      const res = await post('/api/auth/google/signup', { credential, ...a, locale: locale() })
      if (!res.ok) throw new Error(await readMessage(res))
      return ((await res.json()) as { user: User | null }).user
    },
    /** 自己綁定的外部登入 */
    async identities(): Promise<{ identities: Identity[]; hasPassword?: boolean }> {
      const res = await f('/api/auth/identities', { credentials: 'same-origin', cache: 'no-store' })
      if (!res.ok) throw new Error(await readMessage(res))
      return (await res.json()) as { identities: Identity[]; hasPassword?: boolean }
    },
    async linkGoogle(credential: string, password: string): Promise<Identity[]> {
      const res = await post('/api/auth/google/link', { credential, password })
      if (!res.ok) throw new Error(await readMessage(res))
      return ((await res.json()) as { identities: Identity[] }).identities
    },
    async unlinkGoogle(): Promise<Identity[]> {
      const res = await f('/api/auth/google/link', { method: 'DELETE', credentials: 'same-origin' })
      if (!res.ok) throw new Error(await readMessage(res))
      return ((await res.json()) as { identities: Identity[] }).identities
    },
    async resetConfirm(token: string, password: string): Promise<void> {
      const res = await post('/api/auth/password-reset/confirm', { token, password })
      if (!res.ok) throw new Error(await readMessage(res))
    },
  }
}

/** 綁定的外部登入（0141）；email 是對方帳號的，只供辨認 */
export type Identity = { provider: string; email: string | null; linkedAt: string }
/** 用 Google 建立帳號時預填的內容（0142） */
export type GoogleSignup = { username: string; displayName: string; email: string | null }
export class GoogleSignupNeeded extends Error {
  constructor(message: string, readonly signup: GoogleSignup) {
    super(message)
  }
}
export type SignupInput = { username: string; displayName: string; password: string; email: string }
export type InviteInfo = { expiresAt: string; groups: GroupRef[] }

/**
 * 邀請連結 /#invite=<權杖>（0124；決策紀錄第 45 條）：權杖放在 # 後面，不會送到伺服器的存取紀錄。
 * 取出權杖並回傳拿掉它之後的 hash（地圖畫面 #map=… 照留）；沒有權杖回 token＝null
 */
export function splitInviteHash(hash: string): { token: string | null; rest: string } {
  return splitHashToken(hash, 'invite')
}

/** 信裡的連結（0125）：/#verify=…（確認 email）、/#reset=…（重設密碼）、/#invite=…（邀請） */
export type HashTokenKey = 'invite' | 'verify' | 'reset'
export function splitHashToken(hash: string, key: HashTokenKey): { token: string | null; rest: string } {
  const m = new RegExp(`(?:^#|&)${key}=([A-Za-z0-9_-]{43})(?=&|$)`).exec(hash)
  if (!m) return { token: null, rest: hash }
  const parts = hash.replace(/^#/, '').split('&').filter((p) => !p.startsWith(`${key}=`))
  return { token: m[1], rest: parts.length ? '#' + parts.join('&') : '' }
}

const api = createAuthApi()

export function useAuth() {
  return {
    user: readonly(user),
    /** 已向後端確認過登入狀態（避免載入中誤顯示「訪客」） */
    ready: readonly(ready),
    async refresh() {
      try {
        user.value = await api.me()
      } catch {
        user.value = null
      } finally {
        ready.value = true
      }
    },
    async login(username: string, password: string) {
      user.value = await api.login(username, password)
      return user.value
    },
    async googleLogin(credential: string) {
      user.value = await api.googleLogin(credential)
      return user.value
    },
    async googleSignup(credential: string, a: { username: string; displayName: string }) {
      const u = await api.googleSignup(credential, a)
      if (u) user.value = u
      return u
    },
    async logout() {
      await api.logout()
      user.value = null
    },
    /** 當地坐標系統：存到帳號，這一頁立刻生效 */
    async setLocalSrid(srid: number | null) {
      await api.setLocalSrid(srid)
      if (user.value) user.value = { ...user.value, localSrid: srid }
    },
    async changePassword(current: string, next: string) {
      await api.changePassword(current, next)
      if (user.value) user.value = { ...user.value, mustChangePassword: false }
    },
    signupOpen: () => api.signupOpen(),
    apply: (a: SignupInput & { note: string }) => api.apply(a),
    inviteCheck: (token: string) => api.inviteCheck(token),
    /** 用邀請建帳號：建好就是登入狀態 */
    async inviteAccept(token: string, a: SignupInput) {
      const r = await api.inviteAccept(token, a)
      if (r.user) user.value = r.user
      return r
    },
    /** 填或改 email：成功後重新讀登入狀態（待確認的 email、「先填 email」解除） */
    async setEmail(email: string) {
      const r = await api.setEmail(email)
      try {
        user.value = await api.me()
      } catch {
        // 讀不到就照舊；下次重新整理會更新
      }
      return r
    },
    /** 點確認連結；這台登入著的話重新讀狀態（email 生效） */
    async verifyEmail(token: string) {
      const r = await api.verifyEmail(token)
      if (user.value) {
        try {
          user.value = await api.me()
        } catch {
          // 照舊
        }
      }
      return r
    },
    forgotPassword: (who: string) => api.forgotPassword(who),
    resetCheck: (token: string) => api.resetCheck(token),
    /** 重設密碼後所有裝置都登出了（後端同一個交易刪 session），這台也變成沒登入 */
    async resetConfirm(token: string, password: string) {
      await api.resetConfirm(token, password)
      user.value = null
    },
  }
}

/** 可以查詢屬性（有檢視權限、已改過臨時密碼、填過 email） */
export function canQuery(u: User | null): boolean {
  return can(u, 'view') && !u!.mustChangePassword && !u!.mustSetEmail
}

/**
 * 登入後要回到的頁面（nginx 導回時帶 next=原網址）。只接受站內路徑，
 * 擋掉 //evil.example、https://…、/\\evil 這類會被瀏覽器當成外部網址的寫法（開放重導向）。
 */
export function safeNext(next: string | null | undefined): string | null {
  if (!next || !next.startsWith('/') || next.startsWith('//') || next.startsWith('/\\')) return null
  if (/[\r\n]/.test(next)) return null
  return next
}
