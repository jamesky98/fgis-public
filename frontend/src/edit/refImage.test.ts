import { afterEach, describe, expect, it } from 'vitest'
import {
  checkImageFile, checkSideFile, classifyPlain, classifyTiff, expectedWorldNames, extentOf, FULL_DECODE_MAX_PX, gdalCommand, isTopLevel, jpegDirectOk, jpegInfo, pairFiles, parseWorldFile, prjEpsg,
  STRIP_ROWS_FEW, tierLabel, type FileLike, type Pairing, type TiffInfo,
} from './refImage'
import { setMessagesForTest } from '@/shared/i18n'
import zhTW from '@/locales/zh-TW.yaml'
import en from '@/locales/en.yaml'

describe('選檔檢查', () => {
  it('影像只收 TIFF、JPG、PNG（大小寫不拘）；空檔擋', () => {
    expect(checkImageFile({ name: 'a.TIF', size: 10 })).toBeNull()
    expect(checkImageFile({ name: 'a.jpeg', size: 10 })).toBeNull()
    expect(checkImageFile({ name: 'a.ecw', size: 10 })).toMatch(/只能讀/)
    expect(checkImageFile({ name: 'a.tif', size: 0 })).toMatch(/空的/)
  })
  it('世界檔、prj 看副檔名；太大的不像', () => {
    expect(checkSideFile({ name: 'a.tfw', size: 100 }, 'world')).toBeNull()
    expect(checkSideFile({ name: 'a.jgw', size: 100 }, 'world')).toBeNull()
    expect(checkSideFile({ name: 'a.prj', size: 100 }, 'world')).toMatch(/世界檔/)
    expect(checkSideFile({ name: 'a.prj', size: 100 }, 'prj')).toBeNull()
    expect(checkSideFile({ name: 'a.prj', size: 200_000 }, 'prj')).toMatch(/太大/)
  })
})

describe('世界檔', () => {
  // 0.5 m 像素、左上角像素中心 (200000.25, 2700000.75)：左上角是 (200000, 2700001)
  const tfw = '0.5\n0\n0\n-0.5\n200000.25\n2700000.75\n'
  it('換成 GDAL 的地理轉換：平移半個像素到左上角', () => {
    expect(parseWorldFile(tfw)).toEqual([200000, 0.5, 0, 2700001, 0, -0.5])
  })
  it('Windows 換行、前後空白、多餘的空行都可以', () => {
    expect(parseWorldFile('  0.5\r\n0\r\n\r\n0\r\n-0.5\r\n200000.25\r\n2700000.75\r\n\r\n')).toEqual([200000, 0.5, 0, 2700001, 0, -0.5])
  })
  it('不到 6 行、不是數字、像素大小 0 都擋', () => {
    expect(parseWorldFile('1\n0\n0\n-1\n5')).toMatch(/6 行/)
    expect(parseWorldFile('1\n0\n0\nabc\n5\n6')).toMatch(/6 行/)
    expect(parseWorldFile('0\n0\n0\n-1\n5\n6')).toMatch(/0/)
  })
  it('範圍：沒有旋轉時是 [西, 南, 東, 北]；有旋轉回 null（要對位）', () => {
    const gt = parseWorldFile(tfw) as [number, number, number, number, number, number]
    expect(extentOf(gt, 1000, 400)).toEqual([200000, 2700001 - 200, 200500, 2700001])
    expect(extentOf([0, 1, 0.1, 0, 0.1, -1], 10, 10)).toBeNull()
  })
  it('旋轉項也平移（不是只平移 C、F 的像素大小那一半）', () => {
    // A=1, D=0.2, B=0.3, E=-1：左上角 = 中心 − (A+B)/2、− (D+E)/2
    expect(parseWorldFile('1\n0.2\n0.3\n-1\n100\n200')).toEqual([100 - 0.5 - 0.15, 1, 0.3, 200 - 0.1 + 0.5, 0.2, -1])
  })
})

