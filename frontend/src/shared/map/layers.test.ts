import { afterEach, describe, expect, it } from 'vitest'
import type { Style } from 'ol/style'
import { setMessagesForTest } from '@/shared/i18n'
import { ALL_LAYERS, LAYER_GROUPS, MVT_LAYER_PROP, PICK_ORDER, createExtraLayers, createTileLayers, defaultGroupOn, extraLayerDefs, layerVisibility, pickRank, sensitiveTileUrl, setSensitiveTiles, stackZIndex, type LayerKey } from './layers'
import Feature from 'ol/Feature'
import Point from 'ol/geom/Point'
import type { MapLayerDef } from './mapStyle'
import { overlapItems } from './overlap'

describe('圖層依主要分類分（0032，決策紀錄第 20 條補充 B 方案）', () => {
  it('每個圖磚圖層恰好屬於一個開關；點選順序涵蓋全部圖層（名稱圖層除外：點到名稱查的是中心線，0049）', () => {
    expect(new Set(ALL_LAYERS).size).toBe(ALL_LAYERS.length)
    expect(ALL_LAYERS).toHaveLength(11)
    expect([...PICK_ORDER].sort()).toEqual(ALL_LAYERS.filter((k) => !k.endsWith('_label')).sort())
  })
  it('一個開關控制該分類的點、線、面；沒給的預設顯示', () => {
    const v = layerVisibility({ transport: false })
    expect([v.transport_line, v.transport_area]).toEqual([false, false])
    expect([v.water_area, v.landmark_point, v.landmark_area, v.building]).toEqual([true, true, true, true])
    expect(LAYER_GROUPS.find((g) => g.key === 'water')!.layers).toEqual(['water_area', 'water_single', 'water_label'])
  })
})

describe('形狀與中心線分開（0049，第 23 條）', () => {
  it('中心線預設關閉；形狀（面、單線、名稱）預設開', () => {
    const v = layerVisibility({})
    expect([v.transport_line, v.water_line]).toEqual([false, false])
    expect([v.transport_area, v.transport_single, v.transport_label, v.water_area, v.water_single, v.water_label]).toEqual([true, true, true, true, true, true])
  })
  it('打開中心線才顯示；關掉上一層（交通），中心線也跟著不見', () => {
    expect(layerVisibility({ water_center: true }).water_line).toBe(true)
    const v = layerVisibility({ transport: false, transport_center: true })
    expect([v.transport_line, v.transport_area, v.transport_label]).toEqual([false, false, false])
  })
  it('名稱圖層與中心線共用一個圖磚來源；點名稱時查的是中心線', () => {
    const layers = createTileLayers({ styles: {} })
    expect(layers.water_label.getSource()).toBe(layers.water_line.getSource())
    expect(layers.transport_label.getSource()).toBe(layers.transport_line.getSource())
    expect(layers.water_single.getSource()).not.toBe(layers.water_line.getSource())
    expect([layers.water_label.get('key'), layers.transport_label.get('key'), layers.water_single.get('key')]).toEqual(['water_line', 'transport_line', 'water_single'])
    expect(defaultGroupOn()).toMatchObject({ transport: true, transport_center: false, water_center: false })
  })
})

describe('地標的區塊範圍子開關（使用者 2026-11-30）', () => {
  it('預設顯示；可以只關區塊範圍，地標點照舊', () => {
    expect([layerVisibility({}).landmark_point, layerVisibility({}).landmark_area]).toEqual([true, true])
    const v = layerVisibility({ landmark_area: false })
    expect([v.landmark_point, v.landmark_area]).toEqual([true, false])
  })
  it('關掉地標，區塊範圍跟著不見（子開關開著也一樣）', () => {
    const v = layerVisibility({ landmark: false, landmark_area: true })
    expect([v.landmark_point, v.landmark_area]).toEqual([false, false])
    const g = LAYER_GROUPS.find((x) => x.key === 'landmark_area')!
    expect([g.parent, g.layers]).toEqual(['landmark', ['landmark_area']])
    // 子開關緊接在上一層後面（清單照順序畫，縮排在地標底下）
    expect(LAYER_GROUPS.findIndex((x) => x.key === 'landmark_area')).toBe(LAYER_GROUPS.findIndex((x) => x.key === 'landmark') + 1)
  })
})

