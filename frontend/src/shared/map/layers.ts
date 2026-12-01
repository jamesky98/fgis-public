// Martin 圖磚圖層（pub.tile_*；martin/config.yaml 只發布圖磚函式）。
// 0032 起使用者看到的圖層依主要分類分（決策紀錄第 20 條補充，B 方案）：一個主要分類可以有幾個圖磚來源（點、線、面），
// 瀏覽頁以 LAYER_GROUPS 合成一個開關。
// 圖磚網址用相對路徑：正式、測試都經同一個 nginx（/tiles/），開發時由 Vite 轉送到 NAS。
// 0049（決策紀錄第 23 條）：交通、水系分「形狀」（面＋單線）與「中心線」兩組，中心線預設關閉。名稱沿中心線排、歸在形狀那一組：
// 同一個中心線圖磚來源畫兩個圖層——transport_line／water_line 只畫線（中心線的開關），transport_label／water_label 只畫名稱（形狀的開關）。
// 0072（決策紀錄第 33 條）：套疊順序改由後端的圖層清單（core.map_layer，樣式設定的 layers）決定，所有圖層一起重排；
// 後台新增的圖層共用一個圖磚來源 tile_extra（一張圖磚裡每個圖層一個 MVT 圖層），每個新圖層一個 OpenLayers 圖層、依 MVT 圖層名分開。
import { englishNames, t } from '@/shared/i18n'
import VectorTileLayer from 'ol/layer/VectorTile'
import VectorTileSource from 'ol/source/VectorTile'
import MVT from 'ol/format/MVT'
import { createXYZ } from 'ol/tilegrid'
import type VectorTile from 'ol/VectorTile'
import type Tile from 'ol/Tile'
import type { Extent } from 'ol/extent'
import type { ProjectionLike } from 'ol/proj'
import type { FeatureLike } from 'ol/Feature'
import type { MapLayerDef, MapStyleConfig } from './mapStyle'
import { createStyleFunction, landmarkRenderOrder } from './featureStyle'
import { dimStyle } from './filterMap'

export type LayerKey =
  | 'landmark_area' | 'building' | 'landmark_point'
  | 'transport_line' | 'transport_area' | 'water_line' | 'water_area'
  | 'transport_single' | 'water_single' | 'transport_label' | 'water_label'

/** 點選查詢的對象（GeoServer 的圖層）：內建的圖磚圖層，加上後台新增的圖層共用的 extra_feature（0072） */
export type QueryLayer = LayerKey | 'extra_feature'
export const EXTRA_QUERY_LAYER = 'extra_feature' as const
/** 新圖層的圖磚來源（pub.tile_extra）；MVT 的圖層名放在屬性 mvt_layer */
export const EXTRA_TILE_FUNCTION = 'tile_extra'
export const MVT_LAYER_PROP = 'mvt_layer'

export const LAYER_TITLES: Record<LayerKey, string> = {
  landmark_area: t('layers.landmarkArea'),
  building: t('layers.building'),
  landmark_point: t('layers.landmarkPoint'),
  transport_line: t('layers.transportLine'),
  transport_area: t('layers.transportArea'),
  water_line: t('layers.waterLine'),
  water_area: t('layers.waterArea'),
  transport_single: t('layers.transportSingle'),
  water_single: t('layers.waterSingle'),
  transport_label: t('layers.transportLabel'),
  water_label: t('layers.waterLabel'),
}

/**
 * 使用者看到的圖層（依主要分類）與它包含的圖磚圖層。parent：畫在上一層底下的子開關（交通、水系的中心線）；
 * on：沒有設定時開不開（中心線預設關閉，第 23 條）
 */
