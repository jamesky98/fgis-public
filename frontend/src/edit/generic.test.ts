// 通用編輯的新圖層（全面整合 U2；決策紀錄第 34 條）：圖層清單的群組、同圖層連動、個人設定的預設與存讀、先選分類的選單、API 的網址
import { describe, expect, it } from 'vitest'
import { createEditApi, genericForm, genericKind, genericInput, isGenericKind, layerTypeChoices, parseGenericKind, type LayerTypeOption } from '@/shared/edit/api'
import type { MapLayerDef } from '@/shared/map/mapStyle'
import { applyGenericDefaults, defaultPrefs, loadPrefs, savePrefs } from './editSettings'
import { canSelect, genericGroups, snapKinds } from './layerPanel'
import { linkKinds } from './topology'
import { areaMergeText, pairBlocked } from './areaMerge'

const DEFS: MapLayerDef[] = [
  { code: 'landmark_point', name: '地標', order: 60, defaultOn: true, builtin: true, mains: ['LMK'] },
  { code: 'boundary', name: '界線', order: 55, defaultOn: true, builtin: false, mains: ['BND'] },
  { code: 'ctl', name: '控制點', order: 65, defaultOn: false, builtin: false, mains: ['CTL'] },
  { code: 'empty', name: '還沒指定分類', order: 70, defaultOn: true, builtin: false, mains: [] },
]
const T = (code: string, layer: string, roles: string[], selectable = true): LayerTypeOption =>
  ({ code, name: code, parent: null, allowsFootprint: false, roles, layer, selectable })
const TYPES = [
  T('BND', 'boundary', ['surface', 'centerline', 'anchor']),
  T('BND.9250000', 'boundary', ['surface', 'centerline', 'anchor']),
  T('BND.OLD', 'boundary', ['surface'], false),
  T('CTL', 'ctl', ['anchor']),
]

describe('種類代碼', () => {
  it('x:圖層:點線面', () => {
    expect(genericKind('boundary', 'area')).toBe('x:boundary:area')
    expect(parseGenericKind('x:boundary:line')).toEqual({ layer: 'boundary', dim: 'line' })
    expect([isGenericKind('x:boundary:area'), isGenericKind('water_area'), isGenericKind(null)]).toEqual([true, false, false])
  })
})

describe('圖層清單：一個圖層一個群組，點線面各一列', () => {
  it('只列分類允許的形狀；內建的、沒有分類的不列', () => {
    const g = genericGroups(DEFS, TYPES)
    expect(g.map((x) => [x.key, x.title, x.rows.map((r) => r.key)])).toEqual([
      ['x:boundary', '界線', ['x:boundary:area', 'x:boundary:line', 'x:boundary:point']],
      ['x:ctl', '控制點', ['x:ctl:point']],
    ])
    const r = g[0].rows[0]
    expect([r.title, r.edit, r.add, r.canSnap]).toEqual(['面', 'x:boundary:area', 'x:boundary:area', true])
  })
  it('選單還沒讀到（沒有分類）就沒有群組', () => {
    expect(genericGroups(DEFS, undefined)).toEqual([])
  })
})

