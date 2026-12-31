// 臨時圖層的幾何編輯（開發期程第 11 項 V2；決策紀錄第 43 條「V2 幾何編輯的設計」）：
// 幾何存在平面坐標（plane，同原檔）；地圖上是 3857。改完的形狀從地圖換回平面坐標：對位過的用對位的反算（inverse），
// 再「吸附到已經有的頂點」——往返一趟浮點數會掉尾數（CLAUDE.md 第三節），沒動的頂點、共用的頂點要跟原本一模一樣。
// 這裡都是純函式（拆開、合併、反轉、線轉面、平移），地圖與畫面在 tempEdit.ts。
import GeoJSON from 'ol/format/GeoJSON'
import type { Geometry as OlGeometry } from 'ol/geom'
import { convertPlane, localToMap, mapToLocal, planeCoversMap, planeSridOf } from '@/shared/map/localCoord'
import type { Pt } from './georef'
import { mapGeometry } from './georefVector'
import type { Geom, WorkDiff } from './vectorWork'

type Fn = ((p: Pt) => Pt) | null
const fmt = new GeoJSON()

/** 平面坐標 → 地圖的幾何（3857）：對位過的先套 forward（平面 → srid）。srid 是圖層的平面坐標系統（TempLayer.srid） */
export function planeToMap(g: Geom, forward: Fn, srid: number): OlGeometry {
  return fmt.readGeometry(mapGeometry(g, (p) => localToMap(forward ? forward(p) : p, srid) as Pt)) as OlGeometry
}

/** 整個形狀都在這個平面坐標系統能用的範圍嗎（太遠的算不回來，存了會錯；3857 哪裡都可以） */
export function coversGeom(og: OlGeometry, srid: number): boolean {
  let ok = true
  mapGeometry(fmt.writeGeometryObject(og as never) as unknown as Geom, (m) => {
    ok &&= planeCoversMap(srid, m)
    return m
  })
  return ok
}

/**
 * 存在瀏覽器的工作檔換到圖層現在的平面坐標系統（F2）：平常相同，原樣傳回。F2 之前存的沒有記錄，都是 TWD97 TM2；
 * 本地坐標（null）是檔案的原值，不換
 */
export function diffToPlane(d: WorkDiff, srid: number | null): WorkDiff {
  if (d.srid === null || srid === null) return d
  const from = planeSridOf(d.srid)
  if (from === srid || !d.geoms) return d
  return { ...d, srid, geoms: d.geoms.map(([r, g]) => [r, mapGeometry(g, (p) => convertPlane(p, from, srid) as Pt) as Geom | null]) }
}

/** 換回平面坐標後落在已有頂點多近以內就用它（平面坐標的單位；往返的誤差約 1e-9） */
export const ANCHOR_EPS = 1e-6

/** 平面坐標的頂點索引（格子＝eps，找的時候看周圍九格） */
export class Anchors {
  private grid = new Map<string, Pt[]>()
  constructor(readonly eps = ANCHOR_EPS) {}
  private k(ix: number, iy: number) {
    return `${ix},${iy}`
  }
  add(p: Pt) {
    const key = this.k(Math.floor(p[0] / this.eps), Math.floor(p[1] / this.eps))
    const list = this.grid.get(key)
    if (!list) this.grid.set(key, [p])
    else if (!list.some((q) => q[0] === p[0] && q[1] === p[1])) list.push(p)
  }
  /** eps 內最近的已有頂點；沒有回 null */
  find(p: Pt): Pt | null {
    const ix = Math.floor(p[0] / this.eps)
    const iy = Math.floor(p[1] / this.eps)
    let best: Pt | null = null
    let bd = this.eps
    for (let dx = -1; dx <= 1; dx++) {
      for (let dy = -1; dy <= 1; dy++) {
        for (const q of this.grid.get(this.k(ix + dx, iy + dy)) ?? []) {
          const d = Math.hypot(q[0] - p[0], q[1] - p[1])
          if (d <= bd) {
            bd = d
            best = q
          }
        }
      }
    }
    return best
  }
}

/** 這些幾何的全部頂點 */
export function anchorsOf(geoms: Iterable<Geom | null>, eps = ANCHOR_EPS): Anchors {
  const a = new Anchors(eps)
  for (const g of geoms) mapGeometry(g, (p) => (a.add(p), p))
  return a
}

