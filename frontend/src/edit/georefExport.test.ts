import { describe, expect, it } from 'vitest'
import {
  auxXmlText, defaultBaseName, gridProblem, meanPixelSize, niceRes, outputGrid, outputNames, prjText, resampleRows, sourceCoords, warpedBounds, worldFileText, type OutGrid,
} from './georefExport'
import { fitTransform, toPlane, type Pt } from './georef'
import { prjEpsg } from './refImage'

const X0 = 217000
const Y0 = 2672000
/** 原圖 4×3：每個像素 RGBA 都不一樣（R＝欄×10＋列、G＝欄、B＝列、A＝255） */
const W = 4
const H = 3
const src = (() => {
  const d = new Uint8ClampedArray(W * H * 4)
  for (let r = 0; r < H; r++) for (let c = 0; c < W; c++) d.set([c * 10 + r, c, r, 255], (r * W + c) * 4)
  return { data: d, width: W, height: H }
})()
const px = (out: Uint8ClampedArray, g: OutGrid, i: number, j: number) => Array.from(out.slice((j * g.width + i) * 4, (j * g.width + i) * 4 + 4))
const srcPx = (c: number, r: number) => Array.from(src.data.slice((r * W + c) * 4, (r * W + c) * 4 + 4))

// 每像素 1 m、正北朝上：(欄, −列) → (X0 + 欄, Y0 − 列)
const north = { forward: ([c, nr]: Pt): Pt => [X0 + c, Y0 + nr], inverse: ([x, y]: Pt): Pt => [x - X0, y - Y0] }
// 轉 90 度（行列式為正）：(欄, −列) → (X0 + 列, Y0 + 欄)
const turned = { forward: ([c, nr]: Pt): Pt => [X0 - nr, Y0 + c], inverse: ([x, y]: Pt): Pt => [y - Y0, -(x - X0)] }

describe('範圍與解析度', () => {
  it('外框、平均每像素大小、對齊到像素大小的整數倍', () => {
    expect(warpedBounds(north.forward, W, H)).toEqual([X0, Y0 - 3, X0 + 4, Y0])
    expect(meanPixelSize(north.forward, W, H)).toBeCloseTo(1, 9)
    const half = ([c, nr]: Pt): Pt => [X0 + 0.5 * c, Y0 + 0.5 * nr]
    expect(meanPixelSize(half, 4000, 3000)).toBeCloseTo(0.5, 9)
    expect(outputGrid([217000.3, 2671000.2, 217010.1, 2671005.9], 0.5)).toEqual({ minX: 217000, maxY: 2671006, res: 0.5, width: 21, height: 12 })
    // 剛好在格線上不多一格（浮點誤差）
    expect(outputGrid([217000, 2671000, 217000.3, 2671000.3], 0.1)).toMatchObject({ minX: 217000, maxY: 2671000.3, width: 3, height: 3 })
  })
  it('兩位有效數字', () => {
    expect([niceRes(0.1312), niceRes(1.234), niceRes(12.6), niceRes(0.0456)]).toEqual([0.13, 1.2, 13, 0.046])
  })
  it('太大時說明要調到多少；調過去就可以', () => {
    const b: [number, number, number, number] = [0, 0, 20000, 20000]
    const msg = gridProblem(outputGrid(b, 1), b)!
    expect(msg).toContain('超過')
    const need = Number(msg.match(/調到 ([\d.]+) m/)![1])
    expect(gridProblem(outputGrid(b, need), b)).toBeNull()
    expect(gridProblem(outputGrid([0, 0, 40000, 10], 1), [0, 0, 40000, 10])).toContain('單邊')
  })
})

