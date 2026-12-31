// 讀參考影像（開發期程第 4 項 3a，決策紀錄第 35 條）：讀檔頭、算 SHA-256、判斷結構、做成地圖圖層。影像不存到系統，只在這次編輯用。
// 規則（檢查、世界檔、prj、分級）在 refImage.ts；這裡碰瀏覽器（geotiff.js、Web Worker、canvas、OpenLayers）。
//
// 放上主地圖的條件：有坐標（GeoTIFF 內含，或世界檔＋prj／選的坐標系統）、沒有旋轉。其他的放進臨時圖層、標「尚未定位」，等 3b 對位。
// 顯示方式：
// - 分塊（甲、乙）而且坐標在檔案裡：OpenLayers 的 GeoTIFF 來源按區塊讀（ol/source/GeoTIFF 讀本機 blob）。
// - 其他（條狀、JPG、PNG、分塊但坐標在世界檔）：整張解碼成一張圖（上限見 refImage.ts 的 FULL_DECODE_MAX_PX）。
//   分塊大圖配世界檔、建金字塔（甲乙丙的「A」）要等實際檔案實測後再做。
// JPG、PNG 解碼時關掉 EXIF 自動旋轉（imageOrientation: 'none'）：像素格網要和 GDAL、QGIS 相同（第 35 條「坐標與數值」）。
// 存過的定位檔（3b2）：算完 SHA-256 查自己存過的（只認 SHA-256，使用者 2026-11-19）；查得到就照它的方法與控制點直接放上主地圖，
// 算不出轉換、翻摺、分塊大圖時照上面的規則處理，說明寫原因，控制點留著（按［對位］接著修正）。
import { t } from '@/shared/i18n'
import proj4 from 'proj4'
import { register } from 'ol/proj/proj4'
import { get as getProjection, transformExtent } from 'ol/proj'
import ImageLayer from 'ol/layer/Image'
import WebGLTileLayer from 'ol/layer/WebGLTile'
import ImageStatic from 'ol/source/ImageStatic'
import GeoTIFFSource from 'ol/source/GeoTIFF'
import type BaseLayer from 'ol/layer/Base'
import { fromBlob } from 'geotiff'
import '@/shared/map/twd97'
import { ensureUtmProjection } from '@/shared/map/localCoord'
import { sha256 } from './sha256'
import {
  classifyPlain, classifyTiff, compressionName, extentOf, FULL_DECODE_MAX_PX, gdalCommand, isTiffName, jpegDirectOk, jpegInfo, knownEpsg, parseWorldFile, prjEpsg,
  QGIS_STEPS, REF_IMAGE_Z, tierLabel, type GeoTransform, type ImageSrs, type LoadStep, type Tier, type TiffInfo,
} from './refImage'
import type { AlignMethod, Gcp } from './georefTable'
import { alignedLayer, alignedNote, checkAlign, fileTransformOf, imageSrid } from './georefApply'

// TWD67 TM2（常見的七參數，換到 TWD97 有公尺級誤差，第 35 條）
proj4.defs('EPSG:3828', '+proj=tmerc +lat_0=0 +lon_0=121 +k=0.9999 +x_0=250000 +y_0=0 +ellps=aust_SA '
  + '+towgs84=-752,-358,-179,-0.0000011698,0.0000018398,0.0000009822,0.00002329 +units=m +no_defs +type=crs')
if (!getProjection('EPSG:3828')) register(proj4)

export { REF_IMAGE_Z }