describe('prj → EPSG', () => {
  it('有 AUTHORITY 就取最外層（最後一個），不是 GEOGCS 裡面的', () => {
    const wkt = 'PROJCS["TWD97 / TM2 zone 121",GEOGCS["TWD97",DATUM["Taiwan_Datum_1997",AUTHORITY["EPSG","1026"]],AUTHORITY["EPSG","3824"]],'
      + 'PROJECTION["Transverse_Mercator"],PARAMETER["central_meridian",121],AUTHORITY["EPSG","3826"]]'
    expect(prjEpsg(wkt)).toBe(3826)
  })
  it('WKT2 的 ID["EPSG",3826] 也認得', () => {
    expect(prjEpsg('PROJCRS["TWD97 / TM2 zone 121",BASEGEOGCRS["TWD97",ID["EPSG",3824]],ID["EPSG",3826]]')).toBe(3826)
  })
  it('ESRI 的 prj（沒有 EPSG）看名稱：TWD97 TM2、TWD67 TM2、WGS84 經緯度', () => {
    expect(prjEpsg('PROJCS["TWD_1997_TM_Taiwan",GEOGCS["GCS_TWD_1997",DATUM["D_TWD_1997"]],PROJECTION["Transverse_Mercator"],PARAMETER["Central_Meridian",121.0]]')).toBe(3826)
    expect(prjEpsg('PROJCS["TWD_1967_TM_Taiwan",GEOGCS["GCS_TWD_1967"],PROJECTION["Transverse_Mercator"],PARAMETER["Central_Meridian",121.0]]')).toBe(3828)
    expect(prjEpsg('GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984"]]')).toBe(4326)
  })
  it('認不出來回 null（請使用者選）', () => {
    expect(prjEpsg('LOCAL_CS["Engineering"]')).toBeNull()
    expect(prjEpsg('')).toBeNull()
  })
})

describe('TIFF 結構分級', () => {
  const base: TiffInfo = {
    width: 20000, height: 20000, tiled: true, imageCount: 1, compression: 8, rowsPerStrip: 0, bitsPerSample: 8, samplesPerPixel: 3, epsg: null, geoTransform: null,
  }
  it('分塊＋內含金字塔是甲；分塊沒有金字塔是乙', () => {
    expect(classifyTiff({ ...base, imageCount: 6 }).tier).toBe('A')
    expect(classifyTiff(base).tier).toBe('B')
  })
  it('CCITT G4（工程掃描圖常見）、舊式 JPEG 是丁；分塊也一樣（解不了壓縮）', () => {
    expect(classifyTiff({ ...base, compression: 4, bitsPerSample: 1 })).toEqual({ tier: 'D', reason: expect.stringMatching(/CCITT G4/) })
    expect(classifyTiff({ ...base, compression: 6 }).tier).toBe('D')
  })
  it('條狀：每條列數少是丙；單一條帶小圖是丙、大圖是丁', () => {
    const strip = { ...base, tiled: false }
    expect(classifyTiff({ ...strip, rowsPerStrip: STRIP_ROWS_FEW }).tier).toBe('C')
    expect(classifyTiff({ ...strip, rowsPerStrip: 20000 }).tier).toBe('D')
    expect(classifyTiff({ ...strip, width: 3000, height: 2000, rowsPerStrip: 2000 }).tier).toBe('C')
  })
  it('條狀、每條列數多：小圖丙（整張讀）、大圖丁', () => {
    const strip = { ...base, tiled: false, rowsPerStrip: STRIP_ROWS_FEW + 1 }
    expect(classifyTiff(strip).tier).toBe('D')
    expect(classifyTiff({ ...strip, width: 5000, height: 5000 }).tier).toBe('C')
  })
  it('JPG、PNG：像素上限以內丙、超過丁', () => {
    expect(classifyPlain(7000, 7000).tier).toBe('C')
    // 使用者的正射影像（資料來源紀錄 R03，1.24 億像素）讀得動，要能載入
    expect(classifyPlain(10712, 11536).tier).toBe('C')
    expect(classifyPlain(FULL_DECODE_MAX_PX, 1).tier).toBe('C')
    expect(classifyPlain(FULL_DECODE_MAX_PX + 1, 1).tier).toBe('D')
    expect(classifyPlain(FULL_DECODE_MAX_PX, 2).tier).toBe('D')
    // 超過 Chrome 畫布上限（16384²）一定要擋
    expect(classifyPlain(16384, 16384).tier).toBe('D')
  })
})

describe('轉檔指令', () => {
  it('轉成 COG；1 位元的先展開成 8 位元；檔名有空白要加引號', () => {
    expect(gdalCommand('圖 01.tif')).toBe('gdal_translate -of COG -co COMPRESS=DEFLATE "圖 01.tif" "圖 01_cog.tif"')
    expect(gdalCommand('scan.tif', true)).toBe('gdal_translate -of COG -ot Byte -scale 0 1 0 255 -co COMPRESS=DEFLATE "scan.tif" "scan_cog.tif"')
  })
})

