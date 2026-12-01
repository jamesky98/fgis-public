import { afterEach, describe, expect, it } from 'vitest'
import zhTW from '@/locales/zh-TW.yaml'
import en from '@/locales/en.yaml'
import { setMessagesForTest } from '@/shared/i18n'
import { AdminApiError, buildStyle, createAdminApi, featuredParams, fmtTime, inviteState, inviteUrl, isLocked, layerPairs, mainsWithoutLayer, moveLayer, sameStyle, styleFitsRole, styleToForm, attrFieldTree, typeSensitivity, typeTree, zoomField, type StyleKind, type TypeRow } from './api'

function recorder(status = 200, body: unknown = {}) {
  const calls: { url: string; init: RequestInit }[] = []
  const f = (async (url: string, init: RequestInit) => {
    calls.push({ url, init })
    return new Response(status === 204 ? null : typeof body === 'string' ? body : JSON.stringify(body), { status })
  }) as unknown as typeof fetch
  return { calls, f }
}

describe('createAdminApi', () => {
  afterEach(() => setMessagesForTest('zh-TW', zhTW as Record<string, string>))
  it('不快取、帶 cookie；有內容才送 JSON 標頭', async () => {
    const r = recorder(200, { users: [] })
    await createAdminApi(r.f).users()
    expect(r.calls[0].url).toBe('/api/admin/users')
    expect(r.calls[0].init.cache).toBe('no-store')
    expect(r.calls[0].init.credentials).toBe('same-origin')
    expect(r.calls[0].init.headers).toBeUndefined()
  })

  it('204 不解析內容；參數名稱有特殊字元要編碼', async () => {
    const r = recorder(204)
    await expect(createAdminApi(r.f).setSetting('edit.snap/px', 12)).resolves.toBeUndefined()
    expect(r.calls[0].url).toBe('/api/admin/settings/edit.snap%2Fpx')
    expect(JSON.parse(r.calls[0].init.body as string)).toEqual({ value: 12 })
    expect(r.calls[0].init.method).toBe('PUT')
  })

  it('依密度（0095）：預覽、套用送算法與參數；分類範圍回到預設送三個 null（不是空字串）', async () => {
    const r = recorder(200, { result: { run: 3, changed: 5 } })
    const api = createAdminApi(r.f)
    await api.densityPreview(1, { grid_icons: 8 })
    expect(await api.densityApply(0, {})).toEqual({ run: 3, changed: 5 })
    const r2 = recorder(204)
    await createAdminApi(r2.f).setTypeDensity('LMK.LIFE.CONV', 'anchor', { autoMinZoom: null, autoMaxZoom: null, autoLabelMaxZoom: null })
    expect(r.calls.map((c) => [c.init.method, c.url, JSON.parse(c.init.body as string)])).toEqual([
      ['POST', '/api/admin/density/preview', { algo: 1, params: { grid_icons: 8 } }],
      ['POST', '/api/admin/density/apply', { algo: 0, params: {} }],
    ])
    expect([r2.calls[0].init.method, r2.calls[0].url, JSON.parse(r2.calls[0].init.body as string)]).toEqual(
      ['PUT', '/api/admin/types/LMK.LIFE.CONV/display/anchor/density', { autoMinZoom: null, autoMaxZoom: null, autoLabelMaxZoom: null }])
  })

  it('英文介面：系統參數的說明與單位、需要整批重算的原因、重算紀錄的操作者與備註換成英文（L5）', async () => {
    setMessagesForTest('en', en as Record<string, string>)
    const setting = { key: 'map.density_quiet_min', value: 5, minValue: 1, maxValue: 60, unit: '分鐘', description: '存檔後安靜多久（這段時間沒有新的存檔）才重算附近的出現級（D3 起使用）' }
    const st = await createAdminApi(recorder(200, {
      algo: 1, params: {}, settings: [setting], needsRecompute: true, reasons: ['參數改過'], results: 0, zoom: [],
      lastFull: { id: 1, algo: 1, source: 'schedule', startedAt: '', finishedAt: '', nItems: 1, nChanged: 0, actor: '（自動重算）' },
    }).f).densityStatus()
    expect([st.settings[0].unit, st.reasons[0], st.lastFull!.actor]).toEqual(['minutes', 'the parameters changed', '(automatic recomputation)'])
    expect(st.settings[0].description).toMatch(/^How long to wait after saving/)
    const runs = await createAdminApi(recorder(200, { runs: [{ id: 2, actor: '（自動重算）', note: '沒有異動，跳過' }, { id: 3, actor: 'admin', note: null }] }).f).densityRuns()
    expect(runs.map((x) => [x.actor, x.note])).toEqual([['(automatic recomputation)', 'no changes; skipped'], ['admin', null]])
    const ss = await createAdminApi(recorder(200, { settings: [setting] }).f).settings()
    expect(ss[0].unit).toBe('minutes')
  })

  it('錯誤：用後端的訊息；不是 JSON（nginx 錯誤頁）時用狀態碼', async () => {
    await expect(createAdminApi(recorder(400, { message: '不能停用或降級自己的帳號' }).f).unlock(1)).rejects.toEqual(
      new AdminApiError('不能停用或降級自己的帳號', 400),
    )
    const e = await createAdminApi(recorder(502, '<html>Bad Gateway</html>').f).users().catch((x) => x)
    expect(e).toBeInstanceOf(AdminApiError)
    expect(e.message).toBe('錯誤 502')
  })
})

