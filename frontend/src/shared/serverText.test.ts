// 後端訊息的翻譯（L4；決策紀錄第 40 條「L4 實作」）：serverText 依語言檔 srv.* 的中文樣板比對；樣板要和後端程式一致。
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { afterEach, describe, expect, it } from 'vitest'
import zhTW from '@/locales/zh-TW.yaml'
import en from '@/locales/en.yaml'
import { serverText, setMessagesForTest } from './i18n'

const zh = zhTW as Record<string, string>
const EN = en as Record<string, string>

afterEach(() => setMessagesForTest('zh-TW', zh))

describe('serverText', () => {
  it('英文介面：整句、帶參數、參數本身是一句樣板（點 → a point）、最具體的樣板優先', () => {
    setMessagesForTest('en', EN)
    expect(serverText('找不到這筆資料')).toBe('Feature not found')
    expect(serverText('沒有這個語言')).toBe('No such language')
    expect(serverText('形狀必須是點')).toBe('The shape must be a point')
    expect(serverText('參數 grid_px 要是數字')).toBe('Parameter grid_px must be a number')
    // 「要解除的地標清單格式不正確」是一整句的樣板，不能被「{what}格式不正確」搶走
    expect(serverText('要解除的地標清單格式不正確')).toBe('Invalid format of the list of landmarks to unlink')
    expect(serverText('分類格式不正確')).toBe('Categories: invalid format')
    // 兩個帶參數的樣板同時對得上時，取字面較長的（SVG 清理拿掉的屬性）
    expect(serverText('path 的 onclick（值不認得）')).toBe('onclick of path (unknown value)')
    expect(serverText('path 的 onclick')).toBe('onclick of path')
    expect(serverText('地標 #12：要解除的地標編號不正確')).toBe('Landmark #12: Invalid ID of a landmark to unlink')
  })

  it('資料庫的訊息（L5）：% 的位置換成參數；參數是一句帶參數的訊息、或用「、」串起來的幾句時也換', () => {
    setMessagesForTest('en', EN)
    expect(serverText('這筆資料已被其他人修改（目前版本 5，你編輯的是版本 4），請重新載入後再編輯'))
      .toBe('This feature was changed by someone else (now version 5; you edited version 4); please reload before editing')
    expect(serverText('控制點：點號 #3 重複')).toBe('Control points: Duplicate point ID #3')
    expect(serverText('「便利商店」不能刪除：還有圖徵在用、底下還有細類'))
      .toBe('“便利商店” cannot be deleted: features still use it, it still has subcategories')
    // 系統參數的單位、說明（core.app_setting）
    expect(serverText('分鐘')).toBe('minutes')
    // 背景自動重算寫進重算紀錄的操作者
    expect(serverText('（自動重算）')).toBe('(automatic recomputation)')
    expect(serverText('吸附距離：游標離點或邊幾個像素內會被吸過去')).toBe('Snapping distance: the cursor is pulled to a point or edge within this many pixels')
  })

  it('好幾句用「；」接起來的逐句換；比對不到的照原文', () => {
    setMessagesForTest('en', EN)
    expect(serverText('檔案裡沒有圖層；圖層太多：只讀前 20 個（共 31 個）'))
      .toBe('There are no layers in the file; Too many layers: only the first 20 are read (31 in total)')
    expect(serverText('資料庫回的訊息，還沒有樣板')).toBe('資料庫回的訊息，還沒有樣板')
    expect(serverText('')).toBe('')
  })

  it('繁體中文照原文（不比對）；其他沒有譯文的語言退回中文', () => {
    expect(serverText('找不到這筆資料')).toBe('找不到這筆資料')
    setMessagesForTest('ja', {})
    expect(serverText('形狀必須是點')).toBe('形狀必須是點')
  })
})

// ---------------------------------------------------------------- 和後端程式一致
const BACKEND = fileURLToPath(new URL('../../../backend/src/', import.meta.url))
/** 不是 API 回應的檔（命令列、啟動、背景工作的紀錄與狀態） */
const SKIP_FILES = new Set(['cli/create-user.ts', 'config.ts', 'index.ts', 'tiles/purge.ts', 'tiles/build.ts', 'density/tick.ts',
  // 0125：信件的內容（照收件人的語言另有英文版，不經過 serverText）
  'mail/templates.ts'])
