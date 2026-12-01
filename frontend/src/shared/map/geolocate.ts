// 瀏覽地圖時顯示 GPS 定位（開發期程第 10 項；使用者 2026-11-23，決策紀錄第 41 條）：
// 只有瀏覽頁；地圖左上縮放按鈕下面一個定位按鈕、一個跟隨切換（預設持續跟隨）；畫位置點與精度圓。
// 2026-11-24 使用者加：方位扇形（同 Google 地圖）、移動軌跡（圓點後面留最近幾個小圓點）。
// 網頁的定位 API（Geolocation）只給位置、精度、高度、速度、方向，拿不到衛星分布與訊號強弱（定位資訊面板使用者決定先不做）。
// 瀏覽器只在安全的網址（https、localhost）給定位：對外的 https 網址可以，NAS 的 http://…:8088 不行。
import type { Coordinate } from 'ol/coordinate'
import Feature from 'ol/Feature'
import type OlMap from 'ol/Map'
import Point from 'ol/geom/Point'
import { circular } from 'ol/geom/Polygon'
import VectorLayer from 'ol/layer/Vector'
import { fromLonLat } from 'ol/proj'
import { getDistance } from 'ol/sphere'
import VectorSource from 'ol/source/Vector'
import { Circle as CircleStyle, Fill, Icon, Stroke, Style } from 'ol/style'
import { t } from '@/shared/i18n'

export type GeoFix = { lon: number; lat: number; accuracy: number; at: number; heading: number | null; speed: number | null }
export type GeoState = 'off' | 'waiting' | 'on'
type LonLat = [number, number]

/** 精度圓：以公尺為半徑的大地圓（在 EPSG:3857 直接畫會依緯度變形），轉成地圖坐標 */
export function accuracyCircle(lon: number, lat: number, accuracy: number) {
  return circular([lon, lat], Math.max(accuracy, 0), 64).transform('EPSG:4326', 'EPSG:3857')
}

/** 定位失敗的說明（GeolocationPositionError 的 code：1 沒權限、2 拿不到、3 逾時） */
export function geoErrorText(code: number): string {
  if (code === 1) return t('browse.geo.denied')
  if (code === 3) return t('browse.geo.timeout')
  return t('browse.geo.unavailable')
}

/** 第一次定位時至少放大到這一級（看得出在哪一條街） */
export const FIRST_FIX_ZOOM = 17

// ---------------------------------------------------------------- 方位（扇形）
// 羅盤（手機的裝置方向）優先；拿不到時用 GPS 回報的行進方向（只有在移動才有）。

/** 裝置方向事件 → 羅盤方位（度，正北 0、順時針）；screenAngle＝螢幕轉了幾度（橫拿手機時 90／270）。
 *  iPhone：webkitCompassHeading（已是方位）；Android Chrome：deviceorientationabsolute 的 alpha（逆時針，要換成 360 − alpha）。
 *  不是絕對方向（只相對於開頁時的方向）的不算 */
export function compassFromEvent(e: { webkitCompassHeading?: number; alpha: number | null; absolute?: boolean }, screenAngle: number): number | null {
  let h: number | null = null
  if (typeof e.webkitCompassHeading === 'number' && Number.isFinite(e.webkitCompassHeading)) h = e.webkitCompassHeading
  else if (e.absolute && e.alpha !== null && Number.isFinite(e.alpha)) h = 360 - e.alpha
  if (h === null) return null
  return (((h + screenAngle) % 360) + 360) % 360
}

/** 羅盤多久沒有更新就不算數（毫秒） */
export const COMPASS_STALE_MS = 3000
/** GPS 的行進方向只在速度到這個值（公尺／秒，約慢走）以上才可信 */
export const GPS_HEADING_MIN_SPEED = 0.5

/** 扇形要指的方位：最近的羅盤優先，否則移動中的 GPS 行進方向，都沒有就不畫（null） */
export function pickHeading(o: { compass: number | null; compassAt: number; gpsHeading: number | null; speed: number | null; now: number }): number | null {
  if (o.compass !== null && o.now - o.compassAt <= COMPASS_STALE_MS) return o.compass
  if (o.gpsHeading !== null && Number.isFinite(o.gpsHeading) && (o.speed ?? 0) >= GPS_HEADING_MIN_SPEED) return o.gpsHeading
  return null
}