export type LayerGroupKey = 'landmark' | 'landmark_area' | 'building' | 'transport' | 'transport_center' | 'water' | 'water_center'
export type LayerGroup = { key: LayerGroupKey; title: string; layers: LayerKey[]; parent?: LayerGroupKey; on: boolean }
export const LAYER_GROUPS: LayerGroup[] = [
  // 地標的區塊範圍（校園、公園、醫院的範圍；地標面圖層）可以單獨關掉（使用者 2026-11-30），預設顯示；關掉地標時一起不見
  { key: 'landmark', title: t('layers.landmarkPoint'), layers: ['landmark_point'], on: true },
  { key: 'landmark_area', title: t('layers.landmarkSites'), layers: ['landmark_area'], parent: 'landmark', on: true },
  { key: 'building', title: t('layers.building'), layers: ['building'], on: true },
  { key: 'transport', title: t('layers.transport'), layers: ['transport_area', 'transport_single', 'transport_label'], on: true },
  { key: 'transport_center', title: t('layers.centerline'), layers: ['transport_line'], parent: 'transport', on: false },
  { key: 'water', title: t('layers.water'), layers: ['water_area', 'water_single', 'water_label'], on: true },
  { key: 'water_center', title: t('layers.centerline'), layers: ['water_line'], parent: 'water', on: false },
]
export const ALL_LAYERS = LAYER_GROUPS.flatMap((g) => g.layers)

/** 各開關沒有設定時的值（中心線關閉） */
export const defaultGroupOn = (): Record<LayerGroupKey, boolean> =>
  Object.fromEntries(LAYER_GROUPS.map((g) => [g.key, g.on])) as Record<LayerGroupKey, boolean>

/** 依各開關算出每個圖磚圖層要不要顯示；子開關要連上一層也開著（關掉交通，中心線也跟著不見） */
export function layerVisibility(groups: Partial<Record<LayerGroupKey, boolean>>): Record<LayerKey, boolean> {
  const on = (g: LayerGroup): boolean => (groups[g.key] ?? g.on) && (!g.parent || on(LAYER_GROUPS.find((x) => x.key === g.parent)!))
  const out = {} as Record<LayerKey, boolean>
  for (const g of LAYER_GROUPS) for (const l of g.layers) out[l] = on(g)
  return out
}

/**
 * 點選時疊在一起取最上層：與疊放順序（zIndex）相同，由上而下。名稱圖層點到的是中心線（查詢用 transport_line／water_line，
 * 圖層的 key 屬性就設成那兩個；GeoServer 沒有「名稱」圖層）
 */
export const PICK_ORDER: LayerKey[] = [
  'landmark_point', 'water_line', 'transport_line', 'water_single', 'transport_single', 'transport_area', 'building', 'landmark_area', 'water_area',
]

/** 主鍵是 (id, geom_id) 的圖層：圖磚沒有 feature id，id、geom_id 在屬性裡（向 GeoServer 查詢時用 CQL） */
export const COMPOSITE_KEY_LAYERS: ReadonlySet<LayerKey> = new Set<LayerKey>([
  'landmark_area', 'transport_line', 'transport_area', 'water_line', 'water_area', 'transport_single', 'water_single',
])

const TILE_FUNCTION: Record<LayerKey, string> = {
  landmark_area: 'tile_landmark_area',
  building: 'tile_building',
  landmark_point: 'tile_landmark_point',
  transport_line: 'tile_transport_line',
  transport_area: 'tile_transport_area',
  water_line: 'tile_water_line',
  water_area: 'tile_water_area',
  transport_single: 'tile_transport_single',
  water_single: 'tile_water_single',
  // 名稱圖層與中心線共用同一個圖磚來源（只取一次圖磚）
  transport_label: 'tile_transport_line',
  water_label: 'tile_water_line',
}

/** 圖層畫哪一部分：名稱圖層只畫名稱、中心線圖層只畫線（第 23 條），其他全部畫 */
const LAYER_PART: Partial<Record<LayerKey, 'shape' | 'label'>> = {
  transport_line: 'shape', water_line: 'shape', transport_label: 'label', water_label: 'label',
}
/** 點選查詢時當成哪個圖層（GeoServer 的 typeName）：名稱圖層＝中心線 */
const QUERY_KEY: Partial<Record<LayerKey, LayerKey>> = { transport_label: 'transport_line', water_label: 'water_line' }

/**
 * 內建圖層（core.map_layer 的內建列，0072）各包含哪些圖磚圖層，由下而上。水系的面與線本來就分在兩處（0032、0049），所以是兩列
 */
