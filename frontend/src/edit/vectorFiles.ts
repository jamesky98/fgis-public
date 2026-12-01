// 讀入向量檔對話窗的檔案配對與 Shapefile 打包（決策紀錄第 17 條 2026-10-20 補充；
// 2026-11-19 使用者決定照載入影像的對話窗：一次選齊、自動配對、選資料夾，Shapefile 不用先壓 zip）。
// 後端只收單一檔案（GDAL 讀 zip 用 /vsizip/），所以同一組 Shapefile 在瀏覽器打包成 zip 再送，後端不用改。
import { t } from '@/shared/i18n'
import { stemOf, type FileLike } from './refImage'

/** 與後端的 MAX_IMPORT_BYTES 相同（Shapefile 是一組的合計） */
export const MAX_BYTES = 30 * 1024 * 1024
/** 一個檔就是一份資料的格式（zip 是使用者自己壓好的 Shapefile） */
export const SINGLE_EXT = ['dgn', 'dxf', 'geojson', 'json', 'kml', 'kmz', 'zip']
/** Shapefile 的組成：.shp 是主檔，.shx、.dbf 必要，.prj（坐標系統）、.cpg（文字編碼）有就一起送 */
export const SHP_PARTS = ['shx', 'dbf', 'prj', 'cpg'] as const
export type ShpPart = (typeof SHP_PARTS)[number]
const SHP_REQUIRED: ShpPart[] = ['shx', 'dbf']
/** Shapefile 旁邊常見、但 GDAL 讀的時候用不到的檔（空間索引、詮釋資料）：列在「不載入」 */
const SHP_EXTRA = ['sbn', 'sbx', 'qix', 'fix', 'xml', 'qmd', 'atx', 'ain', 'aih', 'ixs', 'mxs']
export const VECTOR_ACCEPT = [...SINGLE_EXT, 'shp', ...SHP_PARTS].map((e) => `.${e}`).join(',')

const extOf = (name: string) => /\.([a-z0-9]+)$/i.exec(name)?.[1].toLowerCase() ?? ''
const mb = (n: number) => (n / 1024 / 1024).toFixed(1)

/** 大小的檢查（送出前就擋，不浪費上傳） */
function sizeError(size: number): string | null {
  if (size === 0) return t('edit.refImage.fileEmpty')
  if (size > MAX_BYTES) return t('edit.vector.fileTooLargeMbLimit', { mb: mb(size), MAX_BYTES: MAX_BYTES / 1024 / 1024 })
  return null
}

export type VectorGroup<F extends FileLike> =
  | { kind: 'single'; name: string; main: F; size: number; error: string | null }
  | { kind: 'shp'; name: string; main: F; parts: Partial<Record<ShpPart, F>>; size: number; error: string | null }
export type VectorPairing<F extends FileLike> = {
  /** 一份資料一列：單一檔，或一組 Shapefile（依名稱排序） */
  groups: VectorGroup<F>[]
  /** Shapefile 的附屬檔，但沒有同名的 .shp */
  leftovers: F[]
  ignored: { file: F; reason: string }[]
}

/** 放進來的檔 → 一份資料一列。同名的（不分大小寫）後放的取代先放的；Shapefile 依主檔名（不分大小寫）配成一組 */
export function groupVectorFiles<F extends FileLike>(files: F[]): VectorPairing<F> {
  const byName = new Map<string, F>()
  for (const f of files) byName.set(f.name.toLowerCase(), f)
  const all = [...byName.values()].sort((a, b) => a.name.localeCompare(b.name))

  const groups: VectorGroup<F>[] = []
  const ignored: { file: F; reason: string }[] = []
  const sides = new Map<string, Partial<Record<ShpPart, F>>>()   // 鍵：小寫主檔名
  const used = new Set<F>()
  for (const f of all) {
    const ext = extOf(f.name)
    if ((SHP_PARTS as readonly string[]).includes(ext)) {
      const k = stemOf(f.name).toLowerCase()
      sides.set(k, { ...sides.get(k), [ext]: f })
    } else if (SHP_EXTRA.includes(ext)) {
      ignored.push({ file: f, reason: t('edit.vector.shapefileIndexMetadataFileNot') })
    } else if (ext !== 'shp' && !SINGLE_EXT.includes(ext)) {
      ignored.push({ file: f, reason: t('edit.vector.notReadableVectorFormat') })
    }
  }
  for (const f of all) {
    const ext = extOf(f.name)
    if (SINGLE_EXT.includes(ext)) {
      groups.push({ kind: 'single', name: f.name, main: f, size: f.size, error: sizeError(f.size) })
    } else if (ext === 'shp') {
      const stem = stemOf(f.name)
      const parts = sides.get(stem.toLowerCase()) ?? {}
      for (const p of Object.values(parts)) used.add(p)
      const size = [f, ...Object.values(parts)].reduce((a, x) => a + x.size, 0)
      const missing = SHP_REQUIRED.filter((p) => !parts[p])
      const error = missing.length
        ? t('edit.vector.missingShapefileNeedsShpShx', { p: missing.map((p) => `${stem}.${p}`).join(t('common.listSep')) })
        : f.size === 0 ? t('edit.vector.shpEmpty') : sizeError(size)
      groups.push({ kind: 'shp', name: f.name, main: f, parts, size, error })
    }
  }
  const leftovers = [...sides.values()].flatMap((p) => Object.values(p)).filter((f) => !used.has(f))
  return { groups, leftovers, ignored }
}

/**
 * 同一組 Shapefile 打包成 zip（不壓縮，只是裝在一起）。zip 裡一律用 ASCII 的檔名 shape.*：
 * 主檔名大小寫不同（Roads.shp、roads.dbf）時 GDAL 在 Linux 上找不到附屬檔；中文檔名在 zip 裡的編碼也不用煩惱。
 * 一個圖層時臨時圖層的名稱用原本的 .shp 檔名（編輯頁傳的 name），zip 裡叫什麼看不到
 */
const ZIP_MTIME = new Date(Date.UTC(2000, 0, 1))
export async function packShapefile(g: { main: File; parts: Partial<Record<ShpPart, File>> }): Promise<File> {
  const { zipSync } = await import('fflate')
  const entries: Record<string, [Uint8Array, { level: 0; mtime: Date }]> = {}
  const list: [string, File][] = [['shp', g.main], ...SHP_PARTS.flatMap((p) => (g.parts[p] ? [[p, g.parts[p]!] as [string, File]] : []))]
  // 修改時間固定（3c1）：不固定的話每次打包的位元組都不同，SHA-256 每次都變、認不出是同一份（定位檔靠它比對，3c3）
  for (const [ext, f] of list) entries[`shape.${ext}`] = [new Uint8Array(await f.arrayBuffer()), { level: 0, mtime: ZIP_MTIME }]
  return new File([zipSync(entries)], 'shapefile.zip', { type: 'application/zip' })
}
