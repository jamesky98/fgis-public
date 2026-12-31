import { describe, expect, it } from 'vitest'
import { fromTwd97 } from '@/shared/map/twd97'
import { fromLonLat } from 'ol/proj'
import { convertPlane, localToMap } from '@/shared/map/localCoord'
import type { Pt } from './georef'
import {
  anchorsOf, closeGap, coversGeom, diffToPlane, isCadFile, lineToPolygon, localAxes, mapToPlane, mergeGeoms, partsOf, planeToMap, reverseLine, sizeOf, splitGeom, translate,
} from './tempGeom'
import { visibleRows, Work, type FieldDef, type Geom, type PlaneFeature } from './vectorWork'

// 臺中市區附近的 TWD97 坐標（真實量級：小數 3～9 位，往返要一模一樣）
const X = 217903.123456789
const Y = 2670751.987654321
const sq = (x: number, y: number, s = 10): Geom => ({ type: 'Polygon', coordinates: [[[x, y], [x + s, y], [x + s, y + s], [x, y + s], [x, y]]] })

describe('平面坐標 ↔ 地圖（決策紀錄第 43 條 V2）', () => {
  it('換到地圖再換回來：吸附到已有的頂點後一模一樣（沒吸附時差在 1e-6 內，不會剛好相等）', () => {
    const g = sq(X, Y)
    const og = planeToMap(g, null, 3826)
    const back = mapToPlane(og, null, 3826, anchorsOf([g]))
    expect(back).toEqual(g)
    const raw = mapToPlane(og, null, 3826) as { coordinates: Pt[][] }
    const d = Math.hypot(raw.coordinates[0][0][0] - X, raw.coordinates[0][0][1] - Y)
    expect(d).toBeLessThan(1e-6)
  })
  it('拖過的頂點不吸到別處：離已有頂點超過 1e-6 的照換算的值', () => {
    const g = sq(X, Y)
    const og = planeToMap(g, null, 3826) as unknown as { getCoordinates(): number[][][]; setCoordinates(c: number[][][]): void }
    const c = og.getCoordinates()
    c[0][1] = fromTwd97([X + 12.5, Y + 0.25])
    og.setCoordinates(c)
    const back = mapToPlane(og as never, null, 3826, anchorsOf([g])) as { coordinates: Pt[][] }
    expect(back.coordinates[0][0]).toEqual([X, Y])
    expect(back.coordinates[0][1][0]).toBeCloseTo(X + 12.5, 6)
    expect(back.coordinates[0][1][0]).not.toBe(X + 10)
  })
  it('對位過的：forward 換到 3826、inverse 換回平面坐標', () => {
    const fwd = (p: Pt): Pt => [p[0] * 2 + X, p[1] * 2 + Y]
    const inv = (p: Pt): Pt => [(p[0] - X) / 2, (p[1] - Y) / 2]
    const g: Geom = { type: 'LineString', coordinates: [[0.125, 0.5], [30.75, 2.25]] }
    const back = mapToPlane(planeToMap(g, fwd, 3826), inv, 3826, anchorsOf([g]))
    expect(back).toEqual(g)
  })
})

