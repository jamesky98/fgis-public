// 參考影像（編輯頁的臨時圖層；開發期程第 4 項 3a，決策紀錄第 35 條）：只在瀏覽器讀，影像不存到系統。
// 這裡是不碰瀏覽器的規則（選檔檢查、世界檔、prj、TIFF 結構分級、轉檔指令），讀檔與圖層在 refImageLoad.ts。
//
// 像素坐標照 GDAL：左上角像素的左上角是 (0, 0)、y 向下；世界檔的參數指左上角像素的「中心」，要平移半個像素（第 35 條「坐標與數值」）。
// 結構分級（第 35 條「TIFF 結構判斷與快取」）：甲 分塊＋內含金字塔／乙 分塊沒有金字塔／丙 條狀、每條列數少／丁 單一條帶、
// 瀏覽器解不了的壓縮（CCITT 等）、像素很大的 JPG。**分界值是暫定的**（RowsPerStrip、像素上限），要用使用者的實際檔案實測後再定。
import { t } from '@/shared/i18n'

/** 參考影像在地圖上的疊放：底圖（0）之上、圖磚（1～29）之下（對位後的影像也一樣） */
export const REF_IMAGE_Z = 0.5

export const IMAGE_ACCEPT = '.tif,.tiff,.jpg,.jpeg,.png'
export const WORLD_ACCEPT = '.tfw,.tifw,.tiffw,.jgw,.jpgw,.jpegw,.pgw,.pngw,.wld'
export const PRJ_ACCEPT = '.prj'

/** 沒有 prj 時讓使用者選的坐標系統（預設 3826；第 35 條） */
export type ImageSrs = 3826 | 3828 | 4326
export const IMAGE_SRS_OPTIONS: { value: ImageSrs; label: string }[] = [
  { value: 3826, label: 'TWD97 TM2' + t('common.paren', { text: 'EPSG:3826' }) },
  { value: 3828, label: 'TWD67 TM2' + t('common.paren', { text: 'EPSG:3828' }) },
  { value: 4326, label: t('edit.refImage.wgs84LongitudeLatitudeEpsg4326') },
]

/**
 * 分界值（決策紀錄第 35 條「開工前要實測的項目」第 2 點）：
 * - STRIP_ROWS_FEW：條狀 TIFF 每條列數在這以下算「每條列數少」（丙級，可以建金字塔）；以上（含單一條帶）算丁級。**暫定，待 TIFF 實測**
 * - FULL_DECODE_MAX_PX：整張解碼（JPG、PNG、沒有分塊的小 TIFF）的像素上限，超過要先轉成分塊 GeoTIFF。
 *   1.5 億（2026-11-18 使用者決定）：實測 1.24 億像素的正射影像 JPG 2.65 秒讀完、地圖順；Chrome 畫布上限 2.68 億，中間沒有檔案可量
 */
export const STRIP_ROWS_FEW = 64
export const FULL_DECODE_MAX_PX = 150_000_000

const ext = (name: string) => /\.([a-z0-9]+)$/i.exec(name)?.[1].toLowerCase() ?? ''
export const isTiffName = (name: string) => ['tif', 'tiff'].includes(ext(name))

/** 選影像檔的檢查：格式、空檔 */
export function checkImageFile(f: { name: string; size: number }): string | null {
  if (!IMAGE_ACCEPT.split(',').includes(`.${ext(f.name)}`)) return t('edit.refImage.onlyTiffTifTiffJpg')
  if (f.size === 0) return t('edit.refImage.fileEmpty')
  return null
}
/** 世界檔、prj 的檢查（選了才檢查） */
export function checkSideFile(f: { name: string; size: number }, kind: 'world' | 'prj'): string | null {
  const accept = kind === 'world' ? WORLD_ACCEPT : PRJ_ACCEPT
  if (!accept.split(',').includes(`.${ext(f.name)}`)) return kind === 'world' ? t('edit.refImage.worldFilesFilesSuchTfw') : t('edit.refImage.prjFileHasExtensionPrj')
  if (f.size === 0) return t('edit.refImage.fileEmpty')
  if (f.size > 64 * 1024) return t('edit.refImage.fileTooLargeWorldFile')
  return null
}

