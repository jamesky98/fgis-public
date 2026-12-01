import { describe, expect, it } from 'vitest'
import { buildQueryUrl, displayRows, loadPlaceNames, placeNames, queryFeature, QueryError } from './featureQuery'

const params = (url: string) => new URL(url, 'http://x').searchParams

describe('buildQueryUrl', () => {
  it('地標點、建物：以 feature id 查（featureID=<圖層>.<id>）', () => {
    const p = params(buildQueryUrl({ layer: 'landmark_point', id: 283826, props: {} })!)
    expect(p.get('typeNames')).toBe('fgis:landmark_point')
    expect(p.get('featureID')).toBe('landmark_point.283826')
    expect(p.get('outputFormat')).toBe('application/json')
  })

  it('地標面：圖磚沒有 feature id，以屬性的 id、geom_id 用 CQL 查', () => {
    const p = params(buildQueryUrl({ layer: 'landmark_area', id: null, props: { id: 340224, geom_id: 350632 } })!)
    expect(p.get('CQL_FILTER')).toBe('id=340224 AND geom_id=350632')
    expect(p.get('featureID')).toBeNull()
  })

  it('交通、水系（0032）：主鍵也是 (id, geom_id)，以 CQL 查', () => {
    for (const layer of ['transport_line', 'transport_area', 'water_line', 'water_area'] as const) {
      const p = params(buildQueryUrl({ layer, id: null, props: { id: 5, geom_id: 9 } })!)
      expect(p.get('typeNames')).toBe(`fgis:${layer}`)
      expect(p.get('CQL_FILTER')).toBe('id=5 AND geom_id=9')
    }
  })

  it('後台新增的圖層（0072）：都查 extra_feature，主鍵 (id, geom_id)', () => {
    const p = params(buildQueryUrl({ layer: 'extra_feature', id: null, props: { id: 7, geom_id: 8, mvt_layer: 'boundary' } })!)
    expect(p.get('typeNames')).toBe('fgis:extra_feature')
    expect(p.get('CQL_FILTER')).toBe('id=7 AND geom_id=8')
    expect(buildQueryUrl({ layer: 'extra_feature', id: 7, props: {} })).toBeNull()
  })
  it('id 是 0 也算有指定（不用 truthy 判斷）', () => {
    expect(buildQueryUrl({ layer: 'building', id: 0, props: {} })).not.toBeNull()
    expect(buildQueryUrl({ layer: 'landmark_area', id: null, props: { id: 0, geom_id: 0 } })).not.toBeNull()
  })

  it('缺 id 不查（不送出查全部的請求）', () => {
    expect(buildQueryUrl({ layer: 'building', id: null, props: {} })).toBeNull()
    expect(buildQueryUrl({ layer: 'landmark_area', id: null, props: { id: 1 } })).toBeNull()
    expect(buildQueryUrl({ layer: 'landmark_area', id: null, props: { id: '1 OR 1=1', geom_id: 2 } })).toBeNull()
  })
})

describe('queryFeature', () => {
  it('不用快取、帶 cookie；401 告訴使用者重新登入', async () => {
    let init: RequestInit | undefined
    const f = async (_u: RequestInfo | URL, i?: RequestInit) => ((init = i), new Response('', { status: 401 }))
    await expect(queryFeature({ layer: 'building', id: 1, props: {} }, f)).rejects.toBeInstanceOf(QueryError)
    expect(init?.cache).toBe('no-store')
    expect(init?.credentials).toBe('same-origin')
  })

  it('回傳第一筆的屬性；查不到回 null', async () => {
    const ok = async () => new Response(JSON.stringify({ features: [{ properties: { name: '臺中車站' } }] }), { status: 200 })
    expect((await queryFeature({ layer: 'landmark_point', id: 1, props: {} }, ok))?.properties.name).toBe('臺中車站')
    const none = async () => new Response(JSON.stringify({ features: [] }), { status: 200 })
    expect(await queryFeature({ layer: 'landmark_point', id: 1, props: {} }, none)).toBeNull()
  })
})

describe('displayRows', () => {
  it('建物的結構、地上樓層不在基本資料表重複列（0044 起由分類屬性顯示代碼名稱與單位）', () => {
    const labels = displayRows({ house_type: '1', structure: '3', floors_above: 1, id: 5 }).map(([l]) => l)
    expect(labels).toEqual(['建物型態', '圖徵 id'])
  })
  it('依固定順序、中文欄名；空值不列；布林顯示是／否；內部欄位不顯示', () => {
    const rows = displayRows({ style_key: 'x', name: '臺中車站', village_code: null, is_featured: true, type_code: 'LMK.BLDG', short_name: '' })
    expect(rows).toEqual([['名稱', '臺中車站'], ['分類', 'LMK.BLDG'], ['重要地標', '是']])
  })
})

describe('行政區顯示名稱（0114；使用者 2026-11-25：原本顯示代碼）', () => {
  const P = { county_code: '66000', town_code: '66000010', village_code: '66000010003', id: 5 }
  it('名稱表還沒載入：照代碼；載入後換成名稱；表裡沒有的照代碼', async () => {
    placeNames.value = null
    expect(displayRows(P)).toEqual([['縣市', '66000'], ['鄉鎮市區', '66000010'], ['村里', '66000010003'], ['圖徵 id', '5']])
    const calls: string[] = []
    const f = (async (url: string) => {
      calls.push(url)
      return new Response(JSON.stringify({ counties: { 66000: '臺中市' }, towns: { 66000010: '中區' }, villages: { 66000010001: '大墩里' } }))
    }) as unknown as typeof fetch
    await loadPlaceNames(f)
    await loadPlaceNames(f)
    expect(calls).toEqual(['/api/places'])
    expect(displayRows(P)).toEqual([['縣市', '臺中市'], ['鄉鎮市區', '中區'], ['村里', '66000010003'], ['圖徵 id', '5']])
    placeNames.value = null
  })
  it('載入失敗：照代碼，不丟錯', async () => {
    placeNames.value = null
    await loadPlaceNames((async () => new Response('x', { status: 503 })) as unknown as typeof fetch)
    expect(placeNames.value).toBeNull()
    expect(displayRows({ town_code: '66000010' })).toEqual([['鄉鎮市區', '66000010']])
  })
})