describe('臺灣以外的平面坐標（決策紀錄第 1 條 F2）', () => {
  it.each([['東京', 388012.345678, 3949876.54321, 32654], ['奈洛比', 257400.123456, 9857300.654321, 32737], ['跨太寬', 4098790.123456, -143636.654321, 3857]])('%s：換到地圖再換回來一模一樣', (_n, x, y, srid) => {
    const g = sq(x as number, y as number)
    const og = planeToMap(g, null, srid as number)
    const want = localToMap([x as number, y as number], srid as number)
    const c = (og as unknown as { getCoordinates(): number[][][] }).getCoordinates()[0][0]
    expect(Math.hypot(c[0] - want[0], c[1] - want[1])).toBeLessThan(1e-9)
    expect(mapToPlane(og, null, srid as number, anchorsOf([g]))).toEqual(g)
  })
  it('位移的軸：UTM 圖層在同一個 UTM 直接加；TWD97 TM2 圖層選 UTM 以外的要換', () => {
    const a = localAxes(32654, null, null, 32654)
    expect([a.forward, a.inverse]).toEqual([null, null])
    // 圖層是 UTM 51N、當地坐標系統是 TWD97 TM2：照 TM2 的軸移 1000 公尺
    const p0 = convertPlane([X, Y], 3826, 32651)
    const b = localAxes(3826, null, null, 32651)
    const q = translate({ type: 'Point', coordinates: p0 }, [1000, 0], b.forward, b.inverse).coordinates as Pt
    const back = convertPlane(q, 32651, 3826)
    expect(Math.hypot(back[0] - X - 1000, back[1] - Y)).toBeLessThan(1e-5)
  })
  it('離中央經線 9 度以內才收；3857 哪裡都可以', () => {
    const at = (lon: number) => planeToMap({ type: 'Point', coordinates: fromLonLat([lon, 10]) }, null, 3857)
    expect([129.9, 130.1, 112.1, 111.9].map((l) => coversGeom(at(l), 3826))).toEqual([true, false, true, false])
    expect(coversGeom(at(36.8), 3857)).toBe(true)
    // 一條線只要有一點在外面就不收（最後一點）
    const line = planeToMap({ type: 'LineString', coordinates: [fromLonLat([121, 24]), fromLonLat([140, 24])] }, null, 3857)
    expect(coversGeom(line, 3826)).toBe(false)
  })
  it('工作檔：沒記坐標系統的是 TWD97 TM2；圖層是別的就換過去，相同、本地坐標的原樣', () => {
    const d = { fields: [], cells: [], nextKey: 0, geoms: [[0, { type: 'Point', coordinates: [X, Y] }], [1, null]] as [number, Geom | null][] }
    expect(diffToPlane(d, 3826)).toBe(d)
    expect(diffToPlane(d, null)).toBe(d)
    expect(diffToPlane({ ...d, srid: null }, 32651).geoms![0][1]!.coordinates).toEqual([X, Y])
    const u = diffToPlane(d, 32651)
    expect(u.geoms![0][1]!.coordinates).toEqual(convertPlane([X, Y], 3826, 32651))
    expect([u.geoms![1][1], u.srid]).toEqual([null, 32651])
    expect(diffToPlane({ ...u }, 32651).geoms).toEqual(u.geoms)
  })
})

