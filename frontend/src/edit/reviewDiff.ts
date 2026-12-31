// 審查流程 R3（決策紀錄第 49 條第 7 節）：一批動到的圖徵「正式資料 → 重做這一批之後」的差異。
// 後端 /api/edit/review/:id/diff 給前後兩份原始資料（同一個交易讀 → 重做 → 讀 → 退回），比對只在這裡：
// 編輯者的草稿疊圖與審查者的前後對照用同一套。
import type { AttrValue } from '@/shared/attrs'
import { t } from '@/shared/i18n'
import type { Geometry, ReviewFeatureDiff, ReviewFeatureState } from '@/shared/edit/api'

/** added＝這一批新增；ended＝這一批讓它結束（歇業、刪除）；merged＝併進別筆（接合、合併面）；removed＝重做之後讀不到（其他原因）；modified；same＝前後一樣（只動到關係等這裡沒比的） */
export type DiffKind = 'added' | 'ended' | 'merged' | 'removed' | 'modified' | 'same'

/** 基本資料要比的欄位（通用編輯的表單欄位，0064、0082、0107） */
export const FIELD_KEYS = ['name', 'shortName', 'nameEn', 'typeCode', 'extraTypes', 'status', 'existFrom', 'existFromPrec', 'existTo', 'existToPrec', 'locatedIn', 'shapeZoom'] as const
export type FieldKey = (typeof FIELD_KEYS)[number]

export type FieldChange = { key: FieldKey; before: unknown; after: unknown }
export type AttrChange = { key: string; typeName: string; name: string; before: AttrValue; after: AttrValue }
export type ShapeChange = { id: number; role: string; change: 'added' | 'removed' | 'changed'; before: Geometry | null; after: Geometry | null }

/** 空陣列、空字串與沒有值算同一個（新增的一筆不列「次要分類 —」）；0、false 不是沒有值 */
const norm = (v: unknown) => (v === undefined || v === '' || (Array.isArray(v) && !v.length) ? null : v)
const same = (a: unknown, b: unknown) => JSON.stringify(norm(a)) === JSON.stringify(norm(b))
const props = (s: ReviewFeatureState) => (s?.feature.properties ?? null) as Record<string, unknown> | null
const isActive = (s: ReviewFeatureState) => props(s)?.status === 'active'

export function fieldChanges(d: ReviewFeatureDiff): FieldChange[] {
  const b = props(d.before)
  const a = props(d.after)
  if (!a) return []
  return FIELD_KEYS.filter((k) => !same(b?.[k], a[k])).map((key) => ({ key, before: b?.[key] ?? null, after: a[key] ?? null }))
}

/** 分類屬性：鍵是「分類代碼:欄位編號」；顯示值有代碼表文字的用文字 */
function attrMap(s: ReviewFeatureState): Map<string, { typeName: string; name: string; value: AttrValue }> {
  const m = new Map<string, { typeName: string; name: string; value: AttrValue }>()
  for (const c of s?.attrs ?? []) {
    for (const f of c.fields) m.set(`${c.typeCode}:${f.id}`, { typeName: c.typeName, name: f.name, value: f.label ?? f.value })
  }
  return m
}

export function attrChanges(d: ReviewFeatureDiff): AttrChange[] {
  const b = attrMap(d.before)
  const a = attrMap(d.after)
  const out: AttrChange[] = []
  for (const key of new Set([...b.keys(), ...a.keys()])) {
    const x = b.get(key)
    const y = a.get(key)
    const bv = x?.value ?? null
    const av = y?.value ?? null
    if (same(bv, av)) continue
    const info = y ?? x!
    out.push({ key, typeName: info.typeName, name: info.name, before: bv, after: av })
  }
  return out.sort((p, q) => p.key.localeCompare(q.key))
}

/** 形狀：依形狀編號配對；幾何、角色、單線標記有變就算 changed */
export function shapeChanges(d: ReviewFeatureDiff): ShapeChange[] {
  const b = new Map((d.before?.shapes ?? []).map((s) => [s.id, s]))
  const a = new Map((d.after?.shapes ?? []).map((s) => [s.id, s]))
  const out: ShapeChange[] = []
  for (const id of [...new Set([...b.keys(), ...a.keys()])].sort((x, y) => x - y)) {
    const x = b.get(id)
    const y = a.get(id)
    const role = String((y ?? x)!.properties.role ?? '')
    if (!x) out.push({ id, role, change: 'added', before: null, after: y!.geometry as Geometry })
    else if (!y) out.push({ id, role, change: 'removed', before: x.geometry as Geometry, after: null })
    else if (!same(x.geometry, y.geometry) || x.properties.role !== y.properties.role || x.properties.asShape !== y.properties.asShape) {
      out.push({ id, role, change: 'changed', before: x.geometry as Geometry, after: y.geometry as Geometry })
    }
  }
  return out
}

export function diffKind(d: ReviewFeatureDiff): DiffKind {
  if (!d.before && d.after) return 'added'
  if (!d.after) return d.mergedInto ? 'merged' : 'removed'
  if (isActive(d.before) && !isActive(d.after)) return 'ended'
  return fieldChanges(d).length || attrChanges(d).length || shapeChanges(d).length ? 'modified' : 'same'
}

/** 疊圖：before＝正式資料裡有變的形狀（淡化、虛線）；其他是草稿的形狀，依這一筆的變化種類上色 */
export type OverlayMode = 'before' | 'added' | 'modified' | 'ended'
export type OverlayItem = { featureId: number; shapeId: number; mode: OverlayMode; geometry: Geometry }