describe('一次選齊、自動配對（pairFiles）', () => {
  const f = (name: string, size = 100): FileLike => ({ name, size })
  /** 每張影像配到的世界檔、prj（只看檔名，好比對） */
  const names = (r: Pairing<FileLike>) => r.groups.map((g) => [g.image.name, g.world?.name ?? null, g.prj?.name ?? null, g.worldGuess || g.prjGuess])

  it('同主檔名配成一組，不分大小寫；影像之外的檔先放也一樣', () => {
    const files = [f('94192001_20121010.jpg'), f('94192001_20121010.JGW'), f('94192001_20121010.prj'), f('b.png'), f('B.pgw')]
    const want = [['94192001_20121010.jpg', '94192001_20121010.JGW', '94192001_20121010.prj', false], ['b.png', 'B.pgw', null, false]]
    expect(names(pairFiles(files))).toEqual(want)
    expect(names(pairFiles([...files].reverse()))).toEqual(want)
  })
  it('完整檔名的寫法（a.jpg.wld、a.jpg.prj）也配得到，而且比主檔名的優先', () => {
    expect(names(pairFiles([f('a.jpg.wld'), f('a.jpg'), f('a.jpg.prj')]))).toEqual([['a.jpg', 'a.jpg.wld', 'a.jpg.prj', false]])
    expect(names(pairFiles([f('a.prj'), f('a.jpg.prj'), f('a.jpg'), f('a.tif')]))).toEqual([['a.jpg', null, 'a.jpg.prj', false], ['a.tif', null, 'a.prj', false]])
  })
  it('同主檔名的 JPG 與 TIFF：.jgw 給 JPG、.tfw 給 TIFF；只有 .wld 時兩張都用；只有 .tfw 時 JPG 不搶', () => {
    expect(names(pairFiles([f('a.tfw'), f('a.jgw'), f('a.tif'), f('a.jpg')]))).toEqual([['a.jpg', 'a.jgw', null, false], ['a.tif', 'a.tfw', null, false]])
    expect(names(pairFiles([f('a.wld'), f('a.tif'), f('a.jpg')]))).toEqual([['a.jpg', 'a.wld', null, false], ['a.tif', 'a.wld', null, false]])
    expect(names(pairFiles([f('a.tfw'), f('a.tif'), f('a.jpg')]))).toEqual([['a.jpg', null, null, false], ['a.tif', 'a.tfw', null, false]])
    // 格式自己的（.jgw）比通用的 .wld 優先（.wld 放前面也一樣）
    expect(names(pairFiles([f('a.wld'), f('a.jgw'), f('a.jpg')]))).toEqual([['a.jpg', 'a.jgw', null, false]])
    // 只有 JPG 時，別種格式的世界檔（a.tfw）也配給它
    expect(names(pairFiles([f('a.tfw'), f('a.jpg')]))).toEqual([['a.jpg', 'a.tfw', null, false]])
  })
  it('只有一張缺世界檔、又剩一個沒配到的：配給它並標檔名不同；兩張都缺時不猜', () => {
    const one = pairFiles([f('b.jpg'), f('c.jgw'), f('d.prj')])
    expect(names(one)).toEqual([['b.jpg', 'c.jgw', 'd.prj', true]])
    expect(one.groups[0].worldGuess && one.groups[0].prjGuess).toBe(true)
    expect(one.leftovers).toEqual([])
    const two = pairFiles([f('b.jpg'), f('e.jpg'), f('c.jgw')])
    expect(names(two)).toEqual([['b.jpg', null, null, false], ['e.jpg', null, null, false]])
    expect(two.leftovers.map((x) => x.name)).toEqual(['c.jgw'])
    // 已經有自己世界檔的影像不算缺：剩下的那個不會被猜給別人
    const own = pairFiles([f('b.jpg'), f('b.jgw'), f('x.jgw')])
    expect(names(own)).toEqual([['b.jpg', 'b.jgw', null, false]])
    expect(own.leftovers.map((x) => x.name)).toEqual(['x.jgw'])
  })
  it('不認得的、空的、太大的世界檔列在 ignored；同名的只留後放的', () => {
    const r = pairFiles([f('readme.txt'), f('a.jpg', 0), f('big.jgw', 100_000), f('c.jpg', 1), f('C.JPG', 2)])
    expect(r.ignored.map((x) => [x.file.name, x.reason])).toEqual([
      ['readme.txt', '不是影像、世界檔或 prj'], ['a.jpg', '檔案是空的'], ['big.jgw', '檔案太大，不像世界檔或 prj'],
    ])
    expect(r.groups.map((g) => [g.image.name, g.image.size])).toEqual([['C.JPG', 2]])
  })
  it('要找的世界檔名稱、資料夾只看第一層', () => {
    expect(expectedWorldNames('94192001_20121010.jpg')).toEqual(['94192001_20121010.jgw', '94192001_20121010.wld'])
    expect(expectedWorldNames('scan.TIF')).toEqual(['scan.tfw', 'scan.wld'])
    expect(expectedWorldNames('x.png')).toEqual(['x.pgw', 'x.wld'])
    expect(isTopLevel('測試影像/a.jpg')).toBe(true)
    expect(isTopLevel('測試影像/sub/a.jpg')).toBe(false)
  })
})

