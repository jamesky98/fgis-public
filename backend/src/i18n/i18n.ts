// 介面的語言檔（0108；決策紀錄第 40 條「修改」，使用者 2026-11-23）：存在資料庫 core.ui_language，後台「語言」分頁上傳、下載 YAML。
// YAML 的解析與產生在前端（後台頁面），這裡收送 JSON：{索引: {text: 譯文, en: 英文對照}}。
// 檢核以「索引目錄」為準：前端建置時由專案的 zh-TW.yaml、en.yaml 產生（i18n/catalog.json，隨前端部署；compose 掛進後端）。
// 檢核沒過照樣存（使用者選），只有格式錯、一個索引都對不上才擋。
import { createHash } from 'node:crypto'
import { readFile, stat } from 'node:fs/promises'
import type pg from 'pg'

/** 一個索引：參數（{n} 的 n）、專案的繁體中文與英文 */
export type CatalogEntry = { params: string[]; zh: string; en: string }
export type Catalog = { rev: string; keys: Record<string, CatalogEntry> }
export type Messages = Record<string, { text: string; en?: string }>
/** 資料庫裡名稱的英文（0109 api.i18n_names）：每一種是 {代碼: 英文}；代碼表的選項是 {代碼表: {選項: 英文}} */
export type NameKind = 'types' | 'statuses' | 'layers' | 'attrs' | 'codeLists' | 'towns' | 'villages'
export type I18nNames = Record<NameKind, Record<string, string>> & {
  codeItems: Record<string, Record<string, string>>
  /** 分類的上層、鄉鎮市區與村里的中文名稱 → 代碼（前端換只有中文名稱的地方用） */
  typeParents?: Record<string, string>
  placeCodes?: Record<string, string>
}

export type CheckReport = {
  /** 程式用到的索引數 */
  total: number
  /** 有譯文（不是空的）的程式索引數 */
  translated: number
  missing: string[]
  /** 程式沒用到的索引（多的） */
  extra: string[]
  /** 譯文的參數和程式的不同 */
  params: string[]
  /** 語言檔的英文對照和目前英文的譯文不同（英文改過、譯文可能過時；英文本身不檢查） */
  staleEn: string[]
}

export type LanguageRow = {
  code: string; nameEn: string; nameNative: string; messages: Messages; fileName: string | null
  uploadedAt: string | null; uploadedBy: string | null; version: number; updatedAt: string; updatedBy: string | null
}

/** 名詞變更紀錄的一列（0110）：op I＝新增、U＝修改、D＝刪除 */
export type MessageChange = {
  id: number; version: number; key: string; op: 'I' | 'U' | 'D'; oldText: string | null; newText: string | null
  fileName: string | null; changedAt: string; changedBy: string | null
}
export type MessageChangeQuery = { q: string; by: string; limit: number; offset: number }
export type MessageChangeCounts = { added: number; changed: number; removed: number }

/** 變更紀錄的查詢條件：q（索引或文字，100 字以內）、by（修改者）、page（從 1 起，一頁 50 筆） */
export function parseChangeQuery(qs: Record<string, unknown> | undefined): MessageChangeQuery | { error: string } {
  const q = typeof qs?.q === 'string' ? qs.q.trim() : ''
  const by = typeof qs?.by === 'string' ? qs.by.trim() : ''
  const page = qs?.page === undefined || qs.page === '' ? 1 : Number(qs.page)
  if (q.length > 100 || by.length > 100) return { error: '篩選的文字 100 字以內' }
  if (!Number.isInteger(page) || page < 1 || page > 100000) return { error: '頁數要是 1 以上的整數' }
  return { q, by, limit: 50, offset: (page - 1) * 50 }
}

export class I18nError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

export const LOCALE_RE = /^[a-z]{2,3}(-[A-Z][a-z]{3})?(-([A-Z]{2}|[0-9]{3}))?$/
export const KEY_RE = /^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$/
export const BASE_LANGUAGES = [
  { code: 'zh-TW', nameEn: 'Chinese (Traditional)', nameNative: '繁體中文' },
  { code: 'en', nameEn: 'English', nameNative: 'English' },
] as const

