// 向量檔對位（開發期程第 4 項 3c2；決策紀錄第 35 條「向量檔對位的流程與介面」）：對位的對象是「整個檔」——
// 同一個檔讀出來的圖層（DXF 的多個圖層、zip 裡的多個 Shapefile）坐標相同，共用一組控制點、一起轉換。
// 來源是後端回的平面坐標（plane：本地坐標或讀入時轉成的當地平面坐標），不從經緯度轉回來（往返掉尾數）。
// 轉換只轉頂點（使用者 2026-11-04 決定）：同一個坐標一定轉到同一個位置，共用的頂點轉完仍共用；線段跨過三角形的邊不插點。
// DXF 的文字讀入時是點：只轉位置，角度與大小不調。
import { t } from '@/shared/i18n'
import GeoJSON from 'ol/format/GeoJSON'
import type Feature from 'ol/Feature'
import type { Geometry as OlGeometry } from 'ol/geom'
import { localToMap } from '@/shared/map/localCoord'
import type { ImportFC, VectorFileMeta } from '@/shared/edit/api'
import type { Pt } from './georef'
import type { Box } from './pwaffine'
import type { AlignMethod, Gcp } from './georefTable'
import type { TempLayer } from './vectorImport'

/** 這次編輯裡的對位結果（3c3 才存進系統；現在只記在這次編輯，重新進對位模式時接回控制點） */
export type VectorGeoref = { method: AlignMethod; points: Gcp[]; /** 目標點的平面坐標系統 */ srid: number; savedAt: string }

export type VectorSubject = {
  /** 檔案編號（TempLayer.fileId） */
  id: string
  /** 檔名 */
  title: string
  layers: TempLayer[]
  /** 資料外框（來源坐標） */
  box: Box
  /** 坐標的說明（本地坐標、照檔案、或選的坐標系統） */
  srsNote: string
  count: number
  georef: VectorGeoref | null
  /** 定位檔用（3c3）：檔案大小、SHA-256、檔案資訊（讀入選項與各圖層名稱、筆數） */
  size: number
  sha256: string
  meta: VectorFileMeta
}

/** 定位檔記的檔案資訊（3c3）：讀入的坐標系統（文字）、文字編碼、各圖層的名稱與筆數（照讀入的順序） */
export function vectorMetaOf(layers: Pick<TempLayer, 'readSrs' | 'encoding' | 'layerName' | 'count'>[]): VectorFileMeta {
  return { srs: String(layers[0].readSrs), encoding: layers[0].encoding, layers: layers.map((l) => ({ name: l.layerName, count: l.count })) }
}

type Geom = { type: string; coordinates?: unknown; geometries?: Geom[] } | null

/** 幾何裡每一個坐標套用 f（點、線、面、多部分、集合都走到每一點）；回新的幾何，原本的不動 */
export function mapGeometry(g: Geom, f: (p: Pt) => Pt): Geom {
  if (!g) return g
  const walk = (c: unknown): unknown => (Array.isArray(c) && typeof c[0] === 'number' ? f([c[0], c[1]]) : Array.isArray(c) ? c.map(walk) : c)
  if (g.geometries) return { ...g, geometries: g.geometries.map((x) => mapGeometry(x, f)) }
  return { ...g, coordinates: walk(g.coordinates) }
}

/** 資料外框：所有圖層、所有圖徵的每一點；沒有任何坐標時回 null */
export function boxOf(fcs: ImportFC[]): Box | null {
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity
  for (const fc of fcs) {
    for (const ft of fc.features) {
      mapGeometry((ft as { geometry: Geom }).geometry, (p) => {
        if (Number.isFinite(p[0]) && Number.isFinite(p[1])) {
          minX = Math.min(minX, p[0]); minY = Math.min(minY, p[1]); maxX = Math.max(maxX, p[0]); maxY = Math.max(maxY, p[1])
        }
        return p
      })
    }
  }
  return minX <= maxX ? [minX, minY, maxX, maxY] : null
}

/** 同一個檔的圖層 → 對位的對象；沒有坐標可以對位（全部都是空的）回 null */
export function vectorSubjectOf(layers: TempLayer[], georef: VectorGeoref | null): VectorSubject | null {
  if (!layers.length) return null
  const box = boxOf(layers.map((l) => l.plane))
  if (!box) return null
  const notes = [...new Set(layers.map((l) => l.srsNote))]
  return {
    id: layers[0].fileId, title: layers[0].fileName, layers, box,
    srsNote: notes.length === 1 ? notes[0] : notes.join(t('common.listSep')),
    count: layers.reduce((n, l) => n + l.count, 0),
    georef,
    size: layers[0].size, sha256: layers[0].sha256, meta: vectorMetaOf(layers),
  }
}

const plain = new GeoJSON()

/** 來源窗格用：平面坐標的圖徵（不換投影；窗格本身就是平面坐標），每筆記著顏色與圖層 */
export function planeFeatures(layers: TempLayer[]): Feature<OlGeometry>[] {
  return layers.flatMap((l) => {
    const fs = plain.readFeatures({ ...l.plane, features: l.plane.features.filter((ft) => !(ft as { deleted?: boolean }).deleted && (ft as { geometry: Geom }).geometry) }) as Feature<OlGeometry>[]
    for (const f of fs) f.setProperties({ __color: l.color, __layer: l.id }, true)
    return fs
  })
}

/** 一個圖層的平面坐標套用轉換（來源 → srid）後，換成地圖坐標（3857）的圖徵 */
export function transformedFeatures(layer: TempLayer, forward: (p: Pt) => Pt, srid: number): Feature<OlGeometry>[] {
  // 列號（屬性表與地圖對到同一筆；決策紀錄第 43 條）：平面坐標的索引。V2 刪除的列（deleted）不畫、列號照舊
  const rows: number[] = []
  const features = layer.plane.features.flatMap((ft, i) => {
    const x = ft as { geometry: Geom; deleted?: boolean }
    if (x.deleted || !x.geometry) return []
    rows.push(i)
    return [{ ...(ft as object), geometry: mapGeometry(x.geometry, (p) => localToMap(forward(p), srid) as Pt) }]
  })
  const out = plain.readFeatures({ ...layer.plane, features }) as Feature<OlGeometry>[]
  out.forEach((f, k) => f.set('__row', rows[k], true))
  return out
}
