import { describe, expect, it, vi } from 'vitest'
import Feature from 'ol/Feature'
import Point from 'ol/geom/Point'
import Polygon from 'ol/geom/Polygon'
import LineString from 'ol/geom/LineString'
import type { Style } from 'ol/style'
import { createStyleFunction, iconRadius, pickLabel, landmarkRenderOrder, lineDash, MISSING_COLOR, withOpacity } from './featureStyle'
import type { MapStyleConfig } from './mapStyle'

const config: MapStyleConfig = {
  styles: {
    'bld.default': { kind: 'fill', style: { fill: '#d9d0c9', stroke: '#b5a99f', strokeWidth: 0.5 } },
    'lmk.point.major': { kind: 'symbol', style: { icon: 'star', color: '#c0392b', text: { color: '#1f2933', halo: '#ffffff', size: 13 } } },
    'lmk.point.default': { kind: 'symbol', style: { icon: 'dot', color: '#5b6b7b' } },
    'trn.road': { kind: 'line', style: { stroke: '#e0a43a', strokeWidth: 2 } },
  },
}

const point = (props: Record<string, unknown>) => new Feature({ geometry: new Point([0, 0]), ...props })
const polygon = (props: Record<string, unknown>) =>
  new Feature({ geometry: new Polygon([[[0, 0], [1, 0], [1, 1], [0, 0]]]), ...props })

describe('createStyleFunction', () => {
  const fn = createStyleFunction(config)

  it('面：依 style_key 套用填色與邊線', () => {
    const [s] = fn(polygon({ style_key: 'bld.default' })) as Style[]
    expect(s.getFill()?.getColor()).toBe('#d9d0c9')
    expect(s.getStroke()?.getColor()).toBe('#b5a99f')
  })

  it('沒有 label 屬性就不產生文字樣式（標不標名稱由資料庫決定）', () => {
    expect(fn(point({ style_key: 'lmk.point.major' }))).toHaveLength(1)
    expect(fn(point({ style_key: 'lmk.point.major', label: '' }))).toHaveLength(1)
  })

  it('有 label 就加文字，字色與外框取自樣式表', () => {
    const styles = fn(point({ style_key: 'lmk.point.major', label: '臺中車站' })) as Style[]
    expect(styles).toHaveLength(2)
    const text = styles[1].getText()!
    expect(text.getText()).toBe('臺中車站')
    expect(text.getFill()?.getColor()).toBe('#1f2933')
    expect(text.getStroke()?.getColor()).toBe('#ffffff')
    expect(text.getOffsetY()).toBeLessThan(0) // 點的名稱放在點上方
  })

  it('點的名稱不壓到自己的圖示（圖示是障礙物，壓到就會被藏掉）', () => {
    // 文字以下緣對齊；OpenLayers 的避讓範圍是文字框再往外加「整個外框寬」，
    // 所以下緣（offsetY＋外框寬）要在圖示上緣（-半徑）之上。精選與一般、各種圖示都要成立。
    // 瀏覽器實測（2026-10-08）：只差 1～2 px 也會讓 z15 的名稱全部消失
    for (const [key, icon] of [['lmk.point.major', 'star'], ['lmk.point.default', 'dot']] as const) {
      for (const featured of [false, true]) {
        const styles = fn(point({ style_key: key, label: 'A', is_featured: featured })) as Style[]
        const text = styles[1].getText()!
        expect(text.getTextBaseline(), `${icon} featured=${featured}`).toBe('bottom')
        const textBottom = text.getOffsetY()! + text.getStroke()!.getWidth()!
        expect(textBottom, `${icon} featured=${featured}`).toBeLessThan(-iconRadius(icon, featured))
      }
    }
  })

  it('面的名稱置中，不偏移', () => {
    const styles = fn(polygon({ style_key: 'bld.default', label: '某某大樓' })) as Style[]
    expect(styles[1].getText()!.getOffsetY()).toBe(0)
  })

  it('精選地標的圖示較大，名稱用粗體', () => {
    const normal = (fn(point({ style_key: 'lmk.point.default', label: 'A' })) as Style[])
    const featured = (fn(point({ style_key: 'lmk.point.default', label: 'A', is_featured: true })) as Style[])
    const r = (s: Style) => (s.getImage() as unknown as { getRadius(): number }).getRadius()
    expect(r(featured[0])).toBeGreaterThan(r(normal[0]))
    expect(featured[1].getText()!.getFont()).toMatch(/^bold /)
    expect(normal[1].getText()!.getFont()).not.toMatch(/^bold /)
  })

  it('樣式表裡沒有的 style_key 畫成洋紅色，不會默默看不見', () => {
    const [p] = fn(point({ style_key: 'no.such.key' })) as Style[]
    expect((p.getImage() as unknown as { getFill(): { getColor(): string } }).getFill().getColor()).toBe(MISSING_COLOR)
    const [a] = fn(polygon({ style_key: 'no.such.key' })) as Style[]
    expect(a.getFill()?.getColor()).toBe(MISSING_COLOR)
  })

  it('圖示不參與避讓：不被藏起來，也不擋別人的名稱（瀏覽器實測 z14 名稱曾因此全部消失）', () => {
    for (const key of ['lmk.point.major', 'lmk.point.default']) {
      for (const featured of [false, true]) {
        const [s] = fn(point({ style_key: key, is_featured: featured })) as Style[]
        expect(s.getImage()!.getDeclutterMode(), `${key} featured=${featured}`).toBe('none')
      }
    }
  })

  it('同一個 style_key 的幾何樣式重複使用（不為每個圖徵新建）', () => {
    const a = fn(point({ style_key: 'lmk.point.major' })) as Style[]
    const b = fn(point({ style_key: 'lmk.point.major' })) as Style[]
    expect(a[0]).toBe(b[0])
  })
})