describe('個人設定', () => {
  it('沒設定過：顯示照圖層預設、選得到、線與面吸附、點不吸附；設定過的不動', () => {
    const p = defaultPrefs()
    p.layerShow['x:boundary:line'] = false
    applyGenericDefaults(p, [
      { kind: 'x:boundary:area', defaultShow: true }, { kind: 'x:boundary:line', defaultShow: true },
      { kind: 'x:boundary:point', defaultShow: true }, { kind: 'x:ctl:point', defaultShow: false },
    ])
    expect([p.layerShow['x:boundary:area'], p.layerShow['x:boundary:line'], p.layerShow['x:ctl:point']]).toEqual([true, false, false])
    expect(p.snapTargets.filter((k) => k.startsWith('x:boundary'))).toEqual(['x:boundary:area', 'x:boundary:line'])
    expect(canSelect(p, 'x:boundary:area')).toBe(true)
    expect(canSelect(p, 'x:boundary:line')).toBe(false)   // 隱藏的選不到
    // 吸附關掉之後，重新套預設不會再打開
    p.snapTargets = p.snapTargets.filter((k) => k !== 'x:boundary:area')
    applyGenericDefaults(p, [{ kind: 'x:boundary:area', defaultShow: true }])
    expect(p.snapTargets).not.toContain('x:boundary:area')
  })

  it('存了再讀：新圖層的顯示、選取、透明度、吸附都留著（關掉的吸附也是）', () => {
    const p = defaultPrefs()
    applyGenericDefaults(p, [{ kind: 'x:boundary:area', defaultShow: true }, { kind: 'x:boundary:line', defaultShow: true }])
    p.snapTargets = p.snapTargets.filter((k) => k !== 'x:boundary:line')
    p.layerSelect['x:boundary:area'] = false
    p.layerTransparency['x:boundary:area'] = 40
    const store: Record<string, string> = {}
    savePrefs(p, { setItem: (k, v) => (store[k] = v) })
    const q = loadPrefs({ getItem: (k) => store[k] ?? null })
    expect([q.layerShow['x:boundary:area'], q.layerSelect['x:boundary:area'], q.layerTransparency['x:boundary:area']]).toEqual([true, false, 40])
    expect(q.snapTargets.filter((k) => k.startsWith('x:boundary'))).toEqual(['x:boundary:area'])
    applyGenericDefaults(q, [{ kind: 'x:boundary:line', defaultShow: true }])
    expect(q.snapTargets).not.toContain('x:boundary:line')   // 關過的沒有被預設打開
    expect(snapKinds(q)).toContain('x:boundary:area')
  })
})

describe('連動：同一個圖層的線、面之間，加上後台設定成連動的圖層（0079）', () => {
  const on = ['x:building:area', 'x:boundary:area', 'x:boundary:line', 'x:boundary:point', 'x:pipe:line', 'x:landmark_area:area'] as const
  it('面連到同圖層的面與線，不連別的圖層、不連點；建物、區塊沒有後台設定時不互連（0083 起預設打開，見 topology.test.ts）', () => {
    expect(linkKinds('x:boundary:area', on)).toEqual(['x:boundary:area', 'x:boundary:line'])
    expect(linkKinds('x:boundary:point', on)).toEqual([])
    expect(linkKinds('x:building:area', on)).toEqual(['x:building:area'])
    expect(linkKinds('x:landmark_area:area', on)).toEqual(['x:landmark_area:area'])
  })
  it('後台勾起來的兩個圖層互相連動（順序不拘）；點照樣不參與', () => {
    const links: [string, string][] = [['boundary', 'building']]
    expect(linkKinds('x:building:area', on, links)).toEqual(['x:building:area', 'x:boundary:area', 'x:boundary:line'])
    expect(linkKinds('x:boundary:line', on, links)).toEqual(['x:building:area', 'x:boundary:area', 'x:boundary:line'])
    expect(linkKinds('x:pipe:line', on, links)).toEqual(['x:pipe:line'])
  })
  it('吸附關著的不連', () => {
    expect(linkKinds('x:boundary:line', ['x:boundary:line'])).toEqual(['x:boundary:line'])
  })
})

describe('先選分類再畫', () => {
  it('這個圖層、允許這一種形狀、可以選的分類，帶它用的角色', () => {
    expect(layerTypeChoices(TYPES, 'boundary', 'line').map((c) => [c.type.code, c.role])).toEqual([['BND', 'centerline'], ['BND.9250000', 'centerline']])
    expect(layerTypeChoices(TYPES, 'boundary', 'area').map((c) => c.type.code)).toEqual(['BND', 'BND.9250000'])   // 整理中的不列
    expect(layerTypeChoices(TYPES, 'ctl', 'area')).toEqual([])
  })
  it('送出時空字串送 null', () => {
    expect(genericInput({ name: ' ', shortName: '', typeCode: 'BND', extraTypes: [], status: 'active', existFrom: null, existFromPrec: null, existTo: null, existToPrec: null }))
      .toMatchObject({ name: null, shortName: null })
  })
  it('英文名稱（0107）：讀進表單（沒有是空字串）、空白送 null、沒有這一欄就不送（不改）', () => {
    const base = { name: 'x', shortName: '', typeCode: 'BND', extraTypes: [], status: 'active', existFrom: null, existFromPrec: null, existTo: null, existToPrec: null }
    expect(genericInput({ ...base, nameEn: '  ' }).nameEn).toBeNull()
    expect(genericInput({ ...base, nameEn: 'Guangda' }).nameEn).toBe('Guangda')
    expect('nameEn' in genericInput(base)).toBe(false)
    expect(genericForm({ nameEn: 'A Rd' } as never).nameEn).toBe('A Rd')
    expect(genericForm({ nameEn: null } as never).nameEn).toBe('')
  })
})