describe('zoomField（級數欄位）', () => {
  it('空白＝沿用分類設定；0 是有效的級數（不能當成沒填）', () => {
    expect(zoomField('')).toBeNull()
    expect(zoomField('  ')).toBeNull()
    expect(zoomField(null)).toBeNull()
    expect(zoomField('0')).toBe(0)
    expect(zoomField(0)).toBe(0)
    expect(zoomField('11')).toBe(11)
  })
  it('小數、超出 0～24、不是數字：無效', () => {
    for (const v of ['11.5', '25', '-1', 'abc']) expect(zoomField(v)).toBe('invalid')
  })
})

describe('isLocked、fmtTime', () => {
  it('鎖到未來才算鎖定中', () => {
    const now = new Date('2026-10-13T00:00:00Z')
    expect(isLocked({ lockedUntil: '2026-10-13T00:10:00Z' }, now)).toBe(true)
    expect(isLocked({ lockedUntil: '2026-10-12T23:50:00Z' }, now)).toBe(false)
    expect(isLocked({ lockedUntil: null }, now)).toBe(false)
  })
  it('一律顯示台灣時間：UTC 16:30 是台灣隔天 00:30', () => {
    expect(fmtTime('2026-10-12T16:30:00Z')).toBe('2026-10-13 00:30')
    expect(fmtTime(null)).toBe('—')
  })
})

describe('featuredParams（精選清單的網址參數）', () => {
  it('空的不帶；0（第一頁）要帶', () => {
    expect(featuredParams({ county: null, town: '', q: undefined, issue: 'later', sort: 'zoom', limit: 50, offset: 0 })).toBe('issue=later&sort=zoom&limit=50&offset=0')
  })
  it('中文名稱要編碼', () => {
    expect(featuredParams({ q: '臺中 車站' })).toBe('q=%E8%87%BA%E4%B8%AD+%E8%BB%8A%E7%AB%99')
  })
})

describe('buildStyle（樣式表單 → 樣式內容）', () => {
  const f = { fill: '#aabbcc', stroke: '#112233', strokeWidth: '1.5', hasStroke: true, icon: 'star', color: '#c0392b', textColor: '#000000', halo: '#ffffff', size: '13' }
  it('點：只有 icon、color、text（字級轉成數字）', () => {
    expect(buildStyle('symbol', f)).toEqual({ icon: 'star', color: '#c0392b', text: { color: '#000000', halo: '#ffffff', size: 13 } })
  })
  it('面：不畫外框時沒有 stroke、strokeWidth；畫外框時線寬是數字', () => {
    expect(buildStyle('fill', { ...f, hasStroke: false })).toEqual({ fill: '#aabbcc' })
    expect(buildStyle('fill', f)).toEqual({ fill: '#aabbcc', stroke: '#112233', strokeWidth: 1.5 })
  })
  it('線：一定有 stroke（即使沒勾外框）', () => {
    expect(buildStyle('line', { ...f, hasStroke: false })).toMatchObject({ stroke: '#112233' })
  })
  it('樣式種類與形狀：點用 symbol，面用 fill、line', () => {
    expect(styleFitsRole('symbol', 'anchor')).toBe(true)
    expect(styleFitsRole('fill', 'anchor')).toBe(false)
    expect(styleFitsRole('fill', 'footprint')).toBe(true)
    expect(styleFitsRole('symbol', 'site')).toBe(false)
  })
})

