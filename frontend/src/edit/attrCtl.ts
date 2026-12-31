// 臨時圖層的屬性表（開發期程第 11 項 V1；決策紀錄第 43 條）：開著哪些表、目前的表、選取、改值與欄位、自動存到這台瀏覽器。
// 選取只有一份：TempLayer.selected（地圖的樣式也讀它），這裡改了就 layer.changed() 讓地圖重畫。
// 畫面靠 state.tick 知道內容變了（Work 是一般物件，不放進 Vue 的響應式）。
import { reactive } from 'vue'
import { diffToPlane } from './tempGeom'
import type { TempLayer } from './vectorImport'
import { fieldOf, inferFields, Work, type FieldDef, type GeomChange, type PlaneFeature, type Value, type WorkDiff } from './vectorWork'
import { deleteWork, saveWork, workKey } from './workStore'

/** 改了之後多久存（毫秒）：連續改只存最後一次 */
export const SAVE_DELAY_MS = 600

type Entry = { work: Work; key: string; timer: ReturnType<typeof setTimeout> | null }
export type SaveStatus = { at: string | null; ok: boolean | null }

/**
 * onGeom：幾何改了（改形狀、新增、刪除、復原）——列號是改到的那幾列，地圖照 plane 重畫它們（V2）
 */
export function createAttrCtl(o: {
  getTemp: (id: string) => TempLayer | undefined; save?: typeof saveWork; remove?: typeof deleteWork; now?: () => Date
  onGeom?: (id: string, rows: number[]) => void
}) {
  const save = o.save ?? saveWork
  const remove = o.remove ?? deleteWork
  const now = o.now ?? (() => new Date())
  const entries = new Map<string, Entry>()
  const state = reactive({
    /** 開著的表（臨時圖層 id，照打開的順序） */
    tabs: [] as string[],
    active: null as string | null,
    /** 收起（只剩分頁列） */
    collapsed: false,
    /** 內容、選取變了就加一 */
    tick: 0,
    /** 地圖上選了：表格捲到這一列（seq 讓同一列也能再觸發） */
    focus: null as { id: string; row: number; seq: number } | null,
    /** 每個表最後一次自動存的結果 */
    saved: {} as Record<string, SaveStatus>,
  })
  let focusSeq = 0

  /** 這個臨時圖層的工作資料（第一次用到才建） */
  function workOf(id: string): Work | null {
    const e = entries.get(id)
    if (e) return e.work
    const t = o.getTemp(id)
    if (!t) return null
    const props = t.plane.features.map((f) => ((f as { properties?: Record<string, unknown> | null }).properties ?? {}))
    const fields: FieldDef[] = t.fields.length ? t.fields.map(fieldOf) : inferFields(props)
    const work = new Work(fields, props, t.plane.features as PlaneFeature[])
    entries.set(id, { work, key: workKey(t.sha256, t.encoding, t.layerName), timer: null })
    return work
  }

  function open(id: string) {
    if (!workOf(id)) return
    if (!state.tabs.includes(id)) state.tabs.push(id)
    state.active = id
    state.collapsed = false
    state.tick++
  }

  /** 關掉一個表：選取一起清掉（表關著時地圖點選回到選系統的圖徵，留著亮顯會搞混） */
  function close(id: string) {
    state.tabs = state.tabs.filter((x) => x !== id)
    clearSelection(id)
    if (state.active === id) state.active = state.tabs.at(-1) ?? null
    state.tick++
  }

  /** 臨時圖層被移除：存好還沒存的、關表；存在瀏覽器的工作檔留著（重新讀入同一個檔可以接回） */
  function forget(id: string) {
    flush(id)
    entries.delete(id)
    state.tabs = state.tabs.filter((x) => x !== id)
    if (state.active === id) state.active = state.tabs.at(-1) ?? null
    delete state.saved[id]
    state.tick++
  }

  function changedSelection(t: TempLayer) {
    t.layer.changed()
    state.tick++
  }

  /** 改選取：set＝只選這些、add＝加選、toggle＝有的拿掉沒有的加、remove＝拿掉 */
  function select(id: string, rows: Iterable<number>, mode: 'set' | 'add' | 'toggle' | 'remove' = 'set', focus = false) {
    const t = o.getTemp(id)
    if (!t) return
    const list = [...rows]
    if (mode === 'set') t.selected.clear()
    for (const r of list) {
      if (mode === 'remove' || (mode === 'toggle' && t.selected.has(r))) t.selected.delete(r)
      else t.selected.add(r)
    }
    if (focus && list.length) state.focus = { id, row: list[0], seq: ++focusSeq }
    changedSelection(t)
  }

  /** 選到的列號（就是 TempLayer.selected 本身，唯讀用） */
  function selectionOf(id: string): ReadonlySet<number> | null {
    return o.getTemp(id)?.selected ?? null
  }

  function clearSelection(id: string) {
    const t = o.getTemp(id)
    if (!t || !t.selected.size) return
    t.selected.clear()
    changedSelection(t)
  }

  function afterChange(id: string) {
    state.tick++
    const e = entries.get(id)
    if (!e) return
    if (e.timer) clearTimeout(e.timer)
    e.timer = setTimeout(() => void persist(id), SAVE_DELAY_MS)
  }

  /** 存到這台瀏覽器：跟原檔一樣時刪掉存過的（不留沒用的工作檔） */
  async function persist(id: string) {
    const e = entries.get(id)
    const t = o.getTemp(id)
    if (!e || !t) return
    e.timer = null
    const at = now().toISOString()
    const ok = e.work.pristine()
      ? await remove(e.key)
      : await save({ ...e.work.diff(), srid: t.planeSrid, key: e.key, fileName: t.fileName, title: t.title, savedAt: at, count: e.work.origCount })
    state.saved[id] = { at: ok ? at : null, ok }
  }

  /** 還沒存的馬上存（移除圖層、離開頁面前） */
  function flush(id?: string) {
    for (const [k, e] of entries) {
      if (id && k !== id) continue
      if (e.timer) {
        clearTimeout(e.timer)
        void persist(k)
      }
    }
  }

  function edit(id: string, changes: { row: number; key: string; value: Value }[]): number {
    const w = workOf(id)
    const n = w ? w.setCells(changes) : 0
    if (n) afterChange(id)
    return n
  }
  function undo(id: string): boolean {
    const w = workOf(id)
    const ok = !!w?.undo()
    if (ok) {
      if (w!.lastUndoGeomRows.length) geomChanged(id, w!.lastUndoGeomRows)
      afterChange(id)
    }
    return ok
  }
  /** 幾何改了：選取拿掉刪除的、已經不存在的列，再通知地圖重畫 */
  function geomChanged(id: string, rows: number[]) {
    const t = o.getTemp(id)
    const w = entries.get(id)?.work
    if (t && w) {
      let gone = false
      for (const r of [...t.selected]) if (r >= w.count || w.isDeleted(r)) { t.selected.delete(r); gone = true }
      if (gone) t.layer.changed()
    }
    o.onGeom?.(id, rows)
  }
  /** 改幾何（V2）：一步復原；回新增的列號（沒改到回 null） */
  function changeGeom(id: string, c: GeomChange): number[] | null {
    const w = workOf(id)
    if (!w) return null
    const before = w.count
    const added = w.change(c)
    if (!added) return null
    const rows = [...new Set([...(c.geoms ?? []).map((x) => x.row), ...added, ...(c.del ?? []), ...(c.undel ?? [])])]
    geomChanged(id, rows.filter((r) => r < Math.max(before, w.count)))
    afterChange(id)
    return added
  }
  function addField(id: string, def: Omit<FieldDef, 'key'>) {
    const w = workOf(id)
    if (!w) return
    w.addField(def)
    afterChange(id)
  }
  function removeField(id: string, key: string) {
    workOf(id)?.removeField(key)
    afterChange(id)
  }
  function renameField(id: string, key: string, name: string) {
    workOf(id)?.renameField(key, name)
    afterChange(id)
  }
  function moveField(id: string, from: number, to: number) {
    workOf(id)?.moveField(from, to)
    afterChange(id)
  }

  /** 接回存過的差異（重新讀入同一個檔，使用者選「接著上次的編輯」） */
  function restore(id: string, d: WorkDiff, savedAt: string) {
    const w = workOf(id)
    if (!w) return
    w.applyDiff(diffToPlane(d, o.getTemp(id)?.planeSrid ?? null))
    if (d.geoms?.length || d.added || d.deleted?.length) o.onGeom?.(id, w.rows.map((_, i) => i))
    state.saved[id] = { at: savedAt, ok: true }
    state.tick++
  }

  return { state, workOf, open, close, forget, select, selectionOf, clearSelection, edit, undo, changeGeom, addField, removeField, renameField, moveField, restore, flush, persist }
}
export type AttrCtl = ReturnType<typeof createAttrCtl>
