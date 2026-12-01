import { describe, expect, it } from 'vitest'
import { defaultPrefs } from './editSettings'
import { LAYER_GROUPS, LAYER_ROWS, MAIN_GROUPS, TEMP_GROUPS, allState, autoTab, canSelect, groupOpen, groupState, groupTransparency, BUILTIN_GENERIC, rowKeyOf, selectOrderOf, setAll, setGroup, setTransparency, sidebarOpen, snapHelpersOn, snapKinds, snapState, tileOpacity, tileVisibility, toggleSnap, transparencyOf } from './layerPanel'

const row = (k: string) => LAYER_ROWS.find((r) => r.key === k)!

describe('圖層清單的規則', () => {
  it('隱藏的圖層不能選取、不吸附；選取關掉的點不到', () => {
    const p = defaultPrefs()
    p.snapTargets = ['x:building:area', 'x:landmark_point:point']
    expect([canSelect(p, 'x:building:area'), canSelect(p, 'x:landmark_point:point')]).toEqual([true, true])
    expect(snapKinds(p)).toEqual(['x:building:area', 'x:landmark_point:point'])
    p.layerShow.building = false
    expect(canSelect(p, 'x:building:area')).toBe(false)
    expect(snapKinds(p)).toEqual(['x:landmark_point:point'])
    expect(snapState(p, row('building'))).toEqual({ on: true, enabled: false })
    p.layerSelect['x:landmark_point:point'] = false
    expect(canSelect(p, 'x:landmark_point:point')).toBe(false)
  })

  it('吸附的開關：每層一個，不分在編輯哪一類；輔助點線用 snapHelpers；不能吸附的列一直是關、按不了', () => {
    const p = defaultPrefs()
    toggleSnap(p, row('landmark'), true)
    toggleSnap(p, row('landmark'), true)
    expect(p.snapTargets).toEqual(['x:building:area', 'x:landmark_area:area', 'x:landmark_point:point'])
    toggleSnap(p, row('building'), false)
    expect(p.snapTargets).toEqual(['x:landmark_area:area', 'x:landmark_point:point'])
    // 地標的範圍與區塊這一列控制區塊（0046）
    toggleSnap(p, row('landmark_area'), false)
    expect(p.snapTargets).toEqual(['x:landmark_point:point'])
    expect(snapState(p, row('landmark_area'))).toEqual({ on: false, enabled: true })
    toggleSnap(p, row('helpers'), false)
    expect([p.snapHelpers, snapHelpersOn(p)]).toEqual([false, false])
    p.snapHelpers = true
    p.layerShow.helpers = false
    expect(snapHelpersOn(p)).toBe(false)
    expect(snapState(p, row('basemap'))).toEqual({ on: false, enabled: false })
    // 交通（0085）同水系：可以吸附、預設關閉；中心線預設不顯示，隱藏中按不了
    expect([snapState(p, row('transport_area')), snapState(p, row('transport_line'))]).toEqual([{ on: false, enabled: true }, { on: false, enabled: false }])
    // 水系（0047）可以吸附，預設關閉（使用者 2026-10-19）；中心線預設不顯示（0049），隱藏中按不了，打開顯示就能按
    expect(snapState(p, row('water_area'))).toEqual({ on: false, enabled: true })
    expect(snapState(p, row('water_line'))).toEqual({ on: false, enabled: false })
    p.layerShow.water_line = true
    expect(snapState(p, row('water_line'))).toEqual({ on: false, enabled: true })
  })

  it('圖磚的顯示依子圖層：交通的形狀、中心線各自一個開關（2026-10-19；0049 改成形狀／中心線）', () => {
    const p = defaultPrefs()
    p.layerShow.transport_line = true
    p.layerShow.transport_area = false
    const v = tileVisibility(p)
    expect([v.transport_line, v.transport_area, v.transport_single, v.transport_label, v.water_line, v.water_single, v.building, v.landmark_point, v.landmark_area])
      .toEqual([true, false, false, false, false, true, true, true, true])
  })

  it('群組列：全開＝勾、部分開＝半勾；按下去底下一起開或關', () => {
    const p = defaultPrefs()
    const g = (k: string) => LAYER_GROUPS.find((x) => x.key === k)!
    expect(groupState(p, g('landmark'), 'show')).toMatchObject({ applicable: true, on: true, mixed: false })
    // 預設地標點不吸附、區塊吸附 → 半勾
    expect(groupState(p, g('landmark'), 'snap')).toMatchObject({ on: false, mixed: true })
    setGroup(p, g('landmark'), 'snap', true)
    expect([snapState(p, row('landmark')).on, snapState(p, row('landmark_area')).on]).toEqual([true, true])
    setGroup(p, g('transport'), 'show', false)
    expect([p.layerShow.transport_line, p.layerShow.transport_area]).toEqual([false, false])
    expect(groupState(p, g('transport'), 'show')).toMatchObject({ on: false, mixed: false })
    // 交通 0085 起可以選取、吸附：群組列有這兩個開關（子圖層都隱藏時按不了，下一項）
    expect([groupState(p, g('transport'), 'select').applicable, groupState(p, g('transport'), 'snap').applicable]).toEqual([true, true])
  })

  it('群組列的選取、吸附只動顯示中的子圖層；子圖層都隱藏時按不了', () => {
    const p = defaultPrefs()
    const lm = LAYER_GROUPS.find((x) => x.key === 'landmark')!
    p.layerShow.landmark_area = false
    setGroup(p, lm, 'select', false)
    expect([p.layerSelect['x:landmark_point:point'], p.layerSelect['x:landmark_area:area']]).toEqual([false, true])
    // 隱藏的區塊不算：只看地標點
    expect(groupState(p, lm, 'select')).toMatchObject({ on: false, mixed: false, enabled: true })
    p.layerShow.landmark = false
    expect(groupState(p, lm, 'select').enabled).toBe(false)
  })

  it('群組展開：沒按過照預設（地標展開、交通與水系收起），按過照記錄', () => {
    const p = defaultPrefs()
    const g = (k: string) => LAYER_GROUPS.find((x) => x.key === k)!
    expect([groupOpen(p, g('landmark')), groupOpen(p, g('transport')), groupOpen(p, g('water'))]).toEqual([true, false, false])
    p.layerOpen.transport = true
    expect(groupOpen(p, g('transport'))).toBe(true)
  })

  it('內建圖層都開放編輯了（區塊 0046、水系 0047、交通 0085）：沒有「尚未開放」的說明', () => {
    expect([row('transport_line').edit, row('transport_area').edit, LAYER_GROUPS.find((g) => g.key === 'transport')!.pending])
      .toEqual(['x:transport:line', 'x:transport:area', undefined])
    expect(LAYER_GROUPS.filter((g) => g.pending)).toEqual([])
    // 水系 2026-10-19 開放（0047）
    expect([row('water_line').edit, row('water_area').edit, LAYER_GROUPS.find((g) => g.key === 'water')!.pending]).toEqual(['x:water:line', 'x:water:area', undefined])
    expect([row('landmark_area').edit, row('landmark_area').canSnap, row('landmark_area').pending]).toEqual(['x:landmark_area:area', true, undefined])
  })

  it('區塊的選取、吸附跟著「地標的範圍與區塊」這一列的顯示（不是建物那一列）', () => {
    const p = defaultPrefs()
    expect([canSelect(p, 'x:landmark_area:area'), snapKinds(p)]).toEqual([true, ['x:building:area', 'x:landmark_area:area']])
    p.layerShow.building = false
    expect([canSelect(p, 'x:landmark_area:area'), snapKinds(p)]).toEqual([true, ['x:landmark_area:area']])
    p.layerShow.landmark_area = false
    expect([canSelect(p, 'x:landmark_area:area'), snapKinds(p)]).toEqual([false, []])
  })

  it('右側頁籤自動切換：開始畫或改形狀切到編輯操作；點選另一筆切到屬性；其他時候不動', () => {
    const e = { editingStarted: false, selectionChanged: false, editing: false, selected: false }
    expect(autoTab('helpers', { ...e, editingStarted: true, editing: true })).toBe('ops')
    expect(autoTab('ops', { ...e, selectionChanged: true, selected: true })).toBe('attrs')
    // 選取的同時開始改形狀（地標面板的「修改區塊形狀」）：編輯操作
    expect(autoTab('attrs', { editingStarted: true, selectionChanged: true, editing: true, selected: true })).toBe('ops')
    // 改形狀中選取沒變、取消選取、用輔助工具：停在原本的頁籤
    expect(autoTab('helpers', { ...e, selectionChanged: true, selected: false })).toBe('helpers')
    expect(autoTab('helpers', e)).toBe('helpers')
    expect(autoTab('ops', { ...e, selectionChanged: true, selected: true, editing: true })).toBe('ops')
  })

  it('側邊欄：按過就照按的；沒按過時 1024 px 以上開、以下收起', () => {
    expect([sidebarOpen(null, 1280), sidebarOpen(null, 800), sidebarOpen(false, 1280), sidebarOpen(true, 600)]).toEqual([true, false, false, true])
  })
})