describe('拆開、合併、反轉、平移', () => {
  it('拆開：面積最大的那塊留在原列，其他照原本的順序；有洞的面算一塊', () => {
    const small = sq(0, 0, 1).coordinates
    const big = (sq(10, 0, 5).coordinates as Pt[][]).concat([[[11, 1], [12, 1], [12, 2], [11, 1]]])
    const mid = sq(30, 0, 3).coordinates
    const parts = splitGeom({ type: 'MultiPolygon', coordinates: [small, big, mid] })!
    expect(parts.map((p) => p.coordinates)).toEqual([big, small, mid])
    // 反過來排：最大的在最後也一樣挑得到
    expect(splitGeom({ type: 'MultiPolygon', coordinates: [mid, small, big] })![0].coordinates).toEqual(big)
    expect(splitGeom({ type: 'Polygon', coordinates: small })).toBeNull()
    expect(splitGeom({ type: 'MultiPolygon', coordinates: [small] })).toBeNull()
  })
  it('拆開多線留最長的；多點留第一個', () => {
    const r = splitGeom({ type: 'MultiLineString', coordinates: [[[0, 0], [1, 0]], [[0, 5], [9, 5]]] })!
    expect(r[0].coordinates).toEqual([[0, 5], [9, 5]])
    expect(splitGeom({ type: 'MultiPoint', coordinates: [[1, 1], [2, 2]] })!.map((p) => p.coordinates)).toEqual([[1, 1], [2, 2]])
  })
  it('合併：同一種才合，結果是多塊（每塊原樣）；點、線、面混著回 null', () => {
    const m = mergeGeoms([sq(0, 0), { type: 'MultiPolygon', coordinates: [sq(20, 0).coordinates, sq(40, 0).coordinates] }])!
    expect(m.type).toBe('MultiPolygon')
    expect(partsOf(m)).toHaveLength(3)
    expect(mergeGeoms([sq(0, 0), { type: 'LineString', coordinates: [[0, 0], [1, 1]] }])).toBeNull()
    expect(mergeGeoms([sq(0, 0)])).toBeNull()
  })
  it('反轉：線頭尾對調，多段的段落順序也倒過來；面回 null', () => {
    expect(reverseLine({ type: 'LineString', coordinates: [[0, 0], [1, 0], [2, 1]] })!.coordinates).toEqual([[2, 1], [1, 0], [0, 0]])
    expect(reverseLine({ type: 'MultiLineString', coordinates: [[[0, 0], [1, 0]], [[5, 5], [6, 6]]] })!.coordinates).toEqual([[[6, 6], [5, 5]], [[1, 0], [0, 0]]])
    expect(reverseLine(sq(0, 0))).toBeNull()
  })
  it('平移：對位過的在 3826 移（分段仿射不是平移），沒對位的直接加', () => {
    expect(translate({ type: 'Point', coordinates: [X, Y] }, [1.5, -2], null, null).coordinates).toEqual([X + 1.5, Y - 2])
    const fwd = (p: Pt): Pt => [p[0] * 2, p[1] * 2]
    const inv = (p: Pt): Pt => [p[0] / 2, p[1] / 2]
    expect(translate({ type: 'Point', coordinates: [10, 10] }, [4, 2], fwd, inv).coordinates).toEqual([12, 11])
  })
  it('位移照當地坐標系統的軸：TWD67 同 TM2、UTM 差一點角度，對位過的也對', () => {
    const p: Geom = { type: 'Point', coordinates: [X, Y] }
    const go = (srid: number) => { const a = localAxes(srid, null, null, 3826); return translate(p, [1000, 0], a.forward, a.inverse).coordinates as Pt }
    expect(go(3826)).toEqual([X + 1000, Y])
    expect(go(3828)).toEqual([X + 1000, Y])
    for (const srid of [32650, 32651]) {
      const q = go(srid)
      const [a, b] = [convertPlane([X, Y], 3826, srid), convertPlane(q, 3826, srid)]
      expect(b[0] - a[0]).toBeCloseTo(1000, 5)
      expect(b[1] - a[1]).toBeCloseTo(0, 5)
      expect(Math.abs(q[1] - Y)).toBeGreaterThan(5) // 直接照 TM2 的軸會差這麼多
    }
    const fwd = (c: Pt): Pt => [c[0] + X, c[1] + Y]
    const inv = (c: Pt): Pt => [c[0] - X, c[1] - Y]
    const ax = localAxes(32651, fwd, inv, 3826)
    const r = translate({ type: 'Point', coordinates: [0, 0] }, [1000, 0], ax.forward, ax.inverse).coordinates as Pt
    const want = go(32651)
    expect(Math.hypot(r[0] + X - want[0], r[1] + Y - want[1])).toBeLessThan(1e-6)
  })
  it('大小：面是外環減洞（公尺²），線是長度', () => {
    expect(sizeOf(sq(0, 0, 10))).toBe(100)
    expect(sizeOf({ type: 'Polygon', coordinates: [(sq(0, 0, 10).coordinates as Pt[][])[0], (sq(2, 2, 2).coordinates as Pt[][])[0]] })).toBe(96)
    expect(sizeOf({ type: 'LineString', coordinates: [[0, 0], [3, 4]] })).toBe(5)
  })
})

