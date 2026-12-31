// 讀入向量檔的屬性編輯（開發期程第 11 項 V1；決策紀錄第 43 條）：每個臨時圖層一份「工作資料」——欄位、每筆的值、改了哪些格、復原。
// 工作檔存在瀏覽器（方案 A，系統不留存）：存的是跟原檔的差異（欄位定義＋改過的格），重新讀入同一個檔時照它接回（workStore.ts）。
// 每筆以「列號」認：讀入時平面坐標（plane）的順序；地圖上的圖徵帶著同一個列號（__row）。
// V2（幾何編輯）：幾何也在這裡改（直接改 plane.features，對位、輸出、來源窗格都讀它）。新增的列接在原檔之後，
// 刪除只標記（feature.deleted），列號不變；幾何與屬性同一條復原。
import { t } from '@/shared/i18n'
import type { ImportField } from '@/shared/edit/api'

export type FieldType = 'text' | 'int' | 'real' | 'date' | 'bool'
export type Value = string | number | boolean | null
/**
 * 欄位：key 是內部代號（原檔的 o0、o1…；新增的 a1、a2…），改名、調順序都不變；name 是顯示與輸出的名稱。
 * width：文字是位元組數、數字是總位數；0＝原檔沒有記（輸出時依內容決定）。precision：小數位
 */
export type FieldDef = { key: string; name: string; type: FieldType; width: number; precision: number }
export type Row = Record<string, Value>

/** 欄位上限（DBF 最多 255 欄） */
export const MAX_FIELDS = 255
/** 欄位名稱最長幾個字（GeoPackage、GeoJSON 沒有限制；Shapefile 另外在輸出時處理） */
export const MAX_NAME = 64
/** 文字欄最長的位元組（DBF 的上限） */
export const MAX_TEXT_WIDTH = 254
/** 復原最多記幾步 */
export const UNDO_MAX = 100

const ORIGIN_TYPE: Record<string, FieldType> = { String: 'text', Integer: 'int', Integer64: 'int', Real: 'real', Date: 'date' }

/** 後端回的欄位定義（GDAL 的 ogrinfo -json）→ 自己的型別；時間、日期時間、清單這類 Shapefile 沒有的照文字 */
export function fieldOf(f: ImportField, i: number): FieldDef {
  const type: FieldType = f.subType === 'Boolean' ? 'bool' : ORIGIN_TYPE[f.type] ?? 'text'
  const width = type === 'date' || type === 'bool' ? 0 : Math.max(0, Math.trunc(f.width ?? 0))
  return { key: `o${i}`, name: f.name, type, width: type === 'text' ? Math.min(width, MAX_TEXT_WIDTH) : width, precision: type === 'real' ? Math.max(0, Math.trunc(f.precision ?? 0)) : 0 }
}

/** 後端沒給欄位定義時（舊的假後端、讀不到）：從值推型別 */
export function inferFields(props: Record<string, unknown>[]): FieldDef[] {
  const names: string[] = []
  for (const p of props) for (const k of Object.keys(p)) if (!names.includes(k)) names.push(k)
  return names.map((name, i) => {
    const vals = props.map((p) => p[name]).filter((v) => v !== null && v !== undefined)
    const type: FieldType = vals.length && vals.every((v) => typeof v === 'boolean') ? 'bool'
      : vals.length && vals.every((v) => typeof v === 'number' && Number.isInteger(v)) ? 'int'
        : vals.length && vals.every((v) => typeof v === 'number') ? 'real' : 'text'
    return { key: `o${i}`, name, type, width: 0, precision: 0 }
  })
}

const DATE_RE = /^(\d{4})[-/](\d{2})[-/](\d{2})$/
function validDate(y: number, m: number, d: number): boolean {
  const dt = new Date(Date.UTC(y, m - 1, d))
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === m - 1 && dt.getUTCDate() === d
}

