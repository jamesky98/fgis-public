// 對位模式左邊來源窗格的兩顆按鈕（使用者 2026-11-22）：放大縮小按鈕下面加「縮放到全部範圍」與「旋轉 90°」。
// - 分隔條拖了、視窗改了大小都不自動縮放（使用者：視覺焦點不會跑掉，不用重新找回原本的中心），要看整張時按這顆。
// - 旋轉：來源影像（或 CAD 圖）上方不一定是正北，轉成和主地圖差不多的方向比較好認點。每按一次順時針 90°，四次回到原本；
//   只轉畫面，控制點的坐標不變（OpenLayers 的 view rotation，點擊、拖曳拿到的仍是原本的坐標）。結束對位再進來是 0°。
// 影像（GeorefSource.vue）與向量檔（GeorefVectorSource.vue）的來源窗格共用。
import { t } from '@/shared/i18n'
import Control from 'ol/control/Control'
import type OlMap from 'ol/Map'

const QUARTER = Math.PI / 2

/**
 * 下一個旋轉角（弧度）：順時針多 90°，轉滿一圈回到 0。先對齊到最近的 90° 倍數（不會累積誤差）。
 * OpenLayers 的 view rotation 正的是讓地圖內容順時針轉
 */
export function nextRotation(r: number): number {
  const q = ((Math.round(r / QUARTER) % 4) + 4) % 4
  return ((q + 1) % 4) * QUARTER
}

/** 畫面上的角度（0、90、180、270） */
export function rotationDeg(r: number): number {
  return (((Math.round((r * 180) / Math.PI)) % 360) + 360) % 360
}

const FIT_SVG = '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">'
  + '<path d="M2 6V2h4M10 2h4v4M14 10v4h-4M6 14H2v-4"/></svg>'
const ROTATE_SVG = '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">'
  + '<path d="M13.5 8a5.5 5.5 0 1 1-1.8-4.1"/><path d="M13.6 1.8v2.9h-2.9"/></svg>'

/**
 * 做兩顆按鈕（OpenLayers 的控制項，樣式同放大縮小）。fit：縮放到全部範圍（影像的四角、向量檔的資料外框）。
 * 回傳控制項；呼叫的人 map.addControl
 */
export function createPaneControls(fit: (map: OlMap) => void): Control {
  const el = document.createElement('div')
  el.className = 'ol-unselectable ol-control'
  // 放在放大縮小按鈕（左上角 0.5em，兩顆約 3.3em 高）的正下方
  el.style.top = '3.9em'
  el.style.left = '0.5em'
  const btnFit = document.createElement('button')
  btnFit.type = 'button'
  btnFit.title = t('edit.georef.zoomFullExtent')
  btnFit.setAttribute('aria-label', t('edit.georef.zoomFullExtent'))
  btnFit.dataset.testid = 'georef-src-fit'
  btnFit.innerHTML = FIT_SVG
  const btnRot = document.createElement('button')
  btnRot.type = 'button'
  btnRot.dataset.testid = 'georef-src-rotate'
  btnRot.innerHTML = ROTATE_SVG
  for (const b of [btnFit, btnRot]) { b.style.display = 'flex'; b.style.alignItems = 'center'; b.style.justifyContent = 'center' }
  el.append(btnFit, btnRot)
  const control = new Control({ element: el })
  const label = () => {
    const map = control.getMap()
    const deg = map ? rotationDeg(map.getView().getRotation()) : 0
    const tip = t('edit.georef.rotate90ClockwiseNowOnly', { deg })
    btnRot.title = tip
    btnRot.setAttribute('aria-label', tip)
    btnRot.dataset.deg = String(deg)
  }
  btnFit.addEventListener('click', () => { const map = control.getMap(); if (map) fit(map) })
  btnRot.addEventListener('click', () => {
    const map = control.getMap()
    if (!map) return
    const v = map.getView()
    // 以畫面中心為準轉，不跳到別處（中心點不變）
    v.animate({ rotation: nextRotation(v.getRotation()), duration: 200 }, () => label())
    label()
  })
  setTimeout(label, 0)
  return control
}
