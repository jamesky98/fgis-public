import { describe, expect, it } from 'vitest'
import { featureName, outlineCache, overlapItems, withSharers, type OverlapItem, type OverlapRules } from './overlap'
import type { Outline } from './outline'

type C = { layer: string; id: number | null; name?: string | null }
const ORDER = ['landmark_point', 'water_line', 'building', 'landmark_area', 'water_area']
const TITLES: Record<string, string> = { landmark_point: '地標', water_line: '水系（線）', building: '建物', landmark_area: '區塊', water_area: '水系（面）' }
const rules: OverlapRules<C> = {
  featureId: (c) => c.id,
  rank: (c) => ORDER.indexOf(c.layer),
  name: (c) => c.name,
  layerName: (c) => TITLES[c.layer] ?? c.layer,
}
const keys = (cs: C[]) => overlapItems(cs, rules).map((i) => i.key)

describe('overlapItems（開發期程第 12 項：疊著好幾筆時的清單）', () => {
  it('依疊放順序排，第一筆就是照舊選的最上層；點到的順序不影響', () => {
    const cs: C[] = [{ layer: 'water_area', id: 5 }, { layer: 'building', id: 2 }, { layer: 'landmark_point', id: 1 }]
    expect(keys(cs)).toEqual(['f1', 'f2', 'f5'])
    expect(keys([...cs].reverse())).toEqual(['f1', 'f2', 'f5'])
  })
  it('同一筆只列一次，留最上層的那個形狀（地標點與它的區塊、河川的線與河道面、跨圖磚切開的同一棟）', () => {
    const cs: C[] = [
      { layer: 'landmark_area', id: 1, name: '區塊' }, { layer: 'water_area', id: 9 }, { layer: 'building', id: 2 },
      { layer: 'landmark_point', id: 1, name: '點' }, { layer: 'water_line', id: 9 }, { layer: 'building', id: 2 },
    ]
    const items = overlapItems(cs, rules)
    expect(items.map((i) => [i.key, i.pick.layer])).toEqual([['f1', 'landmark_point'], ['f9', 'water_line'], ['f2', 'building']])
    expect(overlapItems([...cs].reverse(), rules).map((i) => [i.key, i.pick.layer]))
      .toEqual([['f1', 'landmark_point'], ['f9', 'water_line'], ['f2', 'building']])
  })
  it('不能選的圖層不列；沒有圖徵 id（或不是數字）的各自列，不會被當成 0 而合在一起', () => {
    const cs: C[] = [{ layer: 'transport_label', id: 3 }, { layer: 'building', id: null }, { layer: 'building', id: NaN }, { layer: 'building', id: 0 }]
    const items = overlapItems(cs, rules)
    expect(items.map((i) => [i.key, i.featureId])).toEqual([['i1', null], ['i2', null], ['f0', 0]])
  })
  it('名稱與副標：沒有名稱（或空白）寫「（沒有名稱）」；副標是圖層與編號', () => {
    const items = overlapItems([{ layer: 'building', id: 205381, name: ' 中友百貨C棟 ' }, { layer: 'water_area', id: 7, name: '  ' }, { layer: 'landmark_area', id: null }], rules)
    expect(items.map((i) => [i.title, i.sub])).toEqual([
      ['中友百貨C棟', '建物・#205381'], ['（沒有名稱）', '區塊'], ['（沒有名稱）', '水系（面）・#7'],
    ])
  })
})

describe('withSharers（0088：路口面的重疊清單也列出連結它的道路）', () => {
  const item = (id: number, title: string): OverlapItem<string> => ({ key: `f${id}`, featureId: id, title, sub: `#${id}`, pick: `p${id}` })
  it('插在那一筆後面、第一筆不變；已經在清單上的不重複；沒有名稱的照樣列', () => {
    const items = [item(1, '甲路／乙路口'), item(3, '乙路'), item(9, '潮洋里')]
    const out = withSharers(items, (it) => (it.featureId === 1
      ? [{ featureId: 2, title: '甲路', sub: '道路・#2', pick: 'p2' }, { featureId: 3, title: '乙路', sub: '道路・#3', pick: 'p3x' },
         { featureId: 4, title: null, sub: '道路・#4', pick: 'p4' }]
      : []))
    expect(out.map((i) => [i.key, i.title, i.pick])).toEqual([
      ['f1', '甲路／乙路口', 'p1'], ['f2', '甲路', 'p2'], ['f4', '（沒有名稱）', 'p4'], ['f3', '乙路', 'p3'], ['f9', '潮洋里', 'p9'],
    ])
  })
  it('沒有共用的：清單照舊', () => {
    const items = [item(5, '建物')]
    expect(withSharers(items, () => [])).toEqual(items)
  })
})

describe('outlineCache', () => {
  it('同一筆只取一次；取不到（錯誤）回 null；clear 之後重取', async () => {
    const calls: number[] = []
    const c = outlineCache(async (id) => {
      calls.push(id)
      if (id === 2) throw new Error('500')
      return { id, shapes: [] } as Outline
    })
    expect((await c.get(1))?.id).toBe(1)
    expect((await c.get(1))?.id).toBe(1)
    expect(await c.get(2)).toBeNull()
    c.clear()
    await c.get(1)
    expect(calls).toEqual([1, 2, 1])
  })
})

describe('featureName（0107：點選清單的名稱依介面語言）', () => {
  it('英文：label_en → name_en → label → name；其他語言反過來', () => {
    expect(featureName({ label: '甲', name: '甲路', label_en: 'A', name_en: 'A Rd' }, true)).toBe('A')
    expect(featureName({ name: '甲路', name_en: 'A Rd' }, true)).toBe('A Rd')
    expect(featureName({ name: '甲路' }, true)).toBe('甲路')
    expect(featureName({ label: '甲', name_en: 'A Rd' }, false)).toBe('甲')
    expect(featureName({ name_en: 'A Rd' }, false)).toBe('A Rd')
    expect(featureName({ label: '', name: null }, false)).toBeNull()
  })
})
