import { describe, expect, it } from 'vitest'
import { planeRange } from '@jamesky98/taiwan-crs'
import { fromLonLat, transform } from 'ol/proj'
import { geodesicDistance, mapDistance } from './geodesic'
import {
  activeSrid, activeSridAtMap, convertPlane, ensureUtmProjection, formatLonLat, isLocalSrid, isPlaneSrid, localCoord, localPref, localSridAt, localToMap, mapToLocal, parseLatLon, parseLocal, planeSridFor, planeSridOf, sridName, utmChoices,
} from './localCoord'
import { isMiddleButton } from './middlePan'

describe('localSridAt（同 core.local_srid_at）', () => {
  it('臺灣用 3826，邊界也算', () => {
    expect(localSridAt(120.68, 24.14)).toBe(3826)
    expect(localSridAt(118, 21.5)).toBe(3826)
    expect(localSridAt(122.5, 26.5)).toBe(3826)
  })
  it('臺灣外用 UTM 帶，南北半球分開', () => {
    expect(localSridAt(139.69, 35.69)).toBe(32654) // 東京
    expect(localSridAt(-0.13, 51.5)).toBe(32630) // 倫敦
    expect(localSridAt(151.2, -33.87)).toBe(32756) // 雪梨
    expect(localSridAt(-180, 0)).toBe(32601)
    expect(localSridAt(180, 0)).toBe(32660)
    expect(localSridAt(122.6, 24)).toBe(32651) // 剛出臺灣範圍
  })
})

describe('坐標文字', () => {
  it('經緯度：緯度在前、8 位小數（約 1 mm）', () => {
    expect(formatLonLat(120.684123456, 24.137654321)).toBe('24.13765432, 120.68412346')
  })
  it('TWD97：已知點（中央經線 121°、赤道 → X 250000、Y 0；臺中）', () => {
    const c = localCoord(121, 0, 3826)
    expect(c.text).toBe('250000.000, 0.000')
    const tc = localCoord(120.684, 24.137)
    expect(tc.srid).toBe(3826)
    expect(tc.name).toBe('TWD97 TM2')
    const [x, y] = tc.text.split(', ').map(Number)
    expect(x).toBeGreaterThan(217000)
    expect(x).toBeLessThan(219000)
    expect(y).toBeGreaterThan(2670000)
    expect(y).toBeLessThan(2672000)
  })
  it('UTM：中央經線上 X = 500000，南半球 Y 加 10,000 km', () => {
    expect(localCoord(141, 0.0, 32654).text).toBe('500000.000, 0.000')
    const s = localCoord(147, -10)
    expect(s.name).toBe('UTM 55S')
    expect(s.text.startsWith('500000.000, ')).toBe(true)
    expect(Number(s.text.split(', ')[1])).toBeGreaterThan(8_800_000)
    expect(sridName(32651)).toBe('UTM 51N')
  })
})

describe('isMiddleButton', () => {
  it('只認滑鼠中鍵', () => {
    expect(isMiddleButton({ pointerType: 'mouse', button: 1 })).toBe(true)
    expect(isMiddleButton({ pointerType: 'mouse', button: 0 })).toBe(false)
    expect(isMiddleButton({ pointerType: 'mouse', button: 2 })).toBe(false)
    expect(isMiddleButton({ pointerType: 'touch', button: 1 })).toBe(false)
    expect(isMiddleButton({ pointerType: 'pen', button: 1 })).toBe(false)
  })
})

describe('帳號偏好在這個位置用哪一個', () => {
  it('臺灣：偏好照用；沒有偏好是 TWD97 TM2', () => {
    expect(activeSrid(120.68, 24.14, null)).toBe(3826)
    expect([3826, 3828, 32650, 32651].map((p) => activeSrid(120.68, 24.14, p))).toEqual([3826, 3828, 32650, 32651])
  })
  it('臺灣外不用 TWD97、TWD67；離中央經線 9 度以上的 UTM 改自動', () => {
    expect([3826, 3828].map((p) => activeSrid(139.69, 35.69, p))).toEqual([32654, 32654])
    expect(activeSrid(139.69, 35.69, 32651)).toBe(32654) // 差 16.7 度
    expect(activeSrid(120.68, 24.14, 32610)).toBe(3826)
    expect(activeSrid(131.9, 35, 32651)).toBe(32651) // 差 8.9 度
    expect(activeSrid(132.1, 35, 32651)).toBe(32653)
    expect(activeSrid(-179, 10, 32660)).toBe(32660) // 跨換日線：第 60 帶中央 177°E，差 4 度
  })
  it('地圖坐標照目前的偏好', () => {
    const c = fromLonLat([120.68, 24.14])
    localPref.value = 32651
    expect(activeSridAtMap(c)).toBe(32651)
    expect(localCoord(120.68, 24.14).name).toBe('UTM 51N')
    localPref.value = null
    expect(activeSridAtMap(c)).toBe(3826)
  })
  it('能選的清單同資料庫 core.local_crs_ok', () => {
    for (const n of [3826, 3828, 32601, 32660, 32701, 32760]) expect(isLocalSrid(n), String(n)).toBe(true)
    for (const n of [4326, 3857, 32600, 32661, 32700, 32761, 32651.5, '3826', null]) expect(isLocalSrid(n), String(n)).toBe(false)
  })
  it('附近的 UTM 帶', () => {
    expect(utmChoices(120.68, 24.14, null)).toEqual([32650, 32651])
    expect(utmChoices(123, 24, null)).toEqual([32651]) // 正好在中央經線：左右 3 度內只有這一帶
    expect(utmChoices(120.68, 24.14, 32652)).toEqual([32650, 32651, 32652])
  })
})