describe('封閉的線轉成面（只有 DXF、DGN）', () => {
  const ring = [[X, Y], [X + 10, Y], [X + 10, Y + 10], [X, Y + 10]]
  it('頭尾在容許距離內才轉，尾巴換成頭那一點；剛好同一點的不動', () => {
    const near = { type: 'LineString', coordinates: [...ring, [X + 0.03, Y + 0.02]] }
    expect(closeGap(near)).toBeCloseTo(Math.hypot(0.03, 0.02), 9)
    const p = lineToPolygon(near, 0.05)!
    expect(p.type).toBe('Polygon')
    const r = (p.coordinates as Pt[][])[0]
    expect(r[r.length - 1]).toEqual([X, Y])
    expect(r).toHaveLength(5)
    expect(lineToPolygon(near, 0.01)).toBeNull()
    const exact = { type: 'LineString', coordinates: [...ring, [X, Y]] }
    expect((lineToPolygon(exact, 0)!.coordinates as Pt[][])[0]).toEqual([...ring, [X, Y]])
  })
  it('圍不成面（不同的頂點少於 3 個）、不是線：不能轉', () => {
    expect(closeGap({ type: 'LineString', coordinates: [[0, 0], [1, 0], [0, 0]] })).toBeNull()
    expect(closeGap(sq(0, 0))).toBeNull()
  })
  it('多段的每一段都要封閉，轉成多塊面；距離用 forward 換成公尺', () => {
    const ml = { type: 'MultiLineString', coordinates: [[...ring, [X, Y]], [[0, 0], [1, 0], [1, 1], [0.01, 0]]] }
    expect(lineToPolygon(ml, 0.05)!.type).toBe('MultiPolygon')
    const fwd = (p: Pt): Pt => [p[0] * 10, p[1] * 10]
    expect(closeGap({ type: 'LineString', coordinates: [[0, 0], [1, 0], [1, 1], [0.01, 0]] }, fwd)).toBeCloseTo(0.1, 9)
    // 不從原點開始（原點乘幾倍都是原點，頭那一點沒換也會蒙對）
    expect(closeGap({ type: 'LineString', coordinates: [[3, 2], [4, 2], [4, 3], [3.01, 2]] }, fwd)).toBeCloseTo(0.1, 9)
  })
  it('只有 DXF、DGN 是 CAD 檔', () => {
    expect(isCadFile('地形圖_1050.DXF')).toBe(true)
    expect(isCadFile('a.dgn')).toBe(true)
    expect(isCadFile('a.shp.zip')).toBe(false)
    expect(isCadFile('a.geojson')).toBe(false)
  })
})

const FIELDS: FieldDef[] = [{ key: 'o0', name: 'NAME', type: 'text', width: 10, precision: 0 }]
function geomWork() {
  const feats: PlaneFeature[] = [0, 1, 2].map((i) => ({ type: 'Feature', properties: { NAME: `n${i}` }, geometry: sq(i * 20, 0) }))
  return { feats, w: new Work(FIELDS, feats.map((f) => f.properties!), feats) }
}

