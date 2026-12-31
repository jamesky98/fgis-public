// 分類屬性欄位（決策紀錄第 20 條；migration 0043）：讀屬性（檢視者、編輯者）、改屬性（編輯者）、欄位定義與代碼表（管理者）。
// 規則的唯一真相在資料庫（0043 的觸發器與 api／edit／admin 函式）：型別、範圍、路徑、換分類時保留、有值不能刪都在那裡；
// 這裡只擋格式，讓錯誤早一點、清楚一點，並把資料庫的錯誤轉成 HTTP 狀態碼。
import type pg from 'pg'
import { readAs, scopedQuery, type SensScope } from '../sensScope.js'
import { editTx } from '../review/review.js'
import { TYPE_CODE } from '../admin/admin.js'
import { nameEnArg, nameEnOf } from '../i18n/nameEn.js'

export type AttrValue = string | number | boolean | null
export type DataType = 'text' | 'number' | 'integer' | 'date' | 'bool' | 'code'
export const DATA_TYPES: readonly DataType[] = ['text', 'number', 'integer', 'date', 'bool', 'code']

/** 一個欄位（表單、查詢面板用；0043 core.path_attr_defs） */
export type AttrDef = {
  id: number
  ownerCode: string
  ownerName: string
  code: string
  name: string
  dataType: DataType
  codeList: string | null
  required: boolean
  unit: string | null
  minValue: number | null
  maxValue: number | null
  maxLength: number | null
  note: string | null
  items: { code: string; name: string }[] | null
}
/** 圖徵的一條分類路徑與其上的欄位、值（0043 core.feature_attrs） */
export type ClassAttrs = {
  typeCode: string
  typeName: string
  isPrimary: boolean
  path: string[]
  fields: (AttrDef & { value: AttrValue; label: string | null })[]
}
/** 後台看的欄位（含停用的、有幾筆值；0043 admin.attr_defs） */
export type AdminAttrDef = Omit<AttrDef, 'items'> & {
  nameEn: string | null
  inherited: boolean
  codeListName: string | null
  sortOrder: number
  state: 'active' | 'retired'
  version: number
  updatedAt: string
  updatedBy: string | null
  nValues: number
  nKept: number
}
export type NewAttrDef = {
  code: string
  name: string
  dataType: DataType
  codeList: string | null
  required: boolean
  unit: string | null
  minValue: number | null
  maxValue: number | null
  maxLength: number | null
  note: string | null
  /** 英文名稱（0109；新增時 undefined、null 都是沒有） */
  nameEn?: string | null
}
/** 改欄位：nameEn 沒帶（undefined）＝不動、null＝清掉（nameEnOf） */
export type AttrDefPatch = Pick<NewAttrDef, 'name' | 'required' | 'unit' | 'minValue' | 'maxValue' | 'maxLength' | 'note' | 'nameEn'>
export type CodeItem = { code: string; name: string; nameEn: string | null; sortOrder: number; state: 'active' | 'retired' }
export type CodeList = {
  code: string
  name: string
  nameEn: string | null
  note: string | null
  state: 'active' | 'retired'
  version: number
  updatedAt: string
  updatedBy: string | null
  items: CodeItem[]
  usedBy: { id: number; typeCode: string; typeName: string; name: string; state: string }[]
}
export type MissingRow = { featureId: number; name: string | null; typeCode: string; typeName: string; townName: string | null }

export class AttrError extends Error {
  constructor(message: string, readonly status: 400 | 404 | 409 | 422) {
    super(message)
  }
}