export const BUILTIN_STACK: Record<string, LayerKey[]> = {
  water_area: ['water_area', 'water_single'],
  landmark_area: ['landmark_area'],
  building: ['building'],
  transport: ['transport_area', 'transport_single', 'transport_line', 'transport_label'],
  water_line: ['water_line', 'water_label'],
  landmark_point: ['landmark_point'],
}
/** 後端沒給圖層清單時（舊版後端、測試）：內建的順序（使用者 0032 決定的疊放） */
export const DEFAULT_LAYER_DEFS: MapLayerDef[] = [
  { code: 'water_area', name: t('layers.waterArea'), order: 10, defaultOn: true, builtin: true, mains: [] },
  { code: 'landmark_area', name: t('layers.landmarkArea'), order: 20, defaultOn: true, builtin: true, mains: [] },
  { code: 'building', name: t('layers.building'), order: 30, defaultOn: true, builtin: true, mains: [] },
  { code: 'transport', name: t('layers.transport'), order: 40, defaultOn: true, builtin: true, mains: [] },
  { code: 'water_line', name: t('layers.waterLine'), order: 50, defaultOn: true, builtin: true, mains: [] },
  { code: 'landmark_point', name: t('layers.landmarkPoint'), order: 60, defaultOn: true, builtin: true, mains: [] },
]

/**
 * 點到的地方疊著好幾筆時誰排前面（越小越前面）：點優先、再來線、最後面（線、點細，壓在面上時要點得到），同一類取上面的圖層。
 * 與 PICK_ORDER 的差別只在交通、水系的單線之間（原本固定水系先，0072 起照疊放順序）。
 * 後台新增圖層（界線…）的面排在內建圖層的面之後（使用者 2026-11-10：「要先選到道路水系之後才是界線」）：
 * 界線在疊放順序上面，原本點建物、道路面都先選到村里。點、線照舊依疊放順序。
 * 一定是 0 以上：重疊清單（overlap.ts）把負數當成「不能選，不列」（圖磚圖層的 zIndex 都在 30 以下，見 stackZIndex）
 */
export function pickRank(f: { geom: 'point' | 'line' | 'area'; zIndex: number; layer?: string }): number {
  const tier = f.geom === 'area' && f.layer === EXTRA_QUERY_LAYER ? 3 : { point: 0, line: 1, area: 2 }[f.geom]
  return tier * 1000 + (999 - Math.min(Math.max(f.zIndex, 0), 999))
}

/** 後台新增的圖層（依套疊順序由下而上） */
export function extraLayerDefs(defs: MapLayerDef[] | undefined): MapLayerDef[] {
  return [...(defs ?? [])].filter((d) => !d.builtin).sort((a, b) => a.order - b.order)
}

/**
 * 依圖層清單算每個圖層的 zIndex：全部圖層平均分在 1～29 之間（編輯頁自己的圖層從 30 起，圖磚不能蓋過它們），
 * 內建圖層裡的幾個圖磚圖層依 BUILTIN_STACK 的順序往上加一點。清單裡沒有的內建圖層（舊版後端）照預設順序補上
 */
export function stackZIndex(defs: MapLayerDef[] | undefined): { tiles: Record<LayerKey, number>; extra: Record<string, number> } {
  const given = defs?.length ? defs : DEFAULT_LAYER_DEFS
  const missing = DEFAULT_LAYER_DEFS.filter((d) => !given.some((g) => g.code === d.code))
  const rows = [...given.filter((d) => !d.builtin || d.code in BUILTIN_STACK), ...missing].sort((a, b) => a.order - b.order)
  const step = 28 / rows.length
  const tiles = {} as Record<LayerKey, number>
  const extra: Record<string, number> = {}
  rows.forEach((d, i) => {
    const base = 1 + i * step
    if (d.builtin) BUILTIN_STACK[d.code].forEach((k, j) => (tiles[k] = base + (j * step) / 5))
    else extra[d.code] = base
  })
  return { tiles, extra }
}

// 圖磚格網用 256 px：地圖的縮放等級＝取的圖磚等級＝資料庫 feature_type_display 的 z。
// OpenLayers 向量圖磚預設 512 px，會在縮放 15 時取 z14 的圖磚，所有「幾級出現」的設定都晚一級，
// 與 QGIS（教學第 10-4 步的對照表）也對不上。
const TILE_GRID = createXYZ({ tileSize: 256, maxZoom: 20 })

