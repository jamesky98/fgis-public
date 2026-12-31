import { describe, expect, it } from 'vitest'
import { nextTick, ref } from 'vue'
import type OlMap from 'ol/Map'
import { createGeorefSession, focusCenter, type GeorefDraft, type GeorefStore, type SnapAt } from './georefSession'
import { fromLonLat } from 'ol/proj'
import { convertPlane, localToMap, mapToLocal } from '@/shared/map/localCoord'
import type { Gcp } from './georefTable'
import type { RefImage } from './refImageLoad'
import type { ParsedExchange } from './georefFile'

const from3826 = (p: number[]) => localToMap(p, 3826) as number[]
const mapTo3826 = (c: number[]) => mapToLocal(c, 3826)

const gcp = (no: number, x: number | null, y: number | null): Gcp => ({ no, col: no * 100, row: no * 50, x, y, enabled: true, srcFrom: 'image', dstFrom: 'map' })
const PTS = [gcp(1, 217000, 2672000), gcp(2, 217500.25, 2671800.5), gcp(3, 216900, 2672300)]

/** 假的主地圖：只記錄平移 */
function fakeMap(center = fromLonLat([120.68, 24.14])) {
  const moves: { center?: number[] }[] = []
  const map = {
    addLayer() {}, removeLayer() {}, getTargetElement: () => null, addInteraction() {}, removeInteraction() {}, on() {}, un() {},
    getView: () => ({ getCenter: () => center, animate: (o: { center?: number[] }) => { moves.push(o) } }),
  }
  return { map: map as unknown as OlMap, moves }
}
const image = (points: Gcp[] | null) => ({
  id: 'img1', title: 't', width: 4000, height: 3000, epsg: null, geoTransform: null, layer: null, transparency: 0, show: true,
  georef: points ? { method: 'tps', srid: 3826, points, savedAt: '2026/11/19 10:00' } : null,
}) as unknown as RefImage

/** 假的存檔：記錄送出的內容；fail 設了就丟出 */
function fakeStore() {
  const sent: GeorefDraft[] = []
  const st = { fail: null as Error | null, gate: null as Promise<void> | null }
  const store: GeorefStore = async (d) => {
    sent.push(JSON.parse(JSON.stringify(d)) as GeorefDraft)
    if (st.gate) await st.gate
    if (st.fail) throw st.fail
    return { method: d.method, srid: d.srid, points: d.points, savedAt: `2026/11/19 12:0${sent.length}` }
  }
  return { store, sent, st }
}
const session = (points: Gcp[] | null = PTS, snapAt?: SnapAt) => {
  const { map, moves } = fakeMap()
  const f = fakeStore()
  const s = createGeorefSession({ image: image(points), map, outlierLimit: 1, zIndex: 0.5, url: ref(null), store: f.store, snapAt })
  return { s, moves, ...f }
}
const exchange = (points: Gcp[], method: ParsedExchange['method'] = 'affine', srid = 3826): ParsedExchange => ({
  kind: 'image', vector: null, srid,
  file: { name: 'scan.tif', size: 1, sha256: 'ab'.repeat(32), width: 4000, height: 3000 }, method, points, createdBy: 'editor2', updatedAt: '2026-11-18T09:00:00+08:00',
})

describe('focusCenter', () => {
  it('回傳那一點目標點的 EPSG:3857；點的順序反過來也找對那一點', () => {
    for (const pts of [PTS, [...PTS].reverse()]) {
      expect(focusCenter(pts, 2, 3826)).toEqual(from3826([217500.25, 2671800.5]))
      expect(focusCenter(pts, 3, 3826)).toEqual(from3826([216900, 2672300]))
    }
  })
  it('沒有這一點、或還沒有目標點：null（地圖不動）', () => {
    expect(focusCenter(PTS, 9, 3826)).toBeNull()
    expect(focusCenter([gcp(1, null, null)], 1, 3826)).toBeNull()
  })
})

