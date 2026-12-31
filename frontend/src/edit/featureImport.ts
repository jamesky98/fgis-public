// 臨時圖層整批匯入成系統圖徵（0135；決策紀錄第 48 條第 3～5 節）：對應設定 → 每一筆要送的資料。
// 分類、形狀、狀態、重複、能不能撤銷的規則都在資料庫（edit.import_*）；這裡只把檔案的值換成資料庫收的形狀，
// 換不了的（沒有分類、日期看不懂、代碼對不到）在送出前就標出來，原因和資料庫擋下的一起列。
import { t } from '@/shared/i18n'
import type { AttrDef } from '@/shared/attrs'
import type { Pt } from './georef'
import { exportLayerOf } from './vectorExport'
import type { Value, Work } from './vectorWork'

/** 一段最多送幾筆（後端 MAX_ROWS） */
export const CHUNK = 500
/** 一批最多幾筆（資料庫 core.import_batch.n_rows） */
export const MAX_BATCH = 50000

/** 欄位：臨時圖層的欄位代號（Work 的 key）；null＝不對應 */
export type FieldRef = string | null
export type ImportMapping = {
  /** one＝整個圖層一個分類；field＝依某個欄位的值各自對應 */
  typeMode: 'one' | 'field'
  type: string
  typeField: FieldRef
  /** 欄位的值 → 分類代碼（空字串＝這個值的不匯入） */
  typeMap: Record<string, string>
  name: FieldRef
  nameEn: FieldRef
  existFrom: FieldRef
  ext: FieldRef
  /** 外部識別碼的種類（例如 OSM、檔名） */
  scheme: string
  /** 分類屬性：欄位編號 → 檔案的欄位（只有整個圖層一個分類時） */
  attrs: Record<string, FieldRef>
}

export type ImportRow = {
  row: number
  type: string
  name?: string | null
  name_en?: string | null
  exist_from?: string | null
  exist_from_prec?: 'Y' | 'M' | 'D' | null
  attrs?: Record<string, string | number | boolean>
  ext?: string | null
  g: { type: string; coordinates: unknown }
}
/** 送出前就換不了的一筆（plane 是臨時圖層的列號） */
export type Skipped = { plane: number; reason: string }

export function emptyMapping(): ImportMapping {
  return { typeMode: 'one', type: '', typeField: null, typeMap: {}, name: null, nameEn: null, existFrom: null, ext: null, scheme: '', attrs: {} }
}

const text = (v: Value | undefined): string => (v === null || v === undefined ? '' : String(v).trim())

/** 日期：2020、2020-05、2020-05-03、2020/5/3、20200503 → 資料庫的日期與精度；空白回 null，看不懂回 error */
export function parseDate(v: Value | undefined): { date: string; prec: 'Y' | 'M' | 'D' } | null | { error: string } {
  const s = text(v)
  if (!s) return null
  let m = /^(\d{4})$/.exec(s)
  if (m) return { date: `${m[1]}-01-01`, prec: 'Y' }
  m = /^(\d{4})[-/.](\d{1,2})$/.exec(s)
  if (m && +m[2] >= 1 && +m[2] <= 12) return { date: `${m[1]}-${m[2].padStart(2, '0')}-01`, prec: 'M' }
  m = /^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$/.exec(s) ?? /^(\d{4})(\d{2})(\d{2})$/.exec(s)
  if (m) {
    const d = new Date(Date.UTC(+m[1], +m[2] - 1, +m[3]))
    if (d.getUTCFullYear() === +m[1] && d.getUTCMonth() === +m[2] - 1 && d.getUTCDate() === +m[3]) {
      return { date: `${m[1]}-${m[2].padStart(2, '0')}-${m[3].padStart(2, '0')}`, prec: 'D' }
    }
  }
  return { error: t('edit.fimport.badDate', { value: s }) }
}

const YES = new Set(['1', 'y', 'yes', 't', 'true', '是', '有', 'v'])
const NO = new Set(['0', 'n', 'no', 'f', 'false', '否', '無', '沒有'])