describe('typeTree（0031：上下層只看 parentCode）', () => {
  const row = (code: string, parentCode: string | null, sortOrder: number | null = null) =>
    ({ code, parentCode, nameZh: code, nameEn: null, state: 'active', mapHidden: false, hiddenBy: null, sortOrder, note: null,
       defaultLink: 'none', allowedGeom: [], nPrimary: 0, nSecondary: 0, nMappings: 0, aliases: [], display: [] }) as TypeRow
  // 量販店的代碼在「生活機能」底下，但搬到了「購物場所」（LMK.9950100）底下：代碼切段會算錯層級與順序
  const types = [
    row('LMK.LIFE.HYPER', 'LMK.9950100', 20), row('LMK', null, 90), row('STR', null, 30), row('STR.BLD', 'STR'),
    row('LMK.LIFE', 'LMK', 50), row('LMK.9950100', 'LMK.LIFE', 1), row('LMK.LIFE.FOOD', 'LMK.LIFE', 80), row('LMK.GOV', 'LMK', 10),
  ]
  const t = typeTree(types)
  it('依樹排出順序（同層依排序），層級依上層的鏈算', () => {
    expect(t.ordered.map((x) => x.code)).toEqual(['STR', 'STR.BLD', 'LMK', 'LMK.GOV', 'LMK.LIFE', 'LMK.9950100', 'LMK.LIFE.HYPER', 'LMK.LIFE.FOOD'])
    expect(t.depth('LMK.LIFE.HYPER')).toBe(3)
    expect(t.depth('LMK.9950100')).toBe(2)
  })
  it('最上層與大類不能合併、拆分、刪除；細類可以', () => {
    expect([t.isLeafLevel('LMK'), t.isLeafLevel('LMK.LIFE'), t.isLeafLevel('STR.BLD')]).toEqual([false, false, false])
    expect([t.isLeafLevel('LMK.9950100'), t.isLeafLevel('LMK.LIFE.HYPER')]).toEqual([true, true])
  })
  it('下層依樹找，不看代碼前綴', () => {
    expect([...t.subtree('LMK.9950100')].sort()).toEqual(['LMK.9950100', 'LMK.LIFE.HYPER'])
    expect(t.subtree('LMK.LIFE').has('LMK.LIFE.HYPER')).toBe(true)
    expect(t.subtree('LMK.GOV').has('LMK.LIFE.HYPER')).toBe(false)
  })

  // 收合（使用者 2026-10-20）：合計含所有下層（不是只有直接的子分類）；筆數每層都不同，加錯一層就對不上
  const counted = types.map((r, i) => ({ ...r, nPrimary: [1, 0, 2, 40, 300, 5000, 60000, 700000][i] }))
  const c = typeTree(counted)
  it('合計＝自己＋所有下層的主分類筆數', () => {
    expect(c.total('LMK.LIFE.HYPER')).toBe(1)
    expect(c.total('LMK.9950100')).toBe(5000 + 1)
    expect(c.total('LMK.LIFE')).toBe(300 + 5000 + 1 + 60000)
    expect(c.total('LMK')).toBe(0 + 700000 + 300 + 5000 + 1 + 60000)
    expect(c.total('STR')).toBe(2 + 40)
  })
  it('收合的分類底下（含更下層）都不列，自己還在；上層照樣列', () => {
    expect(c.shown(new Set(['LMK.LIFE'])).map((x) => x.code)).toEqual(['STR', 'STR.BLD', 'LMK', 'LMK.GOV', 'LMK.LIFE'])
    expect(c.shown(new Set(['LMK.9950100'])).map((x) => x.code)).toEqual(['STR', 'STR.BLD', 'LMK', 'LMK.GOV', 'LMK.LIFE', 'LMK.9950100', 'LMK.LIFE.FOOD'])
    expect(c.shown(new Set()).length).toBe(8)
  })
  it('上層由近到遠、有沒有下層', () => {
    expect(c.ancestors('LMK.LIFE.HYPER')).toEqual(['LMK.9950100', 'LMK.LIFE', 'LMK'])
    expect(c.ancestors('LMK')).toEqual([])
    expect([c.hasKids('LMK.LIFE'), c.hasKids('LMK.LIFE.FOOD')]).toEqual([true, false])
  })
})

