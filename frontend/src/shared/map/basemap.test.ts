import { afterEach, describe, expect, it, vi } from 'vitest'
import XYZ from 'ol/source/XYZ'
import { BASEMAPS, basemapDef, basemapNote, createBasemapLayer, createBasemapSource, createBasemapSwitch, effectiveBasemap, probeBasemaps, probeCrossOrigin, basemapThumbUrl, readBasemapKey, tileOf } from './basemap'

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

describe('createBasemapSwitch：臺灣以外、底圖服務連不上時用 OSM', () => {
  const TAICHUNG = [120.68, 24.14], TOKYO = [139.767, 35.681]
  /** 確認用的那張圖磚（套件的 watchTiles）成不成功 */
  let serviceUp = false
  const start = (key: 'emap_gray' | 'photo' | 'osm' = 'emap_gray', center = TAICHUNG) => {
    vi.stubGlobal('Image', class {
      onload: (() => void) | null = null
      onerror: (() => void) | null = null
      set src(_: string) { queueMicrotask(() => (serviceUp ? this.onload : this.onerror)?.()) }
    })
    const onShown = vi.fn()
    const s = createBasemapSwitch((k) => (k === 'osm' ? undefined : 'anonymous'), onShown, key, center, 15)
    const source = () => s.layer.getSource() as XYZ
    const tilesFail = async () => {
      const src = source()
      for (let i = 0; i < 2; i++) src.dispatchEvent('tileloaderror')
      await new Promise((r) => setTimeout(r))
    }
    return { s, onShown, tilesFail, source, url: () => source().getUrls()![0], cors: () => (source() as unknown as { crossOrigin: unknown }).crossOrigin }
  }

  it('連不上：換成 OSM（用 OSM 主機的探測結果），通知一次；移動地圖不換回來', async () => {
    serviceUp = false
    const m = start()
    expect([m.s.shown, m.cors()]).toEqual([{ key: 'emap_gray', failed: false }, 'anonymous'])
    await m.tilesFail()
    expect(m.onShown.mock.calls).toEqual([[{ key: 'osm', failed: true }]])
    expect([m.url(), m.cors()]).toEqual([basemapDef('osm').url, null])
    m.s.update('emap_gray', [121, 24], 12)
    expect(m.s.shown).toEqual({ key: 'osm', failed: true })
    expect(m.onShown).toHaveBeenCalledTimes(1)
  })
  it('服務正常、只是這裡沒有圖（灰階在海上）：不換', async () => {
    serviceUp = true
    const m = start()
    await m.tilesFail()
    expect(m.s.shown).toEqual({ key: 'emap_gray', failed: false })
    expect(m.onShown).not.toHaveBeenCalled()
  })
  it('換選別種：那一種照樣試；重新選連不上的那一種（retry）才再試', async () => {
    serviceUp = false
    const m = start()
    await m.tilesFail()
    m.s.update('photo', TAICHUNG, 15)
    expect(m.s.shown).toEqual({ key: 'photo', failed: false })
    m.s.update('emap_gray', TAICHUNG, 15)
    expect(m.s.shown).toEqual({ key: 'osm', failed: true })
    m.s.retry('emap_gray')
    m.s.update('emap_gray', TAICHUNG, 15)
    expect(m.s.shown).toEqual({ key: 'emap_gray', failed: false })
    // 換過來源之後也有監看
    await m.tilesFail()
    expect(m.s.shown).toEqual({ key: 'osm', failed: true })
  })
  it('連不上之後移到國外再回來：都是 OSM，不重建來源，但原因跟著變', async () => {
    serviceUp = false
    const m = start()
    await m.tilesFail()
    const src = m.source()
    m.s.update('emap_gray', TOKYO, 15)
    m.s.update('emap_gray', TAICHUNG, 15)
    expect(m.onShown.mock.calls.slice(1)).toEqual([[{ key: 'osm', failed: false }], [{ key: 'osm', failed: true }]])
    expect(m.source()).toBe(src)
  })
  it('國外開頁就是 OSM；OSM 沒有備援，失敗也不變；移回臺灣換成選的', async () => {
    serviceUp = false
    const m = start('photo', TOKYO)
    expect([m.s.shown, m.url()]).toEqual([{ key: 'osm', failed: false }, basemapDef('osm').url])
    await m.tilesFail()
    expect(m.onShown).not.toHaveBeenCalled()
    m.s.update('photo', TAICHUNG, 15)
    expect([m.s.shown, m.url()]).toEqual([{ key: 'photo', failed: false }, basemapDef('photo').url])
  })
  it('離開頁面、換掉來源之後才失敗：不理會', async () => {
    serviceUp = false
    const gone = start()
    gone.s.dispose()
    await gone.tilesFail()
    const moved = start()
    const old = moved.source()
    moved.s.update('photo', TAICHUNG, 15)
    for (let i = 0; i < 2; i++) old.dispatchEvent('tileloaderror')
    await new Promise((r) => setTimeout(r))
    expect([gone.s.shown.key, moved.s.shown.key]).toEqual(['emap_gray', 'photo'])
    moved.s.update('emap_gray', TAICHUNG, 15)
    expect(moved.s.shown).toEqual({ key: 'emap_gray', failed: false })
  })
  it('提示：和選的相同就沒有；連不上與臺灣以外是不同的說明', () => {
    expect(basemapNote('photo', { key: 'photo', failed: false })).toBe('')
    expect(basemapNote('osm', { key: 'osm', failed: false })).toBe('')
    expect(basemapNote('photo', { key: 'osm', failed: true })).toContain('連不上')
    expect(basemapNote('photo', { key: 'osm', failed: false })).toContain('臺灣以外')
  })
})
