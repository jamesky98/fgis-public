import { describe, expect, it } from 'vitest'
import { formatLonLat, localCoord, localSridAt, sridName } from './localCoord'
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
  it('經緯度：緯度在前、6 位小數', () => {
    expect(formatLonLat(120.684123456, 24.137654321)).toBe('24.137654, 120.684123')
  })
  it('TWD97：已知點（中央經線 121°、赤道 → X 250000、Y 0；臺中）', () => {
    const c = localCoord(121, 0, 3826)
    expect(c.text).toBe('250000.00, 0.00')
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
    expect(localCoord(141, 0.0, 32654).text).toBe('500000.00, 0.00')
    const s = localCoord(147, -10)
    expect(s.name).toBe('UTM 55S')
    expect(s.text.startsWith('500000.00, ')).toBe(true)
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
