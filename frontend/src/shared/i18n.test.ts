/// <reference types="node" />
// 多國語言（決策紀錄第 40 條）：語言檔本身的檢查、程式用到的索引都在語言檔裡、翻譯函式、選語言、YAML 的讀寫
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { afterEach, describe, expect, it } from 'vitest'
import { buildCatalog, localeYaml, LocaleFormatError, paramsOf, parseLocaleYaml, textsOf } from './i18nCatalog'
import { format, languageLabel, pickLocale, setMessagesForTest, sortLanguages, t } from './i18n'
import zhTW from '@/locales/zh-TW.yaml'

const SRC = fileURLToPath(new URL('..', import.meta.url))
const read = (n: string) => parseLocaleYaml(readFileSync(join(SRC, 'locales', `${n}.yaml`), 'utf8'))
const zh = read('zh-TW')
const en = read('en')

/** src 底下的程式（不含測試、語言檔） */
function sources(dir = SRC): string[] {
  return readdirSync(dir).flatMap((n) => {
    const p = join(dir, n)
    if (statSync(p).isDirectory()) return n === 'locales' ? [] : sources(p)
    return /\.(ts|vue)$/.test(n) && !n.endsWith('.test.ts') && !n.endsWith('.d.ts') ? [p] : []
  })
}

describe('語言檔', () => {
  it('繁體中文與英文的索引完全一樣（沒有缺、沒有多）', () => {
    expect(Object.keys(en).filter((k) => !(k in zh))).toEqual([])
    expect(Object.keys(zh).filter((k) => !(k in en))).toEqual([])
  })

  it('繁體中文每個詞的英文對照（en）和 en.yaml 的譯文相同（英文改了要一起改，不然譯者看到的是舊的）', () => {
    expect(Object.keys(zh).filter((k) => zh[k].en !== en[k]?.text)).toEqual([])
  })

  it('參數（{n}）在繁中、英文對照、英文三處都一樣', () => {
    const bad = Object.keys(zh).filter((k) => {
      const p = paramsOf(zh[k].text).join(',')
      return p !== paramsOf(zh[k].en ?? '').join(',') || p !== paramsOf(en[k]?.text ?? '').join(',')
    })
    expect(bad).toEqual([])
  })

  it('沒有空的譯文；英文的語言檔不帶 en', () => {
    expect(Object.keys(zh).filter((k) => !zh[k].text || !zh[k].en)).toEqual([])
    expect(Object.keys(en).filter((k) => !en[k].text || en[k].en !== undefined)).toEqual([])
  })

  it('打包進來的繁體中文（退路）和檔案一樣', () => {
    expect(zhTW).toEqual(textsOf(zh))
  })
})