describe('createGeorefSession：控制點表點一列', () => {
  it('選取那一點、主地圖平移到它的目標點（縮放不變）；刪掉選取中的點就取消選取', async () => {
    const { s, moves } = session()
    expect(s.selected.value).toBeNull()
    s.focus(2)
    expect(s.selected.value).toBe(2)
    expect(moves).toHaveLength(1)
    expect(moves[0].center).toEqual(from3826([217500.25, 2671800.5]))
    expect(Object.keys(moves[0]).sort()).toEqual(['center', 'duration'])   // 不改縮放、不旋轉
    s.focus(3)
    expect(moves[1].center).toEqual(from3826([216900, 2672300]))
    s.remove(1)
    expect(s.selected.value).toBe(3)   // 刪別的點不影響
    s.remove(3)
    expect(s.selected.value).toBeNull()
    await nextTick()
    s.dispose()
  })
})

describe('createGeorefSession：存進系統（3b2）', () => {
  it('儲存成功：送出目前的方法與控制點，已儲存的時間是系統回來的；沒有出處就不帶 origin', async () => {
    const { s, sent } = session()
    s.remove(3)
    expect(s.dirty.value).toBe(true)
    const r = await s.save()
    expect(r?.savedAt).toBe('2026/11/19 12:01')
    expect(sent[0]).toEqual({ method: 'tps', srid: 3826, points: PTS.slice(0, 2) })
    expect(s.dirty.value).toBe(false)
    expect(s.savedAt.value).toBe('2026/11/19 12:01')
    s.dispose()
  })

  it('儲存失敗：回 null、訊息寫原因、仍是「有未儲存的變更」、上次儲存的時間不變', async () => {
    const { s, st } = session()
    s.remove(3)
    st.fail = new Error('控制點：點號 #1 重複')
    expect(await s.save()).toBeNull()
    expect(s.fileMessage.value).toEqual({ text: '定位檔沒有存進系統：控制點：點號 #1 重複', error: true })
    expect(s.dirty.value).toBe(true)
    expect(s.savedAt.value).toBe('2026/11/19 10:00')
    expect(s.saving.value).toBe(false)
    s.dispose()
  })

  it('存檔途中又改了：存完仍算有未儲存的變更（存的是按下去那一刻的內容）', async () => {
    const { s, st, sent } = session()
    let open!: () => void
    st.gate = new Promise((r) => (open = r))
    s.remove(3)
    const p = s.save()
    expect(s.saving.value).toBe(true)
    s.remove(2)
    open()
    await p
    expect(sent[0].points.map((q) => q.no)).toEqual([1, 2])
    expect(s.dirty.value).toBe(true)
    s.dispose()
  })

  it('執行對位：存檔失敗就停在第 1 步，主地圖不更新', async () => {
    const { s, st } = session()
    st.fail = new Error('連不上')
    let saved = 0
    expect(await s.execute(() => saved++)).toBeNull()
    expect(saved).toBe(0)
    expect(s.run.value).toMatchObject({ failedAt: 0, error: { title: '定位檔沒有存進系統' } })
    s.dispose()
  })
})

describe('createGeorefSession：匯入交換檔（3b2）', () => {
  it('取代：換成檔裡的方法與控制點；下一次存檔帶出處，再下一次不帶', async () => {
    const { s, sent } = session()
    s.importFrom(exchange([gcp(1, 217100, 2672100), gcp(4, 217400, 2671900)]), 'replace')
    expect(s.method.value).toBe('affine')
    expect(s.points.value.map((p) => p.no)).toEqual([1, 4])
    expect(s.fileMessage.value?.text).toContain('已匯入 2 點（editor2，2026/11/18 09:00）')
    expect(s.dirty.value).toBe(true)
    await s.save()
    expect(sent[0].origin).toEqual({ createdBy: 'editor2', updatedAt: '2026-11-18T09:00:00+08:00', fileName: 'scan.tif', sha256: 'ab'.repeat(32) })
    s.remove(4)
    await s.save()
    expect(sent[1]).not.toHaveProperty('origin')
    s.dispose()
  })

  it('合併：接在後面重新編號、方法不變；之後新點的點號接著編', () => {
    const { s } = session()
    s.importFrom(exchange([gcp(2, 217100, 2672100), gcp(1, 217400, 2671900)]), 'merge')
    expect(s.method.value).toBe('tps')
    expect(s.points.value.map((p) => p.no)).toEqual([1, 2, 3, 4, 5])
    expect(s.points.value[3].x).toBe(217100)   // 原 #2 → #4
    s.addSource(10, 10)
    s.addTarget(217000, 2672000)
    expect(s.points.value.at(-1)?.no).toBe(6)
    s.dispose()
  })

  it('檔裡是「檔案坐標」但這張影像沒有坐標：改用 TPS 並說明', () => {
    const { s } = session([])
    s.importFrom(exchange([gcp(1, 217100, 2672100)], 'file'), 'replace')
    expect(s.method.value).toBe('tps')
    expect(s.fileMessage.value?.text).toContain('改用 TPS')
    s.dispose()
  })
})