describe('世界檔、prj、檔名', () => {
  it('世界檔：像素大小、0、0、負的像素大小、左上角像素中心的坐標', () => {
    const t = worldFileText({ minX: 217000, maxY: 2672000, res: 0.25, width: 10, height: 10 })
    expect(t.split('\r\n')).toEqual(['0.25', '0', '0', '-0.25', '217000.125', '2671999.875', ''])
    // 2670687.6 − 0.7 不留浮點尾巴（實測輸出過 2670686.8999999999）
    expect(worldFileText({ minX: 217687.4, maxY: 2670687.6, res: 1.4, width: 1, height: 1 }).split('\r\n').slice(4, 6)).toEqual(['217688.1', '2670686.9'])
  })
  it('prj 讀回來是同一個 EPSG；UTM 的南半球、中央經線', () => {
    for (const n of [3826, 32654, 32737, 3857]) expect(prjEpsg(prjText(n))).toBe(n)
    expect(prjText(32737)).toContain('"False_Northing",10000000.0],PARAMETER["Central_Meridian",39.0]')
    expect(prjText(32654)).toContain('"False_Northing",0.0],PARAMETER["Central_Meridian",141.0]')
  })
  it('檔名：GeoTIFF 只有一個檔，其他附世界檔與 prj；檔名不合法的字換掉', () => {
    expect(outputNames('a_TWD97', 'png')).toEqual(['a_TWD97.png', 'a_TWD97.pgw', 'a_TWD97.prj'])
    expect(outputNames('a', 'jpg')).toEqual(['a.jpg', 'a.jgw', 'a.prj'])
    expect(outputNames('a', 'tiff')).toEqual(['a.tif', 'a.tfw', 'a.prj'])
    expect(outputNames('a', 'geotiff')).toEqual(['a.tif'])
    expect(outputNames('a', 'png', true)).toEqual(['a.png', 'a.pgw', 'a.prj', 'a.png.aux.xml'])
    expect(outputNames('a', 'geotiff', true)).toEqual(['a.tif'])
    expect(auxXmlText(3826)).toContain('<SRS dataAxisToSRSAxisMapping="1,2">EPSG:3826</SRS>')
    expect(outputNames('a/b:c', 'png')[0]).toBe('a_b_c.png')
    expect(defaultBaseName('scan.2013.jpg', 3826)).toBe('scan.2013_TWD97')
    expect([defaultBaseName('a.jpg', 32737), defaultBaseName('a.jpg', 3857)]).toEqual(['a_UTM37S', 'a_3857'])
  })
})

