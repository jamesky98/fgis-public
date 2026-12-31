// 後台（決策紀錄第 19 條）：帳號管理、系統參數、重要地標（原名精選地標）。路由在 app.ts 的 /api/admin/，只有管理者。
// 規則的唯一真相在資料庫（migration 0015 的 CHECK、0023 的保護觸發器與 admin.* 函式）；這裡只做格式檢查，
// 讓錯誤訊息早一點、清楚一點，並把資料庫的錯誤轉成 HTTP 狀態碼。
import { randomBytes } from 'node:crypto'
import pg from 'pg'
import { isGrantable, type Permission } from '../auth/roles.js'
import { nameEnArg, nameEnOf } from '../i18n/nameEn.js'
import { okLat, okLon } from '../crs.js'
import { sanitizeSvg } from '../style/svg.js'

export class AdminError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

export type AdminUser = {
  id: number
  username: string
  displayName: string
  /** 確認過的 email、待確認的（0125） */
  email: string | null
  emailPending: string | null
  /** 所屬的群組 id（0115） */
  groups: number[]
  /** 有效權限（展開後） */
  permissions: string[]
  status: 'active' | 'disabled'
  mustChangePassword: boolean
  failedCount: number
  lockedUntil: string | null
  lastLoginAt: string | null
  createdAt: string
  updatedAt: string
  updatedBy: string | null
}

export type Setting = {
  key: string
  value: number
  minValue: number
  maxValue: number
  unit: string
  scope: 'system' | 'personal'
  description: string
  updatedAt: string
  updatedBy: string | null
}

/** 問題種類（0024）：hidden 地圖上看不到、later 比分類設定還晚、no_effect 與分類設定相同或沒填 */
export const FEATURED_ISSUES = ['hidden', 'later', 'no_effect'] as const
export type FeaturedIssue = (typeof FEATURED_ISSUES)[number]

export type Featured = {
  featureId: number
  name: string | null
  typeCode: string | null
  typeName: string | null
  status: string
  countyName: string | null
  townName: string | null
  minZoom: number | null
  labelMinZoom: number | null
  defaultMinZoom: number | null
  defaultLabelMinZoom: number | null
  reason: string
  issue: FeaturedIssue | null
  lon: number | null
  lat: number | null
  /** 打開依密度時分類的最晚級、名稱最晚級（問題種類和它比；關閉、不依密度時是 null；0095） */
  densityMaxZoom: number | null
  densityLabelMaxZoom: number | null
}

export type FeaturedQuery = {
  county: string | null
  town: string | null
  q: string | null
  /** any＝任何問題 */
  issue: FeaturedIssue | 'any' | null
  sort: 'zoom' | 'name' | 'area'
  limit: number
  offset: number
}

/** 點到圖磚上的地標時的簡要資料（0025 admin.landmark_brief） */
export type LandmarkBrief = { featureId: number; name: string | null; typeName: string | null; minZoom: number | null; labelMinZoom: number | null; featured: boolean }

export type FeaturedArea = { countyCode: string; countyName: string; townCode: string; townName: string; n: number; nIssues: number; crowded: boolean }
/** 太擠（0095；決策紀錄第 38 條「D2 的決定」）：crowded_cell 一格被重要地標占滿、crowded_close 兩個貼太近；筆數是群數 */
export const CROWDED_KINDS = ['crowded_cell', 'crowded_close'] as const
export type CrowdedKind = (typeof CROWDED_KINDS)[number]
export type FeaturedIssueSummary = { kind: FeaturedIssue | CrowdedKind; n: number; towns: string[] | null }
/** 太擠的一群：哪一級、哪幾筆、群的中心 */
export type FeaturedCrowd = { kind: CrowdedKind; zoom: number; featureIds: number[]; names: string[]; townCodes: string[]; lon: number; lat: number }

/** 依密度決定出現級（0093、0095；決策紀錄第 38 條） */
export const DENSITY_PARAM_KEYS = ['grid_px', 'grid_icons', 'grid_chars', 'label_px', 'dist_px'] as const
export type DensityParams = Partial<Record<(typeof DENSITY_PARAM_KEYS)[number], number>>
export type DensityRun = {
  id: number; algo: number; params: DensityParams; source: string; scopeIds: number | null
  startedAt: string; finishedAt: string | null; nItems: number | null; nChanged: number | null; actor: string
  note: string | null
}
export type DensityStatus = {
  algo: number
  params: DensityParams
  settings: { key: string; value: number; minValue: number; maxValue: number; unit: string; description: string; updatedAt: string; updatedBy: string | null }[]
  needsRecompute: boolean
  reasons: string[]
  lastFull: { id: number; algo: number; source: string; startedAt: string; finishedAt: string; nItems: number; nChanged: number; actor: string } | null
  results: number
  zoom: { z: number; icons: number; labels: number }[]
  /** 自動重算的狀態（0096） */
  auto?: Record<string, unknown>
}
export type DensityPreview = {
  algo: number; params: DensityParams; items: number; computed: number; changed: number
  earlier: number; later: number; labelEarlier: number; labelLater: number; seconds: number
  zoom: { z: number; iconsNow: number; iconsNew: number; labelsNow: number; labelsNew: number }[]
  changes: { id: number; name: string | null; typeName: string | null; townName: string | null; minNow: number; minNew: number; labelNow: number; labelNew: number }[]
}
/** 分類的範圍；三個都是 null＝回到預設公式 */
export type DensityRange = { autoMinZoom: number | null; autoMaxZoom: number | null; autoLabelMaxZoom: number | null }

/** 分類（0026、0027；決策紀錄第 19 條補充「後台第 2 階段」） */
export type TypeDisplay = {
  role: string; minZoom: number; maxZoom: number; labelMinZoom: number | null; sortKey: number; definedAt: string; own: boolean
  /** 依密度的最早級、最晚級、名稱最晚級（0093；不依密度的是 null） */
  autoMinZoom: number | null; autoMaxZoom: number | null; autoLabelMaxZoom: number | null
}
export type TypeRow = {
  code: string
  parentCode: string | null
  nameZh: string
  nameEn: string | null
  state: 'active' | 'sorting' | 'retired'
  mapHidden: boolean
  hiddenBy: string | null
  sortOrder: number | null
  note: string | null
  defaultLink: string
  allowedGeom: string[]
  nPrimary: number
  nSecondary: number
  nMappings: number
  aliases: string[]
  display: TypeDisplay[]
}
export type TypeInfo = { nameZh: string; nameEn: string | null; sortOrder: number | null; note: string | null }
export type DisplayInput = { minZoom: number; maxZoom: number; labelMinZoom: number | null; sortKey: number }
export type MergePreview = { from: string; to: string; primary: number; secondary: number; both: number; mappings: number; geomConflicts: number; problems: string[] }
export type TypeFeature = { featureId: number; name: string | null; status: string; isPrimary: boolean; otherTypes: string[]; townName: string | null }

