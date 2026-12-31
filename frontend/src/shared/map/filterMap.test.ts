// 篩選第二期「地圖只顯示符合的」（0092）：淡化的判斷、取的範圍、控制器（什麼時候重新問、晚回來的丟掉、超過上限改用剛好畫面）
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import Feature from 'ol/Feature'
import Point from 'ol/geom/Point'
import LineString from 'ol/geom/LineString'
import {
  containsBbox, createMapFilter, decodePoints, dimStyle, fetchExtent, filterMains, isDimmed, mapFilterText,
  type Bbox, type FilterCond, type InViewResult, type MapFilterState, type MapMatch,
} from './filterMap'

const cond = (over: Partial<FilterCond> = {}): FilterCond => ({
  types: [], towns: [], villages: [], statuses: [], levels: [], attrType: null, attrs: [], ...over,
})
const feat = (props: Record<string, unknown>, id?: number) => {
  const f = new Feature({ geometry: new Point([0, 0]), ...props })
  if (id !== undefined) f.setId(id)
  return f
}
const match = (ids: number[] | null, mains: string[] | null): MapMatch => ({
  ids: ids && new Set(ids), mains: mains && new Set(mains), points: [], count: ids?.length ?? 0, truncated: !ids, pointsTruncated: false,
})

describe('filterMains：條件涉及的主要分類', () => {
  it('分類與屬性的分類取第一段；沒有分類＝全部（null）', () => {
    expect(filterMains(cond({ types: ['LMK.LIFE.CONV', 'STR.BLD'] }))).toEqual(new Set(['LMK', 'STR']))
    expect(filterMains(cond({ attrType: 'STR.BLD', attrs: [{ id: 6, min: 5 }] }))).toEqual(new Set(['STR']))
    // 選了屬性的分類但沒填值：不算條件
    expect(filterMains(cond({ attrType: 'STR.BLD', towns: ['66000010'] }))).toBeNull()
    expect(filterMains(cond({ towns: ['66000010'] }))).toBeNull()
  })
})

describe('isDimmed：要不要淡化', () => {
  it('條件涉及的主要分類：不在符合清單裡的淡化；其他主要分類照常', () => {
    const m = match([7], ['LMK'])
    expect(isDimmed(m, feat({ type_code: 'LMK.LIFE.CONV' }, 7))).toBe(false)
    expect(isDimmed(m, feat({ type_code: 'LMK.LIFE.CONV' }, 8))).toBe(true)
    // 主鍵 id＋geom_id 的圖層：編號在屬性 id
    expect(isDimmed(m, feat({ type_code: 'LMK.LIFE.CONV', id: 7, geom_id: 3 }))).toBe(false)
    expect(isDimmed(m, feat({ type_code: 'STR.BLD' }, 8))).toBe(false)
    // 編輯頁的圖層是形狀：id 是形狀編號、圖徵編號在 featureId、分類在 typeCode
    expect(isDimmed(m, feat({ typeCode: 'LMK.LIFE.CONV', id: 17001, featureId: 7 }, 17001))).toBe(false)
    expect(isDimmed(m, feat({ typeCode: 'LMK.LIFE.CONV', id: 7, featureId: 9 }, 7))).toBe(true)
  })
  it('沒有分類條件：所有圖徵都判斷；沒有結果或超過上限：都不淡化', () => {
    expect(isDimmed(match([7], null), feat({ type_code: 'STR.BLD' }, 8))).toBe(true)
    expect(isDimmed(match([7], null), feat({ type_code: 'STR.BLD' }, 7))).toBe(false)
    expect(isDimmed(null, feat({ type_code: 'STR.BLD' }, 8))).toBe(false)
    expect(isDimmed(match(null, null), feat({ type_code: 'STR.BLD' }, 8))).toBe(false)
  })
  it('淡化的樣式：名稱圖層什麼都不畫；點、線各一種', () => {
    expect(dimStyle(feat({}), 'label')).toEqual([])
    expect(dimStyle(feat({}))[0].getImage()).toBeTruthy()
    expect(dimStyle(new Feature({ geometry: new LineString([[0, 0], [1, 1]]) }))[0].getStroke()).toBeTruthy()
  })
})

