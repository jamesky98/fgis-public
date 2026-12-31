import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { createAttrCtl, SAVE_DELAY_MS } from './attrCtl'
import type { TempLayer } from './vectorImport'
import type { WorkRecord } from './workStore'

/** 假的臨時圖層：只帶屬性表用到的欄位 */
function temp(id: string): TempLayer {
  let changed = 0
  return {
    id, title: `${id}.shp`, fileName: `${id}.shp`, layerName: id, sha256: 'a'.repeat(64), encoding: 'auto',
    fields: [{ name: 'NAME', type: 'String', width: 10 }, { name: 'N', type: 'Integer', width: 4 }],
    plane: { type: 'FeatureCollection', features: [0, 1, 2].map((i) => ({ type: 'Feature', properties: { NAME: `n${i}`, N: i }, geometry: null })) },
    selected: new Set<number>(),
    layer: { changed: () => { changed++ }, get changedCount() { return changed } },
  } as unknown as TempLayer
}

describe('屬性表的控制（決策紀錄第 43 條）', () => {
  let saved: WorkRecord[]
  let removed: string[]
  let temps: TempLayer[]
  const make = () => createAttrCtl({
    getTemp: (id) => temps.find((x) => x.id === id),
    save: async (r) => { saved.push(r); return true },
    remove: async (k) => { removed.push(k); return true },
    now: () => new Date('2026-11-24T04:00:00Z'),
  })
  beforeEach(() => {
    vi.useFakeTimers()
    saved = []
    removed = []
    temps = [temp('a'), temp('b')]
  })
  afterEach(() => vi.useRealTimers())

  it('打開：建工作資料（照原檔的欄位定義）、加分頁、成為目前的表；關掉換到最後一個、選取清掉', () => {
    const c = make()
    c.open('a')
    c.open('b')
    expect([c.state.tabs, c.state.active]).toEqual([['a', 'b'], 'b'])
    expect(c.workOf('a')!.fields.map((f) => [f.name, f.type, f.width])).toEqual([['NAME', 'text', 10], ['N', 'int', 4]])
    c.select('b', [1])
    c.close('b')
    expect([c.state.tabs, c.state.active, temps[1].selected.size]).toEqual([['a'], 'a', 0])
  })

  it('存工作檔時記平面坐標系統，接回時換到圖層現在的（F2）', async () => {
    const c = make()
    temps[0].planeSrid = 32654
    c.changeGeom('a', { geoms: [{ row: 0, geom: { type: 'Point', coordinates: [388000, 3949000] } }] })
    await c.persist('a')
    expect(saved[0].srid).toBe(32654)
    temps[1].planeSrid = 3826
    c.restore('b', { fields: c.workOf('b')!.fields, cells: [], nextKey: 0, geoms: [[0, { type: 'Point', coordinates: [265781.7303683, 2669820.8834153] }]], srid: 32651 }, 'x')
    const p = c.workOf('b')!.geom(0)!.coordinates as number[]
    expect(Math.hypot(p[0] - 219042.30979, p[1] - 2668729.34082)).toBeLessThan(1e-4)
  })

  it('選取：set 只選這些、add 加、toggle 有的拿掉沒有的加、remove 拿掉；每次都讓地圖重畫；focus 給表格捲過去', () => {
    const c = make()
    const sel = temps[0].selected
    c.select('a', [0, 1])
    c.select('a', [1, 2], 'toggle')
    expect([...sel].sort()).toEqual([0, 2])
    c.select('a', [1], 'add')
    c.select('a', [0], 'remove')
    expect([...sel].sort()).toEqual([1, 2])
    c.select('a', [2], 'set', true)
    expect([...sel]).toEqual([2])
    expect(c.state.focus).toMatchObject({ id: 'a', row: 2 })
    expect((temps[0].layer as unknown as { changedCount: number }).changedCount).toBe(5)
  })

  it('改了等一下才存（連續改只存一次）；存的是差異、鍵是 SHA-256｜編碼｜圖層名稱', async () => {
    const c = make()
    c.open('a')
    c.edit('a', [{ row: 0, key: 'o0', value: 'x' }])
    c.edit('a', [{ row: 1, key: 'o0', value: 'y' }])
    expect(saved).toHaveLength(0)
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS + 10)
    expect(saved).toHaveLength(1)
    expect(saved[0]).toMatchObject({ key: `${'a'.repeat(64)}|auto|a`, count: 3, cells: [[0, 'o0', 'x'], [1, 'o0', 'y']], savedAt: '2026-11-24T04:00:00.000Z' })
    expect(c.state.saved.a).toEqual({ at: '2026-11-24T04:00:00.000Z', ok: true })
  })

  it('改回跟原檔一樣（復原到底）：刪掉存過的，不留沒用的工作檔', async () => {
    const c = make()
    c.open('a')
    c.edit('a', [{ row: 0, key: 'o0', value: 'x' }])
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS + 10)
    c.undo('a')
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS + 10)
    expect(removed).toEqual([`${'a'.repeat(64)}|auto|a`])
  })

  it('存不進去（瀏覽器擋）：狀態照實是沒存到', async () => {
    const c = createAttrCtl({ getTemp: (id) => temps.find((x) => x.id === id), save: async () => false, remove: async () => true })
    c.open('a')
    c.addField('a', { name: '新', type: 'text', width: 4, precision: 0 })
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS + 10)
    expect(c.state.saved.a).toEqual({ at: null, ok: false })
  })

  it('移除圖層：還沒存的馬上存、關表；接回存過的差異', async () => {
    const c = make()
    c.open('a')
    c.renameField('a', 'o1', '數量')
    c.forget('a')
    await vi.advanceTimersByTimeAsync(0)
    expect(saved).toHaveLength(1)
    expect(c.state.tabs).toEqual([])
    const c2 = make()
    c2.restore('a', saved[0], saved[0].savedAt)
    expect(c2.workOf('a')!.fields[1].name).toBe('數量')
    expect(c2.state.saved.a.ok).toBe(true)
  })

  it('改幾何（V2）：新增的列不影響存的筆數（原檔的筆數才對得上重新讀入的檔）；刪除的從選取拿掉；地圖收到改到的列，復原也收到', async () => {
    const got: [string, number[]][] = []
    const c = createAttrCtl({
      getTemp: (id) => temps.find((x) => x.id === id),
      save: async (r) => { saved.push(r); return true },
      remove: async () => true,
      now: () => new Date('2026-11-24T04:00:00Z'),
      onGeom: (id, rows) => { got.push([id, rows]) },
    })
    c.open('a')
    c.select('a', [0, 1])
    const added = c.changeGeom('a', { add: [{ geom: { type: 'Point', coordinates: [1, 2] } }], del: [1] })
    expect(added).toEqual([3])
    expect([...temps[0].selected]).toEqual([0])
    expect(got).toEqual([['a', [3, 1]]])
    await vi.advanceTimersByTimeAsync(SAVE_DELAY_MS + 10)
    expect(saved[0]).toMatchObject({ count: 3, added: 1, deleted: [1] })
    c.select('a', [3], 'add')
    c.undo('a')
    expect(got[1]).toEqual(['a', [3, 1]])
    // 復原了新增：那一列不存在了，選取也拿掉
    expect([...temps[0].selected]).toEqual([0])
    expect(c.changeGeom('a', { del: [] })).toBeNull()
  })
})