type LayerExtra = { declutter?: string; renderOrder?: typeof landmarkRenderOrder }

/**
 * dim：要不要淡化這個圖徵（篩選第二期「地圖只顯示符合的」，0092）；淡化的畫灰色半透明、不畫名稱（filterMap.ts 的 dimStyle）。
 * 判斷改了之後呼叫各圖層的 changed() 重畫（MapView 的 setFilterMatch）
 */
export type DimTest = (f: FeatureLike) => boolean
type StyleFn = ReturnType<typeof createStyleFunction>
const withDim = (fn: StyleFn, part: 'all' | 'shape' | 'label', dim?: DimTest): StyleFn =>
  dim ? (f: FeatureLike) => (dim(f) ? dimStyle(f, part) : fn(f)) : fn

export function createTileLayers(style: MapStyleConfig, dim?: DimTest) {
  const styleFns = {
    // 名稱用哪一種依介面語言（0107；英文介面標英文名稱）
    all: withDim(createStyleFunction(style, { english: englishNames() }), 'all', dim),
    shape: withDim(createStyleFunction(style, { part: 'shape' }), 'shape', dim),
    label: withDim(createStyleFunction(style, { part: 'label', english: englishNames() }), 'label', dim),
  }
  // 同一個圖磚函式只建一個來源：名稱圖層與中心線圖層共用（OpenLayers 的兩個圖層可以讀同一個 source）
  const sources = new Map<string, VectorTileSource>()
  const sourceOf = (fn: string) => {
    let s = sources.get(fn)
    if (!s) {
      s = new VectorTileSource({ format: new MVT(), url: `/tiles/${fn}/{z}/{x}/{y}`, tileGrid: TILE_GRID })
      sources.set(fn, s)
    }
    return s
  }
  const make = (key: LayerKey, zIndex: number, extra: LayerExtra = {}) =>
    new VectorTileLayer({
      properties: { key: QUERY_KEY[key] ?? key, title: LAYER_TITLES[key] },
      zIndex,
      source: sourceOf(TILE_FUNCTION[key]),
      style: styleFns[LAYER_PART[key] ?? 'all'],
      ...extra,
    })

  // 疊放順序（使用者決定，0032）：水系面 → 地標範圍 → 建物 → 交通 → 水系線 → 地標點；0072 起由後台的圖層清單決定（stackZIndex）
  // 0049：單線和同一主要分類的面同一層、中心線在形狀上面（第 23 條）；名稱在最上面那一組
  // 名稱的避讓群組都是 'labels'：上面的圖層優先保留
  const z = stackZIndex(style.layers).tiles
  const layers: Record<LayerKey, ReturnType<typeof make>> = {
    water_area: make('water_area', z.water_area),
    water_single: make('water_single', z.water_single),
    landmark_area: make('landmark_area', z.landmark_area),
    building: make('building', z.building, { declutter: 'labels' }),
    transport_area: make('transport_area', z.transport_area),
    transport_single: make('transport_single', z.transport_single),
    transport_line: make('transport_line', z.transport_line),
    transport_label: make('transport_label', z.transport_label, { declutter: 'labels' }),
    water_line: make('water_line', z.water_line),
    water_label: make('water_label', z.water_label, { declutter: 'labels' }),
    // 地標點在上層，與建物名稱同一個避讓群組：圖層越上面越優先保留
    landmark_point: make('landmark_point', z.landmark_point, { declutter: 'labels', renderOrder: landmarkRenderOrder }),
  }
  return layers
}

/**
 * 後台新增的圖層（0072）：共用一個圖磚來源，每個圖層一個 OpenLayers 圖層，只畫自己那個 MVT 圖層的圖徵（其他的樣式回空，點也點不到）。
 * 查詢都對到 GeoServer 的 extra_feature（key）；圖層名稱放在 title
 */