export interface AttrRepo {
  /** 某圖徵各分類路徑的欄位與值。scope public：只限地圖上看得到的（檢視者）；edit：任何狀態（編輯者）。沒有這筆回 null */
  // sens：all＝有進階檢視（view_r），看得到機敏圖徵與受限欄位（0118；sensScope.ts）。編輯頁（scope edit）讀 edit.*，不受影響
  // edit 時 actor（0120）：以操作者身分讀，沒有 view_r 時看不到機敏的、受限欄位拿掉
  featureAttrs(id: number, scope: 'public' | 'edit', sens?: SensScope, actor?: string): Promise<ClassAttrs[] | null>
  /** 某分類路徑上使用中的欄位（表單換分類時用） */
  typeAttrDefs(type: string, sens?: SensScope): Promise<AttrDef[]>
  /** 改某圖徵某分類路徑的屬性；expected 是編輯前看到的值（被別人改過就 409）。回傳改完的全部值 */
  patch(actor: string, id: number, type: string, values: Record<string, AttrValue>, expected: Record<string, AttrValue>): Promise<Record<string, AttrValue>>
  adminDefs(type: string): Promise<AdminAttrDef[]>
  addDef(actor: string, type: string, d: NewAttrDef): Promise<number>
  setDef(actor: string, id: number, d: AttrDefPatch): Promise<void>
  setDefOrder(actor: string, type: string, ids: number[]): Promise<void>
  setDefState(actor: string, id: number, state: 'active' | 'retired'): Promise<void>
  deleteDef(actor: string, id: number): Promise<void>
  missing(id: number, limit: number, offset: number): Promise<{ items: MissingRow[]; total: number }>
  codeLists(): Promise<CodeList[]>
  addCodeList(actor: string, code: string, name: string, note: string | null, nameEn?: string | null): Promise<void>
  /** nameEn 沒帶＝不動、null＝清掉（0109） */
  setCodeList(actor: string, code: string, name: string, note: string | null, state: 'active' | 'retired', nameEn?: string | null): Promise<void>
  deleteCodeList(actor: string, code: string): Promise<void>
  /** nameEn 沒帶＝不動（停用、改排序只送部分欄位）、null＝清掉（0109） */
  setCodeItem(actor: string, list: string, code: string, name: string, sortOrder: number | null, state: 'active' | 'retired', nameEn?: string | null): Promise<void>
  deleteCodeItem(actor: string, list: string, code: string): Promise<void>
}

// ---------------------------------------------------------------- 輸入檢查（與 0043 的 CHECK 相同；唯一真相在資料庫）

type Problem = { error: string }
const problem = (error: string): Problem => ({ error })
export const isProblem = (v: unknown): v is Problem => typeof v === 'object' && v !== null && 'error' in v && Object.keys(v).length === 1

export const ATTR_ID = /^[1-9]\d{0,8}$/
export const ATTR_CODE = /^[a-z][a-z0-9_]{0,39}$/
export const LIST_CODE = /^[a-z][a-z0-9_]{1,39}$/
export const ITEM_CODE = /^[A-Za-z0-9_.-]{1,40}$/

const str = (v: unknown, max: number): string | null | undefined =>
  v === null || v === undefined || v === '' ? null : typeof v === 'string' && v.trim().length <= max ? v.trim() || null : undefined
const num = (v: unknown): number | null | undefined =>
  v === null || v === undefined || v === '' ? null : typeof v === 'number' && Number.isFinite(v) ? v : undefined
const state = (v: unknown): 'active' | 'retired' | null => (v === 'active' || v === 'retired' ? v : null)


function values(v: unknown, what: string): Record<string, AttrValue> | Problem {
  if (v === undefined || v === null) return {}
  if (typeof v !== 'object' || Array.isArray(v)) return problem(`${what}要是物件`)
  const out: Record<string, AttrValue> = {}
  const entries = Object.entries(v as Record<string, unknown>)
  if (entries.length > 100) return problem(`${what}一次最多 100 個欄位`)
  for (const [k, x] of entries) {
    if (!ATTR_ID.test(k)) return problem(`${what}的鍵要是欄位編號（收到「${k}」）`)
    if (x === null || typeof x === 'boolean' || (typeof x === 'number' && Number.isFinite(x)) || (typeof x === 'string' && x.length <= 2000)) {
      out[k] = x as AttrValue
    } else {
      return problem(`欄位 ${k} 的值要是文字（2000 字以內）、數字、是否或 null`)
    }
  }
  return out
}

/** PATCH /api/edit/features/:id/attrs：{ typeCode, values: {欄位編號: 新值}, expected: {欄位編號: 編輯前看到的值} } */
export function parseAttrPatch(b: Record<string, unknown> | undefined):
  { typeCode: string; values: Record<string, AttrValue>; expected: Record<string, AttrValue> } | Problem {
  const typeCode = typeof b?.typeCode === 'string' ? b.typeCode : ''
  if (!TYPE_CODE.test(typeCode)) return problem('分類代碼不正確')
  const v = values(b?.values, '要改的值')
  if (isProblem(v)) return v
  if (!Object.keys(v).length) return problem('沒有要改的屬性')
  const e = values(b?.expected, '編輯前的值')
  if (isProblem(e)) return e
  const extra = Object.keys(e).find((k) => !(k in v))
  if (extra) return problem(`編輯前的值多了欄位 ${extra}（只給要改的欄位）`)
  return { typeCode, values: v, expected: e }
}

