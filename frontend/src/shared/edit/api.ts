// 地圖編輯的 API 用戶端（後端 /api/edit/，決策紀錄第 17 條）。
// 規則在資料庫觸發器；這裡只負責送整筆資料、帶上編輯前讀到的版本號，並把錯誤訊息原樣交給畫面。
import { dbName, serverText, t } from '@/shared/i18n'
import type { ImportRow } from '@/edit/featureImport'
import { localizeClasses, type AttrPatch, type AttrValue, type ClassAttrs } from '../attrs'

/**
 * 編輯圖層的種類：0083 起全部是通用編輯的形狀（全面整合 U6b）——水系 0077（WATER_AREA、WATER_LINE）、建物 0080（BUILDING）、
 * 地標 0083（LANDMARK 主點、SITE 區塊）、交通 0085（TRANSPORT_AREA、TRANSPORT_LINE）。原本的 'landmark'、'site' 拿掉
 */
export type Kind = GenericKind
/**
 * 通用編輯的形狀（全面整合 U2；決策紀錄第 34 條）：「x:圖層代碼:點線面」，例如 x:boundary:area。
 * 一個圖層的點、線、面各是一種（左側清單一個圖層一個群組、點線面各一列）；id 是形狀的 id，圖徵 id 在 featureId
 */
export type GenericKind = `x:${string}`
export type Dim = 'point' | 'line' | 'area'
export const DIM_NAME: Record<Dim, string> = { point: t('edit.class.point'), line: t('edit.class.line'), area: t('edit.class.face') }
/** 角色 → 點線面（後端 generic.ts 的 ROLE_DIM、ref.geom_role） */
export const ROLE_DIM: Record<string, Dim> = {
  anchor: 'point', entrance: 'point', centerline: 'line', surface: 'area', site: 'area', footprint: 'area',
}
/** 水系的面、線（0077 起走通用編輯；編輯圖層是 water，線與面同一個圖層才會共端點連動） */
export const WATER_AREA = 'x:water:area' satisfies GenericKind
export const WATER_LINE = 'x:water:line' satisfies GenericKind
export function isWaterKind(k: string | null | undefined): k is typeof WATER_AREA | typeof WATER_LINE {
  return k === WATER_AREA || k === WATER_LINE
}
/**
 * 交通的面、線（0085 起走通用編輯，開發期程第 9 項；編輯圖層是 transport，同水系線與面同一個圖層）。
 * 道路面不跟著中心線重算（決策紀錄第 36 條），各自是一般的形狀
 */
export const TRANSPORT_AREA = 'x:transport:area' satisfies GenericKind
export const TRANSPORT_LINE = 'x:transport:line' satisfies GenericKind
export function isTransportKind(k: string | null | undefined): k is typeof TRANSPORT_AREA | typeof TRANSPORT_LINE {
  return k === TRANSPORT_AREA || k === TRANSPORT_LINE
}
/** 建物（0080 起走通用編輯；編輯圖層 building，形狀是建物面）。左側清單照舊是內建的「建物」群組 */
export const BUILDING = 'x:building:area' satisfies GenericKind
/**
 * 地標（0083 起走通用編輯）：主點畫在 landmark_point、區塊（與棚架的建物面）畫在 landmark_area——同一筆的形狀在兩個圖層，
 * 加形狀時畫在哪一層照選單的 roleLayers（資料庫 core.shape_layer）。左側清單照舊是「地標點」「範圍與區塊」兩列
 */
export const LANDMARK = 'x:landmark_point:point' satisfies GenericKind
export const SITE = 'x:landmark_area:area' satisfies GenericKind
/** 地標的兩個編輯圖層 */
export function isLandmarkKind(k: string | null | undefined): k is typeof LANDMARK | typeof SITE {
  return k === LANDMARK || k === SITE
}
export function genericKind(layer: string, dim: Dim): GenericKind {
  return `x:${layer}:${dim}`
}
export function isGenericKind(k: string | null | undefined): k is GenericKind {
  return !!k && k.startsWith('x:')
}
/** x:boundary:area → { layer: 'boundary', dim: 'area' } */
export function parseGenericKind(k: GenericKind): { layer: string; dim: Dim } {
  const [, layer, dim] = k.split(':')
  return { layer, dim: dim as Dim }
}
export type DatePrec = 'Y' | 'M' | 'D'
export type Geometry =
  | { type: 'Point'; coordinates: number[] }
  | { type: 'Polygon'; coordinates: number[][][] }
  | { type: 'MultiPolygon'; coordinates: number[][][][] }
  | { type: 'LineString'; coordinates: number[][] }
  | { type: 'MultiLineString'; coordinates: number[][][] }

/**
 * 沒有幾何的圖徵（0070、0071；0078 起走通用編輯 edit.feature，noGeom＝true）：不在地圖上畫，不是編輯圖層的一種（不在 Kind 裡），
 * 面板另外一份。nMembers：使用中的 Group 子圖徵幾筆（只讀）
 */
export type BareProps = GenericProps
export type BareInput = GenericForm

export type EditFeature<P> = { type: 'Feature'; id: number; geometry: Geometry | null; properties: P }