/** 讀進來的值 → 照欄位型別存（GDAL 的日期是 2019/06/14；布林可能是 0／1） */
export function coerce(type: FieldType, v: unknown): Value {
  if (v === null || v === undefined) return null
  switch (type) {
    case 'int': {
      const n = typeof v === 'number' ? v : Number(v)
      return Number.isFinite(n) ? Math.trunc(n) : null
    }
    case 'real': {
      const n = typeof v === 'number' ? v : Number(v)
      return Number.isFinite(n) ? n : null
    }
    case 'bool':
      return typeof v === 'boolean' ? v : v === 1 || v === '1' || v === 'true' ? true : v === 0 || v === '0' || v === 'false' ? false : null
    case 'date': {
      const m = DATE_RE.exec(String(v).slice(0, 10))
      return m ? `${m[1]}-${m[2]}-${m[3]}` : String(v)
    }
    default:
      return typeof v === 'string' ? v : String(v)
  }
}

/** 字串的位元組數：UTF-8 照實算；Big5 是估計（ASCII 1、其他 2） */
export function byteLength(s: string, enc: 'utf8' | 'big5' = 'utf8'): number {
  if (enc === 'utf8') return new TextEncoder().encode(s).length
  let n = 0
  for (const ch of s) n += ch.charCodeAt(0) < 0x80 ? 1 : 2
  return n
}

/** 表格裡顯示的文字（空值顯示成「—」由畫面決定，這裡回空字串） */
export function formatValue(f: FieldDef, v: Value): string {
  if (v === null) return ''
  if (f.type === 'bool') return v ? t('common.yes') : t('common.no')
  return String(v)
}

/** 編輯格子時的文字（布林用 true／false 以外的寫法也收） */
export function editText(f: FieldDef, v: Value): string {
  if (v === null) return ''
  if (f.type === 'bool') return v ? t('common.yes') : t('common.no')
  return String(v)
}