/** 不翻的字串：異動紀錄的原因（後台：…、編輯：…）、比對資料庫訊息用的片段、資料（語言名稱）、內部錯誤 */
const NOT_MESSAGES = new Set([
  '已被其他人修改', '繁體中文', '語言檔的初始內容（索引目錄）', '設定介面語言', '平面坐標與經緯度的筆數不同（{}／{}）',
  "SELECT set_config('fgis.user', $1, true), set_config('fgis.reason', '改密碼', true)",
  "SELECT set_config('fgis.user', $1, true), set_config('fgis.reason', '設定當地坐標系統', true)", '地標 #', ' 列了兩次',
  // 0124：比對資料庫訊息用的片段、異動紀錄的原因
  '已有人使用', '申請中', '申請帳號', '用邀請連結建立帳號',
  // 0125：寄信紀錄寫不進資料庫（只進主控台）
  '寄信紀錄寫不進資料庫：{}',
  // 0137：開發者的錯誤（編輯交易裡的查詢寫法不對），不會回給使用者
  '審查流程不支援二進位參數', '審查流程：編輯交易裡的查詢要用「文字＋參數陣列」（才能記下來重播）',
])
const CJK = /[一-鿿]/

function backendFiles(dir = BACKEND): string[] {
  return readdirSync(dir).flatMap((n) => {
    const p = join(dir, n)
    if (statSync(p).isDirectory()) return backendFiles(p)
    return p.endsWith('.ts') && !p.endsWith('.test.ts') ? [p] : []
  })
}

