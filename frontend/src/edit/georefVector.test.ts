import { describe, expect, it } from 'vitest'
import { nextTick } from 'vue'
import type OlMap from 'ol/Map'
import type LineString from 'ol/geom/LineString'
import { boxOf, mapGeometry, transformedFeatures, vectorMetaOf, vectorSubjectOf } from './georefVector'
import { tempLayersOf } from './vectorImport'
import { createGeorefSession } from './georefSession'
import { fromLonLat } from 'ol/proj'
import { localToMap } from '@/shared/map/localCoord'
import type { Gcp } from './georefTable'
import type { Pt } from './georef'
import type { ImportResult } from '@/shared/edit/api'

const line = (coordinates: number[][], layer = 'BLD') => ({ type: 'Feature', properties: { Layer: layer }, geometry: { type: 'LineString', coordinates } })
const fc = (features: unknown[]) => ({ type: 'FeatureCollection' as const, features })
/** 一個本地坐標的檔：兩個圖層（同一個檔） */
function localFile(): ReturnType<typeof tempLayersOf> {
  const r: ImportResult = {
    layers: [
      { name: 'BLD', count: 1, sourceCount: 1, srsFrom: 'local', geojson: null, plane: fc([line([[0, 0], [40, 0], [40, 30], [0, 30], [0, 0]])]) },
      { name: 'RD', count: 1, sourceCount: 1, srsFrom: 'local', geojson: null, plane: fc([line([[-40, 55], [200, 55]], 'RD'), line([[40, 30], [200, 100]], 'RD')]) },
    ],
    warnings: [],
  }
  return tempLayersOf('plan.dxf', r, 'local', '#c2255c', { size: 10, sha256: 'ab'.repeat(32), encoding: 'big5' })
}

describe('向量檔對位的資料（3c2）', () => {
  it('每一點都套用（點、線、面、多部分、集合）；原本的不動', () => {
    const f = (p: Pt): Pt => [p[0] + 1, p[1] * 2]
    const poly = { type: 'Polygon', coordinates: [[[0, 0], [1, 0], [1, 1], [0, 0]]] }
    expect(mapGeometry(poly, f)).toEqual({ type: 'Polygon', coordinates: [[[1, 0], [2, 0], [2, 2], [1, 0]]] })
    expect(poly.coordinates[0][1]).toEqual([1, 0])
    expect(mapGeometry({ type: 'Point', coordinates: [3, 4] }, f)).toEqual({ type: 'Point', coordinates: [4, 8] })
    expect(mapGeometry({ type: 'GeometryCollection', geometries: [{ type: 'Point', coordinates: [0, 1] }] }, f)).toEqual({ type: 'GeometryCollection', geometries: [{ type: 'Point', coordinates: [1, 2] }] })
    expect(mapGeometry(null, f)).toBeNull()
  })

  it('資料外框：所有圖層、所有點；沒有坐標是 null', () => {
    const t = localFile()
    expect(boxOf(t.map((l) => l.plane))).toEqual([-40, 0, 200, 100])
    expect(boxOf([fc([])])).toBeNull()
  })

  it('對位的對象是整個檔：圖層、筆數、坐標說明；沒有坐標回 null', () => {
    const t = localFile()
    const v = vectorSubjectOf(t, null)!
    expect([v.id, v.title, v.layers.length, v.count, v.srsNote, v.box]).toEqual([t[0].fileId, 'plan.dxf', 2, 2, '沒有坐標（本地坐標）', [-40, 0, 200, 100]])
    expect(vectorSubjectOf([], null)).toBeNull()
  })

  it('定位檔的檔案資訊（3c3）：讀入的坐標系統（文字）、文字編碼、各圖層的名稱（不是「檔名 › 圖層」）與筆數，照讀入的順序', () => {
    const t = localFile()
    expect(vectorMetaOf(t)).toEqual({ srs: 'local', encoding: 'big5', layers: [{ name: 'BLD', count: 1 }, { name: 'RD', count: 1 }] })
    expect(t[0].title).toBe('plan.dxf › BLD')
    expect(vectorMetaOf([{ ...t[0], readSrs: 3828 }]).srs).toBe('3828')
    const v = vectorSubjectOf(t, null)!
    expect([v.sha256, v.size, v.meta.layers.length]).toEqual(['ab'.repeat(32), 10, 2])
  })

  it('轉換只動頂點：共用的頂點（建物角與道路的起點都是 (40, 30)）轉完仍在同一個位置，頂點數不變', () => {
    const t = localFile()
    const fwd = ([x, y]: Pt): Pt => [215000 + x * 0.9 + y * 0.1, 2670000 + y]
    const bld = transformedFeatures(t[0], fwd, 3826)[0].getGeometry() as LineString
    const rd = transformedFeatures(t[1], fwd, 3826)[1].getGeometry() as LineString
    expect(bld.getCoordinates()).toHaveLength(5)
    expect(rd.getCoordinates()[0][0]).toBeCloseTo(bld.getCoordinates()[2][0], 6)
    expect(rd.getCoordinates()[0][1]).toBeCloseTo(bld.getCoordinates()[2][1], 6)
    // 3826 → 地圖坐標（3857）
    const e = localToMap(fwd([0, 0]), 3826)
    expect(bld.getCoordinates()[0][0]).toBeCloseTo(e[0], 4)
    // 目標是 UTM（東京）：同一組數字換到那裡
    const u = transformedFeatures(t[0], ([x, y]) => [388000 + x, 3949000 + y], 32654)[0].getGeometry() as LineString
    const w = localToMap([388000, 3949000], 32654)
    expect(Math.hypot(u.getCoordinates()[0][0] - w[0], u.getCoordinates()[0][1] - w[1])).toBeLessThan(1e-6)
  })
})