export type RefImage = {
  id: string
  title: string
  file: File
  size: number
  sha256: string
  width: number
  height: number
  tier: Tier
  tierReason: string
  /** 坐標系統與地理轉換（GeoTIFF 內含或世界檔）；沒有是 null */
  epsg: number | null
  geoTransform: GeoTransform | null
  /** 坐標從哪裡來 */
  georefFrom: 'file' | 'world' | null
  located: boolean
  note: string
  show: boolean
  transparency: number
  layer: BaseLayer | null
  /** 整張解碼做成的圖（移除時釋放） */
  objectUrl: string | null
  /** 地圖坐標（EPSG:3857）的範圍，放上地圖的才有 */
  extent3857: number[] | null
  /** 對位（3b）：最後一次儲存的方法與控制點（存進系統的那一份；載入時查到的也放這裡）；沒有是 null */
  georef: GeorefRecord | null
  /** 現在主地圖上的位置是控制點對位的結果 */
  aligned: boolean
}
/** evicted：存檔時超過每人保留的份數、自動刪掉的（0106；只有存檔回來的才有） */
/** srid：目標點的平面坐標系統（F2；3826、UTM、3857） */
export type GeorefRecord = { method: AlignMethod; points: Gcp[]; srid: number; savedAt: string; evicted?: { kind: 'image' | 'vector'; fileName: string }[] }
export type LoadFailure = { error: string; command?: string; qgis?: string }
export type LoadInput = {
  image: File; world: File | null; prj: File | null; srs: ImageSrs
  /** 查自己存過的定位檔（依 SHA-256）；沒給就不查 */
  lookup?: (sha256: string) => Promise<GeorefRecord | null>
}
export type OnStep = (step: LoadStep, progress?: number) => void

/** TIFF 檔頭（幾 KB，不讀像素） */
export async function readTiffInfo(file: File): Promise<TiffInfo> {
  const tiff = await fromBlob(file)
  const count = await tiff.getImageCount()
  const img = await tiff.getImage(0)
  const fd = img.getFileDirectory()
  const num = (tag: string, d: number) => {
    const v = fd.getValue(tag as never) as unknown
    return typeof v === 'number' ? v : Array.isArray(v) || ArrayBuffer.isView(v) ? Number((v as ArrayLike<number>)[0]) : d
  }
  let epsg: number | null = null
  let geoTransform: GeoTransform | null = null
  const keys = img.getGeoKeys()
  if (keys) epsg = Number(keys.ProjectedCSTypeGeoKey ?? keys.GeographicTypeGeoKey ?? 0) || null
  try {
    const [ox, oy] = img.getOrigin()
    const [rx, ry] = img.getResolution()
    geoTransform = [ox, rx, 0, oy, 0, ry]
    // PixelIsPoint 的檔：坐標指像素中心，平移半個像素到左上角（同 GDAL 預設）
    if (!img.pixelIsArea()) geoTransform = [ox - rx / 2, rx, 0, oy - ry / 2, 0, ry]
  } catch {
    geoTransform = null   // 沒有坐標
  }
  return {
    width: img.getWidth(), height: img.getHeight(), tiled: img.isTiled, imageCount: count,
    compression: num('Compression', 1), rowsPerStrip: num('RowsPerStrip', img.getHeight()),
    bitsPerSample: img.getBitsPerSample(0), samplesPerPixel: img.getSamplesPerPixel(), epsg, geoTransform,
  }
}

export { sha256 }

/** 整張解碼成一張圖（JPEG blob 的網址，給 ImageStatic） */
async function canvasUrl(width: number, height: number, draw: (ctx: CanvasRenderingContext2D) => void): Promise<string> {
  const c = document.createElement('canvas')
  c.width = width
  c.height = height
  const ctx = c.getContext('2d')
  if (!ctx) throw new Error(t('edit.refImage.browserCannotCreateCanvas'))
  draw(ctx)
  const blob = await new Promise<Blob | null>((r) => c.toBlob(r, 'image/jpeg', 0.9))
  if (!blob) throw new Error(t('edit.refImage.imageTooLargeBrowserConvert'))
  return URL.createObjectURL(blob)
}

/** TIFF 的像素（RGBA；3 個樣本的補不透明） */
async function tiffPixels(file: File, w: number, h: number): Promise<Uint8ClampedArray<ArrayBuffer>> {
  const tiff = await fromBlob(file)
  const img = await tiff.getImage(0)
  const rgb = (await img.readRGB({ interleave: true })) as unknown as Uint8Array
  const rgba = new Uint8ClampedArray(w * h * 4)
  const ch = rgb.length / (w * h)   // 3（RGB）或 4（有透明）
  for (let i = 0, j = 0; i < w * h; i++, j += ch) {
    rgba[i * 4] = rgb[j]
    rgba[i * 4 + 1] = rgb[j + 1]
    rgba[i * 4 + 2] = rgb[j + 2]
    rgba[i * 4 + 3] = ch === 4 ? rgb[j + 3] : 255
  }
  return rgba
}