describe('landmarkRenderOrder', () => {
  it('精選優先，其次 sort_key 由小到大', () => {
    const items = [
      point({ name: '一般 20', sort_key: 20 }),
      point({ name: '精選 50', sort_key: 50, is_featured: true }),
      point({ name: '一般 10', sort_key: 10 }),
      point({ name: '精選 10', sort_key: 10, is_featured: true }),
    ]
    expect(items.sort(landmarkRenderOrder).map((f) => f.get('name'))).toEqual(['精選 10', '精選 50', '一般 10', '一般 20'])
  })

  it('反過來排列的輸入也得到同樣結果', () => {
    const items = [
      point({ name: '精選 10', sort_key: 10, is_featured: true }),
      point({ name: '一般 10', sort_key: 10 }),
      point({ name: '精選 50', sort_key: 50, is_featured: true }),
      point({ name: '一般 20', sort_key: 20 }),
    ].reverse()
    expect(items.sort(landmarkRenderOrder).map((f) => f.get('name'))).toEqual(['精選 10', '精選 50', '一般 10', '一般 20'])
  })
})

describe('線狀圖徵（交通、水系；0032）', () => {
  const fn = createStyleFunction(config)
  const line = (props: Record<string, unknown>) => new Feature({ geometry: new LineString([[0, 0], [10, 0]]), ...props })
  it('依 style_key 畫線；名稱沿線排（placement: line）', () => {
    const styles = fn(line({ style_key: 'trn.road', label: '臺灣大道' })) as Style[]
    expect(styles[0].getStroke()?.getColor()).toBe('#e0a43a')
    expect(styles[0].getStroke()?.getWidth()).toBe(2)
    expect(styles[1].getText()?.getPlacement()).toBe('line')
  })
  it('點與面的名稱不沿線排', () => {
    const p = fn(point({ style_key: 'lmk.point.major', label: '臺中車站' })) as Style[]
    expect(p[1].getText()?.getPlacement()).not.toBe('line')
  })
})