describe('樣式表單的往返（0048）：讀進來原封不動存回去，內容不變', () => {
  // 既有樣式的樣子（0030～0032 的種子）＋新欄位都用上的；欄位順序故意和資料庫 jsonb 的不一樣
  const samples: [StyleKind, Record<string, unknown>][] = [
    ['fill', { fill: '#d9d0c9', stroke: '#b5a99f', strokeWidth: 0.5 }],
    ['fill', { fill: '#cfe3c1' }],
    ['line', { stroke: '#e0a43a', strokeWidth: 2 }],
    ['line', { fill: '#cccccc', stroke: '#888888', strokeWidth: 1 }],
    ['symbol', { icon: 'star', color: '#c0392b', text: { color: '#1f2933', halo: '#ffffff', size: 13 } }],
    ['symbol', { color: '#ffffff', icon: 'svg:gas', size: 24, outline: '#cc2200', text: { size: 12, color: '#1f2933', halo: '#ffffff' } }],
    ['fill', { fillOpacity: 0.25, fill: '#88aa44', dash: 'dot', stroke: '#446622', strokeWidth: 2, casing: { color: '#000000' } }],
    ['line', { stroke: '#2266aa', strokeWidth: 1, dash: 'dash', casing: { width: 3, color: '#ffffff' },
      arrow: { offset: -6, color: '#2266aa', halo: '#ffffff', size: 14, spacing: 120 } }],
  ]
  for (const [kind, st] of samples) {
    it(`${kind} ${JSON.stringify(st).slice(0, 60)}`, () => {
      expect(sameStyle(buildStyle(kind, styleToForm(kind, st)), st)).toBe(true)
    })
  }
  it('表單上改了才寫進去：透明度 40% → fillOpacity 0.6；點線；不畫外框時沒有線型', () => {
    const f = styleToForm('fill', { fill: '#88aa44', stroke: '#446622', strokeWidth: 1 })
    expect(buildStyle('fill', { ...f, fillTransparency: 40, dash: 'dot' })).toEqual({ fill: '#88aa44', fillOpacity: 0.6, stroke: '#446622', strokeWidth: 1, dash: 'dot' })
    expect(buildStyle('fill', { ...f, hasStroke: false, dash: 'dot' })).toEqual({ fill: '#88aa44' })
  })
  it('箭頭只有線樣式；勾了才有；外框留空就不寫', () => {
    const f = styleToForm('line', { stroke: '#2266aa' })
    expect(buildStyle('line', { ...f, hasArrow: true, arrowColor: '#2266aa', arrowSpacing: '80' })).toMatchObject({ arrow: { color: '#2266aa', spacing: 80 } })
    expect(buildStyle('fill', { ...styleToForm('fill', { fill: '#ffffff' }), hasArrow: true, arrowColor: '#2266aa' })).not.toHaveProperty('arrow')
  })
  it('sameStyle 不看欄位順序，但值不同就不同', () => {
    expect(sameStyle({ a: 1, b: { c: 2, d: 3 } }, { b: { d: 3, c: 2 }, a: 1 })).toBe(true)
    expect(sameStyle({ a: 1 }, { a: 2 })).toBe(false)
    expect(sameStyle({ a: 1 }, { a: 1, b: undefined })).toBe(true)
  })
})

