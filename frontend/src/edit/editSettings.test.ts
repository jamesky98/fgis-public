import { describe, expect, it } from 'vitest'
import { checkSettings, defaultPrefs, effective, loadPrefs, savePrefs } from './editSettings'
import type { Kind } from '@/shared/edit/api'

const S = (value: number, min: number, max: number, personal = false) => ({ value, min, max, unit: 'm', personal })
const ALL = {
  'edit.snap_px': S(10, 1, 30, true),
  'edit.shared_vertex_m': S(0.01, 0, 0.5),
  'edit.geom_moved_m': S(0.001, 0.0005, 0.01),
  'edit.suggest_building_m': S(30, 0, 200),
  'edit.merge_vertex_m': S(0.05, 0.001, 0.5),
  'edit.georef_outlier_m': S(1, 0.01, 50),
}

function memory(init?: string) {
  let v = init ?? null
  return { getItem: () => v, setItem: (_k: string, x: string) => { v = x }, get value() { return v } }
}

describe('checkSettings', () => {
  it('後端給齊才能編輯；少了就說缺哪個（不在前端另放一份預設數字）', () => {
    expect(checkSettings(ALL)['edit.shared_vertex_m'].value).toBe(0.01)
    const { ['edit.geom_moved_m']: _, ...partial } = ALL
    expect(() => checkSettings(partial)).toThrow('edit.geom_moved_m')
    expect(() => checkSettings(undefined)).toThrow('0019')
  })
})

describe('effective', () => {
  it('個人可調的參數：沒設用系統值；設了用自己的；超出上下限夾回範圍內', () => {
    expect(effective(ALL['edit.snap_px'], null)).toBe(10)
    expect(effective(ALL['edit.snap_px'], 4)).toBe(4)
    expect(effective(ALL['edit.snap_px'], 99)).toBe(30)
    expect(effective(ALL['edit.snap_px'], 0)).toBe(1)
  })

  it('系統參數（不是個人可調的）不受個人值影響', () => {
    expect(effective(ALL['edit.shared_vertex_m'], 0.3)).toBe(0.01)
  })
})