describe('樣式擴充（0048）：線型、填充透明度、雙線、流向箭頭、SVG 圖示', () => {
  const ICON = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M2 2h20v20H2z" fill="currentColor"/></svg>'
  const cfg: MapStyleConfig = {
    styles: {
      'wtr.center': { kind: 'line', style: { stroke: '#2266aa', strokeWidth: 1, dash: 'dash', casing: { color: '#ffffff' },
        arrow: { color: '#2266aa', halo: '#ffffff', size: 16, spacing: 90, offset: 6 } } },
      'lmk.area.site': { kind: 'fill', style: { fill: '#88aa44', fillOpacity: 0.25, stroke: '#446622', strokeWidth: 2, dash: 'dot' } },
      'lmk.point.gas': { kind: 'symbol', style: { icon: 'svg:gas', color: '#ffffff', outline: '#cc2200', size: 24 } },
      'lmk.point.lost': { kind: 'symbol', style: { icon: 'svg:nope', color: '#ffffff' } },
      'lmk.point.ring': { kind: 'symbol', style: { icon: 'dot', color: '#5b6b7b', outline: '#112233', size: 16 } },
    },
    icons: { gas: ICON },
  }
  const fn = createStyleFunction(cfg)
  const line = (props: Record<string, unknown>) => new Feature({ geometry: new LineString([[0, 0], [10, 0]]), ...props })

  it('線型跟著線寬放大；點線、一長一短用圓頭', () => {
    expect([lineDash('dash', 1), lineDash('dash', 2), lineDash('dot', 2), lineDash('dashdot', 1), lineDash('solid', 3), lineDash(undefined, 3)])
      .toEqual([[5, 3], [10, 6], [0, 5], [8, 3, 0, 3], undefined, undefined])
    const [s] = fn(polygon({ style_key: 'lmk.area.site' })) as Style[]
    expect(s.getStroke()?.getLineDash()).toEqual([0, 5])
    expect(s.getStroke()?.getLineCap()).toBe('round')
  })

  it('填充透明度：#rrggbb 轉成 [r, g, b, a]；不透明時維持原字串', () => {
    expect(withOpacity('#88aa44', 0.25)).toEqual([136, 170, 68, 0.25])
    expect(withOpacity('#88aa44', 1)).toBe('#88aa44')
    expect(withOpacity('#88aa44', undefined)).toBe('#88aa44')
    const [s] = fn(polygon({ style_key: 'lmk.area.site' })) as Style[]
    expect(s.getFill()?.getColor()).toEqual([136, 170, 68, 0.25])
  })

  it('雙線：下層寬線先畫（沒設寬度時比上層寬 2 px），上層是虛線；線上的流向箭頭沿線重複、不翻轉', () => {
    const styles = fn(line({ style_key: 'wtr.center' })) as Style[]
    expect(styles.length).toBe(3)
    expect([styles[0].getStroke()?.getColor(), styles[0].getStroke()?.getWidth(), styles[0].getStroke()?.getLineDash()]).toEqual(['#ffffff', 3, null])
    expect([styles[1].getStroke()?.getColor(), styles[1].getStroke()?.getLineDash()]).toEqual(['#2266aa', [5, 3]])
    const t = styles[2].getText()!
    expect([t.getText(), t.getPlacement(), t.getRepeat(), t.getOffsetY(), t.getKeepUpright()]).toEqual(['➝', 'line', 90, 6, false])
    expect(t.getFont()).toContain('16px')
  })

  it('有名稱時箭頭與名稱都在（名稱在最後一層）', () => {
    const styles = fn(line({ style_key: 'wtr.center', label: '柳川' })) as Style[]
    expect(styles.length).toBe(4)
    expect(styles[3].getText()?.getText()).toBe('柳川')
  })

  it('上傳的圖示：畫成 data URL 的 SVG，帶圖示色與外框色、照大小；找不到圖示畫洋紅圓點', () => {
    // 測試環境（node）沒有瀏覽器的 Image；OpenLayers 建 Icon 時會 new Image()，給一個不會載入的假物件
    vi.stubGlobal('Image', class { src = ''; crossOrigin: string | null = null; width = 0; height = 0; addEventListener() {} removeEventListener() {} decode() { return Promise.resolve() } })
    const [s] = fn(point({ style_key: 'lmk.point.gas' })) as Style[]
    const img = s.getImage() as unknown as { getSrc(): string }
    const src = decodeURIComponent(img.getSrc())
    expect(src.startsWith('data:image/svg+xml')).toBe(true)
    expect(src).toContain('color="#ffffff"')
    expect(src).toContain('color="#cc2200"')
    expect(src).toContain('width="24" height="24"')
    const [lost] = fn(point({ style_key: 'lmk.point.lost' })) as Style[]
    expect((lost.getImage() as unknown as { getFill(): { getColor(): string } }).getFill().getColor()).toBe(MISSING_COLOR)
  })

  it('內建形狀的外框色與大小；名稱位置跟著大小', () => {
    const [s, label] = fn(point({ style_key: 'lmk.point.ring', label: '某處' })) as Style[]
    const img = s.getImage() as unknown as { getRadius(): number; getStroke(): { getColor(): string } }
    expect([img.getRadius(), img.getStroke().getColor()]).toEqual([8, '#112233'])
    expect(label.getText()?.getOffsetY()).toBe(-(8 + 3 + 3))
    expect([iconRadius('svg:x', false), iconRadius('svg:x', true), iconRadius('dot', false, 16), iconRadius('star', false)]).toEqual([10, 15, 8, 7])
  })
})