describe('重新取樣', () => {
  it('像素大小相同、正北朝上：輸出和原圖一模一樣', () => {
    const g = outputGrid(warpedBounds(north.forward, W, H), 1)
    expect(g).toMatchObject({ width: 4, height: 3 })
    const out = resampleRows(src, north.inverse, g, 0, g.height)
    expect(Array.from(out)).toEqual(Array.from(src.data))
  })

  it('分段算（一次一列）結果相同', () => {
    const g = outputGrid(warpedBounds(north.forward, W, H), 1)
    const parts = [0, 1, 2].map((j) => Array.from(resampleRows(src, north.inverse, g, j, 1)))
    expect(parts.flat()).toEqual(Array.from(src.data))
  })

  it('轉 90 度：輸出 (i, j) 是原圖 (欄 3−j, 列 i)', () => {
    const g = outputGrid(warpedBounds(turned.forward, W, H), 1)
    expect(g).toMatchObject({ width: 3, height: 4 })
    const out = resampleRows(src, turned.inverse, g, 0, g.height)
    for (let j = 0; j < 4; j++) for (let i = 0; i < 3; i++) expect(px(out, g, i, j)).toEqual(srcPx(3 - j, i))
  })

  it('雙線性：半個像素大小時，落在兩個像素中心之間的取 3:1 加權', () => {
    const g = outputGrid(warpedBounds(north.forward, W, H), 0.5)
    const out = resampleRows(src, north.inverse, g, 0, g.height)
    // 輸出 (1, 1) 的中心＝原圖 (0.75, 0.75)：取樣點 (0.25, 0.25)，在 (0,0)、(1,0)、(0,1)、(1,1) 之間
    const want = [0, 1, 2].map((ch) => {
      const v = (c: number, r: number) => srcPx(c, r)[ch]
      return Math.round(v(0, 0) * 0.5625 + v(1, 0) * 0.1875 + v(0, 1) * 0.1875 + v(1, 1) * 0.0625)
    })
    expect(px(out, g, 1, 1).slice(0, 3)).toEqual(want)
    // 邊上的半個像素用最外圈的值（輸出 (0,0) 的中心＝原圖 (0.25, 0.25)）
    expect(px(out, g, 0, 0)).toEqual(srcPx(0, 0))
  })

  it('最近鄰：每個輸出像素都是原圖某一個像素的顏色（不產生新的顏色）；右邊、下邊的邊線算最後一個像素', () => {
    const g = outputGrid(warpedBounds(north.forward, W, H), 0.5)
    const out = resampleRows(src, north.inverse, g, 0, g.height, [0, 0, 0, 0], 'nearest')
    // 輸出 (1, 1) 的中心＝原圖 (0.75, 0.75) → 原圖 (0, 0)；(2, 1) 的中心＝(1.25, 0.75) → 原圖 (1, 0)；(7, 5) 的中心＝(3.75, 2.75) → (3, 2)
    expect(px(out, g, 1, 1)).toEqual(srcPx(0, 0))
    expect(px(out, g, 2, 1)).toEqual(srcPx(1, 0))
    expect(px(out, g, 7, 5)).toEqual(srcPx(3, 2))
    const colors = new Set(Array.from({ length: W * H }, (_, k) => srcPx(k % W, Math.floor(k / W)).join()))
    for (let j = 0; j < g.height; j++) for (let i = 0; i < g.width; i++) expect(colors.has(px(out, g, i, j).join())).toBe(true)
    // 剛好落在右邊、下邊的邊線上（欄＝寬、列＝高）
    const edge: OutGrid = { minX: X0 + 3.5, maxY: Y0 - 2.5, res: 1, width: 1, height: 1 }
    expect(px(resampleRows(src, north.inverse, edge, 0, 1, [0, 0, 0, 0], 'nearest'), edge, 0, 0)).toEqual(srcPx(3, 2))
    // 雙線性在同一個位置會混出原圖沒有的顏色
    const bil = resampleRows(src, north.inverse, g, 0, g.height)
    expect(colors.has(px(bil, g, 1, 1).join())).toBe(false)
  })

  it('原圖外面填背景：PNG 透明、JPG 白色', () => {
    const g: OutGrid = { minX: X0 - 2, maxY: Y0 + 2, res: 1, width: 8, height: 7 }
    const out = resampleRows(src, north.inverse, g, 0, g.height)
    expect(px(out, g, 0, 0)).toEqual([0, 0, 0, 0])
    expect(px(out, g, 2, 2)).toEqual(srcPx(0, 0))
    const jpg = resampleRows(src, north.inverse, g, 0, g.height, [255, 255, 255, 255])
    expect(px(jpg, g, 0, 0)).toEqual([255, 255, 255, 255])
    expect(px(jpg, g, 3, 3)).toEqual(srcPx(1, 1))
    // 右邊外面（欄 5.5）：不能拿最外圈的顏色來填
    expect(px(out, g, 7, 3)).toEqual([0, 0, 0, 0])
    expect(px(jpg, g, 7, 3)).toEqual([255, 255, 255, 255])
  })

  it('JPG：原圖本身透明的地方疊在白底上，輸出不透明', () => {
    const t = { data: new Uint8ClampedArray([200, 0, 0, 0, 0, 100, 0, 128]), width: 2, height: 1 }
    const g: OutGrid = { minX: X0, maxY: Y0, res: 1, width: 2, height: 1 }
    const out = resampleRows(t, north.inverse, g, 0, 1, [255, 255, 255, 255])
    expect(px(out, g, 0, 0)).toEqual([255, 255, 255, 255])
    const [r, gg, b, a] = px(out, g, 1, 0)
    expect(a).toBe(255)
    // (0, 100, 0) 透明度 128/255 疊白底 → 約 (127, 177, 127)
    const want = [127, 177, 127]
    ;[r, gg, b].forEach((v, k) => expect(Math.abs(v - want[k])).toBeLessThanOrEqual(1))
  })

  it('粗格網內插：仿射是精確的；TPS（有局部變形）和逐點反算差不到 0.125 像素', () => {
    const affine = { inverse: ([x, y]: Pt): Pt => [(x - X0) * 2 + (y - Y0) * 0.1, (y - Y0) * 2 - (x - X0) * 0.1] }
    const g: OutGrid = { minX: X0, maxY: Y0, res: 1, width: 100, height: 40 }
    const a = sourceCoords(affine.inverse, g, 0, 40)
    let maxA = 0
    for (let j = 0; j < 40; j++) for (let i = 0; i < 100; i++) {
      const [c, nr] = affine.inverse([X0 + i + 0.5, Y0 - j - 0.5])
      maxA = Math.max(maxA, Math.abs(a.col[j * 100 + i] - c), Math.abs(a.row[j * 100 + i] + nr))
    }
    expect(maxA).toBeLessThan(1e-6)

    // 一張 4000×3000、每像素約 0.5 m 的掃描圖，8 個控制點有 2～6 m 的局部變形（TPS）
    const pts: Pt[] = [[200, 150], [3800, 200], [3700, 2800], [300, 2900], [2000, 1500], [1000, 700], [3000, 2200], [1200, 2500]]
    const bend: Pt[] = [[0, 0], [3, -2], [-4, 5], [2, 2], [6, -3], [-2, 1], [1, 4], [-3, -2]]
    const s = pts.map(([c, r]) => toPlane(c, r))
    const d = pts.map(([c, r], k): Pt => [X0 + 0.5 * c + bend[k][0], Y0 - 0.5 * r + bend[k][1]])
    const t = fitTransform('tps', s, d)
    const b = warpedBounds(t.forward, 4000, 3000)
    const g2 = outputGrid(b, 0.5)
    let maxT = 0
    for (const y0 of [0, Math.floor(g2.height / 2), g2.height - 64]) {
      const c2 = sourceCoords(t.inverse, g2, y0, 64)
      for (let j = 0; j < 64; j += 3) for (let i = 0; i < g2.width; i += 7) {
        const [c, nr] = t.inverse([g2.minX + (i + 0.5) * g2.res, g2.maxY - (y0 + j + 0.5) * g2.res])
        maxT = Math.max(maxT, Math.abs(c2.col[j * g2.width + i] - c), Math.abs(c2.row[j * g2.width + i] + nr))
      }
    }
    expect(maxT).toBeLessThan(0.125)
  })
})
