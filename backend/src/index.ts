import { PgSensitiveRepo } from './sensitive/sensitive.js'
import pg from 'pg'
import { buildApp } from './app.js'
import { AuthService } from './auth/service.js'
import { PgAuthRepo } from './auth/pgRepo.js'
import { GoogleIdTokenVerifier } from '@jamesky98/google-login-server'
import { PgIdentityRepo } from './auth/identity.js'
import { loadConfig } from './config.js'
import { PgSearchRepo } from './search/search.js'
import { PgFilterRepo } from './filter/filter.js'
import { TilePurger } from './tiles/purge.js'
import { PgEditRepo } from './edit/edit.js'
import { PgGenericRepo } from './edit/generic.js'
import { PgAdminRepo } from './admin/admin.js'
import { PgAttrRepo } from './attrs/attrs.js'
import { PgStyleRepo } from './style/style.js'
import { PgGeorefRepo } from './georef/georef.js'
import { PgImportRepo } from './import/featureImport.js'
import { PgReviewRepo } from './review/review.js'
import { PgSignupRepo } from './signup/signup.js'
import { startDensityTicker } from './density/tick.js'
import { TileBuilder } from './tiles/build.js'
import { catalogLoader, PgI18nRepo, seedBaseLanguages } from './i18n/i18n.js'
import { PgFeatureExportRepo } from './vector/featureExport.js'
import { Mailer, PgMailLogRepo, SmtpTransport } from './mail/mail.js'
import { PgAccountMailRepo } from './mail/account.js'
import { CachedAttribution, PgAttributionRepo } from './attribution/attribution.js'

const config = loadConfig()
const pool = new pg.Pool({ max: 10, application_name: 'fgis-backend' })
// 搜尋另開一個小連線池：不必登入的公開 API，慢查詢佔滿連線時不能拖住登入檢查（nginx auth_request 用上面那個池）。
// 單一查詢最多 3 秒（決策紀錄第 16 條；審查 M2）
const searchPool = new pg.Pool({ max: 3, application_name: 'fgis-backend-search', statement_timeout: 3000 })
// 預先做圖磚（0100；決策紀錄第 39 條）：自己的 3 條連線，不和 API 搶
const tilePool = new pg.Pool({ max: 3, application_name: 'fgis-backend-tiles' })
const tileBuilder = new TileBuilder(tilePool, {
  workers: 3,
  // app 在下面才建立；log 只在 start() 之後才會用到
  log: { info: (o, m) => app.log.info(o, m), error: (o, m) => app.log.error(o, m) },
})
const auth = new AuthService(new PgAuthRepo(pool), { sessionTtlMs: config.sessionTtlHours * 3600 * 1000 })
const purger = config.martinUrl
  ? new TilePurger({
      martinUrl: config.martinUrl,
      log: { info: (o, m) => app.log.info(o, m), error: (o, m) => app.log.error(o, m) },
    })
  : undefined
// 介面的語言檔（0108；決策紀錄第 40 條）：索引目錄由前端建置產生，compose 把前端的檔案掛進來（唯讀）
const i18n = new PgI18nRepo(pool)
const i18nCatalog = catalogLoader(config.i18nCatalogPath)
// 系統寄信（0125；決策紀錄第 46 條）：.env 沒填 SMTP_USER、SMTP_PASSWORD 時不寄（申請帳號、忘記密碼不能用，帳號照常能用）
const mailer = new Mailer(config.mail ? new SmtpTransport(config.mail) : null, new PgMailLogRepo(pool), {
  linkOrigin: config.mailLinkOrigin,
  from: config.mail?.from ?? null,
  onError: (kind, error) => app.log.error({ kind, error }, '寄信失敗'),
})
// 地圖上的資料來源標示（0128）：一次要掃全部可見圖徵（2026-11-30 NAS 8 區 7.5 s），啟動時先算、30 分鐘重算一次（背景，請求不等）
const attribution = new CachedAttribution(new PgAttributionRepo(pool), 30 * 60 * 1000)
void attribution.get().catch(() => undefined)
const app = buildApp({ i18n, i18nCatalog, auth, search: new PgSearchRepo(searchPool), edit: new PgEditRepo(pool), generic: new PgGenericRepo(pool), admin: new PgAdminRepo(pool), sensitive: new PgSensitiveRepo(pool), attrs: new PgAttrRepo(pool), filter: new PgFilterRepo(searchPool), style: new PgStyleRepo(searchPool), attribution, site: config.site, georef: new PgGeorefRepo(pool), featureImport: new PgImportRepo(pool), review: new PgReviewRepo(pool), signup: new PgSignupRepo(pool), google: config.googleClientId ? new GoogleIdTokenVerifier(config.googleClientId) : undefined, identities: new PgIdentityRepo(pool), mailer, accountMail: new PgAccountMailRepo(pool), featureExport: new PgFeatureExportRepo(pool), tilePurge: purger && (() => purger.status), tileBuild: () => tileBuilder.status, cookieSecure: 'auto', allowedOrigins: [config.publicOrigin, ...config.extraAllowedOrigins], logger: true })