/** 拿掉註解，再找出字串字面值（樣板字串的 ${} 換成 {}，裡面巢狀的字串另外列）；回傳 [字串, 前面 80 字] */
function literals(src: string): [string, string][] {
  const s = src.replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, ' ')).replace(/(^|[^:'"`\\])\/\/[^\n]*/g, '$1')
  const out: [string, string][] = []
  let i = 0
  const str = (start: number): [string, number] => {
    const q = s[start]
    let j = start + 1
    let text = ''
    while (j < s.length) {
      const c = s[j]
      if (c === '\\') { text += s.slice(j, j + 2); j += 2; continue }
      if (c === q) return [text, j + 1]
      if (q !== '`' && c === '\n') return [text, j]
      if (q === '`' && s.startsWith('${', j)) {
        let depth = 1
        j += 2
        while (j < s.length && depth) {
          const d = s[j]
          if (d === "'" || d === '"' || d === '`') {
            const [inner, k] = str(j)
            if (CJK.test(inner)) out.push([inner, s.slice(Math.max(0, j - 80), j)])
            j = k
            continue
          }
          if (d === '{') depth++
          else if (d === '}') depth--
          j++
        }
        text += '{}'
        continue
      }
      text += c
      j++
    }
    return [text, j]
  }
  while (i < s.length) {
    const c = s[i]
    if (c === "'" || c === '"' || c === '`') {
      const [text, k] = str(i)
      if (CJK.test(text)) out.push([text, s.slice(Math.max(0, i - 80), i)])
      i = k
      continue
    }
    if (c === '/' && /[(,=:!&|?;[]\s*$/.test(s.slice(Math.max(0, i - 20), i)) && s[i + 1] !== '/' && s[i + 1] !== '*') {
      let j = i + 1
      let cls = false
      while (j < s.length && s[j] !== '\n') {
        if (s[j] === '\\') { j += 2; continue }
        if (s[j] === '[') cls = true
        else if (s[j] === ']') cls = false
        else if (s[j] === '/' && !cls) break
        j++
      }
      i = j + 1
      continue
    }
    i++
  }
  return out
}

const norm = (tpl: string) => tpl.replace(/\{[A-Za-z_][A-Za-z0-9_]*\}/g, '{}').replace(/\\'/g, "'").replace(/\\"/g, '"')

describe('後端訊息的樣板和後端程式一致', () => {
  const files = backendFiles()
  const templates = new Set(Object.entries(zh).filter(([k]) => k.startsWith('srv.')).map(([, v]) => norm(v)))
  /** 後端程式的樣板（srv.db.* 是資料庫的，另一組測試檢查） */
  const backendTemplates = new Set(Object.entries(zh).filter(([k]) => k.startsWith('srv.') && !k.startsWith('srv.db.')).map(([, v]) => norm(v)))
  const found: { file: string; text: string; pre: string }[] = []
  for (const f of files) {
    const rel = f.slice(BACKEND.length).replace(/\\/g, '/')
    if (SKIP_FILES.has(rel)) continue
    for (const [text, pre] of literals(readFileSync(f, 'utf8'))) found.push({ file: rel, text: norm(text), pre })
  }
  const isMessage = (x: { text: string; pre: string }) =>
    !/^(後台|編輯)：/.test(x.text) && !NOT_MESSAGES.has(x.text)
    && !/(console|log|logger)\.(log|info|warn|error|debug)\([^()]*$/.test(x.pre.slice(-60))

  it('掃得到後端的訊息（掃描本身沒壞）', () => {
    expect(found.filter(isMessage).length).toBeGreaterThan(300)
  })

  it('後端每一句回給使用者的中文都有樣板（新增或改了訊息要一起改語言檔的 srv.*）', () => {
    const missing = found.filter(isMessage).filter((x) => !templates.has(x.text)).map((x) => `${x.file}: ${x.text}`)
    expect([...new Set(missing)]).toEqual([])
  })

  it('每個樣板都還在後端程式裡（訊息拿掉或改了，舊樣板要一起拿掉）', () => {
    const inCode = new Set(found.map((x) => x.text))
    // 由字串相加組成，掃描抓不到整句；背景自動重算的操作者名稱在略過的 density/tick.ts 裡
    const MANUAL = new Set(['地標 #{}：{}', '地標 #{} 列了兩次', '（自動重算）'])
    expect([...backendTemplates].filter((tp) => !inCode.has(tp) && !MANUAL.has(tp))).toEqual([])
  })
})

// ---------------------------------------------------------------- 和資料庫（migration）一致（L5）
const MIGRATIONS = fileURLToPath(new URL('../../../db/migrations/', import.meta.url))
/** 不是給使用者看的：搜尋的正規化、圖層名稱的資料、背景補做圖磚的狀態 */
const DB_SKIP_FNS = new Set(['core.search_norm', 'core.link_layers', 'tile.build_next', 'tile.trg_dirty', 'core.trg_sens_guard'])

/** 參數清單 → 型別清單（拿掉參數名稱、預設值），同名同型別的函式視為同一支 */
function argTypes(args: string): string {
  const parts: string[] = []
  let depth = 0
  let cur = ''
  for (const c of args) {
    if (c === '(') depth++
    else if (c === ')') depth--
    if (c === ',' && depth === 0) { parts.push(cur); cur = '' } else cur += c
  }
  if (cur.trim()) parts.push(cur)
  const TYPES = /^(text|integer|int|bigint|boolean|numeric|jsonb|json|geometry|date|timestamptz|double|real|smallint|char|varchar|bytea|regclass|trigger|float8|int4|int8)(\[\])?$/i
  return parts.map((a) => {
    let w = a.trim().split(/\s+DEFAULT\s+|\s*=\s*/i)[0].trim().replace(/^(IN|OUT|INOUT|VARIADIC)\s+/i, '').split(/\s+/)
    if (w.length >= 2 && !TYPES.test(w[0]) && !/^(core|pub|ref)\./.test(w[0])) w = w.slice(1)
    return w.join(' ').toLowerCase().replace('double precision', 'double')
  }).join(',')
}

/** migration 依序套用後，目前生效的函式本文（同名同型別取最後一版；DROP FUNCTION 拿掉） */
function effectiveFunctions(): Map<string, string> {
  const defs = new Map<string, string>()
  for (const f of readdirSync(MIGRATIONS).filter((n) => n.endsWith('.sql')).sort()) {
    const s = readFileSync(join(MIGRATIONS, f), 'utf8')
    const re = /CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+([\w.]+)\s*\(|DROP\s+FUNCTION\s+(?:IF\s+EXISTS\s+)?([\w.]+)\s*\(([^)]*)\)/gi
    for (let m = re.exec(s); m; m = re.exec(s)) {
      if (m[2]) {
        defs.delete(`${m[2].toLowerCase()}(${argTypes(m[3])})`)
        continue
      }
      let i = m.index + m[0].length
      let depth = 1
      while (i < s.length && depth) { if (s[i] === '(') depth++; else if (s[i] === ')') depth--; i++ }
      const args = s.slice(m.index + m[0].length, i - 1)
      const tag = /\$(\w*)\$/.exec(s.slice(i))
      if (!tag) continue
      const start = i + tag.index + tag[0].length
      const end = s.indexOf(tag[0], start)
      if (end < 0) continue
      defs.set(`${m[1].toLowerCase()}(${argTypes(args)})`, s.slice(start, end))
      re.lastIndex = end
    }
  }
  return defs
}

/** SQL 的訊息字面值 → 樣板（RAISE 的 % 換成 {}；format 的 %s、%L、%I 換成 {}；'' → '） */
const sqlTpl = (lit: string, kind: 'raise' | 'format' | 'plain') => {
  const t = lit.replace(/''/g, "'")
  if (kind === 'raise') return t.replace(/%(?!%)/g, '{}').replace(/%%/g, '%')
  if (kind === 'format') return t.replace(/%(?:\d+\$)?[sIL]/g, '{}').replace(/%%/g, '%')
  return t
}

describe('資料庫訊息的樣板和 migration 一致（L5）', () => {
  const templates = new Set(Object.entries(zh).filter(([k]) => k.startsWith('srv.')).map(([, v]) => norm(v)))
  const dbTemplates = Object.entries(zh).filter(([k]) => k.startsWith('srv.db.')).map(([, v]) => norm(v))
  const defs = effectiveFunctions()
  const messages: { fn: string; tpl: string }[] = []
  for (const [sig, body] of defs) {
    const fn = sig.slice(0, sig.indexOf('('))
    if (DB_SKIP_FNS.has(fn) || fn.startsWith('pg_temp.')) continue   // pg_temp：migration 執行時的輔助函式，使用者看不到
    const b = body.replace(/--[^\n]*/g, '')
    for (const m of b.matchAll(/RAISE\s+EXCEPTION\s+E?'((?:[^']|'')*)'/gi)) if (CJK.test(m[1])) messages.push({ fn, tpl: sqlTpl(m[1], 'raise') })
    for (const m of b.matchAll(/format\(\s*E?'((?:[^']|'')*)'/gi)) if (CJK.test(m[1])) messages.push({ fn, tpl: sqlTpl(m[1], 'format') })
  }
  // 系統參數的說明與單位（core.app_setting 的 INSERT、UPDATE 裡的中文）
  const settings: string[] = []
  for (const f of readdirSync(MIGRATIONS).filter((n) => n.endsWith('.sql'))) {
    const s = readFileSync(join(MIGRATIONS, f), 'utf8')
    for (const m of s.matchAll(/INSERT INTO core\.app_setting[\s\S]*?;|UPDATE core\.app_setting SET[^;]*;/gi)) {
      for (const l of m[0].replace(/--[^\n]*/g, '').matchAll(/'((?:[^']|'')*)'/g)) if (CJK.test(l[1])) settings.push(sqlTpl(l[1], 'plain'))
    }
  }

  it('掃得到生效中的函式與訊息（掃描本身沒壞）', () => {
    expect(defs.size).toBeGreaterThan(200)
    expect(messages.length).toBeGreaterThan(250)
    expect(settings.length).toBeGreaterThan(15)
  })

  it('生效中的函式裡，RAISE EXCEPTION 與 format 的中文訊息都有樣板（新增或改了要一起改語言檔的 srv.db.*）', () => {
    expect([...new Set(messages.filter((x) => !templates.has(norm(x.tpl))).map((x) => `${x.fn}: ${x.tpl}`))]).toEqual([])
  })

  it('系統參數的說明與單位都有樣板', () => {
    expect([...new Set(settings.filter((x) => !templates.has(norm(x))))]).toEqual([])
  })

  it('每個 srv.db.* 樣板都還在 migration 裡（拿掉或改了，舊樣板要一起拿掉）', () => {
    const all = readdirSync(MIGRATIONS).filter((n) => n.endsWith('.sql')).map((n) => readFileSync(join(MIGRATIONS, n), 'utf8')).join('\n')
    const lits = new Set<string>()
    for (const m of all.matchAll(/'((?:[^']|'')*)'/g)) {
      if (!CJK.test(m[1])) continue
      for (const k of ['raise', 'format', 'plain'] as const) lits.add(norm(sqlTpl(m[1], k)))
    }
    expect(dbTemplates.filter((tp) => !lits.has(tp))).toEqual([])
  })
})
