import { describe, expect, it } from 'vitest'
import { effectiveMethod, fitTransform, foldCheck, GeorefError, orientationSign, trendDeviation, residuals, toPlane, type Pt } from './georef'

// 真值：一張 10712×11536 的正射影像（使用者 R03 那張的大小，資料來源紀錄），每像素 0.25 m，左上角在臺中市區，轉 1.5 度
const W = 10712
const H = 11536
const rot = (1.5 * Math.PI) / 180
const truth = ([x, y]: Pt): Pt => [   // 像素平面（欄, −列）→ 3826
  217000 + 0.25 * (Math.cos(rot) * x - Math.sin(rot) * y),
  2672000 + 0.25 * (Math.sin(rot) * x + Math.cos(rot) * y),
]
const px = (c: number, r: number) => toPlane(c, r)
// 散在影像上的 8 個點（不規則，避免剛好對稱）
const SRC: Pt[] = [px(500, 700), px(10100, 400), px(9800, 11000), px(800, 10900), px(5300, 5900), px(2600, 3100), px(7900, 8300), px(4100, 9600)]
const DST = SRC.map(truth)
const dist = (a: Pt, b: Pt) => Math.hypot(a[0] - b[0], a[1] - b[1])

describe('fitTransform', () => {
  it('仿射、相似、投影、TPS：真值是相似轉換時都還原得回來（TWD97 的大坐標不失準）', () => {
    for (const m of ['affine', 'helmert', 'projective', 'tps'] as const) {
      const t = fitTransform(m, SRC, DST)
      expect(t.method).toBe(m)
      for (const p of [px(0, 0), px(W, H), px(3000, 7000)]) {
        expect(dist(t.forward(p), truth(p))).toBeLessThan(1e-4)
        expect(dist(t.inverse(truth(p)), p)).toBeLessThan(1e-3)   // 像素
      }
    }
  })

  it('剛好最少點數時各方法都通過控制點（相似 2、仿射 3、投影 4）', () => {
    const noisy = DST.map(([x, y], i): Pt => [x + [0.3, -0.2, 0.5, -0.4][i % 4], y + [0.1, 0.4, -0.3, 0.2][i % 4]])
    for (const [m, n] of [['helmert', 2], ['affine', 3], ['projective', 4]] as const) {
      const t = fitTransform(m, SRC.slice(0, n), noisy.slice(0, n))
      expect(Math.max(...residuals(t, SRC.slice(0, n), noisy.slice(0, n)))).toBeLessThan(1e-6)
    }
  })

  it('TPS：控制點有誤差時殘差仍是零，正向與反向在控制點上互逆', () => {
    const noisy = DST.map(([x, y], i): Pt => [x + Math.sin(i) * 0.8, y + Math.cos(i * 1.7) * 0.8])
    const t = fitTransform('tps', SRC, noisy)
    expect(Math.max(...residuals(t, SRC, noisy))).toBeLessThan(1e-6)
    SRC.forEach((p, i) => expect(dist(t.inverse(noisy[i]), p)).toBeLessThan(1e-5))
    // 最小平方法的仿射殘差就不是零
    const a = fitTransform('affine', SRC, noisy)
    expect(Math.max(...residuals(a, SRC, noisy))).toBeGreaterThan(0.1)
  })

  it('點的順序反過來結果一樣', () => {
    const noisy = DST.map(([x, y], i): Pt => [x + (i % 3) * 0.4, y - (i % 2) * 0.6])
    const t1 = fitTransform('tps', SRC, noisy)
    const t2 = fitTransform('tps', [...SRC].reverse(), [...noisy].reverse())
    for (const p of [px(1234, 5678), px(W, 0)]) expect(dist(t1.forward(p), t2.forward(p))).toBeLessThan(1e-6)
  })

  it('點數不夠：所選方法 → 相似（2 點）→ 算不出來（1 點）', () => {
    expect(effectiveMethod('tps', 3)).toBe('tps')
    expect(effectiveMethod('tps', 2)).toBe('helmert')
    expect(effectiveMethod('projective', 3)).toBe('helmert')
    expect(effectiveMethod('affine', 1)).toBeNull()
    expect(fitTransform('tps', SRC.slice(0, 2), DST.slice(0, 2)).method).toBe('helmert')
    expect(() => fitTransform('tps', SRC.slice(0, 1), DST.slice(0, 1))).toThrow(GeorefError)
  })

  it('控制點排成一直線或重複：丟出說明，不回傳失準的結果', () => {
    const line: Pt[] = [px(0, 0), px(1000, 1000), px(2000, 2000), px(3000, 3000)]
    expect(() => fitTransform('affine', line, line.map(truth))).toThrow(GeorefError)
    expect(() => fitTransform('tps', line, line.map(truth))).toThrow(GeorefError)
    const dup: Pt[] = [SRC[0], SRC[0], SRC[1]]
    expect(() => fitTransform('tps', dup, dup.map(truth))).toThrow(GeorefError)
  })
})

