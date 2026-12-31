// 後台 API（決策紀錄第 19 條）：/api/admin/，只有管理者。規則在資料庫與後端，這裡只負責呼叫與型別。
import { serverText, t } from '@/shared/i18n'
import type { Permission } from '@/shared/auth'
import type { AttrDef, DataType } from '@/shared/attrs'

export type AdminUser = {
  id: number
  username: string
  displayName: string
  /** 確認過的 email、待確認的（0125）；舊後端沒有 */
  email?: string | null
  emailPending?: string | null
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

/** 群組（0115；決策紀錄第 44 條）：permissions 是直接給的（沒展開）；builtin 的不能改、不能刪 */
/** 帳號申請（0124）：待核准的；pendingMax、open 是系統參數 auth.signup_pending_max、auth.signup_open */
export type SignupRow = { id: number; username: string; displayName: string; note: string; email?: string; appliedAt: string }
/** 核准、拒絕後寄給申請者的通知（0125）：mailed＝寄出了；寄不出去時 mailError 是原因 */
export type MailedResult = { mailed: boolean; mailError: string | null }
export type SignupList = { applications: SignupRow[]; pendingMax: number; open: boolean }
/** 邀請連結（0124）：權杖不在這裡（只在產生的回應出現一次） */
export type InviteRow = {
  id: number; note: string | null; groups: number[]; createdBy: string; createdAt: string; expiresAt: string
  usedAt: string | null; usedBy: string | null; revokedAt: string | null; revokedBy: string | null
  /** 邀請信寄出的時間（0125；收件的 email 不存） */
  mailedAt?: string | null
}
/** 系統寄信的狀態與最近的紀錄（0125）：紀錄不含收件地址 */
export type MailKind = 'email_verify' | 'application_verify' | 'application_new' | 'application_approved' | 'application_rejected' | 'invite' | 'password_reset' | 'test'
  | 'identity_linked' | 'identity_unlinked'
export type MailLogRow = { id: number; kind: MailKind; refId: number | null; ok: boolean; error: string | null; sentAt: string }
export type MailStatus = {
  enabled: boolean; from: string | null; linkOrigin: string
  lastOkAt: string | null; lastError: string | null; lastErrorAt: string | null
  log: MailLogRow[]
}
export type InviteState = 'usable' | 'used' | 'revoked' | 'expired'
/** 邀請的狀態（到期以 now 判斷） */
export function inviteState(r: InviteRow, now = Date.now()): InviteState {
  if (r.usedAt) return 'used'
  if (r.revokedAt) return 'revoked'
  return Date.parse(r.expiresAt) > now ? 'usable' : 'expired'
}
/** 邀請連結：依目前打開後台的網址組（區網、對外網址都能用）；權杖放在 # 後面，不會送到伺服器的紀錄 */
export const inviteUrl = (origin: string, token: string) => `${origin}/#invite=${token}`

export type GroupRow = {
  id: number; code: string; name: string; nameEn: string | null; note: string | null; builtin: boolean
  permissions: Permission[]; members: number; updatedAt: string; updatedBy: string | null
}
export type GroupInput = { code: string; name: string; nameEn: string | null; note: string | null; permissions: Permission[] }

/** 語言檔的檢核（後端依索引目錄算；決策紀錄第 40 條「修改」第 4 點） */
/** 名詞變更紀錄的一列（0110）：op I＝新增、U＝修改、D＝刪除 */
export type MessageChange = {
  id: number; version: number; key: string; op: 'I' | 'U' | 'D'; oldText: string | null; newText: string | null
  fileName: string | null; changedAt: string; changedBy: string | null
}
export type ChangeCounts = { added: number; changed: number; removed: number }
export type CheckReport = { total: number; translated: number; missing: string[]; extra: string[]; params: string[]; staleEn: string[] }
export type LanguageRow = {
  code: string; nameEn: string; nameNative: string; fileName: string | null; uploadedAt: string | null; uploadedBy: string | null
  version: number; updatedAt: string; updatedBy: string | null
  /** 語言檔裡的索引數；base＝繁中、英文（不能刪） */
  keys: number; base: boolean
  /** null＝讀不到索引目錄，無法檢核 */
  report: CheckReport | null
}
export type LanguageFile = {
  code: string; nameEn: string; nameNative: string; version: number; catalogRev: string | null
  entries: { key: string; text: string; en?: string; extra?: boolean }[]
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

/**
 * 問題種類（0024）：hidden 地圖上看不到、later 比分類設定還晚、no_effect 與分類設定相同或沒填。
 * 打開依密度時 later、no_effect 改和分類的最晚級比（0095）
 */
export type FeaturedIssue = 'hidden' | 'later' | 'no_effect'
/** 太擠（0095；決策紀錄第 38 條「D2 的決定」）：一格被重要地標占滿、兩個貼太近；筆數是群數 */
export type CrowdedKind = 'crowded_cell' | 'crowded_close'
export const ISSUE_NAMES: Record<FeaturedIssue | CrowdedKind, string> = {
  hidden: t('admin.notVisibleMapClosedMerged'),
  later: t('admin.laterThanCategorySettingAppears'),
  no_effect: t('admin.featured.sameCategorySettingNoEffect'),
  crowded_cell: t('admin.cellFullImportantLandmarks'),
  crowded_close: t('admin.twoImportantLandmarksTooClose'),
}
export const isCrowded = (k: string): k is CrowdedKind => k === 'crowded_cell' || k === 'crowded_close'
/** 太擠的一群：哪一級、哪幾筆、群的中心 */
export type FeaturedCrowd = { kind: CrowdedKind; zoom: number; featureIds: number[]; names: string[]; townCodes: string[]; lon: number; lat: number }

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
  densityMaxZoom?: number | null
  densityLabelMaxZoom?: number | null
}

export type FeaturedQuery = {
  county?: string | null
  town?: string | null
  q?: string | null
  issue?: FeaturedIssue | 'any' | null
  sort?: 'zoom' | 'name' | 'area'
  limit?: number
  offset?: number
}
/** 點到圖磚上的地標時的簡要資料 */
export type LandmarkBrief = { featureId: number; name: string | null; typeName: string | null; minZoom: number | null; labelMinZoom: number | null; featured: boolean }

export type FeaturedArea = { countyCode: string; countyName: string; townCode: string; townName: string; n: number; nIssues: number; crowded: boolean }
export type FeaturedIssueSummary = { kind: FeaturedIssue | CrowdedKind; n: number; towns: string[] | null }

/** 依密度決定出現級（0093、0095；決策紀錄第 38 條） */
export const DENSITY_ALGOS: Record<number, string> = { 0: t('admin.offCategoryRules'), 1: t('admin.gridQuota'), 2: t('admin.crowdingDistance') }
export type DensityParamKey = 'grid_px' | 'grid_icons' | 'grid_chars' | 'label_px' | 'dist_px'
export type DensityParams = Partial<Record<DensityParamKey, number>>
/** 參數的鍵 ↔ 系統參數；哪個算法用到 */
export const DENSITY_PARAMS: { key: DensityParamKey; setting: string; algos: number[] }[] = [
  { key: 'grid_px', setting: 'map.density_grid_px', algos: [1] },
  { key: 'grid_icons', setting: 'map.density_grid_icons', algos: [1] },
  { key: 'grid_chars', setting: 'map.density_grid_chars', algos: [1] },
  { key: 'dist_px', setting: 'map.density_dist_px', algos: [2] },
  { key: 'label_px', setting: 'map.density_label_px', algos: [1, 2] },
]
/** 系統參數的說明、單位換成目前的語言（L5） */
const localizeSetting = <S extends { description: string; unit: string }>(s: S): S => ({ ...s, description: serverText(s.description), unit: serverText(s.unit) })
export type DensitySetting = { key: string; value: number; minValue: number; maxValue: number; unit: string; description: string; updatedAt: string; updatedBy: string | null }
export type DensityStatus = {
  algo: number
  params: DensityParams
  settings: DensitySetting[]
  needsRecompute: boolean
  reasons: string[]
  lastFull: { id: number; algo: number; source: string; startedAt: string; finishedAt: string; nItems: number; nChanged: number; actor: string } | null
  results: number
  zoom: { z: number; icons: number; labels: number }[]
  /** 自動重算（0096；舊後端沒有） */
  auto?: {
    quietMin: number; periodDays: number
    /** 有存檔等著重算：最早一筆的時間；沒有是 null */
    pendingSince: string | null
    /** 安靜時間到了會算的時間 */
    dueAt: string | null
    /** 參數或分類範圍還沒套用：存檔先不重算 */
    waitingForApply: boolean
    lastSave: { id: number; finishedAt: string; region: number; nChanged: number } | null
    lastTickAt: string | null; lastScheduleAt: string | null; nextScheduleAt: string | null
    lastError: string | null; lastErrorAt: string | null
  }
}
export type DensityPreview = {
  algo: number; params: DensityParams; items: number; computed: number; changed: number
  earlier: number; later: number; labelEarlier: number; labelLater: number; seconds: number
  zoom: { z: number; iconsNow: number; iconsNew: number; labelsNow: number; labelsNew: number }[]
  changes: { id: number; name: string | null; typeName: string | null; townName: string | null; minNow: number; minNew: number; labelNow: number; labelNew: number }[]
}
export type DensityRun = {
  id: number; algo: number; params: DensityParams; source: string; scopeIds: number | null
  startedAt: string; finishedAt: string | null; nItems: number | null; nChanged: number | null; actor: string
  /** 備註（排程跳過；0096） */
  note?: string | null
}
export const RUN_SOURCES: Record<string, string> = { manual: t('admin.manual'), save: t('admin.afterSaving'), schedule: t('admin.scheduled'), test: t('admin.test') }

/** 查詢條件 → 網址參數（空的不帶） */
export function featuredParams(q: FeaturedQuery): string {
  const p = new URLSearchParams()
  for (const [k, v] of Object.entries(q)) if (v !== null && v !== undefined && v !== '') p.set(k, String(v))
  return p.toString()
}

/** 分類（後台第 2 階段；0026、0027） */
export type TypeState = 'active' | 'sorting' | 'retired'
export const STATE_NAMES: Record<TypeState, string> = { active: t('admin.codes.use'), sorting: t('admin.beingReorganized'), retired: t('admin.retired') }
export const ROLE_NAMES: Record<string, string> = { anchor: t('admin.point'), footprint: t('edit.class.buildingFace'), site: t('admin.blockExtent'), centerline: t('admin.centerline'), surface: t('edit.class.face2'), single: t('edit.class.singleLine') }
export type TypeDisplay = {
  role: string; minZoom: number; maxZoom: number; labelMinZoom: number | null; sortKey: number; definedAt: string; own: boolean; styleKey: string | null
  /** 依密度的最早級、最晚級、名稱最晚級（0093；不依密度的是 null；舊後端沒有這三個鍵） */
  autoMinZoom?: number | null; autoMaxZoom?: number | null; autoLabelMaxZoom?: number | null
}

/** 樣式（後台第 3 階段；0030） */
export type StyleKind = 'fill' | 'line' | 'symbol'
export type StyleRow = {
  styleKey: string
  kind: StyleKind
  style: Record<string, unknown>
  version: number
  updatedAt: string
  updatedBy: string | null
  usedBy: { code: string; name: string; role: string }[]
}
export const ICON_NAMES: Record<string, string> = { dot: t('admin.dot'), star: t('admin.star'), building: t('admin.squareBuilding') }
/** 線型（0048；使用者：實線、虛線、點線、一長一短） */
export const DASH_NAMES: Record<string, string> = { solid: t('admin.solid'), dash: t('admin.dashed'), dot: t('admin.dotted'), dashdot: t('admin.dashDot') }

/** 上傳的點圖示（0048）：SVG 是後端清理過的單色圖示 */
export type IconRow = { iconKey: string; nameZh: string; svg: string; version: number; updatedAt: string; updatedBy: string | null; usedBy: string[] }

/**
 * 樣式表單。0048 加的欄位：空字串＝「用預設、不寫進樣式」（沒改到的樣式存回去內容不變）。
 * 填充透明度在表單上是 0～100（0＝不透明，同圖層清單的透明度），存成 fillOpacity（0～1）
 */
export type StyleForm = {
  fill: string; stroke: string; strokeWidth: number | string; hasStroke: boolean
  /** 線樣式有沒有填色（線用不到填色；原本沒有的不要存檔時多加一個，0048 往返測試抓到）；面樣式一定有 */
  hasFill?: boolean
  icon: string; color: string; textColor: string; halo: string; size: number | string
  outline?: string; iconSize?: number | string
  fillTransparency?: number | string; dash?: string
  hasCasing?: boolean; casingColor?: string; casingWidth?: number | string
  hasArrow?: boolean; arrowColor?: string; arrowHalo?: string; arrowSize?: number | string; arrowSpacing?: number | string; arrowOffset?: number | string
}

const filled = (v: unknown) => v !== undefined && v !== null && String(v).trim() !== ''

/**
 * 表單 → 樣式內容：只放資料庫認得的欄位（core.map_style_valid 不收其他欄位），數字一律轉成數字
 * （原生 input 的值可能是字串，存進 jsonb 會變成字串而被擋）
 */
export function buildStyle(kind: StyleKind, f: StyleForm): Record<string, unknown> {
  if (kind === 'symbol') {
    const st: Record<string, unknown> = { icon: f.icon, color: f.color }
    if (filled(f.outline)) st.outline = f.outline
    if (filled(f.iconSize)) st.size = Number(f.iconSize)
    st.text = { color: f.textColor, halo: f.halo, size: Number(f.size) }
    return st
  }
  const st: Record<string, unknown> = kind === 'fill' || f.hasFill !== false ? { fill: f.fill } : {}
  const tp = filled(f.fillTransparency) ? Number(f.fillTransparency) : 0
  if (tp > 0 && 'fill' in st) st.fillOpacity = Math.round((1 - Math.min(100, tp) / 100) * 100) / 100
  if (f.hasStroke || kind === 'line') {
    st.stroke = f.stroke
    st.strokeWidth = Number(f.strokeWidth)
    if (f.dash && f.dash !== 'solid') st.dash = f.dash
  }
  if (f.hasCasing && f.casingColor) st.casing = filled(f.casingWidth) ? { color: f.casingColor, width: Number(f.casingWidth) } : { color: f.casingColor }
  if (kind === 'line' && f.hasArrow && f.arrowColor) {
    const a: Record<string, unknown> = { color: f.arrowColor }
    if (filled(f.arrowHalo)) a.halo = f.arrowHalo
    for (const [k, v] of [['size', f.arrowSize], ['spacing', f.arrowSpacing], ['offset', f.arrowOffset]] as const) if (filled(v)) a[k] = Number(v)
    st.arrow = a
  }
  return st
}

/** 樣式內容 → 表單（buildStyle 的反向；沒有的欄位用預設值、表單上的「預設」） */
export function styleToForm(kind: StyleKind, style: Record<string, unknown>): StyleForm {
  const st = style
  const tx = (st.text ?? {}) as Record<string, unknown>
  const casing = st.casing as Record<string, unknown> | undefined
  const arrow = st.arrow as Record<string, unknown> | undefined
  const opt = (v: unknown) => (v === undefined || v === null ? '' : (v as number | string))
  return {
    fill: String(st.fill ?? '#cccccc'), stroke: String(st.stroke ?? '#888888'), strokeWidth: Number(st.strokeWidth ?? 1),
    hasStroke: kind === 'line' || st.stroke !== undefined, hasFill: kind === 'fill' || st.fill !== undefined,
    icon: String(st.icon ?? 'dot'), color: String(st.color ?? '#5b6b7b'),
    textColor: String(tx.color ?? '#1f2933'), halo: String(tx.halo ?? '#ffffff'), size: Number(tx.size ?? 12),
    outline: st.outline === undefined ? '' : String(st.outline), iconSize: opt(st.size),
    fillTransparency: st.fillOpacity === undefined ? '' : Math.round((1 - Number(st.fillOpacity)) * 100),
    dash: String(st.dash ?? 'solid'),
    hasCasing: !!casing, casingColor: String(casing?.color ?? '#ffffff'), casingWidth: opt(casing?.width),
    hasArrow: !!arrow, arrowColor: String(arrow?.color ?? '#2266aa'), arrowHalo: arrow?.halo === undefined ? '' : String(arrow.halo),
    arrowSize: opt(arrow?.size), arrowSpacing: opt(arrow?.spacing), arrowOffset: opt(arrow?.offset),
  }
}

/** 兩份樣式內容一樣嗎（不看欄位順序：資料庫的 jsonb 會重排欄位，直接比字串會誤判成改過） */
export function sameStyle(a: unknown, b: unknown): boolean {
  const canon = (v: unknown): unknown => (v && typeof v === 'object' && !Array.isArray(v)
    ? Object.fromEntries(Object.keys(v as object).sort().map((k) => [k, canon((v as Record<string, unknown>)[k])]))
    : v)
  return JSON.stringify(canon(a)) === JSON.stringify(canon(b))
}
/** 點（anchor）用 symbol；範圍面用 fill 或 line（與 0030 admin.set_type_style 相同；以資料庫為準） */
export const styleFitsRole = (kind: StyleKind, role: string) => (role === 'anchor') === (kind === 'symbol')
export type TypeRow = {
  code: string
  parentCode: string | null
  nameZh: string
  nameEn: string | null
  state: TypeState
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
export type MergePreview = { from: string; to: string; primary: number; secondary: number; both: number; mappings: number; geomConflicts: number; problems: string[] }
export type TypeFeature = { featureId: number; name: string | null; status: string; isPrimary: boolean; otherTypes: string[]; townName: string | null }

/**
 * 分類樹（0031 起代碼與階層脫鉤：上下層只看 parentCode，不能再用代碼切段判斷）。
 * ordered：由上而下的顯示順序（同一層依排序、再依代碼）；depth：最上層（主要分類）為 0；
 * isLeafLevel：可以合併、拆分、刪除嗎——最上層與大類（depth 0、1）不行（與 0027／0031 相同；以資料庫為準）
 */
export function typeTree(types: TypeRow[]) {
  const kids = new Map<string | null, TypeRow[]>()
  const codes = new Set(types.map((t) => t.code))
  for (const t of types) {
    const p = t.parentCode && codes.has(t.parentCode) ? t.parentCode : null
    kids.set(p, [...(kids.get(p) ?? []), t])
  }
  const order = (a: TypeRow, b: TypeRow) => (a.sortOrder ?? 1e9) - (b.sortOrder ?? 1e9) || a.code.localeCompare(b.code)
  const ordered: TypeRow[] = []
  const depth = new Map<string, number>()
  const walk = (p: string | null, d: number) => {
    for (const t of [...(kids.get(p) ?? [])].sort(order)) {
      if (depth.has(t.code)) continue // 防呆：資料庫保證不會循環
      depth.set(t.code, d)
      ordered.push(t)
      walk(t.code, d + 1)
    }
  }
  walk(null, 0)
  /** 自己與所有下層 */
  const subtree = (code: string): Set<string> => {
    const out = new Set<string>([code])
    const stack = [code]
    while (stack.length) for (const c of kids.get(stack.pop()!) ?? []) if (!out.has(c.code)) (out.add(c.code), stack.push(c.code))
    return out
  }
  const parent = new Map(types.map((t) => [t.code, t.parentCode && codes.has(t.parentCode) ? t.parentCode : null]))
  /** 上層（由近到遠） */
  const ancestors = (code: string): string[] => {
    const out: string[] = []
    for (let p = parent.get(code) ?? null; p && !out.includes(p); p = parent.get(p) ?? null) out.push(p)
    return out
  }
  // 自己＋所有下層的主分類筆數（使用者 2026-10-20：收合時父分類顯示「父分類筆數(含子分類合計)」）；倒著走樹，下層先算好
  const totals = new Map<string, number>()
  for (const t of [...ordered].reverse()) totals.set(t.code, t.nPrimary + (kids.get(t.code) ?? []).reduce((s, c) => s + (totals.get(c.code) ?? 0), 0))
  return {
    ordered,
    depth: (code: string) => depth.get(code) ?? 0,
    isLeafLevel: (code: string) => (depth.get(code) ?? 0) >= 2,
    subtree,
    ancestors,
    hasKids: (code: string) => (kids.get(code)?.length ?? 0) > 0,
    total: (code: string) => totals.get(code) ?? 0,
    /** 收合的分類底下都不列（上層任何一層收合就不列） */
    shown: (collapsed: ReadonlySet<string>) => ordered.filter((t) => !ancestors(t.code).some((a) => collapsed.has(a))),
  }
}

export class AdminApiError extends Error {
  constructor(message: string, readonly status: number) {
    super(message)
  }
}

export function createAdminApi(f: typeof fetch = (...a) => fetch(...a)) {
  async function call<T>(url: string, init: RequestInit = {}): Promise<T> {
    const res = await f(url, {
      credentials: 'same-origin',
      cache: 'no-store',
      ...init,
      headers: init.body ? { 'Content-Type': 'application/json' } : undefined,
    })
    if (!res.ok) {
      let message = t('common.error', { status: res.status })
      try {
        message = serverText(((await res.json()) as { message?: string }).message ?? message)
      } catch {
        // 不是 JSON（nginx 的錯誤頁）：用預設訊息
      }
      throw new AdminApiError(message, res.status)
    }
    return res.status === 204 ? (undefined as T) : ((await res.json()) as T)
  }
  const send = <T>(method: string, url: string, body?: unknown) =>
    call<T>(url, { method, body: body === undefined ? undefined : JSON.stringify(body) })

  return {
    users: () => call<{ users: AdminUser[] }>('/api/admin/users').then((r) => r.users),
    /** 回應的臨時密碼只會出現這一次 */
    createUser: (u: { username: string; displayName: string; groups: number[] }) =>
      send<{ user: AdminUser; tempPassword: string }>('POST', '/api/admin/users', u),
    updateUser: (id: number, p: { displayName?: string; groups?: number[]; status?: 'active' | 'disabled' }) =>
      send<{ user: AdminUser }>('PATCH', `/api/admin/users/${id}`, p).then((r) => r.user),
    resetPassword: (id: number) => send<{ tempPassword: string }>('POST', `/api/admin/users/${id}/reset-password`).then((r) => r.tempPassword),
    unlock: (id: number) => send<void>('POST', `/api/admin/users/${id}/unlock`),
    // 帳號申請、邀請連結（0124；決策紀錄第 45 條）
    signups: () => call<SignupList>('/api/admin/signups'),
    approveSignup: (id: number) => send<{ userId: number } & MailedResult>('POST', `/api/admin/signups/${id}/approve`),
    rejectSignup: (id: number) => send<MailedResult>('DELETE', `/api/admin/signups/${id}`),
    invites: () => call<{ invites: InviteRow[] }>('/api/admin/invites').then((r) => r.invites),
    /** 產生邀請：權杖只在這個回應出現一次 */
    /** email 有填就寄邀請信（0125）；locale：信的語言（目前的介面語言） */
    createInvite: (groups: number[], note: string | null, email: string | null = null, locale: string | null = null) =>
      send<{ id: number; expiresAt: string; token: string; mail: { sent: boolean; error: string | null } | null }>(
        'POST', '/api/admin/invites', { groups, note, email, locale }),
    mail: () => call<MailStatus>('/api/admin/mail'),
    mailTest: () => send<{ message: string }>('POST', '/api/admin/mail/test'),
    revokeInvite: (id: number) => send<void>('DELETE', `/api/admin/invites/${id}`),
    groups: () => call<{ groups: GroupRow[] }>('/api/admin/groups').then((r) => r.groups),
    saveGroup: (id: number | null, g: GroupInput) =>
      (id === null ? send<{ group: GroupRow }>('POST', '/api/admin/groups', g) : send<{ group: GroupRow }>('PUT', `/api/admin/groups/${id}`, g)).then((r) => r.group),
    deleteGroup: (id: number) => send<void>('DELETE', `/api/admin/groups/${id}`),
    // 機敏設定（0117）：只有進階管理者
    sensitive: () => call<SensitiveSettings>('/api/admin/sensitive'),
    sensitiveImpact: (kind: 'type' | 'layer', code: string) =>
      call<SensitiveImpact>(`/api/admin/sensitive/impact?kind=${kind}&code=${encodeURIComponent(code)}`),
    setSensitive: (kind: SensitiveKind, code: string | number, on: boolean) =>
      send<SensitiveSettings>('PUT', `/api/admin/sensitive/${kind}/${encodeURIComponent(String(code))}`, { on }),
    // 系統參數的說明與單位存在資料庫（core.app_setting），依語言檔的樣板換成目前的語言（L5）
    settings: () => call<{ settings: Setting[] }>('/api/admin/settings').then((r) => r.settings.map(localizeSetting)),
    setSetting: (key: string, value: number) => send<void>('PUT', `/api/admin/settings/${encodeURIComponent(key)}`, { value }),
    featuredPage: (q: FeaturedQuery) => call<{ items: Featured[]; total: number }>(`/api/admin/featured?${featuredParams(q)}`),
    /** 地圖模式：畫面範圍（西、南、東、北）內的精選，最多 500 筆；total 是範圍內的全部筆數 */
    featuredInView: (bbox: [number, number, number, number]) =>
      call<{ items: Featured[]; total: number }>(`/api/admin/featured/in-view?bbox=${bbox.map((v) => v.toFixed(6)).join(',')}`),
    landmarkBrief: (id: number) => call<{ landmark: LandmarkBrief }>(`/api/admin/landmarks/${id}/brief`).then((r) => r.landmark),
    types: () => call<{ types: TypeRow[] }>('/api/admin/types').then((r) => r.types),
    addType: (t: { parent: string; segment: string; nameZh: string; nameEn: string | null }) =>
      send<{ code: string }>('POST', '/api/admin/types', t).then((r) => r.code),
    setTypeInfo: (code: string, i: { nameZh: string; nameEn: string | null; sortOrder: number | null; note: string | null }) =>
      send<void>('PATCH', `/api/admin/types/${code}`, i),
    setTypeDisplay: (code: string, role: string, d: { minZoom: number; maxZoom: number; labelMinZoom: number | null; sortKey: number }) =>
      send<void>('PUT', `/api/admin/types/${code}/display/${role}`, d),
    resetTypeDisplay: (code: string, role: string) => send<void>('DELETE', `/api/admin/types/${code}/display/${role}`),
    displayImpact: (code: string, role: string) => call<{ n: number }>(`/api/admin/types/${code}/display/${role}/impact`).then((r) => r.n),
    setTypeHidden: (code: string, hidden: boolean) => send<void>('PUT', `/api/admin/types/${code}/hidden`, { hidden }),
    mergePreview: (from: string, to: string) => call<MergePreview>(`/api/admin/types/${from}/merge-preview?to=${encodeURIComponent(to)}`),
    mergeType: (from: string, to: string) => send<{ moved: number }>('POST', `/api/admin/types/${from}/merge`, { to }).then((r) => r.moved),
    startSplit: (code: string) => send<void>('POST', `/api/admin/types/${code}/split`),
    cancelSplit: (code: string) => send<void>('DELETE', `/api/admin/types/${code}/split`),
    typeFeatures: (code: string, q: { q?: string | null; town?: string | null; limit?: number; offset?: number }) =>
      call<{ items: TypeFeature[]; total: number }>(`/api/admin/types/${code}/features?${featuredParams(q)}`),
    moveFeatures: (from: string, to: string, ids: number[]) =>
      send<{ moved: number; remaining: number; retired: boolean }>('POST', `/api/admin/types/${from}/move`, { to, ids }),
    deleteType: (code: string) => send<void>('DELETE', `/api/admin/types/${code}`),
    styles: () => call<{ styles: StyleRow[] }>('/api/admin/styles').then((r) => r.styles),
    setStyle: (key: string, style: Record<string, unknown>) => send<void>('PUT', `/api/admin/styles/${key}`, { style }),
    addStyle: (key: string, kind: StyleKind, style: Record<string, unknown>) => send<{ key: string }>('POST', '/api/admin/styles', { key, kind, style }),
    deleteStyle: (key: string) => send<void>('DELETE', `/api/admin/styles/${key}`),
    setTypeStyle: (code: string, role: string, styleKey: string) => send<void>('PUT', `/api/admin/types/${code}/display/${role}/style`, { styleKey }),
    icons: () => call<{ icons: IconRow[] }>('/api/admin/icons').then((r) => r.icons),
    /** 上傳圖示：回傳清理後的 SVG 與拿掉了什麼（程式、樣式、連結…） */
    saveIcon: (key: string, name: string, svg: string) => send<{ svg: string; removed: string[] }>('PUT', `/api/admin/icons/${key}`, { name, svg }),
    deleteIcon: (key: string) => send<void>('DELETE', `/api/admin/icons/${key}`),
    // ---- 介面的語言檔（0108；決策紀錄第 40 條「修改」）：YAML 在這一頁解析、產生，和後端收送 JSON
    languages: () => call<{ languages: LanguageRow[]; catalog: { rev: string; total: number } | null }>('/api/admin/languages'),
    addLanguage: (l: { code: string; nameEn: string; nameNative: string }) => send<{ code: string }>('POST', '/api/admin/languages', l),
    uploadLanguage: (code: string, fileName: string, messages: Record<string, { text: string; en?: string }>, version: number) =>
      send<{ version: number; counts?: ChangeCounts; report: CheckReport | null }>('PUT', `/api/admin/languages/${encodeURIComponent(code)}/file`, { fileName, messages, version }),
    /** 名詞變更紀錄（0110）：q＝索引或文字、by＝修改者、page 從 1 起（一頁 50 筆） */
    languageChanges: (code: string, f: { q: string; by: string; page: number }) =>
      call<{ items: MessageChange[]; total: number; actors: string[] }>(
        `/api/admin/languages/${encodeURIComponent(code)}/changes?${new URLSearchParams({ q: f.q, by: f.by, page: String(f.page) })}`),
    downloadLanguage: (code: string) => call<LanguageFile>(`/api/admin/languages/${encodeURIComponent(code)}/file`),
    deleteLanguage: (code: string) => send<void>('DELETE', `/api/admin/languages/${encodeURIComponent(code)}`),
    featuredAreas: () => call<{ areas: FeaturedArea[] }>('/api/admin/featured/areas').then((r) => r.areas),
    featuredIssues: () => call<{ issues: FeaturedIssueSummary[] }>('/api/admin/featured/issues').then((r) => r.issues),
    featuredCrowded: () => call<{ groups: FeaturedCrowd[] }>('/api/admin/featured/crowded').then((r) => r.groups),
    // ---- 依密度決定出現級（0095）
    densityStatus: () => call<DensityStatus>('/api/admin/density').then((s) => ({
      ...s, settings: s.settings.map(localizeSetting), reasons: s.reasons.map(serverText),
      // 操作者：背景自動重算記成「（自動重算）」（backend/src/density/tick.ts），換成目前的語言
      lastFull: s.lastFull ? { ...s.lastFull, actor: serverText(s.lastFull.actor) } : s.lastFull,
      ...(s.auto ? { auto: { ...s.auto, lastError: s.auto.lastError ? serverText(s.auto.lastError) : s.auto.lastError } } : {}),
    })),
    densityRuns: () => call<{ runs: DensityRun[] }>('/api/admin/density/runs').then((r) => r.runs.map((x) => ({ ...x, actor: serverText(x.actor), note: x.note ? serverText(x.note) : x.note }))),
    /** 算一次（約 3 秒）、不寫入 */
    densityPreview: (algo: number, params: DensityParams) => send<DensityPreview>('POST', '/api/admin/density/preview', { algo, params }),
    /** 存參數與算法並整批重算（關閉只存） */
    densityApply: (algo: number, params: DensityParams) =>
      send<{ result: Record<string, unknown> }>('POST', '/api/admin/density/apply', { algo, params }).then((r) => r.result),
    /** 分類的範圍；三個都是 null＝回到預設公式 */
    setTypeDensity: (code: string, role: string, r: { autoMinZoom: number | null; autoMaxZoom: number | null; autoLabelMaxZoom: number | null }) =>
      send<void>('PUT', `/api/admin/types/${code}/display/${role}/density`, r),
    setFeatured: (id: number, f: { minZoom: number | null; labelMinZoom: number | null; reason: string }) =>
      send<void>('PUT', `/api/admin/featured/${id}`, f),
    removeFeatured: (id: number) => send<void>('DELETE', `/api/admin/featured/${id}`),
    // ---- 分類屬性欄位與代碼表（0043；決策紀錄第 20 條）
    attrDefs: (code: string) => call<{ defs: AdminAttrDef[] }>(`/api/admin/types/${code}/attrs`).then((r) => r.defs),
    addAttrDef: (code: string, d: NewAttrDef) => send<{ id: number }>('POST', `/api/admin/types/${code}/attrs`, d).then((r) => r.id),
    setAttrDef: (id: number, d: AttrDefPatch & { dataType: DataType }) => send<void>('PATCH', `/api/admin/attrs/${id}`, d),
    setAttrDefOrder: (code: string, ids: number[]) => send<void>('PUT', `/api/admin/types/${code}/attrs/order`, { ids }),
    setAttrDefState: (id: number, state: 'active' | 'retired') => send<void>('PUT', `/api/admin/attrs/${id}/state`, { state }),
    deleteAttrDef: (id: number) => send<void>('DELETE', `/api/admin/attrs/${id}`),
    attrMissing: (id: number, limit = 50, offset = 0) =>
      call<{ items: MissingRow[]; total: number }>(`/api/admin/attrs/${id}/missing?limit=${limit}&offset=${offset}`),
    codeLists: () => call<{ lists: CodeList[] }>('/api/admin/code-lists').then((r) => r.lists),
    addCodeList: (l: { code: string; name: string; nameEn?: string | null; note: string | null }) => send<{ code: string }>('POST', '/api/admin/code-lists', l),
    /** nameEn 沒帶＝不動、null 或空白＝清掉（0109） */
    setCodeList: (code: string, l: { name: string; nameEn?: string | null; note: string | null; state: 'active' | 'retired' }) =>
      send<void>('PATCH', `/api/admin/code-lists/${code}`, l),
    deleteCodeList: (code: string) => send<void>('DELETE', `/api/admin/code-lists/${code}`),
    /** nameEn 沒帶＝不動（停用、改排序只送部分欄位）、null 或空白＝清掉（0109） */
    setCodeItem: (list: string, code: string, it: { name: string; nameEn?: string | null; sortOrder: number | null; state: 'active' | 'retired' }) =>
      send<void>('PUT', `/api/admin/code-lists/${list}/items/${encodeURIComponent(code)}`, it),
    deleteCodeItem: (list: string, code: string) => send<void>('DELETE', `/api/admin/code-lists/${list}/items/${encodeURIComponent(code)}`),
    // ---- 圖層（0072；決策紀錄第 33 條）
    mapLayers: () => call<{ layers: MapLayerRow[]; mains: MainLayerRow[] }>('/api/admin/map-layers'),
    /** 新增（代碼還沒有的話，放在最上面）或改名稱、預設開關 */
    saveMapLayer: (code: string, name: string, defaultOn: boolean, nameEn?: string | null) =>
      send<void>('PUT', `/api/admin/map-layers/${code}`, { name, defaultOn, nameEn }),
    /** 套疊順序：由下而上列出全部圖層 */
    setMapLayerOrder: (codes: string[]) => send<void>('PUT', '/api/admin/map-layers/order', { codes }),
    setMapLayerActive: (code: string, active: boolean) => send<void>('PUT', `/api/admin/map-layers/${code}/active`, { active }),
    /** 主要分類指到哪個圖層；null＝取消指定（地圖上看不到） */
    setMainLayer: (main: string, layer: string | null) => send<void>('PUT', `/api/admin/mains/${main}/layer`, { layer }),
    // ---- 圖層之間的共端點連動（0079）
    layerLinks: () => call<LayerLinks>('/api/admin/layer-links'),
    setLayerLink: (a: string, b: string, on: boolean) => send<void>('PUT', '/api/admin/layer-links', { a, b, on }),
  }
}

// ---- 圖層（0072）
/** 機敏設定（0117；決策紀錄第 44 條 P2）：自己設了機敏的分類（細類跟著，不列）、圖層、受限的屬性欄位編號、目前有效機敏的圖徵筆數 */
export type SensitiveSettings = { types: string[]; layers: string[]; attrs: number[]; features: number; fields: AttrField[] }
/** 屬性欄位：定義在 typeCode，細類也有 */
export type AttrField = { id: number; code: string; name: string; typeCode: string; state: 'active' | 'retired' }

/** 受限欄位的樹狀清單的一列：分類（depth＝樹的深度），或分類底下它自己定義的欄位 */
export type AttrTreeRow = { kind: 'type'; code: string; depth: number; owns: boolean } | { kind: 'field'; field: AttrField; depth: number }

/**
 * 受限欄位的樹狀清單（使用者 2026-11-26：分類照樹排，每個分類底下列出它的欄位，前面有核選框；可以搜尋欄位名稱或分類）。
 * 欄位定義在某個分類，細類也用得到。沒打字：全部有欄位的分類與欄位。
 * 欄位名稱或代碼相符：那個欄位所屬分類的全部欄位。分類名稱或代碼相符：那個分類、上層（細類沿用的）、細類裡有欄位的，連同它們全部的欄位。
 * 列出來的分類連同上層一起列（看得出在樹的哪裡），沒有自己欄位的上層只當標題（owns＝false）
 */
export function attrFieldTree(
  fields: AttrField[], q: string,
  type: { name: (code: string) => string; ancestors: (code: string) => string[]; subtree: (code: string) => Set<string>; ordered: string[]; depth: (code: string) => number },
): AttrTreeRow[] {
  const k = q.trim().toLowerCase()
  const has = (s: string) => s.toLowerCase().includes(k)
  const shown = new Set<number>()
  // 欄位名稱相符：那個欄位所屬分類的全部欄位都列（使用者 2026-11-26：很可能還要勾同一個分類的其他欄位）
  const owners = new Set(fields.filter((f) => !k || has(f.name) || has(f.code)).map((f) => f.typeCode))
  for (const f of fields) if (owners.has(f.typeCode)) shown.add(f.id)
  if (k) {
    for (const c of type.ordered) {
      if (!(has(type.name(c)) || has(c))) continue
      const related = new Set([...type.ancestors(c), ...type.subtree(c)])
      for (const f of fields) if (related.has(f.typeCode)) shown.add(f.id)
    }
  }
  const byOwner = new Map<string, AttrField[]>()
  for (const f of fields) if (shown.has(f.id)) byOwner.set(f.typeCode, [...(byOwner.get(f.typeCode) ?? []), f])
  const heads = new Set<string>()
  for (const c of byOwner.keys()) for (const a of [c, ...type.ancestors(c)]) heads.add(a)
  const rows: AttrTreeRow[] = []
  for (const c of type.ordered) {
    if (!heads.has(c)) continue
    const d = type.depth(c)
    rows.push({ kind: 'type', code: c, depth: d, owns: byOwner.has(c) })
    for (const f of byOwner.get(c) ?? []) rows.push({ kind: 'field', field: f, depth: d + 1 })
  }
  return rows
}

/** 設了會影響幾筆；圖層依主要分類算，otherLayers 是跟著變成機敏的另一層 */
export type SensitiveImpact = { features: number; otherLayers: string[] }
export type SensitiveKind = 'type' | 'layer' | 'attr'

/** 分類的機敏狀態：self＝自己設了；inherited＝上層設了（跟著，不能單獨取消）；off＝都沒有 */
export function typeSensitivity(code: string, ancestors: string[], set: ReadonlySet<string>): 'self' | 'inherited' | 'off' {
  if (set.has(code)) return 'self'
  return ancestors.some((a) => set.has(a)) ? 'inherited' : 'off'
}

export type MapLayerRow = { code: string; name: string; nameEn?: string | null; order: number; defaultOn: boolean; builtin: boolean; active: boolean; updatedAt: string; updatedBy: string | null }
/** builtin＝地標、建物、交通、水系（由內建的圖層畫）；layer 為 null＝沒有圖層，地圖上看不到 */
export type MainLayerRow = { code: string; name: string; nameEn?: string | null; builtin: boolean; layer: string | null; nFeatures: number }

/** 圖層之間的共端點連動（0079）：可以設定的編輯圖層，與目前打開的每一對 */
export type LayerLinks = { layers: { code: string; name: string }[]; links: { a: string; b: string; updatedAt: string; updatedBy: string | null }[] }
export type LayerPair = { a: string; b: string; aName: string; bName: string; on: boolean; updatedAt: string | null; updatedBy: string | null }

/** 每兩個不同的圖層一列（照圖層的順序；同一個圖層內一律連動，不列），帶目前有沒有打開 */
export function layerPairs(l: LayerLinks): LayerPair[] {
  const out: LayerPair[] = []
  l.layers.forEach((x, i) => {
    for (const y of l.layers.slice(i + 1)) {
      const k = l.links.find((k) => (k.a === x.code && k.b === y.code) || (k.a === y.code && k.b === x.code))
      out.push({ a: x.code, b: y.code, aName: x.name, bName: y.name, on: !!k, updatedAt: k?.updatedAt ?? null, updatedBy: k?.updatedBy ?? null })
    }
  })
  return out
}

/** 套疊順序裡把一層往上（+1）或往下（-1）移一格；回傳由下而上的代碼（送給 setMapLayerOrder）。到頂或到底時不變 */
export function moveLayer(layers: Pick<MapLayerRow, 'code' | 'order'>[], code: string, dir: 1 | -1): string[] {
  const codes = [...layers].sort((a, b) => a.order - b.order).map((l) => l.code)
  const i = codes.indexOf(code)
  const j = i + dir
  if (i < 0 || j < 0 || j >= codes.length) return codes
  ;[codes[i], codes[j]] = [codes[j], codes[i]]
  return codes
}

/** 還沒有圖層的主要分類（地圖上看不到）：分類分頁標示用 */
export function mainsWithoutLayer(mains: MainLayerRow[]): Set<string> {
  return new Set(mains.filter((m) => !m.builtin && !m.layer).map((m) => m.code))
}

// ---- 分類屬性欄位（0043）
export type AdminAttrDef = Omit<AttrDef, 'items'> & {
  nameEn?: string | null
  inherited: boolean
  codeListName: string | null
  sortOrder: number
  state: 'active' | 'retired'
  version: number
  updatedAt: string
  updatedBy: string | null
  nValues: number
  nKept: number
}
export type NewAttrDef = {
  code: string
  name: string
  dataType: DataType
  codeList: string | null
  required: boolean
  unit: string | null
  minValue: number | null
  maxValue: number | null
  maxLength: number | null
  note: string | null
  /** 英文名稱（0109）：空白＝沒有；修改時空白＝清掉 */
  nameEn?: string | null
}
export type AttrDefPatch = Pick<NewAttrDef, 'name' | 'required' | 'unit' | 'minValue' | 'maxValue' | 'maxLength' | 'note' | 'nameEn'>
export type CodeList = {
  code: string
  name: string
  nameEn?: string | null
  note: string | null
  state: 'active' | 'retired'
  version: number
  updatedAt: string
  updatedBy: string | null
  items: { code: string; name: string; nameEn?: string | null; sortOrder: number; state: 'active' | 'retired' }[]
  usedBy: { id: number; typeCode: string; typeName: string; name: string; state: string }[]
}
export type MissingRow = { featureId: number; name: string | null; typeCode: string; typeName: string; townName: string | null }

export type AdminApi = ReturnType<typeof createAdminApi>

/** 表單的級數欄位（原生 input 的值是字串；空白＝沿用分類設定）→ API 的值。0 是有效的級數，不能當成沒填 */
export function zoomField(v: string | number | null | undefined): number | null | 'invalid' {
  if (v === null || v === undefined || (typeof v === 'string' && v.trim() === '')) return null
  const n = typeof v === 'number' ? v : Number(v)
  return Number.isInteger(n) && n >= 0 && n <= 24 ? n : 'invalid'
}

/** 鎖定中（登入失敗太多次，鎖到未來的時間） */
export function isLocked(u: Pick<AdminUser, 'lockedUntil'>, now = new Date()): boolean {
  return !!u.lockedUntil && new Date(u.lockedUntil) > now
}

/** 時間顯示：台灣時間到分（容器與瀏覽器的時區可能不同，一律指定時區；CLAUDE.md 第六節） */
export function fmtTime(iso: string | null): string {
  if (!iso) return '—'
  const parts = new Intl.DateTimeFormat('zh-TW', {
    timeZone: 'Asia/Taipei', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date(iso))
  const g = (t: string) => parts.find((p) => p.type === t)?.value ?? ''
  return `${g('year')}-${g('month')}-${g('day')} ${g('hour')}:${g('minute')}`
}
