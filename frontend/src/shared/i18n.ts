// 介面的多國語言（開發期程第 9 項；決策紀錄第 40 條，2026-11-23 使用者修改）。
// - 譯文存在資料庫（後台「語言」分頁上傳 YAML），進頁面時向後端取目前語言的那一份。
// - 缺譯文時：繁體中文（專案的 zh-TW.yaml，打包進來）→ 索引本身；開發時在主控台提醒。
// - 語言：登入者記在帳號（/api/auth/me 的 locale）；訪客（或帳號沒設）用這台瀏覽器選過的，再沒有就依瀏覽器的語言。
// - 切換語言：存起來後整頁重新載入（模組裡的常數表、地圖的名稱都要換；地圖位置在網址 hash，不會跑掉）。
// 用法：t('browse.title')、t('browse.zoom', { z: 15.2 })。程式裡的索引一律寫成字串常數（單元測試掃描檢查都在語言檔裡）。
import zhTW from '@/locales/zh-TW.yaml'

export type LanguageInfo = { code: string; nameEn: string; nameNative: string }

export const BASE_LOCALE = 'zh-TW'
export const LOCALE_STORE = 'fgis.locale'
const BUILT_IN: LanguageInfo[] = [
  // i18n-ok: 語言的原文名稱
  { code: 'zh-TW', nameEn: 'Chinese (Traditional)', nameNative: '繁體中文' },
  { code: 'en', nameEn: 'English', nameNative: 'English' },
]

let current = BASE_LOCALE
let messages: Record<string, string> = zhTW
let languages: LanguageInfo[] = BUILT_IN
const warned = new Set<string>()

/** 資料庫裡名稱的英文（0109 api.i18n_names；決策紀錄第 40 條 L3）：{代碼: 英文}；代碼表的選項是 {代碼表: {選項: 英文}}；
 *  placeCodes 是鄉鎮市區、村里的中文名稱 → 代碼（搜尋結果等只有中文名稱的地方用；村里的鍵是「鄉鎮市區|村里」） */
export type DbNameKind = 'types' | 'statuses' | 'layers' | 'attrs' | 'codeLists' | 'towns' | 'villages'
export type DbNames = Partial<Record<DbNameKind, Record<string, string>>> & {
  codeItems?: Record<string, Record<string, string>>
  /** 分類的上層（換分類路徑用；0031 起代碼與階層脫鉤） */
  typeParents?: Record<string, string>
  placeCodes?: Record<string, string>
}
let dbNames: DbNames = {}

/** 目前的介面語言 */
export const locale = () => current
/** 地圖名稱用英文嗎（英文介面標英文名稱；其他語言標主要名稱，決策紀錄第 40 條「已定」第 4 點） */
export const englishNames = () => current === 'en' || current.startsWith('en-')
/** 語言選單的清單（後端的；讀不到時是繁中、英文） */
export const availableLanguages = () => languages

/** 語言選單的順序：依英文名稱的字首（不分大小寫；使用者 2026-11-23），同名再依代碼 */
export function sortLanguages(list: readonly LanguageInfo[]): LanguageInfo[] {
  return [...list].sort((a, b) => a.nameEn.localeCompare(b.nameEn, 'en', { sensitivity: 'base' }) || a.code.localeCompare(b.code))
}

/** 選單的文字：英文名稱與當地文字名稱並列（使用者 2026-11-23）；兩個一樣時只寫一次 */
export function languageLabel(l: LanguageInfo): string {
  // i18n-ok: 語言選單固定並列英文與原文名稱（使用者 2026-11-23）
  return l.nameEn === l.nameNative ? l.nameEn : `${l.nameEn}｜${l.nameNative}`
}

/** 帶參數：{name} 換成 params.name；沒給的參數原樣留著 */
export function format(text: string, params?: Record<string, unknown>): string {
  if (!params) return text
  return text.replace(/\{([A-Za-z_][A-Za-z0-9_]*)\}/g, (m, k: string) => (k in params ? String(params[k]) : m))
}

/** 參數名稱（排序）；同 i18nCatalog.ts 的 paramsOf（這裡不引入 yaml 套件） */
const paramKey = (s: string) => [...new Set([...s.matchAll(/\{([A-Za-z_][A-Za-z0-9_]*)\}/g)].map((m) => m[1]))].sort().join(',')

export function t(key: string, params?: Record<string, unknown>): string {
  let text = messages[key] ?? zhTW[key]
  // 譯文的參數和程式的不同（後台檢核的「參數不符」）：照原樣會把 {zoom} 這種字顯示出來，改用繁體中文
  if (text !== undefined && text !== zhTW[key] && zhTW[key] !== undefined && (text.includes('{') || zhTW[key].includes('{'))
      && paramKey(text) !== paramKey(zhTW[key])) {
    text = zhTW[key]
  }
  if (text === undefined) {
    if (import.meta.env.DEV && !warned.has(key)) {
      warned.add(key)
      console.warn(`[i18n] 語言檔沒有這個索引：${key}`)
    }
    return key
  }
  return format(text, params)
}

