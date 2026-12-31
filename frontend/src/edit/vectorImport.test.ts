import { describe, expect, it } from 'vitest'
import { fromLonLat } from 'ol/proj'
import { BLANK_ENCODING, blankKeyOf, blankNameProblem, blankResult, cadColorOf, cadLabelAngle, colorOf, COLORS, farKm, importSummary, isCrossing, newBlankId, plainText, rowOf, rowsInBox, TEMP_VECTOR_Z, tempLayersOf, visibleColor } from './vectorImport'
import { workKey } from './workStore'
import type { Style } from 'ol/style'
import type { FeatureLike } from 'ol/Feature'
import type { ImportResult } from '@/shared/edit/api'

const LINE = { type: 'Feature', properties: { Layer: 'BLD' }, geometry: { type: 'LineString', coordinates: [[120.68, 24.14], [120.681, 24.14]] } }
const R = (layers: ImportResult['layers'], warnings: string[] = []): ImportResult => ({ layers, warnings })
const PLANE = { type: 'Feature', properties: { Layer: 'BLD' }, geometry: { type: 'LineString', coordinates: [[12.5, 3.25], [40, 3.25]] } }
const fc = (n: number, f: unknown) => ({ type: 'FeatureCollection' as const, features: Array.from({ length: n }, () => f) })
const L = (name: string, count: number, sourceCount: number | null, srsFrom: 'file' | 'chosen' | 'local' = 'chosen') =>
  ({ name, count, sourceCount, srsFrom, geojson: srsFrom === 'local' ? null : fc(count, LINE), plane: fc(count, PLANE) })
const INFO = { size: 1234, sha256: 'ab'.repeat(32), encoding: 'auto' as const }

describe('讀入向量檔（前端）', () => {
  // 選檔後的檢查（格式、大小、Shapefile 配對）2026-11-19 搬到 vectorFiles.test.ts
  it('一個圖層時標題是檔名、多個時加圖層名；坐標系統的說明分照檔案、照選的', () => {
    const one = tempLayersOf('a.dxf', R([L('entities', 2, 2)]), 3828, '#c2255c', INFO)
    expect(one.map((t) => [t.title, t.count, t.srsNote, t.show, t.snap])).toEqual([['a.dxf', 2, '坐標系統：TWD67 TM2（EPSG:3828）', true, true]])
    expect(one[0].source.getFeatures()).toHaveLength(2)
    // 經緯度轉成地圖坐標（3857）
    expect(one[0].source.getFeatures()[0].getGeometry()!.getExtent()[0]).toBeCloseTo(120.68 * 20037508.342789244 / 180, 3)
    const two = tempLayersOf('s.zip', R([L('a', 1, 1, 'file'), L('b', 1, 1)]), 3826, '#0c8599', INFO)
    expect(two.map((t) => [t.title, t.srsNote])).toEqual([['s.zip › a', '坐標系統照檔案'], ['s.zip › b', '坐標系統：TWD97 TM2（EPSG:3826）']])
    expect(new Set(two.map((t) => t.id)).size).toBe(2)
  })

  it('本地坐標（3c1）：尚未定位、地圖上沒有圖徵、不顯示不吸附；平面坐標照後端的原值留著；同一個檔的圖層共用檔案編號與 SHA-256', () => {
    const t = tempLayersOf('s.zip', R([L('a', 1, 1, 'file'), L('b', 2, 2, 'local')]), 'local', '#0c8599', INFO)
    expect(t.map((x) => [x.title, x.srsNote, x.located, x.show, x.snap, x.source.getFeatures().length])).toEqual([
      ['s.zip › a', '坐標系統照檔案', true, true, true, 1],
      ['s.zip › b', '沒有坐標（本地坐標）', false, false, false, 0],
    ])
    expect(t[1].plane.features).toEqual([PLANE, PLANE])
    expect(t[0].fileId).toBe(t[1].fileId)
    expect(t.map((x) => [x.sha256, x.size])).toEqual([[INFO.sha256, 1234], [INFO.sha256, 1234]])
    // 下一個檔的編號不同
    expect(tempLayersOf('c.dxf', R([L('x', 1, 1)]), 3826, '#c2255c', INFO)[0].fileId).not.toBe(t[0].fileId)
  })

  it('說明：本地坐標的圖層另外說尚未定位（全部都是時不寫個數）', () => {
    expect(importSummary('a.dxf', R([L('entities', 2, 2, 'local')]))).toBe('已讀入「a.dxf」：1 個圖層、2 筆；沒有坐標，尚未定位（不畫在地圖上，等向量檔對位）')
    expect(importSummary('s.zip', R([L('a', 1, 1, 'file'), L('b', 1, 1, 'local')]))).toBe('已讀入「s.zip」：2 個圖層、2 筆；1 個圖層沒有坐標，尚未定位（不畫在地圖上，等向量檔對位）')
    // 已經照存過的定位檔放上主地圖（3c3）：不再說尚未定位
    expect(importSummary('a.dxf', R([L('entities', 2, 2, 'local')]), true)).toBe('已讀入「a.dxf」：1 個圖層、2 筆')
  })

  it('說明：圖層數、筆數；CAD 文字等沒載入的筆數；後端的警告接在後面', () => {
    expect(importSummary('a.dxf', R([L('entities', 3, 5)], ['圖層「x」轉不出來']))).toBe(
      '已讀入「a.dxf」：1 個圖層、3 筆；2 筆沒有載入（格式不支援的物件，或坐標轉換失敗）；圖層「x」轉不出來')
    expect(importSummary('b.kml', R([L('a', 1, null)]))).toBe('已讀入「b.kml」：1 個圖層、1 筆')
  })

  it('顏色輪流用', () => {
    expect([0, 1, COLORS.length].map(colorOf)).toEqual([COLORS[0], COLORS[1], COLORS[0]])
  })
})

