// HTTP 路由（Fastify）。nginx 把 /api/ 轉到這裡；/auth/check 只給 nginx 的 auth_request 用（nginx 設為 internal，外部打不到）。
import { createHash } from 'node:crypto'
import Fastify, { type FastifyInstance, type FastifyReply, type FastifyRequest, type FastifyServerOptions } from 'fastify'
import cookie from '@fastify/cookie'
import { AuthService } from './auth/service.js'
import { requiredOf, type Permission } from './auth/roles.js'
import { parseSearchQuery, type SearchRepo } from './search/search.js'
import { FilterError, parseFilterInView, parseFilterQuery, type FilterRepo, type FilterRole } from './filter/filter.js'
import type { PurgeStatus } from './tiles/purge.js'
import type { TileBuildStatus } from './tiles/build.js'
import {
  EditError, fail as editFail, isProblem, parseBaseVersion, parseBBox, parseUnlink,
  type EditRepo,
} from './edit/edit.js'
import {
  AdminError, isProblem as isAdminProblem, newTempPassword, parseFeatured, parseFeaturedQuery, parseGroup, parseNewUser, parseSettingValue, parseUserPatch,
  parseViewBox, parseTypeInfo, parseNewType, parseDisplay, parseIds, TYPE_CODE, DISPLAY_ROLES,
  parseStyleBody, parseNewStyle, parseIconBody, STYLE_KEY, LAYER_CODE, parseMapLayer, parseLayerOrder, parseMainLayer,
  parseDensityBody, parseDensityRange,
  type AdminRepo,
} from './admin/admin.js'
import { hashPassword } from './auth/password.js'
import {
  LAYER_RE, parseFeatureCreate, parseFeatureInput, parseJunctionCut, parseShapeAdd, parseShapeJoin, parseShapePair, parseShapeSplit, parseShapeUpdate,
  parseShapeGeometry, type GenericRepo,
} from './edit/generic.js'
import type { StyleRepo } from './style/style.js'
import { isFileSrid, isLocalSrid } from './crs.js'
import { ImportError, importVector as defaultImportVector, MAX_IMPORT_BYTES, type ImportEncoding, type ImportSrs } from './vector/vectorImport.js'
import { ExportError, exportVector as defaultExportVector, MAX_EXPORT_BYTES, parseExportRequest } from './vector/vectorExport.js'
import { exportFrom, buildExportRequest, FeatureExportError, parseFeatureExport, ROW_LIMIT, type FeatureExportRepo } from './vector/featureExport.js'
import { originAllowed } from './origin.js'
import { isSignupProblem, parseApplication, parseEmail, parseInviteInput, parseLocale, parseNames, parseNewAccount, parseToken, SignupError, type SignupRepo, suggestUsername } from './signup/signup.js'
import type { Mailer } from './mail/mail.js'
import type { AccountMailRepo, Verified } from './mail/account.js'
import { mailLang, mailTime } from './mail/templates.js'
import { passwordProblem } from './auth/password.js'
import { hashSessionToken, newSessionToken } from './auth/tokens.js'
import { GoogleLoginError, nonceOf, nonceSecret, type GoogleClaims, type GoogleIdTokenVerifier } from '@jamesky98/google-login-server'
import type { IdentityRepo } from './auth/identity.js'
import type { SensScope } from './sensScope.js'
import type { CachedAttribution, SiteInfo } from './attribution/attribution.js'
import { parseOn, parseSensitiveTarget, SensitiveError, type SensitiveRepo } from './sensitive/sensitive.js'
import { GeorefError, parseGeorefInput, parseKind, SHA256_RE, type GeorefRepo } from './georef/georef.js'
import type { ReviewMailEvent, ReviewRepo } from './review/review.js'
import { ImportError as FeatureImportError, okSrid, parseBegin, parseConflictIds, parseExts, parseRows, parseScheme, type ImportRepo } from './import/featureImport.js'
import {
  BASE_LANGUAGES, checkLanguage, I18nError, isProblem as isI18nProblem, LOCALE_RE, parseChangeQuery, parseMessages, seedBaseLanguages, type Catalog, type I18nRepo,
} from './i18n/i18n.js'
import {
  AttrError, DATA_TYPES, ITEM_CODE, LIST_CODE, isProblem as isAttrProblem, parseAttrDefPatch, parseAttrPatch, parseCodeItem, parseCodeList,
  parseIdList, parseNewAttrDef, type AttrRepo, type DataType,
} from './attrs/attrs.js'

export const SESSION_COOKIE = 'fgis_session'
/** Google 登入的 nonce（0141）：cookie 放隨機值，交給 Google 的是它的雜湊；別處拿到的 ID token 沒有這個 cookie 就不能用 */
export const GOOGLE_NONCE_COOKIE = 'fgis_gnonce'
const GOOGLE_NONCE_PATH = '/api/auth/google'
export const LOGIN_FAILED_MESSAGE = '帳號或密碼不正確；連續失敗多次時請稍候 15 分鐘再試'

export type AppOptions = {
  auth: AuthService
  search: SearchRepo
  /** 編輯後清除圖磚快取的狀態（決策紀錄第 17 條）；沒設定 MARTIN_URL 時不給 */
  tilePurge?: () => PurgeStatus
  /** 預先做好的圖磚的背景工作（0100；決策紀錄第 39 條）：進度與最後一次錯誤 */
  tileBuild?: () => TileBuildStatus
  /** 地圖編輯（決策紀錄第 17 條）；沒給時編輯 API 回 503 */
  edit?: EditRepo
  /** 通用編輯（全面整合 U2；決策紀錄第 34 條）：edit.feature、edit.shape；沒給時回 503 */
  generic?: GenericRepo
  /** 後台（決策紀錄第 19 條）；沒給時後台 API 回 503 */
  admin?: AdminRepo
  /** 機敏標記的設定（0117；決策紀錄第 44 條 P2） */
  sensitive?: SensitiveRepo
  /** 地圖樣式（0030）；沒給時 /api/map-style 回 503 */
  style?: StyleRepo
  /** 地圖上的資料來源標示（0128；決策紀錄第 47 條）；沒給時 /api/attribution 回 503 */
  attribution?: Pick<CachedAttribution, 'get' | 'status'>
  /** 「關於」頁的營運者、聯絡信箱、原始碼網址（環境變數；沒給時都是 null） */
  site?: SiteInfo
  /** 分類屬性欄位（0043；決策紀錄第 20 條）；沒給時屬性 API 回 503 */
  attrs?: AttrRepo
  /** 篩選工具（0091；決策紀錄第 37 條）；沒給時篩選 API 回 503 */
  filter?: FilterRepo
  /** 讀入向量檔（GDAL；決策紀錄第 17 條 2026-10-20 補充）；測試換成假的 */
  importVector?: typeof defaultImportVector
  exportVector?: typeof defaultExportVector
  /** 系統圖徵匯出（0112；開發期程第 12 項）；沒給時匯出 API 回 503 */
  featureExport?: FeatureExportRepo
  /** 參考影像的定位檔（0098；決策紀錄第 35 條 3b2）；沒給時定位檔 API 回 503 */
  georef?: GeorefRepo
  /** 向量檔整批匯入成系統圖徵（0135；決策紀錄第 48 條）；沒給時 /api/edit/import/* 回 503 */
  featureImport?: ImportRepo
  /** 審查流程（0137；決策紀錄第 49 條）；沒給時審查 API 回 503 */
  review?: ReviewRepo
  /** 使用者自己申請帳號、邀請連結（0124；決策紀錄第 45 條）；沒給時申請與邀請 API 回 503 */
  signup?: SignupRepo
  /** 系統寄信（0125；決策紀錄第 46 條）：沒給時 email、忘記密碼的 API 回 503；沒設定 SMTP 時 mailer.enabled 是 false */
  mailer?: Mailer
  accountMail?: AccountMailRepo
  /** 用 Google 帳號登入（0141；決策紀錄第 50 條）：沒設定 GOOGLE_CLIENT_ID 時沒有 google（不提供登入與綁定，仍可解除） */
  google?: Pick<GoogleIdTokenVerifier, 'clientId' | 'verify'>
  identities?: IdentityRepo
  /** 介面的語言檔（0108；決策紀錄第 40 條）；沒給時語言 API 回 503 */
  i18n?: I18nRepo
  /** 索引目錄（前端建置時產生、隨前端部署）；讀不到回 null（檢核標成無法檢核） */
  i18nCatalog?: () => Promise<Catalog | null>
  /** cookie 加 Secure：'auto' 依每個請求的協定（nginx 轉來的 X-Forwarded-Proto）；區網 http、外部 https（Cloudflare Tunnel）可以並存 */
  cookieSecure: boolean | 'auto'
  /** 同源以外另外允許的來源（PUBLIC_ORIGIN、EXTRA_ALLOWED_ORIGINS）；會改變狀態的請求若帶 Origin、不同源也不在清單內就拒絕 */
  allowedOrigins: string[]
  /** true 或 Fastify 的 logger 設定（測試傳 stream 接住輸出） */
  logger?: FastifyServerOptions['logger']
}

// 高頻、例行的路由不逐筆記錄（只記 warn 以上）：Docker 健康檢查每分鐘一次、nginx 每個受保護的請求都問一次 /auth/check。
// 容器的記錄由 dockerd 代寫，逐筆記錄會讓 NAS 的硬碟一直寫（踩過的坑第五節）
const QUIET = { logLevel: 'warn' } as const

