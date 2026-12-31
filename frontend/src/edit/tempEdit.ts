// 臨時圖層的幾何編輯（開發期程第 11 項 V2；決策紀錄第 43 條「V2 幾何編輯的設計」「介面」）。
// 右側邊欄「編輯對象」選了某個臨時圖層時，地圖上的編輯都對它：改形狀、＋點／線／面、移動與複製（先點基準點、再點目的點，照 AutoCAD）、
// 拆開、合併、反轉方向、線轉面（只有 DXF、DGN）、刪除。一次只改一個臨時圖層；改完換回平面坐標存進工作資料（Work，跟屬性同一條復原）。
// 吸附照圖層清單的［吸附］（正在改的這一層自己那一列也是），細項（距離、交邊設點、垂足、共邊追蹤）跟系統圖徵同一份（App.vue 給）。
// OpenLayers 物件不放進響應式（CLAUDE.md 第七節）；畫面只看 state。
import { reactive, watch } from 'vue'
import type OlMap from 'ol/Map'
import OlFeature from 'ol/Feature'
import type Feature from 'ol/Feature'
import type { Geometry as OlGeometry } from 'ol/geom'
import Point from 'ol/geom/Point'
import LineString from 'ol/geom/LineString'
import Collection from 'ol/Collection'
import VectorLayer from 'ol/layer/Vector'
import VectorSource from 'ol/source/Vector'
import { Draw, Interaction, Modify } from 'ol/interaction'
import { altKeyOnly, primaryAction, singleClick } from 'ol/events/condition'
import type MapBrowserEvent from 'ol/MapBrowserEvent'
import { Circle, Fill, RegularShape, Stroke, Style } from 'ol/style'
import type { FeatureLike } from 'ol/Feature'
import { t } from '@/shared/i18n'
import { activeSridAtMap, convertPlane, localToMap, mapToLocal, planeSridAtMap, sridName } from '@/shared/map/localCoord'
import type { AttrCtl } from './attrCtl'
import type { Pt } from './georef'
import { mapGeometry } from './georefVector'
import { grabsTarget } from './modifyGuard'
import { parseDynInput } from './dynInput'
import { insertOnEdges, newVertices, ON_EDGE_EPS, type Coord } from './topology'
import {
  localAxes,
  anchorsOf, CAD_LAYER_FIELDS, closeGap, coversGeom, familyOfGeom, isCadFile, lineToPolygon, mapToPlane, mergeGeoms, planeToMap, reverseLine, sizeOf,
  splitGeom, translate, type Anchors, type Family,
} from './tempGeom'
import type { TempLayer } from './vectorImport'
import type { Geom, Row, Work } from './vectorWork'

export type TempTool = 'reshape' | 'point' | 'line' | 'area' | 'move' | 'copy'
type Nested = Coord[] | Coord[][] | Coord[][][]
type Shaped = OlGeometry & { getCoordinates(): Nested; setCoordinates(c: Nested): void }
const MODIFY_PX = 10

/**
 * 地圖照工作資料重畫這幾列（改到的、新增的、刪除的、復原的）。既有的圖徵只換幾何（改形狀中的 Modify 跟著更新索引），
 * 沒有的加上去，刪除的、已經不存在的（復原了新增）拿掉。rows＝'all'：整個圖層（開始編輯時統一用同一套換算）
 */
export function syncTempRows(tl: TempLayer, w: Work, rows: number[] | 'all') {
  if (!tl.located) return
  const src = tl.source
  const byRow = new Map<number, Feature<OlGeometry>>()
  for (const f of src.getFeatures()) byRow.set(f.get('__row') as number, f as Feature<OlGeometry>)
  const list = rows === 'all' ? [...new Set([...byRow.keys(), ...w.rows.map((_, i) => i)])] : rows
  const add: Feature<OlGeometry>[] = []
  for (const r of list) {
    const f = byRow.get(r)
    const g = r < w.count && !w.isDeleted(r) ? w.geom(r) : null
    if (!g) {
      if (f) src.removeFeature(f)
      continue
    }
    const og = planeToMap(g, tl.forward, tl.srid)
    if (f) f.setGeometry(og)
    else {
      const nf = new OlFeature(og)
      nf.set('__row', r, true)
      add.push(nf)
    }
  }
  if (add.length) src.addFeatures(add)
}

export type TempEditDeps = {
  map: () => OlMap | undefined
  temp: (id: string) => TempLayer | undefined
  ctl: AttrCtl
  /** 吸附開始、結束（App 的 Snap 與垂足；要排在工具之後加入才有效） */
  snapsOn: () => void
  snapsOff: () => void
  /** 沿邊描繪的對象（App 照吸附開著的圖層算） */
  traceSource: VectorSource
  rebuildTrace: () => void
  /** 畫線中的那一筆（垂足吸附要知道上一點） */
  setSketch: (f: Feature<OlGeometry> | null) => void
  /** 畫完那一下：擋掉接著的單擊與雙擊縮放 */
  afterDraw: () => void
  notice: (text: string, error?: boolean) => void
  prefs: () => { traceEdges: boolean; insertOnEdge: boolean }
  /** 共端點容許距離（公尺）：線轉面的封閉判定 */
  closeTol: () => number
}

