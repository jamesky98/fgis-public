// 底圖：國土測繪中心 臺灣通用電子地圖（灰階）EMAP01，WMTS（決策紀錄第 14 條；只適用試作階段，正式對外前要確認授權）。
//
// crossOrigin（CLAUDE.md 第七節）：外部圖磚沒設 crossOrigin，canvas 會被污染，地圖匯出圖片、取像素全部失效且不報錯；
// 污染不可逆，所以要在建立地圖前決定。也不能寫死 crossOrigin——對方哪天拿掉 CORS 標頭，整張底圖會空白。
// 做法：建立地圖前先用另一個 Image 取一張探測圖，成功才帶 CORS，失敗退回一般載入。
// 2026-10-08 實測：EMAP01 圖磚回應帶 Access-Control-Allow-Origin: *。
import { t } from '@/shared/i18n'
import TileLayer from 'ol/layer/Tile'
import XYZ from 'ol/source/XYZ'

export const BASEMAP_URL = 'https://wmts.nlsc.gov.tw/wmts/EMAP01/default/GoogleMapsCompatible/{z}/{y}/{x}'
// 探測用的圖磚：臺中一帶 z7（WMTS 的順序是 TileMatrix／TileRow／TileCol，即 z／y／x）
export const BASEMAP_PROBE_URL = 'https://wmts.nlsc.gov.tw/wmts/EMAP01/default/GoogleMapsCompatible/7/55/106'
export const BASEMAP_OPACITY = 0.6
export const BASEMAP_ATTRIBUTION = t('basemap.attr.emapGray')

/**
 * 編輯頁可以切換的底圖（使用者 2026-10-20：灰階之外加彩色電子地圖、正射影像、OpenStreetMap；決策紀錄第 17 條補充）。
 * 瀏覽頁原本只用灰階（第 14 條）；2026-11-19 使用者要求瀏覽頁也能切換這幾種（圖層面板「底圖」旁的 >>，browse/BasemapGallery.vue）。
 * 每一種正式對外前都要確認使用條件。
 * 2026-10-20 實測：EMAP、PHOTO2 到 z20（PHOTO2 z21 回空）、OSM 到 z19，三者都帶 Access-Control-Allow-Origin: *。
 * opacity 是預設的不透明度（使用者可在圖層清單調透明度）：電子地圖淡一點讓圖徵突出，影像照原樣
 */
export type BasemapKey = 'emap_gray' | 'emap' | 'photo' | 'osm'
export type BasemapDef = { key: BasemapKey; title: string; url: string; probeUrl: string; maxZoom: number; opacity: number; attribution: string }
const NLSC = (layer: string, z: number, y: number, x: number) => `https://wmts.nlsc.gov.tw/wmts/${layer}/default/GoogleMapsCompatible/${z}/${y}/${x}`
export const BASEMAPS: BasemapDef[] = [
  { key: 'emap_gray', title: t('basemap.emapGray'), url: BASEMAP_URL, probeUrl: BASEMAP_PROBE_URL, maxZoom: 20, opacity: BASEMAP_OPACITY, attribution: BASEMAP_ATTRIBUTION },
  {
    key: 'emap', title: t('basemap.emap'), url: 'https://wmts.nlsc.gov.tw/wmts/EMAP/default/GoogleMapsCompatible/{z}/{y}/{x}', probeUrl: NLSC('EMAP', 7, 55, 106),
    maxZoom: 20, opacity: 0.6, attribution: t('basemap.attr.emap'),
  },
  {
    key: 'photo', title: t('basemap.photo'), url: 'https://wmts.nlsc.gov.tw/wmts/PHOTO2/default/GoogleMapsCompatible/{z}/{y}/{x}', probeUrl: NLSC('PHOTO2', 7, 55, 106),
    maxZoom: 20, opacity: 1, attribution: t('basemap.attr.photo'),
  },
  {
    // OSM 的 XYZ 順序是 z／x／y（與 WMTS 相反）；官方圖磚有使用政策（不可大量下載），編輯頁人工瀏覽的量沒問題
    key: 'osm', title: 'OpenStreetMap', url: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', probeUrl: 'https://tile.openstreetmap.org/7/106/55.png',
    maxZoom: 19, opacity: 0.6, attribution: t('basemap.attr.osm'),
  },
]
export const basemapDef = (key: BasemapKey | undefined): BasemapDef => BASEMAPS.find((b) => b.key === key) ?? BASEMAPS[0]

