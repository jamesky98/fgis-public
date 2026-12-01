import { describe, expect, it } from 'vitest'
import Feature from 'ol/Feature'
import { LineString, Point, Polygon } from 'ol/geom'
import { Circle as CircleStyle, type Circle, type Icon, type Stroke } from 'ol/style'
import { createOutlineStyle, fetchOutline, geometryOutline, outlineFeatures, outlineLineStyle, type Outline } from './outline'
import type { MapStyleConfig } from './mapStyle'

const config = (styles: MapStyleConfig['styles'] = {}): MapStyleConfig => ({ styles, icons: {} })
const SYS: MapStyleConfig['styles'] = {
  'sys.select': { kind: 'line', style: { stroke: '#112233', strokeWidth: 4, casing: { color: '#ffffff', width: 8 } } },
  'sys.select_group': { kind: 'line', style: { stroke: '#445566', strokeWidth: 2, dash: 'dash' } },
  'sys.select_point': { kind: 'line', style: { stroke: '#778899', strokeWidth: 5 } },
}

describe('outlineLineStyle（0066：後台的系統樣式）', () => {
  it('用後台設定的 sys.select、sys.select_group；沒有或不是線樣式時用預設', () => {
    expect(outlineLineStyle(config(SYS), 'self').stroke).toBe('#112233')
    expect(outlineLineStyle(config(SYS), 'child').stroke).toBe('#445566')
    expect(outlineLineStyle(config(), 'self').stroke).toBe('#d9480f')
    const wrong = config({ 'sys.select': { kind: 'symbol', style: { icon: 'dot', color: '#000000' } } })
    expect(outlineLineStyle(wrong, 'self').stroke).toBe('#d9480f')
  })
  it('地標點（0067）：選到的那一筆用 sys.select_point（沒有時預設亮黃）、子圖徵照舊用 sys.select_group', () => {
    expect(outlineLineStyle(config(SYS), 'self', true).stroke).toBe('#778899')
    expect(outlineLineStyle(config(SYS), 'child', true).stroke).toBe('#445566')
    expect(outlineLineStyle(config(), 'self', true)).toEqual({ stroke: '#ffd43b', strokeWidth: 4 })
  })
})

describe('createOutlineStyle', () => {
  const fn = createOutlineStyle(config(SYS))
  const at = (geom: Point | LineString | Polygon, part?: string) => fn(new Feature({ geometry: geom, ...(part ? { part } : {}) }))
  it('面、線：只畫線不填色，下層是襯底（casing）、上層是設定的顏色與粗細', () => {
    const st = at(new Polygon([[[0, 0], [1, 0], [1, 1], [0, 0]]]))
    expect(st.map((s) => s.getStroke()?.getColor())).toEqual(['#ffffff', '#112233'])
    expect(st[1].getStroke()?.getWidth()).toBe(4)
    expect(st.every((s) => !s.getFill())).toBe(true)
  })
  it('點畫圈（同一組顏色）；Group 子圖徵（part＝child）用另一種：虛線、圈小一點', () => {
    const self = at(new Point([0, 0]))
    expect(self.map((s) => ((s.getImage() as Circle).getStroke() as Stroke).getColor())).toEqual(['#ffffff', '#112233'])
    const child = at(new Point([0, 0]), 'child')
    const img = child[0].getImage() as Circle
    expect([child.length, (img.getStroke() as Stroke).getColor(), (img.getStroke() as Stroke).getLineDash()?.length, img.getRadius() < (self[1].getImage() as Circle).getRadius()])
      .toEqual([1, '#445566', 2, true])
    const line = at(new LineString([[0, 0], [1, 1]]), 'child')
    expect(line[0].getStroke()?.getLineDash()?.length).toBe(2)
  })
  it('搜尋定位的點（沒有 part）當成選到的那一筆', () => {
    expect((at(new Point([0, 0]))[1].getImage() as Circle).getRadius()).toBe(16)
  })
})

describe('createOutlineStyle：地標點畫放大的圖示（0067）', () => {
  const styles: MapStyleConfig['styles'] = {
    ...SYS,
    'lmk.point.shop': { kind: 'symbol', style: { icon: 'dot', color: '#2b8a3e', outline: '#ffffff', size: 10 } },
    'lmk.point.gas': { kind: 'symbol', style: { icon: 'svg:gas', color: '#ffffff', outline: '#cc2200', size: 20 } },
  }
  const GAS = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M2 2h20v20H2z"/></svg>'
  const fn = createOutlineStyle({ styles, icons: { gas: GAS } })
  const pt = (props: Record<string, unknown>) => fn(new Feature({ geometry: new Point([0, 0]), ...props }))
  it('照那個點的樣式畫，不畫圈：放大 1.6 倍，外框（下層）換成 sys.select_point 的顏色、寬度用它的粗細', () => {
    const st = pt({ style_key: 'lmk.point.shop' })
    const img = st[0].getImage() as Circle
    expect([st.length, img.getRadius(), (img.getFill()?.getColor()), img.getStroke()?.getColor(), img.getStroke()?.getWidth()])
      .toEqual([1, 5 * 1.6, '#2b8a3e', '#778899', 5])
  })
  it('子圖徵放大少一點、外框用 sys.select_group；重要地標照它在地圖上的大小（1.5 倍）再放大', () => {
    const img = pt({ style_key: 'lmk.point.shop', part: 'child' })[0].getImage() as Circle
    expect([img.getRadius(), img.getStroke()?.getColor(), img.getStroke()?.getWidth()]).toEqual([5 * 1.3, '#445566', 2])
    const f = pt({ style_key: 'lmk.point.shop', is_featured: true })[0].getImage() as Circle
    expect(f.getRadius()).toBeCloseTo(5 * 1.5 * 1.6)
  })
  it('上傳的圖示：放大後的邊長、下層（膨脹的輪廓）換成凸顯色', () => {
    const src = decodeURIComponent((pt({ style_key: 'lmk.point.gas' })[0].getImage() as Icon).getSrc() ?? '')
    expect(src).toContain('width="32"')
    expect(src).toContain('color="#778899"')
    // 下層寬 5 px（sys.select_point 的粗細）：膨脹半徑＝邊長 24×5／(32－2×5)＝5.455（沒加寬時 1.5 px 是 1.241）
    expect(src).toContain('radius="5.455"')
    expect(src).not.toContain('#cc2200')
  })
  it('沒有樣式代碼、樣式不存在或不是點的樣式時畫圈', () => {
    for (const props of [{}, { style_key: 'nope' }, { style_key: 'sys.select' }]) {
      // 每組用新的樣式函式：同一個函式會用快取，前一組的結果會蓋過這一組
      const st = createOutlineStyle({ styles, icons: {} })(new Feature({ geometry: new Point([0, 0]), ...props }))
      expect(st[0].getImage()).toBeInstanceOf(CircleStyle)
      expect(st).toHaveLength(2)
    }
  })
})