/** 輸入的文字 → 值；空白＝沒有值（null）。不合型別、超過長度回說明 */
export function parseInput(f: FieldDef, raw: string): { value: Value } | { error: string } {
  const s = raw.trim()
  if (!s) return { value: null }
  switch (f.type) {
    case 'int': {
      if (!/^[-+]?\d+$/.test(s)) return { error: t('edit.attr.needInteger') }
      const n = Number(s)
      if (!Number.isSafeInteger(n)) return { error: t('edit.attr.tooLarge') }
      if (f.width && String(Math.abs(n)).length + (n < 0 ? 1 : 0) > f.width) return { error: t('edit.attr.tooManyDigits', { width: f.width }) }
      return { value: n }
    }
    case 'real': {
      if (!/^[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?$/.test(s)) return { error: t('edit.attr.needNumber') }
      const n = Number(s)
      if (!Number.isFinite(n)) return { error: t('edit.attr.needNumber') }
      // 總位數 width 含小數點與小數位：整數部分最多 width − precision − 1 位
      if (f.width) {
        const intDigits = String(Math.trunc(Math.abs(n))).length
        const room = f.width - (f.precision ? f.precision + 1 : 0) - (n < 0 ? 1 : 0)
        if (intDigits > room) return { error: t('edit.attr.tooManyIntDigits', { room: Math.max(room, 0) }) }
      }
      return { value: n }
    }
    case 'date': {
      const m = DATE_RE.exec(s)
      if (!m || !validDate(Number(m[1]), Number(m[2]), Number(m[3]))) return { error: t('edit.attr.needDate') }
      return { value: `${m[1]}-${m[2]}-${m[3]}` }
    }
    case 'bool': {
      const k = s.toLowerCase()
      if (['true', '1', 'y', 'yes', t('common.yes').toLowerCase()].includes(k)) return { value: true }
      if (['false', '0', 'n', 'no', t('common.no').toLowerCase()].includes(k)) return { value: false }
      return { error: t('edit.attr.needBool') }
    }
    default: {
      if (f.width && byteLength(s) > f.width) return { error: t('edit.attr.tooLong', { width: f.width, n: byteLength(s) }) }
      return { value: raw }
    }
  }
}

/** 新增或改名時的欄位名稱檢查（同一個圖層裡不能重複，不分大小寫） */
export function nameProblem(name: string, fields: FieldDef[], exceptKey?: string): string | null {
  const s = name.trim()
  if (!s) return t('edit.attr.nameEmpty')
  if ([...s].length > MAX_NAME) return t('edit.attr.nameTooLong', { max: MAX_NAME })
  if (fields.some((f) => f.key !== exceptKey && f.name.toLowerCase() === s.toLowerCase())) return t('edit.attr.nameTaken', { name: s })
  return null
}

/** 新增欄位時的長度檢查：文字 1～254 位元組、整數 1～18 位、小數總位數 1～24（小數位比總位數至少少 2） */
export function widthProblem(type: FieldType, width: number, precision: number): string | null {
  if (type === 'date' || type === 'bool') return null
  if (!Number.isInteger(width) || !Number.isInteger(precision)) return t('edit.attr.widthInteger')
  if (type === 'text' && (width < 1 || width > MAX_TEXT_WIDTH)) return t('edit.attr.textWidthRange', { max: MAX_TEXT_WIDTH })
  if (type === 'int' && (width < 1 || width > 18)) return t('edit.attr.intWidthRange')
  if (type === 'real' && (width < 3 || width > 24 || precision < 0 || precision > width - 2)) return t('edit.attr.realWidthRange')
  return null
}

/** 一步復原；geomRows：改到幾何的列（地圖要跟著重畫） */
type Op = { undo: () => void; redo: () => void; geomRows?: number[] }
/** GeoJSON 的幾何（平面坐標） */
export type Geom = { type: string; coordinates?: unknown; geometries?: Geom[] }
/** plane.features 的一筆：deleted＝刪除了（只標記，列號不變；地圖、輸出、對位都略過） */
export type PlaneFeature = { type?: string; properties?: Record<string, unknown> | null; geometry: Geom | null; deleted?: boolean }
/**
 * 存在瀏覽器的差異：欄位定義（全部）＋改過的格［列號, 欄位代號, 值］。
 * V2 加：改過的幾何［列號, 幾何］（原檔的列改過的＋新增的列全部）、新增幾列、刪除的列號。V1 存的沒有這三項（當成沒改）
 */
export type WorkDiff = {
  fields: FieldDef[]; cells: [number, string, Value][]; nextKey: number
  geoms?: [number, Geom | null][]; added?: number; deleted?: number[]
  /** geoms 的平面坐標系統（F2）；本地坐標是 null；舊的沒有這一欄＝TWD97 TM2 */
  srid?: number | null
}
/** 一次幾何的改動（一步復原）：改幾何、新增幾列（值沒給的空白）、刪除、取消刪除 */
export type GeomChange = { geoms?: { row: number; geom: Geom | null }[]; add?: { geom: Geom | null; values?: Row }[]; del?: number[]; undel?: number[] }
/** 形狀欄的標記 */
export type ShapeState = 'new' | 'deleted' | 'changed' | null

/**
 * 一個臨時圖層的工作資料。畫面靠 version 知道內容變了（改值、改欄位、復原都會加一）。
 * 原檔的值留一份（orig），用來判斷哪些格改過、存差異
 */
export class Work {
  fields: FieldDef[]
  rows: Row[]
  readonly origFields: FieldDef[]
  /** 原檔的筆數（新增的列號從這裡開始） */
  readonly origCount: number
  private readonly orig: Row[]
  /** 幾何：就是臨時圖層的 plane.features（同一個陣列，改這裡＝改 plane） */
  readonly feats: PlaneFeature[]
  private readonly origGeoms: (Geom | null)[]
  private undoStack: Op[] = []
  private nextKey = 1
  version = 0

  constructor(fields: FieldDef[], props: Record<string, unknown>[], feats?: PlaneFeature[]) {
    this.origFields = fields.map((f) => ({ ...f }))
    this.fields = fields.map((f) => ({ ...f }))
    this.orig = props.map((p) => {
      const r: Row = {}
      for (const f of fields) r[f.key] = coerce(f.type, p[f.name])
      return r
    })
    this.rows = this.orig.map((r) => ({ ...r }))
    this.origCount = this.rows.length
    this.feats = feats ?? props.map(() => ({ geometry: null }))
    this.origGeoms = this.feats.map((f) => f.geometry ?? null)
  }

  /** 全部的列（含新增、刪除的） */
  get count(): number {
    return this.rows.length
  }
  get canUndo(): boolean {
    return this.undoStack.length > 0
  }
  field(key: string): FieldDef | undefined {
    return this.fields.find((f) => f.key === key)
  }

  /** 這一格跟原檔不一樣嗎（新增的欄位有值就算） */
  isModified(row: number, key: string): boolean {
    const o = this.orig[row]
    const v = this.rows[row]?.[key] ?? null
    if (!o || !(key in o)) return v !== null
    return v !== o[key]
  }
  /** 原檔的列改過的格（表格標橘底）：新增的列（V2）整列都是新的，不標 */
  isEdited(row: number, key: string): boolean {
    return row < this.origCount && this.isModified(row, key)
  }
  /** 原檔的列改過幾格（新增的列不算；存差異時新增的列的值照樣存） */
  modifiedCount(): number {
    let n = 0
    for (let i = 0; i < this.origCount; i++) for (const f of this.fields) if (this.isModified(i, f.key)) n++
    return n
  }

  private push(op: Op) {
    op.redo()
    this.undoStack.push(op)
    if (this.undoStack.length > UNDO_MAX) this.undoStack.shift()
    this.version++
  }
  /** 最後一次復原改到幾何的列（屬性的復原是空的） */
  lastUndoGeomRows: number[] = []
  undo(): boolean {
    const op = this.undoStack.pop()
    this.lastUndoGeomRows = op?.geomRows ?? []
    if (!op) return false
    op.undo()
    this.version++
    return true
  }

  /** 改一批格子（一次填值也是一步） */
  setCells(changes: { row: number; key: string; value: Value }[]) {
    const list = changes.filter((c) => this.rows[c.row] && this.field(c.key)).map((c) => ({ ...c, before: this.rows[c.row][c.key] ?? null }))
      .filter((c) => c.before !== c.value)
    if (!list.length) return 0
    this.push({
      redo: () => { for (const c of list) this.rows[c.row][c.key] = c.value },
      undo: () => { for (const c of list) this.rows[c.row][c.key] = c.before },
    })
    return list.length
  }

  addField(def: Omit<FieldDef, 'key'>): FieldDef {
    const f: FieldDef = { ...def, name: def.name.trim(), key: `a${this.nextKey++}` }
    this.push({
      redo: () => {
        this.fields.push(f)
        for (const r of this.rows) r[f.key] = null
      },
      undo: () => {
        this.fields = this.fields.filter((x) => x.key !== f.key)
        for (const r of this.rows) delete r[f.key]
      },
    })
    return f
  }

  removeField(key: string) {
    const i = this.fields.findIndex((f) => f.key === key)
    if (i < 0) return
    const f = this.fields[i]
    const vals = this.rows.map((r) => r[key] ?? null)
    this.push({
      redo: () => {
        this.fields = this.fields.filter((x) => x.key !== key)
        for (const r of this.rows) delete r[key]
      },
      undo: () => {
        this.fields.splice(i, 0, f)
        this.rows.forEach((r, k) => { r[key] = vals[k] })
      },
    })
  }

  renameField(key: string, name: string) {
    const f = this.field(key)
    if (!f || f.name === name.trim()) return
    const before = f.name
    const after = name.trim()
    this.push({ redo: () => { f.name = after }, undo: () => { f.name = before } })
  }

  moveField(from: number, to: number) {
    if (from === to || from < 0 || to < 0 || from >= this.fields.length || to >= this.fields.length) return
    const mv = (a: number, b: number) => {
      const [f] = this.fields.splice(a, 1)
      this.fields.splice(b, 0, f)
    }
    this.push({ redo: () => mv(from, to), undo: () => mv(to, from) })
  }

  // ---------------------------------------------------------------- 幾何（V2）
  geom(row: number): Geom | null {
    return this.feats[row]?.geometry ?? null
  }
  isDeleted(row: number): boolean {
    return this.feats[row]?.deleted === true
  }
  isNew(row: number): boolean {
    return row >= this.origCount && row < this.rows.length
  }
  /** 原檔的列改過幾何嗎（換成別的幾何物件就算；復原回原本那一份就不算） */
  geomChanged(row: number): boolean {
    return row < this.origCount && (this.feats[row]?.geometry ?? null) !== this.origGeoms[row]
  }
  /** 屬性表「形狀」欄：刪除＞新增＞改過 */
  shapeState(row: number): ShapeState {
    if (this.isDeleted(row)) return 'deleted'
    if (this.isNew(row)) return 'new'
    return this.geomChanged(row) ? 'changed' : null
  }
  /** 改過幾何、新增、刪除各幾筆（新增後又刪除的算刪除） */
  shapeCounts(): { changed: number; added: number; deleted: number } {
    let changed = 0, added = 0, deleted = 0
    for (let i = 0; i < this.rows.length; i++) {
      const st = this.shapeState(i)
      if (st === 'changed') changed++
      else if (st === 'new') added++
      else if (st === 'deleted') deleted++
    }
    return { changed, added, deleted }
  }
  /** 還在的列（沒刪除的） */
  liveRows(): number[] {
    const out: number[] = []
    for (let i = 0; i < this.rows.length; i++) if (!this.isDeleted(i)) out.push(i)
    return out
  }

  /**
   * 改幾何（一步復原）：改幾列的幾何、新增幾列（接在最後，值沒給的空白）、刪除、取消刪除。回新增的列號；什麼都沒改回 null。
   * 幾何一律換成新的物件（不在原物件上改），「改過」靠比對是不是原本那一份
   */
  change(c: GeomChange): number[] | null {
    const geoms = (c.geoms ?? []).filter((x) => x.row >= 0 && x.row < this.rows.length && this.feats[x.row])
      .map((x) => ({ ...x, before: this.feats[x.row].geometry ?? null }))
      .filter((x) => x.before !== x.geom)
    const del = [...new Set(c.del ?? [])].filter((r) => r >= 0 && r < this.rows.length && !this.isDeleted(r))
    const undel = [...new Set(c.undel ?? [])].filter((r) => r >= 0 && r < this.rows.length && this.isDeleted(r))
    const add = c.add ?? []
    if (!geoms.length && !del.length && !undel.length && !add.length) return null
    const first = this.rows.length
    const added = add.map((_, i) => first + i)
    this.push({
      geomRows: [...new Set([...geoms.map((x) => x.row), ...added, ...del, ...undel])],
      redo: () => {
        for (const x of geoms) this.feats[x.row].geometry = x.geom
        for (const a of add) {
          const r: Row = {}
          for (const f of this.fields) r[f.key] = a.values?.[f.key] ?? null
          this.rows.push(r)
          this.feats.push({ type: 'Feature', properties: {}, geometry: a.geom })
        }
        for (const r of del) this.feats[r].deleted = true
        for (const r of undel) delete this.feats[r].deleted
      },
      undo: () => {
        for (const r of undel) this.feats[r].deleted = true
        for (const r of del) delete this.feats[r].deleted
        // 新增的在最後面（復原是後進先出，之後加的都已經復原了）
        this.rows.length = first
        this.feats.length = first
        for (const x of geoms) this.feats[x.row].geometry = x.before
      },
    })
    return added
  }

  /** 要存的差異 */
  diff(): WorkDiff {
    const cells: [number, string, Value][] = []
    for (let i = 0; i < this.rows.length; i++) for (const f of this.fields) if (this.isModified(i, f.key)) cells.push([i, f.key, this.rows[i][f.key] ?? null])
    const geoms: [number, Geom | null][] = []
    const deleted: number[] = []
    for (let i = 0; i < this.rows.length; i++) {
      if (this.isNew(i) || this.geomChanged(i)) geoms.push([i, this.geom(i)])
      if (this.isDeleted(i)) deleted.push(i)
    }
    return { fields: this.fields.map((f) => ({ ...f })), cells, nextKey: this.nextKey, geoms, added: this.rows.length - this.origCount, deleted }
  }
  /** 跟原檔一樣（沒改過值、欄位、幾何，沒有新增、刪除）嗎 */
  pristine(): boolean {
    if (this.fields.length !== this.origFields.length) return false
    if (this.fields.some((f, i) => JSON.stringify(f) !== JSON.stringify(this.origFields[i]))) return false
    if (this.rows.length !== this.origCount) return false
    for (let i = 0; i < this.origCount; i++) if (this.geomChanged(i) || this.isDeleted(i)) return false
    return this.modifiedCount() === 0
  }

  /** 接回存過的差異（重新讀入同一個檔）；原檔沒有的欄位代號、超出筆數（原檔＋新增）的格子不收。接回不能復原 */
  applyDiff(d: WorkDiff) {
    const origKeys = new Set(this.origFields.map((f) => f.key))
    const fields = d.fields.filter((f) => origKeys.has(f.key) || /^a\d+$/.test(f.key))
    for (const f of fields) if (!origKeys.has(f.key)) for (const r of this.rows) r[f.key] = null
    for (const k of origKeys) if (!fields.some((f) => f.key === k)) for (const r of this.rows) delete r[k]
    this.fields = fields.map((f) => ({ ...f }))
    // V2：新增的列先補上（值空白），再放幾何、刪除標記、格子
    const added = Math.max(0, Math.trunc(d.added ?? 0))
    for (let i = 0; i < added; i++) {
      const r: Row = {}
      for (const f of this.fields) r[f.key] = null
      this.rows.push(r)
      this.feats.push({ type: 'Feature', properties: {}, geometry: null })
    }
    for (const [row, g] of d.geoms ?? []) if (this.feats[row]) this.feats[row].geometry = g
    for (const row of d.deleted ?? []) if (this.feats[row]) this.feats[row].deleted = true
    for (const [row, key, v] of d.cells) if (this.rows[row] && this.field(key)) this.rows[row][key] = v
    this.nextKey = Math.max(this.nextKey, d.nextKey)
    this.undoStack = []
    this.version++
  }
}

// ---------------------------------------------------------------- 表格的排序、篩選

/** 要顯示的列號：刪除的（除非 showDeleted）不顯示、篩選（所有欄位的文字含有 q，不分大小寫）、只顯示選到的、排序（空值排最後；同值照列號） */
export function visibleRows(w: Work, o: { q: string; onlySelected: boolean; selected: ReadonlySet<number>; sortKey: string | null; sortDir: 1 | -1; showDeleted?: boolean }): number[] {
  const q = o.q.trim().toLowerCase()
  let ids = w.rows.map((_, i) => i)
  if (!o.showDeleted) ids = ids.filter((i) => !w.isDeleted(i))
  if (o.onlySelected) ids = ids.filter((i) => o.selected.has(i))
  if (q) ids = ids.filter((i) => w.fields.some((f) => formatValue(f, w.rows[i][f.key] ?? null).toLowerCase().includes(q)))
  const f = o.sortKey ? w.field(o.sortKey) : undefined
  if (f) {
    const key = f.key
    ids.sort((a, b) => {
      const va = w.rows[a][key] ?? null
      const vb = w.rows[b][key] ?? null
      if (va === null && vb === null) return a - b
      if (va === null) return 1
      if (vb === null) return -1
      const c = typeof va === 'number' && typeof vb === 'number' ? va - vb
        : typeof va === 'boolean' && typeof vb === 'boolean' ? Number(va) - Number(vb)
          : String(va).localeCompare(String(vb), 'zh-Hant')
      return c ? c * o.sortDir : a - b
    })
  }
  return ids
}