/** 樣式（0030；決策紀錄第 19 條補充「後台第 3 階段」） */
export type StyleRow = {
  styleKey: string
  kind: 'fill' | 'line' | 'symbol'
  style: Record<string, unknown>
  version: number
  updatedAt: string
  updatedBy: string | null
  usedBy: { code: string; name: string; role: string }[]
}

/** 點圖示（0048；SVG 由後端清理過，單色：前端以樣式的 color 上色） */
export type IconRow = { iconKey: string; nameZh: string; svg: string; version: number; updatedAt: string; updatedBy: string | null; usedBy: string[] }

/** 圖層（0072；決策紀錄第 33 條）：order 是套疊順序（大者在上） */
export type MapLayerRow = { code: string; name: string; nameEn: string | null; order: number; defaultOn: boolean; builtin: boolean; active: boolean; updatedAt: string; updatedBy: string | null }
/** 主要分類指到哪個圖層：builtin＝地標、建物、交通、水系（內建的圖層畫，不能改）；layer 為 null＝沒有圖層，地圖上看不到 */
export type MainLayerRow = { code: string; name: string; nameEn: string | null; builtin: boolean; layer: string | null; nFeatures: number }
/** 圖層之間的共端點連動（0079）：可以設定的編輯圖層，與目前打開的每一對（a < b） */
export type LayerLinks = { layers: { code: string; name: string }[]; links: { a: string; b: string; updatedAt: string; updatedBy: string | null }[] }

export type NewUser = { username: string; displayName: string; groups: number[] }
export type UserPatch = { displayName?: string; groups?: number[]; status?: 'active' | 'disabled' }

/** 群組（0115；決策紀錄第 44 條）：permissions 是直接給的（沒展開）；builtin 的不能改、不能刪 */
export type GroupRow = {
  id: number; code: string; name: string; nameEn: string | null; note: string | null; builtin: boolean
  permissions: Permission[]; members: number; updatedAt: string; updatedBy: string | null
}
export type GroupInput = { code: string; name: string; nameEn: string | null; note: string | null; permissions: Permission[] }
export type FeaturedInput = { minZoom: number | null; labelMinZoom: number | null; reason: string }

export interface AdminRepo {
  listUsers(): Promise<AdminUser[]>
  /** 新增帳號（須改密碼）；帳號重複時丟 409 */
  createUser(actor: string, u: NewUser, passwordHash: string): Promise<AdminUser>
  /**
   * 改名稱、群組、狀態；停用時一併登出（刪 session）。保護規則（不能停用自己、至少留一個進階管理者、
   * 不能給出或改動比自己多的權限）在資料庫（0115）
   */
  updateUser(actor: string, id: number, p: UserPatch): Promise<AdminUser>
  /** 群組（0115）：清單、新增（id 為 null）或修改、刪除 */
  listGroups(): Promise<GroupRow[]>
  saveGroup(actor: string, id: number | null, g: GroupInput): Promise<GroupRow>
  deleteGroup(actor: string, id: number): Promise<void>
  /** 重設密碼：設臨時密碼、下次登入必須改、解除鎖定、登出所有裝置 */
  resetPassword(actor: string, id: number, passwordHash: string): Promise<void>
  /** 解除登入失敗的鎖定 */
  unlock(actor: string, id: number): Promise<void>
  settings(): Promise<Setting[]>
  setSetting(actor: string, key: string, value: number): Promise<void>
  featuredPage(q: FeaturedQuery): Promise<{ items: Featured[]; total: number }>
  featuredAreas(): Promise<FeaturedArea[]>
  types(): Promise<TypeRow[]>
  setTypeInfo(actor: string, code: string, info: TypeInfo): Promise<void>
  addType(actor: string, parent: string, segment: string, nameZh: string, nameEn: string | null): Promise<string>
  setTypeDisplay(actor: string, code: string, role: string, d: DisplayInput): Promise<void>
  resetTypeDisplay(actor: string, code: string, role: string): Promise<void>
  displayImpact(code: string, role: string): Promise<number>
  setTypeHidden(actor: string, code: string, hidden: boolean): Promise<void>
  mergePreview(from: string, to: string): Promise<MergePreview>
  mergeType(actor: string, from: string, to: string): Promise<number>
  startSplit(actor: string, code: string): Promise<void>
  cancelSplit(actor: string, code: string): Promise<void>
  typeFeatures(code: string, q: { q: string | null; town: string | null; limit: number; offset: number }): Promise<{ items: TypeFeature[]; total: number }>
  moveFeatures(actor: string, from: string, to: string, ids: number[]): Promise<{ moved: number; remaining: number; retired: boolean }>
  deleteType(actor: string, code: string): Promise<void>
  styles(): Promise<StyleRow[]>
  setStyle(actor: string, key: string, style: Record<string, unknown>): Promise<void>
  addStyle(actor: string, key: string, kind: string, style: Record<string, unknown>): Promise<void>
  deleteStyle(actor: string, key: string): Promise<void>
  setTypeStyle(actor: string, code: string, role: string, styleKey: string): Promise<void>
  icons(): Promise<IconRow[]>
  saveIcon(actor: string, key: string, name: string, svg: string): Promise<void>
  deleteIcon(actor: string, key: string): Promise<void>
  /** 畫面範圍（經緯度：西、南、東、北）內的精選；total 是範圍內的全部筆數（可能超過 limit） */
  featuredInView(bbox: [number, number, number, number], limit: number): Promise<{ items: Featured[]; total: number }>
  landmarkBrief(id: number): Promise<LandmarkBrief | null>
  featuredIssues(): Promise<FeaturedIssueSummary[]>
  /** 太擠的每一群（0095） */
  featuredCrowded(): Promise<FeaturedCrowd[]>
  setFeatured(actor: string, id: number, f: FeaturedInput): Promise<void>
  removeFeatured(actor: string, id: number): Promise<void>
  /** 圖層（0072）：全部圖層（含停用）與全部主要分類 */
  mapLayers(): Promise<{ layers: MapLayerRow[]; mains: MainLayerRow[] }>
  /** 新增（代碼不存在時，放在最上面）或改名稱、預設開關 */
  /** nameEn 沒帶＝不動、null＝清掉（0109） */
  saveMapLayer(actor: string, code: string, name: string, defaultOn: boolean, nameEn?: string | null): Promise<void>
  /** 套疊順序：由下而上列出全部圖層 */
  setMapLayerOrder(actor: string, codes: string[]): Promise<void>
  /** 主要分類指到哪個圖層；null＝取消指定 */
  setMainLayer(actor: string, main: string, layer: string | null): Promise<void>
  setMapLayerActive(actor: string, code: string, active: boolean): Promise<void>
  /** 圖層之間的共端點連動（0079） */
  layerLinks(): Promise<LayerLinks>
  /** 打開或關掉一對圖層的連動（順序不拘） */
  setLayerLink(actor: string, a: string, b: string, on: boolean): Promise<void>
  /** 依密度（0095）：目前的算法、參數、需不需要整批重算 */
  densityStatus(): Promise<DensityStatus>
  /** 用這組算法與參數算一次（不寫入），和地圖現在的比 */
  densityPreview(algo: number, params: DensityParams): Promise<DensityPreview>
  /** 存參數與算法並整批重算（關閉只存）；回傳重算結果 */
  densityApply(actor: string, algo: number, params: DensityParams): Promise<Record<string, unknown>>
  densityRuns(limit: number): Promise<DensityRun[]>
  /** 改分類的範圍；三個都是 null＝回到預設公式 */
  setTypeDensity(actor: string, code: string, role: string, r: DensityRange): Promise<void>
}