export function overlayItems(diffs: ReviewFeatureDiff[]): OverlayItem[] {
  const out: OverlayItem[] = []
  for (const d of diffs) {
    const kind = diffKind(d)
    if (kind === 'same') continue
    const changed = new Map(shapeChanges(d).map((c) => [c.id, c]))
    for (const s of d.before?.shapes ?? []) {
      // 正式資料：整筆結束，或這個形狀改了、拿掉了（已合併、讀不到的每個形狀都算拿掉） → 畫舊的位置
      if (s.geometry && (kind === 'ended' || changed.has(s.id))) {
        out.push({ featureId: d.id, shapeId: s.id, mode: kind === 'modified' ? 'before' : 'ended', geometry: s.geometry as Geometry })
      }
    }
    if (kind === 'ended') continue
    for (const s of d.after?.shapes ?? []) {
      if (!s.geometry) continue
      // 修改：只畫有變的形狀與屬性有變時的全部形狀（讓審查者看得到是哪一筆）
      if (kind === 'modified' && !changed.has(s.id) && shapeChanges(d).length) continue
      out.push({ featureId: d.id, shapeId: s.id, mode: kind === 'added' ? 'added' : 'modified', geometry: s.geometry as Geometry })
    }
  }
  return out
}

/** 一批的統計：新增、修改、結束各幾筆（same 不算） */
export function diffSummary(diffs: ReviewFeatureDiff[]): Record<Exclude<DiffKind, 'same'>, number> {
  const n = { added: 0, ended: 0, merged: 0, removed: 0, modified: 0 }
  for (const d of diffs) {
    const k = diffKind(d)
    if (k !== 'same') n[k]++
  }
  return n
}

/** 後端記下的操作名稱（opLabel：「INSERT edit.feature」「edit.shape_cut」）→ 給人看的 */
export function opLabelText(label: string): string {
  // 匯入相關的操作（0139）：資料庫記代碼與數量，這裡依語言顯示
  const im = /^import_(run|undo|resolve_take|resolve_keep)(?::(\d+))?$/.exec(label)
  if (im) {
    const n = Number(im[2] ?? 0)
    if (im[1] === 'run') return t('edit.review.op.importRun', { n })
    if (im[1] === 'undo') return t('edit.review.op.importUndo')
    return t(im[1] === 'resolve_take' ? 'edit.review.op.importTake' : 'edit.review.op.importKeep', { n })
  }
  const m = /^(INSERT|UPDATE|DELETE) edit\.(\w+)$/.exec(label)
  if (m) {
    const what = m[2] === 'feature' ? 'feature' : m[2] === 'shape' ? 'shape' : 'other'
    const key = `${m[1].toLowerCase()}_${what}`
    const texts: Record<string, string> = {
      insert_feature: t('edit.review.op.insertFeature'), update_feature: t('edit.review.op.updateFeature'), delete_feature: t('edit.review.op.deleteFeature'),
      insert_shape: t('edit.review.op.insertShape'), update_shape: t('edit.review.op.updateShape'), delete_shape: t('edit.review.op.deleteShape'),
    }
    return texts[key] ?? t('edit.review.op.other', { name: `${m[1]} ${m[2]}` })
  }
  const fn = label.replace(/^edit\./, '')
  // 新增會寫入的 edit 函式要加在這裡（reviewDiff.test.ts 掃後端原始碼，沒有名稱會變紅）
  const fns: Record<string, string> = {
    set_group: t('edit.review.op.setGroup'),
    mark_duplicate: t('edit.review.op.markDuplicate'),
    unmark_duplicate: t('edit.review.op.unmarkDuplicate'),
    close_with_parts: t('edit.review.op.closeWithParts'),
    shape_cut: t('edit.review.op.cut'),
    shape_join: t('edit.review.op.join'),
    shape_merge_area: t('edit.review.op.mergeArea'),
    shape_collect: t('edit.review.op.collect'),
    shape_split: t('edit.review.op.split'),
    cut_junction: t('edit.review.op.cutJunction'),
    patch_class_attrs: t('edit.review.op.patchAttrs'),
    set_feature_sensitive: t('edit.review.op.setSensitive'),
    remove_shape: t('edit.review.op.deleteShape'),
  }
  return fns[fn] ?? t('edit.review.op.other', { name: fn })
}

/** 幾何的外框 [西, 南, 東, 北]；沒有坐標回 null */
export function geomBbox(geoms: Geometry[]): [number, number, number, number] | null {
  let w = Infinity
  let s = Infinity
  let e = -Infinity
  let n = -Infinity
  const walk = (c: unknown): void => {
    if (!Array.isArray(c)) return
    if (typeof c[0] === 'number') {
      const [x, y] = c as number[]
      w = Math.min(w, x); e = Math.max(e, x); s = Math.min(s, y); n = Math.max(n, y)
      return
    }
    for (const x of c) walk(x)
  }
  for (const g of geoms) walk(g.coordinates)
  return w === Infinity ? null : [w, s, e, n]
}

/** 差異表的值：沒有值顯示「—」、陣列以分隔符號接起來、是非用是／否 */
export function valueText(v: unknown): string {
  if (v === null || v === undefined || v === '' || (Array.isArray(v) && !v.length)) return '—'
  if (Array.isArray(v)) return v.map(String).join(t('common.listSep'))
  if (typeof v === 'boolean') return v ? t('common.yes') : t('common.no')
  return String(v)
}