describe('圖層（0072）', () => {
  const L = [{ code: 'water_area', order: 10 }, { code: 'boundary', order: 70 }, { code: 'building', order: 30 }, { code: 'landmark_point', order: 60 }]
  it('moveLayer：送出由下而上的全部代碼；往上和上一層交換、往下和下一層交換；到頂、到底不變', () => {
    expect(moveLayer(L, 'boundary', -1)).toEqual(['water_area', 'building', 'boundary', 'landmark_point'])
    expect(moveLayer(L, 'building', 1)).toEqual(['water_area', 'landmark_point', 'building', 'boundary'])
    expect(moveLayer(L, 'boundary', 1)).toEqual(['water_area', 'building', 'landmark_point', 'boundary'])
    expect(moveLayer(L, 'water_area', -1)).toEqual(['water_area', 'building', 'landmark_point', 'boundary'])
    expect(moveLayer(L, 'nope', 1)).toHaveLength(4)
  })
  it('mainsWithoutLayer：只列不是內建、也沒指定圖層的主要分類', () => {
    const m = [
      { code: 'LMK', name: '地標', builtin: true, layer: null, nFeatures: 1 },
      { code: 'BND', name: '界線', builtin: false, layer: 'boundary', nFeatures: 214 },
      { code: 'CTL', name: '測量控制點', builtin: false, layer: null, nFeatures: 0 },
    ]
    expect([...mainsWithoutLayer(m)]).toEqual(['CTL'])
  })
  it('layerPairs：每兩個不同的圖層一列，打開的看設定（順序不拘）', () => {
    const p = layerPairs({
      layers: [{ code: 'building', name: '建物' }, { code: 'water', name: '水系' }, { code: 'boundary', name: '界線' }],
      links: [{ a: 'building', b: 'water', updatedAt: '2026-11-08T00:00:00Z', updatedBy: 'admin1' }, { a: 'boundary', b: 'water', updatedAt: '2026-11-08T00:00:00Z', updatedBy: null }],
    })
    expect(p.map((x) => [x.aName, x.bName, x.on])).toEqual([['建物', '水系', true], ['建物', '界線', false], ['水系', '界線', true]])
    expect(p[0].updatedBy).toBe('admin1')
    expect(layerPairs({ layers: [{ code: 'building', name: '建物' }], links: [] })).toEqual([])
  })
  it('API：順序走 /order、取消指定送 null', async () => {
    const r = recorder(204)
    const api = createAdminApi(r.f)
    await api.setMapLayerOrder(['water_area', 'boundary'])
    await api.setMainLayer('BND', null)
    await api.saveMapLayer('boundary', '界線', true)
    await api.setLayerLink('water', 'building', false)
    expect(r.calls.map((c) => [c.init.method, c.url, JSON.parse(c.init.body as string)])).toEqual([
      ['PUT', '/api/admin/map-layers/order', { codes: ['water_area', 'boundary'] }],
      ['PUT', '/api/admin/mains/BND/layer', { layer: null }],
      ['PUT', '/api/admin/map-layers/boundary', { name: '界線', defaultOn: true }],
      ['PUT', '/api/admin/layer-links', { a: 'water', b: 'building', on: false }],
    ])
  })
})

describe('typeSensitivity（機敏資料分頁，0117）', () => {
  it('自己設了、上層設了（跟著）、都沒有', () => {
    const set = new Set(['LMK.LIFE'])
    expect(typeSensitivity('LMK.LIFE', ['LMK'], set)).toBe('self')
    expect(typeSensitivity('LMK.LIFE.CONV', ['LMK.LIFE', 'LMK'], set)).toBe('inherited')
    // 上層在遠一層也算；反過來排列：近的沒設、遠的有設
    expect(typeSensitivity('LMK.LIFE.CONV.X', ['LMK.LIFE.CONV', 'LMK.LIFE', 'LMK'], set)).toBe('inherited')
    expect(typeSensitivity('LMK', [], set)).toBe('off')
    expect(typeSensitivity('LMK.EDU', ['LMK'], set)).toBe('off')
  })
  it('自己與上層都設了：算自己（可以取消，取消後仍跟著上層）', () => {
    expect(typeSensitivity('LMK.LIFE', ['LMK'], new Set(['LMK', 'LMK.LIFE']))).toBe('self')
  })
  it('API：設定與影響筆數的網址、方法、內容', async () => {
    const r = recorder(200, { types: [], layers: [], attrs: [], features: 0 })
    const api = createAdminApi(r.f)
    await api.setSensitive('type', 'LMK.LIFE', true)
    await api.setSensitive('attr', 12, false)
    await api.sensitiveImpact('layer', 'water_line')
    expect(r.calls.map((c) => [c.init.method ?? 'GET', c.url, c.init.body ?? null])).toEqual([
      ['PUT', '/api/admin/sensitive/type/LMK.LIFE', '{"on":true}'],
      ['PUT', '/api/admin/sensitive/attr/12', '{"on":false}'],
      ['GET', '/api/admin/sensitive/impact?kind=layer&code=water_line', null],
    ])
  })
})

