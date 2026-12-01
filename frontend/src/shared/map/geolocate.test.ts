import { describe, expect, it } from 'vitest'
import type OlMap from 'ol/Map'
import { getDistance } from 'ol/sphere'
import { toLonLat } from 'ol/proj'
import {
  accuracyCircle, compassFromEvent, COMPASS_STALE_MS, createGeoTracker, easeLonLat, FIRST_FIX_ZOOM, geoErrorText, pickHeading, pushTrail, smoothAngle,
  TRAIL_GAP_MS, TRAIL_JUMP_M, TRAIL_MAX, TRAIL_PX, trailBroken, trailDots, trailStyle,
} from './geolocate'
import type CircleStyle from 'ol/style/Circle'

/** 假的定位來源：記下回呼，測試自己送位置或錯誤 */
function fakeGeo() {
  let ok: PositionCallback | null = null
  let fail: PositionErrorCallback | null = null
  let cleared = 0
  let watches = 0
  const geo = {
    watchPosition: (s: PositionCallback, e?: PositionErrorCallback | null) => { ok = s; fail = e ?? null; watches++; return 7 },
    clearWatch: () => { cleared++ },
    getCurrentPosition: () => {},
  } as unknown as Geolocation
  return {
    geo,
    fix: (lon: number, lat: number, accuracy = 10, more: { heading?: number | null; speed?: number | null; at?: number } = {}) =>
      ok!({ coords: { longitude: lon, latitude: lat, accuracy, heading: more.heading ?? null, speed: more.speed ?? null }, timestamp: more.at ?? 1 } as unknown as GeolocationPosition),
    error: (code: number) => fail!({ code } as GeolocationPositionError),
    get cleared() { return cleared },
    get watches() { return watches },
  }
}

/** 假的頁面可見狀態：測試自己切換 hidden 並送 visibilitychange */
function fakeVisibility() {
  const target = new EventTarget()
  const v = {
    hidden: false,
    addEventListener: target.addEventListener.bind(target),
    removeEventListener: target.removeEventListener.bind(target),
    set(hidden: boolean) {
      v.hidden = hidden
      target.dispatchEvent(new Event('visibilitychange'))
    },
  }
  return v
}

/** 假的地圖：只記下移動與圖層 */
function fakeMap(zoom = 12) {
  const moves: { center: number[]; zoom?: number; how: string }[] = []
  let layers = 0
  /** 解析度（地圖單位／像素）：沒給時不補小圓點 */
  let res: number | undefined
  const resListeners = new Set<() => void>()
  const view = {
    getZoom: () => zoom,
    getResolution: () => res,
    on: (_type: string, fn: () => void) => { resListeners.add(fn); return { target: view, type: 'change:resolution', listener: fn } },
    un: (_type: string, fn: () => void) => { resListeners.delete(fn) },
    animate: (o: { center: number[]; zoom: number }) => { moves.push({ center: o.center, zoom: o.zoom, how: 'animate' }); zoom = o.zoom },
    setCenter: (c: number[]) => moves.push({ center: c, how: 'set' }),
  }
  const map = { getView: () => view, addLayer: () => { layers++ }, removeLayer: () => { layers-- } } as unknown as OlMap
  return {
    map, moves,
    get layers() { return layers },
    get listeners() { return resListeners.size },
    /** 縮放：改解析度並送 change:resolution */
    setRes(r: number) { res = r; for (const fn of resListeners) fn() },
  }
}

describe('精度圓與錯誤訊息', () => {
  it('精度圓是以公尺為半徑的大地圓（在臺中、緯度 24 度也不變形）', () => {
    const ring = accuracyCircle(120.68, 24.14, 50).getCoordinates()[0]
    const d = ring.slice(0, 64).map((c) => getDistance([120.68, 24.14], toLonLat(c)))
    expect(Math.min(...d)).toBeGreaterThan(49.5)
    expect(Math.max(...d)).toBeLessThan(50.5)
  })
  it('沒權限、逾時、其他各有說明', () => {
    expect(new Set([geoErrorText(1), geoErrorText(2), geoErrorText(3)]).size).toBe(3)
  })
})