/** 地圖的幾何 → 平面坐標：3857 → srid → （對位過的）inverse → 吸附到已有的頂點 */
export function mapToPlane(og: OlGeometry, inverse: Fn, srid: number, anchors?: Anchors): Geom {
  const g = fmt.writeGeometryObject(og as never) as unknown as Geom
  return mapGeometry(g, (m) => {
    const p = mapToLocal(m, srid) as Pt
    const q = inverse ? inverse(p) : p
    return anchors?.find(q) ?? q
  }) as Geom
}

// ---------------------------------------------------------------- 種類

export type Family = 'point' | 'line' | 'polygon'
const FAMILY: Record<string, Family> = { Point: 'point', MultiPoint: 'point', LineString: 'line', MultiLineString: 'line', Polygon: 'polygon', MultiPolygon: 'polygon' }
export const familyOfGeom = (g: Geom | null): Family | null => (g ? FAMILY[g.type] ?? null : null)
const SINGLE: Record<Family, string> = { point: 'Point', line: 'LineString', polygon: 'Polygon' }
const MULTI: Record<Family, string> = { point: 'MultiPoint', line: 'MultiLineString', polygon: 'MultiPolygon' }

/** 各部分（多塊拆成一塊一塊；單一的就是自己）。集合、空的回空陣列 */
export function partsOf(g: Geom | null): Geom[] {
  const fam = familyOfGeom(g)
  if (!g || !fam) return []
  if (g.type === SINGLE[fam]) return [g]
  return ((g.coordinates as unknown[]) ?? []).map((c) => ({ type: SINGLE[fam], coordinates: c }))
}

// ---------------------------------------------------------------- 大小（排序用；平面坐標）

function ringArea(r: Pt[]): number {
  let a = 0
  for (let i = 0, n = r.length; i < n; i++) {
    const p = r[i]
    const q = r[(i + 1) % n]
    a += p[0] * q[1] - q[0] * p[1]
  }
  return Math.abs(a) / 2
}
function pathLength(c: Pt[]): number {
  let s = 0
  for (let i = 1; i < c.length; i++) s += Math.hypot(c[i][0] - c[i - 1][0], c[i][1] - c[i - 1][1])
  return s
}
/** 面積（面：外環減洞）或長度（線）；點是 0。forward 給了就先換成對位後的平面坐標（公尺） */
export function sizeOf(g: Geom | null, forward: Fn = null): number {
  if (!g) return 0
  const h = forward ? (mapGeometry(g, forward) as Geom) : g
  let s = 0
  for (const p of partsOf(h)) {
    if (p.type === 'Polygon') {
      const rings = p.coordinates as Pt[][]
      s += rings.reduce((a, r, i) => a + (i === 0 ? ringArea(r) : -ringArea(r)), 0)
    } else if (p.type === 'LineString') s += pathLength(p.coordinates as Pt[])
  }
  return s
}

// ---------------------------------------------------------------- 拆開、合併、反轉

/**
 * 拆開：兩塊以上的多塊回 [留在原列的, …新的列]——面積（線是長度）最大的留在原列，其他照原本的順序；點留第一個。
 * 有洞的面算一塊（洞跟著它）。不能拆（單一、一塊、集合）回 null
 */
export function splitGeom(g: Geom | null): Geom[] | null {
  const parts = g && g.type.startsWith('Multi') ? partsOf(g) : []
  if (parts.length < 2) return null
  const sizes = parts.map((p) => sizeOf(p))
  let keep = 0
  for (let i = 1; i < parts.length; i++) if (sizes[i] > sizes[keep]) keep = i
  return [parts[keep], ...parts.filter((_, i) => i !== keep)]
}

/** 合併成一筆多塊（每塊保持原樣，相接的邊不溶掉）：都是同一種（點、線、面）才能合；不能合回 null */
export function mergeGeoms(gs: Geom[]): Geom | null {
  if (gs.length < 2) return null
  const fam = familyOfGeom(gs[0])
  if (!fam || gs.some((g) => familyOfGeom(g) !== fam)) return null
  return { type: MULTI[fam], coordinates: gs.flatMap((g) => partsOf(g).map((p) => p.coordinates)) }
}