describe('createGeorefSession：主地圖吸附與拖曳控制點（2026-11-22）', () => {
  // 假的吸附：螢幕位置 x < 100 時吸到頂點 V（TWD97 217123.456, 2672001.5）
  const V = from3826([217123.456, 2672001.5])
  const snapAt: SnapAt = (pixel) => (pixel[0] < 100 ? V : null)
  const near = [50, 50]
  const far = [500, 50]
  const at = from3826([217000.2, 2672000.7])
  const r3 = (c: number[]) => mapTo3826(c).map((v) => Math.round(v * 1000) / 1000)

  it('點目標點：附近有頂點就記頂點的坐標；附近沒有、關掉吸附、沒給螢幕位置都照點的位置', () => {
    const { s } = session([], snapAt)
    expect(s.canSnap).toBe(true)
    s.addSource(10, 10)
    s.addTargetAt(at, near)
    expect([s.points.value[0].x, s.points.value[0].y]).toEqual([217123.456, 2672001.5])
    s.addSource(20, 20)
    s.addTargetAt(at, far)
    expect([s.points.value[1].x, s.points.value[1].y]).toEqual(r3(at))
    s.snapOn.value = false
    s.addSource(30, 30)
    s.addTargetAt(at, near)
    expect([s.points.value[2].x, s.points.value[2].y]).toEqual(r3(at))
    s.snapOn.value = true
    s.addSource(40, 40)
    s.addTargetAt(at)
    expect([s.points.value[3].x, s.points.value[3].y]).toEqual(r3(at))
    s.dispose()
  })

  it('沒有吸附來源（不給 snapAt）：照點的位置，側邊欄不顯示吸附的勾選', () => {
    const { s } = session([])
    expect(s.canSnap).toBe(false)
    s.addSource(10, 10)
    s.addTargetAt(at, near)
    expect([s.points.value[0].x, s.points.value[0].y]).toEqual(r3(at))
    s.dispose()
  })

  it('拖曳目標點：只改那一點（點的順序反過來也一樣）、吸附、輸入的改成主地圖；來源點不動', () => {
    for (const pts of [PTS, [...PTS].reverse()]) {
      const typed = pts.map((p) => (p.no === 2 ? { ...p, dstFrom: 'input' as const } : p))
      const { s } = session(typed, snapAt)
      s.moveTarget(2, at, near)
      const p2 = s.points.value.find((p) => p.no === 2)!
      expect(p2).toEqual({ ...PTS[1], x: 217123.456, y: 2672001.5, dstFrom: 'map' })
      for (const no of [1, 3]) expect(s.points.value.find((p) => p.no === no)).toEqual(PTS[no - 1])
      s.moveTarget(2, at, far)
      expect([s.points.value.find((p) => p.no === 2)!.x, s.points.value.find((p) => p.no === 2)!.y]).toEqual(r3(at))
      expect(s.dirty.value).toBe(true)
      s.dispose()
    }
  })

  it('拖曳來源點：改那一點的欄列（到 0.1 像素）、輸入的改成影像；拖到影像外面不改並說明', () => {
    for (const pts of [PTS, [...PTS].reverse()]) {
      const typed = pts.map((p) => (p.no === 3 ? { ...p, srcFrom: 'input' as const } : p))
      const { s } = session(typed)
      expect(s.moveSource(3, 1234.56, 789.04)).toBe(true)
      expect(s.points.value.find((p) => p.no === 3)).toEqual({ ...PTS[2], col: 1234.6, row: 789, srcFrom: 'image' })
      for (const no of [1, 2]) expect(s.points.value.find((p) => p.no === no)).toEqual(PTS[no - 1])
      const before = JSON.stringify(s.points.value)
      expect(s.moveSource(3, 4000.1, 10)).toBe(false)
      expect(s.moveSource(3, 10, -0.1)).toBe(false)
      expect(JSON.stringify(s.points.value)).toBe(before)
      expect(s.message.value).toEqual({ text: '拖到影像外面了：控制點留在原位', error: true })
      expect(s.moveSource(3, 4000, 3000)).toBe(true)   // 邊上可以
      expect(s.message.value).toBeNull()
      s.dispose()
    }
  })
})

