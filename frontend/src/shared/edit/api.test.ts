import { describe, expect, it, vi } from 'vitest'
import {
  createEditApi, EDIT_BLOCKED_EVENT, EDIT_SAVED_EVENT, EditApiError, emptyGeneric, isSharedShape, sharedOwner, type JunctionInfo, genericForm, genericInput, isLandmarkKind, isTransportKind, LANDMARK, SITE, sameName, shapeShowAt,
  TRANSPORT_AREA, TRANSPORT_LINE,
  typeLabel, typeOrder, bareForm, bareInput, type BareProps, type GenericProps, type TypeOption,
} from './api'

function recorder(status = 200, body: unknown = { features: [] }) {
  const calls: { url: string; init: RequestInit }[] = []
  const f = (async (url: string, init: RequestInit) => {
    calls.push({ url, init })
    return new Response(typeof body === 'string' ? body : JSON.stringify(body), { status })
  }) as unknown as typeof fetch
  return { calls, f }
}

const POINT = { type: 'Point' as const, coordinates: [120.6869, 24.1373] }

describe('createEditApi', () => {
  it('修改：PUT 整筆資料並帶 baseVersion；不用快取、帶 cookie', async () => {
    const r = recorder(200, { type: 'Feature', id: 7, properties: {} })
    const api = createEditApi(r.f)
    await api.updateFeature(7, 3, { ...emptyGeneric('LMK.LIFE.HYPER'), name: '萬家福' })
    const { url, init } = r.calls[0]
    expect(url).toBe('/api/edit/features/7')
    expect(init.method).toBe('PUT')
    expect(init.cache).toBe('no-store')
    expect(init.credentials).toBe('same-origin')
    expect(JSON.parse(init.body as string)).toMatchObject({ name: '萬家福', baseVersion: 3 })
  })

  it('地標（0083 起走通用編輯）：新增帶主點與坐落於的建物；改基本資料帶坐落於（null＝解除）', async () => {
    const r = recorder(200, { type: 'Feature', id: 9, properties: {} })
    const api = createEditApi(r.f)
    await api.createFeature({ ...emptyGeneric('LMK.LIFE.CONV'), name: '冒煙門市', locatedIn: 9101 }, 'anchor', POINT)
    await api.updateFeature(9, 2, { ...emptyGeneric('LMK.LIFE.CONV'), locatedIn: null })
    const body = (i: number) => JSON.parse(r.calls[i].init.body as string)
    expect([r.calls[0].url, body(0).role, body(0).geometry, body(0).locatedIn]).toEqual(['/api/edit/features', 'anchor', POINT, 9101])
    expect([r.calls[1].url, body(1).locatedIn, body(1).baseVersion]).toEqual(['/api/edit/features/9', null, 2])
    expect([isLandmarkKind(LANDMARK), isLandmarkKind(SITE), isLandmarkKind('x:building:area'), isLandmarkKind(null)]).toEqual([true, true, false, false])
  })

  it('通用編輯（建物 0080 起）：新增、加形狀帶吸附到相鄰形狀邊上加的頂點；改基本資料帶要解除坐落於的地標；沒有就不帶', async () => {
    const r = recorder(200, { type: 'Feature', id: 9, properties: {} })
    const api = createEditApi(r.f)
    const sq = { type: 'Polygon' as const, coordinates: [[[120, 24], [120.1, 24], [120.1, 24.1], [120, 24]]] }
    const lk = [{ id: 71, featureId: 10, baseVersion: 2, geometry: sq }]
    await api.createFeature(emptyGeneric('STR.BLD'), 'footprint', sq, lk)
    await api.createFeature(emptyGeneric('STR.BLD'), 'footprint', sq)
    await api.addShape(9, 3, 'footprint', sq, lk)
    await api.updateFeature(9, 3, emptyGeneric('STR.BLD'), [{ id: 11, baseVersion: 2 }])
    await api.updateFeature(9, 4, emptyGeneric('STR.BLD'), [])
    const body = (i: number) => JSON.parse(r.calls[i].init.body as string)
    expect([body(0).linked, 'linked' in body(1), body(2).linked]).toEqual([lk, false, lk])
    expect([r.calls[3].url, body(3).unlinkOccupants, 'unlinkOccupants' in body(4)]).toEqual(['/api/edit/features/9', [{ id: 11, baseVersion: 2 }], false])
  })

  it('單線勾選（23-3；交通 0085 起）：改形狀帶 asShape，沒勾選就不帶；交通的種類', async () => {
    const r = recorder(200, { type: 'Feature', id: 7701, properties: {} })
    const api = createEditApi(r.f)
    const LINE = { type: 'MultiLineString' as const, coordinates: [[[120.6858, 24.136], [120.69, 24.136]]] }
    await api.updateShape(7701, { featureId: 9311, baseVersion: 1, geometry: LINE, asShape: true })
    await api.updateShape(7701, { featureId: 9311, baseVersion: 2, geometry: LINE })
    const body = (i: number) => JSON.parse(r.calls[i].init.body as string)
    expect([r.calls[0].url, r.calls[0].init.method, body(0).asShape, body(0).baseVersion, body(0).geometry]).toEqual(['/api/edit/shapes/7701', 'PUT', true, 1, LINE])
    expect('asShape' in body(1)).toBe(false)
    expect([isTransportKind(TRANSPORT_LINE), isTransportKind(TRANSPORT_AREA), isTransportKind('x:water:line'), TRANSPORT_LINE]).toEqual([true, true, false, 'x:transport:line'])
  })

  it('刪除帶版本號（拿舊畫面的人不能把別人剛改過的關掉）', async () => {
    const r = recorder(200, { type: 'Feature', id: 7, properties: {} })
    await createEditApi(r.f).removeFeature(7, 4)
    expect([r.calls[0].url, r.calls[0].init.method]).toEqual(['/api/edit/features/7?baseVersion=4', 'DELETE'])
  })

  it('一起歇業（0083 起在 /api/edit/features 底下）：先列子圖徵；送父圖徵版本號與編輯者確認的子圖徵清單', async () => {
    const r = recorder(200, { parts: [{ id: 11, name: 'A' }] })
    const api = createEditApi(r.f)
    expect(await api.parts(7)).toEqual([{ id: 11, name: 'A' }])
    await api.closeWithParts(7, 2, [11, 12])
    expect(r.calls[0].url).toBe('/api/edit/features/7/parts')
    expect([r.calls[1].url, JSON.parse(r.calls[1].init.body as string)])
      .toEqual(['/api/edit/features/7/close-with-parts', { baseVersion: 2, partIds: [11, 12] }])
  })

  it('舊的合併、解除合併、單獨合併水系、所屬主體已拿掉（0058）', () => {
    const api = createEditApi(recorder().f) as Record<string, unknown>
    expect(['merge', 'mergeWater', 'merges', 'unmerge'].filter((k) => k in api)).toEqual([])
    // 0080：建物的整筆合併面、併成多塊、拆開拿掉（改用通用的 pairShapes、splitShapes）
    expect(['mergeArea', 'collectArea', 'splitBuilding'].filter((k) => k in api)).toEqual([])
    // 0083：地標、區塊的舊讀寫（list、get、create、update、remove）拿掉，改用通用的
    expect(['list', 'get', 'create', 'update', 'remove'].filter((k) => k in api)).toEqual([])
  })

  it('讀取範圍：經緯度 6 位小數，含已歇業時加 inactive=1', async () => {
    const r = recorder()
    const api = createEditApi(r.f)
    await api.listShapes(['landmark_area', 'building'], [120.68, 24.13, 120.69, 24.14], true)
    const u = new URL(r.calls[0].url, 'http://x')
    expect([u.pathname, u.searchParams.get('layer')]).toEqual(['/api/edit/shapes', 'landmark_area,building'])
    expect(u.searchParams.get('bbox')).toBe('120.680000,24.130000,120.690000,24.140000')
    expect(u.searchParams.get('inactive')).toBe('1')
  })

  it('錯誤：用後端的訊息；409 標為版本衝突；非 JSON 的錯誤頁用預設訊息', async () => {
    const conflict = createEditApi(recorder(409, { message: '這筆資料已被其他人修改' }).f)
    const e = (await conflict.removeFeature(1, 3).catch((x: unknown) => x)) as EditApiError
    expect(e).toBeInstanceOf(EditApiError)
    expect([e.message, e.isConflict]).toEqual(['這筆資料已被其他人修改', true])
    const html = createEditApi(recorder(502, '<html>').f)
    const e2 = await html.options().catch((x) => x)
    expect([e2.message, e2.isConflict]).toEqual(['錯誤 502', false])
  })
})