/** 羅盤抖動：沿最短的方向朝新值靠 k（359° → 1° 走 2°，不是倒轉 358°） */
export function smoothAngle(prev: number | null, next: number, k = 0.3): number {
  if (prev === null) return next
  const d = ((next - prev + 540) % 360) - 180
  return (prev + d * k + 360) % 360
}

/** iPhone（iOS 13 起）要使用者按下按鈕時另外允許「動作與方向」；要在按鈕的 click 裡同步呼叫 */
export function requestCompassPermission(): Promise<boolean> {
  const D = (typeof window !== 'undefined' ? (window as unknown as { DeviceOrientationEvent?: { requestPermission?: () => Promise<string> } }).DeviceOrientationEvent : undefined)
  if (D && typeof D.requestPermission === 'function') return D.requestPermission().then((r) => r === 'granted').catch(() => false)
  return Promise.resolve(true)
}

/** 開始聽羅盤：Android 用 deviceorientationabsolute，iPhone 用 deviceorientation（帶 webkitCompassHeading）；回傳停止的函式 */
export function listenCompass(cb: (deg: number) => void): () => void {
  if (typeof window === 'undefined') return () => {}
  const angle = () => screen.orientation?.angle ?? 0
  const h = (e: Event) => {
    const d = compassFromEvent(e as unknown as Parameters<typeof compassFromEvent>[0], angle())
    if (d !== null) cb(d)
  }
  const name = 'ondeviceorientationabsolute' in window ? 'deviceorientationabsolute' : 'deviceorientation'
  window.addEventListener(name, h)
  return () => window.removeEventListener(name, h)
}

// ---------------------------------------------------------------- 軌跡（圓點後面的小圓點）

/** 留幾個小圓點 */
export const TRAIL_MAX = 5
/** 移動超過幾公尺才留一個（站著不動時 GPS 也會飄，不要留一堆點） */
export const TRAIL_MIN_M = 3

/** 新位置進來：和上一個位置相距夠遠時，把上一個位置收進軌跡（最舊的在前，最多 TRAIL_MAX 個） */
export function pushTrail(trail: LonLat[], prev: LonLat | null, next: LonLat, minM = TRAIL_MIN_M, max = TRAIL_MAX): LonLat[] {
  if (!prev || getDistance(prev, next) < minM) return trail
  return [...trail, prev].slice(-max)
}

/** 兩次定位相隔超過這麼久（毫秒）…… */
export const TRAIL_GAP_MS = 10000
/** ……又離上一個位置超過這麼遠（公尺）：中間的路徑沒收到（關螢幕、進隧道），舊軌跡清掉、圓點直接跳過去（不從遠處滑過來）。
 *  使用者 2026-11-24 手機實測：關螢幕再打開後，舊的小圓點留在 70 公尺外，和現在的位置連不起來 */
export const TRAIL_JUMP_M = 20
export function trailBroken(prevAt: number, nextAt: number, prev: LonLat, next: LonLat): boolean {
  return nextAt - prevAt > TRAIL_GAP_MS && getDistance(prev, next) > TRAIL_JUMP_M
}

/** 畫面上小圓點的間隔（CSS 像素）。使用者 2026-11-24：放大時小圓點隔很遠，要畫面上間隔固定；
 *  關螢幕前實測的間隔換算約 10～19 px，取 14 */
export const TRAIL_PX = 14

/**
 * 要畫的小圓點（地圖坐標，最新的在前，最多 max 個）。
 * path：[目前位置, 最新記下的位置, …, 最舊的]（地圖坐標）；step：畫面上的間隔換成地圖單位（TRAIL_PX × 解析度）。
 * 記下的位置都畫；某一段在畫面上比間隔長（放大時）就補點（直線內插），走動時已經畫的點固定在地面上不跟著滑：
 * 1. 兩個記錄點之間（兩端都不動）：平均分成約 step 長的幾段（段數＝長度 ÷ step 四捨五入）。
 * 2. 最新的記錄點到目前位置（這一段會隨走動變長）：從記錄點那一端每隔 step 補一個，離目前位置至少 step（不藏在圓點下面），
 *    所以只在身後陸續長出新的。
 * 縮小時每段都比間隔短：不補也不刪，記下的位置照畫（使用者：縮小時不處理，等新的軌跡）。
 */