describe('換算和 PROJ（資料庫、GDAL）一致', () => {
  // 數字由 pyproj 3.7.2 算（2026-12-03）：120.6954321, 24.1234567
  const TM2 = [219042.3097931446, 2668729.3408228722]
  const REF: [number, number, number][] = [
    [3826, TM2[0], TM2[1]], [3828, 218213.7207931446, 2668936.2558228723],
    [32650, 875681.5713397774, 2672851.2152672876], [32651, 265781.73036831163, 2669820.883415315],
  ]
  const c = fromLonLat([120.6954321, 24.1234567])
  it.each(REF)('%i：地圖、TM2、經緯度換過去都差不到 0.01 mm，換回來也是', (srid, x, y) => {
    for (const p of [mapToLocal(c, srid), convertPlane(TM2, 3826, srid)]) expect(Math.hypot(p[0] - x, p[1] - y)).toBeLessThan(1e-5)
    expect(localCoord(120.6954321, 24.1234567, srid).text).toBe(`${x.toFixed(3)}, ${y.toFixed(3)}`)
    const t = convertPlane([x, y], srid, 3826)
    expect(Math.hypot(t[0] - TM2[0], t[1] - TM2[1])).toBeLessThan(1e-5)
    const m = localToMap([x, y], srid)
    expect(Math.hypot(m[0] - c[0], m[1] - c[1])).toBeLessThan(1e-5)
  })
  it('向 OpenLayers 登記的（影像重投影用）是同一套：3826 載入就有；UTM 是 proj4 的，不是內建的', () => {
    ensureUtmProjection(32650) // 這一點在 50 帶的邊緣，內建的會差超過 0.01 mm
    for (const [srid, x, y] of REF.filter(([n]) => n === 3826 || n === 32650)) {
      const p = transform(c, 'EPSG:3857', `EPSG:${srid}`)
      expect(Math.hypot(p[0] - x, p[1] - y), String(srid)).toBeLessThan(1e-5)
    }
  })
  it('TWD97 TM2 原樣傳回，不多出尾數', () => {
    expect(convertPlane([217900.123, 2670750.456], 3826, 3826)).toEqual([217900.123, 2670750.456])
    expect(convertPlane([217900.123, 2670750.456], 3826, 3826)).toEqual([217900.123, 2670750.456])
  })
})

describe('平面坐標系統的選擇與往返（決策紀錄第 1 條 F2）', () => {
  it('全世界每 5 度一點：自動選的往返差不到 0.01 mm（存 TWD97 TM2 的話離 121°E 約 90 度的地方算不回來）', () => {
    let worst = 0
    let bad3826 = 0
    for (let lon = -180; lon < 180; lon += 5) {
      for (let lat = -80; lat <= 84; lat += 5) {
        const c = fromLonLat([lon, lat])
        const go = (s: number) => { let m: number[]; try { m = localToMap(mapToLocal(c, s), s) } catch { return NaN } return Math.hypot(m[0] - c[0], m[1] - c[1]) * Math.cos((lat * Math.PI) / 180) }
        worst = Math.max(worst, go(planeSridFor([lon, lat, lon, lat])))
        if (!(go(3826) < 0.001)) bad3826++
      }
    }
    expect(worst).toBeLessThan(1e-5)
    expect(bad3826).toBeGreaterThan(50)
  })
  it('範圍：臺灣 3826、其他 UTM、跨得太寬 3857（東、西任一邊超過都算）', () => {
    expect(planeSridFor([120, 22, 122, 25])).toBe(3826)
    expect(planeSridFor([139, 35, 140, 36])).toBe(32654)
    expect(planeSridFor([36, -2, 37, -1])).toBe(32737)
    expect(planeSridFor([110, 20, 131, 27])).toBe(3857)
    expect(planeSridFor([-180, -60, 180, 80])).toBe(3857)
    // 中心在 32630（中央經線 −3）：東邊 5.9 度可以；往西到 −12.1 度、往東到 6.1 度超過
    expect(planeSridFor([-7, 50, 5.9, 52])).toBe(32630)
    expect(planeSridFor([-12.1, 50, 6, 52])).toBe(3857)
    expect(planeSridFor([-6.2, 50, 6.1, 52])).toBe(3857)
  })
  it('名稱與可用的代碼', () => {
    expect([sridName(3857), sridName(32737)]).toEqual(['Web Mercator', 'UTM 37S'])
    expect([3826, 3857, 32601, 32760].every(isPlaneSrid)).toBe(true)
    expect([3828, 4326, 32661, null, '3826'].some(isPlaneSrid)).toBe(false)
    expect([planeSridOf(undefined), planeSridOf(32654)]).toEqual([3826, 32654])
  })
})