describe('切路口與共用的面（0088，T2b）', () => {
  const FACE = { type: 'MultiPolygon' as const, coordinates: [[[[120.68, 24.13], [120.681, 24.13], [120.681, 24.131], [120.68, 24.13]]]] }
  const INFO: JunctionInfo = { id: 501, name: '甲路／乙路口', version: 1, geomId: 601, area: 320, face: FACE,
    roads: [{ id: 11, name: '甲路', typeName: '市區道路二級' }, { id: 12, name: '乙路', typeName: '市區道路三級' }] }
  it('預覽只送交會點；確認送回預覽看到的道路 id 與路口面', async () => {
    const r = recorder(200, INFO)
    const api = createEditApi(r.f)
    await api.previewJunction([120.6466, 24.1636])
    await api.cutJunction([120.6466, 24.1636], INFO)
    const body = (i: number) => JSON.parse(r.calls[i].init.body as string)
    expect([r.calls[0].url, r.calls[0].init.method, body(0)]).toEqual(['/api/edit/junctions/preview', 'POST', { at: [120.6466, 24.1636] }])
    expect([r.calls[1].url, body(1)]).toEqual(['/api/edit/junctions', { at: [120.6466, 24.1636], expect: { roads: [11, 12], face: FACE } }])
  })
  it('sharedOwner：道路底下（drawn＝false）的共用面回畫它的那筆；路口自己的、不共用的回 null', () => {
    const w = [{ id: 11, name: '甲路', drawn: false }, { id: 501, name: '甲路／乙路口', drawn: true }]
    expect(sharedOwner({ drawn: false, sharedWith: w })?.id).toBe(501)
    expect(sharedOwner({ drawn: true, sharedWith: w })).toBeNull()
    expect(sharedOwner({ drawn: false, sharedWith: null })).toBeNull()
    expect([isSharedShape({ sharedWith: w }), isSharedShape({ sharedWith: null }), isSharedShape({ sharedWith: [] })]).toEqual([true, false, false])
  })
})

