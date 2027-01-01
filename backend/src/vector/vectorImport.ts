// 讀入向量檔（編輯頁左側欄的臨時圖層，決策紀錄第 17 條 2026-10-20 補充第 1、2、4 點；開發期程「左側欄第 2 步」）。
// 用 GDAL（ogrinfo、ogr2ogr；後端容器 apk add gdal-tools）轉成經緯度的 GeoJSON 回給編輯頁，只在這次編輯使用：
// 檔案寫在暫存資料夾、轉完就刪，不進資料庫、不留存。
// 坐標系統：檔案自己有記錄的（KML、GeoJSON、有 .prj 的 Shapefile）照檔案；沒有的（DXF、DGN、沒有 .prj 的 Shapefile）照讀入時選的。
// 先轉平面坐標再轉經緯度。平面坐標照資料的位置選（crs.ts 的 planeSridFor；決策紀錄第 1 條 F2）：臺灣是 TWD97 TM2（EPSG:3826）、其他地方是 UTM。
// TWD97、TWD67 的檔一律用 3826，不看位置：TWD67 直接轉經緯度是不做基準轉換的「大約」轉換，偏約 830 m 不報錯
// （2026-10-25 探測；踩過的坑第三節）。
// 本地坐標（3c1，決策紀錄第 35 條「向量檔對位的流程與介面」）：選「沒有坐標」時，檔案沒記錄坐標系統的圖層照原值輸出，
// 不轉換、不檢查經緯度，等對位放上地圖。對位要用平面坐標：每個圖層另回 plane（有坐標的是 planeSrid，本地坐標的是原值），
// 不讓前端從經緯度轉回來（往返掉尾數，下次讀入的來源坐標就對不上）。
import { execFile } from 'node:child_process'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { okLat, okLon, planeSridFor } from '../crs.js'

/** 3826、4326、3828、UTM（326xx、327xx；crs.ts）或沒有坐標 */
export type ImportSrs = number | 'local'
type FC = { type: 'FeatureCollection'; features: unknown[] }
export type ImportEncoding = 'auto' | 'big5' | 'utf8'
/** 原檔的欄位定義（ogrinfo -json 的 fields；向量檔的屬性編輯與輸出照它，決策紀錄第 43 條）：型別、寬度、小數位 */
export type ImportField = { name: string; type: string; subType?: string; width?: number; precision?: number }
export type ImportLayer = {
  name: string
  /** 原檔的欄位（沒有記錄的格式是空陣列） */
  fields: ImportField[]
  /** 轉出來的圖徵數 */
  count: number
  /** 檔案裡的圖徵數（沒轉出來的是格式不支援的物件，例如 DXF 的文字方塊） */
  sourceCount: number | null
  /** 坐標系統的來源：file＝檔案自己的；chosen＝讀入時選的；local＝沒有坐標（本地坐標，尚未定位） */
  srsFrom: 'file' | 'chosen' | 'local'
  /** 經緯度（EPSG:4326，給地圖）；本地坐標的是 null（還沒有位置） */
  geojson: FC | null
  /** 平面坐標（對位的來源點）：有坐標的是 planeSrid，本地坐標的是檔案的原值；和 geojson 的圖徵一筆對一筆 */
  plane: FC
  /** plane 的坐標系統：3826、UTM、3857；本地坐標是 null */
  planeSrid: number | null
}
export type ImportResult = { layers: ImportLayer[]; warnings: string[] }
export type Runner = (cmd: string, args: string[]) => Promise<{ stdout: string; stderr: string }>

export const MAX_IMPORT_BYTES = 30 * 1024 * 1024
export const MAX_LAYERS = 20
export const MAX_FEATURES = 50_000

type FileKind = 'cad' | 'geojson' | 'kml' | 'kmz' | 'zip'
const EXT: Record<string, FileKind> = { dgn: 'cad', dxf: 'cad', geojson: 'geojson', json: 'geojson', kml: 'kml', kmz: 'kmz', zip: 'zip' }

/**
 * 安全：每次叫 GDAL 開檔都要帶，只准用指定的讀取器（-if），不要拿掉。原檔照副檔名，自己寫出來的中繼檔一律 GeoJSON
 * （原因見踩過的坑第四節）
 */
export const onlyReader = (driver: string): string[] => ['-if', driver]
const READER: Record<string, string> = { dgn: 'DGN', dxf: 'DXF', geojson: 'GeoJSON', json: 'GeoJSON', kml: 'KML', kmz: 'KML', zip: 'ESRI Shapefile' }