describe('trendDeviation（最小中位數法）', () => {
  const worstOf = (d: number[]) => d.indexOf(Math.max(...d))
  it('點錯一點：只有那一點偏離，其他點幾乎是零（留一法會把誤差攤到別的點上）', () => {
    const wrong = DST.map((p, i): Pt => (i === 4 ? [p[0] + 5, p[1] - 3] : p))
    const d = trendDeviation('affine', SRC, wrong)!
    expect(worstOf(d)).toBe(4)
    expect(d[4]).toBeCloseTo(Math.hypot(5, 3), 6)
    d.forEach((x, i) => { if (i !== 4) expect(x).toBeLessThan(1e-4) })
    // 沒有點錯時都很小
    expect(Math.max(...trendDeviation('affine', SRC, DST)!)).toBeLessThan(1e-4)
  })

  it('點錯的點換到第一個、或點的順序反過來，結果一樣', () => {
    const wrong = DST.map((p, i): Pt => (i === 0 ? [p[0] - 4, p[1] + 4] : p))
    const d = trendDeviation('affine', SRC, wrong)!
    expect(worstOf(d)).toBe(0)
    const r = trendDeviation('affine', [...SRC].reverse(), [...wrong].reverse())!
    expect(r.reverse().map((x) => +x.toFixed(6))).toEqual(d.map((x) => +x.toFixed(6)))
  })

  it('點錯兩點（8 點裡）：兩點都浮出來；每點都有 0.3 m 雜訊時正確的點仍在 1 m 以內', () => {
    const noise = (i: number): Pt => [Math.sin(i * 2.1) * 0.3, Math.cos(i * 1.3) * 0.3]
    const wrong = DST.map((p, i): Pt => {
      const e = noise(i)
      return i === 1 ? [p[0] + e[0] + 6, p[1] + e[1]] : i === 6 ? [p[0] + e[0], p[1] + e[1] - 7] : [p[0] + e[0], p[1] + e[1]]
    })
    const d = trendDeviation('affine', SRC, wrong)!
    expect(d[1]).toBeGreaterThan(5)
    expect(d[6]).toBeGreaterThan(6)
    d.forEach((x, i) => { if (i !== 1 && i !== 6) expect(x).toBeLessThan(1) })
    // 偏離是對「正確的點以最小平方法重擬合」的殘差，不是只靠 3 點的那一組
    const good = SRC.map((_, i) => i).filter((i) => i !== 1 && i !== 6)
    const ls = fitTransform('affine', good.map((i) => SRC[i]), good.map((i) => wrong[i]))
    SRC.forEach((p, i) => expect(d[i]).toBeCloseTo(dist(ls.forward(p), wrong[i]), 6))
  })

  it('斜拍的照片（真值是投影轉換）：投影的趨勢不會把正確的點標出來，點錯的仍找得到', () => {
    const persp = ([x, y]: Pt): Pt => {
      const w = 1 + 2e-5 * x - 1e-5 * y
      return [217000 + (0.25 * x + 0.01 * y) / w, 2672000 + (0.02 * x + 0.25 * y) / w]
    }
    const dst = SRC.map(persp)
    expect(Math.max(...trendDeviation('projective', SRC, dst)!)).toBeLessThan(1e-3)
    const wrong = dst.map((p, i): Pt => (i === 2 ? [p[0] + 5, p[1]] : p))
    const d = trendDeviation('projective', SRC, wrong)!
    expect(worstOf(d)).toBe(2)
    d.forEach((x, i) => { if (i !== 2) expect(x).toBeLessThan(1e-3) })
  })

  it('點數太少算不出來（仿射要 5 點、投影要 6 點）', () => {
    expect(trendDeviation('affine', SRC.slice(0, 4), DST.slice(0, 4))).toBeNull()
    expect(trendDeviation('affine', SRC.slice(0, 5), DST.slice(0, 5))).not.toBeNull()
    expect(trendDeviation('projective', SRC.slice(0, 5), DST.slice(0, 5))).toBeNull()
  })

  it('點很多（組合數超過上限要抽樣）時也找得到，而且每次結果一樣', () => {
    const many: Pt[] = Array.from({ length: 40 }, (_, i) => px((i * 2654) % W, (i * 4813) % H))
    const wrong = many.map(truth).map((p, i): Pt => (i === 17 ? [p[0], p[1] + 8] : p))
    const d1 = trendDeviation('affine', many, wrong)!
    expect(worstOf(d1)).toBe(17)
    expect(d1.filter((x) => x > 1)).toHaveLength(1)
    expect(trendDeviation('affine', many, wrong)).toEqual(d1)
  })
})

describe('foldCheck', () => {
  it('正常的影像沒有翻摺；兩個點的目標點對調就翻摺，位置在那兩點附近', () => {
    expect(foldCheck(fitTransform('tps', SRC, DST).forward, W, H).folded).toBe(false)
    // 第 6（2600,3100）、第 5（5300,5900）點的目標點對調
    const swapped = [...DST]
    ;[swapped[4], swapped[5]] = [swapped[5], swapped[4]]
    const f = foldCheck(fitTransform('tps', SRC, swapped).forward, W, H)
    expect(f.folded).toBe(true)
    expect(f.at).not.toBeNull()
    const mid: Pt = [(SRC[4][0] + SRC[5][0]) / 2, (SRC[4][1] + SRC[5][1]) / 2]
    expect(dist(f.at!, mid)).toBeLessThan(Math.hypot(W, H) / 3)
  })

  it('整張鏡像的影像（掃描時翻面）不算翻摺：方向以仿射的行列式為準', () => {
    const mirror = SRC.map(([x, y]): Pt => truth([W - x, y]))
    expect(orientationSign(SRC, mirror)).toBe(-1)
    expect(orientationSign(SRC, DST)).toBe(1)
    const t = fitTransform('tps', SRC, mirror)
    expect(foldCheck(t.forward, W, H, -1).folded).toBe(false)
    expect(foldCheck(t.forward, W, H, 1).folded).toBe(true)
  })
})