/** 通用編輯的一個形狀（edit.shape，0074）：id 是形狀的 id、version 是形狀的版本號；名稱、狀態是所屬圖徵的（只讀） */
export type GenericShapeProps = {
  id: number
  featureId: number
  role: string
  asShape: boolean
  ownType: string | null
  typeCode: string
  layer: string | null
  dim: Dim
  parts: number
  name: string | null
  status: string
  sharedBy: string | null
  /** 0087：地圖上由這一筆畫（共用的路口面：路口 true、道路 false） */
  drawn?: boolean
  /** 0088：共用這個形狀的其他圖徵（路口面 → 連結它的道路；重疊清單列出）；沒有共用時 null */
  sharedWith?: SharedWith[] | null
  sourceCode: string | null
  methodCode: string | null
  version: number
  featureVersion: number
  updatedAt: string
  updatedBy: string | null
}
/** 通用編輯的一筆（edit.feature，0074、0075）：generic＝能不能用通用編輯寫入；endStatus＝刪除時改成的狀態 */
export type GenericProps = {
  id: number
  name: string | null
  shortName: string | null
  /** 英文名稱（0107；決策紀錄第 40 條）；舊的後端沒有這一欄 */
  nameEn?: string | null
  typeCode: string
  extraTypes: string[]
  mainCode: string
  status: string
  noGeom: boolean
  existFrom: string | null
  existFromPrec: DatePrec | null
  existTo: string | null
  existToPrec: DatePrec | null
  shapeZoom: number | null
  /** 0077：依寬度算的換成面級別、面寬（沒有中心線或沒有面時 null） */
  shapeZoomAuto?: number | null
  shapeWidthM?: number | null
  generic: boolean
  /** 坐落於哪一棟建物（建物的圖徵 id；0082）、確認狀態（auto、pending＝自動配對待確認；存檔即確認） */
  locatedIn?: number | null
  locatedReview?: string | null
  nShapes: number
  nMembers: number
  endStatus: string
  version: number
  updatedAt: string
  updatedBy: string | null
}
export type GenericForm = {
  name: string | null; shortName: string | null; typeCode: string; extraTypes: string[]; status: string
  existFrom: string | null; existFromPrec: DatePrec | null; existTo: string | null; existToPrec: DatePrec | null
  /** 英文名稱（0107）：undefined＝不送（不改）、空白＝沒有（送 null 清掉） */
  nameEn?: string | null
  /** 換成面的級別（0052；水系）：undefined＝不送、null＝依寬度自動算 */
  shapeZoom?: number | null
  /** 坐落於的建物（0082；地標）：undefined＝不送（不改）、null＝解除 */
  locatedIn?: number | null
}
/**
 * 改走通用編輯的分類（edit.options 的 layerTypes，0075；0077 起含水系）：layer 是編輯用的圖層（core.shape_layer）；
 * roleLayers：每個角色畫在哪個圖層（0083；地標的區塊不在主點那一層）
 */
export type LayerTypeOption = TypeOption & { layer: string; roleLayers?: Record<string, string> }
/** selectable＝false：整理中的分類（0026）。列出來讓既有的圖徵顯示得出分類，但不能新選 */
/** roles：分類允許的形狀角色（0063，第 2 區的樹） */
/** 整批匯入（0135）：試算、寫入的結果與批次 */
/** action（0136）：new＝新增；update＝外部識別碼對到既有的、會更新；same＝對到了但沒有要改的。conflicts＝人工改過、列為差異的欄位數 */
export type ImportAction = 'new' | 'update' | 'same'
export type ImportCheckResult = {
  row: number; ok: boolean; error?: string; action?: ImportAction; conflicts?: number; id?: number
  dups: { id: number; name: string | null; why: 'shape' | 'ext' }[]
}
export type ImportRowResult = { row: number; ok: boolean; id?: number; error?: string; action?: ImportAction; conflicts?: number }
export type ImportMissing = { n: number; items: { id: number; name: string | null; ext: string }[] }
/** 差異（0136）：path＝name、name_en、exist_from、type、attrs.<欄位編號>、geom；值是 {欄位: 值}（名稱、時間）或值本身（分類、屬性） */
export type ImportConflict = {
  id: number; featureId: number | null; name?: string | null; path: string; status: 'open' | 'take_incoming' | 'keep_current' | 'obsolete'
  current?: unknown; incoming?: unknown; shared?: boolean; kindDiffers?: boolean
  /** 分類屬性的欄位名稱（path 是 attrs.<編號> 時） */
  attrName?: string
}
export type ImportBatch = {
  id: number; createdBy: string; createdAt: string; fileName: string; layerName: string; srid: number; scheme: string | null
  // 0139：staged＝審查開關打開時的匯入（列先暫存）；pending＝等審查；rejected＝待審批次放棄了
  mapping: Record<string, unknown>; nRows: number; status: 'running' | 'done' | 'undone' | 'partly_undone' | 'staged' | 'pending' | 'rejected'
  finishedAt: string | null; undoneAt: string | null; undoneBy: string | null; nOk: number; nFailed: number; nUndone: number; nKept: number
  nNew?: number; nUpdated?: number; nSame?: number; nConflicts?: number
  /** 0139：暫存的列數、還沒結束的待審批次；收尾、撤銷在審查開關打開時送審的那一批 */
  nStaged?: number; reviewBatch?: number | null; review?: { id: number; status: string }
}
export type ImportUndo = ImportBatch & { deleted: number; restored?: number; kept: { row: number; id: number; error: string }[] }
export type ImportProblem = { row: number; status: 'failed' | 'kept'; id?: number; error: string }
export type TypeOption = { code: string; name: string; parent: string | null; allowsFootprint: boolean; allowsSite?: boolean; selectable?: boolean; sort?: number | null; roles?: string[] }
export type StatusOption = { code: string; name: string; visible: boolean }
/** 系統參數（0019 core.app_setting）：personal＝系統預設，編輯者可在 min～max 內自己調 */
export type EditSetting = { value: number; min: number; max: number; unit: string; personal: boolean }
export type EditOptions = {
  types: TypeOption[]; statuses: StatusOption[]; settings?: Record<string, EditSetting>
  /** 改走通用編輯的主要分類底下的分類（0075；0077 起含水系、0079 起含建物）：通用編輯「先選分類再畫」的選單 */
  layerTypes?: LayerTypeOption[]
  /** 哪些編輯圖層之間共端點連動（0079，後台「圖層」分頁設定；同一個圖層內一律連動）。編輯頁 U5b 起讀 */
  layerLinks?: [string, string][]
}
/** 通用編輯一起改的相鄰形狀：同一個圖層、或後台設定成連動的圖層（0079） */
export type LinkedGenericShape = { id: number; featureId: number; baseVersion: number; geometry: Geometry }