export class ImportError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

/** ogrinfo -json 的欄位 → 只留名稱、型別、子型別、寬度、小數位（其他是 GDAL 內部的資訊）；壞掉的略過 */
export function fieldsOf(raw: unknown): ImportField[] {
  if (!Array.isArray(raw)) return []
  return raw.flatMap((f) => {
    const o = f as Record<string, unknown>
    if (typeof o?.name !== 'string' || typeof o.type !== 'string') return []
    const out: ImportField = { name: o.name, type: o.type }
    if (typeof o.subType === 'string') out.subType = o.subType
    if (typeof o.width === 'number' && o.width > 0) out.width = o.width
    if (typeof o.precision === 'number' && o.precision > 0) out.precision = o.precision
    return [out]
  })
}

export function fileKindOf(name: string): FileKind | null {
  const m = /\.([a-z0-9]+)$/i.exec(name)
  return m ? EXT[m[1].toLowerCase()] ?? null : null
}

/**
 * DXF 的版本是 AutoCAD 2007（AC1021）以後嗎：這些版本檔案裡的文字一律是 UTF-8，檔頭的 $DWGCODEPAGE（例如 ANSI_950）只是記錄，
 * GDAL 卻照它解碼，中文變亂碼（2026-11-24 使用者的 DXF：AC1024＋ANSI_950，自動讀成「8030101-靘偌蝞200」，選 UTF-8 才是「消防栓」）。
 * 只看檔頭（前 64 KB）
 */
export function dxfIsUtf8(data: Buffer): boolean {
  const head = data.subarray(0, 65536).toString('latin1')
  const m = /\$ACADVER\s+1\s+AC(\d{4})/.exec(head)
  return !!m && Number(m[1]) >= 1021
}

/** 帶 OGR_STYLE 的 OGR SQL（取代圖層名稱的參數）：欄位照舊、多一個 fgis_cad_style（別名不用底線開頭：OGR SQL 的識別字不一定接受） */
export function cadStyleSql(layer: string): string[] {
  // 圖層名稱裡的雙引號寫兩次（不用 /"/ 的正規表示式：前端掃後端訊息的測試會把它當成字串的開頭）
  const name = layer.replaceAll('"', '""')
  return ['-dialect', 'OGRSQL', '-sql', `SELECT *, OGR_STYLE AS fgis_cad_style FROM "${name}"`]
}

/**
 * OGR 的樣式字串 → 顏色（#rrggbb）：PEN、LABEL、SYMBOL 的 c:，沒有就 BRUSH 的 fc:；讀不出來回 null。
 * 例：PEN(c:#ff0000,w:0.35mm)、LABEL(f:"Arial",t:"P200-1",s:2.5g,c:#ffff00)、BRUSH(fc:#00ff00)
 */