describe('對位作業：向量檔（3c2）', () => {
  function fakeMap() {
    const layers: unknown[] = []
    const map = { addLayer(l: unknown) { layers.push(l) }, removeLayer() {}, getTargetElement: () => null, addInteraction() {}, removeInteraction() {}, on() {}, un() {}, getView: () => ({ getCenter: () => fromLonLat([120.68, 24.14]), animate() {} }) }
    return { map: map as unknown as OlMap, layers }
  }
  const at = ([x, y]: Pt): Pt => [215000 + x, 2670000 + y]
  const g = (no: number, x: number, y: number, d: Pt = [0, 0]): Gcp => { const [X, Y] = at([x, y]); return { no, col: x, row: y, x: X + d[0], y: Y + d[1], enabled: true, srcFrom: 'image', dstFrom: 'map' } }
  const sess = (points: Gcp[] = []) => {
    const t = localFile()
    const subject = vectorSubjectOf(t, points.length ? { method: 'pwaffine', srid: 3826, points, savedAt: 'x' } : null)!
    const { map, layers } = fakeMap()
    // 3c3 起向量檔也先存定位檔：假的存檔記下送出的內容
    const sent: { method: string; points: Gcp[] }[] = []
    const store = async (d: { method: string; points: Gcp[]; srid: number }) => { sent.push(d); return { method: d.method as 'pwaffine', srid: d.srid, points: d.points, savedAt: '2026/11/22 18:00' } }
    return { s: createGeorefSession({ vector: subject, map, outlierLimit: 1, zIndex: 0.5, store }), layers, sent }
  }

  it('種類、名稱、方法只有分段仿射、步驟先存定位檔（3c3 起同影像）', () => {
    const { s } = sess()
    expect([s.kind, s.title, s.image, s.method.value]).toEqual(['vector', 'plan.dxf', null, 'pwaffine'])
    expect(s.methodOptions.map((m) => m.value)).toEqual(['pwaffine'])
    expect(s.runSteps.map((x) => x.key)).toEqual(['save', 'fit', 'fold', 'update'])
    expect(s.frame).toEqual([-64, -10, 224, 110])
  })

  it('來源點的範圍是資料外框往外 10%；拖曳存到 0.001、超出範圍不改', () => {
    const { s } = sess([g(1, 0, 0), g(2, 40, 30), g(3, 200, 100)])
    expect([s.inSource(-64, -10), s.inSource(224, 110), s.inSource(-64.01, 0), s.inSource(0, 110.01)]).toEqual([true, true, false, false])
    expect(s.moveSource(2, 41.23456, 30.98765)).toBe(true)
    expect(s.points.value.find((p) => p.no === 2)).toMatchObject({ col: 41.235, row: 30.988 })
    expect(s.moveSource(2, 300, 30)).toBe(false)
    expect(s.message.value?.text).toContain('資料範圍外面')
    expect(s.points.value.find((p) => p.no === 2)).toMatchObject({ col: 41.235, row: 30.988 })
  })

  it('接回這次編輯記著的控制點；沒改過不算未儲存', () => {
    const { s } = sess([g(1, 0, 0), g(2, 40, 30), g(3, 200, 100)])
    expect(s.points.value).toHaveLength(3)
    expect(s.dirty.value).toBe(false)
    expect(s.analysis.value.methodUsed).toBe('pwaffine')
  })

  it('執行：先存定位檔、回轉換與存好的紀錄；控制點上剛好落在目標點', async () => {
    const pts = [g(1, 0, 0), g(2, 40, 30), g(3, 200, 100), g(4, -40, 55)]
    const { s, sent } = sess(pts)
    const saved: unknown[] = []
    const r = await s.execute((rec) => saved.push(rec))
    expect(sent).toHaveLength(1)
    expect(sent[0].method).toBe('pwaffine')
    expect(saved).toHaveLength(1)
    expect(r?.kind).toBe('vector')
    if (r?.kind !== 'vector') return
    const q = r.forward([40, 30])
    expect(q[0]).toBeCloseTo(215040, 6)
    expect(q[1]).toBeCloseTo(2670030, 6)
    expect(r.points).toHaveLength(4)
    expect(r.record.savedAt).toBe('2026/11/22 18:00')
    expect(s.run.value?.step).toBe(4)
  })

  it('翻面時執行擋下，說是哪兩點附近', async () => {
    // 正確的點要夠多：只有 5 點時拉偏的那一點會把整體仿射（虛擬點的位置）也拉過去，反而沒越過虛擬點
    const { s } = sess([g(1, 0, 0), g(2, 40, 30), g(3, 200, 100), g(4, -40, 55), g(6, 100, 20), g(7, 150, 80), g(8, 60, 90), g(5, 199, 50, [70, 0])])
    await nextTick()
    expect(s.analysis.value.fold?.folded).toBe(true)
    const r = await s.execute(() => {})
    expect(r).toBeNull()
    expect(s.run.value?.error?.title).toMatch(/^向量在 #\d+、#\d+ 附近翻面$/)
    expect(s.run.value?.failedAt).toBe(2)   // 存檔（0）、計算（1）都過了，停在檢查翻面
  })

  it('主地圖加了三角網與虛擬點的圖層；虛擬點一律畫、三角網勾了才畫', async () => {
    const { s, layers } = sess([g(1, 0, 0), g(2, 40, 30), g(3, 200, 100)])
    const meshLayer = layers.find((l) => (l as { getZIndex(): number }).getZIndex() === 69) as { getSource(): { getFeatures(): { get(k: string): string }[] } }
    const kinds = () => meshLayer.getSource().getFeatures().map((f) => f.get('meshKind'))
    expect(kinds().filter((k) => k === 'virtual')).toHaveLength(8)
    expect(kinds().some((k) => k?.startsWith('edge'))).toBe(false)
    s.showMesh.value = true
    await nextTick()
    expect(kinds().some((k) => k === 'edge')).toBe(true)
    expect(kinds().some((k) => k === 'edge-virtual')).toBe(true)
  })
})