/** GDAL 的地理轉換：x = gt[0] + 欄·gt[1] + 列·gt[2]；y = gt[3] + 欄·gt[4] + 列·gt[5]（像素的左上角為原點） */
export type GeoTransform = [number, number, number, number, number, number]

/**
 * 世界檔六行：A（像素寬）、D（列旋轉）、B（欄旋轉）、E（像素高，通常負）、C、F（左上角像素「中心」的坐標）。
 * 換成 GDAL 的地理轉換時平移半個像素到左上角
 */
export function parseWorldFile(text: string): GeoTransform | string {
  const nums = text.split(/\r?\n/).map((l) => l.trim()).filter((l) => l !== '').map(Number)
  if (nums.length < 6 || nums.slice(0, 6).some((n) => !Number.isFinite(n))) return t('edit.refImage.worldFileMustHave6')
  const [a, d, b, e, c, f] = nums
  if (a === 0 || e === 0) return t('edit.refImage.pixelSizeWorldFile0')
  return [c - a / 2 - b / 2, a, b, f - d / 2 - e / 2, d, e]
}

/** 沒有旋轉時的範圍 [minX, minY, maxX, maxY]；有旋轉（gt[2]、gt[4] 不是 0）回 null（要用控制點對位處理） */
export function extentOf(gt: GeoTransform, width: number, height: number): [number, number, number, number] | null {
  if (gt[2] !== 0 || gt[4] !== 0) return null
  const x1 = gt[0] + width * gt[1]
  const y1 = gt[3] + height * gt[5]
  return [Math.min(gt[0], x1), Math.min(gt[3], y1), Math.max(gt[0], x1), Math.max(gt[3], y1)]
}

/**
 * prj（WKT）→ EPSG：有 AUTHORITY["EPSG","nnnn"] 就取最外層（最後一個）；沒有就看名稱。認不出來回 null（請使用者選）
 */
export function prjEpsg(text: string): ImageSrs | number | null {
  const auths = [...text.matchAll(/AUTHORITY\s*\[\s*"EPSG"\s*,\s*"?(\d+)"?\s*\]/gi)].map((m) => Number(m[1]))
  const idFields = [...text.matchAll(/\bID\s*\[\s*"EPSG"\s*,\s*(\d+)\s*\]/gi)].map((m) => Number(m[1]))
  const last = [...auths, ...idFields].at(-1)
  if (last !== undefined && /^\s*(PROJCS|PROJCRS|GEOGCS|GEOGCRS|GEODCRS)/i.test(text)) {
    // 最外層的 AUTHORITY 在最後；GEOGCS 的放在 PROJCS 裡面，只有最外層是 GEOGCS 時才會是最後一個
    return last
  }
  const t = text.toUpperCase()
  const projected = /^\s*PROJ/.test(t)
  const tm121 = /CENTRAL_MERIDIAN"?\s*,\s*121\b/.test(t) || /TM2|121/.test(t)
  if (projected && /TWD[_ ]?1997|TWD97/.test(t) && tm121) return 3826
  if (projected && /TWD[_ ]?1967|TWD67/.test(t) && tm121) return 3828
  if (!projected && /WGS[_ ]?(19)?84/.test(t)) return 4326
  return null
}

/** 這個系統的前端認得的坐標系統（能放到主地圖上） */
export const KNOWN_EPSG = new Set([3826, 3828, 4326, 3857])

/** TIFF 檔頭讀到的結構（refImageLoad.ts 從 geotiff.js 取） */
export type TiffInfo = {
  width: number
  height: number
  tiled: boolean
  /** 影像數（第一張以外的是縮小的層＝內含金字塔） */
  imageCount: number
  compression: number
  rowsPerStrip: number
  bitsPerSample: number
  samplesPerPixel: number
  /** 內含坐標：EPSG（GeoKeys）與地理轉換；沒有是 null */
  epsg: number | null
  geoTransform: GeoTransform | null
}

