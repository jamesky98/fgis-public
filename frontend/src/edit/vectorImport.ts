// 讀入向量檔（編輯頁左側欄的臨時圖層；決策紀錄第 17 條 2026-10-20 補充第 1、2、4 點）。
// 後端用 GDAL 轉成經緯度的 GeoJSON（backend/src/vector/vectorImport.ts）；這裡做成地圖上的圖層，只在這次編輯用
// （不存、重新整理就沒了）。主要用途是參考與吸附：吸附開著時頂點、邊吸得到，沿邊描繪也描得到。
// 3c1（決策紀錄第 35 條「向量檔對位的流程與介面」）：選「沒有坐標（本地坐標）」讀進來的圖層還沒有位置，
// 不畫在主地圖、不吸附，清單上標 ⚠ 尚未定位，等 3c2 的對位；平面坐標（plane）留著給對位當來源點。
import { serverText, t } from '@/shared/i18n'
import VectorLayer from 'ol/layer/Vector'
import VectorSource from 'ol/source/Vector'
import GeoJSON from 'ol/format/GeoJSON'
import type Feature from 'ol/Feature'
import type { Geometry as OlGeometry } from 'ol/geom'
import { containsExtent, type Extent } from 'ol/extent'
import { Circle, Fill, Stroke, Style, Text } from 'ol/style'
import type { ImportEncoding, ImportFC, ImportField, ImportResult, ImportSrs } from '@/shared/edit/api'
import { planeSridOf, sridLabel } from '@/shared/map/localCoord'
import { mapDistance } from '@/shared/map/geodesic'
import type { Pt } from './georef'

/** 讀入時選的坐標系統的名稱 */
const srsLabel = (s: ImportSrs) => (s === 'local' ? t('edit.georef.noCoordinatesLocalCoordinates') : s === 4326 ? t('edit.vector.twd97LongitudeLatitudeEpsg4326') : sridLabel(s))
export const ENCODING_OPTIONS: { value: ImportEncoding; label: string }[] = [
  { value: 'auto', label: t('edit.georefExport.auto') },
  { value: 'big5', label: 'Big5' },
  { value: 'utf8', label: 'UTF-8' },
]

/** 讀進來的向量檔的疊放順序 */
export const TEMP_VECTOR_Z = 55

/** 每讀一個檔換一個顏色（同一個檔的圖層同色）：洋紅、青、棕、紫、橄欖，避開編輯圖層的藍、橘、綠 */
export const COLORS = ['#c2255c', '#0c8599', '#8a5a00', '#7048e8', '#5c7f00']
export const colorOf = (n: number) => COLORS[n % COLORS.length]

/** 圖層清單看到的純資料（地圖圖層留在編輯頁，不交給清單元件） */
export type TempRow = {
  id: string; title: string; count: number; srsNote: string; color: string; show: boolean; snap: boolean; transparency: number
  /** 照 CAD 顏色畫嗎（V3）；檔案沒有 CAD 顏色是 null（清單上不放切換鈕） */
  cadColors: boolean | null
  /** DXF、DGN（只標文字的 Text，不給選標註欄位） */
  cad: boolean
  /** 標註的欄位鍵（一般向量檔；null＝不標註） */
  labelField: string | null
  /** 有位置嗎（本地坐標的是 false：不在主地圖上） */
  located: boolean
  size: number
  sha256: string
  /** 同一個檔的圖層共用（［對位］以整個檔為單位） */
  fileId: string
  fileName: string
  /** 控制點對位的說明（3c2；沒對位過是 null） */
  aligned: string | null
  /** 從零建立的空圖層（使用者 2026-11-25）：沒有原檔，不能對位，資訊框不列大小與 SHA-256 */
  blank: boolean
}
export const rowOf = (t: TempLayer): TempRow => ({
  id: t.id, title: t.title, count: t.count, srsNote: t.srsNote, color: t.color, show: t.show, snap: t.snap, transparency: t.transparency,
  cadColors: t.cad.has ? t.cad.on : null,
  cad: /\.(dxf|dgn)$/i.test(t.fileName), labelField: t.label.field,
  located: t.located, size: t.size, sha256: t.sha256, fileId: t.fileId, fileName: t.fileName, aligned: t.aligned, blank: !!t.blank,
})