/** 譯文裡的參數名稱（{n}、{name}），排序、不重複 */
export function paramsOf(text: string): string[] {
  return [...new Set([...text.matchAll(/\{([A-Za-z_][A-Za-z0-9_]*)\}/g)].map((m) => m[1]))].sort()
}

type Problem = { error: string }
export const isProblem = (v: unknown): v is Problem => typeof v === 'object' && v !== null && 'error' in v && Object.keys(v).length === 1

/** 上傳的內容（與資料庫 core.ui_messages_ok 同一套規則；唯一真相在資料庫，這裡讓錯誤訊息說得清楚） */
export function parseMessages(v: unknown): Messages | Problem {
  if (typeof v !== 'object' || v === null || Array.isArray(v)) return { error: '語言檔的內容要是「索引: {text: 譯文, en: 英文對照}」' }
  const out: Messages = {}
  const entries = Object.entries(v as Record<string, unknown>)
  if (entries.length > 20000) return { error: '語言檔的索引太多（上限 20,000 個）' }
  for (const [k, e] of entries) {
    if (!KEY_RE.test(k) || k.length > 120) return { error: `索引「${k.slice(0, 60)}」的寫法不對：英文字母開頭、以點分段（如 browse.title）` }
    if (typeof e !== 'object' || e === null || Array.isArray(e)) return { error: `「${k}」要寫成 text（譯文）與 en（英文對照）兩項` }
    const { text, en, ...rest } = e as Record<string, unknown>
    if (Object.keys(rest).length) return { error: `「${k}」只能有 text、en 兩項（多了 ${Object.keys(rest).join('、')}）` }
    if (typeof text !== 'string') return { error: `「${k}」的 text 要是文字（沒翻就留空字串）` }
    if (en !== undefined && en !== null && typeof en !== 'string') return { error: `「${k}」的 en 要是文字` }
    if (text.length > 2000 || (typeof en === 'string' && en.length > 2000)) return { error: `「${k}」太長（上限 2,000 字）` }
    out[k] = typeof en === 'string' ? { text, en } : { text }
  }
  return out
}

/** 檢核一份語言檔：enRef＝目前英文的譯文（code 是 en 時不比英文對照） */
export function checkLanguage(code: string, messages: Messages, catalog: Catalog, enRef: Record<string, string>): CheckReport {
  const keys = Object.keys(catalog.keys)
  const r: CheckReport = { total: keys.length, translated: 0, missing: [], extra: [], params: [], staleEn: [] }
  for (const k of keys) {
    const m = messages[k]
    if (!m || m.text === '') {
      r.missing.push(k)
      continue
    }
    r.translated++
    if (paramsOf(m.text).join(',') !== catalog.keys[k].params.join(',')) r.params.push(k)
    if (code !== 'en' && m.en !== undefined && enRef[k] !== undefined && m.en !== enRef[k]) r.staleEn.push(k)
  }
  for (const k of Object.keys(messages)) if (!(k in catalog.keys)) r.extra.push(k)
  return r
}

/** 初始內容（資料庫還沒有繁中或英文時）：依索引目錄 */
export function seedMessages(code: 'zh-TW' | 'en', catalog: Catalog): Messages {
  const out: Messages = {}
  for (const [k, e] of Object.entries(catalog.keys)) out[k] = code === 'en' ? { text: e.en } : { text: e.zh, en: e.en }
  return out
}

/** 讀索引目錄（檔案改了才重讀）；讀不到回 null（檢核標成無法檢核，不擋上傳） */
export function catalogLoader(path: string) {
  let cache: { mtime: number; catalog: Catalog } | null = null
  return async (): Promise<Catalog | null> => {
    try {
      const st = await stat(path)
      if (cache && cache.mtime === st.mtimeMs) return cache.catalog
      const j = JSON.parse(await readFile(path, 'utf8')) as Catalog
      if (typeof j !== 'object' || !j || typeof j.keys !== 'object') return null
      cache = { mtime: st.mtimeMs, catalog: j }
      return j
    } catch {
      return null
    }
  }
}