describe('outlineFeatures', () => {
  it('經緯度轉地圖坐標；子圖徵排在前面（先畫），自己的畫在上面；帶 part、圖徵 id、角色', () => {
    const o: Outline = { id: 1, shapes: [
      { part: 'self', id: 1, role: 'anchor', geom: { type: 'Point', coordinates: [120.68, 24.14] } },
      { part: 'child', id: 2, role: 'footprint', geom: { type: 'Polygon', coordinates: [[[120.68, 24.14], [120.681, 24.14], [120.681, 24.141], [120.68, 24.14]]] } },
    ] }
    const fs = outlineFeatures(o)
    expect(fs.map((f) => [f.get('part'), f.get('featureId'), f.get('role')])).toEqual([['child', 2, 'footprint'], ['self', 1, 'anchor']])
    const [x, y] = (fs[1].getGeometry() as Point).getCoordinates()
    expect([Math.round(x), Math.round(y)]).toEqual([13434036, 2770477])   // 120.68×111319.49；ln(tan(45°＋12.07°))×6378137
  })
  it('地圖上畫的點（0067）帶樣式代碼與重要地標（與圖磚同名的屬性）；同一部分裡點排在面之後（圖示不被外框壓住）', () => {
    const area = { type: 'Polygon', coordinates: [[[120.68, 24.14], [120.681, 24.14], [120.681, 24.141], [120.68, 24.14]]] }
    const o: Outline = { id: 1, shapes: [
      { part: 'self', id: 1, role: 'anchor', geom: { type: 'Point', coordinates: [120.68, 24.14] }, styleKey: 'lmk.point.shop', featured: true },
      { part: 'self', id: 1, role: 'site', geom: area },
      { part: 'child', id: 2, role: 'anchor', geom: { type: 'Point', coordinates: [120.68, 24.14] }, styleKey: 'lmk.point.shop', featured: false },
      { part: 'child', id: 3, role: 'footprint', geom: area },
    ] }
    expect(outlineFeatures(o).map((f) => [f.get('part'), f.get('role'), f.get('style_key'), f.get('is_featured')])).toEqual([
      ['child', 'footprint', undefined, undefined], ['child', 'anchor', 'lmk.point.shop', false],
      ['self', 'site', undefined, undefined], ['self', 'anchor', 'lmk.point.shop', true],
    ])
  })
})

describe('geometryOutline（編輯頁滑過重疊清單、後端沒有外框時畫自己的形狀）', () => {
  it('地圖坐標轉回經緯度，當成自己（self）；轉回地圖坐標與原本相同', () => {
    const poly = new Polygon([[[13434036, 2770477], [13434136, 2770477], [13434136, 2770577], [13434036, 2770477]]])
    const o = geometryOutline(9, poly)
    expect([o.id, o.shapes.length, o.shapes[0].part, o.shapes[0].id, o.shapes[0].geom.type]).toEqual([9, 1, 'self', 9, 'Polygon'])
    const [lon, lat] = (o.shapes[0].geom.coordinates as number[][][])[0][0]
    expect([+lon.toFixed(4), +lat.toFixed(4)]).toEqual([120.68, 24.14])
    const back = (outlineFeatures(o)[0].getGeometry() as Polygon).getCoordinates()[0][1]
    expect(back.map(Math.round)).toEqual([13434136, 2770477])
  })
})

describe('fetchOutline', () => {
  const fake = (status: number, body: unknown, seen: string[] = []) =>
    (async (url: string) => (seen.push(url), new Response(JSON.stringify(body), { status }))) as unknown as typeof fetch
  it('取外框；404（地圖上看不到）回 null；其他錯誤丟出', async () => {
    const seen: string[] = []
    expect((await fetchOutline(7, { fetch: fake(200, { id: 7, shapes: [] }, seen) }))?.id).toBe(7)
    expect(seen).toEqual(['/api/features/7/outline'])
    expect(await fetchOutline(7, { fetch: fake(404, {}) })).toBeNull()
    await expect(fetchOutline(7, { fetch: fake(500, {}) })).rejects.toThrow('500')
  })
})
