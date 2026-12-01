// 分類屬性欄位（決策紀錄第 20 條；migration 0043）：查詢面板顯示、編輯表單的值轉換、找出改了哪些欄位。
// 欄位由後台動態增減，值存在每一條分類路徑上（鍵是欄位編號）。檢查的唯一真相在資料庫；這裡的檢查只讓錯誤早一點出現。
import { codeItemName, dbName, serverText, t, typePathNames } from '@/shared/i18n'
export type AttrValue = string | number | boolean | null
export type DataType = 'text' | 'number' | 'integer' | 'date' | 'bool' | 'code'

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
export type AttrField = AttrDef & { value: AttrValue; label: string | null }
export type ClassAttrs = { typeCode: string; typeName: string; isPrimary: boolean; path: string[]; fields: AttrField[] }

export const DATA_TYPE_NAMES: Record<DataType, string> = {
  text: t('attrs.text'), number: t('attrs.number'), integer: t('attrs.integer'), date: t('attrs.date'), bool: t('attrs.yesNo'), code: t('attrs.codeList'),
}

const has = (v: AttrValue | undefined) => v !== null && v !== undefined && v !== ''

/** 英文介面：欄位名稱、所屬分類、代碼表選項換成英文（0109；沒有英文的照中文）。API 讀進來時換一次 */
export function localizeDef<D extends AttrDef>(d: D): D {
  return {
    ...d,
    name: dbName('attrs', d.id, d.name),
    ownerName: dbName('types', d.ownerCode, d.ownerName),
    items: d.items ? d.items.map((i) => ({ ...i, name: codeItemName(d.codeList, i.code, i.name) ?? i.name })) : d.items,
  }
}
/** 英文介面：圖徵各分類路徑的名稱、欄位、代碼型的值（選項名稱）換成英文 */
export function localizeClasses(cs: ClassAttrs[]): ClassAttrs[] {
  return cs.map((c) => ({
    ...c,
    typeName: dbName('types', c.typeCode, c.typeName),
    path: typePathNames(c.typeCode, c.path),
    fields: c.fields.map((f) => ({
      ...localizeDef(f),
      label: f.dataType === 'code' && has(f.value) ? codeItemName(f.codeList, String(f.value), f.label) : f.label,
    })),
  }))
}

/** 查詢面板的顯示：是否→是／否、代碼→名稱（選項停用或刪掉時顯示代碼）、數字加單位；沒填回 null（不是「—」，讓畫面決定） */
export function displayValue(f: AttrField): string | null {
  if (!has(f.value)) return null
  if (f.dataType === 'bool') return f.value ? t('common.yes') : t('common.no')
  if (f.dataType === 'code') return f.label ?? t('attrs.retiredOption', { value: String(f.value) })
  if ((f.dataType === 'number' || f.dataType === 'integer') && f.unit) return `${f.value} ${f.unit}`
  return String(f.value)
}

/** 查詢面板：有填的欄位依所屬分類分段（上層在前），沒填的欄位數另外算 */
export function filledGroups(c: ClassAttrs): { owner: string; rows: [string, string][] }[] {
  const out: { owner: string; rows: [string, string][] }[] = []
  for (const f of c.fields) {
    const v = displayValue(f)
    if (v === null) continue
    const last = out[out.length - 1]
    if (last && last.owner === f.ownerName) last.rows.push([f.name, v])
    else out.push({ owner: f.ownerName, rows: [[f.name, v]] })
  }
  return out
}

/** 編輯表單的輸入值一律是字串（原生 input、select 的 value）：空字串＝沒填。是否用「是／否／未填」的選單（true／false／''） */
export function toInput(v: AttrValue): string {
  if (v === null || v === undefined) return ''
  if (typeof v === 'boolean') return v ? 'true' : 'false'
  return String(v)
}