/** 拆開：要拆出去的段（線）或塊（面）；geometry＝先在頂點切斷過的整個形狀 */
export type SplitTake = { geomId: number; version: number; parts: number[]; geometry?: Geometry }

/** 參考影像的定位檔（0098；決策紀錄第 35 條 3b2）：系統存的一份（一人一檔一份；時間是 +08:00 的字串）。控制點的型別在編輯頁 georefFile.ts 檢查 */
export type GeorefSaved = {
  kind: 'image' | 'vector'; sha256: string; fileName: string; fileSize: number; width: number | null; height: number | null
  /** 向量檔的檔案資訊（0106）；影像是 null */
  vector?: VectorFileMeta | null
  method: string; points: unknown[]
  /** 目標點的坐標系統（0134）：3826、UTM、3857 */
  srid?: number
  origin: Record<string, unknown> | null; owner: string; createdAt: string; updatedAt: string
  /** 存檔的回應才有（0106）：超過每人保留的份數，自動刪掉的那幾份 */
  evicted?: GeorefEvicted[]
}
export type GeorefEvicted = { kind: 'image' | 'vector'; fileName: string; sha256: string }
/** 向量檔的檔案資訊（0106；決策紀錄第 35 條 3c3）：讀入選項（坐標系統、文字編碼）與各圖層名稱、筆數，取代影像的像素寬高 */
export type VectorFileMeta = { srs: string; encoding: string; layers: { name: string; count: number }[] }
export type GeorefKind = 'image' | 'vector'
/** 清單的一列（0105）：不帶控制點本身，只有點數、啟用的點數 */
export type GeorefSummary = Omit<GeorefSaved, 'points' | 'owner'> & { pointCount: number; enabledCount: number }
/** 存檔送出的內容：origin 沒帶＝不動、null＝清掉、物件＝匯入後記出處 */
export type GeorefSaveInput = Omit<GeorefSaved, 'sha256' | 'origin' | 'owner' | 'createdAt' | 'updatedAt'> & { origin?: Record<string, unknown> | null }
/** 讀入向量檔（後端 backend/src/vector/vectorImport.ts）：坐標系統、屬性文字的編碼、轉出來的圖層 */
// 3c1：local＝沒有坐標（本地坐標）：檔案沒記錄坐標系統的圖層照原值，geojson 是 null（還沒有位置）
/** 3826、4326、3828、UTM（326xx、327xx）或沒有坐標 */
export type ImportSrs = number | 'local'
export type ImportEncoding = 'auto' | 'big5' | 'utf8'
export type ImportFC = { type: 'FeatureCollection'; features: unknown[] }
/** 原檔的欄位定義（GDAL 的型別名稱：String、Integer、Integer64、Real、Date…；subType Boolean 是是否） */
export type ImportField = { name: string; type: string; subType?: string; width?: number; precision?: number }
export type ImportLayer = {
  name: string
  /** 原檔的欄位（向量檔的屬性編輯照它；決策紀錄第 43 條）。舊的後端沒有這一欄 */
  fields?: ImportField[]
  count: number
  sourceCount: number | null
  srsFrom: 'file' | 'chosen' | 'local'
  /** 經緯度（給地圖）；本地坐標的是 null */
  geojson: ImportFC | null
  /** 平面坐標（對位的來源點）：有坐標的是 planeSrid，本地坐標的是檔案的原值；和 geojson 一筆對一筆 */
  plane: ImportFC
  /** plane 的坐標系統：臺灣 3826、其他地方 UTM、跨太寬的 3857（決策紀錄第 1 條 F2）；本地坐標是 null。舊的後端沒有這一欄＝3826 */
  planeSrid?: number | null
}
export type ImportResult = { layers: ImportLayer[]; warnings: string[] }

export class EditApiError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
  /** 別人先改了：要重新載入 */
  get isConflict() {
    return this.status === 409
  }
}

/** 關係樹的一個對象（0061，後端 edit.relation_item）：種類決定圖示與「顯示對象」要讀哪個圖層 */
export type RelationItem = {
  id: number
  name: string | null
  status: string
  statusName: string | null
  version: number
  typeCode: string | null
  typeName: string | null
  kind: 'landmark' | 'building' | 'water' | 'transport' | 'other'
  relId?: number
  relType?: string
  dir?: 'out' | 'in'
  validFrom?: string | null
  validTo?: string | null
  review?: string
}
/** 用編號找到的一筆（0065，edit.locate_feature）：任何狀態都找得到；位置是經緯度，沒有形狀時是 null */
export type Located = RelationItem & {
  /** 0070：沒有幾何的圖徵（位置、外接範圍取成員） */
  noGeom: boolean
  duplicateOf: { id: number; name: string | null } | null
  mergedInto: { id: number; name: string | null } | null
  lon: number | null
  lat: number | null
  bbox: [number, number, number, number] | null
}
/** 一筆圖徵的關係樹（0061，屬性頁籤第 3 區） */
export type Relations = {
  self: RelationItem
  locatedIn: RelationItem[]
  occupants: RelationItem[]
  parents: RelationItem[]
  children: RelationItem[]
  history: RelationItem[]
}
/** 從建物解除坐落於的地標（帶那一筆的版本號；0080 起由通用的改基本資料帶） */
export type VersionedId = { id: number; baseVersion: number }
/**
 * 一個形狀（0063，edit.feature_shapes）：typeCode 是有效分類（沒設時沿用主分類，ownType＝false）；size 是面積 m² 或長度 m；bbox 是經緯度。
 * at（0086）：「顯示對象」移到的點（經緯度，在形狀上：線取沿線中點、面取面上的點）；0086 以前的後端沒有
 */