describe('預覽影像：透明度與按住比對（使用者 2026-11-22 選方案 B＋D）', () => {
  it('預覽疊在圖徵上面、控制點標記下面；結束對位後的影像不受影響', async () => {
    const { PREVIEW_Z } = await import('./georefSession')
    expect(PREVIEW_Z).toBeGreaterThan(60)   // 編輯圖層最高 60
    expect(PREVIEW_Z).toBeLessThan(70)      // 控制點標記 70
  })
  it('透明度預設 40%；拉桿改了不透明度跟著改、超出範圍夾回', () => {
    const { s } = session()
    expect(s.previewTransparency.value).toBe(40)
    expect(s.previewOpacity.value).toBeCloseTo(0.6)
    s.previewTransparency.value = 0
    expect(s.previewOpacity.value).toBe(1)
    s.previewTransparency.value = 75
    expect(s.previewOpacity.value).toBeCloseTo(0.25)
    s.previewTransparency.value = 120
    expect(s.previewOpacity.value).toBe(0)
    s.previewTransparency.value = -5
    expect(s.previewOpacity.value).toBe(1)
  })
  it('按住時顯示反過來：預覽開著就暫時藏起來、關著就暫時顯示；放開還原', () => {
    const { s } = session()
    expect(s.previewShown.value).toBe(true)
    s.peek.value = true
    expect(s.previewShown.value).toBe(false)
    s.peek.value = false
    expect(s.previewShown.value).toBe(true)
    s.preview.value = false
    expect(s.previewShown.value).toBe(false)
    s.peek.value = true
    expect(s.previewShown.value).toBe(true)
    s.peek.value = false
    expect(s.previewShown.value).toBe(false)
  })
})