async function tiffToUrl(file: File, w: number, h: number): Promise<string> {
  const rgba = await tiffPixels(file, w, h)
  return canvasUrl(w, h, (ctx) => ctx.putImageData(new ImageData(rgba, w, h), 0, 0))
}

/**
 * 原檔的像素（輸出對位好的影像用；決策紀錄第 35 條「輸出對位好的影像」）：主地圖上顯示的那張為了省記憶體存成 JPG（canvasUrl），
 * 拿它重新取樣會多一次有損壓縮、透明也不見（2026-11-19 實測：最近鄰輸出 3,762 種顏色，原圖只有 230 種）；一律從原檔重新解碼。
 * 不做色彩轉換、不套 EXIF 方向、不預乘透明度：數值和 GDAL 讀到的一樣。
 */
export async function decodePixels(img: Pick<RefImage, 'file' | 'width' | 'height'>): Promise<{ data: Uint8ClampedArray; width: number; height: number }> {
  const { file, width, height } = img
  if (width * height > FULL_DECODE_MAX_PX) throw new Error(t('edit.refImage.imageTooLargeLimitDecoding', { width, height, _000_000: FULL_DECODE_MAX_PX / 1_000_000 }))
  if (isTiffName(file.name)) return { data: await tiffPixels(file, width, height), width, height }
  const bmp = await createImageBitmap(file, { imageOrientation: 'none', colorSpaceConversion: 'none', premultiplyAlpha: 'none' })
  try {
    const c = document.createElement('canvas')
    c.width = width
    c.height = height
    const ctx = c.getContext('2d', { willReadFrequently: true })
    if (!ctx) throw new Error(t('edit.georefExport.browserCannotCreateCanvasLarge'))
    ctx.drawImage(bmp, 0, 0)
    const d = ctx.getImageData(0, 0, width, height).data
    c.width = 0
    return { data: d, width, height }
  } finally {
    bmp.close()
  }
}

let seq = 0

/** JPG 檔頭讀多少位元組找 SOF（EXIF、ICC 色彩設定檔可能有好幾段 64 KB）；找不到就退回整張解碼 */
const JPEG_HEAD_BYTES = 1024 * 1024
const isJpegName = (n: string) => /\.jpe?g$/i.test(n)

/** 用原檔的網址解碼一次：確定讀得出來、拿到像素大小（之後 ImageStatic 用同一個網址） */
async function decodeUrl(url: string): Promise<HTMLImageElement> {
  const img = new Image()
  img.src = url
  await img.decode()
  return img
}