export type Shape = {
  geomId: number; role: string; roleName: string; asShape: boolean; typeCode: string | null; ownType: boolean
  kind: 'pt' | 'ln' | 'ar'; parts: number; size: number | null; bbox: [number, number, number, number]; at?: [number, number]
  /** 0088：這一筆畫不畫這個形狀（共用的路口面在道路底下 false）、還有誰連結它（畫它的那筆排前面）；0088 以前的後端沒有 */
  drawn?: boolean; sharedWith?: SharedWith[] | null
}
/** 共用同一個形狀的另一筆（0088）；drawn＝地圖上由它畫（只有形狀樹的 sharedWith 帶） */
export type SharedWith = { id: number; name: string | null; drawn?: boolean }
/**
 * 共用的面（0088，決策紀錄第 36 條 T2b，使用者 2026-11-11）：道路底下的路口面只能看（不由這一筆畫）；
 * 回傳畫它的那一筆（按一下換選它），不是共用的、或由這一筆畫的回 null
 */
export function sharedOwner(s: Pick<Shape, 'drawn' | 'sharedWith'>): SharedWith | null {
  if (s.drawn !== false) return null
  return s.sharedWith?.find((x) => x.drawn) ?? s.sharedWith?.[0] ?? null
}
/** 共用的面不能做形狀操作（截斷、接合、合併面、併成多塊、拆開、拿掉；資料庫 edit.check_not_shared 也擋） */
export function isSharedShape(s: Pick<Shape, 'sharedWith'> | Pick<GenericShapeProps, 'sharedWith'>): boolean {
  return (s.sharedWith?.length ?? 0) > 0
}
/** 切路口的預覽或結果（0088）：路口面（經緯度）、連結它的道路 */
export type JunctionInfo = {
  id: number; name: string | null; version: number; geomId: number; area: number; face: Geometry
  roads: { id: number; name: string | null; typeName: string | null }[]
}
/**
 * 「顯示對象」移到哪裡（使用者 2026-11-10）：形狀上的點（at）；沒有 at（0086 以前的後端）才退回外接範圍的中心。
 * 外接範圍的中心不一定在形狀上：彎曲的路（中區建國路）會落在形狀外面
 */
export function shapeShowAt(s: Pick<Shape, 'at' | 'bbox'>): [number, number] {
  if (s.at) return s.at   // 改壞時拿掉這一行
  const [x0, y0, x1, y1] = s.bbox
  return [(x0 + x1) / 2, (y0 + y1) / 2]
}

/** 系統圖徵匯出的筆數（0112）：layers 的 key 是「圖層:點線面」；fields 是符合的圖徵用到的分類屬性欄位 */
export type FeatureExportCount = {
  layers: { key: string; count: number }[]; total: number; features: number
  fields: { id: number; name: string; dataType: string; ownerName: string }[]
}

/** 一筆的機敏狀態與原因（0117；決策紀錄第 44 條 P2）：mark＝自己標了；effective＝最後算出來是不是機敏；types、layers＝因為哪些分類、圖層 */
export type FeatureSensitive = { mark: boolean; effective: boolean; types: { code: string; name: string }[]; layers: { code: string; name: string }[] }