// 過期的 session 每小時清一次；同時清 30 天沒處理的帳號申請、用過／作廢／過期滿 30 天的邀請（0124；決策紀錄第 45 條）、
// email 沒確認的申請（24 小時）、用過或過期的確認連結（30 天）、寄信紀錄（90 天；0125）
setInterval(() => {
  pool.query(`DELETE FROM auth.session WHERE expires_at < now()`).catch((e) => app.log.error(e, '清除過期 session 失敗'))
  pool
    .query<{ applications: number; invites: number }>(`SELECT * FROM auth.signup_purge()`)
    .then((r) => {
      const x = r.rows[0]
      if (x && (x.applications || x.invites)) app.log.info(x, '清除逾期的帳號申請與邀請')
    })
    .catch((e) => app.log.error(e, '清除逾期的帳號申請與邀請失敗'))
  pool
    .query<{ applications: number; tokens: number; logs: number }>(`SELECT * FROM auth.mail_purge()`)
    .then((r) => {
      const x = r.rows[0]
      if (x && (x.applications || x.tokens || x.logs)) app.log.info(x, '清除沒確認的申請、舊的確認連結與寄信紀錄')
    })
    .catch((e) => app.log.error(e, '清除沒確認的申請、舊的確認連結與寄信紀錄失敗'))
}, 3600 * 1000).unref()

let stopPurger: (() => Promise<void>) | undefined
let stopDensity: (() => void) | undefined
let stopTiles: (() => Promise<void>) | undefined

const shutdown = async () => {
  stopDensity?.()
  await stopTiles?.()
  await stopPurger?.()
  await app.close()
  await Promise.all([pool.end(), searchPool.end(), tilePool.end()])
  process.exit(0)
}
process.on('SIGTERM', shutdown)
process.on('SIGINT', shutdown)

await app.listen({ host: '0.0.0.0', port: config.port })

// 依密度決定出現級的自動重算（0096；決策紀錄第 38 條 D3）：每分鐘問資料庫一次，要不要做由資料庫判斷
// 預先做好的圖磚：背景一直補做（要做哪幾格由資料庫決定）
stopTiles = tileBuilder.start()

// 語言檔：資料庫還沒有繁體中文、英文就依索引目錄建立（之後以後台上傳的為準）；失敗只記錄，畫面照樣用打包的繁體中文
seedBaseLanguages(i18n, i18nCatalog)
  .then((made) => { if (made.length) app.log.info({ made }, '語言檔：依索引目錄建立初始內容') })
  .catch((e) => app.log.error(e, '語言檔的初始內容建立失敗'))

stopDensity = startDensityTicker(pool, { info: (o, m) => app.log.info(o, m), error: (o, m) => app.log.error(o, m) })

// 編輯後清除圖磚快取：以專用連線 LISTEN 資料庫通知（migration 0018，決策紀錄第 17 條）
stopPurger = purger?.listen(async () => {
  const c = new pg.Client({ application_name: 'fgis-backend-listen' })
  await c.connect()
  return c
})