export function buildApp(opts: AppOptions): FastifyInstance {
  // 只信任一層代理（nginx）：req.ip 取 nginx 設的 X-Forwarded-For（nginx 以 $remote_addr 覆寫，使用者送的值不會被採用；審查 M1）
  const app = Fastify({ logger: opts.logger ?? false, trustProxy: (_addr: string, hop: number) => hop < 1 })
  app.register(cookie)
  // 讀入向量檔（編輯頁的臨時圖層）：檔案內容直接當請求本體送（application/octet-stream），不用 multipart
  app.addContentTypeParser('application/octet-stream', { parseAs: 'buffer', bodyLimit: MAX_IMPORT_BYTES }, (_req, body, done) => done(null, body))
  const { auth } = opts

  const tokenOf = (req: FastifyRequest) => req.cookies[SESSION_COOKIE]
  /** 權限檢查擋下時的訊息：要先改密碼、要先填 email（0125）的另外說 */
  const gateText = (reason: string, fallback: string) =>
    reason === 'must_change_password' ? '請先變更密碼' : reason === 'must_set_email' ? '請先填寫 email（帳號選單或登入後的對話窗）' : fallback
  const { mailer, accountMail } = opts

  // 會改變狀態的請求（POST 等）檢查來源：cookie 的 SameSite=Lax 已擋跨站 POST，這是第二道（規則見 origin.ts）
  app.addHook('onRequest', async (req, reply) => {
    if (req.method === 'GET' || req.method === 'HEAD' || req.method === 'OPTIONS') return
    const origin = req.headers.origin
    if (origin && !originAllowed(origin, req.headers.host, opts.allowedOrigins)) {
      req.log.warn({ origin, host: req.headers.host }, '來源不被允許')
      return reply.code(403).send({ message: '來源不被允許' })
    }
  })

  const cookieSecureFor = (req: FastifyRequest) => (opts.cookieSecure === 'auto' ? req.protocol === 'https' : opts.cookieSecure)
  const setSessionCookie = (req: FastifyRequest, reply: FastifyReply, token: string, expiresAt: Date) =>
    reply.setCookie(SESSION_COOKIE, token, {
      path: '/',
      httpOnly: true,
      sameSite: 'lax',
      secure: cookieSecureFor(req),
      expires: expiresAt,
    })

  app.post<{ Body: { username?: unknown; password?: unknown } }>('/api/auth/login', async (req, reply) => {
    const { username, password } = req.body ?? {}
    if (typeof username !== 'string' || typeof password !== 'string' || !username || !password) {
      return reply.code(400).send({ message: '請輸入帳號與密碼' })
    }
    const r = await auth.login(username, password, { userAgent: req.headers['user-agent'], ip: req.ip })
    if (!r.ok && r.reason === 'pending') {
      // 還在申請中、密碼也對（0124）：告訴他要等核准（密碼錯的照舊是下面同一個訊息）
      return reply.code(403).send({ message: '申請尚待管理者核准，核准後就能用這組帳號密碼登入' })
    }
    if (!r.ok && r.reason === 'unverified') {
      return reply.code(403).send({ message: '請先到信箱點確認連結，申請才會送給管理者' })
    }
    if (!r.ok) {
      // 帳號不存在、停用、密碼錯、鎖定中：一律同一個狀態碼與訊息（不同的回應會透露帳號是否存在；審查 L9，使用者決定）
      req.log.info({ username, reason: r.reason }, '登入失敗')
      return reply.code(401).send({ message: LOGIN_FAILED_MESSAGE })
    }
    setSessionCookie(req, reply, r.token, r.expiresAt)
    return { user: r.user }
  })

  app.post('/api/auth/logout', async (req, reply) => {
    await auth.logout(tokenOf(req))
    reply.clearCookie(SESSION_COOKIE, { path: '/' })
    return reply.code(204).send()
  })

  app.get('/api/auth/me', async (req, reply) => {
    const user = await auth.me(tokenOf(req))
    if (!user) return reply.code(401).send({ message: '尚未登入' })
    return { user }
  })

  app.post<{ Body: { current?: unknown; next?: unknown } }>('/api/auth/password', async (req, reply) => {
    const { current, next } = req.body ?? {}
    if (typeof current !== 'string' || typeof next !== 'string') return reply.code(400).send({ message: '請輸入目前的密碼與新密碼' })
    const r = await auth.changePassword(tokenOf(req), current, next)
    if (!r.ok) return reply.code(r.status).send({ message: r.message })
    return reply.code(204).send()
  })

  // 使用者自己申請帳號、邀請連結（0124；決策紀錄第 45 條）。開關、上限、名稱重複、邀請能不能用都由資料庫擋；
  // nginx 對 POST /api/auth/signup、/api/auth/invite/ 依來源限速。權杖放在網址的 # 後面，前端用 POST 送來（不進存取紀錄）
  const sendSignupError = (reply: FastifyReply, e: unknown) => {
    if (e instanceof SignupError) return reply.code(e.status).send({ message: e.message })
    throw e
  }
  app.get('/api/auth/signup', async (_req, reply) => {
    if (!opts.signup) return reply.code(503).send({ message: '申請帳號的功能未啟用' })
    // 寄不了確認信就申請不了（0125）：沒設定 SMTP 時當成沒開放
    return reply.header('Cache-Control', 'no-store').send({ open: (await opts.signup.isOpen()) && mailer?.enabled === true })
  })
  app.post<{ Body: Record<string, unknown> }>('/api/auth/signup', async (req, reply) => {
    if (!opts.signup) return reply.code(503).send({ message: '申請帳號的功能未啟用' })
    if (!mailer?.enabled) return reply.code(503).send({ message: '系統寄信還沒設定，暫時不能申請帳號' })
    const a = parseApplication(req.body)
    if (isSignupProblem(a)) return reply.code(400).send({ message: a.error })
    // 先寄確認信（0125）：確認過的申請才進待核准清單；權杖只在信裡，資料庫存雜湊
    const token = newSessionToken()
    let id: number
    try {
      id = await opts.signup.apply(a, await hashPassword(a.password), hashSessionToken(token))
    } catch (e) {
      return sendSignupError(reply, e)
    }
    const sent = await mailer.send('application_verify', a.email, a.locale, { name: a.displayName, username: a.username, link: mailer.link('verify', token) }, id)
    if (!sent.ok) {
      // 寄不出去就收回這件申請：名稱與 email 馬上可以再用
      await opts.signup.dropUnverified(id).catch((e) => req.log.error(e, '收回寄不出確認信的申請失敗'))
      return reply.code(502).send({ message: '確認信寄不出去，請稍後再試' })
    }
    req.log.info({ username: a.username }, '收到帳號申請（待確認 email）')
    return reply.code(202).send({ message: `確認信已寄到 ${a.email}，請在 24 小時內點信裡的連結，申請才會送給管理者` })
  })
  app.post<{ Body: Record<string, unknown> }>('/api/auth/invite/check', async (req, reply) => {
    if (!opts.signup) return reply.code(503).send({ message: '申請帳號的功能未啟用' })
    const token = parseToken(req.body?.token)
    const info = token ? await opts.signup.checkInvite(hashSessionToken(token)) : null
    if (!info) return reply.code(404).send({ message: '這個邀請連結已經失效（過期、用過或作廢）' })
    return reply.header('Cache-Control', 'no-store').send(info)
  })
  app.post<{ Body: Record<string, unknown> }>('/api/auth/invite/accept', async (req, reply) => {
    if (!opts.signup) return reply.code(503).send({ message: '申請帳號的功能未啟用' })
    const token = parseToken(req.body?.token)
    if (!token) return reply.code(404).send({ message: '這個邀請連結已經失效（過期、用過或作廢）' })
    const a = parseNewAccount(req.body)
    if (isSignupProblem(a)) return reply.code(400).send({ message: a.error })
    const emailToken = newSessionToken()
    const locale = parseLocale(req.body?.locale)
    let uid: number
    try {
      uid = await opts.signup.redeemInvite(hashSessionToken(token), a, await hashPassword(a.password), hashSessionToken(emailToken), locale)
    } catch (e) {
      return sendSignupError(reply, e)
    }
    req.log.info({ username: a.username }, '用邀請連結建立帳號')
    // email 的確認信（帳號照常可用；寄不出去時從帳號選單重寄）
    const sent = mailer
      ? await mailer.send('email_verify', a.email, locale, { name: a.displayName, email: a.email, link: mailer.link('verify', emailToken) }, uid)
      : { ok: false as const, error: '' }
    // 建好就登入（同一個回應帶 session）
    const r = await auth.login(a.username, a.password, { userAgent: req.headers['user-agent'], ip: req.ip })
    if (!r.ok) return reply.code(201).send({ user: null, emailSent: sent.ok })
    setSessionCookie(req, reply, r.token, r.expiresAt)
    return reply.code(201).send({ user: r.user, emailSent: sent.ok })
  })

  // ---- 帳號的 email、確認連結、忘記密碼（0125；決策紀錄第 46 條）
  // nginx 對 POST /api/auth/email/verify、/api/auth/password-reset 依來源限速；規則在資料庫（auth.email_request 等）
  const needMail = (reply: FastifyReply) => {
    if (accountMail && mailer) return true
    reply.code(503).send({ message: '寄信的功能未啟用' })
    return false
  }
  // 填或改 email（要登入；「先填 email」的帳號也能用）：寄確認信，點了才生效
  app.post<{ Body: { email?: unknown } }>('/api/auth/email', async (req, reply) => {
    if (!needMail(reply)) return
    const u = await auth.currentUser(tokenOf(req))
    if (!u) return reply.code(401).send({ message: '尚未登入' })
    const email = parseEmail(req.body?.email)
    if (!email) return reply.code(400).send({ message: '請填有效的 email（例如 name@example.com）' })
    const token = newSessionToken()
    let c
    try {
      c = await accountMail!.requestEmail(u.id, email, hashSessionToken(token))
    } catch (e) {
      return sendSignupError(reply, e)
    }
    const sent = await mailer!.send('email_verify', c.email, c.locale, { name: c.displayName, email: c.email, link: mailer!.link('verify', token) }, u.id)
    if (!sent.ok) {
      return noStore(reply).code(202).send({ sent: false, message: `已記下 ${c.email}，但確認信寄不出去（${sent.error}）；可以稍後從帳號選單重寄` })
    }
    return noStore(reply).code(202).send({ sent: true, message: `確認信已寄到 ${c.email}，請在 24 小時內點信裡的連結` })
  })
  // 點確認連結（不用登入）：帳號的 email 生效，或申請送給管理者（寄通知給系統管理者）
  app.post<{ Body: Record<string, unknown> }>('/api/auth/email/verify', async (req, reply) => {
    if (!needMail(reply)) return
    const token = parseToken(req.body?.token)
    if (!token) return reply.code(404).send({ message: '這個確認連結已經失效（過期或用過）' })
    let v: Verified
    try {
      v = await accountMail!.verifyEmail(hashSessionToken(token))
    } catch (e) {
      return sendSignupError(reply, e)
    }
    if (v.purpose === 'application') {
      // 通知在背景寄（每一封的結果都記進寄信紀錄）：不讓申請者等系統管理者的信一封封寄完
      void notifyNewApplication(v).catch((e) => req.log.error(e, '寄新申請的通知失敗'))
      return noStore(reply).send({ purpose: v.purpose, message: '已確認 email，申請已送給管理者；核准後會寄信通知你' })
    }
    return noStore(reply).send({ purpose: v.purpose, message: `已確認 email：${v.email}` })
  })
  const notifyNewApplication = async (v: Verified) => {
    const to = await accountMail!.notifyRecipients()
    for (const c of to) {
      await mailer!.send('application_new', c.email, c.locale,
        { name: c.displayName, username: v.username, displayName: v.displayName, note: v.note ?? '', link: `${mailer!.linkOrigin}/admin/#users` }, v.applicationId)
    }
  }
  // 忘記密碼：輸入帳號或 email。找不到、email 沒確認、5 分鐘內寄過都回同一個訊息；找帳號與寄信在背景做（回應時間不透露帳號是否存在）
  app.post<{ Body: { who?: unknown } }>('/api/auth/password-reset', async (req, reply) => {
    if (!needMail(reply)) return
    const who = typeof req.body?.who === 'string' ? req.body.who.trim() : ''
    if (!who || who.length > 254) return reply.code(400).send({ message: '請輸入帳號或 email' })
    const token = newSessionToken()
    void (async () => {
      const c = await accountMail!.requestReset(who, hashSessionToken(token))
      if (c) await mailer!.send('password_reset', c.email, c.locale, { name: c.displayName, username: c.username, link: mailer!.link('reset', token) }, c.userId)
    })().catch((e) => req.log.error(e, '忘記密碼的處理失敗'))
    return reply.code(202).send({ message: '如果有這個帳號、而且 email 確認過，重設密碼的信已經寄出；請在 1 小時內點信裡的連結' })
  })
  const RESET_INVALID = '這個重設密碼的連結已經失效（過期或用過）'
  app.post<{ Body: Record<string, unknown> }>('/api/auth/password-reset/check', async (req, reply) => {
    if (!needMail(reply)) return
    const token = parseToken(req.body?.token)
    const r = token ? await accountMail!.resetCheck(hashSessionToken(token)) : null
    if (!r) return reply.code(404).send({ message: RESET_INVALID })
    return noStore(reply).send(r)
  })
  app.post<{ Body: Record<string, unknown> }>('/api/auth/password-reset/confirm', async (req, reply) => {
    if (!needMail(reply)) return
    const token = parseToken(req.body?.token)
    const r = token ? await accountMail!.resetCheck(hashSessionToken(token)) : null
    if (!r) return reply.code(404).send({ message: RESET_INVALID })
    const password = typeof req.body?.password === 'string' ? req.body.password : ''
    const bad = passwordProblem(password, r.username)
    if (bad) return reply.code(400).send({ message: bad })
    try {
      await accountMail!.resetConfirm(hashSessionToken(token!), await hashPassword(password))
    } catch (e) {
      return sendSignupError(reply, e)
    }
    req.log.info({ username: r.username }, '用 email 重設密碼')
    // 全部裝置都登出了（資料庫同一個交易刪 session），這台的 cookie 也拿掉
    reply.clearCookie(SESSION_COOKIE, { path: '/' })
    return reply.code(204).send()
  })

  // ---- 用 Google 帳號登入（0141；決策紀錄第 50 條）：前端用 Google 的按鈕拿到 ID token，這裡驗過才信。
  // 只用 Google 的識別碼（sub）找綁定的帳號：不用 email 合併。綁定要先登入並再輸入一次密碼。
  // 沒綁定的人：後台打開開關（0142 auth.google_signup_open）時可以建立檢視者帳號，要他自己按「建立」，不會一登入就自動建。
  // nginx 對 POST /api/auth/google/login、/link 依來源限速。token、識別碼、Google 的 email 都不寫進紀錄
  const GOOGLE_OFF = '這個網站沒有啟用 Google 登入'
  app.get('/api/auth/google', async (req, reply) => {
    if (!opts.google || !opts.identities) return noStore(reply).send({ enabled: false })
    // 已經有的沿用：同時開兩個分頁時，後開的不能讓先開的失效
    const secret = nonceSecret(req.cookies[GOOGLE_NONCE_COOKIE])
    reply.setCookie(GOOGLE_NONCE_COOKIE, secret, { path: GOOGLE_NONCE_PATH, httpOnly: true, sameSite: 'strict', secure: cookieSecureFor(req), maxAge: 3600 })
    return noStore(reply).send({ enabled: true, clientId: opts.google.clientId, nonce: nonceOf(secret) })
  })
  /** 驗請求裡的 ID token；不能用時已經回應，回 null */
  const googleClaims = async (req: FastifyRequest, reply: FastifyReply): Promise<GoogleClaims | null> => {
    if (!opts.google || !opts.identities) {
      reply.code(503).send({ message: GOOGLE_OFF })
      return null
    }
    const credential = (req.body as { credential?: unknown } | null)?.credential
    try {
      return await opts.google.verify(credential, req.cookies[GOOGLE_NONCE_COOKIE])
    } catch (e) {
      if (!(e instanceof GoogleLoginError)) throw e
      req.log.warn({ reason: e.reason }, 'Google 的 ID token 驗證失敗')
      if (e.reason === 'unavailable') reply.code(503).send({ message: '現在連不到 Google，請稍後再試，或用帳號密碼登入' })
      else reply.code(401).send({ message: 'Google 登入的驗證失敗或已過期，請重新整理頁面再試' })
      return null
    }
  }
  const GOOGLE_EMAIL_TAKEN = '這個 Google 帳號的 email 已有帳號使用：請先用原本的帳號登入，再從帳號選單的「登入方式」綁定'
  const trustedEmail = (g: GoogleClaims) => (g.emailTrusted ? parseEmail(g.email) : null)
  const clearNonce = (reply: FastifyReply) => reply.clearCookie(GOOGLE_NONCE_COOKIE, { path: GOOGLE_NONCE_PATH })
  app.post('/api/auth/google/login', async (req, reply) => {
    const g = await googleClaims(req, reply)
    if (!g) return
    const uid = await opts.identities!.findUser('google', g.subject)
    const r = uid === null ? null : await auth.loginExternal(uid, { userAgent: req.headers['user-agent'], ip: req.ip })
    if (!r?.ok) {
      // 可以建立帳號的：帶回預填的內容，前端換成「建立帳號」的表單（同一個 ID token 再送一次，nonce 的 cookie 不清）
      const st = uid === null ? await opts.identities!.signupState('google', g.subject, trustedEmail(g)) : 'bound'
      if (st === 'ok') {
        return noStore(reply).code(403).send({
          message: '這個 Google 帳號還沒有對應的帳號',
          signup: { username: suggestUsername(g.email), displayName: (g.name ?? '').trim().slice(0, 50), email: g.email },
        })
      }
      if (st === 'email_taken') return reply.code(409).send({ message: GOOGLE_EMAIL_TAKEN })
      // 沒綁定、帳號停用都回同一句
      return reply.code(403).send({ message: '這個 Google 帳號不能登入：請先用帳號密碼登入，再從帳號選單的「登入方式」綁定' })
    }
    clearNonce(reply)
    setSessionCookie(req, reply, r.token, r.expiresAt)
    return { user: r.user }
  })
  // 用 Google 建立檢視者帳號（0142；決策紀錄第 50 條第 5 節）：建好就登入。開關、上限、名稱與 email 重複由資料庫擋
  app.post('/api/auth/google/signup', async (req, reply) => {
    const g = await googleClaims(req, reply)
    if (!g) return
    const body = req.body as Record<string, unknown>
    const a = parseNames(body)
    if (isSignupProblem(a)) return reply.code(400).send({ message: a.error })
    const locale = parseLocale(body.locale)
    const email = parseEmail(g.email)
    const emailToken = newSessionToken()
    let uid: number
    try {
      uid = await opts.identities!.signup({ provider: 'google', subject: g.subject, email, emailTrusted: email !== null && g.emailTrusted, ...a, locale, emailTokenHash: hashSessionToken(emailToken) })
    } catch (e) {
      return sendSignupError(reply, e)
    }
    req.log.info({ username: a.username }, '用 Google 建立帳號')
    // Google 不能擔保的 email 照舊寄確認信（帳號照常可用；寄不出去時從帳號選單重寄）
    const sent = email && !g.emailTrusted && mailer
      ? await mailer.send('email_verify', email, locale, { name: a.displayName, email, link: mailer.link('verify', emailToken) }, uid)
      : { ok: false as const, error: '' }
    clearNonce(reply)
    const r = await auth.loginExternal(uid, { userAgent: req.headers['user-agent'], ip: req.ip })
    if (r.ok) setSessionCookie(req, reply, r.token, r.expiresAt)
    return noStore(reply).code(201).send({ user: r.ok ? r.user : null, emailSent: sent.ok })
  })
  /** 管自己的登入方式：要登入，而且改過臨時密碼、填過 email（同 auth.check 的關卡，但不看權限） */
  const identityUser = async (req: FastifyRequest, reply: FastifyReply) => {
    const u = await auth.currentUser(tokenOf(req))
    if (!u) reply.code(401).send({ message: '尚未登入' })
    else if (u.mustChangePassword || u.mustSetEmail) reply.code(403).send({ message: gateText(u.mustChangePassword ? 'must_change_password' : 'must_set_email', '') })
    else if (!opts.identities) reply.code(503).send({ message: GOOGLE_OFF })
    else return u
    return null
  }
  /** 通知本人（確認過的 email；背景寄，結果記進寄信紀錄）：帳號被別人動手腳時看得到 */
  const notifyIdentity = (kind: 'identity_linked' | 'identity_unlinked', u: { id: number; username: string; displayName: string; email?: string | null; locale?: string | null }) => {
    if (!mailer?.enabled || !u.email) return
    void mailer.send(kind, u.email, u.locale,
      { name: u.displayName, username: u.username, provider: 'Google', at: mailTime(new Date(), u.locale), link: `${mailer.linkOrigin}/` }, u.id)
  }
  app.get('/api/auth/identities', async (req, reply) => {
    const u = await identityUser(req, reply)
    if (!u) return
    // hasPassword：沒有密碼的（用 Google 建立的）不能解除，畫面改成說明怎麼設密碼
    return noStore(reply).send({ identities: await opts.identities!.list(u.id), hasPassword: await auth.hasPassword(u.id) })
  })
  app.post<{ Body: { credential?: unknown; password?: unknown } }>('/api/auth/google/link', async (req, reply) => {
    const u = await identityUser(req, reply)
    if (!u) return
    const g = await googleClaims(req, reply)
    if (!g) return
    const password = req.body?.password
    const hash = typeof password === 'string' ? await auth.confirmPassword(u.id, password) : null
    if (!hash) {
      return reply.code(400).send({ message: '目前的密碼不正確；連續失敗多次時請稍候 15 分鐘再試' })
    }
    try {
      await opts.identities!.link(u.id, 'google', g.subject, g.email, hash)
    } catch (e) {
      return sendSignupError(reply, e)
    }
    clearNonce(reply)
    req.log.info({ username: u.username }, '綁定 Google 登入')
    notifyIdentity('identity_linked', u)
    return noStore(reply).send({ identities: await opts.identities!.list(u.id) })
  })
  app.delete('/api/auth/google/link', async (req, reply) => {
    const u = await identityUser(req, reply)
    if (!u) return
    try {
      await opts.identities!.unlink(u.id, 'google')
    } catch (e) {
      return sendSignupError(reply, e)
    }
    req.log.info({ username: u.username }, '解除 Google 登入')
    notifyIdentity('identity_unlinked', u)
    return noStore(reply).send({ identities: await opts.identities!.list(u.id) })
  })

  // nginx auth_request：X-Fgis-Require 由 nginx 依網址設定要的權限（view／edit／admin…；0115 起，舊的 viewer／editor／admin 照舊接受）；
  // 通過回 204 並帶 X-Fgis-User、X-Fgis-Permissions（展開後的權限），nginx 轉給後面的服務
  app.get('/auth/check', QUIET, async (req, reply) => {
    const required = requiredOf(req.headers['x-fgis-require'])
    if (!required) {
      // 設定錯誤要留在記錄裡（這個路由只記 warn 以上，一般的 500 回應不會被記）
      req.log.error({ required }, 'nginx 沒有設定 X-Fgis-Require')
      return reply.code(500).send({ message: 'nginx 沒有設定 X-Fgis-Require' })
    }
    const r = await auth.check(tokenOf(req), required)
    if (r.status === 204) {
      return reply.code(204).header('X-Fgis-User', r.user).header('X-Fgis-Permissions', r.permissions.join(',')).send()
    }
    if (r.status === 403) return reply.code(403).header('X-Fgis-Reason', r.reason).send()
    return reply.code(401).send()
  })

  // 機敏的讀取範圍（0118；決策紀錄第 44 條 P3）：有進階檢視（view_r）的請求看得到機敏圖徵與受限欄位，其他（含訪客）只有公開的。
  // 沒帶 cookie 不查資料庫；權限不夠、要先改密碼都當成公開
  const sensOf = async (req: FastifyRequest): Promise<SensScope> => {
    const token = tokenOf(req)
    if (!token) return undefined
    return (await auth.check(token, 'view_r')).status === 204 ? 'all' : undefined
  }

  // 地圖搜尋（決策紀錄第 16 條）：訪客可用；nginx 依 IP 限速。結果會隨編輯改變，不讓瀏覽器沿用舊結果
  app.get<{ Querystring: { q?: unknown; near?: unknown; limit?: unknown } }>('/api/search', async (req, reply) => {
    const query = parseSearchQuery(req.query ?? {})
    if ('error' in query) return reply.code(400).send({ message: query.error })
    const results = await opts.search.search(query, await sensOf(req))
    return reply.header('Cache-Control', 'no-cache').send({ results })
  })

  // 選到的圖徵的形狀外框（0066）：訪客也要（地圖點選、搜尋選到時畫）；只回地圖上看得到的，規則在資料庫
  app.get<{ Params: { id: string } }>('/api/features/:id/outline', async (req, reply) => {
    if (!opts.search.outline) return reply.code(503).send({ message: '外框服務未啟用' })
    const id = idOf(req.params.id)
    const o = id === null ? null : await opts.search.outline(id, await sensOf(req))
    if (!o) return reply.code(404).send({ message: '地圖上沒有這筆資料' })
    return reply.header('Cache-Control', 'no-cache').send(o)
  })

  // ---- 成員（0070，決策紀錄第 32 條）：沒有幾何的圖徵在瀏覽頁的查詢面板列出成員與經過的區。訪客也用得到（成員本來就在地圖上）
  app.get<{ Params: { id: string } }>('/api/features/:id/members', async (req, reply) => {
    if (!opts.search.members) return reply.code(503).send({ message: '成員查詢未啟用' })
    const id = idOf(req.params.id)
    const m = id === null ? null : await opts.search.members(id, await sensOf(req))
    if (!m) return reply.code(404).send({ message: '地圖上沒有這筆資料' })
    return reply.header('Cache-Control', 'no-cache').send(m)
  })

  // ---- 篩選工具（0091；決策紀錄第 37 條）：瀏覽頁訪客可用分類、行政區，登入（檢視者以上）才有屬性；狀態只在編輯頁（/api/edit/filter）。
  // nginx 對 /api/filter 依 IP 限速。條件的權限資料庫再擋一次
  const viewerRole = async (req: FastifyRequest): Promise<FilterRole> => ((await auth.check(tokenOf(req), 'view')).status === 204 ? 'viewer' : 'guest')
  const runFilter = async (reply: FastifyReply, body: unknown, role: FilterRole, scope: SensScope) => {
    if (!opts.filter) return reply.code(503).send({ message: '篩選功能未啟用' })
    const q = parseFilterQuery((body ?? {}) as Record<string, unknown>, role)
    if ('error' in q) return reply.code(q.status).send({ message: q.error })
    try {
      return reply.header('Cache-Control', 'no-store').send(await opts.filter.filter(q, role, scope))
    } catch (e) {
      if (e instanceof FilterError) return reply.code(e.status).send({ message: e.message })
      throw e
    }
  }
  // 第二期（0092）：畫面內符合的圖徵（地圖只顯示符合的）。移動地圖時呼叫，nginx 另一個限速
  const runInView = async (reply: FastifyReply, body: unknown, role: FilterRole, scope: SensScope) => {
    if (!opts.filter) return reply.code(503).send({ message: '篩選功能未啟用' })
    const q = parseFilterInView((body ?? {}) as Record<string, unknown>, role)
    if ('error' in q) return reply.code(q.status).send({ message: q.error })
    try {
      return reply.header('Cache-Control', 'no-store').send(await opts.filter.inView(q, role, scope))
    } catch (e) {
      if (e instanceof FilterError) return reply.code(e.status).send({ message: e.message })
      throw e
    }
  }
  app.post<{ Body: Record<string, unknown> }>('/api/filter/in-view', async (req, reply) => runInView(reply, req.body, await viewerRole(req), await sensOf(req)))
  app.post<{ Body: Record<string, unknown> }>('/api/edit/filter/in-view', async (req, reply) => {
    if (!(await requireEditor(req, reply))) return
    return runInView(reply, req.body, 'editor', await sensOf(req))
  })
  // 行政區名稱（0114；使用者 2026-11-25「資訊框改成顯示縣市及鄉鎮名稱」）：公開資料，訪客也可以讀；瀏覽頁載入一次
  app.get('/api/places', async (_req, reply) => {
    if (!opts.filter) return reply.code(503).send({ message: '篩選功能未啟用' })
    return reply.header('Cache-Control', 'no-cache').send(await opts.filter.places())
  })
  app.get('/api/filter/options', async (req, reply) => {
    if (!opts.filter) return reply.code(503).send({ message: '篩選功能未啟用' })
    return reply.header('Cache-Control', 'no-store').send(await opts.filter.options(await viewerRole(req), await sensOf(req)))
  })
  app.post<{ Body: Record<string, unknown> }>('/api/filter', async (req, reply) => runFilter(reply, req.body, await viewerRole(req), await sensOf(req)))
  app.get('/api/edit/filter/options', async (req, reply) => {
    if (!(await requireEditor(req, reply))) return
    if (!opts.filter) return reply.code(503).send({ message: '篩選功能未啟用' })
    return reply.header('Cache-Control', 'no-store').send(await opts.filter.options('editor', await sensOf(req)))
  })
  app.post<{ Body: Record<string, unknown> }>('/api/edit/filter', async (req, reply) => {
    if (!(await requireEditor(req, reply))) return
    return runFilter(reply, req.body, 'editor', await sensOf(req))
  })
  // 篩選的屬性欄位（檢視者以上；編輯頁照舊用 /api/edit/types/:code/attr-defs）
  app.get<{ Params: { code: string } }>('/api/types/:code/attr-defs', async (req, reply) => {
    const r = await auth.check(tokenOf(req), 'view')
    if (r.status === 401) return reply.code(401).send({ message: '登入後才能用屬性條件' })
    if (r.status !== 204) return reply.code(403).send({ message: '沒有權限' })
    if (!opts.attrs) return reply.code(503).send({ message: '屬性功能未啟用' })
    if (!/^[A-Z0-9_]+(\.[A-Z0-9_]+)*$/.test(req.params.code)) return reply.code(400).send({ message: '分類代碼不正確' })
    return reply.header('Cache-Control', 'no-store').send({ defs: await opts.attrs.typeAttrDefs(req.params.code, await sensOf(req)) })
  })

  // ---- 連結同一個形狀的其他圖徵（0088；決策紀錄第 36 條 T2）：瀏覽頁點到路口面時，重疊清單也列出連結它的道路。訪客也用得到（道路本來就在地圖上）
  app.get<{ Params: { id: string } }>('/api/features/:id/sharers', async (req, reply) => {
    if (!opts.search.sharers) return reply.code(503).send({ message: '共用形狀查詢未啟用' })
    const id = idOf(req.params.id)
    const s = id === null ? [] : await opts.search.sharers(id, await sensOf(req))
    return reply.header('Cache-Control', 'no-cache').send({ sharers: s })
  })

  // ---- 地圖樣式（0030；決策紀錄第 19 條補充「後台第 3 階段」）：訪客也要。帶版本標記，沒變時回 304（瀏覽器每次都問、內容沒變就不重傳）
  app.get('/api/map-style', async (req, reply) => {
    if (!opts.style) return reply.code(503).send({ message: '樣式服務未啟用' })
    const doc = await opts.style.get()
    const tag = `"${doc.etag}"`
    reply.header('ETag', tag).header('Cache-Control', 'no-cache')
    if (req.headers['if-none-match'] === tag) return reply.code(304).send()
    // 圖示（0048）：上傳的 SVG（已清理、單色），樣式以 svg:<代碼> 引用；圖層清單與套疊順序（0072）
    // 起始位置（0129）：網址沒帶畫面時三個頁面用它
    return { styles: doc.styles, icons: doc.icons, layers: doc.layers, home: doc.home }
  })

  // ---- 資料來源標示與「關於」頁（0128；決策紀錄第 47 條決定二第 2 點）：訪客也要。帶版本標記，沒變時回 304 ----
  const site: SiteInfo = opts.site ?? { operator: null, contact: null, sourceUrl: null }
  const siteTag = createHash('md5').update(JSON.stringify(site)).digest('hex').slice(0, 8)
  app.get('/api/attribution', async (req, reply) => {
    if (!opts.attribution) return reply.code(503).send({ message: '資料來源標示未啟用' })
    const { data, etag } = await opts.attribution.get()
    const tag = `"${etag}-${siteTag}"`
    reply.header('ETag', tag).header('Cache-Control', 'no-cache')
    if (req.headers['if-none-match'] === tag) return reply.code(304).send()
    return { sources: data.sources, layers: data.layers, site }
  })

  // ---- 地圖編輯（決策紀錄第 9、17 條）：編輯者以上；規則在資料庫觸發器，這裡只檢查形狀並以登入者身分寫入 ----
  // 0122 一般編輯拆成四種（決策紀錄第 44 條第 17 節）：讀取（進編輯頁看得到的）要 edit＝四種任一；
  // 系統圖徵的寫入要 feat_edit（資料庫 edit.require_actor 再擋一次）、匯出要 feat_export（api.export_begin 再擋）；
  // 臨時圖層：讀入、看定位檔要 temp_edit 或 temp_export，存刪定位檔要 temp_edit，輸出向量檔要 temp_export
  const requirePerm = async (req: FastifyRequest, reply: FastifyReply, need: Permission | readonly Permission[], denied: string): Promise<string | null> => {
    const r = await auth.check(tokenOf(req), need)
    if (r.status === 204) return r.user
    if (r.status === 401) reply.code(401).send({ message: '請先登入' })
    else reply.code(403).send({ message: gateText(r.reason, denied) })
    return null
  }
  const requireEditor = (req: FastifyRequest, reply: FastifyReply) => requirePerm(req, reply, 'edit', '只有編輯者能編輯地圖')
  const requireFeatEdit = (req: FastifyRequest, reply: FastifyReply) => requirePerm(req, reply, 'feat_edit', '只有能編輯系統圖徵的帳號能改')
  const requireFeatExport = (req: FastifyRequest, reply: FastifyReply) => requirePerm(req, reply, 'feat_export', '只有能匯出系統圖徵的帳號能匯出')
  const requireTempUse = (req: FastifyRequest, reply: FastifyReply) =>
    requirePerm(req, reply, ['temp_edit', 'temp_export'], '只有能使用臨時圖層的帳號能讀入')
  const requireTempEdit = (req: FastifyRequest, reply: FastifyReply) => requirePerm(req, reply, 'temp_edit', '只有能編輯臨時圖層的帳號能改定位檔')
  const requireTempExport = (req: FastifyRequest, reply: FastifyReply) => requirePerm(req, reply, 'temp_export', '只有能匯出臨時圖層的帳號能輸出')
  const sendEditError = (reply: FastifyReply, e: unknown) => {
    if (e instanceof EditError) return reply.code(e.status).send({ message: e.message })
    throw e
  }
  const idOf = (s: string): number | null => (/^[1-9]\d{0,15}$/.test(s) ? Number(s) : null)

  app.get('/api/edit/options', async (req, reply) => {
    if (!(await requireEditor(req, reply))) return
    if (!opts.edit) return reply.code(503).send({ message: '編輯功能未啟用' })
    return reply.header('Cache-Control', 'no-store').send(await opts.edit.options())
  })

  // 舊的合併（情境 6）、解除合併（情境 8）、單獨合併水系：0058 拿掉（決策紀錄第 26 條；處理重複改成「重複於」，22-4 才有畫面）

  // 父圖徵歇業：先列出使用中的 Group 子圖徵；「全部一起歇業」送編輯者確認的清單（使用者決定；0058 起由設施分區改成 Group）。
  // 0083 起任何種類的圖徵都走這一支（原本在 /api/edit/landmarks 底下；地標的舊路徑拿掉）
  app.get<{ Params: { id: string } }>('/api/edit/features/:id/parts', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.edit) return reply.code(503).send({ message: '編輯功能未啟用' })
    return reply.header('Cache-Control', 'no-store').send({ parts: await opts.edit.activeParts(id, actor) })
  })

  app.post<{ Params: { id: string }; Body: { baseVersion?: unknown; partIds?: unknown } }>('/api/edit/features/:id/close-with-parts', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.edit || !opts.generic) return reply.code(503).send({ message: '編輯功能未啟用' })
    const base = parseBaseVersion(req.body?.baseVersion)
    if (isProblem(base)) return reply.code(400).send({ message: base.error })
    const parts = req.body?.partIds
    if (!Array.isArray(parts) || parts.length === 0 || parts.length > 500 || !parts.every((x) => Number.isSafeInteger(x) && x > 0)) {
      return reply.code(400).send({ message: '缺少要一起歇業的子圖徵清單' })
    }
    try {
      await opts.edit.closeWithParts(actor, id, base, parts as number[])
      return reply.send(await opts.generic.getFeature(id, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  // ---------------------------------------------------------------- 審查流程（0137；決策紀錄第 49 條 R2）
  // 編輯者：自己的批次（送審、撤回、放棄）；審查者（review，機敏的要 review_r）：待審清單、看操作、退回、核可。
  // 誰能做什麼、狀態怎麼轉只寫在資料庫（edit._review_set、edit.review_can_review）；這裡只擋輸入形狀與登入
  const requireReviewer = (req: FastifyRequest, reply: FastifyReply) => requirePerm(req, reply, 'review', '只有審查者能看待審的修改')
  const reviewText = (v: unknown, max: number): string | null | { error: string } => {
    if (v === undefined || v === null) return null
    if (typeof v !== 'string') return editFail('說明的格式不正確')
    const t = v.trim()
    if (t.length > max) return editFail(`說明太長（最多 ${max} 字）`)
    return t || null
  }

  app.get('/api/edit/review/mine', async (req, reply) => {
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.review) return reply.code(503).send({ message: '審查功能未啟用' })
    const enabled = await opts.review.enabled()
    return reply.header('Cache-Control', 'no-store').send({ enabled, mine: await opts.review.mine(actor), imports: await opts.review.imports(actor) })
  })

  // 審查的通知（0139；決策紀錄第 49 條第 8 節）：收件人由資料庫決定（edit.review_mail_to），在背景寄，每一封都記進寄信紀錄
  const notifyReview = (log: FastifyRequest['log'], b: Record<string, unknown> | null | undefined, event: ReviewMailEvent) => {
    const review = opts.review
    if (!review || !mailer?.enabled || !b || b.id === undefined) return
    const id = Number(b.id)
    void (async () => {
      for (const c of await review.mailTo(id, event)) {
        const link = `${mailer.linkOrigin}/edit/`
        if (event === 'submitted') {
          await mailer.send('review_submitted', c.email, c.locale,
            { name: c.displayName, editor: String(b.editor ?? ''), batch: id, summary: String(b.note ?? ''), nOps: Number(b.nOps ?? 0), link }, id)
        } else if (event === 'approved') {
          await mailer.send('review_approved', c.email, c.locale, { name: c.displayName, batch: id, reviewer: String(b.reviewedBy ?? ''), link }, id)
        } else {
          await mailer.send('review_returned', c.email, c.locale,
            { name: c.displayName, batch: id, reviewer: String(b.reviewedBy ?? ''), reason: String(b.returnReason ?? ''), link }, id)
        }
      }
    })().catch((e) => log.error(e, '寄審查的通知失敗'))
  }

  app.post<{ Params: { id: string; act: string }; Body: { note?: unknown } }>('/api/edit/review/:id/:act(submit|withdraw|discard)', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '沒有這個待審批次' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.review) return reply.code(503).send({ message: '審查功能未啟用' })
    const act = req.params.act
    try {
      if (act === 'submit') {
        const note = reviewText(req.body?.note, 2000)
        if (isProblem(note)) return reply.code(400).send({ message: note.error })
        const b = await opts.review.submit(actor, id, note)
        notifyReview(req.log, b, 'submitted')
        return reply.send(b)
      }
      return reply.send(act === 'withdraw' ? await opts.review.withdraw(actor, id) : await opts.review.discard(actor, id))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  // 移除第 seq 次起的修改（0144）：和目前的資料衝突、送不出去時用
  app.post<{ Params: { id: string }; Body: { seq?: unknown } }>('/api/edit/review/:id/drop', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '沒有這個待審批次' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.review) return reply.code(503).send({ message: '審查功能未啟用' })
    const seq = req.body?.seq
    if (typeof seq !== 'number' || !Number.isInteger(seq) || seq < 1 || seq > 1_000_000) return reply.code(400).send({ message: '要移除的次數不正確' })
    try {
      return reply.send(await opts.review.dropFrom(actor, id, seq))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.get('/api/edit/review/queue', async (req, reply) => {
    const actor = await requireReviewer(req, reply)
    if (!actor) return
    if (!opts.review) return reply.code(503).send({ message: '審查功能未啟用' })
    return reply.header('Cache-Control', 'no-store').send({ batches: await opts.review.queue(actor) })
  })

  app.get<{ Params: { id: string } }>('/api/edit/review/:id/ops', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '沒有這個待審批次' })
    const actor = await requireEditor(req, reply)   // 本人或審查者：資料庫判斷
    if (!actor) return
    if (!opts.review) return reply.code(503).send({ message: '審查功能未啟用' })
    try {
      return reply.header('Cache-Control', 'no-store').send({ ops: await opts.review.ops(actor, id) })
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  // 前後對照（R3）：本人看草稿疊圖、審查者看差異；同一支
  app.get<{ Params: { id: string } }>('/api/edit/review/:id/diff', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '沒有這個待審批次' })
    const actor = await requireEditor(req, reply)   // 本人或審查者：資料庫判斷
    if (!actor) return
    if (!opts.review) return reply.code(503).send({ message: '審查功能未啟用' })
    try {
      return reply.header('Cache-Control', 'no-store').send(await opts.review.diff(actor, id))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.post<{ Params: { id: string }; Body: { reason?: unknown } }>('/api/edit/review/:id/return', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '沒有這個待審批次' })
    const actor = await requireReviewer(req, reply)
    if (!actor) return
    if (!opts.review) return reply.code(503).send({ message: '審查功能未啟用' })
    const reason = reviewText(req.body?.reason, 2000)
    if (isProblem(reason)) return reply.code(400).send({ message: reason.error })
    if (!reason) return reply.code(400).send({ message: '退回要寫原因' })
    try {
      const b = await opts.review.returnBatch(actor, id, reason)
      notifyReview(req.log, b, 'returned')
      return reply.send(b)
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.post<{ Params: { id: string } }>('/api/edit/review/:id/approve', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '沒有這個待審批次' })
    const actor = await requireReviewer(req, reply)
    if (!actor) return
    if (!opts.review) return reply.code(503).send({ message: '審查功能未啟用' })
    try {
      const r = await opts.review.approve(actor, id)
      req.log.info({ reviewBatch: id, ok: r.ok, ms: r.ms }, 'review approve')   // 決策紀錄第 49 條第 3 節：核可（整批重做）的時間
      notifyReview(req.log, r.batch, r.ok ? 'approved' : 'returned')   // 重做失敗時資料庫已退回並寫原因
      return reply.send(r)
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  // ---------------------------------------------------------------- 關係樹（0061，屬性頁籤第 3 區）
  // 讀：任何種類的圖徵都用同一支（id 是圖徵的 id）
  app.get<{ Params: { id: string } }>('/api/edit/features/:id/relations', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.edit) return reply.code(503).send({ message: '編輯功能未啟用' })
    const r = await opts.edit.relations(id, actor)
    if (!r) return reply.code(404).send({ message: '找不到這筆資料' })
    return reply.header('Cache-Control', 'no-store').send(r)
  })

  // 一筆圖徵的形狀（0063，屬性頁籤第 2 區「分類與形狀」的樹）：任何種類都用同一支
  app.get<{ Params: { id: string } }>('/api/edit/features/:id/shapes', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.edit) return reply.code(503).send({ message: '編輯功能未啟用' })
    const s = await opts.edit.shapes(id, actor)
    if (!s) return reply.code(404).send({ message: '找不到這筆資料' })
    return reply.header('Cache-Control', 'no-store').send({ shapes: s })
  })

  // 用編號找一筆（0065，編輯頁搜尋框的「#編號」）：任何狀態都找得到（瀏覽頁的 /api/search 只找地圖上看得到的）
  app.get<{ Params: { id: string } }>('/api/edit/features/:id/locate', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.edit) return reply.code(503).send({ message: '編輯功能未啟用' })
    const f = await opts.edit.locate(id, actor)
    if (!f) return reply.code(404).send({ message: '找不到這筆資料' })
    return reply.header('Cache-Control', 'no-store').send(f)
  })

  // Group 的加入與解除：id 是面板上的那一筆；role＝parent 表示 otherId 是它的父圖徵，child 表示 otherId 是它的子圖徵
  app.post<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/features/:id/group', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.edit) return reply.code(503).send({ message: '編輯功能未啟用' })
    const body = req.body ?? {}
    const base = parseBaseVersion(body.baseVersion)
    if (isProblem(base)) return reply.code(400).send({ message: base.error })
    const other = body.otherId
    if (!Number.isSafeInteger(other) || (other as number) <= 0 || other === id) return reply.code(400).send({ message: '請選另一筆圖徵' })
    if (body.role !== 'parent' && body.role !== 'child') return reply.code(400).send({ message: 'role 只能是 parent 或 child' })
    if (typeof body.on !== 'boolean') return reply.code(400).send({ message: '缺少 on（加入 true／解除 false）' })
    const [child, parent] = body.role === 'parent' ? [id, other as number] : [other as number, id]
    try {
      await opts.edit.setGroup(actor, child, parent, body.on, id, base)
      return reply.send(await opts.edit.relations(id, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  // 標為重複：id 是多的那一筆，keepId 是保留的那一筆
  app.post<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/features/:id/duplicate', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.edit) return reply.code(503).send({ message: '編輯功能未啟用' })
    const body = req.body ?? {}
    const base = parseBaseVersion(body.baseVersion)
    if (isProblem(base)) return reply.code(400).send({ message: base.error })
    const keep = body.keepId
    if (!Number.isSafeInteger(keep) || (keep as number) <= 0 || keep === id) return reply.code(400).send({ message: '請選保留的那一筆（不能是自己）' })
    try {
      await opts.edit.markDuplicate(actor, id, base, keep as number)
      return reply.send(await opts.edit.relations(id, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  // 整筆的合併面、併成多塊（0068、0069）與建物的拆開：0080 拿掉，建物改用通用的形狀操作（/api/edit/shapes/:id/merge-area、collect，/api/edit/features/:id/split）

  // 取消重複
  app.post<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/features/:id/unduplicate', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.edit) return reply.code(503).send({ message: '編輯功能未啟用' })
    const base = parseBaseVersion((req.body ?? {}).baseVersion)
    if (isProblem(base)) return reply.code(400).send({ message: base.error })
    try {
      await opts.edit.unmarkDuplicate(actor, id, base)
      return reply.send(await opts.edit.relations(id, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  // 讀入向量檔（決策紀錄第 17 條 2026-10-20 補充）：轉成經緯度的 GeoJSON 回給編輯頁，只在這次編輯用（不存）；編輯者以上
  app.post<{ Querystring: { name?: string; srs?: string; encoding?: string }; Body: Buffer }>('/api/edit/vector-import',
    { bodyLimit: MAX_IMPORT_BYTES }, async (req, reply) => {
      const actor = await requireTempUse(req, reply)
      if (!actor) return
      const name = typeof req.query.name === 'string' ? req.query.name.slice(0, 200) : ''
      // local＝沒有坐標（本地坐標，3c1）：檔案沒記錄坐標系統的圖層照原值，等對位
      const srs = req.query.srs === 'local' ? 'local' : Number(req.query.srs ?? 3826)
      if (srs !== 'local' && !isFileSrid(srs)) return reply.code(400).send({ message: '坐標系統只能選 TWD97 TM2、TWD97 經緯度、TWD67 TM2、UTM、沒有坐標（本地坐標）' })
      const encoding = req.query.encoding ?? 'auto'
      if (encoding !== 'auto' && encoding !== 'big5' && encoding !== 'utf8') return reply.code(400).send({ message: '文字編碼只能選自動、Big5、UTF-8' })
      if (!Buffer.isBuffer(req.body)) return reply.code(400).send({ message: '請用 application/octet-stream 送檔案內容' })
      try {
        const r = await (opts.importVector ?? defaultImportVector)(req.body, name, srs as ImportSrs, encoding as ImportEncoding)
        req.log.info({ actor, name, layers: r.layers.length, features: r.layers.reduce((n, l) => n + l.count, 0) }, 'vector import')
        return reply.header('Cache-Control', 'no-store').send(r)
      } catch (e) {
        if (e instanceof ImportError) return reply.code(e.status).send({ message: e.message })
        throw e
      }
    })

  // 輸出向量檔（決策紀錄第 43 條）：編輯頁送圖徵、欄位與值，GDAL 轉成 Shapefile（zip）、GeoJSON、GeoPackage 回傳；不留存。編輯者以上
  // GDAL 的警告（文字被截、編碼轉不過去）放在 X-Fgis-Warnings（URL 編碼的 JSON 陣列），檔案本身照常回
  app.post('/api/edit/vector-export', { bodyLimit: MAX_EXPORT_BYTES }, async (req, reply) => {
    const actor = await requireTempExport(req, reply)
    if (!actor) return
    const parsed = parseExportRequest(req.body)
    if ('error' in parsed) return reply.code(400).send({ message: parsed.error })
    try {
      const r = await (opts.exportVector ?? defaultExportVector)(parsed)
      req.log.info({ actor, format: parsed.format, layers: parsed.layers.length, features: parsed.layers.reduce((n, l) => n + l.features.length, 0), bytes: r.data.length }, 'vector export')
      return reply.header('Cache-Control', 'no-store').header('Content-Type', r.contentType)
        .header('X-Fgis-Warnings', encodeURIComponent(JSON.stringify(r.warnings.slice(0, 20)))).send(r.data)
    } catch (e) {
      if (e instanceof ExportError) return reply.code(e.status).send({ message: e.message })
      throw e
    }
  })

  // 系統圖徵匯出（0112；開發期程第 12 項，使用者 2026-11-25）：編輯者以上。mode＝count 回各圖層筆數與用到的屬性欄位（對話窗）；
  // export 從資料庫取出圖徵、組成輸出的圖層，交給向量檔輸出同一支轉檔。上限同向量檔輸出（5 萬筆）
  app.post<{ Body: Record<string, unknown> }>('/api/edit/feature-export', async (req, reply) => {
    const actor = await requireFeatExport(req, reply)
    if (!actor) return
    if (!opts.featureExport) return reply.code(503).send({ message: '匯出功能未啟用' })
    const b = parseFeatureExport((req.body ?? {}) as Record<string, unknown>)
    if ('error' in b) return reply.code(400).send({ message: b.error })
    try {
      if (b.mode === 'count') return reply.header('Cache-Control', 'no-store').send(await opts.featureExport.count(b.query, actor))
      const rows = await opts.featureExport.rows(b.query, ROW_LIMIT, actor, exportFrom(b.out!.srs))
      if (!rows.length) return reply.code(422).send({ message: '沒有要匯出的圖徵' })
      if (rows.length >= ROW_LIMIT) return reply.code(422).send({ message: `圖徵太多（超過 ${(ROW_LIMIT - 1).toLocaleString('en-US')} 筆）：請多加條件或縮小範圍` })
      const er = buildExportRequest(rows, b.out!)
      if ('error' in er) return reply.code(422).send({ message: er.error })
      const r = await (opts.exportVector ?? defaultExportVector)(er)
      req.log.info({ actor, scope: b.query.scope, format: er.format, layers: er.layers.length, features: rows.length, bytes: r.data.length }, 'feature export')
      return reply.header('Cache-Control', 'no-store').header('Content-Type', r.contentType)
        .header('X-Fgis-Warnings', encodeURIComponent(JSON.stringify(r.warnings.slice(0, 20)))).send(r.data)
    } catch (e) {
      if (e instanceof FeatureExportError) return reply.code(e.status).send({ message: e.message })
      if (e instanceof ExportError) return reply.code(e.status).send({ message: e.message })
      throw e
    }
  })

  // 參考影像的定位檔（0098；決策紀錄第 35 條 3b2）：編輯者以上，只讀寫自己的（擁有者＝登入者）。影像本身不上傳，只存方法、控制點、檔案資訊
  // 0105：自己存過的清單（新的在前；不帶控制點）
  app.get<{ Querystring: { kind?: unknown } }>('/api/edit/georef', async (req, reply) => {
    const actor = await requireTempUse(req, reply)
    if (!actor) return
    if (!opts.georef) return reply.code(503).send({ message: '定位檔功能未啟用' })
    const kind = parseKind(req.query.kind)
    if (!kind) return reply.code(400).send({ message: '種類要是 image 或 vector' })
    return reply.header('Cache-Control', 'no-store').send({ records: await opts.georef.list(actor, kind) })
  })
  // 0105：刪除自己的一份；沒有（或不是自己的）回 404
  app.delete<{ Params: { sha256: string }; Querystring: { kind?: unknown } }>('/api/edit/georef/:sha256', async (req, reply) => {
    const actor = await requireTempEdit(req, reply)
    if (!actor) return
    if (!opts.georef) return reply.code(503).send({ message: '定位檔功能未啟用' })
    const sha = req.params.sha256.toLowerCase()
    const kind = parseKind(req.query.kind)
    if (!SHA256_RE.test(sha)) return reply.code(400).send({ message: 'SHA-256 要是 64 個十六進位字' })
    if (!kind) return reply.code(400).send({ message: '種類要是 image 或 vector' })
    let deleted: boolean
    try {
      deleted = await opts.georef.delete(actor, kind, sha)
    } catch (e) {
      if (e instanceof GeorefError) return reply.code(e.status).send({ message: e.message })
      throw e
    }
    if (!deleted) return reply.code(404).send({ message: '沒有這份定位檔（或不是你存的）' })
    req.log.info({ actor, sha256: sha, kind }, 'georef deleted')
    return reply.header('Cache-Control', 'no-store').send({ deleted: true })
  })
  app.get<{ Params: { sha256: string }; Querystring: { kind?: unknown } }>('/api/edit/georef/:sha256', async (req, reply) => {
    const actor = await requireTempUse(req, reply)
    if (!actor) return
    if (!opts.georef) return reply.code(503).send({ message: '定位檔功能未啟用' })
    const sha = req.params.sha256.toLowerCase()
    const kind = parseKind(req.query.kind)
    if (!SHA256_RE.test(sha)) return reply.code(400).send({ message: 'SHA-256 要是 64 個十六進位字' })
    if (!kind) return reply.code(400).send({ message: '種類要是 image 或 vector' })
    return reply.header('Cache-Control', 'no-store').send({ record: await opts.georef.get(actor, kind, sha) })
  })
  app.put<{ Params: { sha256: string }; Body: Record<string, unknown> }>('/api/edit/georef/:sha256', async (req, reply) => {
    const actor = await requireTempEdit(req, reply)
    if (!actor) return
    if (!opts.georef) return reply.code(503).send({ message: '定位檔功能未啟用' })
    const input = parseGeorefInput(req.params.sha256, req.body)
    if ('error' in input) return reply.code(400).send({ message: input.error })
    try {
      const record = await opts.georef.put(actor, input)
      req.log.info({ actor, sha256: input.sha256, method: input.method, points: input.points.length }, 'georef saved')
      return reply.header('Cache-Control', 'no-store').send({ record })
    } catch (e) {
      if (e instanceof GeorefError) return reply.code(e.status).send({ message: e.message })
      throw e
    }
  })

  // ---------------------------------------------------------------- 向量檔整批匯入成系統圖徵（0135；決策紀錄第 48 條）
  // 要 feat_edit（資料庫 edit.require_actor 再擋）；撤銷別人的批次要 gis（資料庫擋）
  const importOff = (reply: FastifyReply) => reply.code(503).send({ message: '匯入功能未啟用' })
  const batchIdOf = (v: string): number | null => (/^[1-9]\d{0,15}$/.test(v) ? Number(v) : null)
  const importRun = async <T>(reply: FastifyReply, f: () => Promise<T>) => {
    try {
      return reply.header('Cache-Control', 'no-store').send(await f())
    } catch (e) {
      if (e instanceof FeatureImportError) return reply.code(e.status).send({ message: e.message })
      throw e
    }
  }
  app.post<{ Body: Record<string, unknown> }>('/api/edit/import/check', { bodyLimit: MAX_EXPORT_BYTES }, async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.featureImport) return importOff(reply)
    const b = req.body ?? {}
    if (!okSrid(b.srid)) return reply.code(400).send({ message: '不能用的坐標系統' })
    const scheme = parseScheme(b.scheme)
    if (scheme !== null && typeof scheme === 'object') return reply.code(400).send({ message: scheme.error })
    const rows = parseRows(b.rows)
    if ('error' in rows) return reply.code(400).send({ message: rows.error })
    const repo = opts.featureImport
    return importRun(reply, async () => ({ results: await repo.check(actor, b.srid as number, scheme, rows) }))
  })
  app.get('/api/edit/import/batches', async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.featureImport) return importOff(reply)
    const repo = opts.featureImport
    return importRun(reply, async () => ({ batches: await repo.list(actor) }))
  })
  app.post<{ Body: Record<string, unknown> }>('/api/edit/import/batches', async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.featureImport) return importOff(reply)
    const input = parseBegin(req.body)
    if ('error' in input) return reply.code(400).send({ message: input.error })
    const repo = opts.featureImport
    return importRun(reply, async () => {
      const id = await repo.begin(actor, input)
      req.log.info({ actor, batch: id, file: input.fileName, rows: input.nRows }, 'import batch begun')
      return { id }
    })
  })
  app.post<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/import/batches/:id/rows', { bodyLimit: MAX_EXPORT_BYTES }, async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.featureImport) return importOff(reply)
    const id = batchIdOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '沒有這個匯入批次' })
    const rows = parseRows(req.body?.rows)
    if ('error' in rows) return reply.code(400).send({ message: rows.error })
    const repo = opts.featureImport
    return importRun(reply, async () => ({ results: await repo.rows(actor, id, rows) }))
  })
  for (const [path, act] of [['finish', 'finish'], ['undo', 'undo']] as const) {
    app.post<{ Params: { id: string } }>(`/api/edit/import/batches/:id/${path}`, async (req, reply) => {
      const actor = await requireFeatEdit(req, reply)
      if (!actor) return
      if (!opts.featureImport) return importOff(reply)
      const id = batchIdOf(req.params.id)
      if (id === null) return reply.code(404).send({ message: '沒有這個匯入批次' })
      const repo = opts.featureImport
      return importRun(reply, async () => {
        const batch = await repo[act](actor, id)
        req.log.info({ actor, batch: id, status: batch.status }, `import batch ${act}`)
        notifyReview(req.log, batch.review, 'submitted')   // 0139：審查開關打開時自成一批送審
        return { batch }
      })
    })
  }
  app.get<{ Params: { id: string } }>('/api/edit/import/batches/:id/problems', async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.featureImport) return importOff(reply)
    const id = batchIdOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '沒有這個匯入批次' })
    const repo = opts.featureImport
    return importRun(reply, async () => ({ problems: await repo.problems(actor, id) }))
  })
  // 0136：新版沒有的、差異的列表與逐筆決定
  app.post<{ Body: Record<string, unknown> }>('/api/edit/import/missing', { bodyLimit: MAX_EXPORT_BYTES }, async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.featureImport) return importOff(reply)
    const scheme = parseScheme(req.body?.scheme)
    if (scheme === null) return reply.code(400).send({ message: '有外部識別碼時要指定種類' })
    if (typeof scheme === 'object') return reply.code(400).send({ message: scheme.error })
    const exts = parseExts(req.body?.exts)
    if ('error' in exts) return reply.code(400).send({ message: exts.error })
    const repo = opts.featureImport
    return importRun(reply, async () => ({ missing: await repo.missing(actor, scheme, exts) }))
  })
  app.get<{ Params: { id: string } }>('/api/edit/import/batches/:id/conflicts', async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.featureImport) return importOff(reply)
    const id = batchIdOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '沒有這個匯入批次' })
    const repo = opts.featureImport
    return importRun(reply, async () => ({ conflicts: await repo.conflicts(actor, id) }))
  })
  app.post<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/import/batches/:id/resolve', async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.featureImport) return importOff(reply)
    const id = batchIdOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '沒有這個匯入批次' })
    const ids = parseConflictIds(req.body?.ids)
    if ('error' in ids) return reply.code(400).send({ message: ids.error })
    if (typeof req.body?.take !== 'boolean') return reply.code(400).send({ message: '資料格式不對' })
    const take = req.body.take
    const repo = opts.featureImport
    return importRun(reply, async () => {
      const r = await repo.resolve(actor, id, ids, take)
      req.log.info({ actor, batch: id, n: ids.length, take, review: r.review?.id }, 'import conflicts resolved')
      notifyReview(req.log, r.review, 'submitted')   // 0139：審查開關打開時自成一批送審
      return r
    })
  })

  // ---------------------------------------------------------------- 通用編輯（全面整合 U2；決策紀錄第 34 條，0074、0075）
  // 新增的圖層先用；內建四類與沒有幾何的由資料庫擋寫入。放在 /api/edit/:kind 之前（固定的路徑優先）
  const posIntOf = (v: unknown): number | null => (typeof v === 'string' && /^[1-9]\d{0,15}$/.test(v) ? Number(v) : null)

  app.get<{ Querystring: { layer?: unknown; bbox?: unknown; inactive?: unknown } }>('/api/edit/shapes', async (req, reply) => {
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    // 可以一次讀好幾個圖層：layer=building,water（最多 50 個）
    const layers = typeof req.query.layer === 'string' ? [...new Set(req.query.layer.split(','))] : []
    if (!layers.length || layers.length > 50 || !layers.every((x) => LAYER_RE.test(x))) return reply.code(400).send({ message: '請指定圖層代碼（layer）' })
    const bbox = parseBBox(req.query.bbox)
    if (isProblem(bbox)) return reply.code(400).send({ message: bbox.error })
    const r = await opts.generic.listShapes(layers, bbox, req.query.inactive === '1', actor)
    return reply.header('Cache-Control', 'no-store').send({ type: 'FeatureCollection', ...r })
  })

  app.get<{ Params: { id: string }; Querystring: { featureId?: unknown } }>('/api/edit/shapes/:id', async (req, reply) => {
    const id = idOf(req.params.id)
    const fid = posIntOf(req.query.featureId)
    if (!id || !fid) return reply.code(404).send({ message: '找不到這個形狀' })
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const f = await opts.generic.getShape(id, fid, actor)
    if (!f) return reply.code(404).send({ message: '找不到這個形狀' })
    return reply.header('Cache-Control', 'no-store').send(f)
  })

  app.get<{ Params: { id: string } }>('/api/edit/features/:id', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const f = await opts.generic.getFeature(id, actor)
    if (!f) return reply.code(404).send({ message: '找不到這筆資料' })
    return reply.header('Cache-Control', 'no-store').send(f)
  })

  app.post<{ Body: Record<string, unknown> }>('/api/edit/features', async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const input = parseFeatureCreate(req.body ?? {})
    if (isProblem(input)) return reply.code(400).send({ message: input.error })
    try {
      const id = await opts.generic.createFeature(actor, input)
      return reply.code(201).send(await opts.generic.getFeature(id, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.put<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/features/:id', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const body = req.body ?? {}
    const base = parseBaseVersion(body.baseVersion)
    if (isProblem(base)) return reply.code(400).send({ message: base.error })
    const input = parseFeatureInput(body)
    if (isProblem(input)) return reply.code(400).send({ message: input.error })
    // 從這一筆解除坐落於的地標（0061；0080 由建物的 PUT 搬過來，按儲存時一起存）
    const unlink = parseUnlink(body.unlinkOccupants)
    if (isProblem(unlink)) return reply.code(400).send({ message: unlink.error })
    try {
      await opts.generic.updateFeature(actor, id, base, input, unlink)
      return reply.send(await opts.generic.getFeature(id, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.delete<{ Params: { id: string }; Querystring: { baseVersion?: unknown } }>('/api/edit/features/:id', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const base = posIntOf(req.query.baseVersion)
    if (!base) return reply.code(400).send({ message: '缺少 baseVersion（編輯前讀到的版本號）；請重新載入後再編輯' })
    try {
      await opts.generic.removeFeature(actor, id, base)
      // 不刪資料：回傳改成歇業／已消失之後的樣子
      return reply.send(await opts.generic.getFeature(id, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.post<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/features/:id/shapes', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const body = req.body ?? {}
    const base = parseBaseVersion(body.baseVersion)
    if (isProblem(base)) return reply.code(400).send({ message: base.error })
    const input = parseShapeAdd(body)
    if (isProblem(input)) return reply.code(400).send({ message: input.error })
    try {
      const gid = await opts.generic.addShape(actor, id, base, input)
      return reply.code(201).send(await opts.generic.getShape(gid, id, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.put<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/shapes/:id', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這個形狀' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const u = parseShapeUpdate(req.body ?? {}, id)
    if (isProblem(u)) return reply.code(400).send({ message: u.error })
    try {
      await opts.generic.updateShape(actor, id, u)
      return reply.send(await opts.generic.getShape(id, u.featureId, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.delete<{ Params: { id: string }; Querystring: { featureId?: unknown; baseVersion?: unknown; geomVersion?: unknown } }>('/api/edit/shapes/:id', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這個形狀' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const fid = posIntOf(req.query.featureId)
    const base = posIntOf(req.query.baseVersion)
    const gv = posIntOf(req.query.geomVersion)
    if (!fid) return reply.code(400).send({ message: '缺少形狀所屬的圖徵（featureId）' })
    if (!base || !gv) return reply.code(400).send({ message: '缺少圖徵或形狀的版本號；請重新載入後再編輯' })
    try {
      await opts.generic.removeShape(actor, fid, base, id, gv)
      return reply.send(await opts.generic.getFeature(fid, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  // 形狀操作（全面整合 U3，0076）：截斷、接合、合併面／併成多塊、拆開。回傳新的一筆或保留那筆的屬性
  app.post<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/shapes/:id/cut', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這個形狀' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const b = req.body ?? {}
    const fid = typeof b.featureId === 'number' && Number.isSafeInteger(b.featureId) && b.featureId > 0 ? b.featureId : null
    const base = parseBaseVersion(b.baseVersion)
    if (!fid) return reply.code(400).send({ message: '缺少形狀所屬的圖徵（featureId）' })
    if (isProblem(base)) return reply.code(400).send({ message: base.error })
    const keep = parseShapeGeometry(b.keep, 'line')
    if (isProblem(keep)) return reply.code(400).send({ message: keep.error })
    const take = parseShapeGeometry(b.take, 'line')
    if (isProblem(take)) return reply.code(400).send({ message: take.error })
    try {
      const nid = await opts.generic.cutShape(actor, fid, id, base, keep, take)
      return reply.send(await opts.generic.getFeature(nid, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.post<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/shapes/:id/join', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這個形狀' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const j = parseShapeJoin(req.body ?? {})
    if (isProblem(j)) return reply.code(400).send({ message: j.error })
    if (j.otherId === id && j.otherFeatureId === j.featureId) return reply.code(400).send({ message: '請選另一條線來接合' })
    try {
      await opts.generic.joinShapes(actor, id, j)
      return reply.send(await opts.generic.getFeature(j.featureId, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.post<{ Params: { id: string; mode: string }; Body: Record<string, unknown> }>('/api/edit/shapes/:id/:mode', async (req, reply) => {
    const id = idOf(req.params.id)
    const mode = req.params.mode === 'merge-area' ? 'merge' : req.params.mode === 'collect' ? 'collect' : null
    if (!id || !mode) return reply.code(404).send({ message: '沒有這種形狀操作' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const p = parseShapePair(req.body ?? {})
    if (isProblem(p)) return reply.code(400).send({ message: p.error })
    try {
      const movedLocatedIn = await opts.generic.pairShapes(actor, mode, id, p)
      return reply.send({ movedLocatedIn })
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  app.post<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/features/:id/split', async (req, reply) => {
    const id = idOf(req.params.id)
    if (!id) return reply.code(404).send({ message: '找不到這筆資料' })
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
    const b = req.body ?? {}
    const base = parseBaseVersion(b.baseVersion)
    if (isProblem(base)) return reply.code(400).send({ message: base.error })
    const take = parseShapeSplit(b.take)
    if (isProblem(take)) return reply.code(400).send({ message: take.error })
    try {
      const nid = await opts.generic.splitShapes(actor, id, base, take)
      return reply.send(await opts.generic.getFeature(nid, actor))
    } catch (e) {
      return sendEditError(reply, e)
    }
  })

  // 切路口（0088，T2b；決策紀錄第 36 條，使用者 2026-11-11「先預覽再確認」）：預覽不留資料；確認時送回預覽看到的道路與路口面
  for (const [path, confirm] of [['/api/edit/junctions/preview', false], ['/api/edit/junctions', true]] as const) {
    app.post<{ Body: Record<string, unknown> }>(path, async (req, reply) => {
      const actor = await requireFeatEdit(req, reply)
      if (!actor) return
      if (!opts.generic) return reply.code(503).send({ message: '通用編輯未啟用' })
      const p = parseJunctionCut(req.body ?? {}, confirm)
      if (isProblem(p)) return reply.code(400).send({ message: p.error })
      try {
        return reply.code(confirm ? 201 : 200).send(await opts.generic.cutJunction(actor, p.at, p.expect))
      } catch (e) {
        return sendEditError(reply, e)
      }
    })
  }

  // ---- 後台（決策紀錄第 19 條）：只有管理者。/admin/ 頁面由 nginx 擋，API 在這裡擋（四層把關的第一、二層）----
  /** 只檢查登入者是管理者（不管哪個後台功能有沒有啟用） */
  const requireAdminRole = async (req: FastifyRequest, reply: FastifyReply): Promise<string | null> => {
    const r = await auth.check(tokenOf(req), 'admin')
    if (r.status === 204) return r.user
    if (r.status === 401) reply.code(401).send({ message: '請先登入' })
    else reply.code(403).send({ message: gateText(r.reason, '只有管理者能使用後台') })
    return null
  }
  const requireAdmin = async (req: FastifyRequest, reply: FastifyReply): Promise<string | null> => {
    const actor = await requireAdminRole(req, reply)
    if (actor && !opts.admin) {
      reply.code(503).send({ message: '後台功能未啟用' })
      return null
    }
    return actor
  }
  /** 帳號與群組（0115）：只有進階管理者（admin_r） */
  const requireAccountAdmin = async (req: FastifyRequest, reply: FastifyReply): Promise<string | null> => {
    const r = await auth.check(tokenOf(req), 'admin_r')
    if (r.status === 204) {
      if (opts.admin) return r.user
      reply.code(503).send({ message: '後台功能未啟用' })
      return null
    }
    if (r.status === 401) reply.code(401).send({ message: '請先登入' })
    else reply.code(403).send({ message: gateText(r.reason, '帳號與群組只有進階管理者能管理') })
    return null
  }
  const sendAdminError = (reply: FastifyReply, e: unknown) => {
    if (e instanceof AdminError) return reply.code(e.status).send({ message: e.message })
    throw e
  }
  // 後台的回應都含帳號資料或臨時密碼：不讓瀏覽器、代理留存
  const noStore = (reply: FastifyReply) => reply.header('Cache-Control', 'no-store')

  app.get('/api/admin/users', async (req, reply) => {
    if (!(await requireAccountAdmin(req, reply))) return
    return noStore(reply).send({ users: await opts.admin!.listUsers() })
  })
  app.post<{ Body: Record<string, unknown> }>('/api/admin/users', async (req, reply) => {
    const actor = await requireAccountAdmin(req, reply)
    if (!actor) return
    const u = parseNewUser(req.body)
    if (isAdminProblem(u)) return reply.code(400).send({ message: u.error })
    const tempPassword = newTempPassword()
    try {
      const user = await opts.admin!.createUser(actor, u, await hashPassword(tempPassword))
      // 臨時密碼只在這個回應出現一次（不存、不記錄）
      return noStore(reply).code(201).send({ user, tempPassword })
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })
  app.patch<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/admin/users/:id', async (req, reply) => {
    const actor = await requireAccountAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這個帳號' })
    const p = parseUserPatch(req.body)
    if (isAdminProblem(p)) return reply.code(400).send({ message: p.error })
    try {
      return noStore(reply).send({ user: await opts.admin!.updateUser(actor, id, p) })
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })
  app.post<{ Params: { id: string } }>('/api/admin/users/:id/reset-password', async (req, reply) => {
    const actor = await requireAccountAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這個帳號' })
    const tempPassword = newTempPassword()
    try {
      await opts.admin!.resetPassword(actor, id, await hashPassword(tempPassword))
      return noStore(reply).send({ tempPassword })
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })
  app.post<{ Params: { id: string } }>('/api/admin/users/:id/unlock', async (req, reply) => {
    const actor = await requireAccountAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這個帳號' })
    try {
      await opts.admin!.unlock(actor, id)
      return reply.code(204).send()
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })

  // 帳號申請、邀請連結（0124；決策紀錄第 45 條）：只有進階管理者（資料庫再擋一次）
  const signupAdmin = async (req: FastifyRequest, reply: FastifyReply): Promise<string | null> => {
    const r = await auth.check(tokenOf(req), 'admin_r')
    if (r.status === 204) {
      if (opts.signup) return r.user
      reply.code(503).send({ message: '申請帳號的功能未啟用' })
      return null
    }
    if (r.status === 401) reply.code(401).send({ message: '請先登入' })
    else reply.code(403).send({ message: gateText(r.reason, '帳號與群組只有進階管理者能管理') })
    return null
  }
  app.get('/api/admin/signups', async (req, reply) => {
    const actor = await signupAdmin(req, reply)
    if (!actor) return
    try {
      return noStore(reply).send(await opts.signup!.list(actor))
    } catch (e) {
      return sendSignupError(reply, e)
    }
  })
  app.post<{ Params: { id: string } }>('/api/admin/signups/:id/approve', async (req, reply) => {
    const actor = await signupAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這件申請（可能已經處理過）' })
    try {
      const u = await opts.signup!.approve(actor, id)
      // 通知申請者（0125）；寄不出去不影響核准，回應帶 mailed 讓後台顯示
      const sent = u.email && mailer
        ? await mailer.send('application_approved', u.email, u.locale, { name: u.displayName, username: u.username, link: `${mailer.linkOrigin}/` }, u.userId)
        : null
      return noStore(reply).send({ userId: u.userId, mailed: sent?.ok === true, mailError: sent && !sent.ok ? sent.error : null })
    } catch (e) {
      return sendSignupError(reply, e)
    }
  })
  app.delete<{ Params: { id: string } }>('/api/admin/signups/:id', async (req, reply) => {
    const actor = await signupAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這件申請（可能已經處理過）' })
    try {
      const a = await opts.signup!.reject(actor, id)
      const sent = a.email && mailer
        ? await mailer.send('application_rejected', a.email, a.locale, { name: a.displayName, username: a.username }, id)
        : null
      return noStore(reply).send({ mailed: sent?.ok === true, mailError: sent && !sent.ok ? sent.error : null })
    } catch (e) {
      return sendSignupError(reply, e)
    }
  })
  app.get('/api/admin/invites', async (req, reply) => {
    const actor = await signupAdmin(req, reply)
    if (!actor) return
    try {
      return noStore(reply).send({ invites: await opts.signup!.listInvites(actor) })
    } catch (e) {
      return sendSignupError(reply, e)
    }
  })
  app.post<{ Body: Record<string, unknown> }>('/api/admin/invites', async (req, reply) => {
    const actor = await signupAdmin(req, reply)
    if (!actor) return
    const p = parseInviteInput(req.body)
    if (isSignupProblem(p)) return reply.code(400).send({ message: p.error })
    // 權杖只在這個回應出現一次（資料庫只存雜湊）；連結由前端依目前的網址組（區網、對外網址都能用）
    const token = newSessionToken()
    let invite: { id: number; expiresAt: string }
    try {
      invite = await opts.signup!.createInvite(actor, hashSessionToken(token), p.groups, p.note)
    } catch (e) {
      return sendSignupError(reply, e)
    }
    // 有填 email 就寄邀請信（0125）：連結用 MAIL_LINK_ORIGIN（信要給外面的人點）；email 寄完不存，只記寄出的時間
    let mail: { sent: boolean; error: string | null } | null = null
    if (p.email && mailer) {
      const info = await opts.signup!.checkInvite(hashSessionToken(token))
      const en = mailLang(p.locale) === 'en'
      const inviter = (await accountMail?.userContact(actor))?.displayName ?? actor
      const sent = await mailer.send('invite', p.email, p.locale, {
        inviter,
        groups: (info?.groups ?? []).map((g) => (en && g.nameEn ? g.nameEn : g.name)).join(en ? ', ' : '、'),
        until: mailTime(new Date(invite.expiresAt), p.locale),
        link: mailer.link('invite', token),
      }, invite.id)
      if (sent.ok) await opts.signup!.inviteMailed(actor, invite.id).catch((e) => req.log.error(e, '記錄邀請信寄出時間失敗'))
      mail = { sent: sent.ok, error: sent.ok ? null : sent.error }
    }
    return noStore(reply).code(201).send({ ...invite, token, mail })
  })
  app.delete<{ Params: { id: string } }>('/api/admin/invites/:id', async (req, reply) => {
    const actor = await signupAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '這個邀請已經用過或作廢了' })
    try {
      await opts.signup!.revokeInvite(actor, id)
      return reply.code(204).send()
    } catch (e) {
      return sendSignupError(reply, e)
    }
  })

  // 系統寄信（0125）：設定狀態、最近的寄信紀錄、寄測試信給自己；只有進階管理者（資料庫再擋一次）
  const mailAdmin = async (req: FastifyRequest, reply: FastifyReply): Promise<string | null> => {
    const r = await auth.check(tokenOf(req), 'admin_r')
    if (r.status === 204) {
      if (mailer && accountMail) return r.user
      reply.code(503).send({ message: '寄信的功能未啟用' })
      return null
    }
    if (r.status === 401) reply.code(401).send({ message: '請先登入' })
    else reply.code(403).send({ message: gateText(r.reason, '帳號與群組只有進階管理者能管理') })
    return null
  }
  app.get('/api/admin/mail', async (req, reply) => {
    const actor = await mailAdmin(req, reply)
    if (!actor) return
    try {
      return noStore(reply).send({ ...mailer!.getStatus(), linkOrigin: mailer!.linkOrigin, log: await mailer!.logs(actor, 50) })
    } catch (e) {
      return sendSignupError(reply, e)
    }
  })
  app.post('/api/admin/mail/test', async (req, reply) => {
    const actor = await mailAdmin(req, reply)
    if (!actor) return
    const me = await accountMail!.userContact(actor)
    if (!me?.email) return reply.code(400).send({ message: '你的帳號還沒有確認過的 email' })
    const sent = await mailer!.send('test', me.email, me.locale, { name: me.displayName, at: mailTime(new Date(), me.locale) }, me.userId)
    if (!sent.ok) return reply.code(502).send({ message: `測試信寄不出去：${sent.error}` })
    return noStore(reply).send({ message: `測試信已寄到 ${me.email}` })
  })

  // 群組（0115；決策紀錄第 44 條）：只有進階管理者；不能給出比自己多的權限由資料庫擋
  app.get('/api/admin/groups', async (req, reply) => {
    if (!(await requireAccountAdmin(req, reply))) return
    return noStore(reply).send({ groups: await opts.admin!.listGroups() })
  })
  app.post<{ Body: Record<string, unknown> }>('/api/admin/groups', async (req, reply) => {
    const actor = await requireAccountAdmin(req, reply)
    if (!actor) return
    const g = parseGroup(req.body)
    if (isAdminProblem(g)) return reply.code(400).send({ message: g.error })
    try {
      return noStore(reply).code(201).send({ group: await opts.admin!.saveGroup(actor, null, g) })
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })
  app.put<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/admin/groups/:id', async (req, reply) => {
    const actor = await requireAccountAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這個群組' })
    const g = parseGroup(req.body)
    if (isAdminProblem(g)) return reply.code(400).send({ message: g.error })
    try {
      return noStore(reply).send({ group: await opts.admin!.saveGroup(actor, id, g) })
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })
  app.delete<{ Params: { id: string } }>('/api/admin/groups/:id', async (req, reply) => {
    const actor = await requireAccountAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這個群組' })
    try {
      await opts.admin!.deleteGroup(actor, id)
      return reply.code(204).send()
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })

  // ---- 機敏標記（0117；決策紀錄第 44 條 P2）：分類、圖層、受限欄位只有進階管理者；逐筆在編輯頁，要進階編輯者。資料庫再擋一次 ----
  const sendSensitiveError = (reply: FastifyReply, e: unknown) => {
    if (e instanceof SensitiveError) return reply.code(e.status).send({ message: e.message })
    throw e
  }
  const requireSensitiveAdmin = async (req: FastifyRequest, reply: FastifyReply): Promise<string | null> => {
    const r = await auth.check(tokenOf(req), 'admin_r')
    if (r.status === 204) {
      if (opts.sensitive) return r.user
      reply.code(503).send({ message: '機敏設定未啟用' })
      return null
    }
    if (r.status === 401) reply.code(401).send({ message: '請先登入' })
    else reply.code(403).send({ message: gateText(r.reason, '機敏設定只有進階管理者能改') })
    return null
  }
  app.get('/api/admin/sensitive', async (req, reply) => {
    if (!(await requireSensitiveAdmin(req, reply))) return
    return noStore(reply).send(await opts.sensitive!.settings())
  })
  // 設之前先看影響幾筆（圖層依主要分類算，列出跟著變成機敏的另一層）
  app.get<{ Querystring: { kind?: string; code?: string } }>('/api/admin/sensitive/impact', async (req, reply) => {
    if (!(await requireSensitiveAdmin(req, reply))) return
    const t = parseSensitiveTarget(String(req.query.kind ?? ''), String(req.query.code ?? ''))
    if ('error' in t) return reply.code(400).send({ message: t.error })
    if (t.kind === 'attr') return reply.code(400).send({ message: '屬性欄位沒有影響筆數' })
    try {
      return noStore(reply).send(await opts.sensitive!.impact(t.kind, t.code))
    } catch (e) {
      return sendSensitiveError(reply, e)
    }
  })
  app.put<{ Params: { kind: string; code: string }; Body: unknown }>('/api/admin/sensitive/:kind/:code', async (req, reply) => {
    const actor = await requireSensitiveAdmin(req, reply)
    if (!actor) return
    const t = parseSensitiveTarget(req.params.kind, req.params.code)
    if ('error' in t) return reply.code(400).send({ message: t.error })
    const on = parseOn(req.body)
    if (typeof on !== 'boolean') return reply.code(400).send({ message: on.error })
    try {
      await opts.sensitive!.set(actor, t.kind, t.code, on)
      return noStore(reply).send(await opts.sensitive!.settings())
    } catch (e) {
      return sendSensitiveError(reply, e)
    }
  })
  // 編輯頁：一筆的機敏狀態與原因（編輯者都看得到）；改逐筆標記要進階編輯者
  app.get<{ Params: { id: string } }>('/api/edit/features/:id/sensitive', async (req, reply) => {
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.sensitive) return reply.code(503).send({ message: '機敏設定未啟用' })
    const id = idOf(req.params.id)
    const f = id === null ? null : await opts.sensitive.feature(id, actor)
    if (!f) return reply.code(404).send({ message: '找不到這筆資料' })
    return noStore(reply).send(f)
  })
  app.put<{ Params: { id: string }; Body: unknown }>('/api/edit/features/:id/sensitive', async (req, reply) => {
    const r = await auth.check(tokenOf(req), 'edit_r')
    if (r.status === 401) return reply.code(401).send({ message: '請先登入' })
    if (r.status !== 204) return reply.code(403).send({ message: gateText(r.reason, '逐筆的機敏標記只有進階編輯者能改') })
    if (!opts.sensitive) return reply.code(503).send({ message: '機敏設定未啟用' })
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這筆資料' })
    const on = parseOn(req.body)
    if (typeof on !== 'boolean') return reply.code(400).send({ message: on.error })
    try {
      await opts.sensitive.setFeature(r.user, id, on)
      return noStore(reply).send(await opts.sensitive.feature(id, r.user))
    } catch (e) {
      return sendSensitiveError(reply, e)
    }
  })

  app.get('/api/admin/settings', async (req, reply) => {
    if (!(await requireAdmin(req, reply))) return
    return noStore(reply).send({ settings: await opts.admin!.settings() })
  })
  app.put<{ Params: { key: string }; Body: Record<string, unknown> }>('/api/admin/settings/:key', async (req, reply) => {
    const actor = await requireAdmin(req, reply)
    if (!actor) return
    const v = parseSettingValue(req.body)
    if (isAdminProblem(v)) return reply.code(400).send({ message: v.error })
    try {
      await opts.admin!.setSetting(actor, req.params.key, v)
      return reply.code(204).send()
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })

  // 精選清單可能上千筆：依行政區、名稱、問題種類篩選並分頁（0024）
  app.get<{ Querystring: Record<string, unknown> }>('/api/admin/featured', async (req, reply) => {
    if (!(await requireAdmin(req, reply))) return
    const q = parseFeaturedQuery(req.query)
    if (isAdminProblem(q)) return reply.code(400).send({ message: q.error })
    return noStore(reply).send(await opts.admin!.featuredPage(q))
  })
  app.get('/api/admin/featured/areas', async (req, reply) => {
    if (!(await requireAdmin(req, reply))) return
    return noStore(reply).send({ areas: await opts.admin!.featuredAreas() })
  })
  // 地圖模式（0025）：畫面範圍內的精選；點到圖磚上的地標時取簡要資料
  app.get<{ Querystring: { bbox?: unknown } }>('/api/admin/featured/in-view', async (req, reply) => {
    if (!(await requireAdmin(req, reply))) return
    const box = parseViewBox(req.query?.bbox)
    if (isAdminProblem(box)) return reply.code(400).send({ message: box.error })
    return noStore(reply).send(await opts.admin!.featuredInView(box, 500))
  })
  app.get<{ Params: { id: string } }>('/api/admin/landmarks/:id/brief', async (req, reply) => {
    if (!(await requireAdmin(req, reply))) return
    const id = idOf(req.params.id)
    const b = id === null ? null : await opts.admin!.landmarkBrief(id)
    if (!b) return reply.code(404).send({ message: '地圖上沒有這個地標' })
    return noStore(reply).send({ landmark: b })
  })
  app.get('/api/admin/featured/issues', async (req, reply) => {
    if (!(await requireAdmin(req, reply))) return
    return noStore(reply).send({ issues: await opts.admin!.featuredIssues() })
  })
  // 太擠的每一群（0095）：哪一級、哪幾筆、群的中心
  app.get('/api/admin/featured/crowded', async (req, reply) => {
    if (!(await requireAdmin(req, reply))) return
    return noStore(reply).send({ groups: await opts.admin!.featuredCrowded() })
  })
  app.put<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/admin/featured/:id', async (req, reply) => {
    const actor = await requireAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這個地標' })
    const f = parseFeatured(req.body)
    if (isAdminProblem(f)) return reply.code(400).send({ message: f.error })
    try {
      await opts.admin!.setFeatured(actor, id, f)
      return reply.code(204).send()
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })
  app.delete<{ Params: { id: string } }>('/api/admin/featured/:id', async (req, reply) => {
    const actor = await requireAdmin(req, reply)
    if (!actor) return
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這個地標' })
    try {
      await opts.admin!.removeFeatured(actor, id)
      return reply.code(204).send()
    } catch (e) {
      return sendAdminError(reply, e)
    }
  })

  // ---- 分類（決策紀錄第 19 條補充「後台第 2 階段」；0026、0027）----
  const typeCode = (c: string) => (TYPE_CODE.test(c) ? c : null)
  const role = (r: string) => ((DISPLAY_ROLES as readonly string[]).includes(r) ? r : null)
  /** 執行一個後台動作：權限 → 參數 → 呼叫；AdminError 轉成狀態碼 */
  const adminDo = async (req: FastifyRequest, reply: FastifyReply, fn: (actor: string) => Promise<unknown>, code = 200) => {
    const actor = await requireAdmin(req, reply)
    if (!actor) return
    try {
      const r = await fn(actor)
      if (reply.sent) return
      return r === undefined ? reply.code(204).send() : noStore(reply).code(code).send(r)
    } catch (e) {
      return sendAdminError(reply, e)
    }
  }
  const bad = (reply: FastifyReply, message: string) => {
    reply.code(400).send({ message })
    return undefined
  }

  app.get('/api/admin/types', (req, reply) => adminDo(req, reply, async () => ({ types: await opts.admin!.types() })))
  app.post<{ Body: Record<string, unknown> }>('/api/admin/types', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const t = parseNewType(req.body)
      if (isAdminProblem(t)) return bad(reply, t.error)
      return { code: await opts.admin!.addType(actor, t.parent, t.segment, t.nameZh, t.nameEn) }
    }, 201))
  app.patch<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/types/:code', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      const i = parseTypeInfo(req.body)
      if (isAdminProblem(i)) return bad(reply, i.error)
      await opts.admin!.setTypeInfo(actor, c, i)
    }))
  app.delete<{ Params: { code: string } }>('/api/admin/types/:code', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      await opts.admin!.deleteType(actor, c)
    }))
  app.put<{ Params: { code: string; role: string }; Body: Record<string, unknown> }>('/api/admin/types/:code/display/:role', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      const r = role(req.params.role)
      if (!c || !r) return bad(reply, '分類代碼或幾何角色不正確')
      const d = parseDisplay(req.body)
      if (isAdminProblem(d)) return bad(reply, d.error)
      await opts.admin!.setTypeDisplay(actor, c, r, d)
    }))
  app.delete<{ Params: { code: string; role: string } }>('/api/admin/types/:code/display/:role', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      const r = role(req.params.role)
      if (!c || !r) return bad(reply, '分類代碼或幾何角色不正確')
      await opts.admin!.resetTypeDisplay(actor, c, r)
    }))
  app.get<{ Params: { code: string; role: string } }>('/api/admin/types/:code/display/:role/impact', (req, reply) =>
    adminDo(req, reply, async () => {
      const c = typeCode(req.params.code)
      const r = role(req.params.role)
      if (!c || !r) return bad(reply, '分類代碼或幾何角色不正確')
      return { n: await opts.admin!.displayImpact(c, r) }
    }))
  app.put<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/types/:code/hidden', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      if (typeof req.body?.hidden !== 'boolean') return bad(reply, 'hidden 要是 true 或 false')
      await opts.admin!.setTypeHidden(actor, c, req.body.hidden)
    }))
  app.get<{ Params: { code: string }; Querystring: { to?: string } }>('/api/admin/types/:code/merge-preview', (req, reply) =>
    adminDo(req, reply, async () => {
      const c = typeCode(req.params.code)
      const to = typeCode(String(req.query?.to ?? ''))
      if (!c || !to) return bad(reply, '分類代碼不正確')
      return await opts.admin!.mergePreview(c, to)
    }))
  app.post<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/types/:code/merge', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      const to = typeCode(String(req.body?.to ?? ''))
      if (!c || !to) return bad(reply, '分類代碼不正確')
      return { moved: await opts.admin!.mergeType(actor, c, to) }
    }))
  app.post<{ Params: { code: string } }>('/api/admin/types/:code/split', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      await opts.admin!.startSplit(actor, c)
    }))
  app.delete<{ Params: { code: string } }>('/api/admin/types/:code/split', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      await opts.admin!.cancelSplit(actor, c)
    }))
  app.get<{ Params: { code: string }; Querystring: Record<string, unknown> }>('/api/admin/types/:code/features', (req, reply) =>
    adminDo(req, reply, async () => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      const q = parseFeaturedQuery({ town: req.query?.town, q: req.query?.q, limit: req.query?.limit, offset: req.query?.offset })
      if (isAdminProblem(q)) return bad(reply, q.error)
      return await opts.admin!.typeFeatures(c, { q: q.q, town: q.town, limit: q.limit, offset: q.offset })
    }))
  app.post<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/types/:code/move', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      const to = typeCode(String(req.body?.to ?? ''))
      if (!c || !to) return bad(reply, '分類代碼不正確')
      const ids = parseIds(req.body?.ids)
      if (isAdminProblem(ids)) return bad(reply, ids.error)
      return await opts.admin!.moveFeatures(actor, c, to, ids)
    }))

  // ---- 樣式（後台第 3 階段；0030）----
  app.get('/api/admin/styles', (req, reply) => adminDo(req, reply, async () => ({ styles: await opts.admin!.styles() })))
  app.post<{ Body: Record<string, unknown> }>('/api/admin/styles', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const n = parseNewStyle(req.body)
      if (isAdminProblem(n)) return bad(reply, n.error)
      await opts.admin!.addStyle(actor, n.key, n.kind, n.style)
      return { key: n.key }
    }, 201))
  app.put<{ Params: { key: string }; Body: Record<string, unknown> }>('/api/admin/styles/:key', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      if (!STYLE_KEY.test(req.params.key)) return bad(reply, '樣式代碼不正確')
      const st = parseStyleBody(req.body)
      if (isAdminProblem(st)) return bad(reply, st.error)
      await opts.admin!.setStyle(actor, req.params.key, st)
    }))
  app.delete<{ Params: { key: string } }>('/api/admin/styles/:key', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      if (!STYLE_KEY.test(req.params.key)) return bad(reply, '樣式代碼不正確')
      await opts.admin!.deleteStyle(actor, req.params.key)
    }))
  // ---- 圖示（0048）：上傳的 SVG 先清理（style/svg.ts），回應列出拿掉了什麼；資料庫再擋一次
  app.get('/api/admin/icons', (req, reply) => adminDo(req, reply, async () => ({ icons: await opts.admin!.icons() })))
  app.put<{ Params: { key: string }; Body: Record<string, unknown> }>('/api/admin/icons/:key', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      if (!STYLE_KEY.test(req.params.key) || req.params.key.length > 40) return bad(reply, '圖示代碼：小寫英數字與底線，以點分段，最長 40 字（例如 gas_station）')
      const b = parseIconBody(req.body)
      if (isAdminProblem(b)) return bad(reply, b.error)
      await opts.admin!.saveIcon(actor, req.params.key, b.name, b.svg)
      return { svg: b.svg, removed: b.removed }
    }))
  app.delete<{ Params: { key: string } }>('/api/admin/icons/:key', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      if (!STYLE_KEY.test(req.params.key)) return bad(reply, '圖示代碼不正確')
      await opts.admin!.deleteIcon(actor, req.params.key)
    }))
  // ---- 圖層（0072；決策紀錄第 33 條）：新增圖層、套疊順序、主要分類指到哪個圖層、停用。規則在資料庫
  app.get('/api/admin/map-layers', (req, reply) => adminDo(req, reply, async () => await opts.admin!.mapLayers()))
  // 順序要放在 :code 之前（order 也符合圖層代碼的格式）
  app.put<{ Body: Record<string, unknown> }>('/api/admin/map-layers/order', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const codes = parseLayerOrder(req.body)
      if (isAdminProblem(codes)) return bad(reply, codes.error)
      await opts.admin!.setMapLayerOrder(actor, codes)
    }))
  app.put<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/map-layers/:code', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      if (!LAYER_CODE.test(req.params.code)) return bad(reply, '圖層代碼：小寫英文開頭，小寫英數字與底線，2～30 字（例如 boundary）')
      const l = parseMapLayer(req.body)
      if (isAdminProblem(l)) return bad(reply, l.error)
      await opts.admin!.saveMapLayer(actor, req.params.code, l.name, l.defaultOn, l.nameEn)
    }))
  app.put<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/map-layers/:code/active', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      if (!LAYER_CODE.test(req.params.code)) return bad(reply, '圖層代碼不正確')
      if (typeof req.body?.active !== 'boolean') return bad(reply, 'active 要是 true 或 false')
      await opts.admin!.setMapLayerActive(actor, req.params.code, req.body.active)
    }))
  // ---- 依密度決定出現級（0095；決策紀錄第 38 條 D2）：規則與上下限在資料庫，這裡只擋格式 ----
  app.get('/api/admin/density', (req, reply) => adminDo(req, reply, async () => await opts.admin!.densityStatus()))
  app.get('/api/admin/density/runs', (req, reply) => adminDo(req, reply, async () => ({ runs: await opts.admin!.densityRuns(30) })))
  // 預覽：算一次（約 3 秒）、不寫入
  app.post<{ Body: Record<string, unknown> }>('/api/admin/density/preview', (req, reply) =>
    adminDo(req, reply, async () => {
      const b = parseDensityBody(req.body)
      if (isAdminProblem(b)) return bad(reply, b.error)
      if (b.algo === 0) return bad(reply, '預覽要選格子配額或排擠距離')
      return await opts.admin!.densityPreview(b.algo, b.params)
    }))
  // 套用：存參數與算法並整批重算（關閉只存）
  app.post<{ Body: Record<string, unknown> }>('/api/admin/density/apply', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const b = parseDensityBody(req.body)
      if (isAdminProblem(b)) return bad(reply, b.error)
      return { result: await opts.admin!.densityApply(actor, b.algo, b.params) }
    }))
  app.put<{ Params: { code: string; role: string }; Body: Record<string, unknown> }>('/api/admin/types/:code/display/:role/density', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      const r = role(req.params.role)
      if (!c || !r) return bad(reply, '分類代碼或幾何角色不正確')
      const d = parseDensityRange(req.body)
      if (isAdminProblem(d)) return bad(reply, d.error)
      await opts.admin!.setTypeDensity(actor, c, r, d)
    }))

  // ---- 圖層之間的共端點連動（0079；使用者 2026-11-05）：同一個圖層內一律連動，不同圖層在這裡打開。規則在資料庫
  app.get('/api/admin/layer-links', (req, reply) => adminDo(req, reply, async () => await opts.admin!.layerLinks()))
  app.put<{ Body: Record<string, unknown> }>('/api/admin/layer-links', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const { a, b, on } = req.body ?? {}
      if (typeof a !== 'string' || typeof b !== 'string' || !LAYER_CODE.test(a) || !LAYER_CODE.test(b)) return bad(reply, '圖層代碼不正確')
      if (a === b) return bad(reply, '請選兩個不同的圖層（同一個圖層內一律連動，不用設定）')
      if (typeof on !== 'boolean') return bad(reply, 'on 要是 true 或 false')
      await opts.admin!.setLayerLink(actor, a, b, on)
    }))
  app.put<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/mains/:code/layer', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      const l = parseMainLayer(req.body)
      if (isAdminProblem(l)) return bad(reply, l.error)
      await opts.admin!.setMainLayer(actor, c, l)
    }))
  app.put<{ Params: { code: string; role: string }; Body: Record<string, unknown> }>('/api/admin/types/:code/display/:role/style', (req, reply) =>
    adminDo(req, reply, async (actor) => {
      const c = typeCode(req.params.code)
      const r = role(req.params.role)
      const k = typeof req.body?.styleKey === 'string' ? req.body.styleKey : ''
      if (!c || !r || !STYLE_KEY.test(k)) return bad(reply, '分類代碼、幾何角色或樣式代碼不正確')
      await opts.admin!.setTypeStyle(actor, c, r, k)
    }))

  // ---- 分類屬性欄位（0043；決策紀錄第 20 條與 2026-10-18 補充）----
  // 查詢面板：檢視者以上（決策紀錄第 13 條：登入才能查屬性），只限地圖上看得到的圖徵。nginx 不擋 /api/，在這裡擋
  const sendAttrError = (reply: FastifyReply, e: unknown) => {
    if (e instanceof AttrError) return reply.code(e.status).send({ message: e.message })
    throw e
  }
  app.get<{ Params: { id: string } }>('/api/features/:id/attrs', async (req, reply) => {
    const r = await auth.check(tokenOf(req), 'view')
    if (r.status === 401) return reply.code(401).send({ message: '登入後才能查詢屬性' })
    if (r.status !== 204) return reply.code(403).send({ message: gateText(r.reason, '沒有權限查詢屬性') })
    if (!opts.attrs) return reply.code(503).send({ message: '屬性功能未啟用' })
    const id = idOf(req.params.id)
    const classes = id === null ? null : await opts.attrs.featureAttrs(id, 'public', r.permissions.includes('view_r') ? 'all' : undefined)
    if (!classes) return reply.code(404).send({ message: '地圖上沒有這筆資料' })
    return reply.header('Cache-Control', 'no-store').send({ classes })
  })
  // 編輯頁：任何狀態的圖徵、表單用的欄位定義、改屬性
  app.get<{ Params: { id: string } }>('/api/edit/features/:id/attrs', async (req, reply) => {
    const actor = await requireEditor(req, reply)
    if (!actor) return
    if (!opts.attrs) return reply.code(503).send({ message: '屬性功能未啟用' })
    const id = idOf(req.params.id)
    const classes = id === null ? null : await opts.attrs.featureAttrs(id, 'edit', undefined, actor)
    if (!classes) return reply.code(404).send({ message: '找不到這筆資料' })
    return reply.header('Cache-Control', 'no-store').send({ classes })
  })
  app.get<{ Params: { code: string } }>('/api/edit/types/:code/attr-defs', async (req, reply) => {
    if (!(await requireEditor(req, reply))) return
    if (!opts.attrs) return reply.code(503).send({ message: '屬性功能未啟用' })
    if (!TYPE_CODE.test(req.params.code)) return reply.code(400).send({ message: '分類代碼不正確' })
    return reply.header('Cache-Control', 'no-store').send({ defs: await opts.attrs.typeAttrDefs(req.params.code, await sensOf(req)) })
  })
  app.patch<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/edit/features/:id/attrs', async (req, reply) => {
    const actor = await requireFeatEdit(req, reply)
    if (!actor) return
    if (!opts.attrs) return reply.code(503).send({ message: '屬性功能未啟用' })
    const id = idOf(req.params.id)
    if (id === null) return reply.code(404).send({ message: '找不到這筆資料' })
    const p = parseAttrPatch(req.body)
    if (isAttrProblem(p)) return reply.code(400).send({ message: p.error })
    try {
      return reply.send({ attrs: await opts.attrs.patch(actor, id, p.typeCode, p.values, p.expected) })
    } catch (e) {
      return sendAttrError(reply, e)
    }
  })

  // 後台：欄位定義、代碼表（管理者）
  const attrDo = async (req: FastifyRequest, reply: FastifyReply, fn: (actor: string, a: AttrRepo) => Promise<unknown>, code = 200) => {
    const actor = await requireAdminRole(req, reply)
    if (!actor) return
    if (!opts.attrs) return reply.code(503).send({ message: '屬性功能未啟用' })
    try {
      const r = await fn(actor, opts.attrs)
      if (reply.sent) return
      return r === undefined ? reply.code(204).send() : noStore(reply).code(code).send(r)
    } catch (e) {
      return sendAttrError(reply, e)
    }
  }
  const attrIdOf = (s: string) => (/^[1-9]\d{0,8}$/.test(s) ? Number(s) : null)
  app.get<{ Params: { code: string } }>('/api/admin/types/:code/attrs', (req, reply) =>
    attrDo(req, reply, async (_, a) => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      return { defs: await a.adminDefs(c) }
    }))
  app.post<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/types/:code/attrs', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      const d = parseNewAttrDef(req.body)
      if (isAttrProblem(d)) return bad(reply, d.error)
      return { id: await a.addDef(actor, c, d) }
    }, 201))
  app.put<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/types/:code/attrs/order', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      const c = typeCode(req.params.code)
      if (!c) return bad(reply, '分類代碼不正確')
      const ids = parseIdList(req.body?.ids)
      if (isAttrProblem(ids)) return bad(reply, ids.error)
      await a.setDefOrder(actor, c, ids)
    }))
  app.patch<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/admin/attrs/:id', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      const id = attrIdOf(req.params.id)
      if (id === null) return bad(reply, '欄位編號不正確')
      // 型別不能改：這裡只用來檢查單位、上下限、字數上限能不能給（給錯了資料庫的 CHECK 也會擋）
      const dt = req.body?.dataType as DataType
      if (!DATA_TYPES.includes(dt)) return bad(reply, '缺少欄位的型別')
      const d = parseAttrDefPatch(req.body, dt)
      if (isAttrProblem(d)) return bad(reply, d.error)
      await a.setDef(actor, id, d)
    }))
  app.put<{ Params: { id: string }; Body: Record<string, unknown> }>('/api/admin/attrs/:id/state', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      const id = attrIdOf(req.params.id)
      const st = req.body?.state
      if (id === null || (st !== 'active' && st !== 'retired')) return bad(reply, '欄位編號或狀態不正確')
      await a.setDefState(actor, id, st)
    }))
  app.delete<{ Params: { id: string } }>('/api/admin/attrs/:id', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      const id = attrIdOf(req.params.id)
      if (id === null) return bad(reply, '欄位編號不正確')
      await a.deleteDef(actor, id)
    }))
  app.get<{ Params: { id: string }; Querystring: Record<string, unknown> }>('/api/admin/attrs/:id/missing', (req, reply) =>
    attrDo(req, reply, async (_, a) => {
      const id = attrIdOf(req.params.id)
      const limit = req.query?.limit === undefined ? 50 : Number(req.query.limit)
      const offset = req.query?.offset === undefined ? 0 : Number(req.query.offset)
      if (id === null || !Number.isInteger(limit) || limit < 1 || limit > 200 || !Number.isInteger(offset) || offset < 0) {
        return bad(reply, '欄位編號或分頁不正確')
      }
      return await a.missing(id, limit, offset)
    }))
  app.get('/api/admin/code-lists', (req, reply) => attrDo(req, reply, async (_, a) => ({ lists: await a.codeLists() })))
  app.post<{ Body: Record<string, unknown> }>('/api/admin/code-lists', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      const l = parseCodeList(req.body, true)
      if (isAttrProblem(l)) return bad(reply, l.error)
      await a.addCodeList(actor, l.code, l.name, l.note, l.nameEn ?? null)
      return { code: l.code }
    }, 201))
  app.patch<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/code-lists/:code', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      if (!LIST_CODE.test(req.params.code)) return bad(reply, '代碼表代碼不正確')
      const l = parseCodeList(req.body, false)
      if (isAttrProblem(l)) return bad(reply, l.error)
      await a.setCodeList(actor, req.params.code, l.name, l.note, l.state, l.nameEn)
    }))
  app.delete<{ Params: { code: string } }>('/api/admin/code-lists/:code', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      if (!LIST_CODE.test(req.params.code)) return bad(reply, '代碼表代碼不正確')
      await a.deleteCodeList(actor, req.params.code)
    }))
  app.put<{ Params: { code: string; item: string }; Body: Record<string, unknown> }>('/api/admin/code-lists/:code/items/:item', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      if (!LIST_CODE.test(req.params.code) || !ITEM_CODE.test(req.params.item)) return bad(reply, '代碼表或選項代碼不正確')
      const it = parseCodeItem(req.body)
      if (isAttrProblem(it)) return bad(reply, it.error)
      await a.setCodeItem(actor, req.params.code, req.params.item, it.name, it.sortOrder, it.state, it.nameEn)
    }))
  app.delete<{ Params: { code: string; item: string } }>('/api/admin/code-lists/:code/items/:item', (req, reply) =>
    attrDo(req, reply, async (actor, a) => {
      if (!LIST_CODE.test(req.params.code) || !ITEM_CODE.test(req.params.item)) return bad(reply, '代碼表或選項代碼不正確')
      await a.deleteCodeItem(actor, req.params.code, req.params.item)
    }))

  // 健康檢查一律 200（清快取失敗不該讓容器被判定不健康而重啟），清快取的狀態另外列出，部署驗收會看
  app.get('/api/health', QUIET, async () =>({ ok: true, tilePurge: opts.tilePurge?.() ?? null, tileBuild: opts.tileBuild?.() ?? null, mail: mailer?.getPublicStatus() ?? null, attribution: opts.attribution?.status() ?? null }))

  // ---- 介面的語言（0108；決策紀錄第 40 條「修改」）：語言清單與譯文訪客也要；帳號記住語言；後台上傳、下載、檢核 ----
  const loadCatalog = async () => (opts.i18nCatalog ? await opts.i18nCatalog() : null)
  app.get('/api/i18n/languages', async (_req, reply) => {
    if (!opts.i18n) return reply.code(503).send({ message: '語言服務未啟用' })
    let languages = await opts.i18n.languages()
    // 繁中或英文還沒有（啟動時索引目錄還沒部署上來）：依索引目錄補建
    if (!BASE_LANGUAGES.every((b) => languages.some((l) => l.code === b.code)) && (await seedBaseLanguages(opts.i18n, loadCatalog)).length) {
      languages = await opts.i18n.languages()
    }
    return reply.header('Cache-Control', 'no-cache').send({ languages })
  })
  // 資料庫裡名稱的英文（0109；決策紀錄第 40 條 L3）：訪客可讀，前端只在英文介面讀一次
  app.get('/api/i18n/names', async (req, reply) => {
    if (!opts.i18n) return reply.code(503).send({ message: '語言服務未啟用' })
    const n = await opts.i18n.names()
    const tag = `"${n.etag}"`
    reply.header('ETag', tag).header('Cache-Control', 'no-cache')
    if (req.headers['if-none-match'] === tag) return reply.code(304).send()
    return n.names
  })
  app.get<{ Params: { code: string } }>('/api/i18n/messages/:code', async (req, reply) => {
    if (!opts.i18n) return reply.code(503).send({ message: '語言服務未啟用' })
    if (!LOCALE_RE.test(req.params.code)) return reply.code(400).send({ message: '語言代碼不正確' })
    const m = await opts.i18n.messages(req.params.code)
    if (!m) return reply.code(404).send({ message: '沒有這個語言' })
    // 帶版本標記：沒變時回 304（同地圖樣式）
    const tag = `"${m.etag}"`
    reply.header('ETag', tag).header('Cache-Control', 'no-cache')
    if (req.headers['if-none-match'] === tag) return reply.code(304).send()
    return { code: req.params.code, messages: m.messages }
  })
  app.put<{ Body: { locale?: unknown } }>('/api/auth/locale', async (req, reply) => {
    if (!opts.i18n) return reply.code(503).send({ message: '語言服務未啟用' })
    const user = await auth.me(tokenOf(req))
    if (!user) return reply.code(401).send({ message: '尚未登入' })
    const locale = req.body?.locale ?? null
    if (locale !== null && (typeof locale !== 'string' || !LOCALE_RE.test(locale))) return reply.code(400).send({ message: '語言代碼不正確' })
    await opts.i18n.setUserLocale(user.username, locale as string | null)
    return reply.code(204).send()
  })

  // 操作用的當地坐標系統（0130；決策紀錄第 1 條）：只影響畫面上的坐標與臨時圖層的預設；null＝自動
  app.put<{ Body: { srid?: unknown } }>('/api/auth/local-crs', async (req, reply) => {
    const user = await auth.me(tokenOf(req))
    if (!user) return reply.code(401).send({ message: '尚未登入' })
    const srid = req.body?.srid ?? null
    if (srid !== null && !isLocalSrid(srid)) return reply.code(400).send({ message: '當地坐標系統只能選自動、TWD97 TM2、TWD67 TM2、UTM' })
    await auth.setLocalSrid(user.username, srid)
    return reply.code(204).send()
  })

  const requireI18nAdmin = async (req: FastifyRequest, reply: FastifyReply): Promise<string | null> => {
    const actor = await requireAdminRole(req, reply)
    if (actor && !opts.i18n) {
      reply.code(503).send({ message: '語言服務未啟用' })
      return null
    }
    return actor
  }
  const i18nDo = async (req: FastifyRequest, reply: FastifyReply, fn: (actor: string) => Promise<unknown>, code = 200) => {
    const actor = await requireI18nAdmin(req, reply)
    if (!actor) return
    try {
      const r = await fn(actor)
      if (reply.sent) return
      return r === undefined ? reply.code(204).send() : reply.header('Cache-Control', 'no-store').code(code).send(r)
    } catch (e) {
      if (e instanceof I18nError) return reply.code(e.status).send({ message: e.message })
      throw e
    }
  }
  /** 全部語言與檢核結果（每次依目前的索引目錄重算）；英文對照以資料庫英文的譯文為準 */
  const languageReports = async () => {
    const [rows, catalog] = await Promise.all([opts.i18n!.adminLanguages(), loadCatalog()])
    const enRow = rows.find((r) => r.code === 'en')
    const enRef: Record<string, string> = Object.fromEntries(Object.entries(enRow?.messages ?? {}).map(([k, v]) => [k, v.text]))
    return {
      rows, catalog, enRef,
      languages: rows.map(({ messages, ...r }) => ({
        ...r, keys: Object.keys(messages).length, base: BASE_LANGUAGES.some((b) => b.code === r.code),
        report: catalog ? checkLanguage(r.code, messages, catalog, enRef) : null,
      })),
    }
  }
  const nameOf = (v: unknown, what: string): string | { error: string } =>
    typeof v === 'string' && v.trim().length >= 1 && v.trim().length <= 60 ? v.trim() : { error: `${what}要填（1～60 字）` }
  const i18nBad = (reply: FastifyReply, message: string) => {
    reply.code(400).send({ message })
    return undefined
  }
  app.get('/api/admin/languages', (req, reply) => i18nDo(req, reply, async () => {
    const r = await languageReports()
    return { languages: r.languages, catalog: r.catalog ? { rev: r.catalog.rev, total: Object.keys(r.catalog.keys).length } : null }
  }))
  app.post<{ Body: Record<string, unknown> }>('/api/admin/languages', (req, reply) => i18nDo(req, reply, async (actor) => {
    const b = req.body ?? {}
    if (typeof b.code !== 'string' || !LOCALE_RE.test(b.code)) {
      return i18nBad(reply, '語言代碼的寫法：語言 2～3 個小寫字母，可以接「-地區」（2 個大寫字母），例如 ja、ko、vi、zh-TW')
    }
    const en = nameOf(b.nameEn, '英文語言名稱')
    const na = nameOf(b.nameNative, '當地文字的語言名稱')
    if (typeof en !== 'string') return i18nBad(reply, en.error)
    if (typeof na !== 'string') return i18nBad(reply, na.error)
    await opts.i18n!.add(actor, b.code, en, na)
    return { code: b.code }
  }, 201))
  app.put<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/languages/:code', (req, reply) => i18nDo(req, reply, async (actor) => {
    const b = req.body ?? {}
    const en = nameOf(b.nameEn, '英文語言名稱')
    const na = nameOf(b.nameNative, '當地文字的語言名稱')
    if (typeof en !== 'string') return i18nBad(reply, en.error)
    if (typeof na !== 'string') return i18nBad(reply, na.error)
    if (!Number.isInteger(b.version)) return i18nBad(reply, '缺少版本號（請重新整理）')
    await opts.i18n!.rename(actor, req.params.code, en, na, b.version as number)
  }))
  app.delete<{ Params: { code: string } }>('/api/admin/languages/:code', (req, reply) => i18nDo(req, reply, async (actor) => {
    await opts.i18n!.remove(actor, req.params.code)
  }))
  /** 上傳（前端把 YAML 解析成 JSON 送來）：格式錯、一個索引都對不上才擋；其他問題照樣存，回傳檢核結果 */
  app.put<{ Params: { code: string }; Body: Record<string, unknown> }>('/api/admin/languages/:code/file', (req, reply) => i18nDo(req, reply, async (actor) => {
    const b = req.body ?? {}
    const fileName = typeof b.fileName === 'string' && b.fileName.trim() ? b.fileName.trim().slice(0, 200) : `${req.params.code}.yaml`
    if (!Number.isInteger(b.version)) return i18nBad(reply, '缺少版本號（請重新整理）')
    const m = parseMessages(b.messages)
    if (isI18nProblem(m)) return i18nBad(reply, m.error)
    const before = await languageReports()
    const catalog = before.catalog
    if (catalog && !Object.keys(m).some((k) => k in catalog.keys)) {
      return i18nBad(reply, '語言檔裡沒有一個索引是程式用到的：請確認是不是這個系統的語言檔（索引如 browse.title）')
    }
    const version = await opts.i18n!.upload(actor, req.params.code, fileName, m, b.version as number)
    // 這次新增、修改、刪除了幾個名詞（0110 的觸發器逐一記下）
    const counts = await opts.i18n!.changeCounts(req.params.code, version)
    // 英文本身不比英文對照（checkLanguage），所以上傳英文時用舊的 enRef 也一樣
    return { version, counts, report: catalog ? checkLanguage(req.params.code, m, catalog, before.enRef) : null }
  }))
  /** 名詞變更紀錄（0110；使用者 2026-11-23）：?q＝索引或文字、by＝修改者、page */
  app.get<{ Params: { code: string }; Querystring: Record<string, unknown> }>('/api/admin/languages/:code/changes', (req, reply) =>
    i18nDo(req, reply, async () => {
      if (!LOCALE_RE.test(req.params.code)) return i18nBad(reply, '語言代碼不正確')
      const q = parseChangeQuery(req.query)
      if ('error' in q) return i18nBad(reply, q.error)
      return await opts.i18n!.changes(req.params.code, q)
    }))
  /** 下載：程式用到的索引依目錄的順序、沒翻的 text 留空，en 是目前英文的譯文；後面接程式沒用到的（多的） */
  app.get<{ Params: { code: string } }>('/api/admin/languages/:code/file', (req, reply) => i18nDo(req, reply, async () => {
    const r = await languageReports()
    const row = r.rows.find((x) => x.code === req.params.code)
    if (!row) throw new I18nError('沒有這個語言', 404)
    const isEn = row.code === 'en'
    const enOf = (k: string) => r.enRef[k] ?? r.catalog?.keys[k]?.en ?? ''
    const entries: { key: string; text: string; en?: string; extra?: boolean }[] = []
    for (const k of Object.keys(r.catalog?.keys ?? {})) {
      entries.push({ key: k, text: row.messages[k]?.text ?? '', ...(isEn ? {} : { en: enOf(k) }) })
    }
    for (const [k, v] of Object.entries(row.messages)) {
      if (r.catalog && k in r.catalog.keys) continue
      entries.push({ key: k, text: v.text, ...(isEn ? {} : { en: v.en ?? enOf(k) }), ...(r.catalog ? { extra: true } : {}) })
    }
    return { code: row.code, nameEn: row.nameEn, nameNative: row.nameNative, version: row.version, catalogRev: r.catalog?.rev ?? null, entries }
  }))

  return app
}