/** 檔案的值 → 屬性欄位收的值；空白回 null（不送），換不了回 error。範圍、必填由資料庫檢查 */
export function attrValue(def: AttrDef, v: Value | undefined): string | number | boolean | null | { error: string } {
  if (v === null || v === undefined || (typeof v === 'string' && v.trim() === '')) return null
  const bad = () => ({ error: t('edit.fimport.badAttr', { field: def.name, value: String(v) }) })
  switch (def.dataType) {
    case 'number':
    case 'integer': {
      const n = typeof v === 'number' ? v : Number(String(v).trim().replace(/,/g, ''))
      if (!Number.isFinite(n) || (def.dataType === 'integer' && !Number.isInteger(n))) return bad()
      return n
    }
    case 'bool': {
      if (typeof v === 'boolean') return v
      const s = String(v).trim().toLowerCase()
      return YES.has(s) ? true : NO.has(s) ? false : bad()
    }
    case 'date': {
      const d = parseDate(v)
      return d && 'date' in d && d.prec === 'D' ? d.date : bad()
    }
    case 'code': {
      const s = String(v).trim()
      const hit = def.items?.find((i) => i.code === s) ?? def.items?.find((i) => i.name === s)
      return hit ? hit.code : bad()
    }
    default:
      return String(v).trim()
  }
}

/** 依欄位對應分類時：這個欄位出現過的值（多的在前，最多 limit 個）與各有幾筆 */
export function distinctValues(work: Work, key: string, rows: number[], limit = 100): { value: string; n: number }[] {
  const m = new Map<string, number>()
  for (const r of rows) {
    const s = text(work.rows[r]?.[key])
    m.set(s, (m.get(s) ?? 0) + 1)
  }
  return [...m.entries()].map(([value, n]) => ({ value, n })).sort((a, b) => b.n - a.n || a.value.localeCompare(b.value)).slice(0, limit)
}

/**
 * 要送的資料：row 是這一批的序號（0 起，照 planeRows 的順序）；planeOf[row] 是臨時圖層的列號。
 * 幾何是圖層的平面坐標（srid；對位過的套用對位），由資料庫換成經緯度（長邊先加點）。
 */
export function buildRows(o: {
  mapping: ImportMapping; work: Work; plane: { features: unknown[] }; planeRows: number[]
  forward: ((p: Pt) => Pt) | null; srid: number; defs: AttrDef[]
}): { rows: ImportRow[]; planeOf: number[]; skipped: Skipped[] } {
  const { mapping: m, work } = o
  const layer = exportLayerOf({ name: '', work, plane: o.plane, rows: o.planeRows, located: true, forward: o.forward, srid: o.srid, outSrs: o.srid })
  // exportLayerOf 略過沒有幾何的列：先標出來，其他的照順序對上
  const withGeom = o.planeRows.filter((r) => !!(o.plane.features[r] as { geometry?: unknown } | undefined)?.geometry)
  const geomOf = new Map(withGeom.map((r, i) => [r, layer.features[i].g]))
  const rows: ImportRow[] = []
  const planeOf: number[] = []
  const skipped: Skipped[] = []
  /** 外部識別碼在這一批裡要唯一（資料庫的試算一筆一筆退回，看不到同一個檔裡的重複） */
  const extSeen = new Set<string>()
  for (const pr of o.planeRows) {
    const v = work.rows[pr] ?? {}
    const g = geomOf.get(pr) as ImportRow['g'] | undefined
    if (!g) {
      skipped.push({ plane: pr, reason: t('edit.fimport.noGeom') })
      continue
    }
    const type = m.typeMode === 'one' ? m.type : m.typeField ? (m.typeMap[text(v[m.typeField])] ?? '') : ''
    if (!type) {
      skipped.push({ plane: pr, reason: m.typeMode === 'field' && m.typeField ? t('edit.fimport.noTypeFor', { value: text(v[m.typeField]) || t('edit.fimport.blank') }) : t('edit.fimport.noType') })
      continue
    }
    const r: ImportRow = { row: rows.length, type, g }
    if (m.name) r.name = text(v[m.name]) || null
    if (m.nameEn) r.name_en = text(v[m.nameEn]) || null
    if (m.ext) r.ext = text(v[m.ext]) || null
    if (m.existFrom) {
      const d = parseDate(v[m.existFrom])
      if (d && 'error' in d) {
        skipped.push({ plane: pr, reason: d.error })
        continue
      }
      if (d) {
        r.exist_from = d.date
        r.exist_from_prec = d.prec
      }
    }
    if (m.typeMode === 'one') {
      const attrs: Record<string, string | number | boolean> = {}
      let err: string | null = null
      for (const def of o.defs) {
        const k = m.attrs[String(def.id)]
        if (!k) continue
        const x = attrValue(def, v[k])
        if (x !== null && typeof x === 'object') {
          err = x.error
          break
        }
        if (x !== null) attrs[String(def.id)] = x
      }
      if (err) {
        skipped.push({ plane: pr, reason: err })
        continue
      }
      if (Object.keys(attrs).length) r.attrs = attrs
    }
    if (r.ext) {
      if (extSeen.has(r.ext)) {
        skipped.push({ plane: pr, reason: t('edit.fimport.extDup', { value: r.ext }) })
        continue
      }
      extSeen.add(r.ext)
    }
    rows.push(r)
    planeOf.push(pr)
  }
  return { rows, planeOf, skipped }
}

