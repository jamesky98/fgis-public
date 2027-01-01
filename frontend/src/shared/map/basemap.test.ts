import { afterEach, describe, expect, it, vi } from 'vitest'
import XYZ from 'ol/source/XYZ'
import { BASEMAPS, basemapDef, createBasemapLayer, createBasemapSource, effectiveBasemap, probeBasemaps, probeCrossOrigin, basemapThumbUrl, readBasemapKey, tileOf } from './basemap'

// 探測的規則（逾時、失敗、先設 crossOrigin）在套件 @jamesky98/basemaps 測；這裡只測本站接得對
class FakeImage {
  static urls: string[] = []
  crossOrigin: string | null = null
  onload: (() => void) | null = null
  onerror: (() => void) | null = null
  set src(url: string) {
    FakeImage.urls.push(url)
    queueMicrotask(() => (url.includes('nlsc') ? this.onload : this.onerror)?.())
  }
}
afterEach(() => vi.unstubAllGlobals())

describe('探測圖磚主機', () => {
  it('同一台主機只探測一次，四種底圖都有結果；單獨探測時預設灰階', async () => {
    vi.stubGlobal('Image', FakeImage)
    FakeImage.urls = []
    expect(await probeBasemaps(BASEMAPS)).toEqual({ emap_gray: 'anonymous', emap: 'anonymous', photo: 'anonymous', osm: undefined })
    expect(FakeImage.urls).toEqual([basemapDef('emap_gray').probeUrl, basemapDef('osm').probeUrl])
    expect(await probeCrossOrigin()).toBe('anonymous')
    expect(FakeImage.urls[2]).toBe(basemapDef('emap_gray').probeUrl)
    expect(await probeCrossOrigin(basemapDef('osm').probeUrl)).toBeUndefined()
  })
})

describe('createBasemapLayer', () => {
  it('灰階 EMAP01、不透明度 0.6、依探測結果設 crossOrigin', () => {
    const withCors = createBasemapLayer('anonymous')
    expect(withCors.getOpacity()).toBe(0.6)
    const src = withCors.getSource() as XYZ
    const url = src.getUrls()![0]
    expect(url).toContain('/EMAP01/')
    // WMTS 的順序是 z／y（列）／x（行），寫反了圖磚會錯位
    expect(url).toMatch(/\{z\}\/\{y\}\/\{x\}$/)
    expect((src as unknown as { crossOrigin: unknown }).crossOrigin).toBe('anonymous')
    const noCors = createBasemapLayer(undefined).getSource() as XYZ
    expect((noCors as unknown as { crossOrigin: unknown }).crossOrigin).toBeNull()
  })

  it('底圖在最下層（zIndex 低於三個圖磚圖層）', () => {
    expect(createBasemapLayer(undefined).getZIndex()).toBeLessThan(10)
  })
})