/** 讀進來的那一份檔（Shapefile 是瀏覽器打包好的 zip）：大小、SHA-256（定位檔靠它認，3c3）、讀入的文字編碼 */
export type VectorFileInfo = { size: number; sha256: string; encoding: ImportEncoding }

export type TempLayer = {
  id: string
  /** 檔名 › 圖層名（只有一個圖層時就是檔名） */
  title: string
  count: number
  /** 坐標系統的說明（照檔案、或照讀入時選的哪一個） */
  srsNote: string
  color: string
  show: boolean
  snap: boolean
  transparency: number
  /** 同一個檔讀出來的圖層共用（對位以整個檔為單位，決策紀錄第 35 條） */
  fileId: string
  fileName: string
  /** 檔案裡的圖層名稱（title 是「檔名 › 圖層名」）；定位檔記它（3c3） */
  layerName: string
  /** 讀入選項：坐標系統、文字編碼（定位檔記它，重新讀入要同樣的坐標系統坐標才會一樣） */
  readSrs: ImportSrs
  encoding: ImportEncoding
  size: number
  sha256: string
  /** 有位置嗎：本地坐標的是 false（source 是空的、不加到主地圖） */
  located: boolean
  /** 平面坐標 plane 的坐標系統（臺灣 3826、其他地方 UTM、跨太寬的 3857；決策紀錄第 1 條 F2）；本地坐標是 null */
  planeSrid: number | null
  /** 地圖、面積、輸出用的平面坐標系統：沒對位過是 planeSrid；對位過的是對位的目標坐標系統（forward 換到的） */
  srid: number
  /** 平面坐標（對位的來源點；有坐標的是 planeSrid，本地坐標的是原值）：對位後也不變，再對位一次仍從原本的坐標算 */
  plane: ImportFC
  /** 控制點對位的說明（3c2：「分段仿射，6 點；2026/11/22 14:05」）；沒對位過是 null */
  aligned: string | null
  /** 對位的轉換（平面坐標 → srid）；沒對位過是 null。輸出時用它算坐標（決策紀錄第 43 條） */
  forward: ((p: Pt) => Pt) | null
  /** 對位的反算（srid → 平面坐標）：改過的形狀換回平面坐標（V2）；沒對位過是 null */
  inverse: ((p: Pt) => Pt) | null
  /** 原檔的欄位定義（屬性表、輸出照它；決策紀錄第 43 條） */
  fields: ImportField[]
  /** 選到的圖徵（列號＝plane 的索引，地圖上的圖徵帶 __row）：屬性表與地圖共用這一份，改了要 layer.changed() */
  selected: Set<number>
  /**
   * CAD 的顏色（V3；決策紀錄第 43 條）：has＝有圖徵帶顏色（後端把 DXF、DGN 每筆的樣式換成隱藏屬性 _cad_color）、on＝照它畫（預設開）。
   * 同一個物件在臨時圖層換新物件時照舊（地圖的樣式函式讀它），改了要 layer.changed()
   */
  cad: { has: boolean; on: boolean; text?: (row: number) => string | null }
  /**
   * 一般向量檔的標註（使用者 2026-11-25「其他向量檔要能選擇屬性欄位來標註文字」）：field＝工作資料的欄位鍵（null＝不標註）；
   * text 由編輯頁接上工作資料（照屬性表目前的值）。CAD 檔不用它（只標文字的 Text）
   */
  label: { field: string | null; text?: (row: number) => string | null }
  source: VectorSource
  layer: VectorLayer
  /**
   * 標註的圖層（同一個 source，只畫字、開避讓）：開了避讓的圖層裡的點和字都延後到所有圖層之後才畫，
   * 放在 layer 會蓋過草稿與輔助點線，所以字另外一層。顯示、透明度跟著 layer（監聽 layer 的變化，不用另外設）
   */
  labels: VectorLayer
  /** 從零建立的空圖層（使用者 2026-11-25）：sha256 是 blank- 開頭的隨機代號（工作檔靠它認，見 blankKeyOf） */
  blank?: boolean
}

