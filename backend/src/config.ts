// 設定一律取自環境變數（compose 由 deploy/.env 帶入；密碼不寫進檔案）。
// 資料庫連線用 node-postgres 標準的 PGHOST、PGPORT、PGDATABASE、PGUSER、PGPASSWORD。
import { parseGoogleClientId } from '@jamesky98/google-login-server'
import { parseOriginList } from './origin.js'

export type Config = {
  port: number
  publicOrigin: string
  /** 同源以外另外允許的來源（EXTRA_ALLOWED_ORIGINS，逗號分隔；例如開發用的網址） */
  extraAllowedOrigins: string[]
  sessionTtlHours: number
  /** Martin 的內部網址；有設定才啟用編輯後清除圖磚快取（決策紀錄第 17 條） */
  martinUrl: string | null
  /** 語言的索引目錄（前端建置產生的 i18n/catalog.json；compose 把前端的檔案掛到 /app/web，0108） */
  i18nCatalogPath: string
  /** 系統寄信（0125；決策紀錄第 46 條）：帳號與應用程式密碼都有填才啟用；null＝沒設定（不寄信） */
  mail: MailConfig | null
  /** 信裡連結的網址（MAIL_LINK_ORIGIN，預設 PUBLIC_ORIGIN）：NAS 測試站的 PUBLIC_ORIGIN 是區網網址，信要給外面的人點 */
  mailLinkOrigin: string
  /** 「關於」頁的營運者、聯絡信箱、原始碼網址（0128；決策紀錄第 47 條） */
  site: SiteInfo
  /** 用 Google 帳號登入（0141；決策紀錄第 50 條）：Google Cloud 的 OAuth Client ID；null＝沒設定（不提供） */
  googleClientId: string | null
}

export type MailConfig = { host: string; port: number; user: string; password: string; from: string }

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const missing = ['PGHOST', 'PGDATABASE', 'PGUSER', 'PGPASSWORD', 'PUBLIC_ORIGIN'].filter((k) => !env[k])
  if (missing.length) throw new Error(`缺少環境變數：${missing.join(', ')}`)
  const publicOrigin = env.PUBLIC_ORIGIN!.replace(/\/+$/, '')
  return {
    port: Number(env.PORT ?? 3001),
    publicOrigin,
    extraAllowedOrigins: parseOriginList(env.EXTRA_ALLOWED_ORIGINS),
    sessionTtlHours: Number(env.SESSION_TTL_HOURS ?? 12),
    martinUrl: env.MARTIN_URL || null,
    i18nCatalogPath: env.I18N_CATALOG || '/app/web/i18n/catalog.json',
    mail: mailConfig(env),
    mailLinkOrigin: (env.MAIL_LINK_ORIGIN || publicOrigin).replace(/\/+$/, ''),
    site: siteInfoFromEnv(env),
    googleClientId: googleClientIdFromEnv(env),
  }
}

/** GOOGLE_CLIENT_ID：填錯格式直接報錯，不要安靜地變成「沒有 Google 登入」或每個人都登入失敗 */
export function googleClientIdFromEnv(env: NodeJS.ProcessEnv): string | null {
  try {
    return parseGoogleClientId(env.GOOGLE_CLIENT_ID)
  } catch (e) {
    throw new Error(`GOOGLE_CLIENT_ID：${(e as Error).message}`)
  }
}

/** SMTP_USER、SMTP_PASSWORD 都有才啟用；主機預設 Gmail、587（STARTTLS）。寄件人預設 SMTP_USER（Gmail 只能用自己的地址寄） */
export function mailConfig(env: NodeJS.ProcessEnv): MailConfig | null {
  const user = env.SMTP_USER?.trim()
  // Gmail 的應用程式密碼顯示時每 4 個字一組、中間有空白：照貼也能用
  const password = env.SMTP_PASSWORD?.replace(/\s+/g, '')
  if (!user || !password) return null
  const port = Number(env.SMTP_PORT || 587)
  if (!Number.isInteger(port) || port <= 0 || port > 65535) throw new Error(`SMTP_PORT 不是有效的埠：${env.SMTP_PORT}`)
  return { host: env.SMTP_HOST?.trim() || 'smtp.gmail.com', port, user, password, from: env.MAIL_FROM?.trim() || user }
}

/** 「關於」頁（0128；決策紀錄第 47 條）：SITE_OPERATOR、SITE_CONTACT_EMAIL、SOURCE_CODE_URL。個資不寫進程式（公開的 repo 不帶），正式機與測試站可以填不同的值 */
export type SiteInfo = { operator: string | null; contact: string | null; sourceUrl: string | null }

const clean = (s: string | undefined): string | null => {
  const v = s?.trim()
  return v ? v : null
}

/** 原始碼網址只接受 http(s)（畫面上會做成連結） */
export function siteInfoFromEnv(env: NodeJS.ProcessEnv): SiteInfo {
  const url = clean(env.SOURCE_CODE_URL)
  if (url && !/^https?:\/\/[^\s"'<>]+$/.test(url)) throw new Error(`SOURCE_CODE_URL 不是 http(s) 網址：${url}`)
  const contact = clean(env.SITE_CONTACT_EMAIL)
  if (contact && !/^[^\s@<>"']+@[^\s@<>"']+\.[^\s@<>"']+$/.test(contact)) throw new Error(`SITE_CONTACT_EMAIL 不是 email：${contact}`)
  return { operator: clean(env.SITE_OPERATOR), contact, sourceUrl: url }
}