// ---------------------------------------------------------------- 輸入檢查

const USERNAME = /^[a-z0-9][a-z0-9._-]{2,31}$/ // 與 auth.app_user 的 CHECK 相同（唯一真相在資料庫）

type Problem = { error: string }
const problem = (error: string): Problem => ({ error })
export const isProblem = (v: unknown): v is Problem => typeof v === 'object' && v !== null && 'error' in v

const text = (v: unknown, max: number): string | null => (typeof v === 'string' && v.trim() && v.trim().length <= max ? v.trim() : null)

export function parseNewUser(b: Record<string, unknown> | undefined): NewUser | Problem {
  const username = typeof b?.username === 'string' ? b.username.trim().toLowerCase() : ''
  if (!USERNAME.test(username)) return problem('帳號：3～32 個字元，小寫英數字與 . _ -，以英數字開頭')
  const displayName = text(b?.displayName, 50)
  if (!displayName) return problem('請填顯示名稱（50 字以內）')
  const groups = groupIds(b?.groups)
  if (!groups) return problem('群組要是群組編號的陣列')
  return { username, displayName, groups }
}

/** 群組編號的陣列（去掉重複）；格式不對回 null */
function groupIds(v: unknown): number[] | null {
  if (!Array.isArray(v) || v.length > 50 || !v.every((x) => Number.isSafeInteger(x) && x > 0)) return null
  return [...new Set(v as number[])]
}

const GROUP_CODE = /^[a-z][a-z0-9_]{1,29}$/ // 與 auth.user_group 的 CHECK 相同

export function parseGroup(b: Record<string, unknown> | undefined): GroupInput | Problem {
  const code = typeof b?.code === 'string' ? b.code.trim() : ''
  if (!GROUP_CODE.test(code)) return problem('群組代碼：2～30 個字元，小寫英文開頭，小寫英數字與 _')
  const name = text(b?.name, 50)
  if (!name) return problem('請填群組名稱（50 字以內）')
  const nameEn = b?.nameEn == null || b.nameEn === '' ? null : text(b.nameEn, 80)
  if (b?.nameEn != null && b.nameEn !== '' && !nameEn) return problem('英文名稱 80 字以內')
  const note = b?.note == null || b.note === '' ? null : text(b.note, 500)
  if (b?.note != null && b.note !== '' && !note) return problem('說明 500 字以內')
  const p = b?.permissions
  if (!Array.isArray(p) || !p.every(isGrantable)) return problem('權限要是 view、view_r、temp_edit、temp_export、feat_edit、feat_export、edit_r、review、review_r、admin、admin_r、gis、gis_r 的陣列')
  return { code, name, nameEn, note, permissions: [...new Set(p)] }
}

export function parseUserPatch(b: Record<string, unknown> | undefined): UserPatch | Problem {
  const p: UserPatch = {}
  if (b?.displayName !== undefined) {
    const d = text(b.displayName, 50)
    if (!d) return problem('顯示名稱不能空白（50 字以內）')
    p.displayName = d
  }
  if (b?.groups !== undefined) {
    const g = groupIds(b.groups)
    if (!g) return problem('群組要是群組編號的陣列')
    p.groups = g
  }
  if (b?.status !== undefined) {
    if (b.status !== 'active' && b.status !== 'disabled') return problem('狀態要是 active 或 disabled')
    p.status = b.status
  }
  if (!Object.keys(p).length) return problem('沒有要修改的欄位')
  return p
}

const zoom = (v: unknown): number | null | undefined =>
  v === null || v === undefined || v === '' ? null : Number.isInteger(v) && (v as number) >= 0 && (v as number) <= 24 ? (v as number) : undefined

export function parseFeatured(b: Record<string, unknown> | undefined): FeaturedInput | Problem {
  const minZoom = zoom(b?.minZoom)
  const labelMinZoom = zoom(b?.labelMinZoom)
  if (minZoom === undefined || labelMinZoom === undefined) return problem('出現級、名稱級要是 0～24 的整數或空白')
  if (minZoom === null && labelMinZoom === null) return problem('出現級與名稱級至少要提前一項')
  const reason = text(b?.reason, 200)
  if (!reason) return problem('請填設成重要地標的理由（200 字以內）')
  return { minZoom, labelMinZoom, reason }
}

/** 精選清單的查詢條件（網址參數都是字串）：代碼格式、問題種類、排序、分頁範圍 */
export function parseFeaturedQuery(q: Record<string, unknown> | undefined): FeaturedQuery | Problem {
  const str = (v: unknown) => (typeof v === 'string' && v.trim() ? v.trim() : null)
  const county = str(q?.county)
  const town = str(q?.town)
  if (county && !/^\d{5}$/.test(county)) return problem('縣市代碼要是 5 位數字')
  if (town && !/^\d{8}$/.test(town)) return problem('鄉鎮市區代碼要是 8 位數字')
  const issue = str(q?.issue)
  if (issue && issue !== 'any' && !(FEATURED_ISSUES as readonly string[]).includes(issue)) return problem('問題種類不正確')
  const sort = str(q?.sort) ?? 'zoom'
  if (!['zoom', 'name', 'area'].includes(sort)) return problem('排序要是 zoom、name 或 area')
  const limit = q?.limit === undefined ? 50 : Number(q.limit)
  const offset = q?.offset === undefined ? 0 : Number(q.offset)
  if (!Number.isInteger(limit) || limit < 1 || limit > 200) return problem('每頁筆數要是 1～200')
  if (!Number.isInteger(offset) || offset < 0) return problem('起始筆數不正確')
  const text = str(q?.q)
  return { county, town, q: text ? text.slice(0, 50) : null, issue: issue as FeaturedQuery['issue'], sort: sort as FeaturedQuery['sort'], limit, offset }
}

/** 地圖模式的範圍：bbox=西,南,東,北（經緯度）；全世界都可以，一邊最多 2 度 */
export function parseViewBox(v: unknown): [number, number, number, number] | Problem {
  const n = typeof v === 'string' ? v.split(',').map(Number) : []
  if (n.length !== 4 || n.some((x) => !Number.isFinite(x))) return problem('範圍格式：bbox=西,南,東,北')
  const [w, s, e, nn] = n
  if (w >= e || s >= nn) return problem('範圍的西要小於東、南要小於北')
  if (!okLon(w) || !okLon(e) || !okLat(s) || !okLat(nn)) return problem('範圍不是合理的經緯度')
  if (e - w > 2 || nn - s > 2) return problem('範圍太大：放大地圖再查')
  return [w, s, e, nn]
}