export function trailDots(path: Coordinate[], step: number, max = TRAIL_MAX): Coordinate[] {
  const out: Coordinate[] = []
  const interp = Number.isFinite(step) && step > 0
  const at = (a: Coordinate, b: Coordinate, q: number): Coordinate => [b[0] + (a[0] - b[0]) * q, b[1] + (a[1] - b[1]) * q]
  for (let i = 0; i + 1 < path.length && out.length < max; i++) {
    const [a, b] = [path[i], path[i + 1]]   // a 較新、b 較舊
    const len = Math.hypot(a[0] - b[0], a[1] - b[1])
    const mid: Coordinate[] = []
    if (interp && i === 0) {
      for (let k = 1; len - k * step >= step; k++) mid.push(at(a, b, (k * step) / len))
    } else if (interp) {
      const n = Math.round(len / step)
      for (let j = 1; j < n; j++) mid.push(at(a, b, j / n))
    }
    // 由新到舊：先是靠近 a 的補點，最後是記錄點 b
    out.push(...mid.reverse(), b)
  }
  return out.slice(0, max)
}

/** 圓點從舊位置滑到新位置花多少毫秒 */
export const MOVE_MS = 500
/** 平滑移動的進度（0～1）→ 位置：ease-out，前段快、後段慢 */
export function easeLonLat(from: LonLat, to: LonLat, p: number): LonLat {
  const q = 1 - (1 - Math.min(Math.max(p, 0), 1)) ** 3
  return [from[0] + (to[0] - from[0]) * q, from[1] + (to[1] - from[1]) * q]
}

// ---------------------------------------------------------------- 畫

const BLUE = '37, 99, 235'
const ACCURACY_STYLE = new Style({
  fill: new Fill({ color: `rgba(${BLUE}, 0.12)` }),
  stroke: new Stroke({ color: `rgba(${BLUE}, 0.55)`, width: 1 }),
  zIndex: 1,
})
const POINT_STYLE = new Style({
  image: new CircleStyle({ radius: 7, fill: new Fill({ color: `rgb(${BLUE})` }), stroke: new Stroke({ color: '#ffffff', width: 2.5 }) }),
  zIndex: 4,
})
/** 方位扇形：圓點往外 70° 的漸層扇形（同 Google 地圖）；圖示的中心就是圓點，往上（正北）畫，依方位旋轉 */
// 第一版 96px、中心不透明度 0.55，淺色建物上幾乎看不出來（2026-11-24 實測），加大加深
const CONE_SVG = `<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 128 128">
<defs><radialGradient id="g" cx="64" cy="64" r="60" gradientUnits="userSpaceOnUse">
<stop offset="0.1" stop-color="rgb(${BLUE})" stop-opacity="0.8"/><stop offset="0.55" stop-color="rgb(${BLUE})" stop-opacity="0.35"/>
<stop offset="1" stop-color="rgb(${BLUE})" stop-opacity="0"/></radialGradient></defs>
<path d="M64 64 L29.6 14.9 A60 60 0 0 1 98.4 14.9 Z" fill="url(#g)"/></svg>`
const CONE_ICON = new Icon({ src: `data:image/svg+xml;charset=utf-8,${encodeURIComponent(CONE_SVG)}`, anchor: [0.5, 0.5], rotateWithView: true })
/** 軌跡的小圓點：越舊越小、越淡（i＝0 最舊） */
export function trailStyle(i: number, n: number): Style {
  const k = n <= 1 ? 1 : i / (n - 1)
  return new Style({
    image: new CircleStyle({ radius: 2 + 2 * k, fill: new Fill({ color: `rgba(${BLUE}, ${(0.2 + 0.5 * k).toFixed(2)})` }) }),
    zIndex: 2,
  })
}

/**
 * 在地圖上追蹤目前位置：start() 開始（watchPosition，持續更新）、stop() 停止並拿掉圖層。
 * follow 為 true 時每次更新都把地圖移到位置上；第一次定位一定移過去（太小的縮放放大到 FIRST_FIX_ZOOM）。
 * 位置更新時圓點平滑移過去（MOVE_MS），舊位置收進軌跡；方位由 setCompass（羅盤）與 GPS 的行進方向決定。
 */
