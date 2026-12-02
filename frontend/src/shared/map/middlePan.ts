// 滑鼠中鍵拖曳平移地圖（瀏覽頁，使用者 2026-12-02）：拖曳時游標是手型（grabbing），放開恢復。
// OpenLayers 的 DragPan 只在按下那一刻判斷條件，之後的拖曳不再看按鍵，所以條件只要認中鍵。
// 瀏覽器在中鍵按下時會進入「自動捲動」模式（Windows 的 Chrome、Edge），地圖上要擋掉。
import type OlMap from 'ol/Map'
import DragPan from 'ol/interaction/DragPan'
import type MapBrowserEvent from 'ol/MapBrowserEvent'

/** 只認滑鼠中鍵（觸控、筆、左鍵、右鍵都不算） */
export function isMiddleButton(e: { pointerType?: string; button?: number }): boolean {
  return (e.pointerType === undefined || e.pointerType === 'mouse') && e.button === 1
}

/** 加上中鍵平移；回傳拿掉的函式 */
export function addMiddlePan(map: OlMap): () => void {
  const pan = new DragPan({ condition: (e: MapBrowserEvent) => isMiddleButton(e.originalEvent as PointerEvent) })
  map.addInteraction(pan)
  const el = map.getViewport() as HTMLElement
  let prev: string | null = null
  const down = (e: PointerEvent) => {
    if (!isMiddleButton(e)) return
    e.preventDefault()
    prev = el.style.cursor
    el.style.cursor = 'grabbing'
  }
  const up = (e: PointerEvent) => {
    if (prev === null || e.button !== 1) return
    el.style.cursor = prev
    prev = null
  }
  // 擋掉中鍵的自動捲動（mousedown 才擋得住）
  const noAutoScroll = (e: MouseEvent) => {
    if (e.button === 1) e.preventDefault()
  }
  el.addEventListener('pointerdown', down)
  el.addEventListener('mousedown', noAutoScroll)
  window.addEventListener('pointerup', up)
  return () => {
    map.removeInteraction(pan)
    el.removeEventListener('pointerdown', down)
    el.removeEventListener('mousedown', noAutoScroll)
    window.removeEventListener('pointerup', up)
  }
}