describe('讀入的向量檔的疊放（使用者 2026-11-24）', () => {
  it('在主要圖層之上（圖磚 1～29、編輯圖層最高 52）、草稿與輔助點線（60 起）之下；參考影像不受影響', () => {
    expect(TEMP_VECTOR_Z).toBeGreaterThan(52)
    expect(TEMP_VECTOR_Z).toBeLessThan(60)
    const r: ImportResult = { layers: [{ name: 'a', count: 0, sourceCount: 0, srsFrom: 'file', geojson: { type: 'FeatureCollection', features: [] }, plane: { type: 'FeatureCollection', features: [] } }], warnings: [] }
    const [tl] = tempLayersOf('a.geojson', r, 3826, '#c2255c', { size: 1, sha256: 'x', encoding: 'auto' })
    expect(tl.layer.getZIndex()).toBe(TEMP_VECTOR_Z)
  })
})

describe('照 CAD 顏色畫（V3，決策紀錄第 43 條）', () => {
  const line = (c: string | null) => ({ type: 'Feature', properties: c ? { Layer: 'X', _cad_color: c } : { Layer: 'X' }, geometry: { type: 'LineString', coordinates: [[120.68, 24.14], [120.681, 24.14]] } })
  const plane = (c: string | null) => ({ ...line(c), geometry: { type: 'LineString', coordinates: [[218000, 2670000], [218100, 2670000]] } })
  const result = (cs: (string | null)[]): ImportResult => ({
    layers: [{ name: 'entities', count: cs.length, sourceCount: cs.length, srsFrom: 'chosen', geojson: { type: 'FeatureCollection', features: cs.map(line) }, plane: { type: 'FeatureCollection', features: cs.map(plane) } }],
    warnings: [],
  })
  const strokeOf = (tl: ReturnType<typeof tempLayersOf>[number], row: number) => {
    const f = tl.source.getFeatures().find((x) => x.get('__row') === row) as FeatureLike
    const st = tl.layer.getStyleFunction()!(f, 1) as Style
    return st.getStroke()!.getColor()
  }
  it('隱藏屬性 _cad_color 才算；不是 #rrggbb 的不算', () => {
    expect(cadColorOf({ _cad_color: '#FF0000' })).toBe('#ff0000')
    expect(cadColorOf({ _cad_color: 'red' })).toBeNull()
    expect(cadColorOf(null)).toBeNull()
  })
  it('接近白色、沒有色彩的換成深灰（CAD 色號 7 在淺色底圖上看不見）；很亮的黃色調暗但還是黃色；其他照原色', () => {
    expect(visibleColor('#ffffff')).toBe('#374151')
    expect(visibleColor('#f0f0f0')).toBe('#374151')
    expect(visibleColor('#ffff00')).toBe('#bfbf00')
    expect(visibleColor('#ff0000')).toBe('#ff0000')
    expect(visibleColor('#00a0a0')).toBe('#00a0a0')
  })
  it('有 CAD 顏色的檔：每筆照自己的顏色畫，沒有顏色的照檔案的顏色；關掉就整個檔一種顏色', () => {
    const [tl] = tempLayersOf('a.dxf', result(['#ff0000', null, '#00a0a0']), 3826, '#c2255c', { size: 1, sha256: 'x', encoding: 'auto' })
    expect(tl.cad).toEqual({ has: true, on: true })
    expect([strokeOf(tl, 0), strokeOf(tl, 1), strokeOf(tl, 2)]).toEqual(['#ff0000', '#c2255c', '#00a0a0'])
    tl.cad.on = false
    expect([strokeOf(tl, 0), strokeOf(tl, 2)]).toEqual(['#c2255c', '#c2255c'])
  })
  it('沒有 CAD 顏色的檔（Shapefile）：has 是 false，清單不放切換鈕', () => {
    const [tl] = tempLayersOf('a.shp.zip', result([null, null]), 3826, '#c2255c', { size: 1, sha256: 'x', encoding: 'auto' })
    expect(tl.cad.has).toBe(false)
  })
})


