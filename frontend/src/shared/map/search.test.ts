import { describe, expect, it } from 'vitest'
import { describeHit, hitLayer, hitPick, hitStateText, parseIdQuery, searchFeatures, SearchError, targetZoom, type SearchHit } from './search'

const hit = (over: Partial<SearchHit> = {}): SearchHit => ({
  kind: 'landmark', id: 7, name: '萬家福臺中店', matchedName: null, match: 'name', typeCode: 'LMK.LIFE.HYPER',
  typeName: '量販店', townName: '西屯區', villageName: '何安里', lon: 120.65, lat: 24.16, minZoom: 14, labelMinZoom: 15,
  layer: 'landmark_point', queryId: 7, geomId: null, bbox: null,
  ...over,
})

describe('hitLayer、hitPick（0041：交通、水系）', () => {
  it('點：圖層由資料庫決定，查詢以 feature id、沒有 geom_id', () => {
    expect(hitLayer(hit())).toBe('landmark_point')
    expect(hitPick(hit())).toEqual({ layer: 'landmark_point', id: 7, props: {} })
  })
  it('交通線：主鍵 (id, geom_id) 放在屬性', () => {
    const r = hit({ kind: 'transport', id: 205, layer: 'transport_line', queryId: 205, geomId: 9001, bbox: [120.6, 24.1, 120.8, 24.3] })
    expect(hitLayer(r)).toBe('transport_line')
    expect(hitPick(r)).toEqual({ layer: 'transport_line', id: 205, props: { id: 205, geom_id: 9001 } })
  })
  it('沒有幾何的圖徵（0070，kind＝group）：沒有圖層，不查 GeoServer（hitPick 回 null，改查成員）；說明照樣寫分類與經過的區', () => {
    const g = hit({ kind: 'group', id: 30, name: '台灣大道', layer: null, queryId: 30, typeName: '道路', townName: '中區、西區', villageName: null,
      bbox: [120.6, 24.1, 120.7, 24.2] })
    expect([hitLayer(g), hitPick(g)]).toEqual([null, null])
    expect(describeHit(g)).toEqual({ title: '台灣大道', subtitle: '道路・中區、西區', note: null })
  })
})

function fakeFetch(status: number, body: unknown, seen: string[] = []): typeof fetch {
  return (async (url: string) => {
    seen.push(url)
    return new Response(typeof body === 'string' ? body : JSON.stringify(body), { status })
  }) as unknown as typeof fetch
}

describe('searchFeatures', () => {
  it('查詢字編碼後送出，帶地圖中心與筆數；回傳結果', async () => {
    const seen: string[] = []
    const r = await searchFeatures('台中 車站&x', { near: [120.6869, 24.1373], limit: 5, fetch: fakeFetch(200, { results: [hit()] }, seen) })
    expect(r).toEqual([hit()])
    const u = new URL(seen[0], 'http://x')
    expect(u.pathname).toBe('/api/search')
    expect(u.searchParams.get('q')).toBe('台中 車站&x')
    expect(u.searchParams.get('near')).toBe('120.686900,24.137300')
    expect(u.searchParams.get('limit')).toBe('5')
  })

  it('429：提示稍候；400：用後端的訊息；非 JSON 的錯誤頁：預設訊息', async () => {
    await expect(searchFeatures('a', { fetch: fakeFetch(429, '<html>') })).rejects.toMatchObject({ status: 429, message: '搜尋太頻繁，請稍候再試' })
    await expect(searchFeatures('a', { fetch: fakeFetch(400, { message: '請輸入搜尋文字' }) })).rejects.toMatchObject({ message: '請輸入搜尋文字' })
    const e = await searchFeatures('a', { fetch: fakeFetch(502, '<html>') }).catch((x) => x)
    expect(e).toBeInstanceOf(SearchError)
    expect(e.message).toBe('搜尋失敗（502）')
  })
})

describe('hitLayer、targetZoom', () => {
  it('圖層照資料庫給的（0041 起不由 kind 推）：地標查 landmark_point、建物查 building、河川面查 water_area', () => {
    expect(hitLayer(hit())).toBe('landmark_point')
    expect(hitLayer(hit({ kind: 'building', layer: 'building' }))).toBe('building')
    expect(hitLayer(hit({ kind: 'water', layer: 'water_area' }))).toBe('water_area')
  })

  it('放大到看得到名稱：名稱級低於 16 時取 16、高於 19 時取 19；沒有名稱級時用出現級', () => {
    expect(targetZoom(hit({ labelMinZoom: 12 }), 10)).toBe(16)
    expect(targetZoom(hit({ labelMinZoom: 17 }), 10)).toBe(17)
    expect(targetZoom(hit({ labelMinZoom: 22 }), 10)).toBe(19)
    expect(targetZoom(hit({ labelMinZoom: null, minZoom: 18 }), 10)).toBe(18)
    expect(targetZoom(hit({ labelMinZoom: null, minZoom: null }), 10)).toBe(17)
  })

  it('目前已經比目標更近就不拉遠', () => {
    expect(targetZoom(hit({ labelMinZoom: 15 }), 18.5)).toBe(18.5)
  })
})

describe('describeHit', () => {
  it('說明含分類與行政區；主名稱比對到時沒有比對依據', () => {
    expect(describeHit(hit())).toEqual({ title: '萬家福臺中店', subtitle: '量販店・西屯區何安里', note: null })
    expect(describeHit(hit({ match: 'name', matchedName: '萬家福臺中店' })).note).toBeNull()
  })

  it('搜舊名找到時標出舊名', () => {
    expect(describeHit(hit({ match: 'historical', matchedName: '家樂福臺中店' })).note).toBe('舊名：家樂福臺中店')
    expect(describeHit(hit({ match: 'class', matchedName: '市場' })).note).toBe('分類：市場')
  })

  it('沒有名稱的建物（只比對到別名）用比對到的名稱當標題；缺行政區時不留多餘符號', () => {
    expect(describeHit(hit({ name: null, match: 'alias', matchedName: '舊市府', townName: null, villageName: null, typeName: '建物' })))
      .toEqual({ title: '舊市府', subtitle: '建物', note: '別名：舊市府' })
  })
})

describe('「#編號」（0065）', () => {
  it('# 或全形＃接數字才當編號，前後空白可以有；純數字、夾字、沒有數字的都不算', () => {
    expect(parseIdQuery('#284439')).toBe(284439)
    expect(parseIdQuery(' ＃ 205381 ')).toBe(205381)
    expect(parseIdQuery('284439')).toBeNull()
    expect(parseIdQuery('#2844a')).toBeNull()
    expect(parseIdQuery('中友#3')).toBeNull()
    expect(parseIdQuery('#')).toBeNull()
  })
  it('說明：寫編號；編輯頁的結果另寫不是使用中的狀態、重複於誰（有名稱時帶名稱）、接合到誰', () => {
    expect(describeHit(hit({ id: 9, match: 'id', name: null }))).toEqual({ title: '（沒有名稱）', subtitle: '量販店・西屯區何安里', note: '編號 #9' })
    const st = { status: 'duplicate', statusName: '重複', duplicateOf: { id: 283829, name: null }, mergedInto: null }
    expect(describeHit(hit({ id: 284439, match: 'id', state: st })).note).toBe('編號 #284439・重複・重複於 #283829')
    expect(hitStateText({ status: 'active', statusName: '使用中', duplicateOf: null, mergedInto: { id: 5, name: '柳川' } })).toBe('接合到 #5「柳川」')
    expect(hitStateText(undefined)).toBe('')
  })
})
