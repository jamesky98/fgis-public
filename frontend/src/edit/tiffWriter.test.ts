import { describe, expect, it } from 'vitest'
import { fromArrayBuffer } from 'geotiff'
import { encodeTiff } from './tiffWriter'

// 7×5、每個像素都不一樣
const W = 7
const H = 5
const rgba = (() => {
  const d = new Uint8Array(W * H * 4)
  for (let r = 0; r < H; r++) for (let c = 0; c < W; c++) d.set([c * 30, r * 50, (c + r) * 10, c === 0 ? 0 : 255], (r * W + c) * 4)
  return d
})()
const strip = (_i: number, y0: number, rows: number) => rgba.slice(y0 * W * 4, (y0 + rows) * W * 4)

async function readBack(blob: Blob) {
  const tiff = await fromArrayBuffer(await blob.arrayBuffer())
  const img = await tiff.getImage()
  const data = (await img.readRasters({ interleave: true })) as unknown as Uint8Array
  return { img, data: Array.from(data) }
}

describe('encodeTiff', () => {
  it('GeoTIFF（Deflate、分 3 條）：寬高、像素、坐標、EPSG 讀回來都對', async () => {
    const progress: number[] = []
    const blob = await encodeTiff({ width: W, height: H, rowsPerStrip: 2, strip, geo: { minX: 217000.5, maxY: 2672000.25, res: 0.25, epsg: 3826 }, onProgress: (d) => progress.push(d) })
    const { img, data } = await readBack(blob)
    expect([img.getWidth(), img.getHeight(), img.getSamplesPerPixel()]).toEqual([W, H, 4])
    expect(data).toEqual(Array.from(rgba))
    expect(img.getOrigin()).toEqual([217000.5, 2672000.25, 0])
    // 原點是左上角像素的「左上角」（tiepoint 的像素位置 0, 0；GDAL 會依它平移，geotiff.js 的 getOrigin 不看）
    expect(Array.from((await img.fileDirectory.loadValue('ModelTiepoint')) as unknown as ArrayLike<number>)).toEqual([0, 0, 0, 217000.5, 2672000.25, 0])
    expect(img.getResolution()).toEqual([0.25, -0.25, 0])
    const keys = img.getGeoKeys() as Record<string, number>
    expect(keys).toMatchObject({ GTModelTypeGeoKey: 1, GTRasterTypeGeoKey: 1, ProjectedCSTypeGeoKey: 3826 })
    expect(await img.fileDirectory.loadValue('Compression')).toBe(8)
    expect(Array.from((await img.fileDirectory.loadValue('ExtraSamples')) as unknown as ArrayLike<number>)).toEqual([2])
    expect(progress).toEqual([1, 2, 3])
  })

  it('一般 TIFF（配 .tfw）：沒有坐標標籤；不壓縮也讀得回來', async () => {
    const blob = await encodeTiff({ width: W, height: H, rowsPerStrip: 5, strip, compress: false })
    const { img, data } = await readBack(blob)
    expect(data).toEqual(Array.from(rgba))
    expect(img.getGeoKeys()).toBeNull()
    expect(await img.fileDirectory.loadValue('Compression')).toBe(1)
    expect(img.fileDirectory.hasTag('ModelTiepoint')).toBe(false)
  })

  it('一條的大小不對就報錯；取消就停', async () => {
    await expect(encodeTiff({ width: W, height: H, rowsPerStrip: 2, strip: () => new Uint8Array(3) })).rejects.toThrow('大小不對')
    const ac = new AbortController()
    ac.abort()
    await expect(encodeTiff({ width: W, height: H, rowsPerStrip: 2, strip, signal: ac.signal })).rejects.toThrow('已取消')
  })
})