describe('標註（使用者 2026-11-25：CAD 文字照 Text、其他向量檔選欄位）', () => {
  type P = Record<string, unknown>
  type G = { type: string; coordinates: unknown }
  const geoOf = (g: G | null, i: number): G => g ?? { type: 'Point', coordinates: [120.68 + i * 0.001, 24.14] }
  const result = (ps: P[], gs: (G | null)[] = []): ImportResult => ({
    layers: [{
      name: 'entities', count: ps.length, sourceCount: ps.length, srsFrom: 'chosen',
      geojson: { type: 'FeatureCollection', features: ps.map((p, i) => ({ type: 'Feature', properties: p, geometry: geoOf(gs[i] ?? null, i) })) },
      plane: { type: 'FeatureCollection', features: ps.map((p, i) => ({ type: 'Feature', properties: p, geometry: { type: 'Point', coordinates: [218000 + i * 100, 2670000] } })) },
    }],
    warnings: [],
  })
  const file = { size: 1, sha256: 'x', encoding: 'auto' as const }
  const feat = (tl: ReturnType<typeof tempLayersOf>[number], row: number) => tl.source.getFeatures().find((x) => x.get('__row') === row) as FeatureLike
  const mainStyle = (tl: ReturnType<typeof tempLayersOf>[number], row: number) => tl.layer.getStyleFunction()!(feat(tl, row), 1) as Style | Style[] | undefined
  const labelStyle = (tl: ReturnType<typeof tempLayersOf>[number], row: number) => tl.labels.getStyleFunction()!(feat(tl, row), 1) as Style | undefined
  // 反過來排：文字在後面、點在前面，也在中間放一筆，免得「第一筆是文字」蒙對
  const cadPs: P[] = [
    { Layer: '消防栓', Text: null, _cad_color: '#ff0000' },
    { Layer: '管線編號', Text: 'P200-1', _cad_color: '#000000', _cad_label: 0 },
    { Layer: '消防栓', Text: '3-19-1F1', _cad_color: '#ff0000', _cad_label: 30 },
    { Layer: '管線編號', Text: '  ', _cad_color: '#000000', _cad_label: 0 },
  ]

  it('隱藏屬性 _cad_label 是數字才算文字；Text 空白不算', () => {
    expect(cadLabelAngle({ _cad_label: 0 })).toBe(0)
    expect(cadLabelAngle({ _cad_label: '30' })).toBeNull()
    expect(cadLabelAngle({})).toBeNull()
    expect(plainText({ Text: 'P1' })).toBe('P1')
    expect(plainText({ Text: ' ' })).toBeNull()
    expect(plainText({ Text: 3 })).toBeNull()
  })
  it('CAD 的文字：主圖層不畫（沒有點），標註圖層畫字，顏色、角度（逆時針）照 CAD、白色外框；點照舊畫圓點、沒有字；Text 空白的照一般的點畫', () => {
    const [tl] = tempLayersOf('a.dxf', result(cadPs), 3826, '#c2255c', file)
    expect((mainStyle(tl, 0) as Style).getImage()).toBeTruthy()
    expect(labelStyle(tl, 0)).toBeUndefined()
    expect(mainStyle(tl, 1)).toBeUndefined()
    const t1 = labelStyle(tl, 1)!.getText()!
    expect([t1.getText(), t1.getFill()!.getColor(), t1.getStroke()!.getColor()]).toEqual(['P200-1', '#000000', '#ffffff'])
    const t2 = labelStyle(tl, 2)!.getText()!
    expect([t2.getText(), t2.getFill()!.getColor()]).toEqual(['3-19-1F1', '#ff0000'])
    expect(t2.getRotation()).toBeCloseTo((-30 * Math.PI) / 180)
    expect((mainStyle(tl, 3) as Style).getImage()).toBeTruthy()
    expect(labelStyle(tl, 3)).toBeUndefined()
  })
  it('只有標註圖層開避讓（開了避讓的圖層，點也會延後畫、蓋過草稿）；顯示、透明度跟著主圖層', () => {
    const [tl] = tempLayersOf('a.dxf', result(cadPs), 3826, '#c2255c', file)
    expect(tl.layer.getDeclutter()).toBeFalsy()
    expect(tl.labels.getDeclutter()).toBeTruthy()
    expect(tl.labels.getSource()).toBe(tl.source)
    tl.layer.setVisible(false)
    tl.layer.setOpacity(0.3)
    expect([tl.labels.getVisible(), tl.labels.getOpacity()]).toEqual([false, 0.3])
    tl.layer.setVisible(true)
    expect(tl.labels.getVisible()).toBe(true)
  })
  it('CAD：接上工作資料（cad.text）就畫它的值；清空了照一般的點畫；關掉 CAD 顏色時字用檔案的顏色；選到的換青色外框', () => {
    const [tl] = tempLayersOf('a.dxf', result(cadPs), 3826, '#c2255c', file)
    const vals: Record<number, string | null> = { 1: '改過', 2: null }
    tl.cad.text = (row) => vals[row] ?? null
    expect(labelStyle(tl, 1)!.getText()!.getText()).toBe('改過')
    expect(labelStyle(tl, 2)).toBeUndefined()
    expect((mainStyle(tl, 2) as Style).getImage()).toBeTruthy()
    tl.cad.on = false
    expect(labelStyle(tl, 1)!.getText()!.getFill()!.getColor()).toBe('#c2255c')
    tl.selected.add(1)
    expect(labelStyle(tl, 1)!.getText()!.getStroke()!.getColor()).toBe('rgba(0, 255, 255, 0.85)')
  })
  it('一般向量檔：沒選欄位不標；選了照 label.text 的值標（空白不標），點寫在右邊、線沿著線、面寫在面內；主圖層照舊畫', () => {
    const ps: P[] = [{ NAME: 'A' }, { NAME: 'B' }, { NAME: 'C' }, { NAME: '  ' }]
    const gs: G[] = [
      { type: 'Polygon', coordinates: [[[120.68, 24.14], [120.681, 24.14], [120.681, 24.141], [120.68, 24.14]]] },
      { type: 'LineString', coordinates: [[120.68, 24.14], [120.682, 24.14]] },
      { type: 'Point', coordinates: [120.683, 24.14] },
      { type: 'Point', coordinates: [120.684, 24.14] },
    ]
    const [tl] = tempLayersOf('a.shp.zip', result(ps, gs), 3826, '#0c8599', file)
    expect(rowOf(tl)).toMatchObject({ cad: false, labelField: null })
    expect(labelStyle(tl, 2)).toBeUndefined()
    tl.label.field = 'o0'
    tl.label.text = (row) => ps[row].NAME as string
    expect(rowOf(tl).labelField).toBe('o0')
    const poly = labelStyle(tl, 0)!.getText()!
    expect([poly.getText(), poly.getPlacement(), poly.getTextAlign(), poly.getFill()!.getColor()]).toEqual(['A', 'point', 'center', '#0c8599'])
    const line = labelStyle(tl, 1)!.getText()!
    expect([line.getText(), line.getPlacement()]).toEqual(['B', 'line'])
    const pt = labelStyle(tl, 2)!.getText()!
    expect([pt.getText(), pt.getTextAlign(), pt.getOffsetX()]).toEqual(['C', 'left', 4])
    expect(labelStyle(tl, 3)).toBeUndefined()
    expect((mainStyle(tl, 2) as Style).getImage()).toBeTruthy()
    tl.label.field = null
    expect(labelStyle(tl, 0)).toBeUndefined()
  })
  it('CAD 檔（.dxf、.dgn）的 cad 是 true（圖層清單不給選標註欄位）', () => {
    expect(rowOf(tempLayersOf('a.DGN', result(cadPs), 3826, '#c2255c', file)[0]).cad).toBe(true)
  })
})