/** 反轉線的方向：每一段頭尾對調，多段的段落順序也倒過來（整條從另一頭走回來）；不是線回 null */
export function reverseLine(g: Geom | null): Geom | null {
  if (g?.type === 'LineString') return { type: 'LineString', coordinates: [...(g.coordinates as Pt[])].reverse() }
  if (g?.type === 'MultiLineString') return { type: 'MultiLineString', coordinates: [...(g.coordinates as Pt[][])].reverse().map((c) => [...c].reverse()) }
  return null
}

/**
 * 位移的坐標軸：照操作用的當地坐標系統（srid）；plane 是圖層的平面坐標系統。TWD67 TM2 和 TWD97 TM2 只差平移，位移相同，照 TM2 算（不多出尾數）；
 * UTM 的軸和 TM2 差零點幾到一兩度，同樣的 Δx、Δy 走到的地方不同，要換過去再移
 */
export function localAxes(srid: number, forward: Fn, inverse: Fn, plane: number): { forward: Fn; inverse: Fn } {
  if (srid === plane || (srid === 3828 && plane === 3826)) return { forward, inverse }
  return {
    forward: (p) => convertPlane(forward ? forward(p) : p, plane, srid) as Pt,
    inverse: (p) => {
      const q = convertPlane(p, srid, plane) as Pt
      return inverse ? inverse(q) : q
    },
  }
}

/** 平移 d（公尺；軸是 forward 換到的坐標系統，當地坐標系統是 UTM 時由 localAxes 接上）：對位過的先換過去再移、再換回平面坐標（分段仿射不是平移） */
export function translate(g: Geom, d: Pt, forward: Fn, inverse: Fn): Geom {
  return mapGeometry(g, (p) => {
    const q = forward ? forward(p) : p
    const r: Pt = [q[0] + d[0], q[1] + d[1]]
    return inverse ? inverse(r) : r
  }) as Geom
}

// ---------------------------------------------------------------- 封閉的線轉成面（只有 DXF、DGN；決策紀錄第 43 條使用者意見 2）

/** 線的頭尾差多遠（公尺；多段的取最大）；不是線、少於 3 個不同的頂點（圍不成面）回 null */
export function closeGap(g: Geom | null, forward: Fn = null): number | null {
  if (!g || (g.type !== 'LineString' && g.type !== 'MultiLineString')) return null
  const paths = g.type === 'LineString' ? [g.coordinates as Pt[]] : (g.coordinates as Pt[][])
  if (!paths.length) return null
  let gap = 0
  for (const c of paths) {
    const distinct = new Set(c.map((p) => `${p[0]},${p[1]}`)).size
    if (distinct < 3) return null
    const a = forward ? forward(c[0]) : c[0]
    const b = forward ? forward(c[c.length - 1]) : c[c.length - 1]
    gap = Math.max(gap, Math.hypot(a[0] - b[0], a[1] - b[1]))
  }
  return gap
}

/**
 * 線轉成面：頭尾在容許距離（公尺）內的才轉，尾巴換成頭那一點（補成同一點；剛好同一點的不動）。多段的每一段都要封閉，轉成多塊面。
 * 不封閉回 null
 */
export function lineToPolygon(g: Geom | null, tolM: number, forward: Fn = null): Geom | null {
  const gap = closeGap(g, forward)
  if (gap === null || gap > tolM || !g) return null
  const ring = (c: Pt[]): Pt[] => {
    const a = c[0]
    const b = c[c.length - 1]
    return a[0] === b[0] && a[1] === b[1] ? [...c] : [...c.slice(0, -1), a]
  }
  if (g.type === 'LineString') return { type: 'Polygon', coordinates: [ring(g.coordinates as Pt[])] }
  return { type: 'MultiPolygon', coordinates: (g.coordinates as Pt[][]).map((c) => [ring(c)]) }
}

/** DXF、DGN 讀進來的嗎（線轉面只給 CAD 檔：Shapefile、GeoJSON 的面本來就是面） */
export const isCadFile = (fileName: string) => /\.(dxf|dgn)$/i.test(fileName)
/** CAD 的圖層名稱放在哪個欄位（GDAL：DXF 是 Layer、DGN 是 Level） */
export const CAD_LAYER_FIELDS = ['Layer', 'Level']