/** 表單字串 → 要存的值；格式不對回錯誤說明。0、false 是有效的值，不能當成沒填（CLAUDE.md 第二節） */
export function fromInput(d: AttrDef, s: string): { value: AttrValue } | { error: string } {
  const tx = s.trim()
  if (tx === '') return { value: null }
  switch (d.dataType) {
    case 'text':
      if (tx.length > (d.maxLength ?? 500)) return { error: t('attrs.canMostCharacters', { d: d.name, maxLength: d.maxLength ?? 500 }) }
      return { value: tx }
    case 'number':
    case 'integer': {
      const n = Number(tx)
      if (!Number.isFinite(n)) return { error: t('attrs.mustNumber', { d: d.name }) }
      if (d.dataType === 'integer' && !Number.isInteger(n)) return { error: t('attrs.mustInteger', { d: d.name }) }
      if (d.minValue !== null && n < d.minValue) return { error: t('attrs.cannotLessThan', { d: d.name, minValue: d.minValue }) }
      if (d.maxValue !== null && n > d.maxValue) return { error: t('attrs.cannotMoreThan', { d: d.name, maxValue: d.maxValue }) }
      return { value: n }
    }
    case 'date':
      if (!/^\d{4}-\d{2}-\d{2}$/.test(tx) || Number.isNaN(Date.parse(`${tx}T00:00:00Z`)) || new Date(`${tx}T00:00:00Z`).toISOString().slice(0, 10) !== tx) {
        return { error: t('attrs.mustDateYyyyMmDd', { d: d.name }) }
      }
      return { value: tx }
    case 'bool':
      if (tx !== 'true' && tx !== 'false') return { error: t('attrs.mustYesNo', { d: d.name }) }
      return { value: tx === 'true' }
    case 'code':
      return { value: tx }
  }
}

export type AttrForm = Record<string, Record<string, string>>

/** 載入的屬性 → 表單（每條分類路徑一份，鍵是欄位編號） */
export function formFromClasses(classes: ClassAttrs[]): AttrForm {
  const out: AttrForm = {}
  for (const c of classes) out[c.typeCode] = Object.fromEntries(c.fields.map((f) => [String(f.id), toInput(f.value)]))
  return out
}

export type AttrPatch = { typeCode: string; values: Record<string, AttrValue>; expected: Record<string, AttrValue> }

/**
 * 表單與載入時的值比較，只送改了的欄位；expected 是載入時看到的值（別人在這之間改過，資料庫就整批不寫）。
 * 有任何一個欄位格式不對就回 errors，整批都不送。
 */
export function patchesFrom(classes: ClassAttrs[], form: AttrForm): { patches: AttrPatch[]; errors: string[] } {
  const patches: AttrPatch[] = []
  const errors: string[] = []
  for (const c of classes) {
    const values: Record<string, AttrValue> = {}
    const expected: Record<string, AttrValue> = {}
    for (const f of c.fields) {
      const k = String(f.id)
      const r = fromInput(f, form[c.typeCode]?.[k] ?? '')
      if ('error' in r) {
        errors.push(r.error)
        continue
      }
      const before = has(f.value) ? f.value : null
      if (r.value !== before) {
        values[k] = r.value
        expected[k] = before
      }
    }
    if (Object.keys(values).length) patches.push({ typeCode: c.typeCode, values, expected })
  }
  return { patches, errors }
}

/** 必填沒填的欄位名稱（先只標示、不擋：使用者 2026-10-18） */
export function missingRequired(classes: ClassAttrs[], form: AttrForm): string[] {
  return classes.flatMap((c) => c.fields.filter((f) => f.required && (form[c.typeCode]?.[String(f.id)] ?? '').trim() === '').map((f) => f.name))
}

/** 查詢面板：某圖徵的分類屬性（檢視者以上；地圖上看不到的回 null） */
export async function queryAttrs(id: number, f: typeof fetch = (...a) => fetch(...a)): Promise<ClassAttrs[] | null> {
  const res = await f(`/api/features/${id}/attrs`, { credentials: 'same-origin', cache: 'no-store' })
  if (res.status === 404) return null
  if (!res.ok) {
    let message = t('attrs.queryFailed', { status: res.status })
    try {
      message = serverText(((await res.json()) as { message?: string }).message ?? message)
    } catch {
      // 不是 JSON
    }
    throw new Error(message)
  }
  return localizeClasses(((await res.json()) as { classes: ClassAttrs[] }).classes)
}