/**
 * 決定語言：帳號的（要是現有的語言）→ 這台瀏覽器選過的 → 瀏覽器的語言（完全相同、同語言不同地區、zh 開頭用繁體中文）→ 英文 → 繁體中文。
 * available 是現有的語言代碼
 */
export function pickLocale(account: string | null | undefined, stored: string | null, browser: readonly string[], available: readonly string[]): string {
  const has = (c: string | null | undefined): boolean => !!c && available.includes(c)
  if (account && has(account)) return account
  if (stored && has(stored)) return stored
  for (const b of browser) {
    if (has(b)) return b
    const lang = b.split('-')[0].toLowerCase()
    if (lang === 'zh' && has(BASE_LOCALE)) return BASE_LOCALE
    const same = available.find((c) => c.split('-')[0] === lang)
    if (same) return same
  }
  return has('en') ? 'en' : BASE_LOCALE
}

function readStored(): string | null {
  try {
    return window.localStorage.getItem(LOCALE_STORE)
  } catch {
    return null // 私密視窗、封鎖網站資料
  }
}
function writeStored(code: string) {
  try {
    window.localStorage.setItem(LOCALE_STORE, code)
  } catch {
    // 不記也能用
  }
}

/** 頁面進來時先呼叫（main.ts 在載入畫面之前 await）：決定語言、讀譯文。讀不到都退回打包的繁體中文，不擋畫面 */
export async function initI18n(f: typeof fetch = (...a) => fetch(...a)): Promise<string> {
  const getJson = async <T,>(url: string): Promise<T | null> => {
    try {
      const r = await f(url, { credentials: 'same-origin' })
      return r.ok ? ((await r.json()) as T) : null
    } catch {
      return null
    }
  }
  const [langs, me] = await Promise.all([
    getJson<{ languages: LanguageInfo[] }>('/api/i18n/languages'),
    getJson<{ user: { locale?: string | null } }>('/api/auth/me'),
  ])
  if (langs?.languages?.length) languages = langs.languages
  current = pickLocale(me?.user?.locale, readStored(), navigator.languages ?? [navigator.language], languages.map((l) => l.code))
  const [m, n] = await Promise.all([
    getJson<{ messages: Record<string, string> }>(`/api/i18n/messages/${encodeURIComponent(current)}`),
    // 資料庫裡名稱的英文只有英文介面要（其他語言顯示中文名稱，同地圖的名稱）；讀不到就全部顯示中文
    englishNames() ? getJson<DbNames>('/api/i18n/names') : Promise.resolve(null),
  ])
  // 目前語言的譯文；讀不到時只剩打包的繁體中文（英文介面會變成中文，但畫面能用）
  messages = m?.messages ?? (current === BASE_LOCALE ? zhTW : {})
  dbNames = n ?? {}
  document.documentElement.lang = current
  return current
}

// ---------------------------------------------------------------- 資料庫裡的名稱（0109）
// 英文介面有英文名稱就用，沒有就用中文（使用者：分類「不補，沒填的顯示中文」）；其他語言一律中文。
// 名稱從 API 來時是中文，顯示的地方依代碼換：dbName('types', typeCode, typeName)。

/** 分類、狀態、圖層、屬性欄位、代碼表、鄉鎮市區、村里的名稱 */
export function dbName(kind: DbNameKind, code: string | number | null | undefined, zh: string): string
export function dbName(kind: DbNameKind, code: string | number | null | undefined, zh: string | null): string | null
export function dbName(kind: DbNameKind, code: string | number | null | undefined, zh: string | null): string | null {
  if (code === null || code === undefined) return zh
  return dbNames[kind]?.[String(code)] ?? zh
}
/** 代碼表選項的名稱 */
export function codeItemName(list: string | null | undefined, code: string | null | undefined, zh: string | null): string | null {
  if (!list || code === null || code === undefined) return zh
  return dbNames.codeItems?.[list]?.[code] ?? zh
}
/** 分類路徑（由上而下的中文名稱，最後一層是 typeCode 自己）：依上層的對照往上找代碼；層數對不上就照中文 */
export function typePathNames(typeCode: string, path: readonly string[]): string[] {
  const chain: string[] = []
  for (let c: string | undefined = typeCode; c && chain.length <= path.length; c = dbNames.typeParents?.[c]) chain.unshift(c)
  if (chain.length !== path.length) return [...path]
  return path.map((zh, i) => dbName('types', chain[i], zh))
}
/** 鄉鎮市區與村里（已經是要顯示的名稱）接起來：中文「中區光復里」，英文「Guangfu Vil., Central District」 */
export function joinPlace(town: string | null | undefined, village?: string | null): string {
  return englishNames() ? [village, town].filter(Boolean).join(', ') : (town || '') + (village || '')
}
/** 鄉鎮市區＋村里（只有中文名稱時，依 placeCodes 找代碼）：沒有英文的那一段照中文 */
export function placeName(townZh: string | null | undefined, villageZh?: string | null): string {
  const town = townZh || ''
  const village = villageZh || ''
  if (!englishNames()) return town + village
  const tc = town ? dbNames.placeCodes?.[town] : undefined
  const vc = town && village ? dbNames.placeCodes?.[`${town}|${village}`] : undefined
  return joinPlace(tc ? dbName('towns', tc, town) : town, vc ? dbName('villages', vc, village) : village)
}
// ---------------------------------------------------------------- 後端回的訊息（L4；決策紀錄第 40 條「L4 實作」）
// 後端照舊回中文訊息；語言檔的 srv.* 是它們的中文樣板（「沒有這個語言：{code}」），這裡比對樣板、取出參數，換成目前語言的那一句。
// 比對不到的照原文（新訊息還沒加樣板、資料庫的訊息在 L5 之前）。參數本身剛好是一句沒有參數的樣板時也一起換（「{what}要是物件」的 what）。