export function createExtraLayers(style: MapStyleConfig, dim?: DimTest): Record<string, VectorTileLayer> {
  const defs = extraLayerDefs(style.layers)
  if (!defs.length) return {}
  const z = stackZIndex(style.layers).extra
  const source = new VectorTileSource({
    format: new MVT({ layerName: MVT_LAYER_PROP }),
    url: `/tiles/${EXTRA_TILE_FUNCTION}/{z}/{x}/{y}`,
    tileGrid: TILE_GRID,
  })
  const base = withDim(createStyleFunction(style, { english: englishNames() }), 'all', dim)
  const out: Record<string, VectorTileLayer> = {}
  for (const d of defs) {
    out[d.code] = new VectorTileLayer({
      properties: { key: EXTRA_QUERY_LAYER, title: d.name, extraCode: d.code },
      zIndex: z[d.code],
      source,
      style: (f: FeatureLike) => (f.get(MVT_LAYER_PROP) === d.code ? base(f) : []),
      declutter: 'labels',
    })
  }
  return out
}

export type TileLayers = ReturnType<typeof createTileLayers>

// ---- 機敏圖磚（0118；決策紀錄第 44 條 P3）：有進階檢視（view_r）時，每張圖磚另外取同一個來源的機敏圖磚，併進同一張。
// 不另建圖層：圖層開關、點選、名稱避讓、樣式都照舊。不用 Martin 的逗號合併來源：合併後同一張圖磚裡有兩個同名的 MVT 圖層，
// OpenLayers 依名稱讀，只會留下一個。機敏圖磚取不到（登出、權限被拿掉）時當成沒有，公開的照樣畫

/** 公開圖磚的網址 → 同一個來源的機敏圖磚（/tiles/tile_x/… → /tiles-r/tile_r_x/…）；不是圖磚網址回 null */
export function sensitiveTileUrl(url: string): string | null {
  const m = url.match(/^(.*?)\/tiles\/tile_([a-z0-9_]+)\/(\d+\/\d+\/\d+)$/)
  return m ? `${m[1]}/tiles-r/tile_r_${m[2]}/${m[3]}` : null
}

type Feats = { feats: FeatureLike[]; projection: ProjectionLike }
async function readTile(url: string, tile: VectorTile<FeatureLike>, extent: Extent, projection: ProjectionLike): Promise<Feats | null> {
  const res = await fetch(url, { credentials: 'same-origin' })
  if (res.status === 204) return null
  if (!res.ok) throw new Error(String(res.status))
  const buf = await res.arrayBuffer()
  const format = tile.getFormat()
  return { feats: format.readFeatures(buf, { extent, featureProjection: projection }) as FeatureLike[], projection: format.readProjection(buf) ?? projection }
}

/** 公開＋機敏兩張併在一起的載入函式（OpenLayers 預設的 loadFeaturesXhr 改成取兩張） */
function mergedTileLoad(tile: Tile, url: string) {
  const vt = tile as VectorTile<FeatureLike>
  vt.setLoader((extent, _resolution, projection) => {
    const r = sensitiveTileUrl(url)
    // 機敏的取不到（登出、權限被拿掉、斷線）當成沒有；公開的取不到才算這張圖磚失敗
    Promise.all([readTile(url, vt, extent, projection), r ? readTile(r, vt, extent, projection).catch(() => null) : null])
      .then(([pub, sens]) => {
        const feats = [...(pub?.feats ?? []), ...(sens?.feats ?? [])]
        vt.onLoad(feats as never, (pub ?? sens)?.projection as never)
      })
      .catch(() => vt.onError())
  })
}

/**
 * 打開或關掉機敏圖磚（有進階檢視才打開）：換掉每個圖磚來源的載入函式、清掉已載入的圖磚重抓。
 * 原本的載入函式記在來源上，關掉時換回去
 */
export function setSensitiveTiles(layers: Iterable<VectorTileLayer>, on: boolean): void {
  const seen = new Set<VectorTileSource>()
  for (const l of layers) {
    const s = l.getSource()
    if (!s || seen.has(s)) continue
    seen.add(s)
    const orig = (s.get('fgisPublicLoad') as VectorTileSource['tileLoadFunction'] | undefined) ?? s.getTileLoadFunction()
    s.set('fgisPublicLoad', orig)
    const want = on ? mergedTileLoad : orig
    if (s.getTileLoadFunction() === want) continue
    s.setTileLoadFunction(want)
    s.refresh()
  }
}
