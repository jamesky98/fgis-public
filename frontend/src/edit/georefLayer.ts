// 影像對位的 OpenLayers 部分（開發期程第 4 項 3b，決策紀錄第 35 條「前端組成」）：像素投影、把影像以轉換重投影到主地圖。
// 數學在 georef.ts；這裡只接 OpenLayers。
//
// 像素投影：坐標是像素平面 (欄, −列)，影像範圍 [0, −高, 寬, 0]（左邊的來源影像窗格直接用它顯示原圖）。
// 套到主地圖：替每一組轉換登記一個像素投影 ↔ EPSG:3857 的坐標轉換，ImageStatic 以這個投影宣告影像，
// OpenLayers 依畫面在三角網頂點上算轉換、把影像重投影到地圖（reprojectionErrorThreshold 預設 0.5 px）。
// 轉換一改就換一個投影代碼（OpenLayers 的投影登記是全域的，同一個代碼不能換轉換）。
import { t } from '@/shared/i18n'
import Projection from 'ol/proj/Projection'
import { addCoordinateTransforms, get as getProjection, getTransform, toLonLat } from 'ol/proj'
import ImageLayer from 'ol/layer/Image'
import ImageStatic from 'ol/source/ImageStatic'
import { ensureUtmProjection, localToMap, mapToLocal, planeSridFor } from '@/shared/map/localCoord'
import type { GeoTransform } from './refImage'
import type { Pt, Transform } from './georef'

/** 像素投影（單位像素、y 向上；範圍是整張影像） */
export function pixelProjection(code: string, width: number, height: number): Projection {
  return new Projection({ code, units: 'pixels', extent: [0, -height, width, 0] })
}

let seq = 0
/** 坐標轉換（OpenLayers 的型別允許 null；這幾個投影一定有登記，沒有就是程式錯了） */
function tf(from: string, to: string): (c: number[]) => number[] {
  const f = getTransform(from, to)
  if (!f) throw new Error(t('edit.georef.thereNoCoordinateTransformation', { from, to }))
  return (c) => f(c)
}

/** 轉換（像素平面 ↔ 平面坐標 srid）登記成新的像素投影 ↔ 3857；回傳投影 */
export function registerWarp(prefix: string, width: number, height: number, t: Pick<Transform, 'forward' | 'inverse'>, srid: number): Projection {
  const proj = pixelProjection(`georef:${prefix}:${++seq}`, width, height)
  addCoordinateTransforms(
    proj, getProjection('EPSG:3857')!,
    (c) => localToMap(t.forward([c[0], c[1]]), srid),
    (c) => {
      return t.inverse(mapToLocal(c, srid))
    },
  )
  return proj
}

/** 主地圖上對位後的影像（底圖之上、圖磚之下，同 3a 的參考影像） */
export function warpedLayer(url: string, width: number, height: number, proj: Projection, zIndex: number): ImageLayer<ImageStatic> {
  return new ImageLayer({ source: new ImageStatic({ url, imageExtent: [0, -height, width, 0], projection: proj, interpolate: true }), zIndex })
}

/** 影像四邊（每邊取 n 點）轉換後的 EPSG:3857 範圍 */
export function warpedExtent3857(forward: (p: Pt) => Pt, width: number, height: number, srid: number, n = 16): number[] {
  const pts: Pt[] = []
  for (let i = 0; i <= n; i++) {
    const s = i / n
    pts.push([s * width, 0], [s * width, -height], [0, -s * height], [width, -s * height])
  }
  const ms = pts.map((p) => localToMap(forward(p), srid))
  return [Math.min(...ms.map((p) => p[0])), Math.min(...ms.map((p) => p[1])), Math.max(...ms.map((p) => p[0])), Math.max(...ms.map((p) => p[1]))]
}

/**
 * 影像帶的坐標（GeoTIFF 內含或世界檔；可以有旋轉）當成一組轉換：像素平面 → 檔案的坐標系統 → 平面坐標 srid（planeSridOfFile）。
 * 「檔案坐標」這個方法、以及已有坐標的影像點不到 2 個控制點時用它
 */
export function fileTransform(gt: GeoTransform, epsg: number, srid: number): Pick<Transform, 'forward' | 'inverse'> | null {
  const src = `EPSG:${epsg}`
  ensureUtmProjection(epsg)
  ensureUtmProjection(srid)
  if (!getProjection(src)) return null
  const toT = tf(src, `EPSG:${srid}`)
  const fromT = tf(`EPSG:${srid}`, src)
  const det = gt[1] * gt[5] - gt[2] * gt[4]
  if (det === 0) return null
  return {
    forward: ([x, y]) => {
      const col = x
      const row = -y
      return toT([gt[0] + col * gt[1] + row * gt[2], gt[3] + col * gt[4] + row * gt[5]]) as Pt
    },
    inverse: (p) => {
      const [X, Y] = fromT(p)
      const dx = X - gt[0]
      const dy = Y - gt[3]
      const col = (gt[5] * dx - gt[2] * dy) / det
      const row = (-gt[4] * dx + gt[1] * dy) / det
      return [col, -row]
    },
  }
}

/**
 * 影像帶的坐標落在哪裡 → 平面坐標系統：TWD97、TWD67 的檔一律 3826（同向量檔讀入）；其他照四個角的範圍自動選
 * （臺灣 3826、其他 UTM、跨得太寬 3857）。檔案的坐標系統不認得回 null
 */
export function planeSridOfFile(gt: GeoTransform, epsg: number, width: number, height: number): number | null {
  if (epsg === 3826 || epsg === 3828) return 3826
  ensureUtmProjection(epsg)
  if (!getProjection(`EPSG:${epsg}`)) return null
  const to = tf(`EPSG:${epsg}`, 'EPSG:3857')
  const ps = [[0, 0], [width, 0], [width, height], [0, height]].map(([c, r]) => toLonLat(to([gt[0] + c * gt[1] + r * gt[2], gt[3] + c * gt[4] + r * gt[5]])))
  return planeSridFor([Math.min(...ps.map((p) => p[0])), Math.min(...ps.map((p) => p[1])), Math.max(...ps.map((p) => p[0])), Math.max(...ps.map((p) => p[1]))])
}