describe('loadPrefs／savePrefs', () => {
  it('預設：建物、區塊吸附（區塊：使用者 2026-10-18 選預設打開）、地標點不吸附、吸到邊上加頂點', () => {
    expect(loadPrefs(memory())).toEqual(defaultPrefs())
    expect(defaultPrefs().snapTargets).toEqual(['x:building:area', 'x:landmark_area:area'])
    // 中心線預設不顯示（0049，決策紀錄第 23 條），其他都顯示
    expect(Object.entries(defaultPrefs().layerShow).filter(([, v]) => !v).map(([k]) => k).sort()).toEqual(['transport_line', 'water_line'])
    expect(defaultPrefs().layerSelect).toEqual({ 'x:building:area': true, 'x:landmark_point:point': true, 'x:landmark_area:area': true, 'x:water:line': true, 'x:water:area': true,
      'x:transport:line': true, 'x:transport:area': true })   // 交通 0085 起可以選
    expect([defaultPrefs().leftOpen, defaultPrefs().rightOpen]).toEqual([null, null])
  })

  it('存了再讀回來一樣；關掉的吸附對象（空陣列）讀回來仍是關掉，不會變回預設', () => {
    const m = memory()
    const p = {
      ...defaultPrefs(), snapPx: 6, snapTargets: [] as Kind[], insertOnEdge: false, snapHelpers: false, traceEdges: false, snapPerpendicular: false,
      layerShow: { ...defaultPrefs().layerShow, water_area: false, basemap: false },
      layerSelect: { 'x:building:area': false, 'x:landmark_point:point': true, 'x:landmark_area:area': false, 'x:water:line': false, 'x:water:area': true,
        'x:transport:line': false, 'x:transport:area': true },
      layerOpen: { transport: true, landmark: false }, leftOpen: false, rightOpen: true, georefSplit: 0.3,
    }
    savePrefs(p, m)
    expect(loadPrefs(m)).toEqual(p)
  })

  it('對位模式的分割比例（2026-11-22）：沒存過是一半；超出範圍夾回、壞掉的用預設', () => {
    expect(defaultPrefs().georefSplit).toBe(0.5)
    expect(loadPrefs(memory(JSON.stringify({ snapPx: 8 }))).georefSplit).toBe(0.5)
    expect(loadPrefs(memory(JSON.stringify({ georefSplit: 0.05 }))).georefSplit).toBe(0.15)
    expect(loadPrefs(memory(JSON.stringify({ georefSplit: 0.9 }))).georefSplit).toBe(0.85)
    expect(loadPrefs(memory(JSON.stringify({ georefSplit: 'x' }))).georefSplit).toBe(0.5)
  })

  it('舊版存的設定沒有 snapHelpers、traceEdges：當成開（輔助點線預設吸附、畫建物預設可沿邊描繪）', () => {
    const p = loadPrefs(memory(JSON.stringify({ snapPx: 8, insertOnEdge: false })))
    expect([p.snapHelpers, p.traceEdges, p.snapPerpendicular]).toEqual([true, true, true])
  })

  it('壞掉的內容、不認得的圖層：用預設、濾掉不認得的', () => {
    expect(loadPrefs(memory('{壞掉'))).toEqual(defaultPrefs())
    const p = loadPrefs(memory(JSON.stringify({ snapTargets: ['road', 'landmark'], snapPx: 'x', layerShow: { water: 'no', road: false }, layerOpen: { water: 'x' } })))
    expect(p.snapTargets).toEqual(['x:landmark_point:point', 'x:landmark_area:area'])
    expect(p.snapPx).toBeNull()
    // 不認得的值不採用：維持預設（中心線不顯示、形狀顯示）
    expect([p.layerShow.water_line, p.layerShow.water_area]).toEqual([false, true])
    expect(p.layerOpen).toEqual({})
    expect('road' in p.layerShow).toBe(false)
  })

  it('2026-10-18 以前的吸附設定（依編輯中的類別分開）：兩邊勾過的合併成一份；那時還沒有區塊，區塊套預設（打開）；建物換成 0080 起的通用種類', () => {
    expect(loadPrefs(memory(JSON.stringify({ snapTargets: { building: ['building'], landmark: [] } }))).snapTargets).toEqual(['x:building:area', 'x:landmark_area:area'])
    expect(loadPrefs(memory(JSON.stringify({ snapTargets: { building: [], landmark: ['landmark', 'building'] } }))).snapTargets).toEqual(['x:building:area', 'x:landmark_point:point', 'x:landmark_area:area'])
    expect(loadPrefs(memory(JSON.stringify({ snapTargets: { building: [], landmark: [] } }))).snapTargets).toEqual(['x:landmark_area:area'])
  })

  it('存的時候還沒有區塊（沒有 snapKnown）：區塊套預設；有區塊之後關掉的，讀回來仍是關掉', () => {
    expect(loadPrefs(memory(JSON.stringify({ snapTargets: ['building'] }))).snapTargets).toEqual(['x:building:area', 'x:landmark_area:area'])
    const m = memory()
    savePrefs({ ...defaultPrefs(), snapTargets: ['x:building:area'] }, m)
    expect(JSON.parse(m.value!).snapKnown).toEqual(['x:building:area', 'x:landmark_point:point', 'x:landmark_area:area', 'x:water:line', 'x:water:area', 'x:transport:line', 'x:transport:area'])
    expect(loadPrefs(m).snapTargets).toEqual(['x:building:area'])
  })

  it('存的時候還沒有水系（0047 以前，snapKnown 只有三層）：水系套預設（關閉）；之後打開的讀回來仍是打開', () => {
    const old = loadPrefs(memory(JSON.stringify({ snapTargets: ['building', 'site'], snapKnown: ['building', 'landmark', 'site'] })))
    expect(old.snapTargets).toEqual(['x:building:area', 'x:landmark_area:area'])
    const m = memory()
    savePrefs({ ...defaultPrefs(), snapTargets: ['x:building:area', 'x:water:line'] }, m)
    expect(loadPrefs(m).snapTargets).toEqual(['x:building:area', 'x:water:line'])
  })

  it('0077 以前存的水系種類（water_line、water_area）讀進來換成通用編輯的種類；選取、吸附照舊、不重複', () => {
    const p = loadPrefs(memory(JSON.stringify({
      snapTargets: ['building', 'water_line'], snapKnown: ['building', 'landmark', 'site', 'water_line', 'water_area'],
      layerSelect: { water_area: false, water_line: true },
    })))
    expect(p.snapTargets).toEqual(['x:building:area', 'x:water:line'])
    expect([p.layerSelect['x:water:area'], p.layerSelect['x:water:line']]).toEqual([false, true])
    const m = memory()
    savePrefs(p, m)
    expect(JSON.parse(m.value!).snapKnown).toEqual(['x:building:area', 'x:landmark_point:point', 'x:landmark_area:area', 'x:water:line', 'x:water:area', 'x:transport:line', 'x:transport:area'])
  })

  it('2026-10-19 以前一列控制交通（線＋面）、水系：讀進來兩個子圖層都照它；新的子圖層設定優先', () => {
    const p = loadPrefs(memory(JSON.stringify({ layerShow: { transport: false, water: true, water_area: false } })))
    expect([p.layerShow.transport_line, p.layerShow.transport_area, p.layerShow.water_line, p.layerShow.water_area]).toEqual([false, false, true, false])
  })

  it('瀏覽器不給存取（私密視窗）也不出錯', () => {
    const broken = { getItem: () => { throw new Error('blocked') }, setItem: () => { throw new Error('blocked') } }
    expect(loadPrefs(broken)).toEqual(defaultPrefs())
    expect(() => savePrefs(defaultPrefs(), broken)).not.toThrow()
  })
})