/**
 * 實際要用的底圖（0133；服務範圍開放到全世界）：國土測繪中心的底圖只有臺灣，畫面中心在臺灣以外、或縮到看全世界時
 * 自動換成 OpenStreetMap，移回來再換回使用者選的。只影響畫面，不改使用者的選擇。
 * 範圍是臺灣附近（含金門、馬祖、澎湖、釣魚臺）；z6 以下臺灣只占畫面一小塊，其他地方全是空白
 */
export function effectiveBasemap(key: BasemapKey | undefined, center: readonly number[] | undefined, zoom: number): BasemapKey {
  const k = key ?? 'emap_gray'
  if (k === 'osm' || !center) return k
  const inTaiwan = center[0] >= 118 && center[0] <= 124 && center[1] >= 21 && center[1] <= 27
  return inTaiwan && zoom >= 6 ? k : 'osm'
}

/**
 * 經緯度所在的圖磚（Web Mercator 格網：XYZ 與 WMTS 的 GoogleMapsCompatible 是同一套，只是網址裡 x、y 的順序不同）。
 * 超出範圍的夾在最邊上那一張
 */
export function tileOf(lon: number, lat: number, z: number): { z: number; x: number; y: number } {
  const n = 2 ** z
  const r = (lat * Math.PI) / 180
  const clamp = (v: number) => Math.min(n - 1, Math.max(0, Math.floor(v)))
  return { z, x: clamp(((lon + 180) / 360) * n), y: clamp(((1 - Math.log(Math.tan(r) + 1 / Math.cos(r)) / Math.PI) / 2) * n) }
}

/**
 * 底圖切換選單的縮圖（瀏覽頁，使用者 2026-11-19）：地圖中心那一張圖磚，級數用目前的縮放（無條件捨去，不超過那種底圖的最大級），
 * 所以縮圖看到的是「這裡換成這種底圖的樣子」。只當 <img> 顯示、不畫進地圖的 canvas，不用帶 crossOrigin
 */
export function basemapThumbUrl(key: BasemapKey, center: [number, number], zoom: number): string {
  const d = basemapDef(key)
  const t = tileOf(center[0], center[1], Math.min(d.maxZoom, Math.max(0, Math.floor(zoom))))
  return d.url.replace('{z}', String(t.z)).replace('{x}', String(t.x)).replace('{y}', String(t.y))
}

/** 瀏覽頁選的底圖存在這台瀏覽器（只是方便，讀不到就用灰階）；編輯頁的在 editSettings.ts 的 Prefs */
export const BROWSE_BASEMAP_STORE = 'fgis.browse.basemap'
export function readBasemapKey(read: () => string | null): BasemapKey {
  try {
    const v = read()
    return BASEMAPS.find((b) => b.key === v)?.key ?? 'emap_gray'
  } catch {
    return 'emap_gray'
  }
}

/** 一種底圖的圖磚來源；crossOrigin 是那一台主機探測的結果 */
export function createBasemapSource(key: BasemapKey, crossOrigin: 'anonymous' | undefined) {
  const d = basemapDef(key)
  return new XYZ({ url: d.url, crossOrigin, maxZoom: d.maxZoom, attributions: d.attribution })
}

type ImageLike = {
  crossOrigin: string | null
  onload: (() => void) | null
  onerror: (() => void) | null
  src: string
}

/**
 * 探測底圖主機是否允許跨網域讀取。允許 → 'anonymous'；不允許、逾時 → undefined（一般載入，canvas 會被污染但圖看得到）。
 * 用另一個 Image 探測，不要在圖磚本身換 src 重試。
 */
export function probeCrossOrigin(
  url = BASEMAP_PROBE_URL,
  timeoutMs = 4000,
  // HTMLImageElement 的事件屬性型別帶 this／Event 參數，與測試用的假物件不同；只用到這四個屬性
  makeImage: () => ImageLike = () => new Image() as unknown as ImageLike,
): Promise<'anonymous' | undefined> {
  return new Promise((resolve) => {
    const img = makeImage()
    let done = false
    const finish = (v: 'anonymous' | undefined) => {
      if (done) return
      done = true
      clearTimeout(timer)
      img.onload = img.onerror = null
      resolve(v)
    }
    const timer = setTimeout(() => finish(undefined), timeoutMs)
    img.crossOrigin = 'anonymous'
    img.onload = () => finish('anonymous')
    img.onerror = () => finish(undefined)
    img.src = url
  })
}

export function createBasemapLayer(crossOrigin: 'anonymous' | undefined, key: BasemapKey = 'emap_gray') {
  return new TileLayer({
    properties: { key: 'basemap', title: t('basemap.title') },
    zIndex: 0,
    opacity: basemapDef(key).opacity,
    // 灰階 2026-10-08 實測 z20 有圖、z21 回空
    source: createBasemapSource(key, crossOrigin),
  })
}
