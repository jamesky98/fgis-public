// 語言檔（YAML）的讀取與索引目錄（決策紀錄第 40 條「修改」）。建置（vite.config.ts）、單元測試、後台上傳下載共用。
// 格式：每個索引一項，text 是譯文、en 是給譯者看的英文對照（英文的語言檔只有 text）：
//   browse.title:
//     en: Feature Vector Map
//     text: 圖徵向量地圖
import { parse, stringify } from 'yaml'

export type LocaleEntry = { text: string; en?: string }
export type LocaleFile = Record<string, LocaleEntry>
export type CatalogEntry = { params: string[]; zh: string; en: string }
export type Catalog = { rev: string; keys: Record<string, CatalogEntry> }

export const KEY_RE = /^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$/

/** 譯文裡的參數名稱（{n}、{name}），排序、不重複（同後端 paramsOf） */
export function paramsOf(text: string): string[] {
  return [...new Set([...text.matchAll(/\{([A-Za-z_][A-Za-z0-9_]*)\}/g)].map((m) => m[1]))].sort()
}

/** 格式錯誤的種類：畫面依 code 與 params 換成目前的語言（admin/LanguagesPanel.vue 的 formatErrorText）；message 是繁中，給建置與測試看 */
export type LocaleFormatCode = 'yaml' | 'notMap' | 'badKey' | 'notEntry' | 'extraFields' | 'textNotString' | 'enNotString'
export class LocaleFormatError extends Error {
  constructor(readonly code: LocaleFormatCode, readonly params: Record<string, string>, message: string) {
    super(message)
  }
}

/**
 * 讀一份語言檔。格式不對（不是 YAML、不是「索引: {text, en}」）丟 LocaleFormatError，訊息說是哪一個索引。
 * text 可以是空的（沒翻）；數字、是否這類值 YAML 會讀成別的型別，一律當錯（要加引號）
 */
export function parseLocaleYaml(src: string): LocaleFile {
  let doc: unknown
  try {
    doc = parse(src, { uniqueKeys: true })
  } catch (e) {
    const detail = e instanceof Error ? e.message.split('\n')[0] : String(e)
    // i18n-ok: 給建置與測試看的訊息，畫面用 code
    throw new LocaleFormatError('yaml', { detail }, `YAML 格式不正確：${detail}`)
  }
  if (doc === null || doc === undefined) return {}
  // i18n-ok: 給建置與測試看的訊息，畫面用 code
  if (typeof doc !== 'object' || Array.isArray(doc)) throw new LocaleFormatError('notMap', {}, '語言檔要是「索引: {text: 譯文, en: 英文對照}」的清單')
  const out: LocaleFile = {}
  for (const [k, v] of Object.entries(doc as Record<string, unknown>)) {
    // 以下的中文訊息給建置與測試看；畫面用 code 與 params
    // i18n-ok: 同上
    if (!KEY_RE.test(k)) throw new LocaleFormatError('badKey', { key: k }, `索引「${k}」的寫法不對：英文字母開頭、以點分段（如 browse.title）`)
    // i18n-ok: 同上
    if (typeof v !== 'object' || v === null || Array.isArray(v)) throw new LocaleFormatError('notEntry', { key: k }, `「${k}」要寫成 text（譯文）與 en（英文對照）兩項`)
    const { text, en, ...rest } = v as Record<string, unknown>
    const extra = Object.keys(rest).join(', ')
    // i18n-ok: 同上
    if (extra) throw new LocaleFormatError('extraFields', { key: k, extra }, `「${k}」只能有 text、en 兩項（多了 ${extra}）`)
    const tx = text === null || text === undefined ? '' : text
    // i18n-ok: 同上
    if (typeof tx !== 'string') throw new LocaleFormatError('textNotString', { key: k }, `「${k}」的 text 要是文字（數字、yes／no 這類值請加引號）`)
    // i18n-ok: 同上
    if (en !== undefined && en !== null && typeof en !== 'string') throw new LocaleFormatError('enNotString', { key: k }, `「${k}」的 en 要是文字（數字、yes／no 這類值請加引號）`)
    out[k] = typeof en === 'string' ? { text: tx, en } : { text: tx }
  }
  return out
}

/** 只留譯文（打包進前端的退路、畫面用的）；空的不放 */
export function textsOf(f: LocaleFile): Record<string, string> {
  const out: Record<string, string> = {}
  for (const [k, v] of Object.entries(f)) if (v.text !== '') out[k] = v.text
  return out
}

/** 索引目錄：以繁體中文的索引為準（順序照檔案），帶參數與英文 */
export function buildCatalog(zh: LocaleFile, en: LocaleFile, rev: string): Catalog {
  const keys: Record<string, CatalogEntry> = {}
  for (const [k, v] of Object.entries(zh)) keys[k] = { params: paramsOf(v.text), zh: v.text, en: en[k]?.text ?? '' }
  return { rev, keys }
}

/** 語言檔檔頭的註解（後台依目前的介面語言給，admin/LanguagesPanel.vue） */
export type YamlNotes = { title: string; entries: string; params: string; rev: string; extra: string }

/** 下載用：一份語言檔的 YAML（檔頭寫語言與說明；英文不帶 en；程式沒用到的放最後、註明） */
export function localeYaml(
  entries: { key: string; text: string; en?: string; extra?: boolean }[],
  n: YamlNotes,
): string {
  const lines = [`# ${n.title}`, `# ${n.entries}`, `# ${n.params}`, `# ${n.rev}`, '']
  let extraNoted = false
  for (const e of entries) {
    if (e.extra && !extraNoted) {
      lines.push('', `# ${n.extra}`, '')
      extraNoted = true
    }
    const item: Record<string, string> = e.en === undefined ? { text: e.text } : { en: e.en, text: e.text }
    // 值一律加雙引號：Yes、No、on 這類字在 YAML 1.1 的工具（譯者可能用的編輯器、PyYAML）會變成是否值
    lines.push(stringify({ [e.key]: item }, { lineWidth: 0, defaultStringType: 'QUOTE_DOUBLE', defaultKeyType: 'PLAIN' }).trimEnd())
  }
  return lines.join('\n') + '\n'
}