function defCommon(b: Record<string, unknown> | undefined, dataType: DataType): AttrDefPatch | Problem {
  const name = str(b?.name, 30)
  if (!name) return problem('請填欄位名稱（30 字以內）')
  if (b?.required !== undefined && typeof b.required !== 'boolean') return problem('必填要是 true 或 false')
  const numeric = dataType === 'number' || dataType === 'integer'
  const unit = str(b?.unit, 10)
  if (unit === undefined) return problem('單位 10 字以內')
  if (unit && !numeric) return problem('只有數字、整數欄位可以有單位')
  const minValue = num(b?.minValue)
  const maxValue = num(b?.maxValue)
  if (minValue === undefined || maxValue === undefined) return problem('上下限要是數字或空白')
  if ((minValue !== null || maxValue !== null) && !numeric) return problem('只有數字、整數欄位可以有上下限')
  if (minValue !== null && maxValue !== null && minValue > maxValue) return problem('下限不能大於上限')
  const ml = b?.maxLength
  const maxLength = ml === null || ml === undefined || ml === '' ? null : Number.isInteger(ml) && (ml as number) >= 1 && (ml as number) <= 2000 ? (ml as number) : undefined
  if (maxLength === undefined) return problem('字數上限要是 1～2000 的整數或空白')
  if (maxLength !== null && dataType !== 'text') return problem('只有文字欄位可以有字數上限')
  const note = str(b?.note, 500)
  if (note === undefined) return problem('說明 500 字以內')
  const nameEn = nameEnOf(b?.nameEn)
  if (isProblem(nameEn)) return nameEn
  return { name, required: b?.required === true, unit, minValue, maxValue, maxLength, note, nameEn }
}

export function parseNewAttrDef(b: Record<string, unknown> | undefined): NewAttrDef | Problem {
  const code = typeof b?.code === 'string' ? b.code.trim() : ''
  if (!ATTR_CODE.test(code)) return problem('欄位代碼：小寫英文開頭，小寫英數字與底線，最多 40 字')
  const dataType = b?.dataType as DataType
  if (!DATA_TYPES.includes(dataType)) return problem('型別要是 text、number、integer、date、bool、code 之一')
  const codeList = typeof b?.codeList === 'string' && b.codeList ? b.codeList : null
  if (dataType === 'code' && (!codeList || !LIST_CODE.test(codeList))) return problem('代碼型的欄位要選代碼表')
  if (dataType !== 'code' && codeList) return problem('只有代碼型的欄位可以選代碼表')
  const c = defCommon(b, dataType)
  if (isProblem(c)) return c
  return { code, dataType, codeList, ...c }
}

/** 改欄位：可改的只有名稱、必填、單位、上下限、字數上限、說明（型別看資料庫裡的，用來檢查單位、上下限能不能給） */
export function parseAttrDefPatch(b: Record<string, unknown> | undefined, dataType: DataType): AttrDefPatch | Problem {
  return defCommon(b, dataType)
}

export function parseIdList(v: unknown): number[] | Problem {
  if (!Array.isArray(v) || !v.length || v.length > 200) return problem('欄位順序：1～200 個欄位編號')
  if (!v.every((x) => Number.isInteger(x) && x > 0)) return problem('欄位編號不正確')
  if (new Set(v).size !== v.length) return problem('欄位編號重複')
  return v as number[]
}

export function parseCodeList(b: Record<string, unknown> | undefined, withCode: boolean):
  { code: string; name: string; note: string | null; state: 'active' | 'retired'; nameEn: string | null | undefined } | Problem {
  const code = typeof b?.code === 'string' ? b.code.trim() : ''
  if (withCode && !LIST_CODE.test(code)) return problem('代碼表代碼：小寫英文開頭，小寫英數字與底線，2～40 字')
  const name = str(b?.name, 50)
  if (!name) return problem('請填代碼表名稱（50 字以內）')
  const note = str(b?.note, 500)
  if (note === undefined) return problem('說明 500 字以內')
  const st = b?.state === undefined ? 'active' : state(b.state)
  if (!st) return problem('狀態要是 active 或 retired')
  const nameEn = nameEnOf(b?.nameEn)
  if (isProblem(nameEn)) return nameEn
  return { code, name, note, state: st, nameEn }
}