export interface I18nRepo {
  /** 前端的語言選單 */
  languages(): Promise<{ code: string; nameEn: string; nameNative: string }[]>
  /** 一種語言的譯文（{索引: 譯文}，空的不送）；沒有這個語言回 null */
  messages(code: string): Promise<{ messages: Record<string, string>; etag: string } | null>
  /** 登入者的語言（null＝依瀏覽器） */
  setUserLocale(username: string, locale: string | null): Promise<void>
  /** 資料庫裡名稱的英文（英文介面用；0109）。etag 由內容算 */
  names(): Promise<{ names: I18nNames; etag: string }>
  adminLanguages(): Promise<LanguageRow[]>
  add(actor: string, code: string, nameEn: string, nameNative: string): Promise<void>
  rename(actor: string, code: string, nameEn: string, nameNative: string, version: number): Promise<void>
  /** 回傳新的版本號 */
  upload(actor: string, code: string, fileName: string, messages: Messages, version: number): Promise<number>
  remove(actor: string, code: string): Promise<void>
  /** 還沒有就建立；回傳有沒有建立 */
  seed(code: string, nameEn: string, nameNative: string, messages: Messages): Promise<boolean>
  /** 名詞變更紀錄（0110）：新的在前，與符合條件的總筆數、改過這個語言的人 */
  changes(code: string, query: MessageChangeQuery): Promise<{ items: MessageChange[]; total: number; actors: string[] }>
  /** 某一版新增、修改、刪除了幾個名詞（上傳後的提示） */
  changeCounts(code: string, version: number): Promise<MessageChangeCounts>
}

function toI18nError(e: unknown): unknown {
  const err = e as { code?: string; message?: string }
  if (err?.code === '23514' || err?.code === 'P0001') return new I18nError(err.message ?? '資料不符合規則', 400)
  if (err?.code === '23505') return new I18nError(err.message ?? '已經有這個語言', 409)
  if (err?.code === 'P0002') return new I18nError(err.message ?? '找不到', 404)
  if (err?.code === '40001') return new I18nError(err.message ?? '已被其他人修改，請重新整理', 409)
  return e
}
const iso = (v: unknown) => (v instanceof Date ? v.toISOString() : v == null ? null : String(v))

export class PgI18nRepo implements I18nRepo {
  constructor(private readonly pool: pg.Pool) {}