describe('API', () => {
  it('網址與送出的內容', async () => {
    const calls: { url: string; init: RequestInit }[] = []
    const api = createEditApi((async (url: string, init: RequestInit) => {
      calls.push({ url, init })
      return new Response(JSON.stringify({ features: [], properties: { version: 1 } }), { status: 200 })
    }) as typeof fetch)
    await api.listShapes(['boundary'], [120.1, 24.1, 120.2, 24.2], true)
    await api.removeShape(70, 9, 3, 1)
    await api.updateShape(70, { featureId: 9, baseVersion: 1, geometry: { type: 'Point', coordinates: [120.1, 24.1] }, linked: [] })
    expect(calls[0].url).toBe('/api/edit/shapes?layer=boundary&bbox=120.100000%2C24.100000%2C120.200000%2C24.200000&inactive=1')
    expect([calls[1].url, calls[1].init.method]).toEqual(['/api/edit/shapes/70?featureId=9&baseVersion=3&geomVersion=1', 'DELETE'])
    expect(JSON.parse(calls[2].init.body as string)).toEqual({ featureId: 9, baseVersion: 1, geometry: { type: 'Point', coordinates: [120.1, 24.1] } })
  })
})

describe('形狀操作（U3）', () => {
  const base = { joined: false, count: 2, other: { id: 9, name: '乙里' }, occupants: [] as { id: number; name: string | null }[], children: 0, what: '界線' }
  it('新圖層的併成多塊：說明是搬過來成為另一個形狀，名稱用圖層名', () => {
    const t = areaMergeText({ ...base, mode: 'collect', kind: 'generic_area' })
    expect(t).toContain('成為這一筆的另一個面')
    expect(t).toContain('界線「乙里」會併進這一筆')
    expect(areaMergeText({ ...base, mode: 'collect', kind: 'generic_line' })).toContain('它屬於另一筆界線「乙里」')
  })
  it('相接的線不能併成多塊（同水系線）', () => {
    const i = { ...base, mode: 'collect' as const, kind: 'generic_line' as const, joined: true }
    expect([pairBlocked(i), areaMergeText(i).includes('接合')]).toEqual([true, true])
  })
  it('API 的網址', async () => {
    const calls: { url: string; init: RequestInit }[] = []
    const api = createEditApi((async (url: string, init: RequestInit) => {
      calls.push({ url, init })
      return new Response(JSON.stringify({ movedLocatedIn: 0, properties: {} }), { status: 200 })
    }) as typeof fetch)
    const L = { type: 'LineString' as const, coordinates: [[120.1, 24.1], [120.2, 24.2]] }
    await api.cutShape(70, 9, 1, L, L)
    await api.pairShapes('merge', 70, { featureId: 9, baseVersion: 3, otherId: 71, otherFeatureId: 10, otherVersion: 2 })
    await api.pairShapes('collect', 70, { featureId: 9, baseVersion: 3, otherId: 71, otherFeatureId: 10, otherVersion: 2 })
    await api.splitShapes(9, 3, [{ geomId: 70, version: 1, parts: [1] }])
    expect(calls.map((c) => c.url)).toEqual(['/api/edit/shapes/70/cut', '/api/edit/shapes/70/merge-area', '/api/edit/shapes/70/collect', '/api/edit/features/9/split'])
    expect(JSON.parse(calls[0].init.body as string)).toMatchObject({ featureId: 9, baseVersion: 1 })
  })
})
