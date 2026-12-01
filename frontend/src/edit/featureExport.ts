// 系統圖徵匯出（開發期程第 12 項；決策紀錄第 43 條「系統圖徵匯出」，使用者 2026-11-25 決定）：
// 範圍「篩選結果」（篩選面板的［匯出］）與「目前畫面內全部」（主要圖層功能列的［匯出畫面內］）；照地圖圖層分開，
// 每個「圖層:點線面」一層（資料庫的 core.shape_layer，編輯頁同一套）。這裡放編輯頁的對照與輸出名稱（純函式，可測）。
import { t } from '@/shared/i18n'
import { DIM_NAME, type Dim } from '@/shared/edit/api'
import type { RowKey } from './editSettings'

/** 圖層清單的一列 → 匯出的「圖層:點線面」（目前畫面只匯出顯示中的列） */
export function exportKeysOfRow(row: RowKey): string[] {
  switch (row) {
    case 'landmark': return ['landmark_point:point']
    case 'landmark_area': return ['landmark_area:area']
    case 'building': return ['building:area']
    case 'transport_area': return ['transport:area']
    case 'transport_line': return ['transport:line']
    case 'water_area': return ['water:area']
    case 'water_line': return ['water:line']
  }
  // 新增的圖層（0072）：x:圖層代碼:點線面
  const m = /^x:([a-z][a-z0-9_]{1,29}):(point|line|area)$/.exec(row)
  return m ? [`${m[1]}:${m[2]}`] : []
}

/**
 * 匯出的圖層名稱（對話窗與檔案裡的圖層名）：只有一種形狀的內建圖層用圖層名，交通、水系、新增的圖層加點線面。
 * extraNames：新增圖層的代碼 → 名稱
 */
export function exportLayerName(key: string, extraNames: Record<string, string> = {}): string {
  const [layer, dim] = key.split(':') as [string, Dim]
  const one: Record<string, [Dim, string]> = {
    landmark_point: ['point', t('edit.layers.landmarkPoints')],
    landmark_area: ['area', `${t('layers.landmarkPoint')}_${t('edit.layers.extentsBlocks')}`],
    building: ['area', t('layers.building')],
  }
  if (one[layer]?.[0] === dim) return one[layer][1]
  const base = one[layer]?.[1] ?? { transport: t('layers.transport'), water: t('layers.water') }[layer] ?? extraNames[layer] ?? layer
  return `${base}_${DIM_NAME[dim] ?? dim}`
}

/** 基本欄位的鍵（後端 featureExport.ts 的 BASE_FIELDS，同一個順序） */
export const BASE_KEYS = ['id', 'name', 'short', 'name_en', 'type_code', 'type', 'status', 'from', 'to', 'town', 'village', 'role'] as const
/** 基本欄位輸出的名稱（依介面語言） */
export function baseFieldName(key: (typeof BASE_KEYS)[number]): string {
  return {
    id: t('edit.fexport.fId'), name: t('edit.fexport.fName'), short: t('edit.fexport.fShort'), name_en: t('edit.fexport.fNameEn'),
    type_code: t('edit.fexport.fTypeCode'), type: t('edit.fexport.fType'), status: t('edit.fexport.fStatus'), from: t('edit.fexport.fFrom'),
    to: t('edit.fexport.fTo'), town: t('edit.fexport.fTown'), village: t('edit.fexport.fVillage'), role: t('edit.fexport.fRole'),
  }[key]
}

/**
 * 分類屬性欄位輸出的名稱：同名的（不同分類各有一個「樓層」）、跟基本欄位撞名的（reserved）加分類名稱區分。
 * 回「a欄位編號」→ 名稱
 */
export function attrFieldNames(fields: { id: number; name: string; ownerName?: string }[], reserved: string[] = []): Record<string, string> {
  const count = new Map<string, number>()
  for (const f of fields) count.set(f.name, (count.get(f.name) ?? 0) + 1)
  const taken = new Set(reserved.map((x) => x.toLowerCase()))
  const out: Record<string, string> = {}
  for (const f of fields) {
    const clash = (count.get(f.name) ?? 0) > 1 || taken.has(f.name.toLowerCase())
    out[`a${f.id}`] = clash && f.ownerName ? `${f.name}_${f.ownerName}` : f.name
  }
  return out
}