describe('sameName（建物與坐落於它的地標同名：只提示，決策紀錄第 27 條）', () => {
  it('台、臺視為相同，前後空白不算；空白名稱不算同名', () => {
    expect(sameName('台中車站', '臺中車站')).toBe(true)
    expect(sameName('臺中車站', '台中車站 ')).toBe(true)
    expect(sameName('臺中車站', '臺中車站大樓')).toBe(false)
    expect(sameName('', '')).toBe(false)
    expect(sameName(null, null)).toBe(false)
    expect(sameName('  ', '')).toBe(false)
    expect(sameName('中友百貨', null)).toBe(false)
  })
})

describe('typeLabel', () => {
  const types: TypeOption[] = [
    { code: 'LMK', name: '地標', parent: null, allowsFootprint: true },
    { code: 'LMK.LIFE', name: '生活機能設施及機構', parent: 'LMK', allowsFootprint: true },
    { code: 'LMK.LIFE.CONV', name: '便利商店', parent: 'LMK.LIFE', allowsFootprint: true },
  ]
  it('依階層顯示（不含頂層「地標」）；不認得的代碼原樣顯示', () => {
    expect(typeLabel(types, 'LMK.LIFE.CONV')).toBe('生活機能設施及機構 › 便利商店')
    expect(typeLabel(types, 'LMK')).toBe('LMK')
    expect(typeLabel(types, 'LMK.X')).toBe('LMK.X')
  })
})