type ServerTpl = { key: string; re: RegExp; names: string[]; literal: number }
let serverIndex: { exact: Map<string, string>; tpls: ServerTpl[] } | null = null
const TPL_PARAM = /\{([A-Za-z_][A-Za-z0-9_]*)\}/g
const reEscape = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')

function serverTemplates() {
  if (serverIndex) return serverIndex
  const exact = new Map<string, string>()
  const tpls: ServerTpl[] = []
  for (const [key, zh] of Object.entries(zhTW as Record<string, string>)) {
    if (!key.startsWith('srv.')) continue
    const names = [...zh.matchAll(TPL_PARAM)].map((m) => m[1])
    if (!names.length) {
      if (!exact.has(zh)) exact.set(zh, key)
      continue
    }
    const parts = zh.split(/\{[A-Za-z_][A-Za-z0-9_]*\}/)
    tpls.push({ key, names, literal: parts.join('').length, re: new RegExp(`^${parts.map(reEscape).join('([\\s\\S]*?)')}$`) })
  }
  // 字面越長越具體，先比（「{what}格式不正確」不能搶走「要解除的地標清單格式不正確」）
  tpls.sort((a, b) => b.literal - a.literal)
  serverIndex = { exact, tpls }
  return serverIndex
}

/** 一句話換成目前的語言；depth：參數也當成一句再比（「控制點：{p1}」的 p1 是「點號 #3 重複」），最多兩層 */
function serverOne(s: string, depth = 0): string | null {
  const idx = serverTemplates()
  const k = idx.exact.get(s)
  if (k) return t(k)
  for (const tp of idx.tpls) {
    const m = tp.re.exec(s)
    if (!m) continue
    const params: Record<string, string> = {}
    tp.names.forEach((n, i) => {
      const v = m[i + 1]
      params[n] = (v && depth < 2 ? serverOne(v, depth + 1) ?? serverList(v, depth + 1) : null) ?? v
    })
    return t(tp.key, params)
  }
  return null
}

/** 用「、」串起來的參數（刪除分類的多個原因、用到代碼表的多個欄位）：逐項換，有一項換得到才算 */
function serverList(v: string, depth: number): string | null {
  // i18n-ok: 拆後端回的繁中訊息
  if (!v.includes('、')) return null
  // i18n-ok: 拆後端回的繁中訊息
  const parts = v.split('、')
  const done = parts.map((p) => serverOne(p, depth))
  return done.some((x) => x !== null) ? done.map((x, i) => x ?? parts[i]).join(t('common.listSep')) : null
}

/** 後端回的訊息（錯誤、警告）換成目前的語言；繁體中文照原文 */
export function serverText(text: string): string {
  if (!text || current === BASE_LOCALE) return text
  const whole = serverOne(text)
  if (whole !== null) return whole
  // 好幾句用「；」接起來的（例：讀入向量檔的多個警告）：逐句換
  // i18n-ok: 拆後端回的繁中訊息
  if (text.includes('；')) {
    // i18n-ok: 拆後端回的繁中訊息
    const parts = text.split('；')
    const done = parts.map((p) => serverOne(p))
    if (done.some((x) => x !== null)) return done.map((x, i) => x ?? parts[i]).join(t('common.semi'))
  }
  return text
}

/** 測試用：直接設定名稱的對照 */
export function setDbNamesForTest(n: DbNames) {
  dbNames = n
}

/** 選單換語言：登入者存到帳號、這台瀏覽器也記；然後整頁重新載入 */
export async function changeLocale(code: string, loggedIn: boolean, f: typeof fetch = (...a) => fetch(...a)): Promise<void> {
  writeStored(code)
  if (loggedIn) {
    const r = await f('/api/auth/locale', {
      method: 'PUT', credentials: 'same-origin', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ locale: code }),
    })
    if (!r.ok) throw new Error(t('i18n.saveFailed', { status: r.status }))
  }
  window.location.reload()
}

/** 登入後：帳號有設定、而且和目前的不同就換過去（重新載入） */
export function followAccountLocale(account: string | null | undefined): boolean {
  if (!account || account === current || !languages.some((l) => l.code === account)) return false
  writeStored(account)
  window.location.reload()
  return true
}

/** 測試用：直接指定語言與譯文 */
export function setMessagesForTest(code: string, m: Record<string, string>, langs: LanguageInfo[] = BUILT_IN) {
  current = code
  messages = m
  languages = langs
}