describe('追蹤目前位置', () => {
  it('第一次定位：移過去並放大到至少 17 級；之後跟隨時每次都移過去', () => {
    const g = fakeGeo()
    const m = fakeMap(12)
    const states: string[] = []
    const tr = createGeoTracker(m.map, { geolocation: g.geo, onState: (s) => states.push(s), onError: () => {} })
    tr.start()
    expect([states, m.layers]).toEqual([['waiting'], 1])
    g.fix(120.68, 24.14)
    expect(m.moves[0]).toMatchObject({ how: 'animate', zoom: FIRST_FIX_ZOOM })
    g.fix(120.69, 24.15)
    expect(m.moves).toHaveLength(2)
    expect(toLonLat(m.moves[1].center).map((x) => +x.toFixed(4))).toEqual([120.69, 24.15])
    expect(states.at(-1)).toBe('on')
  })

  it('已經放得比 17 級大就不縮小', () => {
    const g = fakeGeo()
    const m = fakeMap(19)
    createGeoTracker(m.map, { geolocation: g.geo, onState: () => {}, onError: () => {} }).start()
    g.fix(120.68, 24.14)
    expect(m.moves[0].zoom).toBe(19)
  })

  it('不跟隨時只更新位置點、地圖不動；打開跟隨馬上移回目前位置', () => {
    const g = fakeGeo()
    const m = fakeMap()
    const tr = createGeoTracker(m.map, { geolocation: g.geo, onState: () => {}, onError: () => {} })
    tr.start()
    g.fix(120.68, 24.14)
    tr.setFollow(false)
    g.fix(120.7, 24.16)
    expect(m.moves).toHaveLength(1)
    expect(tr.last).toMatchObject({ lon: 120.7, lat: 24.16 })
    tr.setFollow(true)
    expect(m.moves).toHaveLength(2)
    expect(toLonLat(m.moves[1].center).map((x) => +x.toFixed(4))).toEqual([120.7, 24.16])
  })

  it('還沒定位到就失敗：停止、拿掉圖層、說明原因；定位過後的暫時失敗保留最後的位置', () => {
    const g = fakeGeo()
    const m = fakeMap()
    const errors: string[] = []
    const states: string[] = []
    const tr = createGeoTracker(m.map, { geolocation: g.geo, onState: (s) => states.push(s), onError: (e) => errors.push(e) })
    tr.start()
    g.error(1)
    expect([errors.length, states.at(-1), m.layers, g.cleared]).toEqual([1, 'off', 0, 1])
    tr.start()
    g.fix(120.68, 24.14)
    g.error(2)   // 進隧道
    expect([errors.length, states.at(-1), m.layers]).toEqual([1, 'on', 1])
    tr.stop()
    expect([states.at(-1), m.layers, tr.last]).toEqual(['off', 0, null])
  })
})

describe('方位扇形（2026-11-24）', () => {
  it('羅盤：iPhone 用 webkitCompassHeading、Android 用絕對的 alpha（360 − alpha）；加上螢幕轉的角度、繞過 360；不是絕對方向不算', () => {
    expect(compassFromEvent({ webkitCompassHeading: 30, alpha: 10 }, 90)).toBe(120)
    expect(compassFromEvent({ alpha: 90, absolute: true }, 0)).toBe(270)
    expect(compassFromEvent({ webkitCompassHeading: 350, alpha: null }, 20)).toBe(10)
    expect(compassFromEvent({ alpha: 90, absolute: false }, 0)).toBeNull()
    expect(compassFromEvent({ alpha: null, absolute: true }, 0)).toBeNull()
  })
  it('取哪個方位：最近的羅盤 → 移動中的 GPS 行進方向 → 都沒有', () => {
    const base = { compass: 40, compassAt: 1000, gpsHeading: 200, speed: 1.2, now: 1000 }
    expect(pickHeading(base)).toBe(40)
    expect(pickHeading({ ...base, now: 1000 + COMPASS_STALE_MS + 1 })).toBe(200)
    expect(pickHeading({ ...base, compass: null, speed: 0.2 })).toBeNull()
    expect(pickHeading({ ...base, compass: null, gpsHeading: null })).toBeNull()
  })
  it('羅盤抖動往新值靠，走最短的方向（359 → 1 經過 0，不是倒轉）', () => {
    expect(smoothAngle(null, 90)).toBe(90)
    expect(smoothAngle(0, 100, 0.5)).toBe(50)
    const a = smoothAngle(359, 1, 0.5)
    expect(a).toBeCloseTo(0, 5)
  })
})