export function parseCodeItem(b: Record<string, unknown> | undefined):
  { name: string; sortOrder: number | null; state: 'active' | 'retired'; nameEn: string | null | undefined } | Problem {
  const name = str(b?.name, 50)
  if (!name) return problem('請填選項名稱（50 字以內）')
  const so = b?.sortOrder
  const sortOrder = so === null || so === undefined || so === '' ? null : Number.isInteger(so) && Math.abs(so as number) <= 100000 ? (so as number) : undefined
  if (sortOrder === undefined) return problem('排序要是整數')
  const st = b?.state === undefined ? 'active' : state(b.state)
  if (!st) return problem('狀態要是 active 或 retired')
  const nameEn = nameEnOf(b?.nameEn)
  if (isProblem(nameEn)) return nameEn
  return { name, sortOrder, state: st, nameEn }
}

// ---------------------------------------------------------------- PostgreSQL

const iso = (v: unknown) => (v instanceof Date ? v.toISOString() : v == null ? null : String(v))

/** 資料庫錯誤 → AttrError。觸發器與函式的訊息是寫給人看的，原樣轉出 */
export function toAttrError(e: unknown, writeStatus: 400 | 422): unknown {
  if (e instanceof AttrError) return e
  const err = e as { code?: string; message?: string; constraint?: string }
  if (err?.code === 'P0001' && err.message?.includes('已被其他人修改')) return new AttrError(err.message, 409)
  if (err?.code === '23505') return new AttrError(err.constraint?.includes('name') ? '同一個代碼表已經有這個名稱的選項' : '代碼已經有了', 409)
  if ((err?.code === '23514' || err?.code === 'P0001' || err?.code === '23503') && err.message) return new AttrError(err.message, writeStatus)
  if (err?.code === 'P0002') return new AttrError(err.message ?? '找不到', 404)
  if (err?.code === '22P02' || err?.code === '22003') return new AttrError(`格式不正確：${err.message}`, 400)
  if (err?.code === '40P01' || err?.code === '40001') return new AttrError('同時有人在改相關的資料，請重新載入後再試', 409)
  return e
}

export class PgAttrRepo implements AttrRepo {
  constructor(private readonly pool: pg.Pool) {}