export type ClosedLine = { row: number; layer: string; area: number }
export type OpenLine = { row: number; gap: number }

// ---------------------------------------------------------------- 地圖上的提示（基準點、預覽、共用頂點、線的方向）
const PREVIEW_STROKE = new Stroke({ color: '#1d4ed8', width: 2, lineDash: [6, 4] })
const STYLES: Record<string, Style> = {
  preview: new Style({ stroke: PREVIEW_STROKE, fill: new Fill({ color: 'rgba(29,78,216,0.10)' }), image: new Circle({ radius: 5, fill: new Fill({ color: '#1d4ed8' }) }) }),
  base: new Style({ image: new RegularShape({ points: 4, radius: 8, angle: Math.PI / 4, stroke: new Stroke({ color: '#16a34a', width: 2.5 }), fill: new Fill({ color: 'rgba(255,255,255,0.6)' }) }) }),
  rubber: new Style({ stroke: new Stroke({ color: '#1d4ed8', width: 1.5 }) }),
  shared: new Style({ image: new Circle({ radius: 7, stroke: new Stroke({ color: '#1d4ed8', width: 2 }), fill: new Fill({ color: 'rgba(29,78,216,0.12)' }) }) }),
  hl: new Style({ stroke: new Stroke({ color: '#ea580c', width: 5 }), fill: new Fill({ color: 'rgba(234,88,12,0.15)' }), image: new Circle({ radius: 7, fill: new Fill({ color: '#ea580c' }) }) }),
}
const START = new Style({ image: new Circle({ radius: 5, fill: new Fill({ color: '#ffffff' }), stroke: new Stroke({ color: '#0c4a6e', width: 2 }) }) })
const END = new Style({ image: new Circle({ radius: 5, fill: new Fill({ color: '#0c4a6e' }) }) })
/** 線的方向：起點白點、終點實心，每段夠長的中間畫一個箭頭 */
function directionStyles(f: FeatureLike, resolution: number): Style[] {
  const g = f.getGeometry() as unknown as Shaped | undefined
  if (!g) return []
  const paths = (g.getType() === 'LineString' ? [g.getCoordinates()] : g.getCoordinates()) as Coord[][]
  const out: Style[] = []
  for (const c of paths) {
    if (c.length < 2) continue
    out.push(new Style({ geometry: new Point(c[0]), image: START.getImage()! }), new Style({ geometry: new Point(c[c.length - 1]), image: END.getImage()! }))
    for (let i = 1; i < c.length; i++) {
      const [x0, y0] = c[i - 1]
      const [x1, y1] = c[i]
      if (Math.hypot(x1 - x0, y1 - y0) / resolution < 36) continue
      out.push(new Style({
        geometry: new Point([(x0 + x1) / 2, (y0 + y1) / 2]),
        image: new RegularShape({ points: 3, radius: 6, rotation: Math.PI / 2 - Math.atan2(y1 - y0, x1 - x0), fill: new Fill({ color: '#0c4a6e' }), stroke: new Stroke({ color: '#ffffff', width: 1 }) }),
      }))
    }
  }
  return out
}

/** 點兩下：基準點、目的點（吸附由排在後面的 Snap 先改好 evt.coordinate） */
class PickPoints extends Interaction {
  constructor(o: { move: (c: Coord, px: number[]) => void; click: (c: Coord) => void }) {
    super({
      handleEvent: (e: MapBrowserEvent) => {
        if (e.type === 'pointermove') o.move(e.coordinate, e.pixel)
        else if (e.type === 'click') {
          o.click(e.coordinate)
          return false
        } else if (e.type === 'dblclick') return false
        return true
      },
    })
  }
}