describe('套疊順序由後台的圖層清單決定（0072，決策紀錄第 33 條）', () => {
  const builtin = (code: string, order: number): MapLayerDef => ({ code, name: code, order, defaultOn: true, builtin: true, mains: [] })
  const BUILTIN = [builtin('water_area', 10), builtin('landmark_area', 20), builtin('building', 30), builtin('transport', 40), builtin('water_line', 50), builtin('landmark_point', 60)]
  const bnd: MapLayerDef = { code: 'boundary', name: '界線', order: 55, defaultOn: true, builtin: false, mains: ['BND'] }

  it('沒給清單（舊版後端）：照 0032 的疊放；點選先點、再線、再面，與原本的點選順序只差在兩種單線之間；全部在編輯頁自己的圖層（30 起）底下', () => {
    const z = stackZIndex(undefined).tiles
    const GEOM: Record<string, 'point' | 'line' | 'area'> = { landmark_point: 'point', water_line: 'line', transport_line: 'line', water_single: 'line', transport_single: 'line' }
    const ranked = [...PICK_ORDER].sort((a, b) => pickRank({ geom: GEOM[a] ?? 'area', zIndex: z[a] }) - pickRank({ geom: GEOM[b] ?? 'area', zIndex: z[b] }))
    const swapSingles = (l: LayerKey[]) => l.map((k) => (k === 'water_single' ? 'transport_single' : k === 'transport_single' ? 'water_single' : k))
    expect(ranked).toEqual(swapSingles(PICK_ORDER))
    expect(z.transport_label).toBeGreaterThan(z.transport_line)
    expect(z.water_label).toBeGreaterThan(z.water_line)
    expect(Math.max(...Object.values(z))).toBeLessThan(30)
    expect(Math.min(...Object.values(z))).toBeGreaterThan(0)
  })
  it('點選的排序一定是 0 以上（重疊清單把負數當成不能選）：點、線、面都列得出來，點在最前面', () => {
    // 2026-11-02 實機：原本寫成「類別×1000 − zIndex」，點是負數，瀏覽頁點地標時清單只剩交通單線
    const z = stackZIndex(undefined).tiles
    const cands = [
      { id: 2, geom: 'line' as const, zIndex: z.transport_single },
      { id: 1, geom: 'point' as const, zIndex: z.landmark_point },
      { id: 3, geom: 'area' as const, zIndex: z.building },
    ]
    const items = overlapItems<(typeof cands)[number]>(cands, { featureId: (c) => c.id, rank: pickRank, name: () => null, layerName: () => '' })
    expect(items.map((i) => i.featureId)).toEqual([1, 2, 3])
    for (const c of cands) expect(pickRank(c)).toBeGreaterThanOrEqual(0)
  })
  it('新圖層（界線）的面排在內建圖層的面之後，不論疊放順序（使用者 2026-11-10）；線照舊依疊放順序', () => {
    // NAS 的實際順序：界線（60）疊在交通（40）、建物（30）之上；2026-11-10 實機點建物、道路面都先選到村里
    for (const order of [60, 5]) {
      const s = stackZIndex([...BUILTIN, { ...bnd, order }])
      const cands = [
        { id: 1, geom: 'area' as const, zIndex: s.extra.boundary, layer: 'extra_feature' },
        { id: 2, geom: 'area' as const, zIndex: s.tiles.building, layer: 'building' },
        { id: 3, geom: 'area' as const, zIndex: s.tiles.transport_area, layer: 'transport_area' },
        { id: 4, geom: 'area' as const, zIndex: s.tiles.water_area, layer: 'water_area' },
      ]
      const items = overlapItems<(typeof cands)[number]>(cands, { featureId: (c) => c.id, rank: pickRank, name: () => null, layerName: () => '' })
      expect(items.map((i) => i.featureId).at(-1)).toBe(1)
      // 內建的面之間照疊放順序：交通在建物之上、建物在水系面之上
      expect(items.map((i) => i.featureId).slice(0, 3)).toEqual([3, 2, 4])
    }
    const s = stackZIndex([...BUILTIN, { ...bnd, order: 60 }])
    const line = pickRank({ geom: 'line', zIndex: s.extra.boundary, layer: 'extra_feature' })
    expect(line).toBeLessThan(pickRank({ geom: 'line', zIndex: s.tiles.transport_line, layer: 'transport_line' }))
  })
  it('新圖層插在它的順序：界線（55）在水系線（50）之上、地標點（60）之下', () => {
    const z = stackZIndex([...BUILTIN, bnd])
    expect(z.extra.boundary).toBeGreaterThan(z.tiles.water_label)
    expect(z.extra.boundary).toBeLessThan(z.tiles.landmark_point)
    expect(Math.max(...Object.values(z.tiles), z.extra.boundary)).toBeLessThan(30)
  })
  it('所有圖層一起重排：反過來排，地標點到最下面、水系面到最上面；內建圖層裡的幾層照原本的相對順序', () => {
    const rev = BUILTIN.map((d) => ({ ...d, order: 100 - d.order }))
    const z = stackZIndex(rev).tiles
    expect(z.landmark_point).toBeLessThan(z.water_area)
    expect(z.water_single).toBeGreaterThan(z.water_area)
    expect(z.transport_label).toBeGreaterThan(z.transport_area)
  })
  it('層數很多也不會超過 30', () => {
    const many = [...BUILTIN, ...Array.from({ length: 30 }, (_, i) => ({ ...bnd, code: `x${i}`, order: 100 + i }))]
    const z = stackZIndex(many)
    expect(Math.max(...Object.values(z.tiles), ...Object.values(z.extra))).toBeLessThan(30)
  })
  it('新圖層共用一個圖磚來源；每個圖層只畫自己的 MVT 圖層；點選時查 extra_feature、名稱是圖層名稱', () => {
    const ctl: MapLayerDef = { ...bnd, code: 'control', name: '控制點', order: 65, mains: ['CTL'] }
    const style = { styles: { 'bnd.point': { kind: 'symbol' as const, style: { icon: 'dot', color: '#7048a8' } } }, layers: [...BUILTIN, bnd, ctl] }
    expect(extraLayerDefs(style.layers).map((d) => d.code)).toEqual(['boundary', 'control'])
    const x = createExtraLayers(style)
    expect(x.boundary.getSource()).toBe(x.control.getSource())
    expect([x.boundary.get('key'), x.boundary.get('title'), x.control.get('title')]).toEqual(['extra_feature', '界線', '控制點'])
    expect(x.control.getZIndex()).toBeGreaterThan(x.boundary.getZIndex()!)
    const f = new Feature({ geometry: new Point([0, 0]), style_key: 'bnd.point', [MVT_LAYER_PROP]: 'boundary' })
    const styleOf = (l: (typeof x)['boundary']) => (l.getStyleFunction()!(f, 1) as unknown[]).length
    expect(styleOf(x.boundary)).toBeGreaterThan(0)
    expect(styleOf(x.control)).toBe(0)
    // 沒有新圖層：不建來源（不多打一支圖磚）
    expect(createExtraLayers({ styles: {}, layers: BUILTIN })).toEqual({})
  })
  it('篩選第二期：淡化的圖徵改畫淡化的樣式（不畫原本的圖示、名稱），名稱圖層什麼都不畫；不淡化的照原本', () => {
    const style = { styles: { 'bnd.point': { kind: 'symbol' as const, style: { icon: 'dot', color: '#7048a8' } } }, layers: [...BUILTIN, bnd] }
    const f = new Feature({ geometry: new Point([0, 0]), style_key: 'bnd.point', [MVT_LAYER_PROP]: 'boundary', id: 5 })
    const g = new Feature({ geometry: new Point([0, 0]), style_key: 'bnd.point', [MVT_LAYER_PROP]: 'boundary', id: 6 })
    const dim = (x: Feature) => x.get('id') === 5
    const plain = createExtraLayers(style).boundary.getStyleFunction()!(g, 1)
    const x = createExtraLayers(style, dim as never).boundary.getStyleFunction()!
    expect(x(g, 1)).toEqual(plain)
    expect(x(f, 1)).not.toEqual(plain)
    expect((x(f, 1) as unknown[]).length).toBe(1)
    const t = createTileLayers(style, dim as never)
    expect(t.transport_label.getStyleFunction()!(f, 1)).toEqual([])
    expect((t.landmark_point.getStyleFunction()!(f, 1) as unknown[]).length).toBe(1)
  })
})

