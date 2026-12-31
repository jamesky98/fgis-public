import { describe, expect, it } from 'vitest'
import { fromLonLat, toLonLat } from 'ol/proj'
import { fromTwd97, toTwd97 } from './twd97'

describe('TWD97 換算', () => {
  it('中央經線 121° 上的點，X 正好是 250,000（假東距）；赤道 Y 是 0', () => {
    const [x, y] = toTwd97(fromLonLat([121, 0]))
    expect(x).toBeCloseTo(250000, 3)
    expect(y).toBeCloseTo(0, 3)
  })

  it('北距與獨立計算一致：中央經線上 Y＝0.9999 × 子午線弧長（GRS80，數值積分；尺度因子或橢球寫錯會差數百公尺）', () => {
    const a = 6378137
    const f = 1 / 298.257222101
    const e2 = f * (2 - f)
    const lat = (24 * Math.PI) / 180
    const steps = 20000
    let m = 0
    for (let i = 0; i <= steps; i++) {
      const phi = (lat * i) / steps
      const w = i === 0 || i === steps ? 1 : i % 2 ? 4 : 2
      m += w * ((a * (1 - e2)) / Math.pow(1 - e2 * Math.sin(phi) ** 2, 1.5))
    }
    m *= lat / steps / 3
    const [x, y] = toTwd97(fromLonLat([121, 24]))
    expect(x).toBeCloseTo(250000, 3)
    expect(Math.abs(y - 0.9999 * m)).toBeLessThan(0.01)
  })

  it('臺中一帶：往返誤差在 1 mm 以內', () => {
    const xy: [number, number] = [217912.345, 2670765.432]
    const back = toTwd97(fromTwd97(xy))
    expect(Math.hypot(back[0] - xy[0], back[1] - xy[1])).toBeLessThan(0.001)
    const [lon, lat] = toLonLat(fromTwd97(xy))
    expect(lon).toBeGreaterThan(120.6)
    expect(lon).toBeLessThan(120.7)
    expect(lat).toBeGreaterThan(24.1)
    expect(lat).toBeLessThan(24.2)
  })
})