export function styleColor(style: unknown): string | null {
  if (typeof style !== 'string') return null
  const m = /(?:^|[(,;])c:(#[0-9a-fA-F]{6})/.exec(style) ?? /fc:(#[0-9a-fA-F]{6})/.exec(style)
  return m ? m[1].toLowerCase() : null
}

/**
 * CAD 的文字（TEXT、MTEXT；DGN 的文字元素）：樣式是 LABEL(…) 的回角度（度，逆時針；沒寫的是 0），其他回 null。
 * 例：LABEL(f:"Arial",t:"P200-1",a:30,s:0.1g,c:#000000,p:5) → 30
 */
export function styleLabelAngle(style: unknown): number | null {
  if (typeof style !== 'string' || !style.startsWith('LABEL(')) return null
  const m = /[(,]a:(-?\d+(?:\.\d+)?)/.exec(style)
  const a = m ? Number(m[1]) : 0
  return Number.isFinite(a) ? a : 0
}

/**
 * 每筆的 fgis_cad_style 換成隱藏屬性（不在欄位定義裡，屬性表、輸出都看不到）；沒有樣式的原樣：
 * _cad_color 顏色（#rrggbb）；_cad_label 文字的角度（只有文字才有：地圖上把 Text 欄的值畫成標註，不畫點）
 */
export function cadColors<T extends { geometry?: unknown }>(features: T[]): T[] {
  for (const f of features) {
    const p = (f as { properties?: Record<string, unknown> | null }).properties
    if (!p || !('fgis_cad_style' in p)) continue
    const c = styleColor(p.fgis_cad_style)
    const a = styleLabelAngle(p.fgis_cad_style)
    delete p.fgis_cad_style
    if (c) p._cad_color = c
    if (a !== null) p._cad_label = a
  }
  return features
}

/** GDAL 的設定（--config）：屬性文字的編碼；不連網路（KML 的網路連結、遠端檔案都不讀）。utf8Dxf：自動時 DXF 照 UTF-8（2007 以後的版本） */
function configArgs(encoding: ImportEncoding, utf8Dxf = false): string[] {
  const enc = encoding === 'big5' ? 'CP950' : encoding === 'utf8' ? 'UTF-8' : null
  const out = ['--config', 'GDAL_HTTP_TIMEOUT', '1', '--config', 'CPL_VSIL_CURL_ALLOWED_EXTENSIONS', '.none']
  if (enc) out.push('--config', 'SHAPE_ENCODING', enc, '--config', 'DXF_ENCODING', enc)
  else if (utf8Dxf) out.push('--config', 'DXF_ENCODING', 'UTF-8')
  return out
}

const firstLine = (s: string) => s.split('\n').map((x) => x.trim()).find((x) => x && !x.startsWith('Warning')) ?? ''

/** 坐標都是合理的經緯度嗎（逐點看，遇到不合理的就停；不合理多半是坐標系統選錯）。合理但位置離畫面很遠的，由編輯頁提醒（0133） */
export function isLonLat(features: unknown[]): boolean {
  const ok = (c: unknown): boolean => {
    if (!Array.isArray(c)) return true
    if (typeof c[0] === 'number') return okLon(c[0]) && okLat(c[1])
    return c.every(ok)
  }
  return features.every((f) => {
    const g = (f as { geometry?: { coordinates?: unknown; geometries?: { coordinates?: unknown }[] } | null }).geometry
    if (!g) return true
    return g.geometries ? g.geometries.every((x) => ok(x.coordinates)) : ok(g.coordinates)
  })
}

/** 全部坐標的範圍（西、南、東、北）；不是合理經緯度的不算，一個都沒有回 null */
export function lonLatBox(features: unknown[]): [number, number, number, number] | null {
  let w = Infinity, s = Infinity, e = -Infinity, n = -Infinity
  const walk = (c: unknown): void => {
    if (!Array.isArray(c)) return
    if (typeof c[0] !== 'number') return c.forEach(walk)
    if (!okLon(c[0]) || !okLat(c[1])) return
    w = Math.min(w, c[0]); e = Math.max(e, c[0]); s = Math.min(s, c[1]); n = Math.max(n, c[1])
  }
  for (const f of features) {
    const g = (f as { geometry?: { coordinates?: unknown; geometries?: { coordinates?: unknown }[] } | null }).geometry
    if (g?.geometries) g.geometries.forEach((x) => walk(x.coordinates))
    else walk(g?.coordinates)
  }
  return w <= e ? [w, s, e, n] : null
}

const defaultRunner: Runner = (cmd, args) =>
  new Promise((resolve, reject) => {
    execFile(cmd, args, { timeout: 120_000, maxBuffer: 96 * 1024 * 1024, encoding: 'utf8' }, (err, stdout, stderr) => {
      if (err) reject(Object.assign(err, { stdout, stderr }))
      else resolve({ stdout, stderr })
    })
  })

let running = 0
/** 同時最多轉幾個檔（NAS 的 CPU、記憶體有限） */
export const MAX_CONCURRENT = 2

export async function importVector(data: Buffer, fileName: string, srs: ImportSrs, encoding: ImportEncoding, run: Runner = defaultRunner): Promise<ImportResult> {
  const kind = fileKindOf(fileName)
  if (!kind) throw new ImportError('只能讀 DGN、DXF、GeoJSON、KML、KMZ、Shapefile（壓成 zip）', 400)
  if (!data.length) throw new ImportError('檔案是空的', 400)
  if (running >= MAX_CONCURRENT) throw new ImportError('正在轉其他檔案，請稍候再試', 429)
  running++
  let dir: string | null = null
  try {
    dir = await mkdtemp(join(tmpdir(), 'fgis-vec-'))
    const ext = /\.([a-z0-9]+)$/i.exec(fileName)![1].toLowerCase()
    const input = join(dir, `input.${ext}`)
    await writeFile(input, data)
    const src = kind === 'kmz' || kind === 'zip' ? `/vsizip/${input}` : input
    const cfg = configArgs(encoding, ext === 'dxf' && dxfIsUtf8(data))
    const only = onlyReader(READER[ext])
    const onlyMid = onlyReader('GeoJSON')   // 中繼檔

    let info: { layers?: { name: string; featureCount?: number; geometryFields?: { coordinateSystem?: unknown }[]; fields?: unknown[] }[] }
    try {
      const r = await run('ogrinfo', ['-ro', '-so', '-json', ...only, ...cfg, src])
      info = JSON.parse(r.stdout)
    } catch (e) {
      const msg = firstLine(String((e as { stderr?: string }).stderr ?? ''))
      if (ext === 'dgn') throw new ImportError('讀不了這個 DGN：可能是 V8 版（開放的轉檔工具只讀得了 V7）。請在 MicroStation 另存成 DXF 或 V7 的 DGN 再讀', 422)
      throw new ImportError(`讀不了這個檔案${msg ? `（${msg}）` : ''}`, 422)
    }
    const all = info.layers ?? []
    if (!all.length) throw new ImportError(kind === 'zip' ? 'zip 裡沒有 Shapefile（要把 .shp、.shx、.dbf，有的話連 .prj 一起壓進去）' : '檔案裡沒有圖層', 422)
    const warnings: string[] = []
    if (all.length > MAX_LAYERS) warnings.push(`圖層太多：只讀前 ${MAX_LAYERS} 個（共 ${all.length} 個）`)
    const layers: ImportLayer[] = []
    let total = 0
    for (const [i, l] of all.slice(0, MAX_LAYERS).entries()) {
      // CAD 一律照選的（DXF、DGN 不記坐標系統）；其他檔案沒記錄坐標系統時照選的
      const hasCrs = kind !== 'cad' && !!l.geometryFields?.some((g) => g.coordinateSystem)
      const sourceCount = typeof l.featureCount === 'number' && l.featureCount >= 0 ? l.featureCount : null
      const fields = fieldsOf(l.fields)
      // CAD（DXF、DGN）：多選每筆的樣式（OGR_STYLE），換成顏色放在隱藏屬性 _cad_color（V3：地圖照 CAD 顏色畫；決策紀錄第 43 條）。
      // 帶樣式的那一步失敗就照原本的方式讀（顏色沒有、讀入照常）
      const pick = kind === 'cad' ? cadStyleSql(l.name) : [l.name]
      // out：寫到檔案時的檔名（失敗的那一次可能留下半個檔，GeoJSON 驅動程式不覆寫，重試前要刪掉；
      // 2026-11-25 部署後實測：退路因此失敗，整個 CAD 讀不進來）
      const withStyle = async (args: (p: string[]) => string[], out?: string) => {
        if (kind !== 'cad') return run('ogr2ogr', args([l.name]))
        try {
          return await run('ogr2ogr', args(pick))
        } catch (e) {
          warnings.push(`圖層「${l.name}」讀不到 CAD 顏色：${firstLine(String((e as { stderr?: string }).stderr ?? (e as Error).message)) || '原因不明'}`)
          if (out) await rm(out, { force: true })
          return run('ogr2ogr', args([l.name]))
        }
      }
      try {
        if (!hasCrs && srs === 'local') {
          // 本地坐標：照原值輸出（不轉換、不檢查範圍）；沒有幾何的不載入
          const r = await withStyle((p) => ['-f', 'GeoJSON', '/vsistdout/', src, ...p, '-dim', 'XY', '-skipfailures', ...cfg, ...only])
          const features = cadColors(((JSON.parse(r.stdout) as { features?: { geometry?: unknown }[] }).features ?? []).filter((f) => f.geometry))
          if (!features.length) continue
          total += features.length
          if (total > MAX_FEATURES) throw new ImportError(`圖徵太多（超過 ${MAX_FEATURES.toLocaleString('en-US')} 筆）：請先在 CAD／GIS 軟體裡裁成小範圍再讀`, 422)
          layers.push({ name: l.name, fields, count: features.length, sourceCount, srsFrom: 'local', geojson: null, plane: { type: 'FeatureCollection', features }, planeSrid: null })
          continue
        }
        // 資料在哪裡：先轉成經緯度看範圍（只拿來選平面坐標系統，差幾百公尺沒關係，TWD67 的「大約」轉換也夠）。
        // 選的就是 TWD97、TWD67 時不用看，也不多跑一次；看不出來（轉不出來、不是合理的經緯度）照 3826，錯誤由後面說
        let planeSrid = 3826
        if (hasCrs || (srs !== 3826 && srs !== 3828)) {
          const file = l.geometryFields?.map((g) => JSON.stringify(g.coordinateSystem ?? '')).join('') ?? ''
          if (!hasCrs || !/TWD[_ ]?(97|67|1997|1967)/i.test(file)) {
            try {
              const r = await run('ogr2ogr', ['-f', 'GeoJSON', '/vsistdout/', src, l.name, '-t_srs', 'EPSG:4326', ...(hasCrs ? [] : ['-s_srs', `EPSG:${srs}`]),
                '-dim', 'XY', '-skipfailures', '-select', '', '-lco', 'COORDINATE_PRECISION=5', ...cfg, ...only])
              const box = lonLatBox((JSON.parse(r.stdout) as { features?: unknown[] }).features ?? [])
              if (box) planeSrid = planeSridFor(box)
            } catch { /* 照 3826 */ }
          }
        }
        const tm2 = join(dir, `layer${i}.geojson`)
        await withStyle((p) => ['-f', 'GeoJSON', tm2, src, ...p, '-t_srs', `EPSG:${planeSrid}`, ...(hasCrs ? [] : ['-s_srs', `EPSG:${srs}`]),
          '-dim', 'XY', '-skipfailures', ...cfg, ...only], tm2)
        // 平面坐標（對位的來源點）與經緯度（地圖）都從同一個檔讀出，圖徵的順序相同
        const p = await run('ogr2ogr', ['-f', 'GeoJSON', '/vsistdout/', tm2, ...cfg, ...onlyMid])
        const r = await run('ogr2ogr', ['-f', 'GeoJSON', '/vsistdout/', tm2, '-s_srs', `EPSG:${planeSrid}`, '-t_srs', 'EPSG:4326', '-lco', 'COORDINATE_PRECISION=9', ...cfg, ...onlyMid])
        const planeRaw = (JSON.parse(p.stdout) as { features?: { geometry?: unknown }[] }).features ?? []
        // 坐標轉換失敗的，GDAL 留下幾何是 null 的圖徵（不是丟掉）：不載入、說明（2026-10-25 NAS 實測：TM2 的數字選成經緯度）
        const raw = (JSON.parse(r.stdout) as { features?: { geometry?: unknown }[] }).features ?? []
        if (planeRaw.length !== raw.length) throw new Error(`平面坐標與經緯度的筆數不同（${planeRaw.length}／${raw.length}）`)
        const keep = raw.map((f, k) => !!f.geometry && !!planeRaw[k].geometry)
        const features = cadColors(raw.filter((_, k) => keep[k]))
        const plane = cadColors(planeRaw.filter((_, k) => keep[k]))
        const broken = raw.length - features.length
        if (broken) {
          warnings.push(`圖層「${l.name}」有 ${broken} 筆坐標轉換失敗，沒有載入：${hasCrs ? '檔案記錄的坐標系統可能不對' : '可能坐標系統選錯了'}`)
        }
        if (!features.length) continue
        total += features.length
        if (total > MAX_FEATURES) throw new ImportError(`圖徵太多（超過 ${MAX_FEATURES.toLocaleString('en-US')} 筆）：請先在 CAD／GIS 軟體裡裁成小範圍再讀`, 422)
        if (!isLonLat(features)) {
          warnings.push(`圖層「${l.name}」的坐標不是合理的經緯度，沒有載入：${hasCrs ? '檔案記錄的坐標系統可能不對' : '可能坐標系統選錯了'}`)
          continue
        }
        layers.push({
          name: l.name, fields, count: features.length, sourceCount,
          srsFrom: hasCrs ? 'file' : 'chosen', geojson: { type: 'FeatureCollection', features }, plane: { type: 'FeatureCollection', features: plane }, planeSrid,
        })
      } catch (e) {
        if (e instanceof ImportError) throw e
        warnings.push(`圖層「${l.name}」轉不出來：${firstLine(String((e as { stderr?: string }).stderr ?? (e as Error).message)) || '原因不明'}`)
      }
    }
    if (!layers.length) throw new ImportError(warnings.join('；') || '沒有可以顯示的圖層', 422)
    return { layers, warnings }
  } finally {
    running--
    if (dir) await rm(dir, { recursive: true, force: true })
  }
}