export function createEditApi(f: typeof fetch = (...a) => fetch(...a)) {
  async function call<T>(url: string, init: RequestInit = {}): Promise<T> {
    const res = await f(url, {
      credentials: 'same-origin',
      cache: 'no-store',
      ...init,
      headers: init.headers ?? (init.body ? { 'Content-Type': 'application/json' } : undefined),
    })
    if (!res.ok) {
      let message = t('common.error', { status: res.status })
      try {
        message = serverText(((await res.json()) as { message?: string }).message ?? message)
      } catch {
        // 不是 JSON（nginx 的錯誤頁）：用預設訊息
      }
      throw new EditApiError(message, res.status)
    }
    return (await res.json()) as T
  }
  const send = async <T>(method: string, url: string, body?: unknown) => {
    // 審查流程（R3）：存檔成功就通知「審查」分頁重新讀自己的批次（審查的動作本身不算）；
    // 被 409 擋下也通知（P3）：可能是草稿和正式資料衝突，要讓編輯者看到怎麼處理
    const tell = (name: string) => {
      if (!url.startsWith('/api/edit/review/') && typeof window !== 'undefined') window.dispatchEvent(new Event(name))
    }
    try {
      const r = await call<T>(url, { method, body: body === undefined ? undefined : JSON.stringify(body) })
      tell(EDIT_SAVED_EVENT)
      return r
    } catch (e) {
      if (e instanceof EditApiError && e.isConflict) tell(EDIT_BLOCKED_EVENT)
      throw e
    }
  }
  /**
   * 送 JSON、回檔案（向量檔輸出、系統圖徵匯出）。warnings：GDAL 的警告（文字被截、編碼轉不過去等），
   * 後端放在 X-Fgis-Warnings（URL 編碼的 JSON 陣列）
   */
  async function download(url: string, body: unknown): Promise<{ blob: Blob; warnings: string[] }> {
    const res = await f(url, {
      method: 'POST', credentials: 'same-origin', cache: 'no-store', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
    })
    if (!res.ok) {
      let message = t('common.error', { status: res.status })
      try {
        message = serverText(((await res.json()) as { message?: string }).message ?? message)
      } catch {
        // 不是 JSON（nginx 的錯誤頁，例如太大的 413）：用預設訊息
      }
      throw new EditApiError(message, res.status)
    }
    let warnings: string[] = []
    try {
      const h = res.headers.get('X-Fgis-Warnings')
      if (h) warnings = (JSON.parse(decodeURIComponent(h)) as unknown[]).filter((x): x is string => typeof x === 'string').map(serverText)
    } catch {
      // 標頭壞了：當作沒有警告
    }
    return { blob: await res.blob(), warnings }
  }

  return {
    options: () => call<EditOptions>('/api/edit/options').then(localizeEditOptions),
    /**
     * 新增沒有幾何的圖徵（0078 起是通用的新增，noGeom＝true）：child＝同時以 Group 收這一筆（關係的「新增沒有形狀的上級」），要帶它的版本號。
     * 讀、改、刪除用通用的 getFeature、updateFeature、removeFeature
     */
    createBare: (name: string, typeCode: string, child?: { id: number; version: number }) =>
      send<EditFeature<BareProps>>('POST', '/api/edit/features', {
        name, shortName: null, typeCode, extraTypes: [], status: 'active', noGeom: true,
        ...(child ? { childId: child.id, childVersion: child.version } : {}),
      }),
    /** 關係樹（0061）：任何種類的圖徵，以圖徵的 id 讀 */
    relations: (id: number) => call<Relations>(`/api/edit/features/${id}/relations`),
    /** Group 的加入與解除（0061）：id 是面板上的這一筆；role＝parent 時 otherId 是它的父圖徵，child 時是它的子圖徵 */
    setGroup: (id: number, baseVersion: number, otherId: number, role: 'parent' | 'child', on: boolean) =>
      send<Relations>('POST', `/api/edit/features/${id}/group`, { baseVersion, otherId, role, on }),
    /** 標為重複：id 是多的那一筆、keepId 是保留的那一筆；取消重複（0061） */
    markDuplicate: (id: number, baseVersion: number, keepId: number) =>
      send<Relations>('POST', `/api/edit/features/${id}/duplicate`, { baseVersion, keepId }),
    unmarkDuplicate: (id: number, baseVersion: number) => send<Relations>('POST', `/api/edit/features/${id}/unduplicate`, { baseVersion }),
    // 整筆的合併面、併成多塊與建物的拆開（0068、0069）：0080 拿掉，建物改用下面通用的 pairShapes、splitShapes
    /** 讀入向量檔（決策紀錄第 17 條 2026-10-20 補充）：後端用 GDAL 轉成經緯度的 GeoJSON，只在這次編輯用（不存） */
    importVector: (file: File, srs: ImportSrs, encoding: ImportEncoding) =>
      call<ImportResult>(`/api/edit/vector-import?${new URLSearchParams({ name: file.name, srs: String(srs), encoding })}`,
        { method: 'POST', body: file, headers: { 'Content-Type': 'application/octet-stream' } }),
    /**
     * 輸出向量檔（決策紀錄第 43 條）：送要輸出的圖徵與欄位，後端用 GDAL 轉檔回傳檔案內容。
     * warnings：GDAL 的警告（文字被截、編碼轉不過去等），後端放在 X-Fgis-Warnings（URL 編碼的 JSON 陣列）
     */
    exportVector: (body: unknown) => download('/api/edit/vector-export', body),
    /** 系統圖徵匯出（0112；開發期程第 12 項）：各圖層筆數與用到的分類屬性欄位（對話窗用） */
    featureExportCount: (body: unknown) => send<FeatureExportCount>('POST', '/api/edit/feature-export', { ...(body as object), mode: 'count' }),
    /** 系統圖徵匯出：後端從資料庫取出、轉檔回傳（同 exportVector 的檔案與警告） */
    featureExport: (body: unknown) => download('/api/edit/feature-export', { ...(body as object), mode: 'export' }),
    // 向量檔整批匯入成系統圖徵（0135；決策紀錄第 48 條）
    importCheck: (srid: number, scheme: string | null, rows: ImportRow[]) =>
      send<{ results: ImportCheckResult[] }>('POST', '/api/edit/import/check', { srid, scheme, rows }).then((r) => r.results),
    importBegin: (b: { fileName: string; layerName: string; sha256: string | null; srid: number; scheme: string | null; mapping: unknown; nRows: number }) =>
      send<{ id: number }>('POST', '/api/edit/import/batches', b).then((r) => r.id),
    importRows: (id: number, rows: ImportRow[]) =>
      send<{ results: ImportRowResult[] }>('POST', `/api/edit/import/batches/${id}/rows`, { rows }).then((r) => r.results),
    importFinish: (id: number) => send<{ batch: ImportBatch }>('POST', `/api/edit/import/batches/${id}/finish`, {}).then((r) => r.batch),
    importUndo: (id: number) => send<{ batch: ImportUndo }>('POST', `/api/edit/import/batches/${id}/undo`, {}).then((r) => r.batch),
    importBatches: () => call<{ batches: ImportBatch[] }>('/api/edit/import/batches').then((r) => r.batches),
    importProblems: (id: number) => call<{ problems: ImportProblem[] }>(`/api/edit/import/batches/${id}/problems`).then((r) => r.problems),
    /** 新版沒有、系統裡還有的（0136）：exts＝這次檔案裡全部的外部識別碼 */
    importMissing: (scheme: string, exts: string[]) => send<{ missing: ImportMissing }>('POST', '/api/edit/import/missing', { scheme, exts }).then((r) => r.missing),
    importConflicts: (id: number) => call<{ conflicts: ImportConflict[] }>(`/api/edit/import/batches/${id}/conflicts`).then((r) => r.conflicts),
    importResolve: (id: number, ids: number[], take: boolean) =>
      send<{ results: { id: number; ok: boolean; error?: string }[]; review?: { id: number; status: string } }>('POST', `/api/edit/import/batches/${id}/resolve`, { ids, take }),
    /** 自己存過的定位檔（依 SHA-256）；沒有回 null */
    georef: (sha256: string, kind: GeorefKind = 'image') => call<{ record: GeorefSaved | null }>(`/api/edit/georef/${sha256}?kind=${kind}`).then((r) => r.record),
    /** 存定位檔（自己的一份；同一個檔再存是更新） */
    saveGeoref: (sha256: string, body: GeorefSaveInput) => send<{ record: GeorefSaved }>('PUT', `/api/edit/georef/${sha256}`, body).then((r) => r.record),
    /** 0105：自己存過的定位檔（新的在前） */
    georefList: (kind: GeorefKind = 'image') => call<{ records: GeorefSummary[] }>(`/api/edit/georef?kind=${kind}`).then((r) => r.records),
    /** 0105：刪除自己的一份（沒有或不是自己的：404） */
    deleteGeoref: (sha256: string, kind: GeorefKind = 'image') => send<{ deleted: boolean }>('DELETE', `/api/edit/georef/${sha256}?kind=${kind}`).then((r) => r.deleted),
    /** 使用中的 Group 子圖徵（父圖徵要歇業前列出；0058 起由設施分區改成 Group；0083 起任何種類都走 /api/edit/features） */
    parts: (id: number) => call<{ parts: { id: number; name: string | null }[] }>(`/api/edit/features/${id}/parts`).then((r) => r.parts),
    /** 父圖徵與子圖徵一起結束（各自依主要分類：地標歇業）：partIds 是編輯者看過、確認的清單 */
    closeWithParts: (id: number, baseVersion: number, partIds: number[]) =>
      send<EditFeature<GenericProps>>('POST', `/api/edit/features/${id}/close-with-parts`, { baseVersion, partIds }),
    /** 分類屬性（0043）：各分類路徑上的欄位與值（任何狀態的圖徵） */
    /** 一筆圖徵的形狀（0063，第 2 區的樹） */
    shapes: (id: number) => call<{ shapes: Shape[] }>(`/api/edit/features/${id}/shapes`).then((r) => r.shapes),
    /** 用編號找一筆（0065，搜尋框的「#編號」）：找不到時丟 404 */
    locate: (id: number) => call<Located>(`/api/edit/features/${id}/locate`),
    featureAttrs: (id: number) => call<{ classes: ClassAttrs[] }>(`/api/edit/features/${id}/attrs`).then((r) => localizeClasses(r.classes)),
    // 逐筆的機敏標記（0117）：編輯者看得到狀態，改要進階編輯者（edit_r；後端與資料庫擋）
    featureSensitive: (id: number) => call<FeatureSensitive>(`/api/edit/features/${id}/sensitive`),
    setFeatureSensitive: (id: number, on: boolean) => send<FeatureSensitive>('PUT', `/api/edit/features/${id}/sensitive`, { on }),
    /** 改一條分類路徑的屬性；expected 是載入時看到的值（別人在這之間改過就 409，整批不寫） */
    patchAttrs: (id: number, p: AttrPatch) => send<{ attrs: Record<string, AttrValue> }>('PATCH', `/api/edit/features/${id}/attrs`, p).then((r) => r.attrs),
    // ---------------------------------------------------------------- 通用編輯（全面整合 U2；後端 generic.ts）
    /**
     * 幾個圖層範圍內的形狀，一次讀完（layers＝圖層代碼）。
     * truncated：形狀太多、只給了靠近中心的那些的圖層與總數（0143）
     */
    listShapes(layers: string[], bbox: [number, number, number, number], inactive: boolean) {
      const q = new URLSearchParams({ layer: layers.join(','), bbox: bbox.map((v) => v.toFixed(6)).join(',') })
      if (inactive) q.set('inactive', '1')
      return call<{ features: EditFeature<GenericShapeProps>[]; truncated: { layer: string; total: number }[] }>(`/api/edit/shapes?${q}`)
    },
    getShape: (id: number, featureId: number) => call<EditFeature<GenericShapeProps>>(`/api/edit/shapes/${id}?featureId=${featureId}`),
    getFeature: (id: number) => call<EditFeature<GenericProps>>(`/api/edit/features/${id}`),
    /** 新增一筆：帶第一個形狀（role 依點線面與分類）；linked：吸附到相鄰形狀的邊上加的頂點（0080，建物原本就有） */
    createFeature: (input: GenericForm, role: string, geometry: Geometry, linked?: LinkedGenericShape[]) =>
      send<EditFeature<GenericProps>>('POST', '/api/edit/features', { ...input, role, geometry, ...(linked?.length ? { linked } : {}) }),
    /**
     * 改基本資料與分類；shapeZoom 只有給了才送。unlinkOccupants：一起解除坐落於這一筆的地標（0061；0080 由建物的存檔搬過來）
     */
    updateFeature: (id: number, baseVersion: number, input: GenericForm & { shapeZoom?: number | null }, unlinkOccupants?: VersionedId[]) =>
      send<EditFeature<GenericProps>>('PUT', `/api/edit/features/${id}`, { ...input, baseVersion, ...(unlinkOccupants?.length ? { unlinkOccupants } : {}) }),
    /** 刪除＝改成這個主要分類結束時的狀態（資料保留） */
    removeFeature: (id: number, baseVersion: number) => send<EditFeature<GenericProps>>('DELETE', `/api/edit/features/${id}?baseVersion=${baseVersion}`),
    /** 給一筆加一個形狀：baseVersion 是圖徵的版本號；linked 同新增 */
    addShape: (featureId: number, baseVersion: number, role: string, geometry: Geometry, linked?: LinkedGenericShape[]) =>
      send<EditFeature<GenericShapeProps>>('POST', `/api/edit/features/${featureId}/shapes`, { baseVersion, role, geometry, ...(linked?.length ? { linked } : {}) }),
    /** 改一個形狀：baseVersion 是形狀的版本號；linked 是同一圖層裡共端點一起移動的形狀 */
    /** asShape：只有中心線能標單線（23-3 的單線勾選，0085 起交通也用）；沒帶＝不改 */
    updateShape: (id: number, u: { featureId: number; baseVersion: number; geometry: Geometry; asShape?: boolean; linked?: LinkedGenericShape[] }) =>
      send<EditFeature<GenericShapeProps>>('PUT', `/api/edit/shapes/${id}`, u.linked?.length ? u : { ...u, linked: undefined }),
    /** 拿掉一個形狀（最後一個不能拿掉）：圖徵、形狀的版本號都帶 */
    removeShape: (id: number, featureId: number, baseVersion: number, geomVersion: number) =>
      send<EditFeature<GenericProps>>('DELETE', `/api/edit/shapes/${id}?featureId=${featureId}&baseVersion=${baseVersion}&geomVersion=${geomVersion}`),
    // 形狀操作（全面整合 U3，0076）：依點線面，不依種類
    /** 截斷線：baseVersion 是形狀的版本號；回傳新的一筆 */
    cutShape: (id: number, featureId: number, baseVersion: number, keep: Geometry, take: Geometry) =>
      send<EditFeature<GenericProps>>('POST', `/api/edit/shapes/${id}/cut`, { featureId, baseVersion, keep, take }),
    /** 接合兩條線：baseVersion、otherVersion 是形狀的；keepBaseVersion、dropBaseVersion 是兩筆圖徵的（同一筆時相同） */
    joinShapes: (id: number, j: { featureId: number; baseVersion: number; otherId: number; otherFeatureId: number; otherVersion: number
      geometry: Geometry; keepBaseVersion: number; dropBaseVersion: number }) =>
      send<EditFeature<GenericProps>>('POST', `/api/edit/shapes/${id}/join`, j),
    /** 合併面（merge）、併成多塊（collect）：baseVersion、otherVersion 是兩筆圖徵的；回傳搬過來的坐落於筆數 */
    pairShapes: (mode: 'merge' | 'collect', id: number, p: { featureId: number; baseVersion: number; otherId: number; otherFeatureId: number; otherVersion: number }) =>
      send<{ movedLocatedIn: number }>('POST', `/api/edit/shapes/${id}/${mode === 'merge' ? 'merge-area' : 'collect'}`, p),
    /** 拆開：選的段（塊）變成新的一筆；回傳新的一筆 */
    splitShapes: (featureId: number, baseVersion: number, take: SplitTake[]) =>
      send<EditFeature<GenericProps>>('POST', `/api/edit/features/${featureId}/split`, { baseVersion, take }),
    // 切路口（0088，T2b）：先預覽再確認；at＝交會點 [經度, 緯度]
    /** 預覽：資料庫切了、讀出路口面與道路就退回（不留資料） */
    previewJunction: (at: [number, number]) => send<JunctionInfo>('POST', '/api/edit/junctions/preview', { at }),
    /** 確認：送回預覽看到的道路與路口面，切出來不一樣（預覽之後被改過）會被擋 */
    cutJunction: (at: [number, number], preview: JunctionInfo) =>
      send<JunctionInfo>('POST', '/api/edit/junctions', { at, expect: { roads: preview.roads.map((r) => r.id), face: preview.face } }),
    // 審查流程（0137、R3；決策紀錄第 49 條）
    /** 開關是否打開、自己還沒結束的批次（含操作清單） */
    reviewMine: () => call<{ enabled: boolean; mine: { batch: ReviewBatch; ops: ReviewOp[] } | null; imports?: ReviewBatch[] }>('/api/edit/review/mine'),
    reviewAct: (id: number, act: 'submit' | 'withdraw' | 'discard', note?: string) =>
      send<ReviewBatch>('POST', `/api/edit/review/${id}/${act}`, act === 'submit' ? { note: note ?? null } : undefined),
    /** 移除第 seq 次起的修改（0144；衝突時用） */
    reviewDrop: (id: number, seq: number) => send<ReviewBatch>('POST', `/api/edit/review/${id}/drop`, { seq }),
    reviewQueue: () => call<{ batches: ReviewBatch[] }>('/api/edit/review/queue').then((r) => r.batches),
    reviewOps: (id: number) => call<{ ops: ReviewOp[] | null }>(`/api/edit/review/${id}/ops`).then((r) => r.ops ?? []),
    reviewDiff: (id: number) => call<{ features: ReviewFeatureDiff[]; truncated: boolean }>(`/api/edit/review/${id}/diff`),
    reviewReturn: (id: number, reason: string) => send<ReviewBatch>('POST', `/api/edit/review/${id}/return`, { reason }),
    reviewApprove: (id: number) => send<{ ok: boolean; error?: string; batch?: ReviewBatch }>('POST', `/api/edit/review/${id}/approve`),
  }
}