describe('可切換的底圖（使用者 2026-10-20）', () => {
  it('四種底圖；國土測繪中心是 z／y／x、OSM 是 z／x／y（寫反了圖磚會錯位）', () => {
    expect(BASEMAPS.map((b) => b.key)).toEqual(['emap_gray', 'emap', 'photo', 'osm'])
    for (const b of BASEMAPS.filter((x) => x.url.includes('nlsc'))) expect(b.url).toMatch(/GoogleMapsCompatible\/\{z\}\/\{y\}\/\{x\}$/)
    expect(basemapDef('osm').url).toMatch(/\/\{z\}\/\{x\}\/\{y\}\.png$/)
    expect(basemapDef('photo').url).toContain('/PHOTO2/')
    expect(basemapDef('emap').url).toContain('/EMAP/')
    // 2026-10-20 實測：OSM 到 z19、國土測繪中心到 z20
    expect([basemapDef('osm').maxZoom, basemapDef('photo').maxZoom]).toEqual([19, 20])
  })
  it('縮圖：地圖中心那一張圖磚；國土測繪中心 z／y／x、OSM z／x／y；級數捨去、不超過最大級', () => {
    // 臺中車站 z7 是 (x 106, y 55)：與探測圖同一張（x、y 不同，寫反了看得出來）
    expect(tileOf(120.6869, 24.1373, 7)).toEqual({ z: 7, x: 106, y: 55 })
    const c: [number, number] = [120.6869, 24.1373]
    expect(basemapThumbUrl('emap_gray', c, 7.9)).toBe('https://wmts.nlsc.gov.tw/wmts/EMAP01/default/GoogleMapsCompatible/7/55/106')
    expect(basemapThumbUrl('osm', c, 7.2)).toBe('https://tile.openstreetmap.org/7/106/55.png')
    // z16：x 是 floor((300.6869/360)·65536)
    const t16 = tileOf(120.6869, 24.1373, 16)
    expect(t16.x).toBe(Math.floor((300.6869 / 360) * 65536))
    expect(basemapThumbUrl('photo', c, 16.5)).toBe(`https://wmts.nlsc.gov.tw/wmts/PHOTO2/default/GoogleMapsCompatible/16/${t16.y}/${t16.x}`)
    // OSM 只到 z19；瀏覽頁最大 20
    expect(basemapThumbUrl('osm', c, 20)).toMatch(/^https:\/\/tile\.openstreetmap\.org\/19\//)
    expect(basemapThumbUrl('emap', c, 20)).toContain('/GoogleMapsCompatible/20/')
    // 超出範圍夾在邊上
    expect(tileOf(180, -85.1, 2)).toEqual({ z: 2, x: 3, y: 3 })
  })
  it('瀏覽頁記住的底圖：認得的照用，不認得、讀不到（私密視窗丟例外）退回灰階', () => {
    expect(readBasemapKey(() => 'photo')).toBe('photo')
    expect(readBasemapKey(() => 'osm')).toBe('osm')
    expect(readBasemapKey(() => null)).toBe('emap_gray')
    expect(readBasemapKey(() => 'google')).toBe('emap_gray')
    expect(readBasemapKey(() => { throw new Error('SecurityError') })).toBe('emap_gray')
  })
  it('名稱與來源標示各自對應（寫錯會標成別家的底圖），圖磚來源帶著標示與最大級', () => {
    expect(BASEMAPS.map((b) => [b.title, b.attribution])).toEqual([
      ['電子地圖（灰階）', '底圖：內政部國土測繪中心 臺灣通用電子地圖（灰階）'], ['電子地圖（彩色）', '底圖：內政部國土測繪中心 臺灣通用電子地圖'],
      ['正射影像', '底圖：內政部國土測繪中心 正射影像'], ['OpenStreetMap', '底圖：© OpenStreetMap 貢獻者'],
    ])
    const s = createBasemapSource('osm', 'anonymous')
    expect(s.getAttributions()?.(undefined as never)).toEqual(['底圖：© OpenStreetMap 貢獻者'])
    expect(s.getTileGrid()?.getMaxZoom()).toBe(19)
  })
  it('建立時用指定的底圖與它的預設不透明度；不認得的 key 退回灰階', () => {
    const l = createBasemapLayer('anonymous', 'photo')
    expect((l.getSource() as XYZ).getUrls()?.[0]).toContain('/PHOTO2/')
    expect(l.getOpacity()).toBe(1)
    expect(basemapDef('nope' as never).key).toBe('emap_gray')
    expect((createBasemapSource('osm', undefined) as unknown as { crossOrigin: unknown }).crossOrigin).toBeNull()
  })
})

describe('effectiveBasemap：臺灣以外自動用 OSM（0133）', () => {
  it('臺灣（含金門、馬祖）照使用者選的；國外、縮到看全世界時用 OSM；選 OSM 的不變', () => {
    expect(effectiveBasemap('photo', [120.68, 24.14], 15)).toBe('photo')
    expect(effectiveBasemap(undefined, [118.32, 24.43], 12)).toBe('emap_gray')
    expect(effectiveBasemap('emap', [119.95, 26.16], 12)).toBe('emap')
    for (const c of [[139.767, 35.681], [-0.12, 51.5], [120.68, -24.14], [-120.68, 24.14], [114.17, 22.3], [121, 14.6], [121.47, 31.23]]) expect(effectiveBasemap('emap', c, 15)).toBe('osm')
    expect(effectiveBasemap('emap_gray', [120.68, 24.14], 6)).toBe('emap_gray')
    expect(effectiveBasemap('emap_gray', [120.68, 24.14], 5.9)).toBe('osm')
    expect(effectiveBasemap('osm', [120.68, 24.14], 15)).toBe('osm')
    expect(effectiveBasemap('emap', undefined, 3)).toBe('emap')
  })
})