describe('預覽圖層實際加到主地圖（2026-11-22）', () => {
  it('疊在 PREVIEW_Z、照透明度、按住時藏起來；不是結束對位後的那一層（0.5）', async () => {
    const { PREVIEW_Z } = await import('./georefSession')
    const added: { getZIndex(): number | undefined; getOpacity(): number; getVisible(): boolean }[] = []
    const { map } = fakeMap()
    ;(map as unknown as { addLayer: (l: never) => void }).addLayer = (l) => { added.push(l) }
    // 共用的 PTS 來源點排成一直線（算不出轉換、不會有預覽），這裡另給不共線的三點
    const pts: Gcp[] = [{ ...PTS[0], col: 100, row: 100 }, { ...PTS[1], col: 3000, row: 200 }, { ...PTS[2], col: 500, row: 2500 }]
    const s = createGeorefSession({ image: image(pts), map, outlierLimit: 1, zIndex: 0.5, url: ref('blob:x'), store: fakeStore().store })
    expect(s.analysis.value.transform).toBeTruthy()
    const before = added.length                    // 標記（70）、吸附提示（71）一開始就加了
    await new Promise((r) => setTimeout(r, 200))   // 預覽 150 ms 後才建
    expect(added.length).toBe(before + 1)
    const layer = added.at(-1)!
    expect(layer.getZIndex()).toBe(PREVIEW_Z)
    expect(layer.getOpacity()).toBeCloseTo(0.6)
    expect(layer.getVisible()).toBe(true)
    s.peek.value = true
    await nextTick()
    expect(layer.getVisible()).toBe(false)
    s.previewTransparency.value = 70
    await nextTick()
    expect(layer.getOpacity()).toBeCloseTo(0.3)
    s.dispose()
  })
  it('結束後再進對位（共用同一個 url）：上一次的 session 不再畫預覽，主地圖上只有這一次的（2026-11-23 實機）', async () => {
    const onMap = new Set<unknown>()
    const { map } = fakeMap()
    const m = map as unknown as { addLayer: (l: unknown) => void; removeLayer: (l: unknown) => void }
    m.addLayer = (l) => { onMap.add(l) }
    m.removeLayer = (l) => { onMap.delete(l) }
    const pts: Gcp[] = [{ ...PTS[0], col: 100, row: 100 }, { ...PTS[1], col: 3000, row: 200 }, { ...PTS[2], col: 500, row: 2500 }]
    // App.vue 的 georefUrl：進對位時設成影像的網址、結束時設成 null，兩次 session 共用
    const url = ref<string | null>('blob:x')
    const wait = () => new Promise((r) => setTimeout(r, 200))   // 預覽 150 ms 後才建
    const first = createGeorefSession({ image: image(pts), map, outlierLimit: 1, zIndex: 0.5, url, store: fakeStore().store })
    await wait()
    const withFirst = onMap.size
    first.dispose()   // 放棄並結束
    url.value = null
    await wait()
    expect(withFirst).toBe(3)       // 標記、吸附提示、預覽
    expect(onMap.size).toBe(0)      // 都拿掉了
    // 再按［對位］：這張影像沒有存過的控制點
    const second = createGeorefSession({ image: image(null), map, outlierLimit: 1, zIndex: 0.5, url, store: fakeStore().store })
    url.value = 'blob:x'
    await wait()
    expect(second.points.value).toEqual([])
    expect(second.analysis.value.transform).toBeNull()
    expect(onMap.size).toBe(2)      // 這一次的標記、吸附提示；沒有預覽（上一次的也不能冒出來）
    second.dispose()
  })
})

describe('存檔時自動刪掉舊的（0106）', () => {
  it('存檔回來帶 evicted：側邊欄說刪了哪幾份；沒有就照舊', async () => {
    const { map } = fakeMap()
    const store: GeorefStore = async (d) => ({ method: d.method, srid: d.srid, points: d.points, savedAt: '2026/11/22 19:00', evicted: [{ kind: 'image', fileName: 'old.jpg' }] })
    const s = createGeorefSession({ image: image(PTS), map, outlierLimit: 1, zIndex: 0.5, url: ref(null), store })
    await s.save()
    expect(s.fileMessage.value).toEqual({ text: '已儲存；超過每人保留的份數，自動刪掉最久沒儲存的 1 份定位檔：old.jpg', error: false })
    const { s: s2 } = session()
    await s2.save()
    expect(s2.fileMessage.value).toBeNull()
  })
})