describe('typeOrder（0031：依上層排，不看代碼切段）', () => {
  // 量販店的代碼是 LMK.LIFE.HYPER，但上層是購物場所（LMK.9950100）
  const types: TypeOption[] = [
    { code: 'LMK.LIFE.HYPER', name: '量販店', parent: 'LMK.9950100', allowsFootprint: true, sort: 20 },
    { code: 'LMK', name: '地標', parent: null, allowsFootprint: true },
    { code: 'LMK.LIFE.FOOD', name: '餐飲', parent: 'LMK.LIFE', allowsFootprint: true, sort: 80 },
    { code: 'LMK.9950100', name: '購物場所', parent: 'LMK.LIFE', allowsFootprint: true, sort: 1 },
    { code: 'LMK.LIFE', name: '生活機能設施及機構', parent: 'LMK', allowsFootprint: true, sort: 50 },
    { code: 'LMK.GOV', name: '政府機關及單位', parent: 'LMK', allowsFootprint: true, sort: 10 },
  ]
  it('最上層不列出；下層緊接在上層後面、依 sort 排；縮排依上層的鏈', () => {
    expect(typeOrder(types)).toEqual([
      { code: 'LMK.GOV', depth: 0 }, { code: 'LMK.LIFE', depth: 0 }, { code: 'LMK.9950100', depth: 1 },
      { code: 'LMK.LIFE.HYPER', depth: 2 }, { code: 'LMK.LIFE.FOOD', depth: 1 },
    ])
    expect(typeLabel(types, 'LMK.LIFE.HYPER')).toBe('生活機能設施及機構 › 購物場所 › 量販店')
  })
})

describe('水系的換成面級別（0052；0077 起是通用編輯的表單）', () => {
  const W: GenericProps = {
    id: 9, name: '筏子溪', shortName: null, typeCode: 'WTR.9510100', extraTypes: [], mainCode: 'WTR', status: 'active', noGeom: false,
    generic: true, nShapes: 4, nMembers: 0, endStatus: 'demolished',
    version: 4, updatedAt: '2026-10-24T00:00:00Z', updatedBy: null, shapeZoom: null, shapeZoomAuto: 16, shapeWidthM: 26.1,
    existFrom: '1990-01-01', existFromPrec: 'Y', existTo: null, existToPrec: null,
  }
  it('存在時間（0064）讀進表單再送出', () => {
    expect(genericInput(genericForm(W))).toMatchObject({ existFrom: '1990-01-01', existFromPrec: 'Y', existTo: null, existToPrec: null })
  })
  it('讀到的值照送：null（自動）也要送，才能從手動改回自動；手動值照送', () => {
    expect(genericInput(genericForm(W))).toHaveProperty('shapeZoom', null)
    expect(genericInput(genericForm({ ...W, shapeZoom: 13 }))).toHaveProperty('shapeZoom', 13)
  })
  it('沒讀到這欄（舊後端）或新增時不送（不會把手動值清掉）', () => {
    const { shapeZoom: _, ...old } = W
    expect('shapeZoom' in genericInput(genericForm(old as GenericProps))).toBe(false)
    expect('shapeZoom' in genericInput(emptyGeneric())).toBe(false)
  })
  it('坐落於（0082）：地標才帶（沒有坐落於時是 null，送出＝不變）；其他種類不帶（後端就不動）', () => {
    const L: GenericProps = { ...W, typeCode: 'LMK.LIFE.CONV', mainCode: 'LMK', locatedIn: 9101, locatedReview: 'auto' }
    expect(genericForm(L).locatedIn).toBe(9101)
    expect(genericForm({ ...L, locatedIn: null }).locatedIn).toBeNull()
    expect(genericForm({ ...L, locatedIn: undefined }).locatedIn).toBeNull()
    expect('locatedIn' in genericForm({ ...W, locatedIn: 5 })).toBe(false)
  })
})