describe('程式用到的索引', () => {
  const files = sources()
  const all = files.map((f) => [f, readFileSync(f, 'utf8')] as const)

  it('t(…) 的索引都在語言檔裡', () => {
    const missing: string[] = []
    for (const [f, s] of all) {
      for (const m of s.matchAll(/\bt\(\s*'([^']+)'/g)) if (!(m[1] in zh)) missing.push(`${f.slice(SRC.length)}: ${m[1]}`)
    }
    expect(missing).toEqual([])
  })

  it('t(…) 的第一個參數寫成字串常數（或三元運算的兩個常數），不用樣板字串拼（掃描才找得到）', () => {
    const bad: string[] = []
    for (const [f, s] of all) for (const m of s.matchAll(/\bt\(\s*`/g)) bad.push(`${f.slice(SRC.length)}@${m.index}`)
    expect(bad).toEqual([])
  })

  it('語言檔的每個索引都有程式用到（沒用到的拿掉，不然譯者白翻）', () => {
    const text = all.map(([, s]) => s).join('\n')
    // srv.*：後端訊息的樣板，由 serverText 依中文比對，程式裡不直接寫（serverText.test.ts 另外檢查和後端程式一致）
    expect(Object.keys(zh).filter((k) => !k.startsWith('srv.') && !text.includes(`'${k}'`))).toEqual([])
  })
})

describe('翻譯函式', () => {
  afterEach(() => setMessagesForTest('zh-TW', zhTW))

  it('帶參數；沒給的參數原樣留著', () => {
    expect(format('縮放 {z}，{name}', { z: 15.2 })).toBe('縮放 15.2，{name}')
    expect(t('browse.zoom', { z: '15.0' })).toBe('縮放 15.0')
  })

  it('目前語言沒有的退回打包的繁體中文，再沒有就是索引本身', () => {
    setMessagesForTest('ja', { 'browse.title': '地図' })
    expect(t('browse.title')).toBe('地図')
    expect(t('common.close')).toBe('關閉')
    expect(t('no.such.key')).toBe('no.such.key')
  })

  it('譯文的參數和程式的不同（參數不符）：改用繁體中文，不把 {zoom} 顯示出來', () => {
    setMessagesForTest('ja', { 'browse.zoom': 'ズーム {zoom}', 'overlap.title': '{n} 件' })
    expect(t('browse.zoom', { z: 15 })).toBe('縮放 15')
    expect(t('overlap.title', { n: 3 })).toBe('3 件')
  })

  it('選單的文字：英文名稱｜當地文字名稱（一樣時只寫一次）', () => {
    expect(languageLabel({ code: 'zh-TW', nameEn: 'Chinese (Traditional)', nameNative: '繁體中文' })).toBe('Chinese (Traditional)｜繁體中文')
    expect(languageLabel({ code: 'en', nameEn: 'English', nameNative: 'English' })).toBe('English')
    // 語言選單依英文名稱的字首排序（使用者 2026-11-23）：不分大小寫；輸入順序故意打亂，原順序或依代碼排都會錯
    const L = (code: string, nameEn: string) => ({ code, nameEn, nameNative: nameEn })
    expect(sortLanguages([L('ja', 'Japanese'), L('en', 'English'), L('vi', 'vietnamese'), L('zh-TW', 'Chinese (Traditional)'), L('ko', 'Korean')])
      .map((l) => l.code)).toEqual(['zh-TW', 'en', 'ja', 'ko', 'vi'])
  })
})

describe('決定語言', () => {
  const AV = ['zh-TW', 'en', 'ja']
  it('帳號的優先，再來這台瀏覽器選過的，再來瀏覽器的語言', () => {
    expect(pickLocale('ja', 'en', ['zh-TW'], AV)).toBe('ja')
    expect(pickLocale(null, 'en', ['zh-TW'], AV)).toBe('en')
    expect(pickLocale(null, null, ['ja-JP', 'en'], AV)).toBe('ja')
  })
  it('帳號、瀏覽器記的語言已經被刪掉：往下一個', () => {
    expect(pickLocale('ko', 'vi', ['en-US'], AV)).toBe('en')
  })
  it('zh 開頭（zh-CN、zh-HK、zh）用繁體中文；都對不上用英文', () => {
    expect(pickLocale(null, null, ['zh-CN'], AV)).toBe('zh-TW')
    expect(pickLocale(null, null, ['zh'], AV)).toBe('zh-TW')
    expect(pickLocale(null, null, ['fr-FR', 'de'], AV)).toBe('en')
    expect(pickLocale(null, null, [], ['zh-TW'])).toBe('zh-TW')
  })
})

describe('YAML', () => {
  it('格式錯說明是哪一個索引；數字要加引號', () => {
    const bad = (s: string) => {
      try {
        parseLocaleYaml(s)
        return null
      } catch (e) {
        expect(e).toBeInstanceOf(LocaleFormatError)
        return (e as Error).message
      }
    }
    expect(bad('a.b: [1')).toMatch(/^YAML 格式不正確/)
    expect(bad('- a')).toBe('語言檔要是「索引: {text: 譯文, en: 英文對照}」的清單')
    expect(bad('title:\n  text: x')).toBe('索引「title」的寫法不對：英文字母開頭、以點分段（如 browse.title）')
    expect(bad('a.b: x')).toBe('「a.b」要寫成 text（譯文）與 en（英文對照）兩項')
    expect(bad('a.b:\n  text: x\n  note: y')).toBe('「a.b」只能有 text、en 兩項（多了 note）')
    expect(bad('a.b:\n  text: 3')).toBe('「a.b」的 text 要是文字（數字、yes／no 這類值請加引號）')
    expect(bad('a.b:\n  text: x\na.b:\n  text: y')).toMatch(/^YAML 格式不正確/)
    // 畫面用的 code 與 params（後台依目前的語言換）
    const err = (s: string) => {
      try { parseLocaleYaml(s) } catch (e) { return { code: (e as LocaleFormatError).code, params: (e as LocaleFormatError).params } }
      return null
    }
    expect(err('a.b: [1')?.code).toBe('yaml')
    expect(err('- a')).toEqual({ code: 'notMap', params: {} })
    expect(err('title:\n  text: x')).toEqual({ code: 'badKey', params: { key: 'title' } })
    expect(err('a.b: x')).toEqual({ code: 'notEntry', params: { key: 'a.b' } })
    expect(err('a.b:\n  text: x\n  note: y\n  z: 1')).toEqual({ code: 'extraFields', params: { key: 'a.b', extra: 'note, z' } })
    expect(err('a.b:\n  text: 3')).toEqual({ code: 'textNotString', params: { key: 'a.b' } })
    expect(err('a.b:\n  en: 3\n  text: x')).toEqual({ code: 'enNotString', params: { key: 'a.b' } })
    // 沒翻（text 空著）可以
    expect(parseLocaleYaml('a.b:\n  en: Close\n  text:')).toEqual({ 'a.b': { text: '', en: 'Close' } })
  })

  it('下載的 YAML 讀回來一樣（含引號、冒號、# 與多出的索引）', () => {
    const entries = [
      { key: 'a.b', text: '「引號」: #不是註解', en: 'He said "hi": # no' },
      { key: 'a.c', text: '', en: 'Close' },
      { key: 'old.key', text: '舊的', en: '', extra: true },
    ]
    const notes = { title: 'T', entries: 'E', params: 'P', rev: 'R abc', extra: '---- extra' }
    const y = localeYaml(entries, notes)
    expect(y.startsWith('# T\n# E\n# P\n# R abc\n\n')).toBe(true)
    expect(y).toContain('\n\n# ---- extra\n\nold.key:')
    // 值一律加雙引號（YAML 1.1 的工具會把 Yes、No 讀成是否值）
    expect(localeYaml([{ key: 'common.yes', text: 'Yes' }], notes)).toContain('common.yes:\n  text: "Yes"')
    expect(parseLocaleYaml(y)).toEqual({ 'a.b': { text: '「引號」: #不是註解', en: 'He said "hi": # no' }, 'a.c': { text: '', en: 'Close' }, 'old.key': { text: '舊的', en: '' } })
  })

  it('索引目錄：以繁中的索引為準，帶參數與英文', () => {
    const c = buildCatalog(zh, en, 'rev1')
    expect(Object.keys(c.keys)).toEqual(Object.keys(zh))
    expect(c.keys['browse.zoom']).toEqual({ params: ['z'], zh: '縮放 {z}', en: 'Zoom {z}' })
    expect(c.rev).toBe('rev1')
  })
})