describe('attrFieldTree（受限欄位的樹狀清單，使用者 2026-11-26）', () => {
  const F = (id: number, code: string, name: string, typeCode: string) => ({ id, code, name, typeCode, state: 'active' as const })
  const fields = [F(1, 'structure', '結構', 'STR.BLD'), F(2, 'floors_above', '地上樓層', 'STR.BLD'), F(3, 'hours', '營業時間', 'LMK.LIFE'), F(4, 'brand', '品牌', 'LMK.LIFE.CONV')]
  // 樹的順序故意不照代碼排（STR 在 LMK 前面）：清單要照樹，不是照欄位或代碼
  const ORDER = ['STR', 'STR.BLD', 'LMK', 'LMK.GOV', 'LMK.LIFE', 'LMK.LIFE.CONV']
  const NAMES: Record<string, string> = { STR: '建物', 'STR.BLD': '一般建物', LMK: '地標', 'LMK.GOV': '政府機關', 'LMK.LIFE': '生活機能', 'LMK.LIFE.CONV': '便利商店' }
  const PARENT: Record<string, string> = { 'STR.BLD': 'STR', 'LMK.GOV': 'LMK', 'LMK.LIFE': 'LMK', 'LMK.LIFE.CONV': 'LMK.LIFE' }
  const ancestors = (c: string) => { const out: string[] = []; for (let p = PARENT[c]; p; p = PARENT[p]) out.push(p); return out }
  const subtree = (c: string) => new Set(ORDER.filter((x) => x === c || ancestors(x).includes(c)))
  const type = { name: (c: string) => NAMES[c] ?? c, ancestors, subtree, ordered: ORDER, depth: (c: string) => ancestors(c).length }
  const show = (q: string) => attrFieldTree(fields, q, type).map((r) => (r.kind === 'type' ? `${'  '.repeat(r.depth)}${r.code}${r.owns ? '' : '?'}` : `${'  '.repeat(r.depth)}#${r.field.id}`))
  it('沒打字：全部有欄位的分類（照樹的順序）與它們的欄位；沒有欄位的上層只當標題，沒有欄位的分支不列', () => {
    expect(show('')).toEqual(['STR?', '  STR.BLD', '    #1', '    #2', 'LMK?', '  LMK.LIFE', '    #3', '    LMK.LIFE.CONV', '      #4'])
  })
  it('欄位名稱或代碼：所屬分類的全部欄位（還要勾同一個分類的其他欄位），連同上層', () => {
    expect(show('樓層')).toEqual(['STR?', '  STR.BLD', '    #1', '    #2'])
    expect(show('BRAND')).toEqual(['LMK?', '  LMK.LIFE?', '    LMK.LIFE.CONV', '      #4'])
  })
  it('分類名稱：那個分類、上層（細類沿用的）、細類裡有欄位的，連同全部欄位', () => {
    expect(show('便利商店')).toEqual(['LMK?', '  LMK.LIFE', '    #3', '    LMK.LIFE.CONV', '      #4'])
    expect(show('生活機能')).toEqual(['LMK?', '  LMK.LIFE', '    #3', '    LMK.LIFE.CONV', '      #4'])
    expect(show('政府')).toEqual([])
  })
  it('找不到：空的', () => {
    expect(show('zzz')).toEqual([])
  })
})

describe('邀請連結（0124）', () => {
  const base = { id: 1, note: null, groups: [1], createdBy: 'a', createdAt: '2026-11-29T00:00:00Z', expiresAt: '2026-12-06T00:00:00Z',
    usedAt: null, usedBy: null, revokedAt: null, revokedBy: null }
  const now = Date.parse('2026-11-30T00:00:00Z')
  it('狀態：用過、作廢優先於到期；沒到期的可以用', () => {
    expect(inviteState(base, now)).toBe('usable')
    expect(inviteState(base, Date.parse('2026-12-06T00:00:01Z'))).toBe('expired')
    expect(inviteState({ ...base, usedAt: '2026-11-29T01:00:00Z', usedBy: 'x' }, Date.parse('2026-12-07T00:00:00Z'))).toBe('used')
    expect(inviteState({ ...base, revokedAt: '2026-11-29T01:00:00Z', revokedBy: 'a' }, now)).toBe('revoked')
  })
  it('連結：權杖放在 # 後面', () => {
    expect(inviteUrl('https://map.example', 'tok')).toBe('https://map.example/#invite=tok')
  })
})
