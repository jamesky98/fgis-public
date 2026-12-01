import { describe, expect, it } from 'vitest'
import { attrFieldNames, BASE_KEYS, exportKeysOfRow, exportLayerName } from './featureExport'

describe('系統圖徵匯出（開發期程第 12 項）', () => {
  it('圖層清單的一列對到匯出的「圖層:點線面」（資料庫 core.shape_layer 的圖層）；不是地圖圖層的沒有', () => {
    expect(['landmark', 'landmark_area', 'building', 'transport_area', 'transport_line', 'water_area', 'water_line'].map((k) => exportKeysOfRow(k as never)))
      .toEqual([['landmark_point:point'], ['landmark_area:area'], ['building:area'], ['transport:area'], ['transport:line'], ['water:area'], ['water:line']])
    expect(exportKeysOfRow('x:boundary:line' as never)).toEqual(['boundary:line'])
    expect(exportKeysOfRow('helpers' as never)).toEqual([])
    expect(exportKeysOfRow('basemap' as never)).toEqual([])
  })
  it('圖層名稱：只有一種形狀的內建圖層用圖層名；交通、水系、新圖層、少見的形狀加點線面', () => {
    expect(exportLayerName('landmark_point:point')).toBe('地標點')
    expect(exportLayerName('building:area')).toBe('建物')
    expect(exportLayerName('landmark_area:area')).toBe('地標_範圍與區塊')
    expect(exportLayerName('transport:line')).toBe('交通_線')
    expect(exportLayerName('water:area')).toBe('水系_面')
    expect(exportLayerName('boundary:line', { boundary: '界線' })).toBe('界線_線')
    // 建物有點（少見）：不能也叫「建物」，否則和建物面撞名
    expect(exportLayerName('building:point')).toBe('建物_點')
    expect(exportLayerName('unknown:area')).toBe('unknown_面')
  })
  it('屬性欄位的名稱：同名的、跟基本欄位撞名的加分類名稱；其他照原名', () => {
    const r = attrFieldNames([
      { id: 3, name: '樓層', ownerName: '建物' },
      { id: 9, name: '樓層', ownerName: '車站' },
      { id: 5, name: '結構', ownerName: '建物' },
      { id: 7, name: '名稱', ownerName: '店' },
    ], ['編號', '名稱'])
    expect(r).toEqual({ a3: '樓層_建物', a9: '樓層_車站', a5: '結構', a7: '名稱_店' })
  })
  it('基本欄位的鍵和後端一致（順序就是輸出順序）', () => {
    expect([...BASE_KEYS]).toEqual(['id', 'name', 'short', 'name_en', 'type_code', 'type', 'status', 'from', 'to', 'town', 'village', 'role'])
  })
})