describe('JPG 檔頭（jpegInfo）：像素大小與 EXIF 方向', () => {
  const seg = (marker: number, payload: number[]) => [0xff, marker, (payload.length + 2) >> 8, (payload.length + 2) & 255, ...payload]
  const sof = (m: number, w: number, h: number) => seg(m, [8, h >> 8, h & 255, w >> 8, w & 255, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1])
  const jfif = seg(0xe0, [0x4a, 0x46, 0x49, 0x46, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0])
  const dht = seg(0xc4, [0, ...new Array(16).fill(0)])
  /** EXIF：entries 是 [標籤, 值]（SHORT），le＝Intel 位元組順序 */
  function exif(entries: [number, number][], le: boolean): number[] {
    const u16 = (v: number) => (le ? [v & 255, v >> 8] : [v >> 8, v & 255])
    const u32 = (v: number) => (le ? [v & 255, (v >> 8) & 255, (v >> 16) & 255, v >>> 24] : [v >>> 24, (v >> 16) & 255, (v >> 8) & 255, v & 255])
    const tiff = [...(le ? [0x49, 0x49] : [0x4d, 0x4d]), ...u16(42), ...u32(8), ...u16(entries.length)]
    for (const [tag, v] of entries) tiff.push(...u16(tag), ...u16(3), ...u32(1), ...u16(v), 0, 0)
    tiff.push(...u32(0))
    return seg(0xe1, [0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff])
  }
  const jpg = (...parts: number[][]) => new Uint8Array([0xff, 0xd8, ...parts.flat(), 0xff, 0xda, 0, 2])

  it('JFIF：寬高（高在前、寬在後），沒有方向；DHT（C4）不會被當成 SOF', () => {
    expect(jpegInfo(jpg(jfif, dht, sof(0xc0, 10290, 11126)))).toEqual({ width: 10290, height: 11126, orientation: null })
    expect(jpegInfo(jpg(jfif, sof(0xc2, 7952, 5304)))).toEqual({ width: 7952, height: 5304, orientation: null })   // 漸進式 SOF2
  })
  it('EXIF 方向：Intel、Motorola 兩種位元組順序；方向標籤不在第一個也找得到', () => {
    expect(jpegInfo(jpg(exif([[0x0112, 6]], true), sof(0xc0, 400, 300)))?.orientation).toBe(6)
    expect(jpegInfo(jpg(exif([[0x0112, 8]], false), sof(0xc0, 400, 300)))?.orientation).toBe(8)
    expect(jpegInfo(jpg(exif([[0x010f, 7], [0x0110, 9], [0x0112, 3]], true), sof(0xc0, 400, 300)))?.orientation).toBe(3)
    // EXIF 沒有方向標籤（資料來源紀錄 R03 的 263_001_7091.jpg 就是這樣）
    expect(jpegInfo(jpg(jfif, exif([[0x010f, 7]], false), sof(0xc0, 11608, 8708)))).toEqual({ width: 11608, height: 8708, orientation: null })
  })
  it('能不能直接用原檔：沒有方向、方向 1 可以；其他要重新編碼', () => {
    expect(jpegDirectOk({ width: 1, height: 1, orientation: null })).toBe(true)
    expect(jpegDirectOk({ width: 1, height: 1, orientation: 1 })).toBe(true)
    for (const o of [2, 3, 4, 5, 6, 7, 8]) expect(jpegDirectOk({ width: 1, height: 1, orientation: o })).toBe(false)
  })
  it('讀不到就回 null（退回整張解碼）：檔頭被截斷、SOF 前就是影像資料、不是 JPG；填充的 0xFF 跳過', () => {
    const full = jpg(jfif, exif([[0x0112, 6]], true), sof(0xc0, 400, 300))
    expect(jpegInfo(full.subarray(0, full.length - 15))).toBeNull()
    expect(jpegInfo(new Uint8Array([0xff, 0xd8, ...jfif, 0xff, 0xda, 0, 2, ...sof(0xc0, 4, 3)]))).toBeNull()
    expect(jpegInfo(new Uint8Array([0x89, 0x50, 0x4e, 0x47]))).toBeNull()
    expect(jpegInfo(new Uint8Array([0xff, 0xd8, 0xff, 0xff, ...sof(0xc0, 4, 3)]))).toEqual({ width: 4, height: 3, orientation: null })
  })
})

describe('等級的顯示', () => {
  afterEach(() => setMessagesForTest('zh-TW', zhTW as Record<string, string>))
  it('內部代碼 A～D，繁中顯示甲乙丙丁、英文顯示 A～D', () => {
    setMessagesForTest('zh-TW', zhTW as Record<string, string>)
    expect((['A', 'B', 'C', 'D'] as const).map(tierLabel)).toEqual(['甲', '乙', '丙', '丁'])
    setMessagesForTest('en', en as Record<string, string>)
    expect((['D', 'C', 'B', 'A'] as const).map(tierLabel)).toEqual(['D', 'C', 'B', 'A'])
  })
})