describe('三個區塊、全選、透明度、新增（使用者 2026-10-20）', () => {
  it('主要圖層不含輔助點線、底圖；臨時圖層是輔助點線', () => {
    expect(MAIN_GROUPS.map((g) => g.key)).toEqual(['landmark', 'building', 'transport', 'water'])
    expect(TEMP_GROUPS.map((g) => g.key)).toEqual(['helpers'])
  })
  it('全選只動主要圖層：關掉全部顯示，輔助點線、底圖不受影響', () => {
    const p = defaultPrefs()
    setAll(p, 'show', false)
    expect(MAIN_GROUPS.flatMap((g) => g.rows).every((r) => !p.layerShow[r.key])).toBe(true)
    expect([p.layerShow.helpers, p.layerShow.basemap]).toEqual([true, true])
    expect(allState(p, 'show')).toMatchObject({ on: false, mixed: false })
    p.layerShow.building = true
    expect(allState(p, 'show')).toMatchObject({ on: false, mixed: true })
  })
  it('全選吸附：只動顯示中、能吸附的（隱藏的不打開）', () => {
    const p = defaultPrefs()
    p.layerShow.water_line = true // 中心線預設不顯示（0049）；這裡打開它、關掉形狀，看「只動顯示中的」
    p.layerShow.water_area = false
    setAll(p, 'snap', true)
    expect(p.snapTargets.sort()).toEqual(['x:building:area', 'x:landmark_area:area', 'x:landmark_point:point', 'x:transport:area', 'x:water:line'])
    expect(allState(p, 'snap')).toMatchObject({ on: true, mixed: false })
  })
  it('透明度：沒設是 0；底圖沒設時用那種底圖的預設；群組不一樣時是 null', () => {
    const p = defaultPrefs()
    expect([transparencyOf(p, 'building'), transparencyOf(p, 'basemap', 40)]).toEqual([0, 40])
    setTransparency(p, ['water_line', 'water_area'], 33.4)
    const water = MAIN_GROUPS.find((g) => g.key === 'water')!
    expect(groupTransparency(p, water)).toBe(33)
    setTransparency(p, ['water_area'], 120)
    expect([transparencyOf(p, 'water_area'), groupTransparency(p, water)]).toEqual([100, null])
  })
  it('圖磚的不透明度＝1－透明度／100，每一列各自的（不是全部同一個值）', () => {
    const p = defaultPrefs()
    setTransparency(p, ['building'], 25)
    setTransparency(p, ['water_line'], 70)
    const o = tileOpacity(p)
    expect([o.building, o.water_line, o.water_area, o.landmark_point]).toEqual([0.75, 1 - 0.7, 1, 1])
  })
  it('水系（0077 起是通用編輯的種類）：能不能選、吸附看內建那兩列的顯示開關', () => {
    const p = defaultPrefs()
    p.layerShow.water_area = false
    p.layerShow.water_line = true
    p.snapTargets = ['x:water:area', 'x:water:line']
    expect([canSelect(p, 'x:water:area'), canSelect(p, 'x:water:line')]).toEqual([false, true])
    expect(snapKinds(p)).toEqual(['x:water:line'])
    expect([rowKeyOf('x:water:area'), rowKeyOf('x:boundary:area'), rowKeyOf('x:landmark_area:area'), rowKeyOf('x:landmark_point:point')]).toEqual(['water_area', 'x:boundary:area', 'landmark_area', 'landmark'])
  })
  it('［新增］只在畫得出來的列：地標點、建物、交通、水系（區塊從地標畫；交通 0085 起）', () => {
    expect(LAYER_ROWS.filter((r) => r.add).map((r) => [r.key, r.add])).toEqual([
      ['landmark', 'x:landmark_point:point'], ['building', 'x:building:area'], ['transport_area', 'x:transport:area'], ['transport_line', 'x:transport:line'],
      ['water_area', 'x:water:area'], ['water_line', 'x:water:line'],
    ])
  })
})

describe('點選順序（selectOrderOf）', () => {
  // 新圖層：界線的點、線、面（後台「圖層」分頁新增的，種類 x:圖層:點線面）
  const BND = ['x:boundary:area', 'x:boundary:line', 'x:boundary:point'] as const
  it('新圖層（界線）的面排在全部內建的面之後：先選到道路、水系，最後才是界線（使用者 2026-11-10）', () => {
    const order = selectOrderOf([...BUILTIN_GENERIC, ...BND])
    expect(order.slice(-5)).toEqual(['x:building:area', 'x:transport:area', 'x:landmark_area:area', 'x:water:area', 'x:boundary:area'])
  })
  it('點、線照舊在面之前：新圖層的點最先，新圖層的線在水系線、道路中心線之前；每一種都恰好出現一次', () => {
    const order = selectOrderOf([...BND].reverse())
    expect(order.slice(0, 5)).toEqual(['x:boundary:point', 'x:landmark_point:point', 'x:boundary:line', 'x:water:line', 'x:transport:line'])
    expect([...order].sort()).toEqual([...BUILTIN_GENERIC, ...BND].sort())
  })
})
