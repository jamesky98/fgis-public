import { describe, expect, it } from 'vitest'
import { createEditLayers } from './editLayers'
import { LANDMARK, SITE } from '@/shared/edit/api'

const pt = (id: number, name: string, lon = 120.68) => ({
  type: 'Feature', id, geometry: { type: 'Point', coordinates: [lon, 24.13] }, properties: { name, version: 1, status: 'active' },
})

describe('重讀範圍時保留正在編輯的圖徵（2026-10-12：選取中移動地圖要能讀新範圍）', () => {
  it('keep 裡的原物件留著（連同還沒存的修改），新讀到的同 id 丟掉；其餘換成新資料、範圍外的移除', () => {
    const L = createEditLayers()
    L.ensureGeneric(LANDMARK, 50)
    L.ensureGeneric(SITE, 35)
    L.replace(LANDMARK, [pt(1, '甲'), pt(2, '乙'), pt(3, '丙')])
    const editing = L.sources[LANDMARK].getFeatureById(2)!
    editing.set('name', '乙（改到一半）')
    const other = L.sources[LANDMARK].getFeatureById(1)!
    L.replace(LANDMARK, [pt(1, '甲新'), pt(2, '乙新'), pt(4, '丁')], new Set([editing]))
    const s = L.sources[LANDMARK]
    expect(s.getFeatureById(2)).toBe(editing)
    expect(editing.get('name')).toBe('乙（改到一半）')
    expect(s.getFeatures().filter((f) => f.getId() === 2)).toHaveLength(1)
    expect(s.getFeatureById(1)).not.toBe(other)
    expect(s.getFeatureById(1)!.get('name')).toBe('甲新')
    expect(s.getFeatureById(3)).toBeNull()
    expect(s.getFeatureById(4)!.get('__kind')).toBe(LANDMARK)
  })

  it('正在編輯的那一筆不在新範圍裡（地圖移遠了）也留著；不在 keep 的照常移除', () => {
    const L = createEditLayers()
    L.ensureGeneric(LANDMARK, 50)
    L.ensureGeneric(SITE, 35)
    L.replace(SITE, [pt(7, '舊區塊'), pt(8, '別的區塊')])
    const editing = L.sources[SITE].getFeatureById(7)!
    L.replace(SITE, [pt(9, '遠處')], new Set([editing]))
    expect(L.sources[SITE].getFeatureById(7)).toBe(editing)
    expect(L.sources[SITE].getFeatureById(8)).toBeNull()
    expect(L.sources[SITE].getFeatureById(9)).not.toBeNull()
  })

  it('沒給 keep：全部換成新資料（原本的行為）', () => {
    const L = createEditLayers()
    L.ensureGeneric(LANDMARK, 50)
    L.ensureGeneric(SITE, 35)
    L.replace(LANDMARK, [pt(1, '甲')])
    const old = L.sources[LANDMARK].getFeatureById(1)
    L.replace(LANDMARK, [pt(1, '甲新')])
    expect(L.sources[LANDMARK].getFeatureById(1)).not.toBe(old)
  })
})
