// 向量檔屬性編輯的工作檔存在這台瀏覽器（方案 A；決策紀錄第 43 條）：IndexedDB，系統不留存。
// 一個臨時圖層一筆，鍵是「檔案的 SHA-256｜讀入的文字編碼｜圖層名稱」：同一個檔用另一種編碼讀，文字值不同，不能接回。
// 讀寫失敗（私密瀏覽、空間滿了、瀏覽器擋）只回 null／false，不讓編輯中斷；畫面上照實說「沒有存到」。
import type { WorkDiff } from './vectorWork'

export type WorkRecord = WorkDiff & {
  key: string
  fileName: string
  /** 臨時圖層的標題（檔名 › 圖層名） */
  title: string
  /** 最後存的時間（ISO） */
  savedAt: string
  /** 圖層的筆數（重新讀入時筆數不同就不接回） */
  count: number
}
/** 重新讀入時「接著上次的編輯」對話窗的一列：哪個臨時圖層、上次存的時間、改過幾格、新增幾個欄位、形狀改了幾筆（V2：改過、新增、刪除） */
export type RestoreItem = { tempId: string; title: string; savedAt: string; cells: number; added: number; shapes: number }
export type WorkSummary = Pick<WorkRecord, 'key' | 'fileName' | 'title' | 'savedAt'> & { cells: number; fields: number; bytes: number }

const DB = 'fgis-vector-work'
const STORE = 'work'

export const workKey = (sha256: string, encoding: string, layerName: string) => `${sha256}|${encoding}|${layerName}`

let dbp: Promise<IDBDatabase> | null = null
function db(): Promise<IDBDatabase> {
  if (dbp) return dbp
  dbp = new Promise<IDBDatabase>((resolve, reject) => {
    const req = indexedDB.open(DB, 1)
    req.onupgradeneeded = () => req.result.createObjectStore(STORE, { keyPath: 'key' })
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  }).catch((e) => {
    dbp = null
    throw e
  })
  return dbp
}

function run<T>(mode: IDBTransactionMode, fn: (s: IDBObjectStore) => IDBRequest<T>): Promise<T> {
  return db().then((d) => new Promise<T>((resolve, reject) => {
    const tx = d.transaction(STORE, mode)
    const req = fn(tx.objectStore(STORE))
    tx.oncomplete = () => resolve(req.result)
    tx.onerror = () => reject(tx.error)
    tx.onabort = () => reject(tx.error)
  }))
}

export async function loadWork(key: string): Promise<WorkRecord | null> {
  try {
    return ((await run('readonly', (s) => s.get(key))) as WorkRecord | undefined) ?? null
  } catch {
    return null
  }
}

export async function saveWork(rec: WorkRecord): Promise<boolean> {
  try {
    await run('readwrite', (s) => s.put(rec))
    return true
  } catch {
    return false
  }
}

export async function deleteWork(key: string): Promise<boolean> {
  try {
    await run('readwrite', (s) => s.delete(key))
    return true
  } catch {
    return false
  }
}

/** 存著的工作檔（新的在前）；bytes 是內容的大約大小（JSON 字數） */
export async function listWorks(): Promise<WorkSummary[] | null> {
  try {
    const all = (await run('readonly', (s) => s.getAll())) as WorkRecord[]
    return all.map((r) => ({
      key: r.key, fileName: r.fileName, title: r.title, savedAt: r.savedAt, cells: r.cells.length, fields: r.fields.length,
      bytes: JSON.stringify(r).length,
    })).sort((a, b) => b.savedAt.localeCompare(a.savedAt))
  } catch {
    return null
  }
}