describe('輸入坐標', () => {
  it('畫面顯示的坐標貼回來都收：金門、馬祖、澎湖在 TM2 的 X 可以是負的', () => {
    for (const srid of [3826, 3828]) {
      for (const [lon, lat] of [[118.32, 24.44], [119.95, 26.16], [119.57, 23.57], [118, 21.5], [122.5, 26.5]]) {
        const [x, y] = localCoord(lon, lat, srid).text.split(', ')
        expect(parseLocal(x, y, srid), `${srid} ${lon} ${lat}`).toEqual([Number(x), Number(y)])
      }
    }
    expect(localCoord(118.32, 24.44).text).toBe('-21798.040, 2706384.565')
  })
  it('超出範圍的訊息裡，數字和套件實際的範圍一致', () => {
    const n = (v: number) => v.toLocaleString('en-US')
    for (const srid of [3826, 3828, 32651]) {
      const r = planeRange(srid)!
      const e = parseLocal('21790', '267075', srid)
      expect(e).toEqual({ error: expect.stringContaining(`X ${n(r.minX)}～${n(r.maxX)}、Y ${n(r.minY)}～${n(r.maxY)}`) })
    }
  })
  it('3825 套件認得，但本站不收（同 core.local_crs_ok、core.plane_crs_ok）', () => {
    expect([isLocalSrid(3825), isPlaneSrid(3825)]).toEqual([false, false])
  })
  it('正常輸入，可帶千分位逗號與空白；UTM 用自己的範圍', () => {
    expect(parseLocal('217,900.12', ' 2670750.34 ', 3826)).toEqual([217900.12, 2670750.34])
    expect(parseLocal('875681.57', '2672851.2', 32650)).toEqual([875681.57, 2672851.2])
  })
  it('X、Y 填反、輸入經緯度、範圍外、空白：說明哪裡不對', () => {
    for (const s of [3826, 32651]) {
      expect(parseLocal('2670750', '217900', s)).toEqual({ error: expect.stringContaining('填反') })
      expect(parseLocal('120.68', '24.13', s)).toEqual({ error: expect.stringContaining('經緯度') })
      expect(parseLocal('', '2670750', s)).toEqual({ error: expect.stringContaining('數字') })
      expect(parseLocal('21790', '267075', s)).toEqual({ error: expect.stringContaining('範圍') })
    }
  })
  it('經緯度：緯度在前；填反或超出範圍擋下', () => {
    expect(parseLatLon('24.12345678', '120.5')).toEqual({ lon: 120.5, lat: 24.12345678 })
    expect(parseLatLon('120.5', '24.1')).toEqual({ error: expect.stringContaining('填反') })
    expect(parseLatLon('24.1', '')).toEqual({ error: expect.stringContaining('數字') })
  })
})

describe('距離（WGS84 橢球面；同資料庫 core.dist_m）', () => {
  it('和 pyproj.Geod 一致', () => {
    const cases: [number[], number[], number][] = [
      [[120.684, 24.137], [120.685, 24.138], 150.3303], [[120.6954, 24.1234], [120.6954, 24.1235], 11.076001],
      [[121.5, 25.05], [120.2, 23.0], 262757.517152], [[139.7, 35.68], [-0.13, 51.5], 9584357.829851],
    ]
    for (const [a, b, d] of cases) {
      expect(Math.abs(geodesicDistance(a, b) - d)).toBeLessThan(1e-4)
      expect(Math.abs(mapDistance(fromLonLat(a), fromLonLat(b)) - d)).toBeLessThan(1e-3)
    }
    expect(geodesicDistance([120, 24], [120, 24])).toBe(0)
  })
})