  /** 以操作者身分在一個交易內執行（異動紀錄記下是誰、為什麼改） */
  private async tx<T>(actor: string, reason: string, writeStatus: 400 | 422, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      await c.query(`SELECT core.set_actor($1), set_config('fgis.reason', $2, true)`, [actor, reason])   // 0120
      const r = await fn(c)
      await c.query('COMMIT')
      return r
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      throw toAttrError(e, writeStatus)
    } finally {
      c.release()
    }
  }

  private async read<T>(sql: string, args: unknown[], sens?: SensScope): Promise<T> {
    try {
      return (await scopedQuery(this.pool, sens, sql, args)).rows[0]?.j as T
    } catch (e) {
      throw toAttrError(e, 400)
    }
  }

  async featureAttrs(id: number, scope: 'public' | 'edit', sens?: SensScope, actor?: string): Promise<ClassAttrs[] | null> {
    if (scope === 'edit') {
      try {
        return ((await readAs(this.pool, actor, 'SELECT edit.feature_attrs($1) AS j', [id])).rows[0]?.j as ClassAttrs[] | null) ?? null
      } catch (e) {
        throw toAttrError(e, 400)
      }
    }
    return (await this.read<ClassAttrs[] | null>('SELECT api.feature_attrs($1) AS j', [id], sens)) ?? null
  }

  async typeAttrDefs(type: string, sens?: SensScope): Promise<AttrDef[]> {
    return (await this.read<AttrDef[]>(`SELECT api.type_attr_defs($1) AS j`, [type], sens)) ?? []
  }

  async patch(actor: string, id: number, type: string, values: Record<string, AttrValue>, expected: Record<string, AttrValue>) {
    // 0137：圖徵的修改走編輯交易（審查流程打開時記成待審的操作）；後台的欄位定義照舊直接寫
    return editTx(this.pool, actor, async (c) =>
      (await c.query(`SELECT edit.patch_class_attrs($1, $2, $3::jsonb, $4::jsonb) AS j`, [id, type, JSON.stringify(values), JSON.stringify(expected)])).rows[0].j,
      { reason: '編輯：修改屬性', toError: (e) => toAttrError(e, 422) })
  }

  async adminDefs(type: string): Promise<AdminAttrDef[]> {
    const rows = (await this.read<Record<string, unknown>[]>(`SELECT admin.attr_defs($1) AS j`, [type])) ?? []
    return rows.map((r) => ({ ...r, updatedAt: iso(r.updatedAt)!, nValues: Number(r.nValues), nKept: Number(r.nKept) }) as AdminAttrDef)
  }

  async addDef(actor: string, type: string, d: NewAttrDef): Promise<number> {
    return this.tx(actor, '後台：新增屬性欄位', 400, async (c) =>
      Number((await c.query(`SELECT admin.add_attr_def($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12) AS id`,
        [type, d.code, d.name, d.dataType, d.codeList, d.required, d.unit, d.minValue, d.maxValue, d.maxLength, d.note, d.nameEn ?? null])).rows[0].id))
  }

  async setDef(actor: string, id: number, d: AttrDefPatch): Promise<void> {
    await this.tx(actor, '後台：修改屬性欄位', 400, (c) =>
      c.query(`SELECT admin.set_attr_def($1, $2, $3, $4, $5, $6, $7, $8, $9)`,
        [id, d.name, d.required, d.unit, d.minValue, d.maxValue, d.maxLength, d.note, nameEnArg(d.nameEn)]))
  }

  async setDefOrder(actor: string, type: string, ids: number[]): Promise<void> {
    await this.tx(actor, '後台：屬性欄位排序', 400, (c) => c.query(`SELECT admin.set_attr_def_order($1, $2::integer[])`, [type, ids]))
  }

  async setDefState(actor: string, id: number, st: 'active' | 'retired'): Promise<void> {
    await this.tx(actor, st === 'retired' ? '後台：停用屬性欄位' : '後台：恢復屬性欄位', 400, (c) => c.query(`SELECT admin.set_attr_def_state($1, $2)`, [id, st]))
  }

  async deleteDef(actor: string, id: number): Promise<void> {
    await this.tx(actor, '後台：刪除屬性欄位', 400, (c) => c.query(`SELECT admin.delete_attr_def($1)`, [id]))
  }

  async missing(id: number, limit: number, offset: number) {
    try {
      const { rows } = await this.pool.query(`SELECT * FROM admin.attr_missing($1, $2, $3)`, [id, limit, offset])
      return {
        items: rows.map((r) => ({ featureId: Number(r.feature_id), name: r.name, typeCode: r.type_code, typeName: r.type_name, townName: r.town_name })),
        total: rows.length ? Number(rows[0].total) : 0,
      }
    } catch (e) {
      throw toAttrError(e, 400)
    }
  }

  async codeLists(): Promise<CodeList[]> {
    const rows = (await this.read<Record<string, unknown>[]>(`SELECT admin.code_lists() AS j`, [])) ?? []
    return rows.map((r) => ({ ...r, updatedAt: iso(r.updatedAt)! }) as CodeList)
  }

  async addCodeList(actor: string, code: string, name: string, note: string | null, nameEn?: string | null): Promise<void> {
    await this.tx(actor, '後台：新增代碼表', 400, (c) => c.query(`SELECT admin.add_code_list($1, $2, $3, $4)`, [code, name, note, nameEn ?? null]))
  }

  async setCodeList(actor: string, code: string, name: string, note: string | null, st: 'active' | 'retired', nameEn?: string | null): Promise<void> {
    await this.tx(actor, '後台：修改代碼表', 400, (c) =>
      c.query(`SELECT admin.set_code_list($1, $2, $3, $4, $5)`, [code, name, note, st, nameEnArg(nameEn)]))
  }

  async deleteCodeList(actor: string, code: string): Promise<void> {
    await this.tx(actor, '後台：刪除代碼表', 400, (c) => c.query(`SELECT admin.delete_code_list($1)`, [code]))
  }

  async setCodeItem(actor: string, list: string, code: string, name: string, sortOrder: number | null, st: 'active' | 'retired',
    nameEn?: string | null): Promise<void> {
    await this.tx(actor, '後台：代碼表選項', 400, (c) =>
      c.query(`SELECT admin.set_code_item($1, $2, $3, $4, $5, $6)`, [list, code, name, sortOrder, st, nameEnArg(nameEn)]))
  }

  async deleteCodeItem(actor: string, list: string, code: string): Promise<void> {
    await this.tx(actor, '後台：刪除代碼表選項', 400, (c) => c.query(`SELECT admin.delete_code_item($1, $2)`, [list, code]))
  }
}