/** geotiff.js 3.1 解得了的壓縮（本機原始碼 compression/index.js；沒有 CCITT 2～4、舊式 JPEG 6） */
export const SUPPORTED_COMPRESSION = new Set([1, 5, 7, 8, 32946, 32773, 34887, 50000, 50001])
const COMPRESSION_NAMES: Record<number, string> = {
  1: t('edit.refImage.uncompressed'), 2: 'CCITT RLE', 3: 'CCITT G3', 4: 'CCITT G4', 5: 'LZW', 6: t('edit.refImage.oldStyleJpeg'), 7: 'JPEG', 8: 'Deflate', 32946: 'Deflate',
  32773: 'PackBits', 34887: 'LERC', 50000: 'Zstd', 50001: 'WebP',
}
export const compressionName = (c: number) => COMPRESSION_NAMES[c] ?? t('edit.refImage.code', { c })

/** 結構分級（第 35 條）：A 分塊有金字塔、B 分塊沒金字塔、C 能整張讀、D 讀不了；畫面上用 tierLabel（繁中是甲乙丙丁） */
export type Tier = 'A' | 'B' | 'C' | 'D'
export type TierResult = { tier: Tier; reason: string }

export function tierLabel(x: Tier): string {
  switch (x) {
    case 'A': return t('edit.refImage.tierA')
    case 'B': return t('edit.refImage.tierB')
    case 'C': return t('edit.refImage.tierC')
    case 'D': return t('edit.refImage.tierD')
  }
}

/** TIFF 結構分級 */
export function classifyTiff(ti: TiffInfo): TierResult {
  if (!SUPPORTED_COMPRESSION.has(ti.compression)) {
    return { tier: 'D', reason: t('edit.refImage.compressionWhichBrowserCannotDecode', { compression: compressionName(ti.compression) }) }
  }
  if (ti.tiled) {
    return ti.imageCount > 1
      ? { tier: 'A', reason: t('edit.refImage.tiledInternalPyramidsSmoothWhen') }
      : { tier: 'B', reason: t('edit.refImage.tiledWithoutPyramidsSmoothWhen') }
  }
  const pixels = ti.width * ti.height
  if (ti.rowsPerStrip >= ti.height) {
    // 單一條帶：每次都要解整張；小圖整張解碼可以接受
    return pixels <= FULL_DECODE_MAX_PX
      ? { tier: 'C', reason: t('edit.refImage.singleStripNotLargeRead') }
      : { tier: 'D', reason: t('edit.refImage.singleStripManyPixelsWhole', { pixels: fmtMp(pixels) }) }
  }
  return ti.rowsPerStrip <= STRIP_ROWS_FEW
    ? { tier: 'C', reason: t('edit.refImage.stripsRowsWhenZoomedFull', { rowsPerStrip: ti.rowsPerStrip }) }
    : pixels <= FULL_DECODE_MAX_PX
      ? { tier: 'C', reason: t('edit.refImage.stripsRowsNotLargeRead', { rowsPerStrip: ti.rowsPerStrip }) }
      : { tier: 'D', reason: t('edit.refImage.stripsRowsManyPixels', { rowsPerStrip: ti.rowsPerStrip, pixels: fmtMp(pixels) }) }
}

/** JPG 檔頭讀到的：像素大小與 EXIF 方向（沒有 EXIF 或沒有方向標籤是 null） */
export type JpegInfo = { width: number; height: number; orientation: number | null }

/**
 * 讀 JPG 檔頭（SOF 前的區段），不解碼像素。讀到 SOF 就回傳；檔頭不完整（給的位元組不夠）、不是 JPG、
 * 在 SOF 之前就遇到影像資料（SOS）回 null，呼叫的人退回整張解碼。
 * 方向用來判斷能不能直接用原檔：瀏覽器的 <img> 會照 EXIF 方向轉，世界檔卻是對檔案裡的像素排列（決策紀錄第 35 條）
 */