describe('工作資料的幾何（改形狀、新增、刪除，跟屬性同一條復原）', () => {
  it('改幾何：plane.features 跟著改，形狀欄標「已改」；復原回原本那一份就不算改過', () => {
    const { feats, w } = geomWork()
    w.change({ geoms: [{ row: 1, geom: sq(25, 0) }] })
    expect(feats[1].geometry).toEqual(sq(25, 0))
    expect(w.shapeState(1)).toBe('changed')
    expect(w.shapeState(0)).toBeNull()
    expect(w.pristine()).toBe(false)
    w.undo()
    expect(w.lastUndoGeomRows).toEqual([1])
    expect(w.shapeState(1)).toBeNull()
    expect(w.pristine()).toBe(true)
  })
  it('新增：接在原檔之後、屬性空白（複製時帶值）；復原拿掉', () => {
    const { feats, w } = geomWork()
    const rows = w.change({ add: [{ geom: sq(99, 0) }, { geom: sq(120, 0), values: { o0: 'copy' } }] })
    expect(rows).toEqual([3, 4])
    expect(feats).toHaveLength(5)
    expect(w.rows[3].o0).toBeNull()
    expect(w.rows[4].o0).toBe('copy')
    expect(w.shapeState(3)).toBe('new')
    expect(w.shapeCounts()).toEqual({ changed: 0, added: 2, deleted: 0 })
    w.undo()
    expect(feats).toHaveLength(3)
    expect(w.count).toBe(3)
  })
  it('刪除只標記：列號不變、預設不顯示（打開「顯示刪除的」看得到）；復原取消刪除', () => {
    const { feats, w } = geomWork()
    w.change({ del: [0, 2] })
    expect(feats[0].deleted).toBe(true)
    expect(w.liveRows()).toEqual([1])
    const o = { q: '', onlySelected: false, selected: new Set<number>(), sortKey: null, sortDir: 1 as const }
    expect(visibleRows(w, o)).toEqual([1])
    expect(visibleRows(w, { ...o, showDeleted: true })).toEqual([0, 1, 2])
    expect(w.shapeState(2)).toBe('deleted')
    w.undo()
    expect(w.liveRows()).toEqual([0, 1, 2])
    expect(feats[0].deleted).toBeUndefined()
  })
  it('幾何與屬性同一條復原：先改值、再改形狀，復原先回形狀', () => {
    const { w } = geomWork()
    w.setCells([{ row: 0, key: 'o0', value: 'x' }])
    w.change({ geoms: [{ row: 0, geom: sq(1, 1) }] })
    w.undo()
    expect(w.shapeState(0)).toBeNull()
    expect(w.rows[0].o0).toBe('x')
    w.undo()
    expect(w.rows[0].o0).toBe('n0')
  })
  it('什麼都沒改（同一份幾何、刪已刪的）不算一步', () => {
    const { feats, w } = geomWork()
    expect(w.change({ geoms: [{ row: 0, geom: feats[0].geometry }] })).toBeNull()
    w.change({ del: [1] })
    expect(w.change({ del: [1] })).toBeNull()
    expect(w.change({ undel: [0] })).toBeNull()
  })
  it('存的差異：改過的幾何、新增的列（含幾何與值）、刪除的列號；接回後一樣（新的列號接在原檔之後）', () => {
    const a = geomWork()
    a.w.change({ geoms: [{ row: 2, geom: sq(41, 1) }], del: [0] })
    const [r] = a.w.change({ add: [{ geom: sq(77, 7) }] })!
    a.w.setCells([{ row: r, key: 'o0', value: '新的' }])
    const d = JSON.parse(JSON.stringify(a.w.diff()))
    expect(d.added).toBe(1)
    expect(d.deleted).toEqual([0])
    expect(d.geoms.map((x: [number, Geom]) => x[0])).toEqual([2, 3])
    const b = geomWork()
    b.w.applyDiff(d)
    expect(b.feats).toHaveLength(4)
    expect(b.feats[3].geometry).toEqual(sq(77, 7))
    expect(b.w.rows[3].o0).toBe('新的')
    expect(b.w.isDeleted(0)).toBe(true)
    expect(b.feats[2].geometry).toEqual(sq(41, 1))
    expect(b.w.shapeState(2)).toBe('changed')
    expect(b.w.shapeState(1)).toBeNull()
  })
  it('V1 存的差異（沒有幾何的三項）照舊接得回', () => {
    const { w } = geomWork()
    w.applyDiff({ fields: FIELDS, cells: [[1, 'o0', 'v1']], nextKey: 1 })
    expect(w.rows[1].o0).toBe('v1')
    expect(w.count).toBe(3)
    expect(w.shapeCounts()).toEqual({ changed: 0, added: 0, deleted: 0 })
  })

  it('新增的列整列都是新的：不標橘底、不算「已修改」，但值照樣存進差異', () => {
    const { w } = geomWork()
    const [r] = w.change({ add: [{ geom: sq(0, 50), values: { o0: 'copy' } }] })!
    w.setCells([{ row: 0, key: 'o0', value: 'changed' }])
    expect(w.isEdited(r, 'o0')).toBe(false)
    expect(w.isEdited(0, 'o0')).toBe(true)
    expect(w.modifiedCount()).toBe(1)
    expect(w.diff().cells).toEqual([[0, 'o0', 'changed'], [r, 'o0', 'copy']])
  })
})