export function createGeoTracker(map: OlMap, opts: {
  geolocation?: Geolocation
  onState: (s: GeoState) => void
  onFix?: (f: GeoFix) => void
  onError: (message: string) => void
  /** 測試用：不做平滑移動（直接到新位置） */
  animate?: boolean
  /** 測試用：現在的時間（毫秒） */
  now?: () => number
  /** 測試用：頁面看不看得到（預設 document） */
  visibility?: Pick<Document, 'hidden' | 'addEventListener' | 'removeEventListener'>
}) {
  const geo = opts.geolocation ?? (typeof navigator !== 'undefined' ? navigator.geolocation : undefined)
  const vis = opts.visibility ?? (typeof document !== 'undefined' ? document : undefined)
  const now = opts.now ?? (() => Date.now())
  const animate = opts.animate ?? typeof requestAnimationFrame === 'function'
  const source = new VectorSource()
  const accuracyFeature = new Feature()
  accuracyFeature.setStyle(ACCURACY_STYLE)
  const pointFeature = new Feature()
  pointFeature.setStyle(POINT_STYLE)
  const coneFeature = new Feature()
  const layer = new VectorLayer({ source, zIndex: 101 })
  let watchId: number | null = null
  /** 按了定位、還沒按停止（頁面藏起來時 watchId 是 null，但仍算開著） */
  let running = false
  let follow = true
  let first = true
  let last: GeoFix | null = null
  /** 畫面上圓點現在的位置（平滑移動中是中間的位置） */
  let shown: LonLat | null = null
  let shownAccuracy = 0
  let trail: LonLat[] = []
  /** 畫小圓點的圖徵（重複使用，平滑移動時每一格都重排） */
  let trailPool: Feature[] = []
  /** 畫面上的小圓點（地圖坐標，最新的在前） */
  let dots: Coordinate[] = []
  const trailStyles = new Map<string, Style>()
  let added = false
  /** 縮放改變的監聽：停止時從同一個 view 拿掉 */
  let resOff: (() => void) | null = null
  let compass: number | null = null
  let compassAt = -Infinity
  let heading: number | null = null
  let frame = 0

  function draw(pos: LonLat, accuracy: number) {
    shown = pos
    shownAccuracy = accuracy
    const p = new Point(fromLonLat(pos))
    accuracyFeature.setGeometry(accuracyCircle(pos[0], pos[1], accuracy))
    pointFeature.setGeometry(p)
    coneFeature.setGeometry(heading === null ? undefined : p.clone())
    if (!added) {
      source.addFeatures([accuracyFeature, coneFeature, pointFeature])
      added = true
    }
    drawTrail()
  }

  /** 依目前位置、記下的軌跡與縮放重排小圓點（位置更新、平滑移動的每一格、縮放改變時） */
  function drawTrail() {
    const res = map.getView().getResolution()
    const path = shown && trail.length ? [fromLonLat(shown), ...[...trail].reverse().map((c) => fromLonLat(c))] : []
    dots = trailDots(path, res ? TRAIL_PX * res : Infinity)
    while (trailPool.length < dots.length) {
      const f = new Feature()
      trailPool.push(f)
      source.addFeature(f)
    }
    trailPool.forEach((f, i) => {
      if (i >= dots.length) return f.setGeometry(undefined)
      f.setGeometry(new Point(dots[i]))
      // trailStyle 的 i＝0 是最舊的
      const key = `${dots.length - 1 - i}/${dots.length}`
      let st = trailStyles.get(key)
      if (!st) trailStyles.set(key, (st = trailStyle(dots.length - 1 - i, dots.length)))
      f.setStyle(st)
    })
  }

  function updateHeading() {
    const h = pickHeading({ compass, compassAt, gpsHeading: last?.heading ?? null, speed: last?.speed ?? null, now: now() })
    heading = h
    if (h === null) {
      coneFeature.setGeometry(undefined)
      return
    }
    coneFeature.setStyle(new Style({ image: CONE_ICON, zIndex: 3 }))
    CONE_ICON.setRotation((h * Math.PI) / 180)
    if (shown) coneFeature.setGeometry(new Point(fromLonLat(shown)))
    coneFeature.changed()
  }

  /** 從畫面上現在的位置滑到新位置（slide＝false：直接跳過去） */
  function moveTo(to: LonLat, accuracy: number, slide = true) {
    if (frame) cancelAnimationFrame(frame)
    frame = 0
    const from = shown
    if (!animate || !from || !slide) return draw(to, accuracy)
    const a0 = shownAccuracy
    const start = performance.now()
    const step = () => {
      const p = Math.min((performance.now() - start) / MOVE_MS, 1)
      draw(easeLonLat(from, to, p), a0 + (accuracy - a0) * p)
      frame = p < 1 ? requestAnimationFrame(step) : 0
    }
    frame = requestAnimationFrame(step)
  }

  function center(isFirst: boolean) {
    if (!last) return
    const view = map.getView()
    const zoom = Math.max(view.getZoom() ?? 0, isFirst ? FIRST_FIX_ZOOM : 0)
    // 跟隨時地圖也用同樣的時間滑過去，圓點才會留在畫面中間
    view.animate({ center: fromLonLat([last.lon, last.lat]), zoom, duration: isFirst ? 400 : MOVE_MS })
  }

  function onPosition(p: GeolocationPosition) {
    const prevFix = last
    const c = p.coords
    last = {
      lon: c.longitude, lat: c.latitude, accuracy: c.accuracy, at: p.timestamp,
      heading: c.heading ?? null, speed: c.speed ?? null,
    }
    const next: LonLat = [last.lon, last.lat]
    const prev: LonLat | null = prevFix ? [prevFix.lon, prevFix.lat] : null
    const broken = !!prevFix && trailBroken(prevFix.at, last.at, prev!, next)
    // 小圓點在 moveTo 畫圓點時一起重排
    trail = broken ? [] : pushTrail(trail, prev, next)
    updateHeading()
    moveTo(next, last.accuracy, !broken)
    if (first || follow) center(first)
    first = false
    opts.onState('on')
    opts.onFix?.(last)
  }
  function onPositionError(e: GeolocationPositionError) {
    // 拿到過位置之後的暫時失敗（進隧道、室內）：保留最後的位置，不停止
    if (last && e.code !== 1) return
    api.stop()
    opts.onError(geoErrorText(e.code))
  }
  function watch() {
    if (watchId === null && geo) watchId = geo.watchPosition(onPosition, onPositionError, { enableHighAccuracy: true, maximumAge: 5000, timeout: 30000 })
  }
  function unwatch() {
    if (watchId !== null) geo?.clearWatch(watchId)
    watchId = null
  }
  // 頁面藏起來（關螢幕、切到別的 App）就停掉監看，回來時重新開一個。
  // 使用者 2026-11-24 手機（Android Chrome）實測：關螢幕再打開後，同一個監看幾十公尺才給一次位置（關之前約 4～7 公尺一次），重開才恢復
  function onVisibility() {
    if (!running || !vis) return
    if (vis.hidden) unwatch()
    else watch()
  }

  const api = {
    start() {
      if (running) return
      if (typeof window !== 'undefined' && window.isSecureContext === false) return opts.onError(t('browse.geo.insecure'))
      if (!geo) return opts.onError(t('browse.geo.unsupported'))
      running = true
      first = true
      last = null
      shown = null
      trail = []
      trailPool = []
      dots = []
      added = false
      map.addLayer(layer)
      // 縮放改變：畫面上的間隔換算成地圖單位就變了，重排
      const view = map.getView()
      const onRes = () => {
        if (shown) drawTrail()
      }
      view.on('change:resolution', onRes)
      resOff = () => view.un('change:resolution', onRes)
      opts.onState('waiting')
      vis?.addEventListener('visibilitychange', onVisibility)
      watch()
    },
    stop() {
      running = false
      vis?.removeEventListener('visibilitychange', onVisibility)
      unwatch()
      if (frame) cancelAnimationFrame(frame)
      frame = 0
      last = null
      shown = null
      trail = []
      trailPool = []
      dots = []
      added = false
      resOff?.()
      resOff = null
      compass = null
      compassAt = -Infinity
      heading = null
      source.clear()
      map.removeLayer(layer)
      opts.onState('off')
    },
    /** 跟隨：打開時馬上移回目前位置 */
    setFollow(on: boolean) {
      follow = on
      if (on) center(false)
    },
    /** 羅盤的方位（度）；抖動用 smoothAngle 收斂 */
    setCompass(deg: number) {
      compass = smoothAngle(compass, deg)
      compassAt = now()
      updateHeading()
    },
    get following() {
      return follow
    },
    get last() {
      return last
    },
    get heading() {
      return heading
    },
    get trail() {
      return trail
    },
    /** 畫面上的小圓點（地圖坐標，最新的在前） */
    get dots() {
      return dots
    },
  }
  return api
}