/** 存檔成功時發出（審查分頁聽它重新讀自己的批次） */
export const EDIT_SAVED_EVENT = 'fgis:edit-saved'
/** 存檔被 409 擋下時發出（草稿可能和正式資料衝突；審查分頁聽它重新讀） */
export const EDIT_BLOCKED_EVENT = 'fgis:edit-blocked'

export type ReviewStatus = 'draft' | 'submitted' | 'returned' | 'approving' | 'approved' | 'discarded'
export type ReviewBatch = {
  id: number; editor: string; status: ReviewStatus; note: string | null; nOps: number; sensitive: boolean
  createdAt: string; updatedAt: string; submittedAt: string | null; reviewedBy: string | null; reviewedAt: string | null; returnReason: string | null
  /** 0139：edit＝編輯者的草稿；import＝匯入、撤銷匯入、處理差異（自成一批直接送審；note 是檔名） */
  kind?: 'edit' | 'import'; importBatch?: number | null
  /** 0144：草稿和正式資料衝突（第幾次修改、原因）。這時地圖讀到的是正式資料，存檔與送審都會被擋 */
  conflict?: ReviewConflict | null
}
export type ReviewConflict = { seq: number | null; error: string }
export type ReviewOp = { seq: number; label: string; features: number[]; sensitive: boolean; createdAt: string }
/** 一個圖徵在某一刻：基本資料（GeoJSON Feature，幾何 null）、形狀、分類屬性；不存在或看不到時 null */
export type ReviewFeatureState = { feature: EditFeature<GenericProps>; shapes: EditFeature<GenericShapeProps>[]; attrs: ClassAttrs[] | null } | null
/** mergedInto：這一批把它併進哪一筆（接合、合併面；after 是 null 時才有） */
export type ReviewFeatureDiff = { id: number; before: ReviewFeatureState; after: ReviewFeatureState; mergedInto?: { id: number; name: string | null } }