export function jpegInfo(b: Uint8Array): JpegInfo | null {
  if (b.length < 4 || b[0] !== 0xff || b[1] !== 0xd8) return null
  let orientation: number | null = null
  let i = 2
  while (i + 4 <= b.length) {
    if (b[i] !== 0xff) return null
    const m = b[i + 1]
    if (m === 0xff) { i++; continue }   // 填充用的 0xFF
    if (m === 0x01 || (m >= 0xd0 && m <= 0xd7)) { i += 2; continue }   // 沒有長度的標記
    if (m === 0xda || m === 0xd9) return null   // 影像資料開始了還沒看到 SOF
    const len = (b[i + 2] << 8) | b[i + 3]
    const s = i + 4
    if (len < 2 || s + len - 2 > b.length) return null
    if (m === 0xe1 && orientation === null && len >= 16
      && b[s] === 0x45 && b[s + 1] === 0x78 && b[s + 2] === 0x69 && b[s + 3] === 0x66 && b[s + 4] === 0 && b[s + 5] === 0) {
      orientation = exifOrientation(b.subarray(s + 6, s + len - 2))
    }
    if (m >= 0xc0 && m <= 0xcf && m !== 0xc4 && m !== 0xc8 && m !== 0xcc) {
      if (len < 7) return null
      return { height: (b[s + 1] << 8) | b[s + 2], width: (b[s + 3] << 8) | b[s + 4], orientation }
    }
    i = s + len - 2
  }
  return null
}

/** EXIF（TIFF 結構）第一個 IFD 的方向標籤 0x0112 */
function exifOrientation(ti: Uint8Array): number | null {
  if (ti.length < 8) return null
  const le = ti[0] === 0x49 && ti[1] === 0x49
  if (!le && !(ti[0] === 0x4d && ti[1] === 0x4d)) return null
  const u16 = (o: number) => (le ? ti[o] | (ti[o + 1] << 8) : (ti[o] << 8) | ti[o + 1])
  const u32 = (o: number) => (le ? (ti[o] | (ti[o + 1] << 8) | (ti[o + 2] << 16)) + ti[o + 3] * 0x1000000 : ti[o] * 0x1000000 + ((ti[o + 1] << 16) | (ti[o + 2] << 8) | ti[o + 3]))
  const ifd = u32(4)
  if (ifd + 2 > ti.length) return null
  const n = u16(ifd)
  for (let k = 0; k < n; k++) {
    const e = ifd + 2 + k * 12
    if (e + 12 > ti.length) return null
    if (u16(e) === 0x0112) return u16(e + 8)
  }
  return null
}

/** 能不能直接用原檔顯示（不用重新編碼）：沒有方向或方向是 1（不轉） */
export const jpegDirectOk = (j: JpegInfo) => j.orientation === null || j.orientation === 1

/** JPG、PNG 只能整張解碼：超過上限就請使用者轉成分塊 GeoTIFF */
export function classifyPlain(width: number, height: number): TierResult {
  const px = width * height
  return px <= FULL_DECODE_MAX_PX
    ? { tier: 'C', reason: t('edit.refImage.ordinaryImageReadWhole') }
    : { tier: 'D', reason: t('edit.refImage.ordinaryImagesCanOnlyDecoded', { px: fmtMp(px), FULL_DECODE_MAX_PX: fmtMp(FULL_DECODE_MAX_PX) }) }
}

export const fmtMp = (px: number) => t('edit.refImage.megapixels', { _000_000: (px / 1_000_000).toFixed(px >= 10_000_000 ? 0 : 1) })