describe('框選（使用者 2026-11-25，照 AutoCAD）', () => {
  it('由右往左拉是碰到就選，由左往右拉是整個在框內才選', () => {
    expect(isCrossing([10, 0], [2, 5])).toBe(true)
    expect(isCrossing([2, 0], [10, 5])).toBe(false)
  })
  it('整個在框內才選 vs 碰到就選：一半在框內的線、外框碰到但線本身沒碰到的斜線分得出來', () => {
    // 3857 的坐標直接用（GeoJSON 讀成 4326 → 3857，這裡用 EPSG:3857 的結果算框）
    const ps = [{ N: 1 }, { N: 2 }, { N: 3 }, { N: 4 }]
    const gs = [
      { type: 'LineString', coordinates: [[120.680, 24.140], [120.681, 24.140]] }, // 整條在框內
      { type: 'LineString', coordinates: [[120.681, 24.141], [120.690, 24.141]] }, // 一半在框內
      { type: 'LineString', coordinates: [[120.6825, 24.1385], [120.690, 24.146]] }, // 外框和框重疊，線本身在框的右下角外面
      { type: 'Point', coordinates: [120.70, 24.15] }, // 框外
    ]
    const r: ImportResult = {
      layers: [{
        name: 'x', count: 4, sourceCount: 4, srsFrom: 'chosen',
        geojson: { type: 'FeatureCollection', features: ps.map((p, i) => ({ type: 'Feature', properties: p, geometry: gs[i] })) },
        plane: { type: 'FeatureCollection', features: ps.map((p, i) => ({ type: 'Feature', properties: p, geometry: gs[i] })) },
      }],
      warnings: [],
    }
    const [tl] = tempLayersOf('a.geojson', r, 4326, '#0c8599', { size: 1, sha256: 'x', encoding: 'auto' })
    const feats = tl.source.getFeatures()
    const ext = (row: number) => feats.find((f) => f.get('__row') === row)!.getGeometry()!.getExtent()
    const e0 = ext(0), e1 = ext(1), e2 = ext(2)
    // 框：左下比第 0 條的左下再外面一點，右上在 (120.683, 24.1415) 附近：蓋住第 0 條、第 1 條的左半段、第 2 條外框的左上角
    const box = [e0[0] - 10, e0[1] - 10, e0[2] + 2 * (e0[2] - e0[0]), e1[1] + 50]
    expect(box[2]).toBeLessThan(e1[2])
    expect(box[2]).toBeGreaterThan(e2[0])
    expect(box[3]).toBeGreaterThan(e2[1])
    expect(rowsInBox(feats, box, false)).toEqual([0])
    expect(rowsInBox(feats, box, true).sort()).toEqual([0, 1])
  })
})