// ---------------------------------------------------------------- 表單

/** 通用編輯的表單（全面整合 U2）：基本資料與分類；換成面的級別只有讀到值的才帶（0052） */
export function emptyGeneric(typeCode = ''): GenericForm {
  return { name: '', shortName: '', nameEn: '', typeCode, extraTypes: [], status: 'active', existFrom: null, existFromPrec: null, existTo: null, existToPrec: null }
}
export function genericForm(p: GenericProps): GenericForm {
  return {
    name: p.name ?? '', shortName: p.shortName ?? '', nameEn: p.nameEn ?? '', typeCode: p.typeCode, extraTypes: [...(p.extraTypes ?? [])], status: p.status,
    existFrom: p.existFrom ?? null, existFromPrec: p.existFromPrec ?? null, existTo: p.existTo ?? null, existToPrec: p.existToPrec ?? null,
    ...(p.shapeZoom !== undefined ? { shapeZoom: p.shapeZoom } : {}),
    // 坐落於（0082）：只有地標才帶（其他種類不送，後端就不動）
    ...(p.mainCode === 'LMK' ? { locatedIn: p.locatedIn ?? null } : {}),
  }
}
/** 空字串送 null（清空） */
export function genericInput(f: GenericForm): GenericForm {
  const b = (s: string | null) => (s === null || s.trim() === '' ? null : s)
  return { ...f, name: b(f.name), shortName: b(f.shortName), ...(f.nameEn !== undefined ? { nameEn: b(f.nameEn) } : {}) }
}
/** 一個圖層、某一種形狀（點線面）能選的分類：分類允許那一種形狀的角色；回傳分類與它在這一種形狀用的角色 */
export function layerTypeChoices(types: LayerTypeOption[] | undefined, layer: string, dim: Dim): { type: LayerTypeOption; role: string }[] {
  const out: { type: LayerTypeOption; role: string }[] = []
  for (const t of types ?? []) {
    if (t.layer !== layer || t.selectable === false) continue
    const role = (t.roles ?? []).find((r) => ROLE_DIM[r] === dim)
    if (role) out.push({ type: t, role })
  }
  return out
}