export function createTempEdit(d: TempEditDeps) {
  const state = reactive({
    /** 編輯對象：臨時圖層 id（null＝系統圖徵） */
    target: null as string | null,
    tool: null as TempTool | null,
    /** 共用頂點一起動（這個圖層的［吸附］也要開著） */
    share: true,
    /** 改形狀中一起動的相鄰圖徵筆數 */
    neighbours: 0,
    /** 移動、複製：已經點了基準點（當地坐標系統的文字） */
    base: null as string | null,
    /** 複製：這次放了幾份 */
    placed: 0,
    /** 直接輸入位移（公尺） */
    /** 游標旁的輸入框：打的字、錯誤、位置（地圖上的像素）、游標在地圖上了沒 */
    dyn: { text: '', error: '', x: 0, y: 0, shown: false },
    /** 地圖上的選取、內容變了（畫面重算按鈕能不能按） */
    tick: 0,
  })

  const overlaySource = new VectorSource()
  const overlay = new VectorLayer({
    source: overlaySource,
    zIndex: 72,
    style: (f, res) => (f.get('k') === 'dir' ? directionStyles(f, res) : STYLES[f.get('k') as string]),
  })
  let attached: OlMap | null = null

  const tl = () => (state.target ? d.temp(state.target) : undefined)
  const work = () => (state.target ? d.ctl.workOf(state.target) : null)
  /** 選到而且還在的列（照列號排） */
  function liveSelected(): number[] {
    const l = tl()
    const w = work()
    if (!l || !w) return []
    return [...l.selected].filter((r) => r < w.count && !w.isDeleted(r)).sort((a, b) => a - b)
  }
  function featuresOf(rows: number[]): Feature<OlGeometry>[] {
    const l = tl()
    if (!l) return []
    const want = new Set(rows)
    return l.source.getFeatures().filter((f) => want.has(f.get('__row') as number)) as Feature<OlGeometry>[]
  }
  let anchorCache: { id: string; version: number; a: Anchors } | null = null
  function anchors(): Anchors {
    const w = work()!
    if (anchorCache && anchorCache.id === state.target && anchorCache.version === w.version) return anchorCache.a
    const a = anchorsOf(w.liveRows().map((r) => w.geom(r)))
    anchorCache = { id: state.target!, version: w.version, a }
    return a
  }
  /** 正在編輯的圖層的平面坐標系統（對位過的是對位的目標） */
  const planeSrid = () => tl()?.srid ?? 3826
  const toPlane = (og: OlGeometry) => mapToPlane(og, tl()?.inverse ?? null, planeSrid(), anchors())
  const snapPlane = (g: Geom) => {
    const a = anchors()
    return mapGeometry(g, (p) => a.find(p) ?? p) as Geom
  }

  // ---------------------------------------------------------------- 開始、結束編輯某個臨時圖層
  function begin(id: string): boolean {
    if (state.target === id) return true
    const l = d.temp(id)
    const m = d.map()
    if (!l || !m) return false
    if (!l.located) {
      d.notice(t('edit.temp.notLocated', { title: l.title }), true)
      return false
    }
    end()
    const w = d.ctl.workOf(id)
    if (!w) return false
    state.target = id
    d.ctl.open(id)
    // 原本的圖徵是後端轉的經緯度；開始改時全部照平面坐標用同一套換算重畫，共用的頂點在地圖上才會完全相同
    syncTempRows(l, w, 'all')
    if (attached !== m) {
      attached?.removeLayer(overlay)
      m.addLayer(overlay)
      attached = m
    }
    refresh()
    d.notice(t('edit.temp.begin', { title: l.title }))
    return true
  }
  function end() {
    stopTool()
    state.target = null
    overlaySource.clear()
    state.tick++
  }

  // ---------------------------------------------------------------- 提示圖層
  let movingPreview: Feature<OlGeometry>[] = []
  function refresh() {
    overlaySource.clear()
    const l = tl()
    if (!l) return
    // 選到的線：畫方向
    for (const f of featuresOf(liveSelected())) {
      const g = f.getGeometry()
      if (g && (g.getType() === 'LineString' || g.getType() === 'MultiLineString')) {
        const x = new OlFeature(g.clone())
        x.set('k', 'dir')
        overlaySource.addFeature(x)
      }
    }
    if (state.tool === 'reshape') for (const p of sharedPoints) addMark('shared', new Point(p))
    if (baseAt) addMark('base', new Point(baseAt))
    for (const f of movingPreview) overlaySource.addFeature(f)
    if (hlRow !== null) for (const f of featuresOf([hlRow])) addMark('hl', f.getGeometry()!.clone())
    state.tick++
  }
  /** 對話窗滑過一列：地圖上亮顯那一筆（null＝取消） */
  let hlRow: number | null = null
  function highlight(row: number | null) {
    if (row === hlRow) return
    hlRow = row
    refresh()
  }
  /** 封閉判定的容許距離（說明用） */
  const closeTolText = () => `${Math.round(d.closeTol() * 1000) / 1000} m`
  function addMark(k: string, g: OlGeometry) {
    const f = new OlFeature(g)
    f.set('k', k)
    overlaySource.addFeature(f)
  }

  // ---------------------------------------------------------------- 工具
  let modify: Modify | null = null
  let draw: Draw | null = null
  let pick: PickPoints | null = null
  let neighbourGeoms: OlGeometry[] = []
  let selectedGeoms: OlGeometry[] = []
  let sharedPoints: Coord[] = []
  let originals = new Map<Feature<OlGeometry>, Nested | null>()
  let selKey = ''
  let baseAt: Coord | null = null
  /** 打字輸入的基準點（換成圖層的平面坐標系統；當地坐標系統就是它時是原值；不從地圖坐標換回來） */
  let baseTyped: Pt | null = null
  /** 游標最後在地圖上的位置（直接距離輸入的方向） */
  let cursorAt: Coord | null = null
  let copies: number[] = []
  let ctxOff: (() => void) | null = null

  function stopTool() {
    const m = d.map()
    for (const i of [modify, draw, pick]) if (i) m?.removeInteraction(i)
    if (modify || draw || pick) d.snapsOff()
    modify = draw = pick = null
    ctxOff?.()
    ctxOff = null
    const wasCopy = state.tool === 'copy'
    state.tool = null
    state.base = null
    state.neighbours = 0
    baseAt = null
    baseTyped = null
    cursorAt = null
    state.dyn = { text: '', error: '', x: 0, y: 0, shown: false }
    movingPreview = []
    sharedPoints = []
    neighbourGeoms = []
    selectedGeoms = []
    originals = new Map()
    d.setSketch(null)
    // 複製結束：選取換成剛放的複本
    if (wasCopy && copies.length && state.target) d.ctl.select(state.target, copies, 'set', true)
    copies = []
    refresh()
  }
  /** Esc：結束目前的工具（回 true＝有在用） */
  function cancel(): boolean {
    if (!state.tool) return false
    const tool = state.tool
    const placed = state.placed
    stopTool()
    d.notice(tool === 'copy' && placed ? t('edit.temp.copyDone', { n: placed }) : t('edit.temp.toolEnded'))
    return true
  }
  const busy = () => !!state.tool

  /** 交邊設點：這次改的頂點落在同一個圖層別筆的邊上時，在那條邊加頂點（只加在這個圖層；決策紀錄第 43 條使用者意見 4） */
  function edgeInserts(items: { og: OlGeometry; orig: Nested | null; skip?: Feature<OlGeometry> }[], exclude: Set<number>): { row: number; geom: Geom }[] {
    const l = tl()
    if (!l || !d.prefs().insertOnEdge) return []
    const out = new Map<Feature<OlGeometry>, Nested>()
    for (const it of items) {
      const type = it.og.getType()
      if (type === 'Point' || type === 'MultiPoint') continue
      for (const p of newVertices((it.og as Shaped).getCoordinates(), it.orig)) {
        const box = [p[0] - ON_EDGE_EPS, p[1] - ON_EDGE_EPS, p[0] + ON_EDGE_EPS, p[1] + ON_EDGE_EPS]
        l.source.forEachFeatureInExtent(box, (o) => {
          const f = o as Feature<OlGeometry>
          const row = f.get('__row') as number
          if (f === it.skip || exclude.has(row)) return
          const og = f.getGeometry() as Shaped | undefined
          const ot = og?.getType()
          if (!og || ot === 'Point' || ot === 'MultiPoint') return
          const r = insertOnEdges(out.get(f) ?? og.getCoordinates(), [p])
          if (r.count) out.set(f, r.coords)
        })
      }
    }
    return [...out].map(([f, coords]) => {
      const g = (f.getGeometry() as Shaped).clone() as Shaped
      g.setCoordinates(coords)
      return { row: f.get('__row') as number, geom: toPlane(g) }
    })
  }

  // ---- 改形狀
  function startReshape() {
    const l = tl()
    const m = d.map()
    if (!l || !m) return
    stopTool()
    const rows = liveSelected()
    const sel = featuresOf(rows)
    if (!sel.length) {
      d.notice(t('edit.temp.selectFirst'), true)
      return
    }
    // 共用頂點一起動：同一個圖層、跟選到的有完全相同頂點的圖徵（開始編輯時都照平面坐標重畫過，共用的頂點在地圖上也相同）
    const neighbours: Feature<OlGeometry>[] = []
    sharedPoints = []
    if (state.share && l.snap) {
      const mine = new Set<string>()
      for (const f of sel) mapCoords(f.getGeometry(), (c) => mine.add(`${c[0]},${c[1]}`))
      const ext = sel.reduce((e, f) => extendBox(e, f.getGeometry()!.getExtent()), [Infinity, Infinity, -Infinity, -Infinity])
      const seen = new Set<string>()
      l.source.forEachFeatureInExtent(ext, (o) => {
        const f = o as Feature<OlGeometry>
        if (sel.includes(f)) return
        let hit = false
        mapCoords(f.getGeometry(), (c) => {
          const k = `${c[0]},${c[1]}`
          if (!mine.has(k)) return
          hit = true
          if (!seen.has(k)) {
            seen.add(k)
            sharedPoints.push([c[0], c[1]])
          }
        })
        if (hit) neighbours.push(f)
      })
    }
    selectedGeoms = sel.map((f) => f.getGeometry()!)
    neighbourGeoms = neighbours.map((f) => f.getGeometry()!)
    state.neighbours = neighbours.length
    const all = [...sel, ...neighbours]
    originals = new Map(all.map((f) => [f, coordsOf(f.getGeometry())]))
    selKey = rows.join(',')
    const canGrab = (at: Coord) => {
      if (!neighbourGeoms.length) return true
      const r = MODIFY_PX * (m.getView().getResolution() ?? 1)
      return selectedGeoms.some((g) => grabsTarget(at, g, neighbourGeoms, r))
    }
    const vertex = new Style({ image: new Circle({ radius: 6, fill: new Fill({ color: '#ffffff' }), stroke: new Stroke({ color: '#1d4ed8', width: 2 }) }) })
    modify = new Modify({
      features: new Collection(all),
      pixelTolerance: MODIFY_PX,
      condition: (e) => primaryAction(e) && canGrab(e.coordinate),
      deleteCondition: (e: MapBrowserEvent) => altKeyOnly(e) && singleClick(e) && canGrab(e.coordinate),
      style: (f) => {
        const c = (f.getGeometry() as unknown as { getCoordinates(): Coord } | undefined)?.getCoordinates()
        return c && canGrab(c) ? vertex : undefined
      },
    })
    modify.on('modifyend', () => onModified(all))
    m.addInteraction(modify)
    d.snapsOn()
    state.tool = 'reshape'
    refresh()
    d.notice(neighbours.length ? t('edit.temp.reshapeShared', { n: neighbours.length }) : t('edit.temp.reshape'))
  }
  function onModified(all: Feature<OlGeometry>[]) {
    const l = tl()
    const w = work()
    if (!l || !w || !state.target) return
    const geoms: { row: number; geom: Geom }[] = []
    const changed: { og: OlGeometry; orig: Nested | null; skip: Feature<OlGeometry> }[] = []
    for (const f of all) {
      const og = f.getGeometry()
      const row = f.get('__row') as number
      if (!og) continue
      const g = toPlane(og)
      if (JSON.stringify(g) === JSON.stringify(w.geom(row))) continue
      geoms.push({ row, geom: g })
      changed.push({ og, orig: originals.get(f) ?? null, skip: f })
    }
    if (!geoms.length) return
    if (changed.some((x) => !coversGeom(x.og, l.srid))) {
      syncTempRows(l, w, geoms.map((x) => x.row))
      d.notice(t('edit.temp.tooFar', { title: l.title, crs: sridName(l.srid) }), true)
      refresh()
      return
    }
    const rows = new Set(geoms.map((x) => x.row))
    const inserts = edgeInserts(changed, rows)
    d.ctl.changeGeom(state.target, { geoms: [...geoms, ...inserts] })
    for (const f of all) originals.set(f, coordsOf(f.getGeometry()))
    selectedGeoms = featuresOf(liveSelected()).map((f) => f.getGeometry()!)
    refresh()
    if (inserts.length) d.notice(t('edit.temp.edgeInserted', { n: inserts.length }))
  }

  // ---- ＋點、＋線、＋面
  function startDraw(fam: Family) {
    const l = tl()
    const m = d.map()
    if (!l || !m) return
    stopTool()
    if (fam !== 'point') d.rebuildTrace()
    draw = new Draw({
      type: fam === 'point' ? 'Point' : fam === 'line' ? 'LineString' : 'Polygon',
      trace: fam !== 'point' && d.prefs().traceEdges,
      traceSource: d.traceSource,
    })
    draw.on('drawstart', (e) => d.setSketch(e.feature as Feature<OlGeometry>))
    draw.on('drawabort', () => d.setSketch(null))
    draw.on('drawend', (e) => {
      d.afterDraw()
      d.setSketch(null)
      const og = e.feature.getGeometry()
      const l = tl()
      if (!og || !l || !state.target) return
      if (!coversGeom(og, l.srid)) {
        // 空圖層還沒有東西：平面坐標系統改成第一筆所在的地方；已經有東西的不能換，請使用者另外建一個
        const c = og.getExtent()
        const srid = l.blank && work()?.count === 0 ? planeSridAtMap([(c[0] + c[2]) / 2, (c[1] + c[3]) / 2]) : l.srid
        if (!coversGeom(og, srid)) {
          d.notice(t('edit.temp.tooFar', { title: l.title, crs: sridName(l.srid) }), true)
          return
        }
        l.srid = l.planeSrid = srid
      }
      const geom = toPlane(og)
      const inserts = edgeInserts([{ og, orig: null }], new Set())
      const added = d.ctl.changeGeom(state.target, { add: [{ geom }], geoms: inserts })
      if (added?.length) {
        d.ctl.select(state.target, added, 'set', true)
        d.notice(t('edit.temp.added', { n: (added[0] + 1).toLocaleString('en-US') }))
      }
    })
    m.addInteraction(draw)
    d.snapsOn()
    state.tool = fam === 'point' ? 'point' : fam === 'line' ? 'line' : 'area'
    refresh()
    d.notice(fam === 'point' ? t('edit.temp.drawPoint') : fam === 'line' ? t('edit.temp.drawLine') : t('edit.temp.drawArea'))
  }
  /** 畫線、畫面中：拿掉最後一點（Backspace） */
  function undoLastPoint(): boolean {
    if (!draw) return false
    draw.removeLastPoint()
    return true
  }
  const activeDraw = () => draw

  // ---- 移動、複製（先點基準點，再點目的點；照 AutoCAD，兩點都吸附）
  function startShift(kind: 'move' | 'copy') {
    const l = tl()
    const m = d.map()
    if (!l || !m) return
    stopTool()
    const rows = liveSelected()
    if (!rows.length) {
      d.notice(t('edit.temp.selectFirst'), true)
      return
    }
    pick = new PickPoints({ move: onPickMove, click: onPickClick })
    m.addInteraction(pick)
    d.snapsOn()
    state.tool = kind
    state.placed = 0
    copies = []
    // 右鍵：結束（複製可以連續放，右鍵或 Esc 結束）
    const vp = m.getViewport()
    const onCtx = (e: MouseEvent) => {
      e.preventDefault()
      cancel()
    }
    vp?.addEventListener('contextmenu', onCtx)
    ctxOff = () => vp?.removeEventListener('contextmenu', onCtx)
    refresh()
    d.notice(t('edit.temp.pickBase', { n: rows.length }))
  }
  function onPickMove(c: Coord, px: number[]) {
    cursorAt = [c[0], c[1]]
    state.dyn.x = px[0]
    state.dyn.y = px[1]
    state.dyn.shown = true
    if (!baseAt) return
    const dx = c[0] - baseAt[0]
    const dy = c[1] - baseAt[1]
    movingPreview = featuresOf(liveSelected()).map((f) => {
      const g = f.getGeometry()!.clone()
      g.translate(dx, dy)
      const x = new OlFeature(g)
      x.set('k', 'preview')
      return x
    })
    const rubber = new OlFeature(new LineString([baseAt, c]))
    rubber.set('k', 'rubber')
    movingPreview.push(rubber)
    refresh()
  }
  // 移動、複製用的當地坐標系統：點了基準點就固定（這一次的位移都照它），還沒點時看地圖中心
  let moveSrid = 3826
  const srid = () => {
    if (baseAt && state.base) return moveSrid
    const c = d.map()?.getView().getCenter()
    return c ? activeSridAtMap(c) : 3826
  }
  const toLocal = (p: Pt): Pt => localAxes(moveSrid, null, null, planeSrid()).forward?.(p) ?? p
  function onPickClick(c: Coord) {
    if (!baseAt) {
      baseAt = [c[0], c[1]]
      const at = mapToLocal(c, (moveSrid = srid()))
      state.base = `${at[0].toFixed(3)}, ${at[1].toFixed(3)}`
      refresh()
      d.notice(state.tool === 'copy' ? t('edit.temp.pickDestCopy') : t('edit.temp.pickDest'))
      return
    }
    // 位移從兩點的平面坐標算：吸到已有的頂點時用它原本的坐標（地圖坐標換算一趟會多出 1e-9 的尾數，
    // 整數的位移就不會剛好是整數；2026-11-24 實測 Δx 算成 -40.0000000005）
    const l = tl()
    const a = baseTyped ? planeFrom(baseTyped) : planePoint(baseAt)
    const b = planePoint(c)
    const fa = l?.forward ? l.forward(a) : a
    const fb = l?.forward ? l.forward(b) : b
    const la = toLocal(fa)
    const lb = toLocal(fb)
    shift([lb[0] - la[0], lb[1] - la[1]])
  }
  /** 地圖上一點 → 平面坐標（吸附到已有的頂點） */
  function planePoint(c: Coord): Pt {
    return planeFrom(mapToLocal(c, planeSrid()) as Pt)
  }
  /** 圖層的 srid → 原檔的平面坐標（吸附到已有的頂點；打字輸入的坐標不經地圖坐標，免得多出尾數） */
  function planeFrom(q: Pt): Pt {
    const p = tl()?.inverse ? tl()!.inverse!(q) : q
    return anchors().find(p) ?? p
  }
  /** 照位移（當地坐標系統的公尺）移動或複製選到的；移動做完就結束，複製可以繼續放 */
  function shift(delta: Pt): boolean {
    const l = tl()
    const w = work()
    const id = state.target
    const rows = liveSelected()
    if (!l || !w || !id || !rows.length) return false
    const copy = state.tool === 'copy'
    const axes = localAxes(moveSrid, l.forward, l.inverse, l.srid)
    const geoms = rows.map((r) => snapPlane(translate(w.geom(r)!, delta,
axes.forward, axes.inverse)))
    const inserts = edgeInserts(geoms.map((g) => ({ og: planeToMap(g, l.forward, l.srid), orig: null })), new Set(copy ? [] : rows))
    const dText = { dx: delta[0].toFixed(3), dy: delta[1].toFixed(3) }
    if (copy) {
      const added = d.ctl.changeGeom(id, { add: rows.map((r, i) => ({ geom: geoms[i], values: { ...w.rows[r] } as Row })), geoms: inserts })
      if (added) copies.push(...added)
      state.placed++
      movingPreview = []
      refresh()
      d.notice(t('edit.temp.copied', { n: rows.length, placed: state.placed, ...dText }))
      return true
    }
    d.ctl.changeGeom(id, { geoms: [...rows.map((r, i) => ({ row: r, geom: geoms[i] })), ...inserts] })
    stopTool()
    d.notice(t('edit.temp.moved', { n: rows.length, ...dText }))
    return true
  }
  // ---- 游標旁的輸入框（仿 AutoCAD 動態輸入；使用者 2026-11-24，取代邊欄的位移欄位）：dynInput.ts 解析
  /** 輸入框說明用的坐標系統名稱 */
  const crsName = () => sridName(srid())
  const dynActive = () => state.tool === 'move' || state.tool === 'copy'
  /** 輸入框按 Enter：基準點打絕對坐標；目的點打位移（預設）、# 絕對、單一數字沿游標方向的距離。回 true＝做了 */
  function dynEnter(): boolean {
    if (!dynActive()) return false
    const r = parseDynInput(state.dyn.text, baseAt ? 'dest' : 'base')
    if ('error' in r) {
      state.dyn.error = r.error
      return false
    }
    state.dyn.error = ''
    state.dyn.text = ''
    if (!baseAt) {
      if (r.kind !== 'abs') return false
      const s = srid()
      baseTyped = convertPlane([r.x, r.y], s, planeSrid()) as Pt
      onPickClick(localToMap([r.x, r.y], s) as Coord)
      return true
    }
    const l = tl()
    const a = baseTyped ? planeFrom(baseTyped) : planePoint(baseAt)
    const fa = l?.forward ? l.forward(a) : a
    if (r.kind === 'rel') return shift([r.dx, r.dy])
    if (r.kind === 'abs') {
      const la = toLocal(fa)
      const q = toLocal(convertPlane([r.x, r.y], moveSrid, planeSrid()) as Pt)
      return shift([q[0] - la[0], q[1] - la[1]])
    }
    // 沿基準點到游標的方向（AutoCAD 的直接距離輸入）
    const b = mapToLocal(baseAt, moveSrid)
    const c = cursorAt ? mapToLocal(cursorAt, moveSrid) : null
    const len = c ? Math.hypot(c[0] - b[0], c[1] - b[1]) : 0
    if (!c || !len) {
      state.dyn.error = t('edit.dyn.noDirection')
      return false
    }
    return shift([((c[0] - b[0]) / len) * r.d, ((c[1] - b[1]) / len) * r.d])
  }

  // ---------------------------------------------------------------- 一次做完的操作（選到的）
  /** 刪除：只標記（列號不變），可以復原 */
  function removeSelected(): number {
    const rows = liveSelected()
    if (!rows.length || !state.target) return 0
    stopTool()
    d.ctl.changeGeom(state.target, { del: rows })
    d.notice(t('edit.temp.deleted', { n: rows.length }))
    return rows.length
  }
  /** 合併成一筆多塊：留 keep 那一列（屬性用它的），其他標成刪除 */
  function mergeSelected(keep: number): boolean {
    const w = work()
    const rows = liveSelected()
    if (!w || !state.target || rows.length < 2 || !rows.includes(keep)) return false
    const m = mergeGeoms(rows.map((r) => w.geom(r)!))
    if (!m) return false
    stopTool()
    d.ctl.changeGeom(state.target, { geoms: [{ row: keep, geom: m }], del: rows.filter((r) => r !== keep) })
    d.ctl.select(state.target, [keep], 'set', true)
    d.notice(t('edit.temp.merged', { n: rows.length, row: keep + 1 }))
    return true
  }
  /** 拆開：每一筆多塊拆成一塊一筆（最大的留在原列，屬性照抄）；回拆出幾筆新的 */
  function splitSelected(): number {
    const w = work()
    if (!w || !state.target) return 0
    const geoms: { row: number; geom: Geom }[] = []
    const add: { geom: Geom; values: Row }[] = []
    const keepRows: number[] = []
    for (const r of liveSelected()) {
      const parts = splitGeom(w.geom(r))
      if (!parts) continue
      geoms.push({ row: r, geom: parts[0] })
      keepRows.push(r)
      for (const p of parts.slice(1)) add.push({ geom: p, values: { ...w.rows[r] } })
    }
    if (!geoms.length) return 0
    stopTool()
    const added = d.ctl.changeGeom(state.target, { geoms, add }) ?? []
    d.ctl.select(state.target, [...keepRows, ...added], 'set', true)
    d.notice(t('edit.temp.split', { n: keepRows.length, added: added.length }))
    return added.length
  }
  /** 反轉線的方向（不再問） */
  function reverseSelected(): number {
    const w = work()
    if (!w || !state.target) return 0
    const geoms = liveSelected().flatMap((r) => {
      const g = reverseLine(w.geom(r))
      return g ? [{ row: r, geom: g }] : []
    })
    if (!geoms.length) return 0
    stopTool()
    d.ctl.changeGeom(state.target, { geoms })
    d.notice(t('edit.temp.reversed', { n: geoms.length }))
    return geoms.length
  }

  /** 線轉面的對象：選到的線（沒選就是整個圖層的線）裡封閉的與沒接上的；面積是轉成面後（公尺²） */
  function closedLines(): { closed: ClosedLine[]; open: OpenLine[]; few: number; lines: number; scope: 'selected' | 'all' } {
    const l = tl()
    const w = work()
    if (!l || !w) return { closed: [], open: [], few: 0, lines: 0, scope: 'all' }
    const sel = liveSelected()
    const scope = sel.length ? 'selected' : 'all'
    const rows = (sel.length ? sel : w.liveRows()).filter((r) => familyOfGeom(w.geom(r)) === 'line')
    const tol = d.closeTol()
    const layerKey = w.fields.find((f) => CAD_LAYER_FIELDS.includes(f.name))?.key
    const closed: ClosedLine[] = []
    const open: OpenLine[] = []
    // 頂點太少（不同的點不到 3 個）圍不成面：另外算筆數（2026-11-24 使用者的 DXF：184 條管線全是兩點的線段）
    let few = 0
    for (const r of rows) {
      const g = w.geom(r)
      const gap = closeGap(g, l.forward)
      if (gap === null) {
        few++
        continue
      }
      if (gap <= tol) {
        const poly = lineToPolygon(g, tol, l.forward)
        closed.push({ row: r, layer: layerKey ? String(w.rows[r][layerKey] ?? '') : '', area: sizeOf(poly, l.forward) })
      } else open.push({ row: r, gap })
    }
    return { closed, open, few, lines: rows.length, scope }
  }
  /** 把勾的那幾條轉成面（同一列、同一個列號，屬性不變） */
  function toPolygons(rows: number[]): number {
    const l = tl()
    const w = work()
    if (!l || !w || !state.target) return 0
    const tol = d.closeTol()
    const geoms = rows.flatMap((r) => {
      const g = lineToPolygon(w.geom(r), tol, l.forward)
      return g ? [{ row: r, geom: g }] : []
    })
    if (!geoms.length) return 0
    stopTool()
    d.ctl.changeGeom(state.target, { geoms })
    d.notice(t('edit.temp.toPolygons', { n: geoms.length }))
    return geoms.length
  }

  /** 畫面用：選到的筆數、種類、能不能拆開／合併／反轉，能新增哪幾種 */
  function info() {
    void state.tick
    const l = tl()
    const w = work()
    const rows = liveSelected()
    if (!l || !w) return null
    const fams = new Set(rows.map((r) => familyOfGeom(w.geom(r))))
    const present = new Set(w.liveRows().map((r) => familyOfGeom(w.geom(r))).filter(Boolean) as Family[])
    const cad = isCadFile(l.fileName)
    // 能新增的種類：圖層裡有的那幾種（Shapefile 一個檔一種幾何，加別種會多出一個檔）；CAD 檔、空的圖層三種都可以
    const addable: Family[] = cad || !present.size ? ['point', 'line', 'polygon'] : (['point', 'line', 'polygon'] as Family[]).filter((f) => present.has(f))
    return {
      rows,
      count: rows.length,
      first: rows[0] ?? null,
      family: fams.size === 1 ? [...fams][0] : null,
      mergeable: rows.length >= 2 && fams.size === 1 && !fams.has(null),
      splittable: rows.filter((r) => splitGeom(w.geom(r)) !== null).length,
      lines: rows.filter((r) => familyOfGeom(w.geom(r)) === 'line').length,
      cad,
      addable,
      shareOn: state.share && l.snap,
    }
  }

  // 選取變了（屬性表、地圖）：改形狀中就照新的選取重來；提示圖層（線的方向）重畫
  watch(() => d.ctl.state.tick, () => {
    if (!state.target) return
    if (state.tool === 'reshape' && liveSelected().join(',') !== selKey) {
      if (liveSelected().length) startReshape()
      else stopTool()
      return
    }
    if (!state.tool || state.tool === 'reshape') refresh()
    else state.tick++
  })
  watch(() => state.share, () => {
    if (state.tool === 'reshape') startReshape()
  })

  /** 臨時圖層被移除、要進對位模式：結束 */
  function forget(id: string) {
    if (state.target === id) end()
  }

  return {
    state, begin, end, forget, cancel, busy, startReshape, startDraw, undoLastPoint, activeDraw, startShift, dynActive, dynEnter, crsName,
    removeSelected, mergeSelected, splitSelected, reverseSelected, closedLines, toPolygons, info, refresh, liveSelected, highlight, closeTolText,
  }
}
export type TempEdit = ReturnType<typeof createTempEdit>

function mapCoords(g: OlGeometry | undefined, fn: (c: Coord) => void) {
  const walk = (c: unknown) => {
    if (Array.isArray(c) && typeof c[0] === 'number') fn(c as Coord)
    else if (Array.isArray(c)) for (const x of c) walk(x)
  }
  if (g) walk((g as unknown as Shaped).getCoordinates())
}
function coordsOf(g: OlGeometry | undefined): Nested | null {
  if (!g) return null
  const t = g.getType()
  if (t === 'Point') return [(g as Point).getCoordinates()]
  return JSON.parse(JSON.stringify((g as unknown as Shaped).getCoordinates())) as Nested
}
function extendBox(a: number[], b: number[]): number[] {
  return [Math.min(a[0], b[0]), Math.min(a[1], b[1]), Math.max(a[2], b[2]), Math.max(a[3], b[3])]
}