describe('範圍與小圓點', () => {
  it('四周各多半個畫面、夾在合理的經緯度（全世界都可以）；包含的判斷', () => {
    expect(fetchExtent([120, 24, 121, 25])).toEqual([119.5, 23.5, 121.5, 25.5])
    expect(fetchExtent([-0.2, 51.4, 0.2, 51.8])).toEqual([-0.4, 51.2, 0.4, 52])
    expect(fetchExtent([170, 80, 180, 88])).toEqual([165, 76, 180, 90])
    expect(fetchExtent([-179, -89, -170, -80])).toEqual([-180, -90, -165.5, -75.5])
    expect(containsBbox([119.5, 23.5, 121.5, 25.5], [120.2, 24.2, 121.2, 25.2])).toBe(true)
    expect(containsBbox([119.5, 23.5, 121.5, 25.5], [121, 24, 122, 25])).toBe(false)
  })
  it('攤平的 [編號, 經度, 緯度] 還原', () => {
    expect(decodePoints([7, 120.1, 24.1, 9, 120.2, 24.2])).toEqual([{ id: 7, lon: 120.1, lat: 24.1 }, { id: 9, lon: 120.2, lat: 24.2 }])
    expect(decodePoints(null)).toEqual([])
  })
})

describe('createMapFilter：控制器', () => {
  const V: Bbox = [120, 24, 121, 25]
  const ok = (ids: number[], extra: Partial<InViewResult> = {}): InViewResult =>
    ({ count: ids.length, truncated: false, ids, points: [], pointsTruncated: false, ...extra })
  let sent: Bbox[]
  let answers: InViewResult[]
  let applied: (MapMatch | null)[]
  let states: MapFilterState[]
  const make = () => createMapFilter({
    fetch: async (q) => {
      sent.push(q.bbox)
      return answers.shift() ?? ok([])
    },
    apply: (m) => applied.push(m),
    state: (s) => states.push(s),
    delay: 300,
  })
  beforeEach(() => {
    vi.useFakeTimers()
    sent = []
    answers = []
    applied = []
    states = []
  })
  afterEach(() => vi.useRealTimers())

  it('打開就問（多取半個畫面）；在取過的範圍裡移動不再問，移出才問（停 0.3 秒）', async () => {
    const c = make()
    answers.push(ok([7]))
    c.set(cond({ types: ['LMK'] }), V)
    await vi.runAllTimersAsync()
    expect(sent).toEqual([[119.5, 23.5, 121.5, 25.5]])
    expect([...(applied[0]?.ids ?? [])]).toEqual([7])
    expect(applied[0]?.mains).toEqual(new Set(['LMK']))
    c.moved([120.3, 24.3, 121.3, 25.3])
    await vi.runAllTimersAsync()
    expect(sent.length).toBe(1)
    c.moved([121, 24, 122, 25])
    await vi.advanceTimersByTimeAsync(200)
    expect(sent.length).toBe(1)
    await vi.advanceTimersByTimeAsync(200)
    expect(sent.length).toBe(2)
    expect(sent[1]).toEqual([120.5, 23.5, 122.5, 25.5])
  })

  it('多取的範圍超過上限：改用剛好畫面再問；之後直接用剛好畫面', async () => {
    const c = make()
    answers.push(ok([], { truncated: true, ids: null, count: 20001 }), ok([1, 2], { count: 12000 }))
    c.set(cond({ types: ['STR'] }), V)
    await vi.runAllTimersAsync()
    expect(sent).toEqual([[119.5, 23.5, 121.5, 25.5], V])
    expect(applied.at(-1)?.ids?.size).toBe(2)
    // 剛好畫面取的：任何移動都要重問，而且直接用剛好畫面（12000×4 超過上限）
    c.moved([120.1, 24.1, 120.9, 24.9])
    await vi.runAllTimersAsync()
    expect(sent.at(-1)).toEqual([120.1, 24.1, 120.9, 24.9])
    expect(sent.length).toBe(3)
  })

  it('多取的範圍小圓點超過上限：改用剛好畫面再問（才畫得出來）；畫面內四倍超過小圓點上限時之後直接用剛好畫面、放大也重問', async () => {
    const c = make()
    answers.push(ok([], { count: 7181, pointsTruncated: true, points: null }), ok([1, 2], { count: 1800, points: [1, 120.5, 24.5, 2, 120.6, 24.6] }))
    c.set(cond({ attrType: 'STR.BLD', attrs: [{ id: 1, values: ['2'] }] }), V)
    await vi.runAllTimersAsync()
    expect(sent).toEqual([[119.5, 23.5, 121.5, 25.5], V])
    expect(applied.at(-1)?.points.length).toBe(2)
    expect(applied.at(-1)?.pointsTruncated).toBe(false)
    // 放大（新畫面在剛才的範圍裡）：仍要重問，而且直接用剛好畫面（1800×4 超過 5,000）
    c.moved([120.2, 24.2, 120.8, 24.8])
    await vi.runAllTimersAsync()
    expect(sent.slice(2)).toEqual([[120.2, 24.2, 120.8, 24.8]])
  })

  it('晚回來的舊結果丟掉；關掉時清掉淡化', async () => {
    let release: (r: InViewResult) => void = () => undefined
    const c = createMapFilter({
      fetch: (q) => {
        sent.push(q.bbox)
        return sent.length === 1 ? new Promise((r) => (release = r)) : Promise.resolve(ok([9]))
      },
      apply: (m) => applied.push(m),
      state: (s) => states.push(s),
    })
    c.set(cond({ types: ['LMK'] }), V)
    await vi.advanceTimersByTimeAsync(0)
    c.set(cond({ types: ['STR'] }), V)
    await vi.runAllTimersAsync()
    release(ok([7]))
    await vi.runAllTimersAsync()
    expect(applied.map((m) => [...(m?.ids ?? [])])).toEqual([[9]])
    c.set(null, V)
    expect(applied.at(-1)).toBeNull()
    expect(states.at(-1)).toEqual({ kind: 'off' })
  })

  it('失敗：顯示錯誤、留著上一次的結果；下次移動再試', async () => {
    let fail = false
    const c = createMapFilter({
      fetch: async (q) => {
        sent.push(q.bbox)
        if (fail) throw new Error('篩選太頻繁，請稍候再試')
        return ok([7])
      },
      apply: (m) => applied.push(m),
      state: (s) => states.push(s),
    })
    c.set(cond({ types: ['LMK'] }), V)
    await vi.runAllTimersAsync()
    fail = true
    c.moved([122, 24, 123, 25])
    await vi.runAllTimersAsync()
    expect(states.at(-1)).toEqual({ kind: 'error', message: '篩選太頻繁，請稍候再試' })
    expect(applied.length).toBe(1)
    fail = false
    c.moved([122.1, 24, 123.1, 25])
    await vi.runAllTimersAsync()
    expect(applied.length).toBe(2)
  })
})

describe('mapFilterText', () => {
  it('筆數、太多、小圓點太多', () => {
    expect(mapFilterText({ kind: 'off' })).toBe('')
    expect(mapFilterText({ kind: 'ok', match: { ...match([1, 2], null), count: 1234 } })).toBe('地圖只顯示符合的：附近 1,234 筆')
    expect(mapFilterText({ kind: 'ok', match: match(null, null) })).toContain('放大才會只顯示符合的')
    expect(mapFilterText({ kind: 'ok', match: { ...match([1], null), pointsTruncated: true } })).toContain('小圓點超過 5,000 個')
  })
})