// ---- 分類的輸入檢查（規則的唯一真相在 0027 的函式；這裡只擋格式）
// 0031 起後台管整棵分類樹：第一段是主要分類（CTL、BND、STR、TRN、WTR、UTL、LMK），之後最多 6 段
export const TYPE_CODE = /^[A-Z]{3}(\.[A-Z0-9_]{1,20}){0,6}$/
// single：只用於顯示的「單線」（0049，決策紀錄第 23 條；分類的顯示設定以它設單線的比例尺與樣式）
export const DISPLAY_ROLES = ['anchor', 'footprint', 'site', 'centerline', 'surface', 'single'] as const

export function parseTypeInfo(b: Record<string, unknown> | undefined): TypeInfo | Problem {
  const nameZh = text(b?.nameZh, 50)
  if (!nameZh) return problem('請填名稱（50 字以內）')
  const hasEn = b?.nameEn != null && b.nameEn !== ''
  const nameEn = hasEn ? text(b!.nameEn, 100) : null
  if (hasEn && !nameEn) return problem('英文名稱 100 字以內')
  const so = b?.sortOrder
  const hasSo = so != null && so !== ''
  if (hasSo && !(Number.isInteger(so) && Math.abs(so as number) <= 100000)) return problem('排序要是整數')
  const hasNote = b?.note != null && b.note !== ''
  const note = hasNote ? text(b!.note, 500) : null
  if (hasNote && !note) return problem('說明 500 字以內')
  return { nameZh, nameEn, sortOrder: hasSo ? (so as number) : null, note }
}

export function parseNewType(b: Record<string, unknown> | undefined): { parent: string; segment: string; nameZh: string; nameEn: string | null } | Problem {
  const parent = typeof b?.parent === 'string' ? b.parent : ''
  if (!TYPE_CODE.test(parent)) return problem('上層分類不正確')
  const segment = typeof b?.segment === 'string' ? b.segment.trim().toUpperCase() : ''
  if (!/^[A-Z0-9_]{1,20}$/.test(segment)) return problem('代碼的最後一段：1～20 個大寫英文、數字或底線')
  const nameZh = text(b?.nameZh, 50)
  if (!nameZh) return problem('請填名稱（50 字以內）')
  const nameEn = b?.nameEn == null || b.nameEn === '' ? null : text(b.nameEn, 100)
  return { parent, segment, nameZh, nameEn }
}

export function parseDisplay(b: Record<string, unknown> | undefined): DisplayInput | Problem {
  const z = (v: unknown) => Number.isInteger(v) && (v as number) >= 0 && (v as number) <= 24
  if (!z(b?.minZoom) || !z(b?.maxZoom)) return problem('出現級、最大級要是 0～24 的整數')
  if ((b!.minZoom as number) > (b!.maxZoom as number)) return problem('出現級不能大於最大級')
  if (b?.labelMinZoom != null && !z(b.labelMinZoom)) return problem('名稱級要是 0～24 的整數或空白')
  if (!Number.isInteger(b?.sortKey) || (b!.sortKey as number) < -32768 || (b!.sortKey as number) > 32767) return problem('排擠順序要是整數')
  return { minZoom: b!.minZoom as number, maxZoom: b!.maxZoom as number, labelMinZoom: (b?.labelMinZoom ?? null) as number | null, sortKey: b!.sortKey as number }
}

export function parseIds(v: unknown): number[] | Problem {
  if (!Array.isArray(v) || !v.length || v.length > 500) return problem('要移的圖徵：1～500 筆')
  if (!v.every((x) => Number.isInteger(x) && x > 0)) return problem('圖徵編號不正確')
  return [...new Set(v as number[])]
}

// ---- 樣式的輸入檢查（內容的規則在資料庫 core.map_style_valid；這裡只擋格式）
export const STYLE_KEY = /^[a-z0-9_]+(\.[a-z0-9_]+)*$/
export function parseStyleBody(b: Record<string, unknown> | undefined): Record<string, unknown> | Problem {
  const st = b?.style
  if (!st || typeof st !== 'object' || Array.isArray(st)) return problem('樣式內容要是物件')
  if (JSON.stringify(st).length > 2000) return problem('樣式內容太長')
  return st as Record<string, unknown>
}
export function parseNewStyle(b: Record<string, unknown> | undefined): { key: string; kind: string; style: Record<string, unknown> } | Problem {
  const key = typeof b?.key === 'string' ? b.key.trim() : ''
  if (!STYLE_KEY.test(key) || key.length > 40) return problem('樣式代碼：小寫英數字與底線，以點分段，最長 40 字（例如 lmk.point.school）')
  const kind = b?.kind
  if (kind !== 'fill' && kind !== 'line' && kind !== 'symbol') return problem('樣式種類只能是 fill、line、symbol')
  const style = parseStyleBody(b)
  if (isProblem(style)) return style
  return { key, kind, style }
}

/** 圖示：名稱 1～50 字；SVG 先清理（style/svg.ts），回傳清理後的內容與拿掉了什麼 */
export function parseIconBody(b: Record<string, unknown> | undefined): { name: string; svg: string; removed: string[] } | Problem {
  const name = typeof b?.name === 'string' ? b.name.trim() : ''
  if (!name || name.length > 50) return problem('圖示名稱要 1～50 字')
  if (typeof b?.svg !== 'string') return problem('請選 SVG 檔')
  const r = sanitizeSvg(b.svg)
  if ('error' in r) return problem(r.error)
  return { name, svg: r.svg, removed: r.removed }
}

// ---- 圖層（0072）：規則（內建的不能動、還收著主要分類不能停用…）在資料庫；這裡只擋格式
export const LAYER_CODE = /^[a-z][a-z0-9_]{1,29}$/
export function parseMapLayer(b: Record<string, unknown> | undefined): { name: string; defaultOn: boolean; nameEn: string | null | undefined } | Problem {
  const name = typeof b?.name === 'string' ? b.name.trim() : ''
  if (!name || name.length > 30) return problem('圖層名稱要 1～30 字')
  if (typeof b?.defaultOn !== 'boolean') return problem('defaultOn 要是 true 或 false')
  const nameEn = nameEnOf(b?.nameEn)   // 0109：沒帶＝不動、null 或空白＝清掉
  if (typeof nameEn === 'object' && nameEn !== null) return nameEn
  return { name, defaultOn: b.defaultOn, nameEn }
}
export function parseLayerOrder(b: Record<string, unknown> | undefined): string[] | Problem {
  const v = b?.codes
  if (!Array.isArray(v) || v.length === 0 || v.length > 100 || !v.every((c) => typeof c === 'string' && LAYER_CODE.test(c))) {
    return problem('codes 要是圖層代碼的清單（由下而上）')
  }
  return v as string[]
}
/** 主要分類的圖層：layer 是代碼，或 null（取消指定） */
export function parseMainLayer(b: Record<string, unknown> | undefined): string | null | Problem {
  const v = b?.layer
  if (v === null) return null
  if (typeof v !== 'string' || !LAYER_CODE.test(v)) return problem('layer 要是圖層代碼，或 null（取消指定）')
  return v
}

