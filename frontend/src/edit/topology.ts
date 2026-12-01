// 相鄰圖徵的共端點（使用者決定：移動共端點時相鄰的一起變，可以關掉；可跨圖層，見 LINK_RULES）。
// 每筆圖徵的形狀各自存一份，相鄰兩筆的共端點只是「兩份形狀裡各有一個坐標在同一處」，而且匯入資料可能差一點點。
// 開始修改前，把相鄰圖徵上與這筆頂點相距 tol 內的頂點對齊成完全相同的坐標：
// OpenLayers 的 Modify 拖曳時，完全相同的頂點才會一起移動（不同圖層的圖徵放進同一個 Modify 也一樣）。
import { isGenericKind, parseGenericKind, type Kind } from '@/shared/edit/api'

export type Coord = number[]
type Nested = Coord | Nested[]

// 共端點連動的規則（跨圖層也可以：只看坐標，線的頂點與面的邊界一樣對齊）：0083 起所有編輯圖層都是通用編輯的種類，
// 同一個圖層一律連動，圖層之間看後台「圖層」分頁的設定（edit.options 的 layerLinks，0079；建物↔地標範圍 0083 起預設打開）。
// 原本「還沒改走通用編輯的圖層」的 LINK_RULES（前端、後端 edit.ts 各一份）只剩區塊之間，區塊改走通用編輯後拿掉。

/** 兩個編輯圖層之間共端點連動嗎：同一個圖層一律是；不同的看後台的設定（順序不拘；後端 generic.ts 的 layerLinked 同一份） */
export function layerLinked(links: readonly (readonly [string, string])[], a: string, b: string): boolean {
  return a === b || links.some(([x, y]) => (x === a && y === b) || (x === b && y === a))
}

/**
 * 實際連動的圖層：連動規則允許、而且吸附開著（snapOn：圖層清單上吸附開著、顯示中的圖層）。
 * 通用編輯（全面整合 U2；使用者 2026-11-03）：同一個圖層的線、面之間連動（例如村里界的面與面、面與未定界的線）；
 * 不同圖層要後台「圖層」分頁勾起來（layerLinks，0079，例如建物↔水系）。點不參與（同地標）。後端 generic.ts 再檢查一次
 */
export function linkKinds(kind: Kind, snapOn: readonly Kind[], layerLinks: readonly (readonly [string, string])[] = []): Kind[] {
  if (!isGenericKind(kind)) return []
  const { layer, dim } = parseGenericKind(kind)
  if (dim === 'point') return []
  return snapOn.filter((k) => isGenericKind(k) && parseGenericKind(k).dim !== 'point' && layerLinked(layerLinks, layer, parseGenericKind(k).layer))
}

const R = 6378137

/**
 * 實際公尺 → 地圖（EPSG:3857）的長度。3857 的長度是實際的 1/cos(緯度) 倍（臺中約 1.096 倍）；
 * 容許誤差是系統參數（公尺，0019 core.app_setting），在這裡依所在位置換算。y 是 3857 的北坐標
 */
export function metersToMap(m: number, y: number): number {
  const lat = 2 * Math.atan(Math.exp(y / R)) - Math.PI / 2
  return m / Math.cos(lat)
}

/** 吸附後的點與邊的距離在這以內就算「在邊上」（浮點誤差；3857 單位，約 1 µm） */
export const ON_EDGE_EPS = 1e-6

function isCoord(x: Nested): x is Coord {
  return typeof x[0] === 'number'
}

export function vertices(coords: Nested, out: Coord[] = []): Coord[] {
  if (isCoord(coords)) out.push(coords)
  else for (const c of coords) vertices(c, out)
  return out
}

/** 把 coords 裡與 anchors 任一點相距 tol 內的頂點換成那個 anchor（回傳新坐標與對齊的頂點數）；tol 由系統參數 edit.shared_vertex_m 換算 */
export function snapToAnchors<T extends Nested>(coords: T, anchors: Coord[], tol: number): { coords: T; count: number } {
  let count = 0
  const walk = (c: Nested): Nested => {
    if (isCoord(c)) {
      for (const a of anchors) {
        if (Math.abs(a[0] - c[0]) <= tol && Math.abs(a[1] - c[1]) <= tol && Math.hypot(a[0] - c[0], a[1] - c[1]) <= tol) {
          count++
          return [a[0], a[1]]
        }
      }
      return [c[0], c[1]]
    }
    return c.map(walk)
  }
  return { coords: walk(coords) as T, count }
}

/** 兩份坐標是否不同：頂點數不同（加了頂點）或任一頂點移動超過 tol（地圖單位；由系統參數 edit.geom_moved_m 換算） */
export function coordsChanged(a: Nested, b: Nested, tol: number): boolean {
  const va = vertices(a)
  const vb = vertices(b)
  if (va.length !== vb.length) return true
  return va.some((p, i) => Math.hypot(p[0] - vb[i][0], p[1] - vb[i][1]) > tol)
}