/** 丁級：轉成分塊、內含金字塔的 GeoTIFF（COG）的 GDAL 指令；1 位元的掃描圖先展開成 8 位元 */
export function gdalCommand(fileName: string, bits1 = false): string {
  const out = fileName.replace(/\.[^.]+$/, '') + '_cog.tif'
  const q = (s: string) => `"${s}"`
  return bits1
    ? `gdal_translate -of COG -ot Byte -scale 0 1 0 255 -co COMPRESS=DEFLATE ${q(fileName)} ${q(out)}`
    : `gdal_translate -of COG -co COMPRESS=DEFLATE ${q(fileName)} ${q(out)}`
}
export const QGIS_STEPS = t('edit.refImage.qgisRightClickLayerExport')

// ---------------------------------------------------------------- 一次選齊、自動配對（決策紀錄第 35 條 2026-11-18 補充）

export type FileLike = { name: string; size: number }
export type FileKind = 'image' | 'world' | 'prj'

/** 依副檔名分：影像、世界檔、prj；其他回 null */
export function fileKind(name: string): FileKind | null {
  const e = `.${ext(name)}`
  if (IMAGE_ACCEPT.split(',').includes(e)) return 'image'
  if (WORLD_ACCEPT.split(',').includes(e)) return 'world'
  if (PRJ_ACCEPT.split(',').includes(e)) return 'prj'
  return null
}

/** 主檔名（去掉最後一個副檔名） */
export const stemOf = (name: string) => name.replace(/\.[^.]+$/, '')

/** 各影像格式「自己的」世界檔副檔名（.wld 通用，不列在這裡） */
const WORLD_FOR: Record<string, string[]> = {
  tif: ['tfw', 'tifw', 'tiffw'], tiff: ['tfw', 'tifw', 'tiffw'],
  jpg: ['jgw', 'jpgw', 'jpegw'], jpeg: ['jgw', 'jpgw', 'jpegw'],
  png: ['pgw', 'pngw'],
}

/** 這張影像的世界檔應該叫什麼（提示使用者找檔用）：自己格式的第一個與 .wld */
export function expectedWorldNames(imageName: string): string[] {
  const s = stemOf(imageName)
  const own = WORLD_FOR[ext(imageName)]?.[0]
  return own ? [`${s}.${own}`, `${s}.wld`] : [`${s}.wld`]
}

/** 世界檔、prj 是不是這張影像的：主檔名等於影像的主檔名，或等於影像的完整檔名（a.jpg.wld），不分大小寫 */
export function sideMatches(imageName: string, sideName: string): boolean {
  const k = stemOf(sideName).toLowerCase()
  return k === stemOf(imageName).toLowerCase() || k === imageName.toLowerCase()
}

/** 世界檔的副檔名是不是這張影像格式自己的（.jgw ↔ JPG） */
const worldIsOwn = (imageName: string, worldName: string) => (WORLD_FOR[ext(imageName)] ?? []).includes(ext(worldName))

export type ImageGroup<F extends FileLike> = {
  image: F
  world: F | null
  prj: F | null
  /** 檔名對不上、因為只剩這一個才配給它（提醒使用者確認） */
  worldGuess: boolean
  prjGuess: boolean
}
export type Pairing<F extends FileLike> = {
  groups: ImageGroup<F>[]
  /** 沒配到影像的世界檔、prj */
  leftovers: F[]
  /** 不載入的檔與原因 */
  ignored: { file: F; reason: string }[]
}

/**
 * 把一次放進來的檔依主檔名配對。同名（不分大小寫）的檔只留最後一個。
 * 同一個主檔名有好幾張影像時，格式自己的世界檔（.jgw↔JPG）給對應的那張，.wld 與 prj 每張都用。
 * 只有一張影像缺世界檔、又剩一個沒配到的世界檔時配給它並標 worldGuess（prj 同理）。
 */
