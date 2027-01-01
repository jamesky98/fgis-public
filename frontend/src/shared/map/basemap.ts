// 底圖：國土測繪中心 臺灣通用電子地圖（灰階）EMAP01 等四種（決策紀錄第 14 條；只適用試作階段，正式對外前每一種都要確認授權）。
// 網址、最大級、服務範圍、CORS 探測、自動換底圖、縮圖都在套件 @jamesky98/basemaps（原始碼在 james-toolkit，不要在這裡另寫一份）；
// 這裡只留本站的：畫面文字、預設用灰階、儲存鍵、OpenLayers 圖層。
//
// crossOrigin（CLAUDE.md 第七節）：外部圖磚沒設 crossOrigin，canvas 會被污染，地圖匯出圖片、取像素全部失效且不報錯；
// 污染不可逆，所以要在建立地圖前探測決定。也不能寫死——對方哪天拿掉 CORS 標頭，整張底圖會空白。
import {
  NLSC_EMAP, NLSC_EMAP_GRAY, NLSC_PHOTO, OSM, effectiveBasemap as pickBasemap, findBasemap, probeCrossOrigin as probe, watchTiles,
  readBasemapKey as readKey, thumbUrl, type Basemap, type CrossOrigin,
} from '@jamesky98/basemaps'
import { t } from '@/shared/i18n'
import TileLayer from 'ol/layer/Tile'
import XYZ from 'ol/source/XYZ'

export { probeBasemaps, shownOpacity, tileOf } from '@jamesky98/basemaps'

export type BasemapKey = 'emap_gray' | 'emap' | 'photo' | 'osm'
export type BasemapDef = Basemap<BasemapKey> & { title: string; attribution: string }
/** 可以切換的底圖（瀏覽頁、編輯頁共用）；第一種是預設。opacity 是預設的不透明度，編輯頁可以調 */
export const BASEMAPS: BasemapDef[] = [
  { ...NLSC_EMAP_GRAY, title: t('basemap.emapGray'), attribution: t('basemap.attr.emapGray') },
  { ...NLSC_EMAP, title: t('basemap.emap'), attribution: t('basemap.attr.emap') },
  { ...NLSC_PHOTO, title: t('basemap.photo'), attribution: t('basemap.attr.photo') },
  { ...OSM, title: 'OpenStreetMap', attribution: t('basemap.attr.osm') },
]
export const basemapDef = (key: BasemapKey | undefined): BasemapDef => findBasemap(BASEMAPS, key) as BasemapDef

/** 實際要用的底圖（0133）：畫面中心在臺灣以外、或縮到看全世界時用 OpenStreetMap。只影響畫面，不改使用者的選擇 */
export const effectiveBasemap = (key: BasemapKey | undefined, center: readonly number[] | undefined, zoom: number): BasemapKey =>
  pickBasemap(basemapDef(key), OSM, center, zoom).key

/** 底圖切換選單的縮圖（瀏覽頁，使用者 2026-11-19）：地圖中心那一張圖磚，看到的是「這裡換成這種底圖的樣子」 */
export const basemapThumbUrl = (key: BasemapKey, center: [number, number], zoom: number): string => thumbUrl(basemapDef(key), center, zoom)

/** 瀏覽頁選的底圖存在這台瀏覽器（只是方便，讀不到就用灰階）；編輯頁的在 editSettings.ts 的 Prefs */
export const BROWSE_BASEMAP_STORE = 'fgis.browse.basemap'
export const readBasemapKey = (read: () => string | null): BasemapKey => readKey(BASEMAPS, read)

/** 探測一種底圖的主機能不能跨網域讀取（預設灰階）；要探測全部的用 probeBasemaps，同一台主機只探測一次 */
export const probeCrossOrigin = (url = NLSC_EMAP_GRAY.probeUrl): Promise<CrossOrigin> => probe(url)

/** 一種底圖的圖磚來源；crossOrigin 是那一台主機探測的結果 */
export function createBasemapSource(key: BasemapKey, crossOrigin: CrossOrigin) {
  const d = basemapDef(key)
  return new XYZ({ url: d.url, crossOrigin, maxZoom: d.maxZoom, attributions: d.attribution })
}

export function createBasemapLayer(crossOrigin: CrossOrigin, key: BasemapKey = 'emap_gray') {
  return new TileLayer({
    properties: { key: 'basemap', title: t('basemap.title') },
    zIndex: 0,
    opacity: basemapDef(key).opacity,
    source: createBasemapSource(key, crossOrigin),
  })
}

/** 實際顯示的底圖。failed：本來該用的那一種連不上，暫時用 OSM */
export type ShownBasemap = { key: BasemapKey; failed: boolean }

/** 顯示的和使用者選的不同時，要告訴使用者的原因；相同是空字串 */
export function basemapNote(chosen: BasemapKey, shown: ShownBasemap): string {
  if (shown.key === chosen) return ''
  return shown.failed ? t('basemap.failedOsm') : t('basemap.autoOsm')
}

/**
 * 底圖圖層，以及實際要用哪一種：臺灣以外、底圖服務連不上時用 OSM。onShown 在換掉之後呼叫。
 * 連不上的那一種這次開頁不再用，使用者重新選它時（retry）才再試；OSM 沒有備援，不監看。
 */
export function createBasemapSwitch(
  cors: (key: BasemapKey) => CrossOrigin,
  onShown: (shown: ShownBasemap) => void,
  ...first: Parameters<typeof effectiveBasemap>
) {
  const failed = new Set<BasemapKey>()
  let wanted = first
  const pick = (): ShownBasemap => {
    const key = effectiveBasemap(...wanted)
    return failed.has(key) ? { key: 'osm', failed: true } : { key, failed: false }
  }
  let shown = pick()
  const layer = createBasemapLayer(cors(shown.key), shown.key)
  let stop = () => {}
  const watch = () => {
    stop()
    const { key } = shown
    stop = key === 'osm' ? () => {} : watchTiles(layer.getSource()!, basemapDef(key), () => {
      failed.add(key)
      apply()
    })
  }
  const apply = () => {
    const next = pick()
    if (next.key === shown.key && next.failed === shown.failed) return
    const changed = next.key !== shown.key
    shown = next
    if (changed) {
      layer.setSource(createBasemapSource(next.key, cors(next.key)))
      watch()
    }
    onShown(next)
  }
  watch()
  return {
    layer,
    get shown() { return shown },
    /** 使用者選的、畫面中心、縮放有變時呼叫 */
    update(...args: Parameters<typeof effectiveBasemap>) {
      wanted = args
      apply()
    },
    retry: (key: BasemapKey) => void failed.delete(key),
    dispose: () => stop(),
  }
}