/** current 裡的頂點中，original 沒有的（新加的或移動過的；相距 eps 內算同一點） */
export function newVertices(current: Nested, original: Nested | null, eps = ON_EDGE_EPS): Coord[] {
  const old = original ? vertices(original) : []
  return vertices(current).filter((p) => !old.some((q) => Math.hypot(p[0] - q[0], p[1] - q[1]) <= eps))
}

function isPath(x: Nested): x is Coord[] {
  return Array.isArray(x[0]) && typeof (x[0] as Nested)[0] === 'number'
}

/**
 * 吸附到相鄰圖徵的邊上（不是端點）的點，在那條邊上加頂點（使用者決定：被吸附的邊要加插入點，共邊才完整）。
 * coords 是相鄰圖徵的坐標（線或面，可巢狀），points 是這次新加或移動過、吸附後的點。
 * 點與某一段的距離在 eps 內、且不與那一段的端點重合，就插在那一段中間；同一段有好幾點時依沿線順序插入。
 * 回傳新坐標（不改動傳入的）與加了幾個頂點
 */
export function insertOnEdges<T extends Nested>(coords: T, points: Coord[], eps = ON_EDGE_EPS): { coords: T; count: number } {
  let count = 0
  const onPath = (path: Coord[]): Coord[] => {
    const out: Coord[] = []
    for (let i = 0; i < path.length; i++) {
      const a = path[i]
      out.push([a[0], a[1]])
      const b = path[i + 1]
      if (!b) break
      const dx = b[0] - a[0]
      const dy = b[1] - a[1]
      const len2 = dx * dx + dy * dy
      if (len2 === 0) continue
      const hits: { t: number; p: Coord }[] = []
      for (const p of points) {
        const t = ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len2
        if (t <= 0 || t >= 1) continue
        const d = Math.hypot(a[0] + t * dx - p[0], a[1] + t * dy - p[1])
        if (d > eps) continue
        if (Math.hypot(p[0] - a[0], p[1] - a[1]) <= eps || Math.hypot(p[0] - b[0], p[1] - b[1]) <= eps) continue
        if (hits.some((h) => Math.hypot(h.p[0] - p[0], h.p[1] - p[1]) <= eps)) continue
        hits.push({ t, p })
      }
      hits.sort((x, y) => x.t - y.t)
      for (const h of hits) out.push([h.p[0], h.p[1]])
      count += hits.length
    }
    return out
  }
  const walk = (c: Nested): Nested => (isCoord(c) ? [c[0], c[1]] : isPath(c) ? onPath(c) : c.map(walk))
  return { coords: walk(coords) as T, count }
}

/**
 * 聚合端點（使用者要求，2026-10-11）：把 coords 裡離 base 在 r 以內的頂點都移到 base，再去掉因此相鄰重複的點。
 * 用途：數化時在很近的地方連點兩次造成的重複端點；或把這棟的角對齊到鄰棟的角。
 * 環（頭尾相同）去重後仍維持閉合；剩不到三個角（線剩不到兩點）時 tooFew＝true，呼叫端要拒絕（形狀會壞掉）。
 */
export function mergeVertices<T extends Nested>(coords: T, base: Coord, r: number): { coords: T; moved: number; removed: number; tooFew: boolean } {
  let moved = 0
  let removed = 0
  let tooFew = false
  const same = (a: Coord, b: Coord) => a[0] === b[0] && a[1] === b[1]
  const onPath = (path: Coord[]): Coord[] => {
    const ring = path.length >= 4 && same(path[0], path[path.length - 1])
    const open = ring ? path.slice(0, -1) : path
    const snapped = open.map((p) => {
      if (Math.hypot(p[0] - base[0], p[1] - base[1]) > r) return [p[0], p[1]]
      if (!same(p, base)) moved++
      return [base[0], base[1]]
    })
    const out: Coord[] = []
    for (const p of snapped) {
      if (out.length && same(out[out.length - 1], p)) removed++
      else out.push(p)
    }
    if (ring && out.length > 1 && same(out[0], out[out.length - 1])) {
      out.pop()
      removed++
    }
    if (ring ? out.length < 3 : out.length < 2) tooFew = true
    return ring ? [...out, [out[0][0], out[0][1]]] : out
  }
  const walk = (c: Nested): Nested => (isCoord(c) ? [c[0], c[1]] : isPath(c) ? onPath(c) : c.map(walk))
  return { coords: walk(coords) as T, moved, removed, tooFew }
}

/**
 * 聚合的基準點：點擊位置 tol 以內的頂點。
 * 1. 鄰棟（others，要給資料庫裡原本的坐標，不是開始修改時對齊過的）的頂點優先：鄰棟是沒在改的參考，聚到它就不必移動鄰棟，
 *    存檔後兩棟在資料庫裡也真的是同一點。鄰棟之間，出現在越多筆的（已經是共點）優先，一樣多時取離點擊最近的。
 * 2. 附近沒有鄰棟頂點，才用選取圖徵（mine）自己離點擊最近的頂點。
 */