describe('透明度、底圖的設定（使用者 2026-10-20）', () => {
  const store = (v: unknown) => ({ getItem: () => JSON.stringify(v) })
  it('預設：沒有透明度、灰階底圖', () => {
    const p = loadPrefs(store({}))
    expect(p.layerTransparency).toEqual({})
    expect(p.basemapKey).toBe('emap_gray')
  })
  it('讀回透明度：四捨五入、夾在 0～100；不認得的圖層、非數字丟掉', () => {
    const p = loadPrefs(store({ layerTransparency: { building: 37.6, water_line: 150, landmark: -5, nope: 30, site: 'x' } }))
    expect(p.layerTransparency).toEqual({ building: 38, water_line: 100, landmark: 0 })
  })
  it('底圖：認得的才讀，不認得的維持灰階', () => {
    expect(loadPrefs(store({ basemapKey: 'photo' })).basemapKey).toBe('photo')
    expect(loadPrefs(store({ basemapKey: 'google' })).basemapKey).toBe('emap_gray')
  })
  it('三個區塊的收合（layerOpen 的 block:<key>）讀得回來；不是 true／false 的丟掉', () => {
    const p = loadPrefs(store({ layerOpen: { 'block:temp': false, 'block:main': true, 'block:base': 'x', water: true } }))
    expect(p.layerOpen).toEqual({ 'block:temp': false, 'block:main': true, water: true })
  })
  it('存了再讀回一樣', () => {
    const p = defaultPrefs()
    p.layerTransparency = { building: 40, basemap: 20 }
    p.basemapKey = 'osm'
    let saved = ''
    savePrefs(p, { setItem: (_k: string, v: string) => (saved = v) })
    const q = loadPrefs({ getItem: () => saved })
    expect([q.layerTransparency, q.basemapKey]).toEqual([{ building: 40, basemap: 20 }, 'osm'])
  })
})