/** 依密度的預覽、套用：{ algo: 0～2, params: { grid_px, … } }（params 可省略；上下限在資料庫 core.app_setting） */
export function parseDensityBody(b: Record<string, unknown> | undefined): { algo: number; params: DensityParams } | Problem {
  const algo = b?.algo
  if (algo !== 0 && algo !== 1 && algo !== 2) return problem('算法要是 0（關閉）、1（格子配額）或 2（排擠距離）')
  const raw = b?.params ?? {}
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) return problem('參數要是物件')
  const params: DensityParams = {}
  for (const [k, v] of Object.entries(raw)) {
    if (!(DENSITY_PARAM_KEYS as readonly string[]).includes(k)) return problem(`不認得的參數：${k}`)
    if (typeof v !== 'number' || !Number.isFinite(v)) return problem(`參數 ${k} 要是數字`)
    params[k as (typeof DENSITY_PARAM_KEYS)[number]] = v
  }
  return { algo, params }
}

/** 分類的範圍：三個都是 11～17 的整數，或三個都是 null（回到預設）；大小關係在資料庫檢查 */
export function parseDensityRange(b: Record<string, unknown> | undefined): DensityRange | Problem {
  const vals = [b?.autoMinZoom, b?.autoMaxZoom, b?.autoLabelMaxZoom]
  if (vals.every((v) => v === null)) return { autoMinZoom: null, autoMaxZoom: null, autoLabelMaxZoom: null }
  if (!vals.every((v) => Number.isInteger(v) && (v as number) >= 11 && (v as number) <= 17)) {
    return problem('最早級、最晚級、名稱最晚級都要是 11～17 的整數（三個都空白＝回到預設）')
  }
  return { autoMinZoom: vals[0] as number, autoMaxZoom: vals[1] as number, autoLabelMaxZoom: vals[2] as number }
}

export function parseSettingValue(b: Record<string, unknown> | undefined): number | Problem {
  const v = b?.value
  if (typeof v !== 'number' || !Number.isFinite(v)) return problem('請填數字')
  return v
}

/** 臨時密碼：16 個字元（12 bytes 的 base64url），與命令列建帳號相同 */
export const newTempPassword = () => randomBytes(12).toString('base64url')

// ---------------------------------------------------------------- PostgreSQL

const USER_COLS = `u.id, u.username, u.display_name, u.email, (SELECT s.pending FROM auth.user_email_state(u.id) s) AS email_pending,
  u.status, u.must_change_password, auth.user_permissions(u.id) AS permissions,
  ARRAY(SELECT m.group_id FROM auth.user_group_member m WHERE m.user_id = u.id ORDER BY m.group_id) AS group_ids,
  COALESCE(ls.failed_count, 0) AS failed_count, ls.locked_until, ls.last_login_at, u.created_at, u.updated_at, u.updated_by`

const iso = (v: unknown) => (v instanceof Date ? v.toISOString() : v == null ? null : String(v))

function toUser(r: Record<string, unknown>): AdminUser {
  return {
    id: Number(r.id),
    username: r.username as string,
    displayName: r.display_name as string,
    email: (r.email as string | null) ?? null,
    emailPending: (r.email_pending as string | null) ?? null,
    groups: ((r.group_ids as unknown[]) ?? []).map(Number),
    permissions: (r.permissions as string[]) ?? [],
    status: r.status as 'active' | 'disabled',
    mustChangePassword: r.must_change_password as boolean,
    failedCount: Number(r.failed_count),
    lockedUntil: iso(r.locked_until),
    lastLoginAt: iso(r.last_login_at),
    createdAt: iso(r.created_at)!,
    updatedAt: iso(r.updated_at)!,
    updatedBy: (r.updated_by as string | null) ?? null,
  }
}

function toGroup(r: Record<string, unknown>): GroupRow {
  return {
    id: Number(r.id),
    code: r.code as string,
    name: r.name_zh as string,
    nameEn: (r.name_en as string | null) ?? null,
    note: (r.note as string | null) ?? null,
    builtin: r.builtin as boolean,
    permissions: (r.permissions as Permission[]) ?? [],
    members: Number(r.members),
    updatedAt: iso(r.updated_at)!,
    updatedBy: (r.updated_by as string | null) ?? null,
  }
}

/** 資料庫的錯誤 → AdminError。保護規則與函式的檢查都以 check_violation、no_data_found 丟出，訊息是寫給人看的 */
function toAdminError(e: unknown): unknown {
  const err = e as { code?: string; message?: string; constraint?: string }
  if (err?.code === '23505' && err.constraint?.includes('username')) return new AdminError('這個帳號已經有人用了', 409)
  if (err?.code === '23505' && err.constraint?.includes('user_group_code')) return new AdminError('這個群組代碼已經有人用了', 409)
  if (err?.code === '23514' || err?.code === 'P0001') return new AdminError(err.message ?? '資料不符合規則', 400)
  if (err?.code === 'P0002') return new AdminError(err.message ?? '找不到', 404)
  if (err?.code === '40P01' || err?.code === '40001') return new AdminError('同時有人在改相關的資料，請重新載入後再試', 409)
  return e
}

export class PgAdminRepo implements AdminRepo {
  constructor(private readonly pool: pg.Pool) {}