export function pickMergeBase(at: Coord, mine: Coord[], others: Coord[][], tol: number): Coord | null {
  const key = (p: Coord) => `${p[0]},${p[1]}`
  const shareCount = new Map<string, number>()
  for (const set of others) for (const k of new Set(set.map(key))) shareCount.set(k, (shareCount.get(k) ?? 0) + 1)
  let best: { p: Coord; n: number; d: number } | null = null
  for (const set of others) {
    for (const p of set) {
      const d = Math.hypot(p[0] - at[0], p[1] - at[1])
      if (d > tol) continue
      const n = shareCount.get(key(p)) ?? 1
      if (!best || n > best.n || (n === best.n && d < best.d)) best = { p, n, d }
    }
  }
  if (!best) {
    for (const p of mine) {
      const d = Math.hypot(p[0] - at[0], p[1] - at[1])
      if (d <= tol && (!best || d < best.d)) best = { p, n: 0, d }
    }
  }
  return best ? [best.p[0], best.p[1]] : null
}

/** 離 at 最近的線段（線或面的所有邊）；沒有就回 null */
export function closestSegment(coords: Nested, at: Coord): { a: Coord; b: Coord; d: number } | null {
  let best: { a: Coord; b: Coord; d: number } | null = null
  const visit = (c: Nested) => {
    if (isCoord(c)) return
    if (isPath(c)) {
      for (let i = 0; i + 1 < c.length; i++) {
        const a = c[i]
        const b = c[i + 1]
        const dx = b[0] - a[0]
        const dy = b[1] - a[1]
        const len2 = dx * dx + dy * dy
        const t = len2 === 0 ? 0 : Math.max(0, Math.min(1, ((at[0] - a[0]) * dx + (at[1] - a[1]) * dy) / len2))
        const d = Math.hypot(a[0] + t * dx - at[0], a[1] + t * dy - at[1])
        if (!best || d < best.d) best = { a, b, d }
      }
      return
    }
    for (const x of c) visit(x)
  }
  visit(coords)
  return best
}

/** 延長邊：通過 a、b 的直線，往兩端各延長 len（地圖單位）；a、b 重合時回 null */
export function extendSegment(a: Coord, b: Coord, len: number): [Coord, Coord] | null {
  const dx = b[0] - a[0]
  const dy = b[1] - a[1]
  const l = Math.hypot(dx, dy)
  if (l === 0) return null
  const ux = dx / l
  const uy = dy / l
  return [[a[0] - ux * len, a[1] - uy * len], [b[0] + ux * len, b[1] + uy * len]]
}

/**
 * 去掉相鄰重複（坐標完全相同）的頂點；環維持閉合。
 * 用途：畫建物時沿邊描繪（trace）的起點，點擊與描繪起點是同一個坐標，會連續出現兩次（2026-10-11 實測）
 */
export function dropRepeatedVertices<T extends Nested>(coords: T): { coords: T; removed: number } {
  let removed = 0
  const same = (a: Coord, b: Coord) => a[0] === b[0] && a[1] === b[1]
  const onPath = (path: Coord[]): Coord[] => {
    const ring = path.length >= 4 && same(path[0], path[path.length - 1])
    const open = ring ? path.slice(0, -1) : path
    const out: Coord[] = []
    for (const p of open) {
      if (out.length && same(out[out.length - 1], p)) removed++
      else out.push([p[0], p[1]])
    }
    if (ring && out.length > 1 && same(out[0], out[out.length - 1])) {
      out.pop()
      removed++
    }
    return ring ? [...out, [out[0][0], out[0][1]]] : out
  }
  const walk = (c: Nested): Nested => (isCoord(c) ? [c[0], c[1]] : isPath(c) ? onPath(c) : c.map(walk))
  return { coords: walk(coords) as T, removed }
}

/**
 * 垂足（使用者要求，2026-10-11）：從 p 到線段 a–b 所在直線的垂足；t 是垂足在線段上的位置（0＝a、1＝b）。a、b 重合時 null
 */
export function perpendicularFoot(p: Coord, a: Coord, b: Coord): { foot: Coord; t: number } | null {
  const dx = b[0] - a[0]
  const dy = b[1] - a[1]
  const len2 = dx * dx + dy * dy
  if (len2 === 0) return null
  const t = ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len2
  return { foot: [a[0] + t * dx, a[1] + t * dy], t }
}

/**
 * 吸附到垂足：畫線時從上一個頂點 from 往游標 cursor 畫，游標附近（tol 內）若有某條邊上的垂足（落在那條邊上），吸到最近的那一個。
 * segments：游標附近的邊。from 本身就在那條邊上（垂足＝from）時不算（避免吸回起點）
 */
export function pickPerpendicular(from: Coord, cursor: Coord, segments: [Coord, Coord][], tol: number): Coord | null {
  let best: { foot: Coord; d: number } | null = null
  for (const [a, b] of segments) {
    const r = perpendicularFoot(from, a, b)
    if (!r || r.t < 0 || r.t > 1) continue
    if (Math.hypot(r.foot[0] - from[0], r.foot[1] - from[1]) <= tol) continue
    const d = Math.hypot(r.foot[0] - cursor[0], r.foot[1] - cursor[1])
    if (d <= tol && (!best || d < best.d)) best = { foot: r.foot, d }
  }
  return best ? best.foot : null
}