export function pairFiles<F extends FileLike>(files: F[]): Pairing<F> {
  const byName = new Map<string, F>()
  for (const f of files) byName.set(f.name.toLowerCase(), f)
  const images: F[] = []
  const worlds: F[] = []
  const prjs: F[] = []
  const ignored: { file: F; reason: string }[] = []
  for (const f of byName.values()) {
    const k = fileKind(f.name)
    if (!k) { ignored.push({ file: f, reason: t('edit.refImage.notImageWorldFilePrj') }); continue }
    const err = k === 'image' ? checkImageFile(f) : checkSideFile(f, k)
    if (err) { ignored.push({ file: f, reason: err }); continue }
    ;(k === 'image' ? images : k === 'world' ? worlds : prjs).push(f)
  }
  const used = new Set<F>()
  const pick = (img: F, cands: F[], world: boolean): F | null => {
    // 完整檔名的寫法（a.jpg.wld、a.jpg.prj）只會是這一張的，排前面
    const full = (s: F) => stemOf(s.name).toLowerCase() === img.name.toLowerCase()
    const m = cands.filter((s) => sideMatches(img.name, s.name)).sort((x, y) => Number(full(y)) - Number(full(x)))
    // 世界檔：先找格式自己的，再找通用的 .wld；別種格式的（a.tfw 對 a.jpg）只在它不是同名另一張影像自己的時才用
    const best = world
      ? m.find((s) => worldIsOwn(img.name, s.name)) ?? m.find((s) => ext(s.name) === 'wld')
        ?? m.find((s) => !images.some((o) => o !== img && sideMatches(o.name, s.name) && worldIsOwn(o.name, s.name)))
      : m[0]
    if (best) used.add(best)
    return best ?? null
  }
  const groups: ImageGroup<F>[] = images
    .sort((a, b) => a.name.localeCompare(b.name))
    .map((image) => ({ image, world: pick(image, worlds, true), prj: pick(image, prjs, false), worldGuess: false, prjGuess: false }))
  // 只剩一個時配給唯一缺的那張
  const fill = (key: 'world' | 'prj', all: F[]) => {
    const rest = all.filter((s) => !used.has(s))
    const lacking = groups.filter((g) => !g[key])
    if (rest.length === 1 && lacking.length === 1) {
      lacking[0][key] = rest[0]
      lacking[0][key === 'world' ? 'worldGuess' : 'prjGuess'] = true
      used.add(rest[0])
    }
  }
  fill('world', worlds)
  fill('prj', prjs)
  const leftovers = [...worlds, ...prjs].filter((s) => !used.has(s)).sort((a, b) => a.name.localeCompare(b.name))
  return { groups, leftovers, ignored }
}

/** 選資料夾（webkitdirectory）時只看第一層：相對路徑是「資料夾/檔名」的 */
export const isTopLevel = (relativePath: string) => relativePath.split('/').filter(Boolean).length <= 2

/** 臨時圖層裡影像的一列（清單看到的純資料） */
export type ImageRow = {
  id: string
  title: string
  /** 放到主地圖上了（有坐標）；false＝尚未定位 */
  located: boolean
  note: string
  /** 檔案大小（bytes）與 SHA-256：清單的資訊視窗顯示 */
  size: number
  sha256: string
  show: boolean
  transparency: number
}

/** 清單的一列：從載入的影像（refImageLoad.ts 的 RefImage）取出清單要的欄位。放在這裡是因為編輯頁一打開就要用，
 *  refImageLoad.ts 帶著 geotiff.js、WebGL 圖層，要等按［載入影像］才載入 */
export const imageRowOf = (r: ImageRow): ImageRow =>
  ({ id: r.id, title: r.title, located: r.located, note: r.note, size: r.size, sha256: r.sha256, show: r.show, transparency: r.transparency })

/** 讀檔的步驟（對話窗的進度） */
export type LoadStep = 'header' | 'hash' | 'match' | 'pyramid' | 'layer'
export const STEP_NAMES: Record<LoadStep, string> = { header: t('edit.refImage.readingHeader'), hash: t('edit.refImage.computingSha256'), match: t('edit.refImage.checkingSavedGeoreferenceFiles'), pyramid: t('edit.refImage.buildingPyramids'), layer: t('edit.refImage.addingTemporaryLayers') }