  private async tx<T>(actor: string, reason: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      await c.query(`SELECT set_config('fgis.user', $1, true), set_config('fgis.reason', $2, true)`, [actor, reason])
      const r = await fn(c)
      await c.query('COMMIT')
      return r
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      throw toI18nError(e)
    } finally {
      c.release()
    }
  }

  async languages() {
    const { rows } = await this.pool.query('SELECT code, name_en, name_native FROM api.ui_languages()')
    return rows.map((r) => ({ code: r.code as string, nameEn: r.name_en as string, nameNative: r.name_native as string }))
  }

  async messages(code: string) {
    const { rows } = await this.pool.query('SELECT messages, etag FROM api.ui_messages($1)', [code])
    return rows[0] ? { messages: rows[0].messages as Record<string, string>, etag: rows[0].etag as string } : null
  }

  async setUserLocale(username: string, locale: string | null) {
    await this.tx(username, '設定介面語言', (c) => c.query('UPDATE auth.app_user SET locale = $2 WHERE username = $1', [username, locale]))
  }

  async names() {
    const { rows } = await this.pool.query('SELECT api.i18n_names() AS j')
    const names = rows[0].j as I18nNames
    return { names, etag: namesEtag(names) }
  }

  async adminLanguages(): Promise<LanguageRow[]> {
    const { rows } = await this.pool.query('SELECT * FROM admin.ui_languages()')
    return rows.map((r) => ({
      code: r.code, nameEn: r.name_en, nameNative: r.name_native, messages: r.messages as Messages, fileName: r.file_name,
      uploadedAt: iso(r.uploaded_at), uploadedBy: r.uploaded_by, version: Number(r.version), updatedAt: iso(r.updated_at)!, updatedBy: r.updated_by,
    }))
  }

  async add(actor: string, code: string, nameEn: string, nameNative: string) {
    await this.tx(actor, '後台：新增語言', (c) => c.query('SELECT admin.ui_language_add($1, $2, $3)', [code, nameEn, nameNative]))
  }

  async rename(actor: string, code: string, nameEn: string, nameNative: string, version: number) {
    await this.tx(actor, '後台：改語言名稱', (c) => c.query('SELECT admin.ui_language_rename($1, $2, $3, $4)', [code, nameEn, nameNative, version]))
  }

  async upload(actor: string, code: string, fileName: string, messages: Messages, version: number) {
    return this.tx(actor, '後台：上傳語言檔', async (c) =>
      Number((await c.query('SELECT admin.ui_language_upload($1, $2, $3::jsonb, $4) AS v', [code, fileName, JSON.stringify(messages), version])).rows[0].v))
  }

  async remove(actor: string, code: string) {
    await this.tx(actor, '後台：刪除語言', (c) => c.query('SELECT admin.ui_language_delete($1)', [code]))
  }

  async changes(code: string, query: MessageChangeQuery) {
    const [rows, actors] = await Promise.all([
      this.pool.query('SELECT * FROM admin.ui_message_changes($1, $2, $3, $4, $5)', [code, query.q, query.by, query.limit, query.offset]),
      this.pool.query('SELECT changed_by FROM admin.ui_message_change_actors($1)', [code]),
    ])
    return {
      items: rows.rows.map((r) => ({
        id: Number(r.id), version: r.version, key: r.key, op: r.op, oldText: r.old_text, newText: r.new_text,
        fileName: r.file_name, changedAt: iso(r.changed_at)!, changedBy: r.changed_by,
      })) as MessageChange[],
      total: rows.rows.length ? Number(rows.rows[0].total) : 0,
      actors: actors.rows.map((r) => r.changed_by as string),
    }
  }

  async changeCounts(code: string, version: number) {
    const r = (await this.pool.query('SELECT * FROM admin.ui_message_change_counts($1, $2)', [code, version])).rows[0]
    return { added: Number(r?.added ?? 0), changed: Number(r?.changed ?? 0), removed: Number(r?.removed ?? 0) }
  }

  async seed(code: string, nameEn: string, nameNative: string, messages: Messages) {
    return this.tx('system:i18n-catalog', '語言檔的初始內容（索引目錄）', async (c) =>
      (await c.query('SELECT admin.ui_language_seed($1, $2, $3, $4::jsonb) AS ok', [code, nameEn, nameNative, JSON.stringify(messages)])).rows[0].ok as boolean)
  }
}

/** 啟動時：資料庫還沒有繁中、英文就依索引目錄建立（之後以後台上傳的為準） */
/** 名稱對照的版本標記：內容的雜湊（jsonb 的鍵順序固定，同樣的內容得到同樣的字串） */
export const namesEtag = (names: I18nNames) => createHash('sha256').update(JSON.stringify(names)).digest('hex').slice(0, 32)

export async function seedBaseLanguages(repo: I18nRepo, loadCatalog: () => Promise<Catalog | null>): Promise<string[]> {
  const catalog = await loadCatalog()
  if (!catalog) return []
  const made: string[] = []
  for (const b of BASE_LANGUAGES) {
    if (await repo.seed(b.code, b.nameEn, b.nameNative, seedMessages(b.code, catalog))) made.push(b.code)
  }
  return made
}