describe('只畫形狀、只標名稱（0049，第 23 條：名稱歸在形狀那一組）', () => {
  const cfg: MapStyleConfig = { styles: { 'wtr.center': { kind: 'line', style: { stroke: '#2f6fb3', dash: 'dash', casing: { color: '#ffffff' }, arrow: { color: '#2f6fb3' } } } } }
  const line = (props: Record<string, unknown>) => new Feature({ geometry: new LineString([[0, 0], [10, 0]]), ...props })
  it('shape：線、下層寬線、箭頭都有，名稱沒有', () => {
    const styles = createStyleFunction(cfg, { part: 'shape' })(line({ style_key: 'wtr.center', label: '柳川' })) as Style[]
    expect(styles.length).toBe(3)
    expect(styles.map((x) => x.getText()?.getText())).not.toContain('柳川')
  })
  it('label：只有名稱（沒有線、沒有箭頭）；沒有名稱時什麼都不畫', () => {
    const fn = createStyleFunction(cfg, { part: 'label' })
    const styles = fn(line({ style_key: 'wtr.center', label: '柳川' })) as Style[]
    expect(styles.length).toBe(1)
    expect([styles[0].getText()?.getText(), styles[0].getStroke()]).toEqual(['柳川', null])
    expect(fn(line({ style_key: 'wtr.center' }))).toEqual([])
  })
})

describe('面的名稱點（0072 label_only）', () => {
  const cfg: MapStyleConfig = { styles: { 'bnd.area': { kind: 'fill', style: { fill: '#7048a8', fillOpacity: 0, stroke: '#7048a8' } } } }
  it('只標名稱、置中、不畫形狀；沒有名稱或只畫形狀的圖層不畫', () => {
    const fn = createStyleFunction(cfg)
    const styles = fn(point({ style_key: 'bnd.area', label: '新民里', label_only: true })) as Style[]
    expect(styles).toHaveLength(1)
    expect(styles[0].getText()?.getText()).toBe('新民里')
    expect(styles[0].getText()?.getOffsetY()).toBe(0)
    expect(styles[0].getImage()).toBeNull()
    expect(fn(point({ style_key: 'bnd.area', label_only: true }))).toEqual([])
    expect(createStyleFunction(cfg, { part: 'shape' })(point({ style_key: 'bnd.area', label: '新民里', label_only: true }))).toEqual([])
  })
})

describe('名稱依介面語言（0107；決策紀錄第 40 條）', () => {
  const textOf = (fn: ReturnType<typeof createStyleFunction>, props: Record<string, unknown>) =>
    ((fn(point({ style_key: 'lmk.point.major', ...props })) as Style[])[1]?.getText()?.getText() as string | undefined)
  const zh = createStyleFunction(config)
  const en = createStyleFunction(config, { english: true })

  it('英文介面標英文名稱，沒有英文名稱標主要名稱', () => {
    expect(textOf(en, { label: '臺中車站', label_en: 'Taichung Station' })).toBe('Taichung Station')
    expect(textOf(en, { label: '臺中車站' })).toBe('臺中車站')
    expect(textOf(en, { label: '臺中車站', label_en: '' })).toBe('臺中車站')
  })

  it('其他語言標主要名稱，沒有主要名稱標英文名稱', () => {
    expect(textOf(zh, { label: '臺中車站', label_en: 'Taichung Station' })).toBe('臺中車站')
    expect(textOf(zh, { label_en: 'Taichung Station' })).toBe('Taichung Station')
    expect(textOf(zh, {})).toBeUndefined()
  })

  it('pickLabel：反過來排的資料也對（英文在前）', () => {
    const f = point({ label_en: 'A', label: '甲' })
    expect([pickLabel(f, true), pickLabel(f, false)]).toEqual(['A', '甲'])
  })
})
