// 讀入、輸出檔案時的坐標系統選單（決策紀錄第 1 條；開發期程第 23 項 E）：預設是操作用的當地坐標系統，
// 固定有 TWD97 TM2、經緯度、TWD67 TM2，加上地圖中心附近的 UTM 帶與帳號選的那一帶。
import { t } from '@/shared/i18n'
import { sridLabel } from '@/shared/map/localCoord'

/** local：地圖中心實際用的當地坐標系統；utm：附近的 UTM 帶（localCoord.ts 的 utmChoices） */
export type CrsChoices = { local: number; utm: number[] }
export type SrsOption = { value: number; label: string }

const utmOf = (c: CrsChoices) => [...new Set([...c.utm, ...(c.local > 32600 ? [c.local] : [])])].sort((a, b) => a - b)
export const fileSrsOptions = (c: CrsChoices): SrsOption[] => [
  { value: 3826, label: sridLabel(3826) },
  { value: 4326, label: t('edit.vector.twd97LongitudeLatitudeEpsg4326') },
  { value: 3828, label: sridLabel(3828) },
  ...utmOf(c).map((n) => ({ value: n, label: sridLabel(n) })),
]
/** GeoJSON 的平面坐標能選的（TWD67 不給：後端也擋） */
export const geojsonPlanes = (c: CrsChoices): number[] => [...new Set([c.local === 3828 ? 3826 : c.local, 3826])]