/** 讀一張參考影像；失敗回 LoadFailure（丁級附轉檔指令） */
export async function loadRefImage(input: LoadInput, onStep: OnStep): Promise<RefImage | LoadFailure> {
  const { image: file } = input
  const tiff = isTiffName(file.name)

  // 1. 讀取檔頭、判斷結構
  onStep('header')
  let width: number
  let height: number
  let info: TiffInfo | null = null
  let bitmap: ImageBitmap | null = null
  // 沒有 EXIF 方向（或方向 1）的 JPG 直接用原檔的網址顯示，不畫到畫布再重新編碼（2026-11-18：一次讀好幾張大圖時重新編碼最慢）
  let directUrl: string | null = null
  const dropDirect = () => { if (directUrl) URL.revokeObjectURL(directUrl); directUrl = null }
  let tier: { tier: Tier; reason: string }
  try {
    const jpeg = !tiff && isJpegName(file.name) ? jpegInfo(new Uint8Array(await file.slice(0, JPEG_HEAD_BYTES).arrayBuffer())) : null
    if (tiff) {
      info = await readTiffInfo(file)
      width = info.width
      height = info.height
      tier = classifyTiff(info)
    } else if (jpeg && jpegDirectOk(jpeg)) {
      width = jpeg.width
      height = jpeg.height
      tier = classifyPlain(width, height)
      if (tier.tier !== 'D') {
        directUrl = URL.createObjectURL(file)
        await decodeUrl(directUrl)
      }
    } else {
      bitmap = await createImageBitmap(file, { imageOrientation: 'none' })
      width = bitmap.width
      height = bitmap.height
      tier = classifyPlain(width, height)
    }
  } catch (e) {
    dropDirect()
    return { error: t('edit.refImage.imageCannotReadFileMay', { message: (e as Error).message }), command: gdalCommand(file.name), qgis: QGIS_STEPS }
  }
  if (tier.tier === 'D') {
    bitmap?.close()
    return {
      error: t('edit.refImage.fileCannotReadBrowserConvert', { reason: tier.reason }),
      command: gdalCommand(file.name, (info?.bitsPerSample ?? 8) === 1), qgis: QGIS_STEPS,
    }
  }

  // 2. 坐標：世界檔優先（使用者特地選的），其次檔案內含
  let gt: GeoTransform | null = null
  let epsg: number | null = null
  let georefFrom: RefImage['georefFrom'] = null
  if (input.world) {
    const parsed = parseWorldFile(await input.world.text())
    if (typeof parsed === 'string') { bitmap?.close(); dropDirect(); return { error: t('edit.refImage.worldFile2', { world: input.world.name, parsed }) } }
    gt = parsed
    epsg = input.prj ? prjEpsg(await input.prj.text()) : input.srs
    if (epsg === null) epsg = input.srs   // prj 認不出來：用選的（對話窗有寫）
    georefFrom = 'world'
  } else if (info?.geoTransform) {
    gt = info.geoTransform
    epsg = info.epsg ?? (input.prj ? prjEpsg(await input.prj.text()) : null) ?? input.srs
    georefFrom = 'file'
  }

  if (epsg !== null) ensureUtmProjection(epsg)

  // 3. SHA-256
  onStep('hash', 0)
  let hash: string
  try {
    hash = await sha256(file, (p) => onStep('hash', p))
  } catch (e) {
    bitmap?.close()
    dropDirect()
    return { error: t('edit.refImage.computingSha256Failed', { message: (e as Error).message }) }
  }

  // 4. 比對存過的定位檔（3b2）：查不到不影響載入，說明寫原因
  let saved: GeorefRecord | null = null
  let savedNote = ''
  if (input.lookup) {
    onStep('match')
    try {
      saved = await input.lookup(hash)
    } catch (e) {
      savedNote = t('edit.refImage.savedGeoreferenceFilesCouldNot', { message: (e as Error).message })
    }
  }

  // 5. 放進臨時圖層（有坐標、沒有旋轉、坐標系統認得的才放上主地圖；有存過的定位檔就照它放）
  onStep('layer')
  const base = {
    id: `img${++seq}`, title: file.name, file, size: file.size, sha256: hash, width, height, tier: tier.tier, tierReason: tier.reason,
    epsg, geoTransform: gt, georefFrom, show: true, transparency: 0, objectUrl: null as string | null, extent3857: null as number[] | null,
    georef: saved, aligned: false,
  }
  const unlocated = (note: string): RefImage => {
    bitmap?.close()
    dropDirect()
    return { ...base, located: false, note: note + savedNote, layer: null }
  }
  if (saved) {
    const srid = imageSrid({ geoTransform: gt, epsg, width, height }, saved) ?? saved.srid
    const chk = checkAlign(saved.method, saved.points, fileTransformOf(gt, epsg, srid), width, height)
    if ('step' in chk) savedNote = t('edit.refImage.savedGeoreferenceFileDoesNot', { title: chk.title })
    else if (width * height > FULL_DECODE_MAX_PX) savedNote = t('edit.refImage.savedGeoreferenceFileLargeTiled')
    else {
      try {
        const url = directUrl ?? (tiff ? await tiffToUrl(file, width, height) : await canvasUrl(width, height, (ctx) => ctx.drawImage(bitmap!, 0, 0)))
        let made: ReturnType<typeof alignedLayer>
        try {
          made = alignedLayer(base.id, url, width, height, chk.transform, REF_IMAGE_Z, srid)
        } catch (e) {
          if (url !== directUrl) URL.revokeObjectURL(url)
          throw e
        }
        const { layer, extent3857 } = made
        directUrl = null   // 交給圖層（移除影像時釋放）
        bitmap?.close()
        bitmap = null
        layer.set('refImageId', base.id)
        return { ...base, located: true, aligned: true, note: alignedNote(width, height, chk.methodUsed, saved.points, saved.savedAt), layer, objectUrl: url, extent3857 }
      } catch (e) {
        savedNote = t('edit.refImage.savedGeoreferenceFileDoesNot2', { message: (e as Error).message })
      }
    }
  }
  if (!gt) return unlocated(t('edit.refImage.noCoordinatesPlaceControlPoints', { width, height }))
  if (epsg === null || !knownEpsg(epsg)) return unlocated(t('edit.refImage.coordinateSystemEpsgNotSupported', { epsg }))
  const ext = extentOf(gt, width, height)
  if (!ext) return unlocated(t('edit.refImage.coordinatesWorldFileFileRotated'))
  const proj = `EPSG:${epsg}`
  const srsNote = `${proj}${georefFrom === 'world' ? t('edit.refImage.worldFile3') : t('edit.refImage.embeddedFile')}${epsg === 3828 ? t('edit.refImage.twd67ConversionHasMeterLevel') : ''}`

  try {
    let layer: BaseLayer
    let objectUrl: string | null = null
    if (tiff && (tier.tier === 'A' || tier.tier === 'B') && georefFrom === 'file') {
      // 分塊、坐標在檔案裡：按區塊讀
      const source = new GeoTIFFSource({ sources: [{ blob: file }], convertToRGB: 'auto', interpolate: true })
      layer = new WebGLTileLayer({ source, zIndex: REF_IMAGE_Z })
    } else {
      if (width * height > FULL_DECODE_MAX_PX) return unlocated(t('edit.refImage.largeTiledImageWorldFile'))
      objectUrl = directUrl ?? (tiff
        ? await tiffToUrl(file, width, height)
        : await canvasUrl(width, height, (ctx) => ctx.drawImage(bitmap!, 0, 0)))
      directUrl = null   // 交給圖層（移除影像時釋放）
      bitmap?.close()
      layer = new ImageLayer({ source: new ImageStatic({ url: objectUrl, imageExtent: ext, projection: proj, interpolate: true }), zIndex: REF_IMAGE_Z })
    }
    layer.set('refImageId', base.id)
    const note = t('edit.refImage.tier', { width, height, tier: tierLabel(tier.tier), reason: tier.reason, compression: info ? t('common.comma') + compressionName(info.compression) : '', srsNote })
    return { ...base, located: true, note: note + savedNote, layer, objectUrl, extent3857: transformExtent(ext, proj, 'EPSG:3857') }
  } catch (e) {
    bitmap?.close()
    dropDirect()
    return { error: t('edit.refImage.placingMapFailed', { message: (e as Error).message }) }
  }
}