/** 切段 */
export function chunks<T>(a: T[], n = CHUNK): T[][] {
  const out: T[][] = []
  for (let i = 0; i < a.length; i += n) out.push(a.slice(i, i + n))
  return out
}

/** 同一個原因有幾筆（多的在前） */
export function reasonCounts(reasons: string[]): { reason: string; n: number }[] {
  const m = new Map<string, number>()
  for (const r of reasons) m.set(r, (m.get(r) ?? 0) + 1)
  return [...m.entries()].map(([reason, n]) => ({ reason, n })).sort((a, b) => b.n - a.n)
}

/** 對應設定記在瀏覽器：同一組欄位名稱的檔下次直接套用（決策紀錄第 48 條第 3 節第 5 點） */
export function mappingKey(fieldNames: string[]): string {
  return 'fgis.importMapping:' + [...fieldNames].sort().join('|')
}
export function loadMapping(fieldNames: string[], store: Pick<Storage, 'getItem'> = localStorage): ImportMapping | null {
  try {
    const raw = store.getItem(mappingKey(fieldNames))
    if (!raw) return null
    const m = JSON.parse(raw) as Partial<ImportMapping>
    return { ...emptyMapping(), ...m, typeMap: { ...(m.typeMap ?? {}) }, attrs: { ...(m.attrs ?? {}) } }
  } catch {
    return null
  }
}
export function saveMapping(fieldNames: string[], m: ImportMapping, store: Pick<Storage, 'setItem'> = localStorage): void {
  try {
    store.setItem(mappingKey(fieldNames), JSON.stringify(m))
  } catch {
    /* 存不了（私密瀏覽）就算了 */
  }
}

// ---------------------------------------------------------------- 重新匯入（0136；決策紀錄第 48 條第 8 節）
/** 試算結果的摘要：新增、更新、沒有變動、有差異的筆數與差異的欄位數 */
export function checkSummary(results: { ok: boolean; action?: 'new' | 'update' | 'same'; conflicts?: number }[]) {
  const ok = results.filter((r) => r.ok)
  return {
    new: ok.filter((r) => (r.action ?? 'new') === 'new').length,
    update: ok.filter((r) => r.action === 'update').length,
    same: ok.filter((r) => r.action === 'same').length,
    conflictRows: ok.filter((r) => (r.conflicts ?? 0) > 0).length,
    conflicts: ok.reduce((s, r) => s + (r.conflicts ?? 0), 0),
  }
}

/** 這次要送的外部識別碼（去掉空白、重複）：找「新版沒有、系統裡還有的」 */
export function extsOf(rows: { ext?: string | null }[]): string[] {
  return [...new Set(rows.map((r) => (r.ext ?? '').trim()).filter((x) => !!x))]
}

/** 差異的值 → 顯示的文字。名稱、時間的值是 {欄位: 值}；分類、屬性是值本身 */
export function conflictValue(path: string, v: unknown, typeName: (code: string) => string): string {
  const blank = t('edit.fimport.blank')
  if (v === null || v === undefined) return blank
  if (path === 'type') return typeof v === 'string' ? typeName(v) : blank
  if (path === 'name' || path === 'name_en') {
    const x = (v as Record<string, unknown>)[path]
    return typeof x === 'string' && x ? x : blank
  }
  if (path === 'exist_from') {
    const o = v as { exist_from?: string | null; exist_from_prec?: string | null }
    if (!o.exist_from) return blank
    return o.exist_from_prec === 'Y' ? o.exist_from.slice(0, 4) : o.exist_from_prec === 'M' ? o.exist_from.slice(0, 7) : o.exist_from
  }
  return typeof v === 'object' ? JSON.stringify(v) : String(v)
}