/**
 * 從零建立的空圖層（使用者 2026-11-25「讓使用者從零開始建立向量檔」）：沒有原檔，當成一個 0 筆、0 個欄位的檔（坐標系統記當地坐標系統；內部的平面坐標系統照建立時地圖的位置，存在工作檔裡），
 * 之後的畫點線面、新增欄位、自動存到這台瀏覽器、輸出都跟讀入的檔一樣。
 * 工作檔的鍵照舊是 workKey(sha256, encoding, 圖層名)：sha256 用 blank- 開頭的隨機代號，接回時從鍵拆回來（blankKeyOf）
 */
export const BLANK_PREFIX = 'blank-'
export const BLANK_ENCODING: ImportEncoding = 'utf8'
export function blankResult(name: string, planeSrid: number): ImportResult {
  const empty: ImportFC = { type: 'FeatureCollection', features: [] } as unknown as ImportFC
  return { layers: [{ name, fields: [], count: 0, sourceCount: null, srsFrom: 'chosen', geojson: empty, plane: empty, planeSrid }], warnings: [] }
}
export function newBlankId(rand: () => string = () => crypto.randomUUID()): string {
  return BLANK_PREFIX + rand()
}
/** 工作檔的鍵是不是空圖層的；是的話拆出代號與圖層名稱 */
export function blankKeyOf(key: string): { sha256: string; name: string } | null {
  if (!key.startsWith(BLANK_PREFIX)) return null
  const head = key.indexOf('|')
  const rest = head < 0 ? '' : key.slice(head + 1)
  if (!rest.startsWith(`${BLANK_ENCODING}|`)) return null
  const name = rest.slice(BLANK_ENCODING.length + 1)
  return name ? { sha256: key.slice(0, head), name } : null
}
/** 空圖層的名稱：去頭尾空白、1～60 字，不能有 | 與檔名不能用的字（輸出的檔名照它） */
export function blankNameProblem(name: string): string | null {
  const n = name.trim()
  if (!n) return t('edit.blank.nameRequired')
  if (n.length > 60) return t('edit.blank.nameTooLong')
  if (/[|\\/:*?"<>]/.test(n)) return t('edit.blank.nameBadChars')
  return null
}

/** 一筆的 CAD 顏色（後端放的隱藏屬性 _cad_color；不是 #rrggbb 的不算） */
export function cadColorOf(props: Record<string, unknown> | null | undefined): string | null {
  const c = props?._cad_color
  return typeof c === 'string' && /^#[0-9a-f]{6}$/i.test(c) ? c.toLowerCase() : null
}
/**
 * 地圖上畫的顏色（地圖是淺色底；亮度用 sRGB 的加權 0.2126、0.7152、0.0722）：
 * 1. 接近白色、幾乎沒有色彩的換成深灰（CAD 色號 7 在黑底的 CAD 裡是白、白底裡是黑；照白色畫看不到）。
 * 2. 很亮但有色彩的（黃色、淺青）調暗四分之一：還認得出是黃色，在淺色底上看得到。
 */
export function visibleColor(hex: string): string {
  const n = Number.parseInt(hex.slice(1), 16)
  const r = (n >> 16) & 255, g = (n >> 8) & 255, b = n & 255
  const luma = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
  if (luma < 0.8) return hex
  if (Math.max(r, g, b) - Math.min(r, g, b) < 48) return '#374151'
  const d = (v: number) => Math.round(v * 0.75).toString(16).padStart(2, '0')
  return `#${d(r)}${d(g)}${d(b)}`
}

/**
 * CAD 的文字（後端放的隱藏屬性 _cad_label＝角度，度、逆時針；只有 TEXT、MTEXT、DGN 文字才有）：不是文字回 null。
 * 使用者 2026-11-25「直接將 DXF 的 Text 值 label 在地圖上，文字標註不要轉成面的屬性」
 */
export function cadLabelAngle(props: Record<string, unknown> | null | undefined): number | null {
  const a = props?._cad_label
  return typeof a === 'number' && Number.isFinite(a) ? a : null
}
/** 原檔的 Text 欄（DXF、DGN 的文字內容）；沒有或空白回 null */
export function plainText(props: Record<string, unknown> | null | undefined): string | null {
  const v = props?.Text
  return typeof v === 'string' && v.trim() !== '' ? v : null
}

const LABEL_FONT = '12px "Microsoft JhengHei", "Noto Sans TC", "PingFang TC", sans-serif'
/**
 * 文字的標註：字固定 12 px（CAD 的字高多半是 0.1～0.3 公尺，照實際大小在地圖上看不到）、白色外框；
 * 放在插入點的右邊（CAD 的對齊方式照螢幕大小的字畫沒有意義，而且置中會蓋住同一處的符號），角度照 CAD。
 * 重疊的標註由地圖避讓（declutter）藏掉，放大才出現；點不參與避讓（declutterMode none），一律畫
 */
export function labelStyleOf(text: string, color: string, angle: number, selected = false): Style {
  return new Style({
    text: new Text({
      text, font: LABEL_FONT, fill: new Fill({ color }),
      stroke: new Stroke({ color: selected ? 'rgba(0, 255, 255, 0.85)' : '#ffffff', width: selected ? 5 : 3 }),
      rotation: (-angle * Math.PI) / 180, rotateWithView: true,
      textAlign: 'left', textBaseline: 'middle', offsetX: 4, overflow: true,
    }),
    zIndex: selected ? 12 : 0,
  })
}

const format = new GeoJSON({ dataProjection: 'EPSG:4326', featureProjection: 'EPSG:3857' })

function styleOf(color: string): Style {
  return new Style({
    stroke: new Stroke({ color, width: 1.5 }),
    fill: new Fill({ color: `${color}1a` }),
    image: new Circle({ radius: 4, fill: new Fill({ color }), stroke: new Stroke({ color: '#ffffff', width: 1 }), declutterMode: 'none' }),
  })
}
/**
 * 選到的圖徵（屬性表或地圖多選），蓋在其他圖徵上面。2026-11-24 使用者：「被選取的圖徵太不明顯了，請參考 ArcGIS 被選取的物件呈現青藍色的外部框線或陰影」
 * （原本黃底、深橘框，線只有 3 px 的深橘，跟洋紅、棕色的圖層色分不太出來）：青藍色（ArcGIS 的 0,255,255）寬框當陰影、中間一條深青色細線，
 * 淺色底圖上也看得到邊；面的內部淡青色
 */
const SELECTED_STYLE = [
  new Style({
    stroke: new Stroke({ color: 'rgba(0, 255, 255, 0.85)', width: 8 }),
    fill: new Fill({ color: 'rgba(0, 255, 255, 0.22)' }),
    image: new Circle({ radius: 9, fill: new Fill({ color: 'rgba(0, 255, 255, 0.85)' }), declutterMode: 'none' }),
    zIndex: 10,
  }),
  new Style({
    stroke: new Stroke({ color: '#0e7490', width: 2 }),
    image: new Circle({ radius: 4.5, fill: new Fill({ color: '#0e7490' }), stroke: new Stroke({ color: '#ffffff', width: 1.5 }), declutterMode: 'none' }),
    zIndex: 11,
  }),
]

/**
 * 一般向量檔的標註樣式：點寫在右邊、線沿著線、面寫在面內（多塊的每一塊），白色外框，選到的青色外框
 */
export function fieldLabelStyleOf(text: string, color: string, geomType: string, selected = false): Style {
  if (geomType === 'Point' || geomType === 'MultiPoint') return labelStyleOf(text, color, 0, selected)
  const line = geomType === 'LineString' || geomType === 'MultiLineString'
  return new Style({
    text: new Text({
      text, font: LABEL_FONT, fill: new Fill({ color }),
      stroke: new Stroke({ color: selected ? 'rgba(0, 255, 255, 0.85)' : '#ffffff', width: selected ? 5 : 3 }),
      placement: line ? 'line' : 'point', textAlign: 'center', textBaseline: line ? 'bottom' : 'middle', overflow: !line,
    }),
    zIndex: selected ? 12 : 0,
  })
}

/** 框選的方向（照 AutoCAD）：由右往左拉是「碰到就選」，由左往右拉是「整個在框內才選」 */
export const isCrossing = (start: number[], end: number[]): boolean => end[0] < start[0]

/** 框選到的列號：crossing＝幾何碰到框就算，否則整個幾何都在框內才算（框是軸向的矩形，外框在框內＝每個頂點都在框內） */
export function rowsInBox(features: Feature<OlGeometry>[], box: Extent, crossing: boolean): number[] {
  const rows: number[] = []
  for (const f of features) {
    const g = f.getGeometry()
    if (!g) continue
    if (crossing ? g.intersectsExtent(box) : containsExtent(box, g.getExtent())) rows.push(f.get('__row') as number)
  }
  return rows
}

/** 圖徵帶列號（plane 的索引）：屬性表與地圖靠它對到同一筆。對位後換掉的圖徵也要重帶 */
export function tagRows(features: Feature<OlGeometry>[]): Feature<OlGeometry>[] {
  features.forEach((f, i) => f.set('__row', i, true))
  return features
}

let seq = 0
let fileSeq = 0
/** 後端的結果 → 臨時圖層（每個圖層一個；有位置的預設顯示、吸附開著；本地坐標的不顯示、不吸附） */
export function tempLayersOf(fileName: string, r: ImportResult, srs: ImportSrs, color: string, file: VectorFileInfo, blank = false): TempLayer[] {
  const chosen = srsLabel(srs)
  const fileId = `vf${++fileSeq}`
  return r.layers.map((l) => {
    const located = l.geojson !== null
    const features = located ? tagRows(format.readFeatures(l.geojson!) as Feature<OlGeometry>[]) : []
    const source = new VectorSource({ features })
    const id = `tmp${++seq}`
    const base = styleOf(color)
    const selected = new Set<number>()
    // CAD 顏色（V3）：列號 → 顏色（plane 的隱藏屬性）；同一個顏色共用一個樣式
    const propsOf = (row: number) => (l.plane.features[row] as { properties?: Record<string, unknown> | null } | undefined)?.properties
    const cad: TempLayer['cad'] = { has: l.plane.features.some((f) => cadColorOf((f as { properties?: Record<string, unknown> | null }).properties) !== null), on: true }
    const cadStyles = new Map<string, Style>()
    const colorFor = (row: number): string => {
      const c = cad.has && cad.on ? cadColorOf(propsOf(row)) : null
      return c ? visibleColor(c) : color
    }
    const styleFor = (row: number): Style => {
      const c = cad.has && cad.on ? cadColorOf(propsOf(row)) : null
      if (!c) return base
      let s = cadStyles.get(c)
      if (!s) cadStyles.set(c, (s = styleOf(visibleColor(c))))
      return s
    }
    // CAD 的文字：畫 Text 欄目前的值（屬性表改了跟著變；cad.text 由編輯頁接上工作資料，沒接上就讀原檔），不畫點。
    // 文字是空的就照一般的點畫（看得到、選得到）
    const cadText = (row: number): string | null => {
      if (cadLabelAngle(propsOf(row)) === null) return null
      return cad.text ? cad.text(row) : plainText(propsOf(row))
    }
    const label: TempLayer['label'] = { field: null }
    const labelStyles = new Map<string, Style>()
    const cached = (k: string, make: () => Style): Style => {
      let s = labelStyles.get(k)
      if (!s) {
        if (labelStyles.size > 5000) labelStyles.clear()
        labelStyles.set(k, (s = make()))
      }
      return s
    }
    /** 標註圖層的樣式：CAD 的文字照 CAD；其他照選的欄位（沒選、值是空的不標） */
    const labelFor = (f: Feature<OlGeometry> | import('ol/render/Feature').default, row: number, sel: boolean): Style | null => {
      const angle = cadLabelAngle(propsOf(row))
      const c = colorFor(row)
      if (angle !== null) {
        const text = cadText(row)
        return text === null ? null : cached(`c|${sel ? 1 : 0}|${c}|${angle}|${text}`, () => labelStyleOf(text, c, angle, sel))
      }
      if (!label.field || !label.text) return null
      const text = label.text(row)
      if (text === null || text.trim() === '') return null
      const type = f.getGeometry()?.getType() ?? 'Point'
      return cached(`f|${sel ? 1 : 0}|${c}|${type}|${text}`, () => fieldLabelStyleOf(text, c, type, sel))
    }
    // 疊放（使用者 2026-11-24 決定）：在主要圖層（圖磚 1～29、編輯圖層 30～52）之上、草稿與輔助點線（60 起）之下；
    // 原本 30 跟水系面同一層，被建物、道路的面蓋住。參考影像照舊在主要圖層之下（REF_IMAGE_Z）
    const layer = new VectorLayer({
      source, zIndex: TEMP_VECTOR_Z,
      style: (f) => {
        const row = f.get('__row') as number
        if (cadText(row) !== null) return undefined
        return selected.has(row) ? SELECTED_STYLE : styleFor(row)
      },
      properties: { tempId: id },
    })
    // 標註另一層（同一個 source）：只有這層開避讓，字重疊時藏掉一些、放大才出現
    const labels = new VectorLayer({
      source, zIndex: TEMP_VECTOR_Z, declutter: true,
      style: (f) => {
        const row = f.get('__row') as number
        return labelFor(f, row, selected.has(row)) ?? undefined
      },
      properties: { tempId: id, tempLabels: true },
    })
    layer.on('change:visible', () => labels.setVisible(layer.getVisible()))
    layer.on('change:opacity', () => labels.setOpacity(layer.getOpacity()))
    layer.on('change', () => labels.changed())
    return {
      id, title: r.layers.length > 1 ? `${fileName} › ${l.name}` : fileName, count: l.count,
      srsNote: blank ? t('edit.blank.srsNoteCrs', { crs: chosen }) : l.srsFrom === 'file' ? t('edit.vector.coordinateSystemFile') : l.srsFrom === 'local' ? t('edit.georef.noCoordinatesLocalCoordinates') : t('edit.vector.coordinateSystem', { chosen }),
      color, show: located, snap: located, transparency: 0,
      fileId, fileName, layerName: l.name, readSrs: srs, encoding: file.encoding, size: file.size, sha256: file.sha256, located, plane: l.plane, planeSrid: located ? planeSridOf(l.planeSrid) : null, srid: planeSridOf(l.planeSrid), aligned: null, forward: null, inverse: null, fields: l.fields ?? [], selected, cad, label, source, layer, labels, blank,
    }
  })
}

/** 讀入的說明：幾個圖層、幾筆，沒轉出來的與警告。placed：已經照存過的定位檔放上主地圖（3c3），不再說尚未定位 */
/**
 * 讀進來的範圍離畫面中心超過 500 公里時回公里數（取整到 10），不遠回 null（都是地圖坐標 3857）。
 * 量到範圍最近的一點：範圍很大、或畫面就在範圍裡的不算遠
 */
export function farKm(ext: readonly number[], center: readonly number[]): number | null {
  const near = [Math.min(Math.max(center[0], ext[0]), ext[2]), Math.min(Math.max(center[1], ext[1]), ext[3])]
  const km = mapDistance([...center], near) / 1000
  return km > 500 ? Math.round(km / 10) * 10 : null
}

export function importSummary(fileName: string, r: ImportResult, placed = false): string {
  const n = r.layers.reduce((a, l) => a + l.count, 0)
  const lost = r.layers.reduce((a, l) => a + (l.sourceCount !== null && l.sourceCount > l.count ? l.sourceCount - l.count : 0), 0)
  const parts = [t('edit.vector.readLayersFeatures', { fileName, n: r.layers.length, US: n.toLocaleString('en-US') })]
  if (lost) parts.push(t('edit.vector.featuresWereNotLoadedUnsupported', { lost }))
  const local = r.layers.filter((l) => l.geojson === null).length
  if (local && !placed) parts.push(t('edit.vector.withoutCoordinatesNotGeoreferencedNot', { n: local === r.layers.length ? '' : t('edit.vector.layers', { local }) }))
  return [...parts, ...r.warnings.map(serverText)].join(t('common.semi'))
}