export const isFailure = (r: RefImage | LoadFailure): r is LoadFailure => 'error' in r

/**
 * 對位用的整張影像網址（左邊的來源影像窗格、對位後的主地圖圖層共用）：已經整張解碼過的直接用；
 * 沒有坐標的影像載入時沒有留，這時再解一次（JPG 沒有 EXIF 方向時直接用原檔，其他畫到畫布，像素格網照 GDAL）。
 * 超過整張解碼的上限（分塊大圖）要等自訂的分塊來源（3a 還沒做的部分）
 */
export async function alignUrl(img: RefImage): Promise<string> {
  if (img.objectUrl) return img.objectUrl
  const { file, width, height } = img
  if (width * height > FULL_DECODE_MAX_PX) throw new Error(t('edit.refImage.imageTooLargeLimitDecoding2', { width, height, _000_000: FULL_DECODE_MAX_PX / 1_000_000 }))
  if (isTiffName(file.name)) return tiffToUrl(file, width, height)
  if (isJpegName(file.name)) {
    const j = jpegInfo(new Uint8Array(await file.slice(0, JPEG_HEAD_BYTES).arrayBuffer()))
    if (j && jpegDirectOk(j)) {
      const url = URL.createObjectURL(file)
      try { await decodeUrl(url) } catch (e) { URL.revokeObjectURL(url); throw e }
      return url
    }
  }
  const bmp = await createImageBitmap(file, { imageOrientation: 'none' })
  try {
    return await canvasUrl(width, height, (ctx) => ctx.drawImage(bmp, 0, 0))
  } finally {
    bmp.close()
  }
}