describe('目標點的坐標系統（決策紀錄第 1 條 F2）', () => {
  // 三處：東京（UTM 54N）、奈洛比（UTM 37S；離 121°E 84 度，存 TWD97 TM2 算不回來）、倫敦（UTM 30N）
  const CITIES: [string, number, number, number][] = [['東京', 139.767, 35.681, 32654], ['奈洛比', 36.82, -1.29, 32737], ['倫敦', -0.1276, 51.507, 32630]]
  it.each(CITIES)('%s：地圖開在臺灣，第一個目標點決定坐標系統；點回地圖同一個位置', (_n, lon, lat, want) => {
    const { s, sent } = session([])
    expect(s.srid.value).toBe(3826)
    const at = [fromLonLat([lon, lat]), fromLonLat([lon + 0.001, lat]), fromLonLat([lon, lat + 0.001])]
    at.forEach((c, i) => { s.addSource(100 + i * 1000, i * 900); expect(s.addTargetAt(c)).toBe(true) })
    expect(s.srid.value).toBe(want)
    s.points.value.forEach((q, i) => {
      const m = localToMap([q.x!, q.y!], s.srid.value)
      expect(Math.hypot(m[0] - at[i][0], m[1] - at[i][1])).toBeLessThan(0.002)   // 存到 mm
    })
    void s.save()
    expect(sent[0].srid).toBe(want)
    s.dispose()
  })
  it('有了目標點就不換；離得太遠的點、拖得太遠都不收，說明原因', () => {
    const { s } = session()
    const tokyo = fromLonLat([139.767, 35.681])
    s.addSource(10, 10)
    expect(s.addTargetAt(tokyo)).toBe(false)
    expect([s.srid.value, s.points.value.length]).toEqual([3826, 3])
    expect(s.message.value).toEqual({ text: expect.stringContaining('太遠'), error: true })
    s.moveTarget(1, tokyo)
    expect(s.points.value[0]).toMatchObject({ x: 217000, y: 2672000 })
    s.dispose()
  })
  it('手動輸入第一點：照地圖中心的坐標系統', () => {
    const { map } = fakeMap(fromLonLat([36.82, -1.29]))
    const s = createGeorefSession({ image: image([]), map, outlierLimit: 1, zIndex: 0.5, url: ref(null), store: fakeStore().store })
    s.pickSrid()
    expect(s.srid.value).toBe(32737)
    s.dispose()
  })
  it('接回存過的：照紀錄的坐標系統，不是地圖中心的', () => {
    const { map } = fakeMap()
    const img = image([gcp(1, 388000, 3949000)])
    img.georef!.srid = 32654
    const s = createGeorefSession({ image: img, map, outlierLimit: 1, zIndex: 0.5, url: ref(null), store: fakeStore().store })
    expect([s.srid.value, s.dirty.value]).toEqual([32654, false])
    s.dispose()
  })
  it('影像帶坐標（UTM 檔在東京）：照檔案的位置，檔案坐標轉換和地圖對得上', () => {
    const { map } = fakeMap()
    const img = { ...image(null), epsg: 32654, geoTransform: [388000, 0.5, 0, 3950000, 0, -0.5] } as unknown as RefImage
    const s = createGeorefSession({ image: img, map, outlierLimit: 1, zIndex: 0.5, url: ref(null), store: fakeStore().store })
    expect(s.srid.value).toBe(32654)
    expect(s.fileT!.forward([100, -200])).toEqual([388050, 3949900])
    s.pickSrid()
    expect(s.srid.value).toBe(32654)   // 檔案的轉換已經照它做好，不能換
    s.dispose()
  })
  it('匯入交換檔：取代時照檔案的坐標系統；合併到別的坐標系統時換過來，同一個位置', () => {
    const utm = PTS.map((q) => { const [x, y] = convertPlane([q.x!, q.y!], 3826, 32651); return { ...q, x, y } })
    const a = session().s
    a.importFrom(exchange(utm, 'affine', 32651), 'replace')
    expect([a.srid.value, a.points.value[0].x, a.dirty.value]).toEqual([32651, utm[0].x, true])
    a.dispose()
    const b = session().s
    b.importFrom(exchange(utm, 'affine', 32651), 'merge')
    expect(b.srid.value).toBe(3826)
    expect(b.points.value).toHaveLength(6)
    expect(b.points.value[3]).toMatchObject({ x: 217000, y: 2672000 })
    b.dispose()
    const c = session().s
    c.importFrom(exchange([gcp(1, 388000, 3949000)], 'affine', 32654), 'merge')   // 東京的點合併到臺灣的
    expect(c.points.value).toHaveLength(3)
    expect(c.fileMessage.value).toMatchObject({ error: true })
    c.dispose()
  })
})