describe('圖層的名稱依介面語言（0107）', () => {
  const style = { styles: { 'lmk.p': { kind: 'symbol', style: { icon: 'dot', color: '#123456' } } } } as never
  const textOf = (fn: ReturnType<ReturnType<typeof createTileLayers>['landmark_point']['getStyleFunction']>) => {
    const out = fn!(new Feature({ geometry: new Point([0, 0]), style_key: 'lmk.p', label: '臺中車站', label_en: 'Taichung Station' }), 1) as Style[]
    return out.find((x) => x.getText())?.getText()?.getText()
  }
  afterEach(() => setMessagesForTest('zh-TW', {}))

  it('英文介面：地標點、交通名稱標英文名稱；其他語言標主要名稱', () => {
    setMessagesForTest('en', {})
    const en = createTileLayers(style)
    expect(textOf(en.landmark_point.getStyleFunction())).toBe('Taichung Station')
    expect(textOf(en.transport_label.getStyleFunction())).toBe('Taichung Station')
    setMessagesForTest('zh-TW', {})
    expect(textOf(createTileLayers(style).landmark_point.getStyleFunction())).toBe('臺中車站')
  })
})

describe('機敏圖磚（0118；決策紀錄第 44 條 P3）', () => {
  it('公開圖磚的網址換成同一個來源的機敏圖磚', () => {
    expect(sensitiveTileUrl('/tiles/tile_building/16/54738/28237')).toBe('/tiles-r/tile_r_building/16/54738/28237')
    expect(sensitiveTileUrl('http://localhost:5174/tiles/tile_extra/12/3/4')).toBe('http://localhost:5174/tiles-r/tile_r_extra/12/3/4')
    expect(sensitiveTileUrl('/tiles/catalog')).toBeNull()
    expect(sensitiveTileUrl('/geoserver/x/1/2/3')).toBeNull()
  })

  it('打開：每個來源換一次載入函式（共用的來源只換一次）；關掉換回原本的', () => {
    const t = createTileLayers({ styles: {} })
    const all = Object.values(t)
    const sources = [...new Set(all.map((l) => l.getSource()!))]
    expect(sources.length).toBeLessThan(all.length) // 名稱圖層與中心線共用來源
    const orig = sources.map((s) => s.getTileLoadFunction())
    setSensitiveTiles(all, true)
    sources.forEach((s, i) => expect(s.getTileLoadFunction()).not.toBe(orig[i]))
    const merged = sources[0].getTileLoadFunction()
    sources.forEach((s) => expect(s.getTileLoadFunction()).toBe(merged))
    setSensitiveTiles(all, true) // 再開一次不變
    expect(sources[0].getTileLoadFunction()).toBe(merged)
    setSensitiveTiles(all, false)
    sources.forEach((s, i) => expect(s.getTileLoadFunction()).toBe(orig[i]))
  })

  describe('併在一起的載入', () => {
    const realFetch = globalThis.fetch
    afterEach(() => { globalThis.fetch = realFetch })
    // 假的圖磚：記下 onLoad／onError；格式把內容（文字）當成一個圖徵
    function fakeTile() {
      const r: { loaded: unknown[] | null; error: boolean; loader?: (e: number[], res: number, p: string) => void } = { loaded: null, error: false }
      const tile = {
        setLoader: (fn: typeof r.loader) => { r.loader = fn },
        getFormat: () => ({ readFeatures: (buf: ArrayBuffer) => [new TextDecoder().decode(buf)], readProjection: () => 'tile-pixels' }),
        onLoad: (f: unknown[]) => { r.loaded = f },
        onError: () => { r.error = true },
      }
      return { tile, r }
    }
    const respond = (map: Record<string, [number, string?]>) => {
      globalThis.fetch = (async (u: string) => {
        const [status, body] = map[u] ?? [404]
        return new Response(status === 204 ? null : body ?? '', { status })
      }) as typeof fetch
    }
    const run = async (map: Record<string, [number, string?]>) => {
      respond(map)
      const t = createTileLayers({ styles: {} })
      setSensitiveTiles(Object.values(t), true)
      const load = t.building.getSource()!.getTileLoadFunction()
      const { tile, r } = fakeTile()
      load(tile as never, '/tiles/tile_building/16/1/2')
      r.loader!([0, 0, 1, 1], 1, 'EPSG:3857')
      await new Promise((ok) => setTimeout(ok, 0))
      return r
    }
    const PUB = '/tiles/tile_building/16/1/2'
    const SEN = '/tiles-r/tile_r_building/16/1/2'
    it('公開與機敏的圖徵併在一起', async () => {
      expect((await run({ [PUB]: [200, '公開'], [SEN]: [200, '機敏'] })).loaded).toEqual(['公開', '機敏'])
    })
    it('機敏的取不到（沒登入、沒權限、伺服器錯）：公開的照樣畫', async () => {
      for (const s of [401, 403, 500]) expect((await run({ [PUB]: [200, '公開'], [SEN]: [s] })).loaded).toEqual(['公開'])
    })
    it('空圖磚（204）不算錯；公開的取不到才算這張圖磚失敗', async () => {
      expect((await run({ [PUB]: [204], [SEN]: [200, '機敏'] })).loaded).toEqual(['機敏'])
      const bad = await run({ [PUB]: [500], [SEN]: [200, '機敏'] })
      expect(bad.error).toBe(true)
      expect(bad.loaded).toBeNull()
    })
  })
})
