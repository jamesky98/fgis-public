// 地圖上的資料來源標示（0128，決策紀錄第 47 條）：只列顯示中的圖層用到的來源、OSM 連到授權頁、共用來源的新圖層依顯示中的算。
// 哪個圖層用到哪些來源是資料庫算的（冒煙測試第 333 項），這裡只驗前端怎麼用
import { describe, expect, it } from 'vitest'
import VectorTileLayer from 'ol/layer/VectorTile'
import VectorTileSource from 'ol/source/VectorTile'
import MVT from 'ol/format/MVT'
import { applyAttribution, attributionHtml, FgisMarkControl, loadAttribution, resetAttributionForTest, sourceHtml, tileFunctionOf, type Attribution, type AttributionSource } from './attribution'
import { ogdlNotice } from '@/about/notice'

const src = (code: string, license: string, label: string, labelEn = label): AttributionSource => ({
  code, title: `資料${code}`, titleEn: `Data ${code}`, version: '114 年期末版', url: null, provider: label, providerEn: labelEn,
  year: 2025, license, label, labelEn,
})
const A: Attribution = {
  sources: [src('D01', 'OGDL-Taiwan-1.0', '臺中市政府數位發展局', 'Digital Development Bureau'), src('D03', 'ODbL-1.0', '© OpenStreetMap'),
    src('H01', 'OGDL-Taiwan-1.0', '經濟部水利署', 'Water Resources Agency')],
  layers: { tile_building: ['D01'], tile_landmark_point: ['D01', 'D03'], tile_water_area: ['H01', 'D03'], 'extra:bnd': ['H01'], 'extra:pipe': ['D01'] },
  site: { operator: null, contact: null, sourceUrl: null },
}

describe('attributionHtml', () => {
  it('依代碼排序、去重；OSM 連到授權頁，政府資料連到關於頁；英文介面用英文名稱', () => {
    expect(attributionHtml(['tile_landmark_point', 'tile_building'], A, false)).toEqual([
      '<a href="/about/#sources" target="_blank" rel="noopener">臺中市政府數位發展局</a>',
      '<a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">© OpenStreetMap</a>',
    ])
    // 反過來排：答案不能只是「照圖層的順序」
    expect(attributionHtml(['tile_water_area'], A, true)).toEqual([
      '<a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">© OpenStreetMap</a>',
      '<a href="/about/#sources" target="_blank" rel="noopener">Water Resources Agency</a>',
    ])
    expect(attributionHtml(['tile_transport_line'], A, false)).toEqual([])
  })

  it('文字會跳脫（資料庫的文字不當成 HTML）', () => {
    expect(sourceHtml(src('X', 'OGDL-Taiwan-1.0', '<b>機關</b>'), false)).toContain('&lt;b&gt;機關&lt;/b&gt;')
  })

  it('圖磚網址 → 圖磚函式', () => {
    expect(tileFunctionOf('/tiles/tile_building/{z}/{x}/{y}')).toBe('tile_building')
    expect(tileFunctionOf('https://wmts.nlsc.gov.tw/wmts/EMAP01/{z}')).toBeNull()
    expect(tileFunctionOf(undefined)).toBeNull()
  })
})

describe('applyAttribution', () => {
  const layer = (fn: string, props: Record<string, unknown> = {}, source?: VectorTileSource) => new VectorTileLayer({
    properties: props,
    source: source ?? new VectorTileSource({ format: new MVT(), url: `/tiles/${fn}/{z}/{x}/{y}` }),
  })
  const attrs = (l: VectorTileLayer): string[] => {
    const f = l.getSource()!.getAttributions()
    const v = f ? f({} as never) : []
    return Array.isArray(v) ? v : [v]
  }

  it('每個圖磚來源設自己的；新圖層共用一個來源時只算顯示中的那幾個', () => {
    const bld = layer('tile_building')
    const shared = new VectorTileSource({ format: new MVT(), url: '/tiles/tile_extra/{z}/{x}/{y}' })
    const bnd = layer('tile_extra', { extraCode: 'bnd' }, shared)
    const pipe = layer('tile_extra', { extraCode: 'pipe' }, shared)
    applyAttribution([bld, bnd, pipe], A, false)
    expect(attrs(bld)).toEqual(['<a href="/about/#sources" target="_blank" rel="noopener">臺中市政府數位發展局</a>'])
    expect(attrs(bnd)).toHaveLength(2)
    pipe.setVisible(false)
    expect(attrs(bnd)).toEqual(['<a href="/about/#sources" target="_blank" rel="noopener">經濟部水利署</a>'])
    bnd.setVisible(false)
    expect(attrs(bnd)).toEqual([])
  })
})

describe('loadAttribution', () => {
  it('讀一次就共用；讀不到回 null', async () => {
    resetAttributionForTest()
    let n = 0
    const ok = (async () => (n++, new Response(JSON.stringify(A)))) as typeof fetch
    expect(await loadAttribution(ok)).toEqual(A)
    expect(await loadAttribution(ok)).toEqual(A)
    expect(n).toBe(1)
    resetAttributionForTest()
    expect(await loadAttribution((async () => new Response('', { status: 503 })) as typeof fetch)).toBeNull()
    resetAttributionForTest()
    expect(await loadAttribution((async () => { throw new Error('斷線') }) as typeof fetch)).toBeNull()
    resetAttributionForTest()
  })
})

describe('FgisMarkControl', () => {
  it.skipIf(typeof document === 'undefined')('原始碼網址有設才列', () => {
    const c = new FgisMarkControl()
    const el = (c as unknown as { element: HTMLElement }).element
    expect(el.querySelector('[data-testid=fgis-mark-source]')).toBeNull()
    c.setSourceUrl('https://example.com/fgis')
    expect(el.querySelector<HTMLAnchorElement>('[data-testid=fgis-mark-source]')?.href).toBe('https://example.com/fgis')
    c.setSourceUrl(null)
    expect(el.querySelector('[data-testid=fgis-mark-source]')).toBeNull()
  })
})

describe('ogdlNotice（政府資料開放授權條款附件的顯名聲明）', () => {
  it('三項：機關 年份 名稱與版本、釋出說明、條款網址', () => {
    const s = src('D01', 'OGDL-Taiwan-1.0', '臺中市政府數位發展局', 'Digital Development Bureau')
    expect(ogdlNotice(s, false)).toEqual([
      '臺中市政府數位發展局 2025 資料D01 114 年期末版',
      '此開放資料依政府資料開放授權條款 (Open Government Data License) 進行公眾釋出，使用者於遵守本條款各項規定之前提下，得利用之。',
      '政府資料開放授權條款：https://data.gov.tw/license',
    ])
    const en = ogdlNotice({ ...s, version: null, year: null }, true)
    expect(en[0]).toBe('Digital Development Bureau Data D01')
    expect(en[2]).toBe('Open Government Data License: https://data.gov.tw/license')
  })
})