describe('沒有幾何的圖徵（0070、0071；0078 起走通用編輯）', () => {
  const B: BareProps = { id: 9, name: '台灣大道', shortName: null, typeCode: 'TRN.ROAD', extraTypes: ['LMK.X'], mainCode: 'TRN', status: 'active', noGeom: true,
    existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, generic: true, nShapes: 0, nMembers: 2, endStatus: 'demolished',
    version: 3, updatedAt: '', updatedBy: null }
  it('新增：名稱、分類；從關係新增上級時帶子圖徵與它的版本號', async () => {
    const r = recorder(201, { type: 'Feature', id: 9, geometry: null, properties: B })
    const api = createEditApi(r.f)
    await api.createBare('台灣大道', 'TRN.ROAD')
    await api.createBare('台灣大道', 'TRN.ROAD', { id: 12, version: 4 })
    expect(r.calls.map((c) => [c.url, c.init.method])).toEqual([['/api/edit/features', 'POST'], ['/api/edit/features', 'POST']])
    const base = { name: '台灣大道', shortName: null, typeCode: 'TRN.ROAD', extraTypes: [], status: 'active', noGeom: true }
    expect(JSON.parse(r.calls[0].init.body as string)).toEqual(base)
    expect(JSON.parse(r.calls[1].init.body as string)).toEqual({ ...base, childId: 12, childVersion: 4 })
  })
  it('修改帶版本號、刪除帶版本號；表單的空白簡稱送 null、不送成員數', async () => {
    const r = recorder(200, { type: 'Feature', id: 9, geometry: null, properties: B })
    const api = createEditApi(r.f)
    await api.updateFeature(9, 3, bareInput({ ...bareForm(B), shortName: '  ' }))
    await api.removeFeature(9, 3)
    expect(r.calls[0].url).toBe('/api/edit/features/9')
    const body = JSON.parse(r.calls[0].init.body as string)
    expect(body).toMatchObject({ name: '台灣大道', shortName: null, typeCode: 'TRN.ROAD', extraTypes: ['LMK.X'], baseVersion: 3 })
    expect('nMembers' in body).toBe(false)
    expect([r.calls[1].url, r.calls[1].init.method]).toEqual(['/api/edit/features/9?baseVersion=3', 'DELETE'])
  })
})

describe('顯示對象移到哪裡（shapeShowAt，0086）', () => {
  // 中區建國路那種彎曲的路：外接範圍中心在形狀外面，後端給的 at 在線上（使用者 2026-11-10）
  const bbox: [number, number, number, number] = [120.680, 24.130, 120.690, 24.140]
  it('有 at 就移到 at（形狀上的點），不是外接範圍中心', () => {
    expect(shapeShowAt({ bbox, at: [120.690, 24.1351] })).toEqual([120.690, 24.1351])
  })
  it('0086 以前的後端沒有 at：退回外接範圍中心', () => {
    const [lon, lat] = shapeShowAt({ bbox })
    expect(lon).toBeCloseTo(120.685, 9)
    expect(lat).toBeCloseTo(24.135, 9)
  })
})

describe('審查流程的通知與移除（第 49 條第 15 點 P3）', () => {
  async function told(status: number, act: (api: ReturnType<typeof createEditApi>) => Promise<unknown>) {
    const names: string[] = []
    vi.stubGlobal('window', { dispatchEvent: (e: Event) => names.push(e.type) })
    const r = recorder(status, { message: 'x' })
    await act(createEditApi(r.f)).catch(() => {})
    vi.unstubAllGlobals()
    return { names, calls: r.calls }
  }
  const save = (api: ReturnType<typeof createEditApi>) => api.updateFeature(7, 3, emptyGeneric('LMK.LIFE.HYPER'))
  it('存檔成功通知一種、被 409 擋下通知另一種、其他錯誤不通知', async () => {
    expect((await told(200, save)).names).toEqual([EDIT_SAVED_EVENT])
    expect((await told(409, save)).names).toEqual([EDIT_BLOCKED_EVENT])
    expect((await told(422, save)).names).toEqual([])
  })
  it('移除第幾次起：送次數；審查的動作自己不通知（成功、409 都是）', async () => {
    const ok = await told(200, (api) => api.reviewDrop(12, 3))
    expect(ok.calls[0].url).toBe('/api/edit/review/12/drop')
    expect(ok.calls[0].init.method).toBe('POST')
    expect(JSON.parse(ok.calls[0].init.body as string)).toEqual({ seq: 3 })
    expect(ok.names).toEqual([])
    expect((await told(409, (api) => api.reviewDrop(12, 3))).names).toEqual([])
  })
})