describe('移動軌跡（2026-11-24）', () => {
  it('移動 3 公尺以上才把上一個位置收進軌跡；最多 5 個，留最新的', () => {
    const p0: [number, number] = [120.68, 24.14]
    expect(pushTrail([], null, p0)).toEqual([])
    expect(pushTrail([], p0, [120.68001, 24.14])).toEqual([])        // 約 1 m：GPS 飄動
    expect(pushTrail([], p0, [120.6801, 24.14])).toEqual([p0])       // 約 10 m
    let tr: [number, number][] = []
    let prev: [number, number] = p0
    for (let i = 1; i <= 8; i++) {
      const next: [number, number] = [120.68 + i * 0.0001, 24.14]
      tr = pushTrail(tr, prev, next)
      prev = next
    }
    expect(tr).toHaveLength(TRAIL_MAX)
    expect(tr[0][0]).toBeCloseTo(120.6803, 6)   // 最舊的是第 3 個位置（前 3 個被擠掉）
    expect(tr[4][0]).toBeCloseTo(120.6807, 6)
  })
  it('小圓點越舊越小、越淡', () => {
    const r = [0, 1, 2, 3, 4].map((i) => (trailStyle(i, 5).getImage() as CircleStyle).getRadius())
    expect(r).toEqual([...r].sort((a, b) => a - b))
    expect(r[0]).toBeLessThan(r[4])
  })
  it('平滑移動：開始在舊位置、結束在新位置，中間先快後慢（一半時間已經走超過一半）', () => {
    const from: [number, number] = [0, 0]
    const to: [number, number] = [10, 20]
    expect(easeLonLat(from, to, 0)).toEqual([0, 0])
    expect(easeLonLat(from, to, 1)).toEqual([10, 20])
    expect(easeLonLat(from, to, 0.5)[0]).toBeGreaterThan(5)
  })
  it('追蹤：走動時留軌跡、站著飄動不留；羅盤給方位，羅盤過時改用移動中的 GPS 方向；停止全部清掉', () => {
    const g = fakeGeo()
    const m = fakeMap()
    let now = 0
    const tr = createGeoTracker(m.map, { geolocation: g.geo, onState: () => {}, onError: () => {}, animate: false, now: () => now })
    tr.start()
    g.fix(120.68, 24.14)
    g.fix(120.68001, 24.14)   // 飄 1 m
    expect(tr.trail).toHaveLength(0)
    g.fix(120.6801, 24.14)    // 走 10 m
    g.fix(120.6802, 24.14)
    expect(tr.trail).toHaveLength(2)
    expect(tr.heading).toBeNull()
    tr.setCompass(90)
    expect(tr.heading).toBe(90)
    now = COMPASS_STALE_MS + 1
    g.fix(120.6803, 24.14, 10, { heading: 85, speed: 1.4 })
    expect(tr.heading).toBe(85)
    tr.stop()
    expect([tr.trail.length, tr.heading]).toEqual([0, null])
  })

  it('中斷（相隔超過 10 秒又跳超過 20 公尺）：舊軌跡清掉；只有其中一項不算中斷', () => {
    const a: [number, number] = [120.68, 24.14]
    const far: [number, number] = [120.6807, 24.14]    // 約 71 m（使用者實測關螢幕後那一段）
    const near: [number, number] = [120.6801, 24.14]   // 約 10 m
    expect(TRAIL_JUMP_M).toBeLessThan(getDistance(a, far))
    expect(trailBroken(0, TRAIL_GAP_MS + 1, a, far)).toBe(true)
    expect(trailBroken(0, TRAIL_GAP_MS - 1, a, far)).toBe(false)    // 開車：一秒跳很遠是正常的
    expect(trailBroken(0, TRAIL_GAP_MS * 6, a, near)).toBe(false)   // 站著不動一陣子再走：軌跡還連得起來

    const g = fakeGeo()
    const tr = createGeoTracker(fakeMap().map, { geolocation: g.geo, onState: () => {}, onError: () => {}, animate: false })
    tr.start()
    for (let i = 0; i <= 4; i++) g.fix(120.68 + i * 0.0001, 24.14, 10, { at: i * 1000 })
    expect(tr.trail).toHaveLength(4)
    g.fix(120.6811, 24.14, 10, { at: 60000 })   // 關螢幕一分鐘、走了 70 m
    expect(tr.trail).toHaveLength(0)
    g.fix(120.6812, 24.14, 10, { at: 61000 })   // 接著走：從新位置重新留
    expect(tr.trail).toHaveLength(1)
    expect(tr.trail[0][0]).toBeCloseTo(120.6811, 6)
  })

  it('畫面上間隔固定：縮小（每段比間隔短）照畫記下的位置、不補不刪', () => {
    // 地圖坐標：目前位置在 (0,0)，記下的位置往南每 10 單位一個；間隔 14
    const path = [[0, 0], [0, -10], [0, -20], [0, -30]]
    expect(trailDots(path, 14)).toEqual([[0, -10], [0, -20], [0, -30]])
    expect(trailDots(path, Infinity)).toEqual([[0, -10], [0, -20], [0, -30]])   // 拿不到解析度
  })

  it('放大：最新一段從記錄點那一端每隔一個間隔補點，離目前位置至少一個間隔；走動時已畫的點不動', () => {
    const r = (d: number[][]) => d.map(([x, y]) => [+x.toFixed(6), +y.toFixed(6)])
    const d1 = r(trailDots([[0, 0], [0, -50]], 14))
    expect(d1).toEqual([[0, -22], [0, -36], [0, -50]])            // -8 離目前位置不到 14，不補
    const d2 = r(trailDots([[0, 10], [0, -50]], 14))              // 往北走了 10
    expect(d2).toEqual([[0, -8], [0, -22], [0, -36], [0, -50]])   // 原來的點都還在原處，身後多一個
    // 斜的一段：補的點在直線上、相隔 14
    const d3 = trailDots([[30, 40], [0, 0]], 14)
    expect(d3.map(([x, y]) => +Math.hypot(x, y).toFixed(6))).toEqual([28, 14, 0])
  })

  it('放大：兩個記錄點之間平均分段；最多 5 個、留最新的', () => {
    // 第二段長 50、間隔 14：分 4 段（每段 12.5）
    const d = trailDots([[0, 0], [0, -10], [0, -60]], 14).map(([x, y]) => [+x.toFixed(6), +y.toFixed(6)])
    expect(d).toEqual([[0, -10], [0, -22.5], [0, -35], [0, -47.5], [0, -60]])
    expect(trailDots([[0, 0], [0, -10], [0, -60], [0, -110]], 14)).toHaveLength(TRAIL_MAX)
    expect(trailDots([[0, 0], [0, -10], [0, -60], [0, -110]], 14)[0]).toEqual([0, -10])
  })

  it('追蹤：縮放改變就依畫面間隔重排小圓點；停止後不再理會縮放', () => {
    const g = fakeGeo()
    const m = fakeMap()
    const tr = createGeoTracker(m.map, { geolocation: g.geo, onState: () => {}, onError: () => {}, animate: false })
    tr.start()
    // 往北每步約 5 m（緯度 0.000045），走 3 步：記下 2 個位置（目前位置不算）
    for (let i = 0; i <= 3; i++) g.fix(120.68, 24.14 + i * 0.000045, 10, { at: i * 1000 })
    expect(tr.trail).toHaveLength(3)
    m.setRes(1)       // 縮小（1 地圖單位／像素：每步約 5.5 單位 < 14 px）：只有記下的位置
    expect(tr.dots).toHaveLength(3)
    m.setRes(0.1)     // 放大（每步約 55 px）：補點到 5 個，相鄰的畫面距離都在 14 px 上下
    expect(tr.dots).toHaveLength(TRAIL_MAX)
    const gaps = tr.dots.slice(1).map((c, i) => Math.hypot(c[0] - tr.dots[i][0], c[1] - tr.dots[i][1]) / 0.1)
    for (const gp of gaps) expect(Math.abs(gp - TRAIL_PX)).toBeLessThan(TRAIL_PX / 2)
    tr.stop()
    expect(m.listeners).toBe(0)
  })

  it('頁面藏起來就停掉監看、回來時重新開一個（關螢幕再打開）；停止後不再理會', () => {
    const g = fakeGeo()
    const v = fakeVisibility()
    const states: string[] = []
    const tr = createGeoTracker(fakeMap().map, { geolocation: g.geo, onState: (s) => states.push(s), onError: () => {}, animate: false, visibility: v })
    tr.start()
    g.fix(120.68, 24.14)
    expect([g.watches, g.cleared]).toEqual([1, 0])
    v.set(true)
    expect([g.watches, g.cleared, states.at(-1)]).toEqual([1, 1, 'on'])   // 還是開著，只是暫停
    v.set(false)
    expect([g.watches, g.cleared]).toEqual([2, 1])
    tr.stop()
    v.set(true)
    v.set(false)
    expect([g.watches, g.cleared]).toEqual([2, 2])
  })
})