  /** 以管理者身分在一個交易內執行（異動紀錄記下是誰改的） */
  private async tx<T>(actor: string, reason: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      await c.query(`SELECT set_config('fgis.user', $1, true), set_config('fgis.reason', $2, true)`, [actor, reason])
      const r = await fn(c)
      await c.query('COMMIT')
      return r
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      throw toAdminError(e)
    } finally {
      c.release()
    }
  }

  private async getUser(c: pg.PoolClient | pg.Pool, id: number): Promise<AdminUser> {
    const { rows } = await c.query(`SELECT ${USER_COLS} FROM auth.app_user u LEFT JOIN auth.login_state ls ON ls.user_id = u.id WHERE u.id = $1`, [id])
    if (!rows.length) throw new AdminError('找不到這個帳號', 404)
    return toUser(rows[0])
  }

  async listUsers(): Promise<AdminUser[]> {
    const { rows } = await this.pool.query(
      `SELECT ${USER_COLS} FROM auth.app_user u LEFT JOIN auth.login_state ls ON ls.user_id = u.id
       ORDER BY u.status, u.username`,
    )
    return rows.map(toUser)
  }

  async createUser(actor: string, u: NewUser, passwordHash: string): Promise<AdminUser> {
    return this.tx(actor, '後台：新增帳號', async (c) => {
      const { rows } = await c.query<{ id: string }>(
        `INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ($1, $2, true) RETURNING id`,
        [u.username, u.displayName],
      )
      const id = Number(rows[0].id)
      await c.query(`INSERT INTO auth.password_credential (user_id, password_hash) VALUES ($1, $2)`, [id, passwordHash])
      // 群組經由資料庫函式（不能給出比自己多的權限；0115）
      await c.query(`SELECT admin.set_user_groups($1, $2, $3::bigint[])`, [actor, id, u.groups])
      return this.getUser(c, id)
    })
  }

  async updateUser(actor: string, id: number, p: UserPatch): Promise<AdminUser> {
    return this.tx(actor, '後台：修改帳號', async (c) => {
      // 權限比自己多的帳號不能動（0115 admin.check_manage_user）；找不到帳號也在這裡丟
      await c.query(`SELECT admin.check_manage_user($1, $2)`, [actor, id])
      const { rowCount } = await c.query(
        `UPDATE auth.app_user SET display_name = COALESCE($2, display_name), status = COALESCE($3, status)
         WHERE id = $1`,
        [id, p.displayName ?? null, p.status ?? null],
      )
      if (!rowCount) throw new AdminError('找不到這個帳號', 404)
      if (p.groups) await c.query(`SELECT admin.set_user_groups($1, $2, $3::bigint[])`, [actor, id, p.groups])
      if (p.status === 'disabled') await c.query(`DELETE FROM auth.session WHERE user_id = $1`, [id])
      return this.getUser(c, id)
    })
  }

  async resetPassword(actor: string, id: number, passwordHash: string): Promise<void> {
    await this.tx(actor, '後台：重設密碼', async (c) => {
      // 臨時密碼給操作的人看：替權限比自己多的帳號重設等於拿到那些權限（0115）
      await c.query(`SELECT admin.check_manage_user($1, $2)`, [actor, id])
      const { rowCount } = await c.query(`UPDATE auth.app_user SET must_change_password = true WHERE id = $1`, [id])
      if (!rowCount) throw new AdminError('找不到這個帳號', 404)
      await c.query(
        `INSERT INTO auth.password_credential (user_id, password_hash) VALUES ($1, $2)
         ON CONFLICT (user_id) DO UPDATE SET password_hash = EXCLUDED.password_hash, changed_at = now()`,
        [id, passwordHash],
      )
      await c.query(`UPDATE auth.login_state SET failed_count = 0, locked_until = NULL WHERE user_id = $1`, [id])
      // 綁定的外部帳號（Google）一併解除（0141）：帳號被盜後重設，對方綁上的也不能再登入
      await c.query(`SELECT admin.identity_clear($1, $2)`, [actor, id])
      await c.query(`DELETE FROM auth.session WHERE user_id = $1`, [id])
    })
  }

  async listGroups(): Promise<GroupRow[]> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.groups()`)
    return rows.map(toGroup)
  }

  async saveGroup(actor: string, id: number | null, g: GroupInput): Promise<GroupRow> {
    return this.tx(actor, id === null ? '後台：新增群組' : '後台：修改群組', async (c) => {
      const { rows } = await c.query<{ id: string }>(
        `SELECT admin.save_group($1, $2, $3, $4, $5, $6, $7::text[]) AS id`,
        [actor, id, g.code, g.name, g.nameEn, g.note, g.permissions],
      )
      const gid = Number(rows[0].id)
      const r = (await c.query(`SELECT * FROM admin.groups() WHERE id = $1`, [gid])).rows[0]
      return toGroup(r)
    })
  }

  async deleteGroup(actor: string, id: number): Promise<void> {
    await this.tx(actor, '後台：刪除群組', (c) => c.query(`SELECT admin.delete_group($1, $2)`, [actor, id]))
  }

  async unlock(actor: string, id: number): Promise<void> {
    await this.tx(actor, '後台：解除鎖定', async (c) => {
      await this.getUser(c, id)
      await c.query(`UPDATE auth.login_state SET failed_count = 0, locked_until = NULL WHERE user_id = $1`, [id])
    })
  }

  async settings(): Promise<Setting[]> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.settings()`)
    return rows.map((r) => ({
      key: r.key,
      value: Number(r.value),
      minValue: Number(r.min_value),
      maxValue: Number(r.max_value),
      unit: r.unit,
      scope: r.scope,
      description: r.description,
      updatedAt: iso(r.updated_at)!,
      updatedBy: r.updated_by ?? null,
    }))
  }

  async setSetting(actor: string, key: string, value: number): Promise<void> {
    await this.tx(actor, '後台：修改系統參數', (c) => c.query(`SELECT admin.set_setting($1, $2)`, [key, value]))
  }

  async featuredPage(q: FeaturedQuery): Promise<{ items: Featured[]; total: number }> {
    const { rows } = await this.pool.query(
      `SELECT * FROM admin.featured_page($1, $2, $3, $4, $5, $6, $7)`,
      [q.county, q.town, q.q, q.issue, q.sort, q.limit, q.offset],
    )
    const items = rows.map((r) => ({
      featureId: Number(r.feature_id),
      name: r.name,
      typeCode: r.type_code,
      typeName: r.type_name,
      status: r.status,
      countyName: r.county_name,
      townName: r.town_name,
      minZoom: r.min_zoom,
      labelMinZoom: r.label_min_zoom,
      defaultMinZoom: r.default_min_zoom,
      defaultLabelMinZoom: r.default_label_min_zoom,
      reason: r.reason,
      issue: r.issue,
      lon: r.lon,
      lat: r.lat,
      densityMaxZoom: r.density_max_zoom ?? null,
      densityLabelMaxZoom: r.density_label_max_zoom ?? null,
    }))
    // 這一頁沒有資料（例如翻過頭）時 total 拿不到：另外數
    if (!rows.length && q.offset > 0) {
      const c = await this.pool.query(`SELECT total FROM admin.featured_page($1, $2, $3, $4, $5, 1, 0)`, [q.county, q.town, q.q, q.issue, q.sort])
      return { items, total: c.rows.length ? Number(c.rows[0].total) : 0 }
    }
    return { items, total: rows.length ? Number(rows[0].total) : 0 }
  }

  async featuredInView([w, s, e, n]: [number, number, number, number], limit: number): Promise<{ items: Featured[]; total: number }> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.featured_in_view($1, $2, $3, $4, $5)`, [w, s, e, n, limit])
    const items = rows.map((r) => ({
      featureId: Number(r.feature_id), name: r.name, typeCode: r.type_code, typeName: r.type_name, status: r.status,
      countyName: null, townName: null, minZoom: r.min_zoom, labelMinZoom: r.label_min_zoom,
      defaultMinZoom: r.default_min_zoom, defaultLabelMinZoom: r.default_label_min_zoom, reason: r.reason, issue: r.issue, lon: r.lon, lat: r.lat,
      densityMaxZoom: r.density_max_zoom ?? null, densityLabelMaxZoom: r.density_label_max_zoom ?? null,
    }))
    return { items, total: rows.length ? Number(rows[0].total) : 0 }
  }

  async landmarkBrief(id: number): Promise<LandmarkBrief | null> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.landmark_brief($1)`, [id])
    if (!rows.length) return null
    const r = rows[0]
    return { featureId: Number(r.feature_id), name: r.name, typeName: r.type_name, minZoom: r.min_zoom, labelMinZoom: r.label_min_zoom, featured: r.featured }
  }

  // ---------------------------------------------------------------- 分類
  async types(): Promise<TypeRow[]> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.types()`)
    return rows.map((r) => ({
      code: r.code, parentCode: r.parent_code, nameZh: r.name_zh, nameEn: r.name_en, state: r.state, mapHidden: r.map_hidden,
      hiddenBy: r.hidden_by, sortOrder: r.sort_order, note: r.note, defaultLink: r.default_link, allowedGeom: r.allowed_geom ?? [],
      nPrimary: Number(r.n_primary), nSecondary: Number(r.n_secondary), nMappings: Number(r.n_mappings), aliases: r.aliases ?? [],
      display: (r.display ?? []).map((d: TypeDisplay) => ({
        ...d, autoMinZoom: d.autoMinZoom ?? null, autoMaxZoom: d.autoMaxZoom ?? null, autoLabelMaxZoom: d.autoLabelMaxZoom ?? null,
      })),
    }))
  }

  async setTypeInfo(actor: string, code: string, i: TypeInfo): Promise<void> {
    await this.tx(actor, '後台：修改分類', (c) => c.query(`SELECT admin.set_type_info($1, $2, $3, $4, $5)`, [code, i.nameZh, i.nameEn, i.sortOrder, i.note]))
  }

  async addType(actor: string, parent: string, segment: string, nameZh: string, nameEn: string | null): Promise<string> {
    return this.tx(actor, '後台：新增分類', async (c) => (await c.query(`SELECT admin.add_type($1, $2, $3, $4) AS code`, [parent, segment, nameZh, nameEn])).rows[0].code)
  }

  async setTypeDisplay(actor: string, code: string, role: string, d: DisplayInput): Promise<void> {
    await this.tx(actor, '後台：分類顯示設定', (c) =>
      c.query(`SELECT admin.set_type_display($1, $2, $3::smallint, $4::smallint, $5::smallint, $6::smallint)`, [code, role, d.minZoom, d.maxZoom, d.labelMinZoom, d.sortKey]))
  }

  async resetTypeDisplay(actor: string, code: string, role: string): Promise<void> {
    await this.tx(actor, '後台：分類顯示設定改回沿用上層', (c) => c.query(`SELECT admin.reset_type_display($1, $2)`, [code, role]))
  }

  async displayImpact(code: string, role: string): Promise<number> {
    return Number((await this.pool.query(`SELECT admin.display_impact($1, $2) AS n`, [code, role])).rows[0].n)
  }

  async setTypeHidden(actor: string, code: string, hidden: boolean): Promise<void> {
    await this.tx(actor, hidden ? '後台：分類不在地圖上顯示' : '後台：分類恢復在地圖上顯示', (c) => c.query(`SELECT admin.set_type_hidden($1, $2)`, [code, hidden]))
  }

  async mergePreview(from: string, to: string): Promise<MergePreview> {
    try {
      return (await this.pool.query(`SELECT admin.merge_preview($1, $2) AS p`, [from, to])).rows[0].p
    } catch (e) {
      throw toAdminError(e)
    }
  }

  async mergeType(actor: string, from: string, to: string): Promise<number> {
    return this.tx(actor, '後台：合併分類', async (c) => (await c.query(`SELECT admin.merge_type($1, $2) AS n`, [from, to])).rows[0].n)
  }

  async startSplit(actor: string, code: string): Promise<void> {
    await this.tx(actor, '後台：開始拆分分類', (c) => c.query(`SELECT admin.start_split($1)`, [code]))
  }

  async cancelSplit(actor: string, code: string): Promise<void> {
    await this.tx(actor, '後台：取消拆分分類', (c) => c.query(`SELECT admin.cancel_split($1)`, [code]))
  }

  async typeFeatures(code: string, q: { q: string | null; town: string | null; limit: number; offset: number }): Promise<{ items: TypeFeature[]; total: number }> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.type_features($1, $2, $3, $4, $5)`, [code, q.q, q.town, q.limit, q.offset])
    return {
      items: rows.map((r) => ({ featureId: Number(r.feature_id), name: r.name, status: r.status, isPrimary: r.is_primary, otherTypes: r.other_types ?? [], townName: r.town_name })),
      total: rows.length ? Number(rows[0].total) : 0,
    }
  }

  async moveFeatures(actor: string, from: string, to: string, ids: number[]): Promise<{ moved: number; remaining: number; retired: boolean }> {
    return this.tx(actor, '後台：移轉圖徵的分類', async (c) => {
      const r = (await c.query(`SELECT * FROM admin.move_features($1, $2, $3::bigint[])`, [from, to, ids])).rows[0]
      return { moved: Number(r.moved), remaining: Number(r.remaining), retired: r.retired }
    })
  }

  async deleteType(actor: string, code: string): Promise<void> {
    await this.tx(actor, '後台：刪除分類', (c) => c.query(`SELECT admin.delete_type($1)`, [code]))
  }

  // ---------------------------------------------------------------- 樣式
  async styles(): Promise<StyleRow[]> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.styles()`)
    return rows.map((r) => ({
      styleKey: r.style_key, kind: r.kind, style: r.style, version: Number(r.version), updatedAt: iso(r.updated_at)!,
      updatedBy: r.updated_by ?? null, usedBy: r.used_by ?? [],
    }))
  }

  async setStyle(actor: string, key: string, style: Record<string, unknown>): Promise<void> {
    await this.tx(actor, '後台：修改樣式', (c) => c.query(`SELECT admin.set_style($1, $2::jsonb)`, [key, JSON.stringify(style)]))
  }

  async addStyle(actor: string, key: string, kind: string, style: Record<string, unknown>): Promise<void> {
    await this.tx(actor, '後台：新增樣式', (c) => c.query(`SELECT admin.add_style($1, $2, $3::jsonb)`, [key, kind, JSON.stringify(style)]))
  }

  async deleteStyle(actor: string, key: string): Promise<void> {
    await this.tx(actor, '後台：刪除樣式', (c) => c.query(`SELECT admin.delete_style($1)`, [key]))
  }

  async setTypeStyle(actor: string, code: string, role: string, styleKey: string): Promise<void> {
    await this.tx(actor, '後台：分類選樣式', (c) => c.query(`SELECT admin.set_type_style($1, $2, $3)`, [code, role, styleKey]))
  }

  // ---------------------------------------------------------------- 圖示（0048）
  async icons(): Promise<IconRow[]> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.icons()`)
    return rows.map((r) => ({
      iconKey: r.icon_key, nameZh: r.name_zh, svg: r.svg, version: Number(r.version), updatedAt: iso(r.updated_at)!,
      updatedBy: r.updated_by ?? null, usedBy: r.used_by ?? [],
    }))
  }

  async saveIcon(actor: string, key: string, name: string, svg: string): Promise<void> {
    await this.tx(actor, '後台：上傳圖示', (c) => c.query(`SELECT admin.save_icon($1, $2, $3)`, [key, name, svg]))
  }

  async deleteIcon(actor: string, key: string): Promise<void> {
    await this.tx(actor, '後台：刪除圖示', (c) => c.query(`SELECT admin.delete_icon($1)`, [key]))
  }

  async featuredAreas(): Promise<FeaturedArea[]> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.featured_areas()`)
    return rows.map((r) => ({
      countyCode: r.county_code, countyName: r.county_name, townCode: r.town_code, townName: r.town_name,
      n: Number(r.n), nIssues: Number(r.n_issues), crowded: r.crowded,
    }))
  }

  async featuredIssues(): Promise<FeaturedIssueSummary[]> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.featured_issues()`)
    return rows.map((r) => ({ kind: r.kind, n: Number(r.n), towns: r.towns }))
  }

  async featuredCrowded(): Promise<FeaturedCrowd[]> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.featured_crowded()`)
    return rows.map((r) => ({
      kind: r.kind, zoom: r.zoom, featureIds: (r.feature_ids ?? []).map(Number), names: r.names ?? [], townCodes: r.town_codes ?? [],
      lon: r.lon, lat: r.lat,
    }))
  }

  // ---------------------------------------------------------------- 依密度（0095）
  async densityStatus(): Promise<DensityStatus> {
    return (await this.pool.query(`SELECT admin.density_status() AS j`)).rows[0].j
  }

  /** 預覽會建暫存表（交易結束就丟），在交易裡跑、最後 ROLLBACK：保證不寫入 */
  async densityPreview(algo: number, params: DensityParams): Promise<DensityPreview> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      return (await c.query(`SELECT admin.density_preview($1, $2::jsonb) AS j`, [algo, JSON.stringify(params)])).rows[0].j
    } catch (e) {
      throw toAdminError(e)
    } finally {
      await c.query('ROLLBACK').catch(() => {})
      c.release()
    }
  }

  async densityApply(actor: string, algo: number, params: DensityParams): Promise<Record<string, unknown>> {
    const reason = algo === 0 ? '後台：關閉依密度決定出現級' : '後台：依密度決定出現級，套用並整批重算'
    return this.tx(actor, reason, async (c) => (await c.query(`SELECT admin.density_apply($1, $2::jsonb) AS j`, [algo, JSON.stringify(params)])).rows[0].j)
  }

  async densityRuns(limit: number): Promise<DensityRun[]> {
    const { rows } = await this.pool.query(`SELECT * FROM admin.density_runs($1)`, [limit])
    return rows.map((r) => ({
      id: Number(r.id), algo: r.algo, params: r.params, source: r.source, scopeIds: r.scope_ids,
      startedAt: iso(r.started_at)!, finishedAt: iso(r.finished_at), nItems: r.n_items, nChanged: r.n_changed, actor: r.actor,
      note: r.note ?? null,
    }))
  }

  async setTypeDensity(actor: string, code: string, role: string, r: DensityRange): Promise<void> {
    await this.tx(actor, '後台：分類的出現級範圍（依密度）', (c) =>
      c.query(`SELECT admin.set_type_density($1, $2, $3::smallint, $4::smallint, $5::smallint)`, [code, role, r.autoMinZoom, r.autoMaxZoom, r.autoLabelMaxZoom]))
  }

  async setFeatured(actor: string, id: number, f: FeaturedInput): Promise<void> {
    await this.tx(actor, '後台：重要地標', (c) =>
      c.query(`SELECT admin.set_featured($1, $2::smallint, $3::smallint, $4)`, [id, f.minZoom, f.labelMinZoom, f.reason]),
    )
  }

  async removeFeatured(actor: string, id: number): Promise<void> {
    await this.tx(actor, '後台：移除重要地標', (c) => c.query(`SELECT admin.remove_featured($1)`, [id]))
  }

  // ---------------------------------------------------------------- 圖層（0072）
  async mapLayers(): Promise<{ layers: MapLayerRow[]; mains: MainLayerRow[] }> {
    const j = (await this.pool.query(`SELECT admin.map_layers() AS j`)).rows[0].j
    return {
      layers: j.layers.map((l: Record<string, unknown>) => ({
        code: l.code, name: l.name, order: Number(l.order), defaultOn: l.defaultOn, builtin: l.builtin, active: l.active,
        updatedAt: iso(l.updatedAt as string)!, updatedBy: l.updatedBy ?? null,
      })),
      mains: j.mains.map((m: Record<string, unknown>) => ({
        code: m.code, name: m.name, builtin: m.builtin, layer: m.layer ?? null, nFeatures: Number(m.nFeatures),
      })),
    }
  }

  async saveMapLayer(actor: string, code: string, name: string, defaultOn: boolean, nameEn?: string | null): Promise<void> {
    await this.tx(actor, '後台：圖層', (c) => c.query(`SELECT admin.save_map_layer($1, $2, $3, $4)`, [code, name, defaultOn, nameEnArg(nameEn)]))
  }

  async setMapLayerOrder(actor: string, codes: string[]): Promise<void> {
    await this.tx(actor, '後台：圖層的套疊順序', (c) => c.query(`SELECT admin.set_map_layer_order($1::text[])`, [codes]))
  }

  async setMainLayer(actor: string, main: string, layer: string | null): Promise<void> {
    await this.tx(actor, layer ? '後台：主要分類指定圖層' : '後台：主要分類取消指定圖層', (c) => c.query(`SELECT admin.set_main_layer($1, $2)`, [main, layer]))
  }

  async setMapLayerActive(actor: string, code: string, active: boolean): Promise<void> {
    await this.tx(actor, active ? '後台：恢復圖層' : '後台：停用圖層', (c) => c.query(`SELECT admin.set_map_layer_active($1, $2)`, [code, active]))
  }

  // ---------------------------------------------------------------- 圖層之間的共端點連動（0079）
  async layerLinks(): Promise<LayerLinks> {
    const j = (await this.pool.query(`SELECT admin.layer_links() AS j`)).rows[0].j
    return {
      layers: j.layers.map((l: Record<string, unknown>) => ({ code: String(l.code), name: String(l.name) })),
      links: j.links.map((k: Record<string, unknown>) => ({
        a: String(k.a), b: String(k.b), updatedAt: iso(k.updatedAt as string)!, updatedBy: (k.updatedBy as string | null) ?? null,
      })),
    }
  }

  async setLayerLink(actor: string, a: string, b: string, on: boolean): Promise<void> {
    await this.tx(actor, on ? '後台：打開圖層連動' : '後台：關掉圖層連動', (c) => c.query(`SELECT admin.set_layer_link($1, $2, $3)`, [a, b, on]))
  }
}