describe('空的臨時圖層（使用者 2026-11-25：從零建立向量檔）', () => {
  it('建立：0 筆、0 個欄位、有位置（TM2），標成 blank；不能對位所以清單列也帶 blank', () => {
    const file = { size: 0, sha256: newBlankId(() => 'u1'), encoding: BLANK_ENCODING }
    const [tl] = tempLayersOf('外業點位', blankResult('外業點位', 32737), 3826, '#c2255c', file, true)
    expect(tl.title).toBe('外業點位')
    expect(tl.count).toBe(0)
    expect(tl.fields).toEqual([])
    expect(tl.located).toBe(true)
    expect(tl.plane.features).toEqual([])
    expect(tl.blank).toBe(true)
    expect(rowOf(tl).blank).toBe(true)
    expect([tl.planeSrid, tl.srid]).toEqual([32737, 32737])
    // 讀入的檔照舊不是
    const [f] = tempLayersOf('a.shp', blankResult('a', 3826), 3826, '#c2255c', { size: 9, sha256: 'ab', encoding: 'utf8' })
    expect(rowOf(f).blank).toBe(false)
  })
  it('工作檔的鍵：空圖層的拆得回代號與名稱；讀入的檔不是；名稱裡的 | 不會拆錯', () => {
    const sha = newBlankId(() => '7f3c')
    expect(blankKeyOf(workKey(sha, BLANK_ENCODING, '外業點位'))).toEqual({ sha256: 'blank-7f3c', name: '外業點位' })
    // 反過來排的也對（名稱在最後，代號在最前）
    expect(blankKeyOf(workKey('blank-zz', BLANK_ENCODING, 'b'))).toEqual({ sha256: 'blank-zz', name: 'b' })
    expect(blankKeyOf(workKey('3a7bd3e2', 'utf8', '外業點位'))).toBeNull()
    expect(blankKeyOf(workKey('blank-x', 'big5', 'n'))).toBeNull()
    expect(blankKeyOf('blank-x')).toBeNull()
    expect(blankKeyOf(workKey('blank-x', BLANK_ENCODING, ''))).toBeNull()
  })
  it('名稱：要填、60 字以內、不能有檔名不能用的字', () => {
    expect(blankNameProblem('  外業點位  ')).toBeNull()
    for (const bad of ['', '   ', 'x'.repeat(61), 'a|b', 'a/b', 'a\\b', 'a:b', 'a*b', 'a?b', 'a"b', 'a<b', 'a>b']) {
      expect(blankNameProblem(bad), bad).not.toBeNull()
    }
    expect(blankNameProblem('x'.repeat(60))).toBeNull()
  })
})

describe('farKm：讀進來的位置離畫面很遠（0133）', () => {
  const at = (lon: number, lat: number) => fromLonLat([lon, lat])
  const box = (w: number, s: number, e: number, n: number) => [...at(w, s), ...at(e, n)]
  it('超過 500 公里回公里數，近的、畫面在範圍裡的不算；量到最近的一點', () => {
    const tc = at(120.68, 24.14)
    expect(farKm(box(139.7, 35.6, 139.8, 35.7), tc)).toBeGreaterThan(2000)
    expect(farKm(box(139.7, 35.6, 139.8, 35.7), tc)).toBeLessThan(2300)
    expect(farKm(box(121.5, 25, 121.6, 25.1), tc)).toBeNull()
    expect(farKm(box(100, 10, 140, 40), tc)).toBeNull()
    // 範圍的中心很遠、最近的一點很近：不算
    expect(farKm(box(121, 24, 150, 25), tc)).toBeNull()
    expect(farKm(box(90, 24, 100, 25), tc)).toBeGreaterThan(2000)
  })
})