/** 沒有幾何的圖徵的表單（0071）：同水系的基本資料與分類 */
export type BareForm = BareInput
export function bareForm(p: BareProps): BareForm {
  return {
    name: p.name ?? '', shortName: p.shortName ?? '', typeCode: p.typeCode, extraTypes: [...(p.extraTypes ?? [])], status: p.status,
    existFrom: p.existFrom ?? null, existFromPrec: p.existFromPrec ?? null, existTo: p.existTo ?? null, existToPrec: p.existToPrec ?? null,
  }
}
/** 空字串送 null（清空；名稱不能清空由資料庫擋並說明） */
export function bareInput(f: BareForm): BareInput {
  const b = (s: string | null) => (s === null || s.trim() === '' ? null : s)
  return { ...f, name: b(f.name), shortName: b(f.shortName) }
}

/**
 * 建物名稱與坐落於它的地標名稱相同（台、臺視為相同；決策紀錄第 27 條）：名稱放在地標上，建物不填。
 * 只提示、不擋；0055 轉換時已清空既有的同名建物名稱
 */
export function sameName(a: string | null | undefined, b: string | null | undefined): boolean {
  // i18n-ok: 名稱比對的正規化（台／臺視為相同）
  const n = (s: string | null | undefined) => (s ?? '').trim().replace(/台/g, '臺')
  return n(a) !== '' && n(a) === n(b)
}

/** 英文介面：分類、狀態的名稱換成英文（0109；沒有英文的照中文） */
export function localizeEditOptions(o: EditOptions): EditOptions {
  return {
    ...o,
    types: o.types.map((ty) => ({ ...ty, name: dbName('types', ty.code, ty.name) })),
    statuses: o.statuses.map((s) => ({ ...s, name: dbName('statuses', s.code, s.name) })),
    layerTypes: o.layerTypes?.map((ty) => ({ ...ty, name: dbName('types', ty.code, ty.name) })),
  }
}

/** 分類選單：依代碼階層縮排顯示（「生活機能設施及機構 › 便利商店」） */
export function typeLabel(types: TypeOption[], code: string): string {
  const byCode = new Map(types.map((t) => [t.code, t]))
  const names: string[] = []
  for (let t = byCode.get(code); t; t = t.parent ? byCode.get(t.parent) : undefined) {
    if (t.code !== 'LMK') names.unshift(t.name)
  }
  return names.join(' › ') || code
}

/**
 * 分類選單的順序與縮排（0031 起代碼與階層脫鉤：只看 parent，不看代碼切段）。
 * 由上而下、同一層依 sort 再依代碼；depth：最上層「地標」底下的大類為 0
 */
export function typeOrder(types: TypeOption[]): { code: string; depth: number }[] {
  const codes = new Set(types.map((t) => t.code))
  const kids = new Map<string | null, TypeOption[]>()
  for (const t of types) {
    const p = t.parent && codes.has(t.parent) ? t.parent : null
    kids.set(p, [...(kids.get(p) ?? []), t])
  }
  const cmp = (a: TypeOption, b: TypeOption) => (a.sort ?? 1e9) - (b.sort ?? 1e9) || a.code.localeCompare(b.code)
  const out: { code: string; depth: number }[] = []
  const seen = new Set<string>()
  const walk = (p: string | null, d: number) => {
    for (const t of [...(kids.get(p) ?? [])].sort(cmp)) {
      if (seen.has(t.code)) continue
      seen.add(t.code)
      out.push({ code: t.code, depth: d })
      walk(t.code, d + 1)
    }
  }
  walk(null, -1)
  return out.filter((x) => x.depth >= 0)
}
