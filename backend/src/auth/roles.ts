// 權限（決策紀錄第 44 條；0115 起取代原本的三級角色）：給群組、帳號加入群組，有效權限＝所屬群組的聯集。
// 0116 加 GIS 運算兩種；0122 一般編輯（edit）拆成四種：temp_edit、temp_export、feat_edit、feat_export（第 17 節）。
// 隱含關係（進階含一般、編輯／審查／管理含同級的檢視、四種編輯任一 → edit、edit_r → feat_edit）只在資料庫 auth.expand_permissions：
// 登入時讀到的就是展開後的清單，這裡不再推。
/** 可以授權給群組的權限（auth.permission；0122 起不含 edit） */
export const GRANTABLE = [
  'view', 'view_r', 'temp_edit', 'temp_export', 'feat_edit', 'feat_export', 'edit_r',
  'review', 'review_r', 'admin', 'admin_r', 'gis', 'gis_r',
] as const
export type Grantable = (typeof GRANTABLE)[number]
/** 有效權限可能出現的全部：可以授權的，加上算出來的 edit（四種編輯任一＝能進編輯頁） */
export const PERMISSIONS = [...GRANTABLE, 'edit'] as const
export type Permission = (typeof PERMISSIONS)[number]

export function isPermission(v: unknown): v is Permission {
  return typeof v === 'string' && (PERMISSIONS as readonly string[]).includes(v)
}
export function isGrantable(v: unknown): v is Grantable {
  return typeof v === 'string' && (GRANTABLE as readonly string[]).includes(v)
}

/**
 * nginx 的 X-Fgis-Require → 要的權限。舊的角色名稱（viewer、editor、admin；0115 以前的 nginx 設定）照舊接受，
 * 部署時 nginx 與後端換版的空檔不會整站 500
 */
export function requiredOf(v: unknown): Permission | null {
  if (isPermission(v)) return v
  if (v === 'viewer') return 'view'
  if (v === 'editor') return 'edit'
  if (v === 'admin') return 'admin'
  return null
}

/** 展開後的權限清單裡有沒有這一種；給陣列時有其中任一種就算 */
export function hasPermission(perms: readonly string[], p: Permission | readonly Permission[]): boolean {
  return typeof p === 'string' ? perms.includes(p) : p.some((x) => perms.includes(x))
}

/** 0122 一般編輯拆成的四種（內建的編輯者、管理者都有） */
export const EDIT_FOUR = ['temp_edit', 'temp_export', 'feat_edit', 'feat_export'] as const

/**
 * 測試與記憶體版帳號用：原本的角色 → 展開後的權限（與內建群組相同：檢視者、編輯者、系統管理者）。
 * 正式的展開在資料庫，這裡只給沒有資料庫的測試
 */
export type LegacyRole = 'viewer' | 'editor' | 'admin'
export const LEGACY_ROLE_PERMISSIONS: Record<LegacyRole, Permission[]> = {
  viewer: ['view'],
  editor: [...EDIT_FOUR, 'edit', 'view'],
  admin: [...PERMISSIONS],
}
