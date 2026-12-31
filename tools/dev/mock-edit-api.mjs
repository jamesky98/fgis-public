// 編輯頁的假後端（只在本機驗畫面與互動用，不驗規則）：/api/edit/*、/api/auth/me 回假資料，其餘轉給 NAS 的 nginx（圖磚、樣式）。
// 編輯的規則在資料庫觸發器（migration 0017），要驗規則請在 NAS 跑冒煙測試；這裡只模擬「版本號不符回 409」等回應形狀。
// 用法：.claude/launch.json 的 edit-mock-api（監聽 8099）＋ frontend-edit-mock（Vite 5174，/api、/tiles 轉到 8099），
// 開 http://localhost:5174/edit/。GET /__log 看前端送出的請求。
import http from 'node:http'
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'

const NAS = process.argv[2] || 'http://127.0.0.1:8088'   // 轉送目標（NAS 的 nginx）由第一個參數指定（.claude/launch.json）
const PORT = 8099
let maxShapes = 5000
const log = []

const sq = (lon, lat, d = 0.0002) => ({
  type: 'Polygon',
  coordinates: [[[lon - d, lat - d], [lon + d, lat - d], [lon + d, lat + d], [lon - d, lat + d], [lon - d, lat - d]]],
})
// 建物的分類（0080 起在 edit.options().layerTypes，編輯圖層 building；房屋型態的選單 houseTypes 拿掉，編輯只用分類樹）
const BUILDING_TYPES = [
  ['STR', '人工構造物', null], ['STR.BLD', '建物', 'STR'], ['STR.BLD.SINGLE', '獨戶', 'STR.BLD'], ['STR.BLD.DUPLEX', '雙併', 'STR.BLD'],
  ['STR.BLD.ROWHOUSE', '連棟式透天厝', 'STR.BLD'], ['STR.BLD.ROWAPT', '連棟式公寓', 'STR.BLD'], ['STR.BLD.APT', '獨棟式公寓', 'STR.BLD'],
  ['STR.BLD.HIGHRISE', '大廈（六樓以上）', 'STR.BLD'], ['STR.BLD.SHED', '棚架', 'STR.BLD'],
]
const db = {}
// 通用編輯（全面整合 U2，0074、0075）：新圖層「界線」（boundary；NAS 上 e1 實測時建的，BND 指給它）。
// gfeat＝每筆的屬性；gshape＝形狀（id 是形狀的 id、version 是形狀的版本號）。9801、9802 兩個村里面共右邊／左邊那條邊；
// 9803 是一條未定界的線（同一個圖層的線、面之間連動）
const multi = (g) => (g.type === 'Polygon' ? { type: 'MultiPolygon', coordinates: [g.coordinates] } : g.type === 'LineString' ? { type: 'MultiLineString', coordinates: [g.coordinates] } : g)
db.gfeat = new Map([
  [9801, { id: 9801, name: '冒煙甲里', shortName: null, typeCode: 'BND.9250000', extraTypes: [], mainCode: 'BND', status: 'active', noGeom: false,
    existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, generic: true, nMembers: 0, endStatus: 'demolished',
    version: 2, updatedAt: '2026-11-03T00:00:00Z', updatedBy: 'import' }],
  [9802, { id: 9802, name: '冒煙乙里', shortName: null, typeCode: 'BND.9250000', extraTypes: [], mainCode: 'BND', status: 'active', noGeom: false,
    existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, generic: true, nMembers: 0, endStatus: 'demolished',
    version: 1, updatedAt: '2026-11-03T00:00:00Z', updatedBy: 'import' }],
  [9803, { id: 9803, name: '冒煙未定界', shortName: null, typeCode: 'BND.9250000', extraTypes: [], mainCode: 'BND', status: 'active', noGeom: false,
    existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, generic: true, nMembers: 0, endStatus: 'demolished',
    version: 1, updatedAt: '2026-11-03T00:00:00Z', updatedBy: 'import' }],
])
// 建物（0080 起走通用編輯，編輯圖層 building）。9103 與 9102 並排：左邊兩個角與 9102 的右邊共點（其中一個差 0.1 mm，模擬匯入資料的微小落差）；
// 9104 在 9103 下方、共用上邊：右上角離 9103 的右下角 1.02 cm，旁邊還有一個連點兩次留下的重複點（試作分析紀錄 A09 的實例）
for (const [id, name, typeCode, version] of [[9101, '冒煙大樓', 'STR.BLD.HIGHRISE', 5], [9103, '冒煙相鄰大樓', 'STR.BLD', 7],
  [9104, '冒煙重複點大樓', 'STR.BLD', 1], [9102, null, 'STR.BLD', 2]]) {
  db.gfeat.set(id, { id, name, shortName: null, typeCode, extraTypes: [], mainCode: 'STR', status: 'active', noGeom: false,
    existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, generic: true, nMembers: 0, endStatus: 'demolished',
    version, updatedAt: '2026-10-09T00:00:00Z', updatedBy: 'import' })
}
db.gshape = new Map([
  [9901, { id: 9901, featureId: 9101, role: 'footprint', asShape: false, version: 1, sourceCode: 'B01', methodCode: '6', geom: multi(sq(120.6872, 24.1376)) }],
  [9903, { id: 9903, featureId: 9103, role: 'footprint', asShape: false, version: 1, sourceCode: 'B01', methodCode: '6',
    geom: multi({ type: 'Polygon', coordinates: [[[120.6864, 24.1364], [120.6868, 24.1364], [120.6868, 24.1368], [120.686400001, 24.1368], [120.6864, 24.1364]]] }) }],
  [9904, { id: 9904, featureId: 9104, role: 'footprint', asShape: false, version: 1, sourceCode: 'B01', methodCode: '6',
    geom: multi({ type: 'Polygon', coordinates: [[[120.6864, 24.1360], [120.6868, 24.1360], [120.6868001, 24.1364], [120.68680005, 24.13640003], [120.6864, 24.1364], [120.6864, 24.1360]]] }) }],
  [9902, { id: 9902, featureId: 9102, role: 'footprint', asShape: false, version: 1, sourceCode: 'B01', methodCode: '6', geom: multi(sq(120.6862, 24.1366)) }],
  [9811, { id: 9811, featureId: 9801, role: 'surface', asShape: false, version: 1, sourceCode: 'D05', methodCode: '6',
    geom: { type: 'MultiPolygon', coordinates: [[[[120.6900, 24.1360], [120.6910, 24.1360], [120.6910, 24.1370], [120.6900, 24.1370], [120.6900, 24.1360]]]] } }],
  [9812, { id: 9812, featureId: 9802, role: 'surface', asShape: false, version: 3, sourceCode: 'D05', methodCode: '6',
    geom: { type: 'MultiPolygon', coordinates: [[[[120.6910, 24.1360], [120.6920, 24.1360], [120.6920, 24.1370], [120.6910, 24.1370], [120.6910, 24.1360]]]] } }],
  [9813, { id: 9813, featureId: 9803, role: 'centerline', asShape: false, version: 1, sourceCode: null, methodCode: 'manual_digitize',
    geom: { type: 'MultiLineString', coordinates: [[[120.6910, 24.1370], [120.6910, 24.1376]]] } }],
  // U3：接在 9813 端點上的另一條線（接合）、一個分開的面（併成多塊）
  [9814, { id: 9814, featureId: 9804, role: 'centerline', asShape: false, version: 1, sourceCode: null, methodCode: 'manual_digitize',
    geom: { type: 'MultiLineString', coordinates: [[[120.6910, 24.1376], [120.6916, 24.1380]]] } }],
  [9815, { id: 9815, featureId: 9805, role: 'surface', asShape: false, version: 1, sourceCode: 'D05', methodCode: '6',
    geom: { type: 'MultiPolygon', coordinates: [[[[120.6930, 24.1360], [120.6936, 24.1360], [120.6936, 24.1366], [120.6930, 24.1366], [120.6930, 24.1360]]]] } }],
])
for (const [id, name] of [[9804, '冒煙未定界二'], [9805, '冒煙飛地']]) {
  db.gfeat.set(id, { ...db.gfeat.get(9803), id, name, version: 1 })
}
// 地標（0083 起走通用編輯；主點在 landmark_point、區塊在 landmark_area）。9001 冒煙門市自動配對坐落於冒煙大樓（待確認）；
// 9002 冒煙市集、9005 冒煙公園有區塊（公園的區塊與市集的共右邊那條邊）；9004 冒煙市集停車場的區塊與市集的形狀相同
// （資料庫裡是共用同一個區塊面；假後端分成兩個形狀，只模擬回應形狀）
for (const [id, name, typeCode, version, lon, lat, locatedIn, locatedReview, extra] of [
  [9001, '冒煙門市', 'LMK.LIFE.CONV', 3, 120.6872, 24.1376, 9101, 'auto', []],
  [9003, '冒煙市集 A 區', 'LMK.LIFE.MARKET', 1, 120.6882, 24.1369, null, null, []],
  [9002, '冒煙市集', 'LMK.LIFE.MARKET', 1, 120.6880, 24.1370, null, null, ['LMK.LIFE.FOOD']],
  [9004, '冒煙市集停車場', 'LMK.LIFE.MARKET', 2, 120.6884, 24.1372, null, null, []],
  [9005, '冒煙公園', 'LMK.LIFE.MARKET', 4, 120.6893, 24.1370, null, null, []]]) {
  db.gfeat.set(id, { id, name, shortName: null, typeCode, extraTypes: extra, mainCode: 'LMK', status: 'active', noGeom: false,
    existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, generic: true, nMembers: 0, endStatus: 'inactive',
    locatedIn, locatedReview, version, updatedAt: '2026-10-09T00:00:00Z', updatedBy: 'import' })
  db.gshape.set(8000 + id, { id: 8000 + id, featureId: id, role: 'anchor', asShape: false, version: 1, sourceCode: 'L01', methodCode: 'osm', geom: { type: 'Point', coordinates: [lon, lat] } })
}
const MARKET = [[[[120.6874, 24.1366], [120.6888, 24.1366], [120.6888, 24.1376], [120.6874, 24.1376], [120.6874, 24.1366]]]]
for (const [id, featureId, coordinates] of [[9502, 9002, MARKET], [9504, 9004, MARKET],
  [9505, 9005, [[[[120.6888, 24.1366], [120.6898, 24.1366], [120.6898, 24.1376], [120.6888, 24.1376], [120.6888, 24.1366]]]]]]) {
  db.gshape.set(id, { id, featureId, role: 'site', asShape: false, version: 1, sourceCode: 'L02', methodCode: '6', geom: { type: 'MultiPolygon', coordinates } })
}
// 水系（0047；0077 起走通用編輯，編輯圖層 water）。9201 冒煙溪：2 段的線（第 1 段中間有頂點 120.6880, 24.1380）＋一個河道面；
// 9202 冒煙支流：線的端點接在 9201 的那個頂點上；9203 冒煙池：只有面，與冒煙溪的河道面共右邊那條邊（合併面）。
// shapeZoom*：換成面的級別（0052）——有面也有中心線的才有自動值（數字只模擬形狀，規則在資料庫）
for (const [id, name, typeCode, version, auto, width] of [
  [9201, '冒煙溪', 'WTR.9510100', 3, 16, 20.3], [9202, '冒煙支流', 'WTR.9510100', 1, null, null], [9203, '冒煙池', 'WTR.9520200', 2, null, null]]) {
  db.gfeat.set(id, { id, name, shortName: null, typeCode, extraTypes: [], mainCode: 'WTR', status: 'active', noGeom: false,
    existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, shapeZoomAuto: auto, shapeWidthM: width,
    generic: true, nMembers: 0, endStatus: 'demolished', version, updatedAt: '2026-10-09T00:00:00Z', updatedBy: 'import' })
}
for (const g of [
  { id: 9601, featureId: 9201, role: 'centerline', version: 2, sourceCode: 'H03', methodCode: 'osm',
    geom: { type: 'MultiLineString', coordinates: [[[120.6866, 24.1381], [120.6880, 24.1380], [120.6890, 24.1380]], [[120.6890, 24.1380], [120.6898, 24.1384]]] } },
  { id: 9602, featureId: 9201, role: 'surface', version: 1, sourceCode: 'H01', methodCode: '6',
    geom: { type: 'MultiPolygon', coordinates: [[[[120.6868, 24.13795], [120.6888, 24.13795], [120.6888, 24.13815], [120.6868, 24.13815], [120.6868, 24.13795]]]] } },
  { id: 9603, featureId: 9202, role: 'centerline', version: 1, sourceCode: 'H03', methodCode: 'osm',
    geom: { type: 'MultiLineString', coordinates: [[[120.6880, 24.1392], [120.6880, 24.1380]]] } },
  { id: 9604, featureId: 9203, role: 'surface', version: 1, sourceCode: 'H01', methodCode: '6',
    geom: { type: 'MultiPolygon', coordinates: [[[[120.6888, 24.13795], [120.6894, 24.13795], [120.6894, 24.13815], [120.6888, 24.13815], [120.6888, 24.13795]]]] } },
]) db.gshape.set(g.id, { ...g, asShape: false })
// 交通（0085 起走通用編輯，編輯圖層 transport）。9311 冒煙路：一條中心線＋一塊道路面（推出的面，同 NAS 的 derived_width）；東端伸進冒煙甲里（點選順序：道路面先於界線的面，2026-11-10）；
// 9312 冒煙巷：只有中心線、標成單線（單線勾選，23-3）
// 9313 冒煙南北路（0088 切路口）：南北向，和冒煙路在 (120.6882, 24.1362) 十字交會
for (const [id, name, typeCode] of [[9311, '冒煙路', 'TRN.9420600.LV2'], [9312, '冒煙巷', 'TRN.9420600.LV4'], [9313, '冒煙南北路', 'TRN.9420600.LV3']]) {
  db.gfeat.set(id, { id, name, shortName: null, typeCode, extraTypes: [], mainCode: 'TRN', status: 'active', noGeom: false,
    existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, shapeZoomAuto: null, shapeWidthM: null,
    generic: true, nMembers: 0, endStatus: 'demolished', version: 1, updatedAt: '2026-10-09T00:00:00Z', updatedBy: 'import' })
}
for (const g of [
  { id: 7701, featureId: 9311, role: 'centerline', asShape: false, sourceCode: 'T01', methodCode: 'tc_road',
    geom: { type: 'MultiLineString', coordinates: [[[120.6858, 24.1360], [120.6906, 24.1364]]] } },
  { id: 7702, featureId: 9311, role: 'surface', asShape: false, sourceCode: 'T01', methodCode: 'derived_width',
    geom: { type: 'MultiPolygon', coordinates: [[[[120.6858, 24.13594], [120.6906, 24.13634], [120.6906, 24.13646], [120.6858, 24.13606], [120.6858, 24.13594]]]] } },
  { id: 7703, featureId: 9312, role: 'centerline', asShape: true, sourceCode: 'T01', methodCode: 'tc_road',
    // C 形的彎路（「顯示對象」0086：外接範圍中心在路外，移到的點要在路上）
    geom: { type: 'MultiLineString', coordinates: [[[120.6880, 24.1360], [120.6880, 24.1350], [120.6900, 24.1350], [120.6900, 24.1360]]] } },
  { id: 7704, featureId: 9313, role: 'centerline', asShape: false, sourceCode: 'T01', methodCode: 'tc_road',
    geom: { type: 'MultiLineString', coordinates: [[[120.6882, 24.1355], [120.6882, 24.1370]]] } },
  { id: 7705, featureId: 9313, role: 'surface', asShape: false, sourceCode: 'T01', methodCode: 'derived_width',
    geom: { type: 'MultiPolygon', coordinates: [[[[120.68813, 24.1355], [120.68827, 24.1355], [120.68827, 24.1370], [120.68813, 24.1370], [120.68813, 24.1355]]]] } },
]) db.gshape.set(g.id, { ...g, version: 1 })
// 共用的路口面（0087、0088）：形狀屬於路口（畫它的那筆），道路另外連結（drawn＝false）。只模擬回應形狀，規則在資料庫，冒煙測試第 244、245 項
const jlinks = []   // { geomId, featureId }
const JX = { at: [120.6882, 24.1362], face: { type: 'MultiPolygon', coordinates: [[[[120.68813, 24.13612], [120.68827, 24.13613], [120.68827, 24.13626], [120.68813, 24.13625], [120.68813, 24.13612]]]] } }
const nameOf = (id) => db.gfeat.get(id)?.name ?? null
/** 共用這個形狀的其他圖徵（不含 self）；drawn＝畫它的那筆；沒有共用回 null */
function sharersOf(geomId, self) {
  const g = db.gshape.get(geomId)
  const all = [{ id: g.featureId, drawn: true }, ...jlinks.filter((l) => l.geomId === geomId).map((l) => ({ id: l.featureId, drawn: false }))]
  const out = all.filter((x) => x.id !== self).map((x) => ({ id: x.id, name: nameOf(x.id), drawn: x.drawn }))
  return out.length ? out : null
}
const isShared = (geomId) => jlinks.some((l) => l.geomId === geomId)
/** 編輯用的圖層（core.shape_layer）：水系是 water、交通是 transport、建物是 building、地標的區塊與建物面是 landmark_area、其他角色 landmark_point，其他是界線 */
const layerOf = (f, role) => (f.mainCode === 'WTR' ? 'water' : f.mainCode === 'TRN' ? 'transport' : f.mainCode === 'STR' ? 'building'
  : f.mainCode === 'LMK' ? (role === 'site' || role === 'footprint' ? 'landmark_area' : 'landmark_point') : 'boundary')
/** 地標（坐落於、關係樹用）：gfeat 裡主要分類是 LMK、有形狀的 */
const landmarks = () => [...db.gfeat.values()].filter((f) => f.mainCode === 'LMK' && !f.noGeom)
/** 後台設定成連動的圖層（0079；0083 起預設多建物↔地標範圍）；同一個圖層一律連動 */
const LAYER_LINKS = [['building', 'landmark_area'], ['building', 'water']]
const layerLinked = (a, b) => a === b || LAYER_LINKS.some(([x, y]) => (x === a && y === b) || (x === b && y === a))
/** 建物（關係樹、坐落於等既有的程式用）：gfeat 裡主要分類是 STR 的 */
db.building = { get: (id) => (db.gfeat.get(id)?.mainCode === 'STR' ? db.gfeat.get(id) : undefined), has: (id) => db.gfeat.get(id)?.mainCode === 'STR' }
/**
 * 被合併那筆：形狀搬到保留那筆、改為已合併（0076 的 merge_into；新圖層不限個數，都搬過去）；坐落於它的地標改坐落於保留那筆。
 * 回傳搬過來的坐落於筆數
 */
function mergeGeneric(keep, drop) {
  for (const g of db.gshape.values()) if (g.featureId === drop) g.featureId = keep
  let moved = 0
  for (const l of landmarks()) if (l.locatedIn === drop) { l.locatedIn = keep; moved++ }
  history.push({ from: drop, to: keep, rel: 'merged_into' })
  Object.assign(db.gfeat.get(drop), { status: 'merged', version: db.gfeat.get(drop).version + 1 })
  db.gfeat.get(keep).version++
  return moved
}
/** 一起改的相鄰形狀（通用編輯；共端點、或吸附到邊上加的頂點）：先全部比對版本號，再一起寫。回傳錯誤訊息或 null */
function applyGenericLinked(linked = []) {
  for (const l of linked) {
    const x = db.gshape.get(l.id)
    if (!x || x.featureId !== l.featureId) return '找不到一起修改的相鄰形狀（可能已拿掉，或圖徵已被合併）'
    if (x.version !== l.baseVersion) return `這個形狀已被其他人修改（相鄰形狀 #${l.id}），請重新載入後再編輯`
  }
  for (const l of linked) Object.assign(db.gshape.get(l.id), { geom: multi(l.geometry), version: db.gshape.get(l.id).version + 1 })
  return null
}
/** 新的一筆：複製屬性（edit.clone_feature） */
function cloneGeneric(id) {
  const n = ++nextGeneric
  db.gfeat.set(n, { ...db.gfeat.get(id), id: n, version: 1 })
  return n
}
const ROLE_DIM = { anchor: 'point', entrance: 'point', centerline: 'line', surface: 'area', site: 'area', footprint: 'area' }
const ROLE_NAME = { anchor: '主點', centerline: '中心線（道路、鐵路、河川）', surface: '面（道路面、河道面、水域）', site: '區塊範圍', footprint: '建物面' }
function gshapeRow(g) {
  const f = db.gfeat.get(g.featureId)
  return { ...g, ownType: null, typeCode: f.typeCode, layer: layerOf(f, g.role), dim: ROLE_DIM[g.role], parts: g.geom.type.startsWith('Multi') ? g.geom.coordinates.length : 1,
    name: f.name, status: f.status, sharedBy: null, featureVersion: f.version, updatedAt: '2026-11-03T00:00:00Z', updatedBy: 'import',
    drawn: true, sharedWith: sharersOf(g.id, g.featureId)?.map(({ id, name }) => ({ id, name })) ?? null,
    sharedBy: sharersOf(g.id, g.featureId)?.map((x) => x.name ?? `#${x.id}`).join('、') ?? null }
}
/** 道路底下的共用路口面（drawn＝false）：edit.shape 的另一列 */
function linkRow(l) {
  const g = db.gshape.get(l.geomId)
  const f = db.gfeat.get(l.featureId)
  return { ...gshapeRow(g), featureId: l.featureId, typeCode: f.typeCode, layer: layerOf(f, g.role), name: f.name, status: f.status, featureVersion: f.version,
    drawn: false, sharedWith: sharersOf(g.id, l.featureId).map(({ id, name }) => ({ id, name })) }
}
const gfeatRow = (f) => ({ ...f, nShapes: [...db.gshape.values()].filter((g) => g.featureId === f.id).length, nMembers: activeMembers(f.id).length, geom: null })
const conflict = (res, what, cur, base) => send(res, 409, { message: `${what}已被其他人修改（目前版本 ${cur}，你編輯的是版本 ${base}），請重新載入後再編輯` })
let nextGeneric = 9850
let nextGeom = 9700
/** 整批匯入的批次（0135） */
const importBatches = new Map()
/** 0136：匯入過的外部識別碼（種類|識別碼 → 圖徵）：再匯入時算更新 */
const importedExt = new Map()
// 沒有幾何的圖徵（0070、0071；0078 起走通用編輯，在 gfeat 裡 noGeom＝true）：9301 冒煙大道，冒煙門市（9001）歸屬於它
db.gfeat.set(9301, { id: 9301, name: '冒煙大道', shortName: null, typeCode: 'LMK.LIFE.DEPT', extraTypes: [], mainCode: 'LMK', status: 'active', noGeom: true,
  existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, generic: true, nMembers: 0, endStatus: 'inactive',
  version: 2, updatedAt: '2026-11-02T00:00:00Z', updatedBy: 'mock.editor' })
/** 沒有幾何的（關係樹、編號定位等既有的程式用）：gfeat 裡 noGeom 的那幾筆 */
db.bare = { get: (id) => (db.gfeat.get(id)?.noGeom ? db.gfeat.get(id) : undefined), has: (id) => !!db.gfeat.get(id)?.noGeom }
// Group（0058）：子圖徵 → 父圖徵（冒煙市集 A 區歸在冒煙市集底下；設施分區 0058 停用）
const groups = [{ child: 9003, parent: 9002 }, { child: 9001, parent: 9301 }]
/** 使用中的 Group 子圖徵幾筆（edit.feature 的 n_members；只模擬回應形狀，規則在資料庫，冒煙測試第 231 項） */
const activeMembers = (id) => groups.filter((g) => g.parent === id && relItem(g.child)?.status === 'active')
// 歷史關係（0061 的關係樹）：{ from, to, rel, validFrom, validTo }
const history = []
const STATUS_NAME = { active: '使用中', inactive: '停用／歇業', demolished: '已消失', planned: '規劃', duplicate: '重複', merged: '已合併' }
/** 關係樹的一個對象（只模擬回應形狀；規則在資料庫 edit.feature_relations，冒煙測試第 213 項） */
function relItem(id) {
  const gf = db.gfeat.get(id)
  const lm = gf?.mainCode === 'LMK' && !gf.noGeom ? gf : undefined
  const bd = db.building.get(id)
  const wt = gf?.mainCode === 'WTR' ? gf : undefined
  const tr = gf?.mainCode === 'TRN' ? gf : undefined
  const x = gf
  if (!x) return null
  return { id, name: x.name, status: x.status, statusName: STATUS_NAME[x.status] ?? x.status, version: x.version, typeCode: x.typeCode, typeName: x.typeCode,
    kind: lm ? 'landmark' : bd ? 'building' : wt ? 'water' : tr ? 'transport' : 'other' }
}
/** 結束一筆 Group（記進歷史，0062：關係樹的歷史列出結束的 Group） */
function endGroup(i) {
  const [g] = groups.splice(i, 1)
  history.push({ from: g.child, to: g.parent, rel: 'grouped_in', validTo: '2026-10-29' })
}
/** 地標歇業：底下建物的 Group 結束（0062；規則在資料庫的觸發器 t50_end_building_groups，冒煙測試第 218 項） */
function endBuildingGroups(id) {
  for (let i = groups.length - 1; i >= 0; i--) if (groups[i].parent === id && db.building.has(groups[i].child)) endGroup(i)
}
/** 一筆圖徵的形狀（0063，edit.feature_shapes 的回應形狀；面積、長度用經緯度粗估，規則在資料庫，冒煙測試第 219 項） */
function shapesOf(id) {
  const gf = db.gfeat.get(id)
  if (!gf) return null
  const pts = (g) => JSON.stringify(g.coordinates).match(/-?[\d.]+,-?[\d.]+/g).map((x) => x.split(',').map(Number))
  const bbox = (g) => { const c = pts(g); const xs = c.map((p) => p[0]); const ys = c.map((p) => p[1]); return [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)] }
  const area = (g) => { const [x0, y0, x1, y1] = bbox(g); return Math.round((x1 - x0) * 101700 * (y1 - y0) * 110700) }
  const len = (g) => { let n = 0; for (const l of g.type === 'LineString' ? [g.coordinates] : g.coordinates) for (let i = 1; i < l.length; i++) n += Math.hypot((l[i][0] - l[i - 1][0]) * 101700, (l[i][1] - l[i - 1][1]) * 110700); return Math.round(n) }
  const parts = (g) => (g.type.startsWith('Multi') ? g.coordinates.length : 1)
  // 0086：「顯示對象」的點。線取最長一段沿線長度的中點；面粗估成外環頂點的平均（凸的面在面裡；規則在資料庫，冒煙測試第 243 項）
  const at = (g, kind) => {
    if (kind === 'ln') {
      const lines = g.type === 'LineString' ? [g.coordinates] : g.coordinates
      const l = lines.reduce((a, b) => (len({ type: 'LineString', coordinates: b }) > len({ type: 'LineString', coordinates: a }) ? b : a))
      let half = len({ type: 'LineString', coordinates: l }) / 2
      for (let i = 1; i < l.length; i++) {
        const d = Math.hypot((l[i][0] - l[i - 1][0]) * 101700, (l[i][1] - l[i - 1][1]) * 110700)
        if (d >= half) { const t = half / d; return [l[i - 1][0] + t * (l[i][0] - l[i - 1][0]), l[i - 1][1] + t * (l[i][1] - l[i - 1][1])] }
        half -= d
      }
      return l[l.length - 1]
    }
    const c = pts(g)
    return [c.reduce((a, p) => a + p[0], 0) / c.length, c.reduce((a, p) => a + p[1], 0) / c.length]
  }
  const one = (geomId, role, roleName, typeCode, g, extra = {}) => {
    const kind = g.type.includes('Point') ? 'pt' : g.type.includes('Line') ? 'ln' : 'ar'
    return { geomId, role, roleName, asShape: false, typeCode, ownType: false, kind, parts: parts(g), size: kind === 'ar' ? area(g) : kind === 'ln' ? len(g) : null, bbox: bbox(g), at: at(g, kind), ...extra }
  }
  // 0088：drawn、sharedWith（道路底下的路口面 drawn＝false）
  return [...db.gshape.values()].filter((g) => g.featureId === id || jlinks.some((l) => l.geomId === g.id && l.featureId === id))
    .map((g) => one(g.id, g.role, ROLE_NAME[g.role] ?? g.role, g.featureId === id ? gf.typeCode : db.gfeat.get(g.featureId).typeCode, g.geom,
      { asShape: !!g.asShape, drawn: g.featureId === id, sharedWith: sharersOf(g.id, id) }))
}
function relationsOf(id) {
  const self = relItem(id)
  if (!self) return null
  const lm = db.gfeat.get(id)
  const today = '2026-10-29'
  return {
    self,
    locatedIn: lm?.mainCode === 'LMK' && lm.locatedIn ? [{ ...relItem(lm.locatedIn), relType: 'located_in', dir: 'out', review: lm.locatedReview }] : [],
    occupants: landmarks().filter((x) => x.locatedIn === id && x.status === 'active')
      .map((x) => ({ ...relItem(x.id), relType: 'located_in', dir: 'in' })),
    parents: groups.filter((g) => g.child === id).map((g) => ({ ...relItem(g.parent), relId: g.parent, relType: 'grouped_in', dir: 'out' })),
    children: groups.filter((g) => g.parent === id).map((g) => ({ ...relItem(g.child), relId: g.child, relType: 'grouped_in', dir: 'in' })),
    history: history.filter((h) => h.from === id || h.to === id).map((h, i) => ({ ...relItem(h.from === id ? h.to : h.from), relId: 9900 + i,
      relType: h.rel, dir: h.from === id ? 'out' : 'in', validFrom: h.validFrom ?? today, validTo: h.validTo ?? null })),
  }
}
// 分類屬性的假定義（0043 core.path_attr_defs 的形狀）：上層「生活機能」兩個欄位、便利商店兩個、市場一個
const TYPE_NAMES = { LMK: '地標', 'LMK.LIFE': '生活機能設施及機構', 'LMK.LIFE.CONV': '便利商店', 'LMK.LIFE.MARKET': '市場', 'LMK.LIFE.FOOD': '餐飲', STR: '人工構造物', 'STR.BLD': '建物', 'STR.BLD.SHED': '棚架' }
const def = (id, ownerCode, code, name, dataType, extra = {}) => ({
  id, ownerCode, ownerName: TYPE_NAMES[ownerCode], code, name, dataType, codeList: null, required: false, unit: null,
  minValue: null, maxValue: null, maxLength: null, note: null, items: null, ...extra,
})
const ATTR_DEFS = [
  def(1, 'LMK.LIFE', 'floor_area', '樓地板面積', 'number', { unit: 'm²', minValue: 0, maxValue: 100000, required: true }),
  def(2, 'LMK.LIFE', 'opened', '開幕日', 'date'),
  def(3, 'LMK.LIFE.CONV', 'brand', '品牌', 'code', { codeList: 'conv_brand', items: [{ code: '7-11', name: '統一超商' }, { code: 'FAMI', name: '全家' }, { code: 'HILIFE', name: '萊爾富' }] }),
  def(4, 'LMK.LIFE.CONV', 'all_day', '24 小時營業', 'bool'),
  def(5, 'LMK.LIFE.MARKET', 'stalls', '攤位數', 'integer', { minValue: 0 }),
  // 0044：建物的結構、地上樓層（臺中市建物資料 B1C、B1D）
  def(6, 'STR.BLD', 'structure', '結構', 'code', { codeList: 'building_structure', items: [
    { code: '1', name: '木造' }, { code: '2', name: '磚造' }, { code: '3', name: '鐵架搭建' }, { code: '4', name: 'R.C.（及鋼骨）' }, { code: '5', name: '其他' }] }),
  def(7, 'STR.BLD', 'floors_above', '地上樓層', 'integer', { unit: '層', minValue: 0, maxValue: 200 }),
]
const attrValues = new Map([[9001, { 'LMK.LIFE.CONV': { 1: 85.5, 3: '7-11', 4: true } }], [9101, { 'STR.BLD': { 6: '4', 7: 12 } }]])
const pathOf = (t) => t.split('.').map((_, i, a) => a.slice(0, i + 1).join('.'))
function classAttrs(typeCode, isPrimary, values) {
  const path = pathOf(typeCode)
  const fields = ATTR_DEFS.filter((d) => path.includes(d.ownerCode)).map((d) => ({
    ...d, value: values[d.id] ?? null, label: d.dataType === 'code' ? d.items.find((i) => i.code === values[d.id])?.name ?? null : null,
  }))
  return { typeCode, typeName: TYPE_NAMES[typeCode] ?? typeCode, isPrimary, path: path.map((c) => TYPE_NAMES[c] ?? c), fields }
}
const toFeature = ({ geom, ...p }) => ({ type: 'Feature', id: p.id, geometry: geom, properties: p })
const send = (res, code, body) => {
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' })
  res.end(JSON.stringify(body))
}
/** 定位檔（SHA-256 → 一份）：假後端只有一個使用者 */
const georefStore = new Map()
const readBody = (req) => new Promise((r) => {
  let s = ''
  req.on('data', (c) => (s += c))
  req.on('end', () => r(s ? JSON.parse(s) : {}))
})

// ---- 介面的語言檔（0108；決策紀錄第 40 條「修改」）：只模擬回應形狀，語言放在記憶體。繁中、英文由專案的 YAML 建立初始內容（同後端依索引目錄）。
// 檢核同後端 backend/src/i18n/i18n.ts 的 checkLanguage（規則以後端為準，後端單元測試驗）；GET /__role?r=admin 換假的登入者身分（後台要管理者）
const requireFrontend = createRequire(new URL('../../frontend/package.json', import.meta.url))
const YAML = requireFrontend('yaml')
const readLocale = (n) => YAML.parse(readFileSync(new URL(`../../frontend/src/locales/${n}.yaml`, import.meta.url), 'utf8'))
const paramsOf = (s) => [...new Set([...s.matchAll(/\{([A-Za-z_][A-Za-z0-9_]*)\}/g)].map((m) => m[1]))].sort()
const CATALOG = (() => {
  const zh = readLocale('zh-TW')
  const en = readLocale('en')
  const keys = {}
  for (const [k, v] of Object.entries(zh)) keys[k] = { params: paramsOf(v.text), zh: v.text, en: en[k]?.text ?? '' }
  return { rev: 'mock', keys }
})()
const langs = new Map()
for (const [code, nameEn, nameNative] of [['zh-TW', 'Chinese (Traditional)', '繁體中文'], ['en', 'English', 'English']]) {
  const messages = {}
  for (const [k, e] of Object.entries(CATALOG.keys)) messages[k] = code === 'en' ? { text: e.en } : { text: e.zh, en: e.en }
  langs.set(code, { code, nameEn, nameNative, messages, fileName: 'catalog.json', uploadedAt: '2026-11-23T01:00:00Z', uploadedBy: null, version: 1, updatedAt: '2026-11-23T01:00:00Z', updatedBy: null })
}
let mockRole = 'editor'
// ---- 帳號與群組（0115）：只模擬回應形狀與幾條看得到的規則（內建群組不能改、刪；只有 admin_r 能用）；
//      真正的規則（不能給出比自己多的權限、至少留一個進階管理者…）在資料庫，冒煙測試第 296～300 項
// 0122 一般編輯拆成四種（temp_edit、temp_export、feat_edit、feat_export）；edit 是算出來的「能進編輯頁」，不能授權
const EDIT_FOUR = ['temp_edit', 'temp_export', 'feat_edit', 'feat_export']
const ALL_PERMS = ['view', 'view_r', ...EDIT_FOUR, 'edit_r', 'review', 'review_r', 'admin', 'admin_r', 'gis', 'gis_r']
const expandPerms = (ps) => {
  const s = new Set(ps)
  for (const p of ps) if (p.endsWith('_r')) s.add(p.slice(0, -2))
  if (s.has('edit_r')) s.add('feat_edit')
  for (const p of [...s]) if (EDIT_FOUR.includes(p) || p === 'review') s.add('edit')   // 0138：審查者也能進編輯頁
  for (const p of [...s]) if ([...EDIT_FOUR, 'review', 'admin', 'gis'].includes(p)) s.add('view')
  for (const p of [...s]) if (['edit_r', 'review_r', 'admin_r', 'gis_r'].includes(p)) s.add('view_r')
  return [...ALL_PERMS, 'edit'].filter((p) => s.has(p))
}
const mockGroups = [
  { id: 1, code: 'viewer', name: '檢視者', nameEn: 'Viewer', note: null, builtin: true, permissions: ['view'] },
  { id: 2, code: 'editor', name: '編輯者', nameEn: 'Editor', note: null, builtin: true, permissions: [...EDIT_FOUR] },
  { id: 3, code: 'admin', name: '管理者', nameEn: 'Administrator', note: null, builtin: true, permissions: [...EDIT_FOUR, 'admin'] },
  { id: 4, code: 'sysadmin', name: '系統管理者', nameEn: 'System administrator', note: null, builtin: true, permissions: [...ALL_PERMS] },
].map((g) => ({ ...g, updatedAt: '2026-11-25T00:00:00Z', updatedBy: null }))
const MOCK_ME = {
  editor: { displayName: '測試編輯者', groups: ['editor'], permissions: expandPerms(EDIT_FOUR) },
  admin: { displayName: '測試管理者', groups: ['sysadmin'], permissions: expandPerms(ALL_PERMS) },
  plainadmin: { displayName: '測試一般管理者', groups: ['admin'], permissions: expandPerms([...EDIT_FOUR, 'admin']) },
  // 0122：只有臨時圖層（?r=tempuser）——系統圖徵唯讀
  tempuser: { displayName: '測試臨時圖層', groups: ['editor'], permissions: expandPerms(['temp_edit', 'temp_export']) },
  // 只有其中一種（?r=tempexp、featexp、featedit）：看按鈕是不是各自照權限出現
  tempexp: { displayName: '測試只匯出臨時', groups: ['editor'], permissions: expandPerms(['temp_export']) },
  featexp: { displayName: '測試只匯出系統', groups: ['editor'], permissions: expandPerms(['feat_export']) },
  featedit: { displayName: '測試只編輯系統', groups: ['editor'], permissions: expandPerms(['feat_edit']) },
  // 0125：還沒填 email（?r=noemail）——登入後要先填
  noemail: { displayName: '測試沒填信箱', groups: ['viewer'], permissions: expandPerms(['view']) },
  // 0142：用 Google 建立的（沒有密碼）
  gnew: { displayName: '測試 Google', groups: ['viewer'], permissions: expandPerms(['view']) },
  // 0138：只有審查（?r=reviewer）——進得了編輯頁、系統圖徵唯讀、看得到待審清單
  reviewer: { displayName: '測試審查者', groups: ['viewer'], permissions: expandPerms(['review']) },
}
const mockUsers = [
  { id: 1, username: 'mock.admin', displayName: '測試管理者', groups: [4], email: 'mock.admin@example.com', emailPending: null },
  { id: 2, username: 'mock.editor', displayName: '測試編輯者', groups: [2], email: null, emailPending: 'mock.editor@example.com' },
  { id: 3, username: 'viewer1', displayName: '檢視者一', groups: [1], email: null, emailPending: null },
].map((x) => ({ ...x, status: 'active', mustChangePassword: false, failedCount: 0, lockedUntil: null, lastLoginAt: null, createdAt: '2026-11-25T00:00:00Z', updatedAt: '2026-11-25T00:00:00Z', updatedBy: null }))
const userOut = (x) => ({ ...x, permissions: expandPerms(x.groups.flatMap((id) => mockGroups.find((g) => g.id === id)?.permissions ?? [])) })
const groupOut = (g) => ({ ...g, members: mockUsers.filter((x) => x.groups.includes(g.id)).length })
// ---- 機敏資料（0117；後台「機敏資料」分頁、編輯頁的逐筆標記）：只模擬回應形狀與權限（分類、圖層、欄位要 admin_r，逐筆要 edit_r）；
//      有效值的規則（細類跟著、圖層依主要分類算）在資料庫，冒煙測試第 302～305 項。分類、圖層、屬性欄位只給這一頁要的幾筆
const mockTypes = [
  ['LMK', null, '地標', 120], ['LMK.LIFE', 'LMK', '生活機能', 80], ['LMK.LIFE.CONV', 'LMK.LIFE', '便利商店', 50], ['LMK.LIFE.MARKET', 'LMK.LIFE', '市場', 30],
  ['LMK.GOV', 'LMK', '政府機關', 40], ['STR', null, '建物', 0], ['STR.BLD', 'STR', '建物', 3000], ['WTR', null, '水系', 0], ['WTR.RIVER', 'WTR', '河川', 693],
].map(([code, parentCode, nameZh, nPrimary]) => ({ code, parentCode, nameZh, nameEn: null, state: 'active', mapHidden: false, hiddenBy: null, sortOrder: null, note: null,
  defaultLink: 'located_in', allowedGeom: [], nPrimary, nSecondary: 0, nMappings: 0, aliases: [], display: [] }))
const mockMapLayers = [['water_area', '水系（面）'], ['landmark_area', '地標範圍與區塊'], ['building', '建物'], ['transport', '交通'], ['water_line', '水系（線）'], ['landmark_point', '地標']]
  .map(([code, name], i) => ({ code, name, nameEn: null, order: (i + 1) * 10, defaultOn: true, builtin: true, active: true, updatedAt: '2026-11-25T00:00:00Z', updatedBy: null }))
const mockAttrDefs = { 'STR.BLD': [[1, 'structure', '結構'], [2, 'floors_above', '地上樓層']], 'LMK.LIFE': [[3, 'hours', '營業時間']], 'LMK.LIFE.CONV': [[4, 'brand', '品牌']] }
const mockSens = { types: new Set(), layers: new Set(), attrs: new Set(), marks: new Set() }
const mainLayersOf = (main) => ({ LMK: ['landmark_point', 'landmark_area'], STR: ['building'], TRN: ['transport'], WTR: ['water_area', 'water_line'] })[main] ?? []
const sensOut = () => ({ types: [...mockSens.types].sort(), layers: [...mockSens.layers].sort(), attrs: [...mockSens.attrs].sort((a, b) => a - b),
  features: mockTypes.filter((tp) => [...mockSens.types].some((c) => tp.code === c || tp.code.startsWith(c + '.'))).reduce((n, tp) => n + tp.nPrimary, 0) + mockSens.marks.size,
  fields: Object.entries(mockAttrDefs).flatMap(([typeCode, ds]) => ds.map(([id, code, name]) => ({ id, code, name, typeCode, state: 'active' }))) })
async function sensitiveRoute(req, res, u) {
  const perms = MOCK_ME[mockRole]?.permissions ?? []
  const fm = u.pathname.match(/^\/api\/edit\/features\/(\d+)\/sensitive$/)
  if (fm) {
    const id = Number(fm[1])
    const out = () => ({ mark: mockSens.marks.has(id), effective: mockSens.marks.has(id), types: [], layers: [] })
    if (req.method === 'GET') return send(res, 200, out())
    if (!perms.includes('edit_r')) return send(res, 403, { message: '逐筆的機敏標記只有進階編輯者能改' })
    const b = await readBody(req)
    if (typeof b.on !== 'boolean') return send(res, 400, { message: '要給 on（true 或 false）' })
    b.on ? mockSens.marks.add(id) : mockSens.marks.delete(id)
    return send(res, 200, out())
  }
  if (u.pathname === '/api/admin/types' && req.method === 'GET') return send(res, 200, { types: mockTypes })
  if (u.pathname === '/api/admin/map-layers' && req.method === 'GET') return send(res, 200, { layers: mockMapLayers, mains: [] })
  const am = u.pathname.match(/^\/api\/admin\/types\/([A-Z0-9_.]+)\/attrs$/)
  if (am && req.method === 'GET') {
    const owner = Object.keys(mockAttrDefs).find((k) => am[1] === k || am[1].startsWith(k + '.'))
    const defs = (owner ? mockAttrDefs[owner] : []).map(([id, code, name]) => ({ id, ownerCode: owner, ownerName: owner, code, name, dataType: 'text', codeList: null,
      required: false, unit: null, minValue: null, maxValue: null, inherited: owner !== am[1], codeListName: null, sortOrder: id, state: 'active', version: 1,
      updatedAt: '2026-11-25T00:00:00Z', updatedBy: null, nValues: 0, nKept: 0 }))
    return send(res, 200, { defs })
  }
  if (!u.pathname.startsWith('/api/admin/sensitive')) return false
  if (!perms.includes('admin_r')) return send(res, 403, { message: '機敏設定只有進階管理者能改' })
  if (u.pathname === '/api/admin/sensitive' && req.method === 'GET') return send(res, 200, sensOut())
  if (u.pathname === '/api/admin/sensitive/impact' && req.method === 'GET') {
    const kind = u.searchParams.get('kind'), code = u.searchParams.get('code') ?? ''
    if (kind === 'type') return send(res, 200, { features: mockTypes.filter((tp) => tp.code === code || tp.code.startsWith(code + '.')).reduce((n, tp) => n + tp.nPrimary, 0), otherLayers: [] })
    if (kind === 'layer') {
      const mains = ['LMK', 'STR', 'TRN', 'WTR'].filter((m) => mainLayersOf(m).includes(code))
      return send(res, 200, { features: mockTypes.filter((tp) => mains.includes(tp.code.split('.')[0])).reduce((n, tp) => n + tp.nPrimary, 0),
        otherLayers: [...new Set(mains.flatMap(mainLayersOf))].filter((x) => x !== code) })
    }
    return send(res, 400, { message: '屬性欄位沒有影響筆數' })
  }
  const sm = u.pathname.match(/^\/api\/admin\/sensitive\/(type|layer|attr)\/([^/]+)$/)
  if (sm && req.method === 'PUT') {
    const b = await readBody(req)
    log.push({ method: 'PUT', path: u.pathname, body: b })
    if (typeof b.on !== 'boolean') return send(res, 400, { message: '要給 on（true 或 false）' })
    const set = { type: mockSens.types, layer: mockSens.layers, attr: mockSens.attrs }[sm[1]]
    const code = sm[1] === 'attr' ? Number(sm[2]) : decodeURIComponent(sm[2])
    b.on ? set.add(code) : set.delete(code)
    return send(res, 200, sensOut())
  }
  return false
}
// 帳號申請、邀請連結（0124；決策紀錄第 45 條）：只模擬回應形狀與幾個常見的擋法；規則在資料庫（冒煙測試第 321～325 項）
// 身分切成 guest（/__role?r=guest）時 /api/auth/me 回 401，瀏覽頁才看得到「申請帳號」
const mockSignup = { open: true, pendingMax: 20, applications: [
  { id: 1, username: 'apply.wang', displayName: '王小明', note: '某某大學地理系，論文用', email: 'wang@example.com', verified: true, appliedAt: '2026-11-28T02:10:00.000Z' },
], invites: [], tokens: new Map() }
// ---- 系統寄信（0125；決策紀錄第 46 條）：信不真的寄，放進假信箱（GET /__mail 看最近的信與連結）。
//      規則（格式、重複、期限、只能用一次、通知寄給誰）在資料庫，冒煙測試第 326～331 項
const newToken = () => Array.from({ length: 43 }, () => 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'[Math.floor(Math.random() * 64)]).join('')
const mockMail = { enabled: true, from: 'mock.sender@example.com', linkOrigin: 'http://localhost:5174', box: [], log: [], tokens: new Map() }
/** 每個身分的 email（確認過的、待確認的）：editor 待確認、noemail 沒填、其他確認過 */
const mockEmail = {}
const emailOf = (role) => (mockEmail[role] ??= role === 'noemail' ? { email: null, pending: null }
  : role === 'editor' ? { email: null, pending: 'mock.editor@example.com' } : { email: `mock.${role}@example.com`, pending: null })
function mockSend(kind, to, subject, link, refId = null) {
  mockMail.box.unshift({ at: new Date().toISOString(), kind, to, subject, link })
  mockMail.log.unshift({ id: mockMail.log.length + 1, kind, refId, ok: true, error: null, sentAt: new Date().toISOString() })
}
/** Google 登入（0141）：只模擬回應形狀。/__google?on=1 打開；credential 是任意文字、密碼 mock-password 才對；綁定記在記憶體 */
// 0142：&signup=1 打開「用 Google 建立帳號」；建好變成角色 gnew（檢視者、沒有密碼）
const mockGoogle = { on: false, signup: false, bound: {} }
async function googleRoute(req, res, u) {
  const p = u.pathname
  if (p === '/__google') { mockGoogle.on = u.searchParams.get('on') === '1'; mockGoogle.signup = u.searchParams.get('signup') === '1'; return send(res, 200, mockGoogle) }
  const list = () => ({ hasPassword: mockRole !== 'gnew', identities: mockGoogle.bound[mockRole] ? [{ provider: 'google', email: mockGoogle.bound[mockRole], linkedAt: new Date().toISOString() }] : [] })
  if (p === '/api/auth/google') return send(res, 200, mockGoogle.on ? { enabled: true, clientId: 'mock-client', nonce: 'mock-nonce' } : { enabled: false })
  if (p === '/api/auth/google/login') {
    await readBody(req)
    const role = Object.keys(mockGoogle.bound)[0]
    if (!role && mockGoogle.signup) return send(res, 403, { message: '這個 Google 帳號還沒有對應的帳號', signup: { username: 'mock.google', displayName: '測試 Google', email: 'mock.google@example.com' } })
    if (!role) return send(res, 403, { message: '這個 Google 帳號不能登入：請先用帳號密碼登入，再從帳號選單的「登入方式」綁定' })
    mockRole = role
    const g = MOCK_ME[role]
    return send(res, 200, { user: { username: `mock.${role}`, displayName: g.displayName, permissions: g.permissions, groups: [], mustChangePassword: false, mustSetEmail: false } })
  }
  if (p === '/api/auth/google/signup') {
    const b = await readBody(req)
    if (!mockGoogle.signup) return send(res, 400, { message: '目前沒有開放用 Google 建立帳號' })
    if (b.username === 'admin') return send(res, 409, { message: '這個帳號名稱已有人使用' })
    mockRole = 'gnew'
    mockGoogle.bound.gnew = 'mock.google@example.com'
    const g = MOCK_ME.gnew
    return send(res, 201, { user: { username: b.username, displayName: b.displayName, permissions: g.permissions, groups: [], mustChangePassword: false, mustSetEmail: false }, emailSent: false })
  }
  if (p === '/api/auth/identities' || p === '/api/auth/google/link') {
    if (mockRole === 'guest') return send(res, 401, { message: '尚未登入' })
    if (req.method === 'POST') {
      const b = await readBody(req)
      if (b.password !== 'mock-password') return send(res, 400, { message: '目前的密碼不正確；連續失敗多次時請稍候 15 分鐘再試' })
      mockGoogle.bound[mockRole] = 'mock.google@example.com'
      mockSend('identity_linked', emailOf(mockRole).email, '[fGIS] 你的帳號綁定了 Google 登入', mockMail.linkOrigin)
    } else if (req.method === 'DELETE') {
      if (!mockGoogle.bound[mockRole]) return send(res, 404, { message: '沒有綁定這種登入方式' })
      delete mockGoogle.bound[mockRole]
    }
    return send(res, 200, list())
  }
  return false
}
async function mailRoute(req, res, u) {
  const p = u.pathname
  if (p === '/__mail') return send(res, 200, mockMail.box)
  if (p === '/api/auth/email' && req.method === 'POST') {
    const b = await readBody(req)
    const e = String(b.email ?? '').trim().toLowerCase()
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e)) return send(res, 400, { message: '請填有效的 email（例如 name@example.com）' })
    if (mockUsers.some((x) => x.email === e) && e !== emailOf(mockRole).email) return send(res, 409, { message: '這個 email 已有其他帳號使用' })
    const tok = newToken()
    mockMail.tokens.set(tok, { purpose: 'user_email', role: mockRole, email: e })
    emailOf(mockRole).pending = e
    mockSend('email_verify', e, '[fGIS] 確認你的 email', `${mockMail.linkOrigin}/#verify=${tok}`)
    return send(res, 202, { sent: true, message: `確認信已寄到 ${e}，請在 24 小時內點信裡的連結` })
  }
  if (p === '/api/auth/email/verify' && req.method === 'POST') {
    const b = await readBody(req)
    const t = mockMail.tokens.get(b.token)
    if (!t || t.used) return send(res, 404, { message: '這個確認連結已經失效（過期或用過）' })
    t.used = true
    if (t.purpose === 'application') {
      const a = mockSignup.applications.find((x) => x.id === t.id)
      if (a) a.verified = true
      mockSend('application_new', 'mock.admin@example.com', `[fGIS] 新的帳號申請：${a?.username}`, `${mockMail.linkOrigin}/admin/#users`, t.id)
      return send(res, 200, { purpose: 'application', message: '已確認 email，申請已送給管理者；核准後會寄信通知你' })
    }
    Object.assign(emailOf(t.role), { email: t.email, pending: null })
    return send(res, 200, { purpose: 'user_email', message: `已確認 email：${t.email}` })
  }
  if (p === '/api/auth/password-reset' && req.method === 'POST') {
    const b = await readBody(req)
    const w = String(b.who ?? '').trim().toLowerCase()
    if (!w) return send(res, 400, { message: '請輸入帳號或 email' })
    const hit = mockUsers.find((x) => x.email && (x.username === w || x.email === w))
    if (hit) {
      const tok = newToken()
      mockMail.tokens.set(tok, { purpose: 'reset', username: hit.username })
      mockSend('password_reset', hit.email, '[fGIS] 重設密碼', `${mockMail.linkOrigin}/#reset=${tok}`, hit.id)
    }
    return send(res, 202, { message: '如果有這個帳號、而且 email 確認過，重設密碼的信已經寄出；請在 1 小時內點信裡的連結' })
  }
  if (p === '/api/auth/password-reset/check' || p === '/api/auth/password-reset/confirm') {
    const b = await readBody(req)
    const t = mockMail.tokens.get(b.token)
    if (!t || t.used || t.purpose !== 'reset') return send(res, 404, { message: '這個重設密碼的連結已經失效（過期或用過）' })
    if (p.endsWith('/check')) return send(res, 200, { username: t.username, expiresAt: new Date(Date.now() + 3600_000).toISOString() })
    if (String(b.password ?? '').length < 10) return send(res, 400, { message: '密碼至少 10 個字元' })
    t.used = true
    mockRole = 'guest'
    res.writeHead(204)
    return res.end()
  }
  if (p === '/api/admin/mail' || p === '/api/admin/mail/test') {
    if (!(MOCK_ME[mockRole]?.permissions ?? []).includes('admin_r')) return send(res, 403, { message: '帳號與群組只有進階管理者能管理' })
    if (p === '/api/admin/mail') return send(res, 200, { enabled: mockMail.enabled, from: mockMail.from, linkOrigin: mockMail.linkOrigin, lastOkAt: null, lastError: null, lastErrorAt: null, log: mockMail.log.slice(0, 50) })
    const me = emailOf(mockRole)
    if (!me.email) return send(res, 400, { message: '你的帳號還沒有確認過的 email' })
    mockSend('test', me.email, '[fGIS] 測試信', null, 1)
    return send(res, 200, { message: `測試信已寄到 ${me.email}` })
  }
  return false
}
async function signupRoute(req, res, u) {
  const p = u.pathname
  const invalid = () => send(res, 404, { message: '這個邀請連結已經失效（過期、用過或作廢）' })
  if (p === '/api/auth/signup' && req.method === 'GET') return send(res, 200, { open: mockSignup.open })
  if (p === '/api/auth/signup' && req.method === 'POST') {
    const b = await readBody(req)
    log.push({ method: 'POST', path: p, body: { ...b, password: '(略)' } })
    if (!mockSignup.open) return send(res, 400, { message: '目前沒有開放申請帳號' })
    if (mockUsers.some((x) => x.username === b.username) || mockSignup.applications.some((x) => x.username === b.username)) {
      return send(res, 409, { message: '這個帳號名稱已有人使用' })
    }
    const email = String(b.email ?? '').trim().toLowerCase()
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return send(res, 400, { message: '請填有效的 email（例如 name@example.com）' })
    const id = Date.now()
    mockSignup.applications.push({ id, username: String(b.username).trim().toLowerCase(), displayName: b.displayName, note: b.note, email, verified: false, appliedAt: new Date().toISOString() })
    const tok = newToken()
    mockMail.tokens.set(tok, { purpose: 'application', id })
    mockSend('application_verify', email, '[fGIS] 確認你的帳號申請', `${mockMail.linkOrigin}/#verify=${tok}`, id)
    return send(res, 202, { message: `確認信已寄到 ${email}，請在 24 小時內點信裡的連結，申請才會送給管理者` })
  }
  if (p === '/api/auth/invite/check' && req.method === 'POST') {
    const b = await readBody(req)
    const inv = mockSignup.tokens.get(b.token)
    if (!inv || inv.usedAt || inv.revokedAt || Date.parse(inv.expiresAt) < Date.now()) return invalid()
    return send(res, 200, { expiresAt: inv.expiresAt, groups: mockGroups.filter((g) => inv.groups.includes(g.id)).map(({ code, name, nameEn }) => ({ code, name, nameEn })) })
  }
  if (p === '/api/auth/invite/accept' && req.method === 'POST') {
    const b = await readBody(req)
    const inv = mockSignup.tokens.get(b.token)
    if (!inv || inv.usedAt || inv.revokedAt) return invalid()
    const email = String(b.email ?? '').trim().toLowerCase()
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return send(res, 400, { message: '請填有效的 email（例如 name@example.com）' })
    Object.assign(inv, { usedAt: new Date().toISOString(), usedBy: b.username })
    mockRole = 'editor'
    const tok = newToken()
    mockMail.tokens.set(tok, { purpose: 'user_email', role: 'editor', email })
    Object.assign(emailOf('editor'), { email: null, pending: email })
    mockSend('email_verify', email, '[fGIS] 確認你的 email', `${mockMail.linkOrigin}/#verify=${tok}`)
    return send(res, 201, { emailSent: true, user: { username: b.username, displayName: b.displayName, permissions: ['view'], groups: [], mustChangePassword: false,
      // 0126：建帳號時的介面語言記進帳號（同 auth.invite_redeem）
      locale: typeof b.locale === 'string' && /^[a-z]{2,3}(-[A-Z]{2})?$/.test(b.locale) ? b.locale : null,
      email: null, emailPending: email, mustSetEmail: false } })
  }
  if (!p.startsWith('/api/admin/signups') && !p.startsWith('/api/admin/invites')) return false
  if (!(MOCK_ME[mockRole]?.permissions ?? []).includes('admin_r')) return send(res, 403, { message: '帳號與群組只有進階管理者能管理' })
  if (p === '/api/admin/signups') return send(res, 200, { applications: mockSignup.applications.filter((x) => x.verified), pendingMax: mockSignup.pendingMax, open: mockSignup.open })
  const sm = p.match(/^\/api\/admin\/signups\/(\d+)(\/approve)?$/)
  if (sm) {
    const i = mockSignup.applications.findIndex((x) => x.id === Number(sm[1]))
    if (i < 0) return send(res, 404, { message: '找不到這件申請（可能已經處理過）' })
    const [a] = mockSignup.applications.splice(i, 1)
    if (sm[2]) {
      const now = new Date().toISOString()
      const x = { ...mockUsers[2], id: Math.max(...mockUsers.map((y) => y.id)) + 1, username: a.username, displayName: a.displayName,
        groups: mockGroups.filter((g) => g.code === 'viewer').map((g) => g.id), mustChangePassword: false, createdAt: now, updatedAt: now, email: a.email, emailPending: null }
      mockUsers.push(x)
      mockSend('application_approved', a.email, '[fGIS] 你的帳號申請已核准', `${mockMail.linkOrigin}/`, x.id)
      return send(res, 200, { userId: x.id, mailed: true, mailError: null })
    }
    mockSend('application_rejected', a.email, '[fGIS] 你的帳號申請沒有通過', null, a.id)
    return send(res, 200, { mailed: true, mailError: null })
  }
  if (p === '/api/admin/invites' && req.method === 'GET') return send(res, 200, { invites: mockSignup.invites })
  if (p === '/api/admin/invites' && req.method === 'POST') {
    const b = await readBody(req)
    if (!Array.isArray(b.groups) || !b.groups.length) return send(res, 400, { message: '邀請至少要選一個群組' })
    const token = newToken()
    const now = new Date()
    const inv = { id: mockSignup.invites.length + 1, note: b.note ?? null, groups: b.groups, createdBy: `mock.${mockRole}`, createdAt: now.toISOString(),
      expiresAt: new Date(now.getTime() + 7 * 86400_000).toISOString(), usedAt: null, usedBy: null, revokedAt: null, revokedBy: null, mailedAt: null }
    mockSignup.invites.unshift(inv)
    mockSignup.tokens.set(token, inv)
    let mail = null
    if (b.email) {
      mockSend('invite', b.email, '[fGIS] 邀請你建立帳號', `${mockMail.linkOrigin}/#invite=${token}`, inv.id)
      inv.mailedAt = new Date().toISOString()
      mail = { sent: true, error: null }
    }
    return send(res, 201, { id: inv.id, expiresAt: inv.expiresAt, token, mail })
  }
  const im = p.match(/^\/api\/admin\/invites\/(\d+)$/)
  if (im && req.method === 'DELETE') {
    const inv = mockSignup.invites.find((x) => x.id === Number(im[1]))
    if (!inv || inv.usedAt || inv.revokedAt) return send(res, 404, { message: '這個邀請已經用過或作廢了' })
    Object.assign(inv, { revokedAt: new Date().toISOString(), revokedBy: `mock.${mockRole}` })
    res.writeHead(204)
    return res.end()
  }
  return false
}
async function accountRoute(req, res, u) {
  if (!u.pathname.startsWith('/api/admin/users') && !u.pathname.startsWith('/api/admin/groups')) return false
  if (!(MOCK_ME[mockRole]?.permissions ?? []).includes('admin_r')) return send(res, 403, { message: '帳號與群組只有進階管理者能管理' })
  const now = new Date().toISOString()
  if (u.pathname === '/api/admin/users' && req.method === 'GET') return send(res, 200, { users: mockUsers.map(userOut) })
  if (u.pathname === '/api/admin/users' && req.method === 'POST') {
    const b = await readBody(req)
    if (mockUsers.some((x) => x.username === b.username)) return send(res, 409, { message: '這個帳號已經有人用了' })
    const x = { ...mockUsers[2], id: Math.max(...mockUsers.map((y) => y.id)) + 1, username: b.username, displayName: b.displayName, groups: b.groups, mustChangePassword: true, createdAt: now, updatedAt: now }
    mockUsers.push(x)
    return send(res, 201, { user: userOut(x), tempPassword: 'MockTempPass1234' })
  }
  const um = u.pathname.match(/^\/api\/admin\/users\/(\d+)(\/[a-z-]+)?$/)
  if (um) {
    const x = mockUsers.find((y) => y.id === Number(um[1]))
    if (!x) return send(res, 404, { message: '找不到這個帳號' })
    if (um[2] === '/reset-password') return send(res, 200, { tempPassword: 'MockTempPass5678' })
    if (um[2] === '/unlock') { res.writeHead(204); return res.end() }
    const b = await readBody(req)
    if (b.status === 'disabled' && x.username === `mock.${mockRole}`) return send(res, 400, { message: '不能停用自己的帳號' })
    Object.assign(x, Object.fromEntries(Object.entries({ displayName: b.displayName, groups: b.groups, status: b.status }).filter(([, v]) => v !== undefined)), { updatedAt: now, updatedBy: `mock.${mockRole}` })
    return send(res, 200, { user: userOut(x) })
  }
  if (u.pathname === '/api/admin/groups' && req.method === 'GET') return send(res, 200, { groups: mockGroups.map(groupOut) })
  if (u.pathname === '/api/admin/groups' && req.method === 'POST') {
    const b = await readBody(req)
    if (mockGroups.some((g) => g.code === b.code)) return send(res, 409, { message: '這個群組代碼已經有人用了' })
    const g = { id: Math.max(...mockGroups.map((y) => y.id)) + 1, code: b.code, name: b.name, nameEn: b.nameEn, note: b.note, builtin: false, permissions: b.permissions, updatedAt: now, updatedBy: `mock.${mockRole}` }
    mockGroups.push(g)
    return send(res, 201, { group: groupOut(g) })
  }
  const gm = u.pathname.match(/^\/api\/admin\/groups\/(\d+)$/)
  if (gm) {
    const i = mockGroups.findIndex((y) => y.id === Number(gm[1]))
    if (i < 0) return send(res, 404, { message: '找不到這個群組' })
    if (mockGroups[i].builtin) return send(res, 400, { message: req.method === 'DELETE' ? '內建的群組不能刪除' : '內建的群組不能修改' })
    if (req.method === 'DELETE') {
      const id = mockGroups[i].id
      mockGroups.splice(i, 1)
      for (const x of mockUsers) x.groups = x.groups.filter((y) => y !== id)
      res.writeHead(204)
      return res.end()
    }
    const b = await readBody(req)
    Object.assign(mockGroups[i], { name: b.name, nameEn: b.nameEn, note: b.note, permissions: b.permissions, updatedAt: now, updatedBy: `mock.${mockRole}` })
    return send(res, 200, { group: groupOut(mockGroups[i]) })
  }
  return send(res, 404, { message: '找不到' })
}
let mockLocale = null
let mockLocalSrid = null
const LOCALE_RE = /^[a-z]{2,3}(-[A-Z][a-z]{3})?(-([A-Z]{2}|[0-9]{3}))?$/
function checkLanguage(code, messages, enRef) {
  const keys = Object.keys(CATALOG.keys)
  const r = { total: keys.length, translated: 0, missing: [], extra: [], params: [], staleEn: [] }
  for (const k of keys) {
    const m = messages[k]
    if (!m || m.text === '') { r.missing.push(k); continue }
    r.translated++
    if (paramsOf(m.text).join(',') !== CATALOG.keys[k].params.join(',')) r.params.push(k)
    if (code !== 'en' && m.en !== undefined && enRef[k] !== undefined && m.en !== enRef[k]) r.staleEn.push(k)
  }
  for (const k of Object.keys(messages)) if (!(k in CATALOG.keys)) r.extra.push(k)
  return r
}
const enRefOf = () => Object.fromEntries(Object.entries(langs.get('en')?.messages ?? {}).map(([k, v]) => [k, v.text]))
const adminRow = ({ messages, ...r }) => ({ ...r, keys: Object.keys(messages).length, base: r.code === 'zh-TW' || r.code === 'en', report: checkLanguage(r.code, messages, enRefOf()) })
/** 名詞變更紀錄（0110 core.ui_message_change 的模擬） */
const msgChanges = []
async function i18nRoute(req, res, u) {
  if (u.pathname === '/__role') {
    mockRole = u.searchParams.get('r') ?? 'editor'
    return send(res, 200, { role: mockRole })
  }
  // 地圖上的資料來源標示（0128；決策紀錄第 47 條）：只模擬回應形狀，哪個圖層用到哪些來源由資料庫算（冒煙測試第 333 項）
  if (u.pathname === '/api/attribution' && req.method === 'GET') {
    const gov = (code, title, provider, providerEn, year) =>
      ({ code, title, titleEn: title, version: null, url: null, provider, providerEn, year, license: 'OGDL-Taiwan-1.0', label: provider, labelEn: providerEn })
    const osm = (code, title) =>
      ({ code, title, titleEn: title, version: null, url: null, provider: 'OpenStreetMap 貢獻者', providerEn: 'OpenStreetMap contributors', year: 2026, license: 'ODbL-1.0', label: '© OpenStreetMap', labelEn: '© OpenStreetMap' })
    return send(res, 200, {
      sources: [gov('D01', '臺中市建物GIS圖資', '臺中市政府數位發展局', 'Digital Development Bureau, Taichung City Government', 2025), osm('D03', 'OpenStreetMap 地標候選'),
        gov('H01', '河川河道（面）', '經濟部水利署', 'Water Resources Agency, Ministry of Economic Affairs', 2026), osm('H03', 'OpenStreetMap 水域面與水道線'),
        gov('T01', '臺中市各類道路圖', '臺中市政府數位發展局', 'Digital Development Bureau, Taichung City Government', 2025)],
      layers: { tile_building: ['D01'], tile_landmark_point: ['D01', 'D03'], tile_landmark_area: ['D03'], tile_transport_line: ['T01'], tile_transport_area: ['T01'],
        tile_transport_single: ['T01'], tile_water_line: ['H03'], tile_water_area: ['H01', 'H03'], tile_water_single: ['H03'] },
      site: { operator: '測試營運者', contact: 'contact@example.com', sourceUrl: 'https://example.com/fgis' },
    })
  }
  if (u.pathname === '/api/i18n/languages') return send(res, 200, { languages: [...langs.values()].map((l) => ({ code: l.code, nameEn: l.nameEn, nameNative: l.nameNative })) })
  // 資料庫裡名稱的英文（0109 api.i18n_names；只模擬回應形狀，內容在 NAS 跑冒煙測試第 284 項）
  if (u.pathname === '/api/i18n/names') {
    return send(res, 200, {
      types: { LMK: 'Landmarks', 'LMK.LIFE': 'Daily life facilities', 'LMK.LIFE.CONV': 'Convenience stores' },
      typeParents: { 'LMK.LIFE': 'LMK', 'LMK.LIFE.CONV': 'LMK.LIFE', 'LMK.LIFE.MARKET': 'LMK.LIFE', 'LMK.LIFE.FOOD': 'LMK.LIFE' },
      statuses: { planned: 'Planned', active: 'In use', inactive: 'Closed', demolished: 'Gone', duplicate: 'Duplicate', merged: 'Merged' },
      layers: { boundary: 'Boundaries' }, attrs: {}, codeLists: {}, codeItems: {},
      towns: { '66000010': 'Central District' }, villages: { '66000010001': 'Jiguang Vil.', '66000010007': 'Dacheng Vil.' },
      placeCodes: { 中區: '66000010', '中區|大誠里': '66000010007', '中區|公園里': '66000010004' },
    })
  }
  const mm = u.pathname.match(/^\/api\/i18n\/messages\/([^/]+)$/)
  if (mm) {
    const l = langs.get(decodeURIComponent(mm[1]))
    if (!l) return send(res, 404, { message: '沒有這個語言' })
    return send(res, 200, { code: l.code, messages: Object.fromEntries(Object.entries(l.messages).filter(([, v]) => v.text !== '').map(([k, v]) => [k, v.text])) })
  }
  if (u.pathname === '/api/auth/local-crs' && req.method === 'PUT') {
    const b = await readBody(req)
    log.push({ method: 'PUT', path: u.pathname, body: b })
    const ok = b.srid === null || b.srid === 3826 || b.srid === 3828 || (b.srid >= 32601 && b.srid <= 32660) || (b.srid >= 32701 && b.srid <= 32760)
    if (!ok) return send(res, 400, { message: '當地坐標系統只能選自動、TWD97 TM2、TWD67 TM2、UTM' })
    mockLocalSrid = b.srid
    res.writeHead(204).end()
    return true
  }
  if (u.pathname === '/api/auth/locale' && req.method === 'PUT') {
    const b = await readBody(req)
    log.push({ method: 'PUT', path: u.pathname, body: b })
    if (b.locale !== null && !LOCALE_RE.test(b.locale ?? '')) return send(res, 400, { message: '語言代碼不正確' })
    mockLocale = b.locale
    res.writeHead(204).end()
    return true
  }
  if (u.pathname === '/api/admin/languages' && req.method === 'GET') {
    return send(res, 200, { languages: [...langs.values()].map(adminRow), catalog: { rev: CATALOG.rev, total: Object.keys(CATALOG.keys).length } })
  }
  if (u.pathname === '/api/admin/languages' && req.method === 'POST') {
    const b = await readBody(req)
    log.push({ method: 'POST', path: u.pathname, body: b })
    if (!LOCALE_RE.test(b.code ?? '')) return send(res, 400, { message: '語言代碼的寫法：語言 2～3 個小寫字母，可以接「-地區」（2 個大寫字母），例如 ja、ko、vi、zh-TW' })
    if (!b.nameEn?.trim() || !b.nameNative?.trim()) return send(res, 400, { message: '英文語言名稱要填（1～60 字）' })
    if (langs.has(b.code)) return send(res, 409, { message: `已經有「${b.code}」這個語言` })
    langs.set(b.code, { code: b.code, nameEn: b.nameEn.trim(), nameNative: b.nameNative.trim(), messages: {}, fileName: null, uploadedAt: null, uploadedBy: null, version: 1, updatedAt: new Date().toISOString(), updatedBy: 'mock.admin' })
    return send(res, 201, { code: b.code })
  }
  // 名詞變更紀錄（0110；只模擬回應形狀與篩選，規則在資料庫的觸發器，冒煙測試第 288 項）
  const cm = u.pathname.match(/^\/api\/admin\/languages\/([^/]+)\/changes$/)
  if (cm && req.method === 'GET') {
    const code = decodeURIComponent(cm[1])
    const q = (u.searchParams.get('q') ?? '').trim().toLowerCase()
    const by = u.searchParams.get('by') ?? ''
    const page = Number(u.searchParams.get('page') ?? 1)
    const all = msgChanges.filter((c) => c.code === code && (!by || c.changedBy === by)
      && (!q || [c.key, c.oldText ?? '', c.newText ?? ''].some((x) => x.toLowerCase().includes(q)))).reverse()
    return send(res, 200, { items: all.slice((page - 1) * 50, page * 50), total: all.length,
      actors: [...new Set(msgChanges.filter((c) => c.code === code).map((c) => c.changedBy).reverse())] })
  }
  const am = u.pathname.match(/^\/api\/admin\/languages\/([^/]+)(\/file)?$/)
  if (am) {
    const code = decodeURIComponent(am[1])
    const l = langs.get(code)
    if (!l) return send(res, 404, { message: `沒有這個語言：${code}` })
    if (!am[2] && req.method === 'DELETE') {
      if (l.code === 'zh-TW' || l.code === 'en') return send(res, 400, { message: `「${l.nameNative}」不能刪除：繁體中文是缺譯文時的退路、英文是給譯者的英文對照；要改內容請上傳新的語言檔` })
      langs.delete(code)
      res.writeHead(204).end()
      return true
    }
    if (am[2] && req.method === 'PUT') {
      const b = await readBody(req)
      log.push({ method: 'PUT', path: u.pathname, body: { ...b, messages: `${Object.keys(b.messages ?? {}).length} 個索引` } })
      if (b.version !== l.version) return send(res, 409, { message: `這個語言已被其他人修改（目前版本 ${l.version}，你看到的是版本 ${b.version}），請重新整理` })
      if (!Object.keys(b.messages ?? {}).some((k) => k in CATALOG.keys)) return send(res, 400, { message: '語言檔裡沒有一個索引是程式用到的：請確認是不是這個系統的語言檔（索引如 browse.title）' })
      const before = l.messages
      Object.assign(l, { messages: b.messages, fileName: b.fileName, uploadedAt: new Date().toISOString(), uploadedBy: 'mock.admin', version: l.version + 1 })
      const counts = { added: 0, changed: 0, removed: 0 }
      for (const k of new Set([...Object.keys(before), ...Object.keys(l.messages)])) {
        const o = before[k]?.text ?? null
        const n = l.messages[k]?.text ?? null
        if (o === n) continue
        const op = o === null ? 'I' : n === null ? 'D' : 'U'
        counts[{ I: 'added', U: 'changed', D: 'removed' }[op]]++
        msgChanges.push({ id: msgChanges.length + 1, code, version: l.version, key: k, op, oldText: o, newText: n, fileName: b.fileName,
          changedAt: new Date().toISOString(), changedBy: mockRole === 'admin' ? 'mock.admin' : mockRole })
      }
      return send(res, 200, { version: l.version, counts, report: checkLanguage(code, l.messages, enRefOf()) })
    }
    if (am[2] && req.method === 'GET') {
      const enRef = enRefOf()
      const isEn = code === 'en'
      const entries = Object.keys(CATALOG.keys).map((k) => ({ key: k, text: l.messages[k]?.text ?? '', ...(isEn ? {} : { en: enRef[k] ?? CATALOG.keys[k].en }) }))
      for (const [k, v] of Object.entries(l.messages)) if (!(k in CATALOG.keys)) entries.push({ key: k, text: v.text, ...(isEn ? {} : { en: v.en ?? '' }), extra: true })
      return send(res, 200, { code, nameEn: l.nameEn, nameNative: l.nameNative, version: l.version, catalogRev: CATALOG.rev, entries })
    }
  }
  return false
}

// ---- 審查流程（0137、R3；決策紀錄第 49 條）：只模擬回應形狀。假後端存檔照樣直接寫入（不會退回、不會重做），
//      開關打開時記下每次存檔動到哪些圖徵與「改之前」的樣子，前後對照用它；規則（重做、版本檢查、誰能審）在資料庫，冒煙測試第 354～358 項。
//      GET /__review?on=1 打開、on=0 關；conflict=N 假裝自己的草稿第 N 次修改和正式資料衝突（error=原因；conflict=0 拿掉）。
//      假後端的列已經直接寫入，所以衝突時讀到的仍是修改後的樣子（真的後端給正式資料）；移除、放棄會把那些列還原
const mockReview = { on: false, batches: [], nextId: 1 }
const reviewUser = () => `mock.${mockRole}`
const reviewCan = () => MOCK_ME[mockRole]?.permissions.includes('review')
const featState = (id) => {
  const f = db.gfeat.get(id)
  if (!f || f.status === 'merged') return null   // 已合併的讀不到（edit.feature 不列）
  const shapes = [...db.gshape.values()].filter((g) => g.featureId === id).map(({ geom, ...p }) => ({ type: 'Feature', id: p.id, geometry: geom, properties: p }))
  return JSON.parse(JSON.stringify({ feature: toFeature(gfeatRow(f)), shapes, attrs: null }))
}
/** 前後對照：被合併的帶「併入哪一筆」（後端用 edit.locate_feature） */
const mergedIntoOf = (id) => {
  const h = db.gfeat.get(id)?.status === 'merged' && history.findLast((x) => x.from === id && x.rel === 'merged_into')
  return h ? { mergedInto: { id: h.to, name: db.gfeat.get(h.to)?.name ?? null } } : {}
}
const openBatch = (u) => mockReview.batches.find((b) => b.kind !== 'import' && b.editor === u && ['draft', 'submitted', 'returned'].includes(b.status))
/** 匯入自成一批直接送審（0139；只模擬回應形狀：假後端的列照樣已經寫入） */
function queueImport(importId, label, note) {
  const now = new Date().toISOString()
  const b = { id: mockReview.nextId++, editor: reviewUser(), kind: 'import', importBatch: importId, status: 'submitted', note, createdAt: now, updatedAt: now,
    submittedAt: now, reviewedBy: null, reviewedAt: null, returnReason: null, ops: [{ seq: 1, label, features: [], sensitive: false, createdAt: now }], before: new Map() }
  mockReview.batches.push(b)
  return batchJson(b)
}
/** 還原第 seq 次起的修改（由後往前） */
function undoOps(b, seq) {
  for (const o of b.ops.filter((x) => x.seq >= seq).reverse()) {
    for (const id of o.features) {
      const old = b.raw.get(o.seq)?.get(id)
      for (const [k, g] of db.gshape) if (g.featureId === id) db.gshape.delete(k)
      if (!old) db.gfeat.delete(id)
      else {
        db.gfeat.set(id, old.f)
        for (const [k, g] of old.shapes) db.gshape.set(k, g)
      }
    }
    b.raw.delete(o.seq)
  }
  b.ops = b.ops.filter((x) => x.seq < seq)
  const left = new Set(b.ops.flatMap((o) => o.features))
  for (const id of [...b.before.keys()]) if (!left.has(id)) b.before.delete(id)
}
const batchJson = ({ before, ops, raw, ...b }) => ({ ...b, nOps: ops.length, sensitive: false })
/** 存檔前的快照：回傳一個函式，存檔回應之後呼叫它記操作 */
function reviewRecorder(req, u) {
  if (!mockReview.on || req.method === 'GET' || !/^\/api\/edit\/(features|shapes|junctions)(\/|$)/.test(u.pathname) || u.pathname.endsWith('/preview')) return null
  const ids = new Set(db.gfeat.keys())
  const snap = new Map([...ids].map((id) => [id, JSON.stringify(featState(id))]))
  const rawSnap = structuredClone({ f: [...db.gfeat], g: [...db.gshape] })
  return (code) => {
    if (code >= 300) return
    const touched = [...db.gfeat.keys()].filter((id) => !ids.has(id) || JSON.stringify(featState(id)) !== snap.get(id))
    if (!touched.length) return
    let b = openBatch(reviewUser())
    if (!b) mockReview.batches.push((b = { id: mockReview.nextId++, editor: reviewUser(), status: 'draft', note: null, createdAt: new Date().toISOString(), updatedAt: new Date().toISOString(),
      submittedAt: null, reviewedBy: null, reviewedAt: null, returnReason: null, ops: [], before: new Map(), raw: new Map() }))
    const rawF = new Map(rawSnap.f)
    b.raw.set(b.ops.length + 1, new Map(touched.filter((id) => rawF.has(id)).map((id) => [id, { f: rawF.get(id), shapes: rawSnap.g.filter(([, g]) => g.featureId === id) }])))
    for (const id of touched) if (!b.before.has(id)) b.before.set(id, ids.has(id) ? JSON.parse(snap.get(id)) : null)
    const what = u.pathname.includes('/shapes') ? 'shape' : 'feature'
    const verb = req.method === 'POST' ? (u.pathname === '/api/edit/features' ? 'INSERT' : 'UPDATE') : req.method === 'DELETE' ? 'DELETE' : 'UPDATE'
    // 形狀操作等在真的後端是函式，名稱照它（backend/src/review/review.ts 的 opLabel）
    const FN = { cut: 'shape_cut', join: 'shape_join', 'merge-area': 'shape_merge_area', collect: 'shape_collect', split: 'shape_split', junctions: 'cut_junction',
      group: 'set_group', duplicate: 'mark_duplicate', unduplicate: 'unmark_duplicate', 'close-with-parts': 'close_with_parts', attrs: 'patch_class_attrs', sensitive: 'set_feature_sensitive' }
    const fn = FN[u.pathname.split('/').pop()]
    b.ops.push({ seq: b.ops.length + 1, label: fn ? `edit.${fn}` : `${verb} edit.${what}`, features: touched, sensitive: false, createdAt: new Date().toISOString() })
    b.updatedAt = new Date().toISOString()
  }
}
async function reviewRoute(req, res, u) {
  const p = u.pathname
  if (p === '/__review') {
    if (u.searchParams.has('on')) mockReview.on = u.searchParams.get('on') === '1'
    if (u.searchParams.has('conflict')) {
      const seq = Number(u.searchParams.get('conflict'))
      const mine = openBatch(reviewUser())
      if (mine) mine.conflict = seq ? { seq, error: u.searchParams.get('error') ?? '這筆資料已被其他人修改（目前版本 4，你編輯的是版本 3），請重新載入後再編輯' } : null
    }
    return send(res, 200, { on: mockReview.on, conflict: openBatch(reviewUser())?.conflict ?? null })
  }
  if (!p.startsWith('/api/edit/review/')) return false
  const nf = () => send(res, 404, { message: '沒有這個待審批次' })
  if (p === '/api/edit/review/mine') {
    const b = openBatch(reviewUser())
    const imports = mockReview.batches.filter((x) => x.kind === 'import' && x.editor === reviewUser() && ['submitted', 'returned'].includes(x.status)).map(batchJson)
    return send(res, 200, { enabled: mockReview.on, mine: b ? { batch: batchJson(b), ops: b.ops } : null, imports })
  }
  if (p === '/api/edit/review/queue') {
    if (!reviewCan()) return send(res, 403, { message: '只有審查者能看待審的修改' })
    return send(res, 200, { batches: mockReview.batches.filter((b) => b.status === 'submitted').map(batchJson) })
  }
  const m = p.match(/^\/api\/edit\/review\/(\d+)\/(\w+)$/)
  const b = m && mockReview.batches.find((x) => x.id === Number(m[1]))
  if (!b || (b.editor !== reviewUser() && !reviewCan())) return nf()
  const act = m[2]
  if (act === 'ops') return send(res, 200, { ops: b.ops })
  const conflicted = () => send(res, 409, { message: `第 ${b.conflict.seq} 次修改和目前的資料衝突：${b.conflict.error}` })
  if (act === 'diff' && b.conflict) return conflicted()
  if (act === 'diff') return send(res, 200, { features: [...b.before.keys()].sort((x, y) => x - y).map((id) => ({ id, before: b.before.get(id), after: featState(id), ...mergedIntoOf(id) })), truncated: false })
  const body = req.method === 'POST' ? await readBody(req) : {}
  log.push({ method: req.method, path: p, body })
  const bad = () => send(res, 409, { message: `這一批現在不能這樣處理（狀態 ${b.status}）` })
  const now = new Date().toISOString()
  if (act === 'submit') {
    if (!['draft', 'returned'].includes(b.status)) return bad()
    if (!b.ops.length) return send(res, 409, { message: '這一批還沒有修改' })
    if (b.conflict) return send(res, 409, { message: `第 ${b.conflict.seq} 次修改和目前的資料衝突，不能送審：${b.conflict.error}` })
    Object.assign(b, { status: 'submitted', note: body.note ?? null, submittedAt: now, updatedAt: now })
  } else if (act === 'withdraw') {
    if (b.status !== 'submitted' || b.kind === 'import') return bad()
    Object.assign(b, { status: 'draft', updatedAt: now })
  } else if (act === 'drop') {
    if (!Number.isInteger(body.seq) || body.seq < 1) return send(res, 400, { message: '要移除的次數不正確' })
    if (!['draft', 'returned'].includes(b.status)) return bad()
    if (!b.ops.some((o) => o.seq >= body.seq)) return send(res, 409, { message: `沒有第 ${body.seq} 次修改` })
    undoOps(b, body.seq)
    Object.assign(b, { conflict: null, updatedAt: now })
  } else if (act === 'discard') {
    if (!['draft', 'returned', ...(b.kind === 'import' ? ['submitted'] : [])].includes(b.status)) return bad()
    if (b.raw) undoOps(b, 1)
    Object.assign(b, { status: 'discarded', updatedAt: now })
    const ib = b.importBatch && importBatches.get(b.importBatch)
    if (ib && ib.head.status === 'pending') ib.head.status = 'rejected'
  } else if (act === 'return') {
    if (!reviewCan()) return send(res, 403, { message: '權限不足' })
    if (!String(body.reason ?? '').trim()) return send(res, 400, { message: '退回要寫原因' })
    if (b.status !== 'submitted') return bad()
    Object.assign(b, { status: 'returned', returnReason: body.reason.trim(), reviewedBy: reviewUser(), reviewedAt: now, updatedAt: now })
  } else if (act === 'approve') {
    if (!reviewCan()) return send(res, 403, { message: '權限不足' })
    if (b.status !== 'submitted') return bad()
    Object.assign(b, { status: 'approved', reviewedBy: reviewUser(), reviewedAt: now, updatedAt: now })
    const ib = b.importBatch && importBatches.get(b.importBatch)
    if (ib && ib.head.status === 'pending') ib.head.status = 'done'
    return send(res, 200, { ok: true, batch: batchJson(b) })
  } else return nf()
  return send(res, 200, batchJson(b))
}

http.createServer(async (req, res) => {
  const u = new URL(req.url, 'http://x')
  if (u.pathname === '/__log') return send(res, 200, log)
  if (await reviewRoute(req, res, u) !== false) return
  // 審查流程打開時：存檔回應之後記操作（假後端照樣直接寫入）
  const rec = reviewRecorder(req, u)
  const cf = rec && openBatch(reviewUser())?.conflict
  if (cf) return send(res, 409, { message: `第 ${cf.seq} 次修改和目前的資料衝突：${cf.error}` })
  if (rec) {
    const end = res.end.bind(res)
    res.end = (...a) => { try { rec(res.statusCode) } catch (e) { console.error('review record', e) } return end(...a) }
  }
  if (u.pathname === '/api/auth/me' && mockRole === 'guest') return send(res, 401, { message: '尚未登入' })
  if (u.pathname === '/api/auth/me') {
    // 0115 起是權限與群組：editor＝內建群組「編輯者」、admin＝「系統管理者」（全部權限）、plainadmin＝「管理者」（沒有 admin_r）
    const g = MOCK_ME[mockRole] ?? MOCK_ME.editor
    const groups = g.groups.map((c) => mockGroups.find((x) => x.code === c)).map(({ code, name, nameEn }) => ({ code, name, nameEn }))
    const em = emailOf(mockRole)
    return send(res, 200, { user: { username: `mock.${mockRole}`, displayName: g.displayName, permissions: g.permissions, groups, mustChangePassword: false, locale: mockLocale, localSrid: mockLocalSrid,
      email: em.email, emailPending: em.pending, mustSetEmail: !em.email && !em.pending } })
  }
  if (await i18nRoute(req, res, u) !== false) return
  if (await googleRoute(req, res, u) !== false) return
  if (await mailRoute(req, res, u) !== false) return
  if (await signupRoute(req, res, u) !== false) return
  if (await accountRoute(req, res, u) !== false) return
  if (await sensitiveRoute(req, res, u) !== false) return
  // 篩選工具（0091，決策紀錄第 37 條）：只模擬回應形狀（分類含細類、狀態預設使用中、屬性只做代碼與數字、依離中心的距離排）；規則在資料庫，冒煙測試第 248 項
  if (u.pathname === '/api/edit/filter/options') {
    const codes = new Set([...Object.keys(TYPE_NAMES), ...[...db.gfeat.values()].map((f) => f.typeCode)])
    for (const c of [...codes]) for (const a of pathOf(c)) codes.add(a)
    const types = [...codes].sort().map((c) => ({ code: c, name: TYPE_NAMES[c] ?? c.split('.').pop(), parent: c.includes('.') ? c.slice(0, c.lastIndexOf('.')) : null }))
    return send(res, 200, { types, towns: [{ code: '66000010', name: '中區', villages: [{ code: '66000010007', name: '大誠里' }, { code: '66000010004', name: '公園里' }] }],
      statuses: Object.entries(STATUS_NAME).filter(([c]) => c !== 'merged').map(([code, name]) => ({ code, name })) })
  }
  const tdm = u.pathname.match(/^\/api\/edit\/types\/([A-Z0-9_.]+)\/attr-defs$/)
  if (tdm) return send(res, 200, { defs: ATTR_DEFS.filter((d) => pathOf(tdm[1]).includes(d.ownerCode)) })
  // 符合條件的（清單與畫面內符合的共用，同 0092 的 api.filter_where）
  const filterRows = (b) => {
    const under = (c, t) => c === t || c.startsWith(`${t}.`)
    const statuses = b.statuses?.length ? b.statuses : ['active']
    return [...db.gfeat.values()].filter((f) => statuses.includes(f.status) && (!b.types?.length || b.types.some((t) => under(f.typeCode, t)))
      && (b.attrs ?? []).every((a) => {
        const v = Object.values(attrValues.get(f.id) ?? {}).map((o) => o[a.id]).find((x) => x !== undefined)
        return a.values ? a.values.includes(v) : a.min !== undefined ? typeof v === 'number' && v >= a.min : true
      }))
  }
  // 篩選第二期（0092）：畫面內符合的。代表點＝第一個形狀的位置；上限（20,000、5,000）不模擬
  if (u.pathname === '/api/edit/filter/in-view' && req.method === 'POST') {
    const b = await readBody(req)
    log.push({ method: 'POST', path: u.pathname, body: b })
    const [w, so, e, n] = b.bbox ?? []
    if (w === undefined) return send(res, 400, { message: '地圖範圍格式不正確' })
    const hits = filterRows(b).map((f) => ({ id: f.id, at: (shapesOf(f.id) ?? [])[0]?.at ?? null }))
      .filter((x) => x.at && x.at[0] >= w && x.at[0] <= e && x.at[1] >= so && x.at[1] <= n)
    return send(res, 200, { count: hits.length, truncated: false, ids: hits.map((x) => x.id).sort((x, y) => x - y),
      points: hits.flatMap((x) => [x.id, x.at[0], x.at[1]]), pointsTruncated: false })
  }
  if (u.pathname === '/api/edit/filter' && req.method === 'POST') {
    const b = await readBody(req)
    log.push({ method: 'POST', path: u.pathname, body: b })
    const [cx, cy] = b.view?.center ?? [120.6869, 24.1373]
    const rows = filterRows(b)
      .map((f) => {
        const at = (shapesOf(f.id) ?? [])[0]?.at ?? null
        return { id: f.id, name: f.name, status: f.status, statusName: STATUS_NAME[f.status] ?? f.status, typeCode: f.typeCode, typeName: TYPE_NAMES[f.typeCode] ?? f.typeCode,
          townName: '中區', villageName: '大誠里', lon: at?.[0] ?? null, lat: at?.[1] ?? null, inView: !!at, layer: null, geomId: null,
          d: at ? Math.hypot(at[0] - cx, at[1] - cy) : 1e9 }
      })
      .sort((x, y) => x.d - y.d)
    const page = b.page ?? 1
    return send(res, 200, { total: rows.length, page, perPage: 50, items: rows.slice((page - 1) * 50, page * 50).map(({ d, ...r }) => r) })
  }
  if (u.pathname === '/api/edit/options') {
    return send(res, 200, {
      // 0055 起地標類的分類都不允許範圍（決策紀錄第 27 條）
      types: [
        { code: 'LMK', name: '地標', parent: null, allowsFootprint: false, allowsSite: true, roles: ['anchor', 'site', 'entrance'] },
        { code: 'LMK.LIFE', name: '生活機能設施及機構', parent: 'LMK', allowsFootprint: false, allowsSite: true, roles: ['anchor', 'site', 'entrance'] },
        { code: 'LMK.LIFE.CONV', name: '便利商店', parent: 'LMK.LIFE', allowsFootprint: false, allowsSite: true, roles: ['anchor', 'site', 'entrance'] },
        { code: 'LMK.LIFE.MARKET', name: '市場', parent: 'LMK.LIFE', allowsFootprint: false, allowsSite: true, roles: ['anchor', 'site', 'entrance'] },
        { code: 'LMK.LIFE.FOOD', name: '餐飲', parent: 'LMK.LIFE', allowsFootprint: false, allowsSite: true, roles: ['anchor', 'site', 'entrance'] },
      ],
      statuses: [
        { code: 'active', name: '使用中', visible: true }, { code: 'inactive', name: '停用／歇業', visible: false },
        { code: 'planned', name: '規劃', visible: false }, { code: 'demolished', name: '已消失', visible: false },
      ],
      // 0075：改走通用編輯的分類（界線指到 boundary；NAS 的 /api/map-style 有這個圖層）；0077 起含水系（編輯圖層 water）、0079 起含建物（building）；
      // 0082 起含地標（主點 landmark_point；0083 起帶 roleLayers：區塊畫在 landmark_area）
      layerTypes: [
        ...[['LMK', '地標', null], ['LMK.LIFE', '生活機能設施及機構', 'LMK'], ['LMK.LIFE.CONV', '便利商店', 'LMK.LIFE'], ['LMK.LIFE.MARKET', '市場', 'LMK.LIFE'],
          ['LMK.LIFE.FOOD', '餐飲', 'LMK.LIFE']].map(([code, name, parent]) => ({ code, name, parent, allowsFootprint: false, roles: ['anchor', 'site', 'entrance'],
          roleLayers: { anchor: 'landmark_point', site: 'landmark_area', entrance: 'landmark_point' }, layer: 'landmark_point', selectable: true })),
        ...BUILDING_TYPES.map(([code, name, parent]) => ({ code, name, parent, allowsFootprint: true, roles: ['footprint'], layer: 'building', selectable: true })),
        ...[['WTR', '水系', null], ['WTR.9510000', '河川及附屬設施', 'WTR'], ['WTR.9510100', '河川', 'WTR.9510000'], ['WTR.9520000', '面狀水域', 'WTR'],
          ['WTR.9520200', '池塘', 'WTR.9520000']].map(([code, name, parent]) =>
          ({ code, name, parent, allowsFootprint: false, roles: ['centerline', 'surface', 'anchor'], layer: 'water', selectable: true })),
        // 0085：交通（編輯圖層 transport）
        ...[['TRN', '交通', null], ['TRN.9420000', '道路', 'TRN'], ['TRN.9420600', '市區道路', 'TRN.9420000'], ['TRN.9420600.LV2', '二級道路', 'TRN.9420600'],
          ['TRN.9420600.LV4', '四級道路', 'TRN.9420600']].map(([code, name, parent]) =>
          ({ code, name, parent, allowsFootprint: false, roles: ['centerline', 'surface', 'anchor'],
             roleLayers: { centerline: 'transport', surface: 'transport', anchor: 'transport' }, layer: 'transport', selectable: true })),
        { code: 'BND', name: '界線', parent: null, allowsFootprint: false, roles: ['surface', 'centerline', 'anchor'], layer: 'boundary', selectable: true },
        { code: 'BND.9250000', name: '村(里)界', parent: 'BND', allowsFootprint: false, roles: ['surface', 'centerline', 'anchor'], layer: 'boundary', selectable: true },
      ],
      // 0079：哪些編輯圖層之間共端點連動（後台「圖層」分頁設定；預設建物↔水系，0083 起加建物↔地標範圍）
      layerLinks: LAYER_LINKS,
      // 與 0019 的預設值相同（只模擬回應形狀；改值要在資料庫改 core.app_setting）
      settings: {
        'edit.snap_px': { value: 10, min: 1, max: 30, unit: 'px', personal: true },
        'edit.shared_vertex_m': { value: 0.01, min: 0, max: 0.5, unit: 'm', personal: false },
        'edit.geom_moved_m': { value: 0.001, min: 0.0005, max: 0.01, unit: 'm', personal: false },
        'edit.suggest_building_m': { value: 30, min: 0, max: 200, unit: 'm', personal: false },
        'edit.merge_vertex_m': { value: 0.05, min: 0.001, max: 0.5, unit: 'm', personal: false },
        'edit.georef_outlier_m': { value: 1.0, min: 0.01, max: 50, unit: 'm', personal: false },
        'edit.georef_keep': { value: 20, min: 1, max: 200, unit: '份', personal: false },
      },
    })
  }
  // ---------------------------------------------------------------- 通用編輯（全面整合 U2；只模擬回應形狀與版本號，規則在資料庫，冒煙測試第 234、235 項）
  if (u.pathname === '/__shapes') { maxShapes = Number(u.searchParams.get('max')) || 5000; return send(res, 200, { maxShapes }) }
  if (u.pathname === '/api/edit/shapes' && req.method === 'GET') {
    const inactive = u.searchParams.get('inactive') === '1'
    const want = (u.searchParams.get('layer') ?? '').split(',')
    // 0087：同一個形狀先列畫它的那筆（路口）
    const rows = [...[...db.gshape.values()].map(gshapeRow), ...jlinks.map(linkRow)]
      .filter((r) => want.includes(r.layer) && r.status !== 'merged' && (inactive || r.status === 'active'))
    // 0143：超過上限的圖層回報總數；直接開 8099 的 /__shapes?max=2 可以把上限調小來看提示（這裡照順序留，資料庫是留靠近中心的）
    const max = maxShapes
    const truncated = []
    const kept = want.flatMap((layer) => {
      const list = rows.filter((r) => r.layer === layer)
      if (list.length > max) truncated.push({ layer, total: list.length })
      return list.slice(0, max)
    })
    return send(res, 200, { type: 'FeatureCollection', features: kept.map(toFeature), truncated })
  }
  const gsm = u.pathname.match(/^\/api\/edit\/shapes\/(\d+)$/)
  if (gsm) {
    const g = db.gshape.get(Number(gsm[1]))
    const fid = Number(u.searchParams.get('featureId'))
    if (req.method === 'GET') return g && g.featureId === fid ? send(res, 200, toFeature(gshapeRow(g))) : send(res, 404, { message: '找不到這個形狀' })
    if (req.method === 'PUT') {
      const b = await readBody(req)
      log.push({ method: 'PUT', path: u.pathname, body: b })
      const jobs = [{ id: Number(gsm[1]), featureId: b.featureId, baseVersion: b.baseVersion, geometry: b.geometry }, ...(b.linked ?? [])]
      // 0088：共用的路口面在道路底下只能看（資料庫 edit.trg_shape 擋）
      const ro = jobs.find((j) => jlinks.some((l) => l.geomId === j.id && l.featureId === j.featureId))
      if (ro) return send(res, 422, { message: `這是共用的面，由「${nameOf(db.gshape.get(ro.id).featureId)}」畫：在道路底下只能看，要改請選路口再改` })
      for (const j of jobs) {
        const x = db.gshape.get(j.id)
        if (!x || x.featureId !== j.featureId) return send(res, 404, { message: '找不到這個形狀（可能已拿掉，或圖徵已被合併）' })
        if (x.version !== j.baseVersion) return conflict(res, '這個形狀', x.version, j.baseVersion)
      }
      // 不同圖層要後台設定成連動（0079）
      const own = layerOf(db.gfeat.get(b.featureId), db.gshape.get(Number(gsm[1])).role)
      if ((b.linked ?? []).some((l) => !layerLinked(own, layerOf(db.gfeat.get(l.featureId), db.gshape.get(l.id).role)))) {
        return send(res, 400, { message: '只能和同一個圖層、或後台設定成連動的圖層的形狀一起修改共端點' })
      }
      // 單線標記（23-3）：只有中心線能標（0049）
      if (b.asShape !== undefined && db.gshape.get(Number(gsm[1])).role !== 'centerline') return send(res, 422, { message: '只有中心線能標成單線' })
      for (const j of jobs) Object.assign(db.gshape.get(j.id), { geom: multi(j.geometry), version: db.gshape.get(j.id).version + 1 })
      if (b.asShape !== undefined) db.gshape.get(Number(gsm[1])).asShape = b.asShape
      return send(res, 200, toFeature(gshapeRow(db.gshape.get(Number(gsm[1])))))
    }
    if (req.method === 'DELETE') {
      log.push({ method: 'DELETE', path: u.pathname, query: u.search })
      const f = db.gfeat.get(fid)
      if (g && isShared(g.id)) return send(res, 422, { message: `這是共用的面（「${nameOf(g.featureId)}」的路口面，道路一起連結），不能拿掉：要重切路口請刪除路口（面會併回道路）再切` })
      if (!g || !f || g.featureId !== fid) return send(res, 404, { message: '找不到這個形狀' })
      if (f.version !== Number(u.searchParams.get('baseVersion'))) return conflict(res, '這筆資料', f.version, u.searchParams.get('baseVersion'))
      if (g.version !== Number(u.searchParams.get('geomVersion'))) return conflict(res, '這個形狀', g.version, u.searchParams.get('geomVersion'))
      if ([...db.gshape.values()].filter((x) => x.featureId === fid).length < 2) return send(res, 422, { message: `這是「${f.name}」的最後一個形狀，拿掉之後地圖上會看不到：整筆不要了請刪除` })
      db.gshape.delete(g.id)
      f.version++
      return send(res, 200, toFeature(gfeatRow(f)))
    }
  }
  // 切路口（0088，T2b）：先預覽再確認。只模擬冒煙路 × 冒煙南北路那一處（點在 30 m 內）；道路面不真的扣（規則在資料庫，冒煙測試第 244、245 項）
  if ((u.pathname === '/api/edit/junctions/preview' || u.pathname === '/api/edit/junctions') && req.method === 'POST') {
    const b = await readBody(req)
    log.push({ method: 'POST', path: u.pathname, body: b })
    const confirm = u.pathname === '/api/edit/junctions'
    const [lon, lat] = b.at ?? []
    if (Math.hypot((lon - JX.at[0]) * 101700, (lat - JX.at[1]) * 110700) > 30) return send(res, 422, { message: '這裡沒有兩條以上的地面道路經過，不是路口' })
    if (jlinks.length) return send(res, 422, { message: '這裡已經有路口' })
    const roads = [9311, 9313]
    const info = { id: 9320, name: '冒煙路／冒煙南北路口', version: 1, geomId: 7706, area: 216, face: JX.face,
      roads: roads.map((r) => ({ id: r, name: nameOf(r), typeName: r === 9311 ? '市區道路二級' : '市區道路三級' })) }
    if (!confirm) return send(res, 200, info)
    if (JSON.stringify([...(b.expect?.roads ?? [])].sort()) !== JSON.stringify(roads)) {
      return send(res, 422, { message: '預覽之後這裡的道路被改過（或已經有人切了），切出來的會和預覽不同：請重新預覽' })
    }
    db.gfeat.set(9320, { id: 9320, name: info.name, shortName: null, typeCode: 'TRN.9420000', extraTypes: [], mainCode: 'TRN', status: 'active', noGeom: false,
      existFrom: null, existFromPrec: null, existTo: null, existToPrec: null, shapeZoom: null, shapeZoomAuto: null, shapeWidthM: null,
      generic: true, nMembers: 0, endStatus: 'demolished', version: 1, updatedAt: '2026-11-11T00:00:00Z', updatedBy: 'mock.editor' })
    db.gshape.set(7706, { id: 7706, featureId: 9320, role: 'surface', asShape: false, version: 1, sourceCode: 'T01', methodCode: 'junction_overlap', geom: JX.face })
    for (const r of roads) {
      jlinks.push({ geomId: 7706, featureId: r })
      groups.push({ child: 9320, parent: r })
    }
    // 道路面扣掉路口面（各分成兩塊；只模擬結果，規則在資料庫）
    const lo = (lon) => 24.13594 + ((lon - 120.6858) / 0.0048) * 0.0004
    const band = (a, b) => [[[a, lo(a)], [b, lo(b)], [b, lo(b) + 0.00012], [a, lo(a) + 0.00012], [a, lo(a)]]]
    Object.assign(db.gshape.get(7702), { geom: { type: 'MultiPolygon', coordinates: [band(120.6858, 120.68813), band(120.68827, 120.6906)] }, version: db.gshape.get(7702).version + 1 })
    Object.assign(db.gshape.get(7705), { geom: { type: 'MultiPolygon', coordinates: [
      [[[120.68813, 24.1355], [120.68827, 24.1355], [120.68827, 24.13613], [120.68813, 24.13612], [120.68813, 24.1355]]],
      [[[120.68813, 24.13625], [120.68827, 24.13626], [120.68827, 24.1370], [120.68813, 24.1370], [120.68813, 24.13625]]]] }, version: db.gshape.get(7705).version + 1 })
    return send(res, 201, info)
  }
  // 形狀操作（全面整合 U3，0076；只模擬回應形狀與版本號：面的合併只收在一起、不聯集，規則在資料庫，冒煙測試第 236 項）
  const gom = u.pathname.match(/^\/api\/edit\/shapes\/(\d+)\/(cut|join|merge-area|collect)$/)
  if (gom && req.method === 'POST') {
    const b = await readBody(req)
    log.push({ method: 'POST', path: u.pathname, body: b })
    const g = db.gshape.get(Number(gom[1]))
    if (!g || g.featureId !== b.featureId) return send(res, 404, { message: '找不到這個形狀' })
    const f = db.gfeat.get(b.featureId)
    if (gom[2] === 'cut') {
      if (g.version !== b.baseVersion) return conflict(res, '這個形狀', g.version, b.baseVersion)
      Object.assign(g, { geom: multi(b.keep), version: g.version + 1 })
      const n = cloneGeneric(b.featureId)
      db.gshape.set(++nextGeom, { id: nextGeom, featureId: n, role: 'centerline', asShape: false, version: 1, sourceCode: null, methodCode: 'manual_digitize', geom: multi(b.take) })
      f.version++
      return send(res, 200, toFeature(gfeatRow(db.gfeat.get(n))))
    }
    const o = db.gshape.get(b.otherId)
    if (!o || o.featureId !== b.otherFeatureId) return send(res, 404, { message: '找不到另一個形狀' })
    if (isShared(g.id) || isShared(o.id)) {
      return send(res, 422, { message: `這是共用的面（「${nameOf(isShared(g.id) ? g.featureId : o.featureId)}」的路口面，道路一起連結），不能做形狀操作：要重切路口請刪除路口（面會併回道路）再切` })
    }
    if (gom[2] === 'join') {
      if (g.version !== b.baseVersion) return conflict(res, '這個形狀', g.version, b.baseVersion)
      Object.assign(g, { geom: multi(b.geometry), version: g.version + 1 })
      db.gshape.delete(o.id)
      if (b.otherFeatureId !== b.featureId) mergeGeneric(b.featureId, b.otherFeatureId)
      return send(res, 200, toFeature(gfeatRow(f)))
    }
    if (f.version !== b.baseVersion) return conflict(res, '這筆資料', f.version, b.baseVersion)
    if (gom[2] === 'merge-area') {
      g.geom = { type: 'MultiPolygon', coordinates: [...g.geom.coordinates, ...o.geom.coordinates] }
      g.version++
      db.gshape.delete(o.id)
    }
    const moved = mergeGeneric(b.featureId, b.otherFeatureId)   // 併成多塊：另一個面搬過來成為另一個形狀
    return send(res, 200, { movedLocatedIn: moved })
  }
  const gsp = u.pathname.match(/^\/api\/edit\/features\/(\d+)\/split$/)
  if (gsp && req.method === 'POST') {
    const b = await readBody(req)
    log.push({ method: 'POST', path: u.pathname, body: b })
    const id = Number(gsp[1])
    const f = db.gfeat.get(id)
    if (!f) return send(res, 404, { message: '找不到這筆資料' })
    if (f.version !== b.baseVersion) return conflict(res, '這筆資料', f.version, b.baseVersion)
    const n = cloneGeneric(id)
    for (const t of b.take) {
      const g = db.gshape.get(t.geomId)
      const cur = t.geometry ? multi(t.geometry) : g.geom
      const take = cur.coordinates.filter((_, i) => t.parts.includes(i + 1))
      const rest = cur.coordinates.filter((_, i) => !t.parts.includes(i + 1))
      if (!rest.length) g.featureId = n
      else {
        Object.assign(g, { geom: { type: cur.type, coordinates: rest }, version: g.version + 1 })
        db.gshape.set(++nextGeom, { ...g, id: nextGeom, featureId: n, version: 1, geom: { type: cur.type, coordinates: take } })
      }
    }
    f.version++
    return send(res, 200, toFeature(gfeatRow(db.gfeat.get(n))))
  }
  if (u.pathname === '/api/edit/features' && req.method === 'POST') {
    const b = await readBody(req)
    log.push({ method: 'POST', path: u.pathname, body: b })
    const noGeom = b.noGeom === true
    // 沒有幾何（0078）：名稱必填、不能是建物、不帶形狀；child＝同時以 Group 收那一筆（規則在資料庫，冒煙測試第 230 項）
    if (noGeom && !b.name?.trim()) return send(res, 422, { message: '請填名稱：沒有幾何的圖徵在地圖上看不到，靠名稱找' })
    if (noGeom && b.typeCode.startsWith('STR.BLD')) return send(res, 422, { message: '建物一定要有建物面，不能新增沒有幾何的建物' })
    const child = noGeom && b.childId != null ? db.gfeat.get(b.childId) : null
    if (child && child.version !== b.childVersion) return conflict(res, '這筆資料', child.version, b.childVersion)
    if (!b.typeCode) return send(res, 400, { message: '請選擇主分類' })
    // 0082：新增時帶坐落於就一起建立（要是使用中的建物）
    if (b.locatedIn != null && !db.building.get(b.locatedIn)) return send(res, 422, { message: `請指定使用中的建物（#${b.locatedIn} 不是建物，或已不使用）` })
    // 0080：吸附到相鄰形狀的邊上加的頂點一起存
    const lerr = noGeom ? null : applyGenericLinked(b.linked)
    if (lerr) return send(res, 409, { message: lerr })
    const id = ++nextGeneric
    const mainCode = b.typeCode.split('.')[0]
    // 0107：英文名稱（前後空白去掉、空白＝沒有，同資料庫 edit.trg_feature）
    db.gfeat.set(id, { id, name: b.name, shortName: b.shortName, nameEn: b.nameEn?.trim() || null, typeCode: b.typeCode, extraTypes: b.extraTypes ?? [], mainCode,
      status: b.status ?? 'active', noGeom, existFrom: b.existFrom ?? null, existFromPrec: b.existFromPrec ?? null, existTo: b.existTo ?? null, existToPrec: b.existToPrec ?? null,
      shapeZoom: null, generic: true, nMembers: 0, endStatus: mainCode === 'LMK' ? 'inactive' : 'demolished', version: 1, updatedAt: '2026-11-03T00:00:00Z', updatedBy: 'mock.editor',
      ...(mainCode === 'LMK' ? { locatedIn: b.locatedIn ?? null, locatedReview: b.locatedIn != null ? 'confirmed' : null } : {}) })
    if (!noGeom) db.gshape.set(++nextGeom, { id: nextGeom, featureId: id, role: b.role, asShape: false, version: 1, sourceCode: null, methodCode: 'manual_digitize', geom: multi(b.geometry) })
    if (child) {
      groups.push({ child: b.childId, parent: id })
      child.version++
    }
    return send(res, 201, toFeature(gfeatRow(db.gfeat.get(id))))
  }
  const gfm = u.pathname.match(/^\/api\/edit\/features\/(\d+)(\/shapes)?$/)
  if (gfm && (!gfm[2] || req.method === 'POST')) {
    const id = Number(gfm[1])
    const f = db.gfeat.get(id)
    if (!f) return send(res, 404, { message: '找不到這筆資料' })
    if (gfm[2]) {
      const b = await readBody(req)
      log.push({ method: 'POST', path: u.pathname, body: b })
      if (f.version !== b.baseVersion) return conflict(res, '這筆資料', f.version, b.baseVersion)
      // 0082：地標主點最多 1、坐落於與區塊擇一（規則在資料庫，冒煙測試第 239 項）
      if (b.role === 'anchor' && [...db.gshape.values()].some((g) => g.featureId === id && g.role === 'anchor')) {
        return send(res, 422, { message: `圖徵 ${id} 的主點最多只能有 1 個（目前 2 個）：「${f.typeCode}」的規則；多塊請收在同一個形狀裡` })
      }
      if (b.role === 'site' && f.locatedIn) {
        return send(res, 422, { message: `圖徵 ${id} 坐落於建物，不能再以區塊為範圍（坐落於與區塊只能擇一）：要以區塊為範圍，請先解除坐落於` })
      }
      const lerr = applyGenericLinked(b.linked)
      if (lerr) return send(res, 409, { message: lerr })
      db.gshape.set(++nextGeom, { id: nextGeom, featureId: id, role: b.role, asShape: false, version: 1, sourceCode: null, methodCode: 'manual_digitize', geom: multi(b.geometry) })
      f.version++
      return send(res, 201, toFeature(gshapeRow(db.gshape.get(nextGeom))))
    }
    if (req.method === 'GET') return send(res, 200, toFeature(gfeatRow(f)))
    if (req.method === 'PUT') {
      const b = await readBody(req)
      log.push({ method: 'PUT', path: u.pathname, body: b })
      if (f.version !== b.baseVersion) return conflict(res, '這筆資料', f.version, b.baseVersion)
      // 沒有幾何的可以換到別的主要分類（0078，使用者 2026-11-04），建物除外；名稱不能清空
      if (f.noGeom && !b.name?.trim()) return send(res, 422, { message: '請填名稱：沒有幾何的圖徵在地圖上看不到，靠名稱找' })
      if (f.noGeom && b.typeCode.startsWith('STR.BLD')) return send(res, 422, { message: '建物一定要有建物面，沒有幾何的圖徵不能把主分類改成建物' })
      if (!f.noGeom && b.typeCode.split('.')[0] !== f.mainCode) return send(res, 422, { message: `主分類只能在「${f.mainCode}」底下改：要換到別的主要分類，請另建一筆再把這筆標為重複` })
      const ending = b.status !== f.status && b.status !== 'active'
      if (ending && activeMembers(id).length) return send(res, 422, { message: `底下還有使用中的子圖徵，請先處理：${activeMembers(id).map((g) => relItem(g.child).name).join('、')}` })
      // 0061：從這一筆解除坐落於的地標（0080 由建物的存檔搬過來；記成否決，任何一筆版本號不符就整批不存）
      const unlink = b.unlinkOccupants ?? []
      for (const u2 of unlink) {
        const o = db.gfeat.get(u2.id)
        if (!o || o.version !== u2.baseVersion) return send(res, 409, { message: `「${o?.name ?? u2.id}」已被其他人修改，請重新載入後再編輯` })
      }
      for (const u2 of unlink) Object.assign(db.gfeat.get(u2.id), { locatedIn: null, locatedReview: null, version: db.gfeat.get(u2.id).version + 1 })
      // 0082：坐落於（undefined＝不改、null＝解除）；只能坐落於使用中的建物、與區塊擇一；存檔即確認自動配對的
      const { baseVersion, unlinkOccupants, locatedIn, nameEn, ...rest } = b
      // 0107：英文名稱（undefined＝不改；前後空白去掉、空白＝清掉）
      if (nameEn !== undefined) f.nameEn = nameEn?.trim() || null
      if (locatedIn !== undefined && locatedIn !== null) {
        if (f.mainCode === 'STR') return send(res, 422, { message: '建物不能坐落於建物' })
        if (!db.building.get(locatedIn) || db.building.get(locatedIn).status !== 'active') return send(res, 422, { message: `請指定使用中的建物（#${locatedIn} 不是建物，或已不使用）` })
        if ([...db.gshape.values()].some((g) => g.featureId === id && g.role === 'site')) {
          return send(res, 422, { message: '這一筆以區塊為範圍，不能再坐落於建物（坐落於與區塊只能擇一）：要坐落於建物，請先拿掉區塊' })
        }
      }
      const mainCode = b.typeCode.split('.')[0]
      Object.assign(f, rest, { mainCode, endStatus: mainCode === 'LMK' ? 'inactive' : 'demolished', version: f.version + 1, updatedBy: 'mock.editor' })
      if (locatedIn !== undefined) Object.assign(f, { locatedIn, locatedReview: locatedIn === null ? null : 'confirmed' })
      if (ending) endBuildingGroups(id)
      return send(res, 200, toFeature(gfeatRow(f)))
    }
    if (req.method === 'DELETE') {
      const base = Number(u.searchParams.get('baseVersion'))
      if (base !== f.version) return conflict(res, '這筆資料', f.version, base)
      if (activeMembers(id).length) return send(res, 422, { message: `底下還有使用中的子圖徵，請先處理：${activeMembers(id).map((g) => relItem(g.child).name).join('、')}` })
      Object.assign(f, { status: f.endStatus, existTo: '2026-11-03', existToPrec: 'D', version: f.version + 1 })
      // 結束時坐落於也結束；地標歇業時底下建物的 Group 結束（0062）
      if (f.mainCode === 'LMK') Object.assign(f, { locatedIn: null, locatedReview: null })
      endBuildingGroups(id)
      return send(res, 200, toFeature(gfeatRow(f)))
    }
  }
  // 關係樹（0061）：讀、Group 的加入與解除、標為重複、取消重複（只模擬回應形狀與版本號；規則在資料庫，冒煙測試第 213～216 項）
  // 形狀（0063）
  const shm = u.pathname.match(/^\/api\/edit\/features\/(\d+)\/shapes$/)
  if (shm) {
    const r = shapesOf(Number(shm[1]))
    return r ? send(res, 200, { shapes: r }) : send(res, 404, { message: '找不到這筆資料' })
  }
  // 用編號找一筆（0065，搜尋框的「#編號」；只模擬回應形狀，規則在資料庫 edit.locate_feature，冒煙測試第 223 項）
  const lcm = u.pathname.match(/^\/api\/edit\/features\/(\d+)\/locate$/)
  if (lcm) {
    const id = Number(lcm[1])
    const self = relItem(id)
    if (!self) return send(res, 404, { message: '找不到這筆資料' })
    // 0070：沒有幾何的位置與外接範圍取成員（規則在資料庫，冒煙測試第 230 項）
    const noGeom = db.bare.has(id)
    const ss = noGeom ? groups.filter((g) => g.parent === id).flatMap((g) => shapesOf(g.child) ?? []) : (shapesOf(id) ?? [])
    const bb = ss.length ? [Math.min(...ss.map((x) => x.bbox[0])), Math.min(...ss.map((x) => x.bbox[1])), Math.max(...ss.map((x) => x.bbox[2])), Math.max(...ss.map((x) => x.bbox[3]))] : null
    const ref = (rel) => { const h = history.find((x) => x.from === id && x.rel === rel && !x.validTo); return h ? { id: h.to, name: relItem(h.to)?.name ?? null } : null }
    // 0070：noGeom（假資料都有形狀；沒有幾何的位置取成員，規則在資料庫，冒煙測試第 230 項）
    return send(res, 200, { ...self, noGeom, duplicateOf: ref('duplicate_of'), mergedInto: ref('merged_into'),
      lon: bb ? (bb[0] + bb[2]) / 2 : null, lat: bb ? (bb[1] + bb[3]) / 2 : null, bbox: bb })
  }
  const rm = u.pathname.match(/^\/api\/edit\/features\/(\d+)\/(relations|group|duplicate|unduplicate)$/)
  if (rm) {
    const id = Number(rm[1])
    const self = db.gfeat.get(id)
    if (!self) return send(res, 404, { message: '找不到這筆資料' })
    if (rm[2] === 'relations') return send(res, 200, relationsOf(id))
    const b = await readBody(req)
    log.push({ method: rm[2].toUpperCase(), id, body: b })
    if (b.baseVersion !== self.version) return send(res, 409, { message: `這筆資料已被其他人修改（目前版本 ${self.version}，你編輯的是版本 ${b.baseVersion}），請重新載入後再編輯` })
    if (rm[2] === 'group') {
      const [child, parent] = b.role === 'parent' ? [id, b.otherId] : [b.otherId, id]
      const i = groups.findIndex((g) => g.child === child && g.parent === parent)
      if (b.on && i < 0) groups.push({ child, parent })
      if (!b.on) {
        if (i < 0) return send(res, 422, { message: '這兩筆之間沒有 Group 關係（可能已被別人解除），請重新載入' })
        endGroup(i)
      }
    } else if (rm[2] === 'duplicate') {
      if (groups.some((g) => g.parent === id)) return send(res, 422, { message: '這一筆底下還有 Group 的子圖徵：先把它們歸到別的父圖徵（例如保留的那一筆），再標為重複' })
      for (let i = groups.length - 1; i >= 0; i--) if (groups[i].child === id) endGroup(i)
      if (self.mainCode === 'LMK') Object.assign(self, { locatedIn: null, locatedReview: null })
      history.push({ from: id, to: b.keepId, rel: 'duplicate_of' })
      Object.assign(self, { status: 'duplicate', existTo: '2026-10-29' })
    } else {
      if (self.status !== 'duplicate') return send(res, 422, { message: '這一筆不是「重複」，不用取消' })
      const h = history.find((x) => x.from === id && x.rel === 'duplicate_of' && !x.validTo)
      if (h) h.validTo = '2026-10-29'
      Object.assign(self, { status: 'active', existTo: null })
    }
    self.version++
    return send(res, 200, relationsOf(id))
  }
  // 父圖徵與子圖徵一起結束（0058；0083 起在 /api/edit/features 底下）：建物子圖徵不列（0062）；各自依主要分類結束
  const pm = u.pathname.match(/^\/api\/edit\/features\/(\d+)\/parts$/)
  if (pm) {
    const kids = activeMembers(Number(pm[1])).filter((g) => !db.building.has(g.child)).map((g) => ({ id: g.child, name: relItem(g.child).name }))
    return send(res, 200, { parts: kids })
  }
  const cm = u.pathname.match(/^\/api\/edit\/features\/(\d+)\/close-with-parts$/)
  if (cm && req.method === 'POST') {
    const b = await readBody(req)
    log.push({ method: 'CLOSE_WITH_PARTS', id: Number(cm[1]), body: b })
    const p0 = db.gfeat.get(Number(cm[1]))
    if (!p0) return send(res, 404, { message: '找不到這筆資料' })
    if (p0.version !== b.baseVersion) return conflict(res, '這筆資料', p0.version, b.baseVersion)
    for (const pid of [...b.partIds, Number(cm[1])]) {
      const x = db.gfeat.get(pid)
      Object.assign(x, { status: x.endStatus, version: x.version + 1, ...(x.mainCode === 'LMK' ? { locatedIn: null, locatedReview: null } : {}) })
      endBuildingGroups(pid)
    }
    return send(res, 200, toFeature(gfeatRow(p0)))
  }
  // 分類屬性（0043）：只模擬回應形狀與「編輯前的值不符回 409」；型別、範圍、路徑的檢查在資料庫（冒煙測試第 157～165 項）
  const am = u.pathname.match(/^\/api\/edit\/features\/(\d+)\/attrs$/)
  if (am) {
    const id = Number(am[1])
    const f = db.gfeat.get(id)
    if (!f) return send(res, 404, { message: '找不到這筆資料' })
    const store = attrValues.get(id) ?? {}
    attrValues.set(id, store)
    if (req.method === 'PATCH') {
      const b = await readBody(req)
      log.push({ method: 'PATCH_ATTRS', id, body: b })
      const cur = (store[b.typeCode] ??= {})
      for (const k of Object.keys(b.values)) {
        if ((cur[k] ?? null) !== (b.expected?.[k] ?? null)) {
          const d = ATTR_DEFS.find((x) => String(x.id) === k)
          return send(res, 409, { message: `「${d?.name ?? k}」已被其他人修改，請重新載入後再改` })
        }
      }
      for (const [k, v] of Object.entries(b.values)) {
        if (v === null || v === '') delete cur[k]
        else cur[k] = typeof v === 'string' ? v.trim() : v
      }
      return send(res, 200, { attrs: cur })
    }
    const types = [f.typeCode, ...(f.extraTypes ?? [])]
    return send(res, 200, { classes: types.map((t, i) => classAttrs(t, i === 0, store[t] ?? {})) })
  }
  // 定位檔（0098；決策紀錄第 35 條 3b2）：只模擬回應形狀（一份記在記憶體，重開假後端就沒了）；格式規則在資料庫，冒煙測試第 259～261 項。
  // 檔名 fail-save.* 模擬資料庫擋下（400）
  // 我的定位檔（0105）：清單新的在前、不帶控制點；刪除找不到回 404（同後端）
  // 向量檔（0106）：?kind=vector，影像、向量檔分開記（鍵是「種類:SHA-256」，同資料庫的 UNIQUE (owner, kind, sha256)）；帶 vector（檔案資訊）
  const gkind = u.searchParams.get('kind') === 'vector' ? 'vector' : 'image'
  if (u.pathname === '/api/edit/georef' && req.method === 'GET') {
    const records = [...georefStore.values()].filter((r) => r.kind === gkind).sort((x, y) => (x.updatedAt < y.updatedAt ? 1 : x.updatedAt > y.updatedAt ? -1 : 0)).map((r) => ({
      kind: r.kind, sha256: r.sha256, fileName: r.fileName, fileSize: r.fileSize, width: r.width, height: r.height, vector: r.vector ?? null, srid: r.srid, method: r.method,
      pointCount: r.points?.length ?? 0, enabledCount: (r.points ?? []).filter((p) => p.enabled).length, origin: r.origin, createdAt: r.createdAt, updatedAt: r.updatedAt,
    }))
    return send(res, 200, { records })
  }
  const grm = u.pathname.match(/^\/api\/edit\/georef\/([0-9a-fA-F]{64})$/)
  if (grm) {
    const sha = grm[1].toLowerCase()
    const key = `${gkind}:${sha}`
    if (req.method === 'GET') return send(res, 200, { record: georefStore.get(key) ?? null })
    if (req.method === 'DELETE') {
      log.push({ method: 'GEOREF-DELETE', sha, kind: gkind })
      if (!georefStore.delete(key)) return send(res, 404, { message: '沒有這份定位檔（或不是你存的）' })
      return send(res, 200, { deleted: true })
    }
    if (req.method === 'PUT') {
      const b = await readBody(req)
      log.push({ method: 'GEOREF', sha, srid: b.srid, fileName: b.fileName, points: b.points?.length, origin: b.origin })
      if (/^fail-save\./.test(b.fileName ?? '')) return send(res, 400, { message: '控制點：點號 #1 重複（假後端模擬）' })
      const kind = b.kind ?? 'image'
      // 方法分種類、向量檔要有檔案資訊（規則在資料庫 0106，這裡只模擬擋下的樣子）
      if (kind === 'vector' && (b.method !== 'pwaffine' || !b.vector)) return send(res, 400, { message: '向量檔的演算方法要是 pwaffine（分段仿射）（假後端模擬）' })
      const old = georefStore.get(`${kind}:${sha}`)
      const iso = new Date(Date.now() + 8 * 3600_000).toISOString().slice(0, 19) + '+08:00'
      const r = {
        kind, sha256: sha, fileName: b.fileName, fileSize: b.fileSize, width: kind === 'vector' ? null : b.width, height: kind === 'vector' ? null : b.height,
        vector: kind === 'vector' ? b.vector : null, method: b.method, points: b.points, srid: b.srid ?? 3826,
        origin: 'origin' in b ? b.origin : old?.origin ?? null, owner: 'mock.editor', createdAt: old?.createdAt ?? iso, updatedAt: iso,
      }
      georefStore.set(`${kind}:${sha}`, r)
      // 每人保留 20 份（0106；規則在資料庫 core.georef_trim，這裡只模擬回應的樣子：最久沒儲存的先刪）
      const all = [...georefStore.entries()].sort((x, y) => (x[1].updatedAt < y[1].updatedAt ? 1 : x[1].updatedAt > y[1].updatedAt ? -1 : 0))
      const evicted = all.slice(20).map(([k, v]) => { georefStore.delete(k); return { kind: v.kind, fileName: v.fileName, sha256: v.sha256 } })
      return send(res, 200, { record: { ...r, evicted } })
    }
  }
  // 讀入向量檔（只模擬回應形狀：轉檔在後端容器的 GDAL，部署後的 gdal-check.sh 驗；檔名 v8.dgn 模擬讀不了）
  if (u.pathname === '/api/edit/vector-import' && req.method === 'POST') {
    const chunks = []
    for await (const ch of req) chunks.push(ch)
    const name = u.searchParams.get('name') ?? ''
    log.push({ method: 'IMPORT', name, srs: u.searchParams.get('srs'), encoding: u.searchParams.get('encoding'), bytes: Buffer.concat(chunks).length })
    if (name === 'v8.dgn') return send(res, 422, { message: '讀不了這個 DGN：可能是 V8 版（開放的轉檔工具只讀得了 V7）。請在 MicroStation 另存成 DXF 或 V7 的 DGN 再讀' })
    const sq = [[120.6870, 24.1383], [120.6874, 24.1383], [120.6874, 24.1386], [120.6870, 24.1386], [120.6870, 24.1383]]
    // 平面坐標（plane，3c1）：只模擬回應的形狀，數字是大約的 3826；本地坐標（srs=local）的是原值、沒有經緯度
    const feat = (layer, coordinates) => ({ type: 'Feature', properties: { Layer: layer }, geometry: { type: 'LineString', coordinates } })
    if (u.searchParams.get('srs') === 'local') {
      return send(res, 200, {
        layers: [{
          name: 'entities', count: 2, sourceCount: 3, srsFrom: 'local', geojson: null, planeSrid: null,
          plane: { type: 'FeatureCollection', features: [feat('BLD', [[0, 0], [40, 0], [40, 30], [0, 30], [0, 0]]), feat('RD', [[-40, 55], [200, 55]])] },
        }],
        warnings: [],
      })
    }
    // 國外的檔（F2）：檔名含 nairobi 時回奈洛比的兩筆，平面坐標是 UTM 37S
    if (/nairobi/i.test(name)) {
      // 經緯度 ↔ EPSG:32737（pyproj 算的）
      const NAI = [[[36.82, -1.29], [257422.7797, 9857312.0679]], [[36.8206, -1.29], [257489.5765, 9857312.1251]], [[36.8206, -1.2895], [257489.5291, 9857367.4307]], [[36.82, -1.2895], [257422.7324, 9857367.3735]], [[36.82, -1.29], [257422.7797, 9857312.0679]], [[36.819, -1.2892], [257311.3759, 9857400.4614]], [[36.8215, -1.2892], [257589.6959, 9857400.6998]]]
      const pick = (k) => ({ type: 'FeatureCollection', features: [
        { type: 'Feature', properties: { NAME: 'A' }, geometry: { type: 'Polygon', coordinates: [NAI.slice(0, 5).map((r) => r[k])] } },
        { type: 'Feature', properties: { NAME: 'B' }, geometry: { type: 'LineString', coordinates: NAI.slice(5).map((r) => r[k]) } }] })
      return send(res, 200, { layers: [{ name: 'nairobi', count: 2, sourceCount: 2, srsFrom: 'file', fields: [{ name: 'NAME', type: 'String', width: 10 }], geojson: pick(0), plane: pick(1), planeSrid: 32737 }], warnings: [] })
    }
    const to3826 = ([lon, lat]) => [Math.round((218000 + (lon - 120.687) * 101600) * 1000) / 1000, Math.round((2670300 + (lat - 24.1378) * 110700) * 1000) / 1000]
    // 屬性編輯與輸出（決策紀錄第 43 條）：檔名含 zones 時回一個有欄位定義的面圖層（20×15＝300 筆方格），測虛擬捲動、型別、選取
    if (/zones/i.test(name)) {
      const kinds = [['R3', '第三種住宅區'], ['C2', '第二種商業區'], ['P', '公園用地'], ['S', '學校用地'], ['R', '道路用地']]
      const feats = []
      const plane = []
      for (let j = 0; j < 15; j++) {
        for (let i = 0; i < 20; i++) {
          const k = (i * 7 + j * 3) % kinds.length
          const x0 = 120.6855 + i * 0.00012, y0 = 24.1370 + j * 0.00011
          const ring = [[x0, y0], [x0 + 0.0001, y0], [x0 + 0.0001, y0 + 0.00009], [x0, y0 + 0.00009], [x0, y0]]
          const props = { ZONE_CODE: kinds[k][0], 分區名稱: kinds[k][1], AREA: Math.round((800 + ((i * 131 + j * 71) % 900) + 0.37) * 100) / 100, 公告發布日期: k === 2 ? '2021/03/02' : '2019/06/14', 備註: (i + j) % 9 === 0 ? '臨計畫道路' : null }
          feats.push({ type: 'Feature', properties: props, geometry: { type: 'Polygon', coordinates: [ring] } })
          plane.push({ type: 'Feature', properties: props, geometry: { type: 'Polygon', coordinates: [ring.map(to3826)] } })
        }
      }
      return send(res, 200, {
        layers: [{
          name: 'zones', count: feats.length, sourceCount: feats.length, srsFrom: 'file',
          fields: [{ name: 'ZONE_CODE', type: 'String', width: 10 }, { name: '分區名稱', type: 'String', width: 40 }, { name: 'AREA', type: 'Real', width: 12, precision: 2 },
            { name: '公告發布日期', type: 'Date', width: 10 }, { name: '備註', type: 'String', width: 80 }],
          geojson: { type: 'FeatureCollection', features: feats }, plane: { type: 'FeatureCollection', features: plane },
        }],
        warnings: [],
      })
    }
    // 幾何編輯（V2，決策紀錄第 43 條）：parcels＝相鄰共邊的面（4×3，共用的頂點完全相同）＋一筆三塊的多塊面；
    // cad.dxf＝CAD 的線：封閉的建物外框（兩棟共用一邊）、頭尾差 3 cm 的、差 0.4 m 的、等高線（封閉）與道路（開放）
    const from3826 = ([x, y]) => [120.687 + (x - 218000) / 101600, 24.1378 + (y - 2670300) / 110700]
    const both = (props, type, planeCoords, map) => ({
      geo: { type: 'Feature', properties: props, geometry: { type, coordinates: map(planeCoords, from3826) } },
      pl: { type: 'Feature', properties: props, geometry: { type, coordinates: planeCoords } },
    })
    const deep = (c, f) => (typeof c[0] === 'number' ? f(c) : c.map((x) => deep(x, f)))
    if (/parcels/i.test(name)) {
      const out = []
      const X0 = 217880, Y0 = 2670290, W = 20, H = 15
      for (let j = 0; j < 3; j++) {
        for (let i = 0; i < 4; i++) {
          const x = X0 + i * W, y = Y0 + j * H
          const ring = [[x, y], [x + W, y], [x + W, y + H], [x, y + H], [x, y]]
          out.push(both({ PARCEL: `${j + 1}-${i + 1}`, 地目: (i + j) % 2 ? '建' : '田' }, 'Polygon', [ring], deep))
        }
      }
      const sqAt = (x, y, s) => [[[x, y], [x + s, y], [x + s, y + s], [x, y + s], [x, y]]]
      out.push(both({ PARCEL: '學校', 地目: '學' }, 'MultiPolygon', [sqAt(X0, Y0 + 60, 8), sqAt(X0 + 20, Y0 + 60, 18), sqAt(X0 + 50, Y0 + 60, 12)], deep))
      return send(res, 200, {
        layers: [{
          name: 'parcels', count: out.length, sourceCount: out.length, srsFrom: 'file',
          fields: [{ name: 'PARCEL', type: 'String', width: 12 }, { name: '地目', type: 'String', width: 4 }],
          geojson: { type: 'FeatureCollection', features: out.map((o) => o.geo) }, plane: { type: 'FeatureCollection', features: out.map((o) => o.pl) },
        }],
        warnings: [],
      })
    }
    if (/cad.*\.dxf$/i.test(name)) {
      const X0 = 217950, Y0 = 2670330
      // 顏色（V3）：真的後端把 OGR_STYLE 換成隱藏屬性 _cad_color；白色（色號 7）、黃色（2）測淺色底圖上的換色
      const COLOR = { BLDG_RC: '#ff0000', BLDG_BRICK: '#ffff00', CONTOUR: '#00a000', ROAD: '#ffffff', HYDRANT: '#ff0000', NOTE: '#000000' }
      const L = (layer, c) => both({ Layer: layer, Text: null, _cad_color: COLOR[layer] }, 'LineString', c, deep)
      // 文字（使用者 2026-11-25「直接將 DXF 的 Text 值 label 在地圖上」）：真的後端在樣式是 LABEL 時帶 _cad_label（角度）；
      // 照管線 DXF：消防栓的點與它的編號在同一處、道路名稱轉 15 度、一筆空白的文字
      const P = (layer, c, text, angle) => both({ Layer: layer, Text: text, _cad_color: COLOR[layer], ...(angle === undefined ? {} : { _cad_label: angle }) }, 'Point', c, deep)
      const out = [
        L('BLDG_RC', [[X0, Y0], [X0 + 12, Y0], [X0 + 12, Y0 + 10], [X0, Y0 + 10], [X0, Y0]]),
        L('BLDG_RC', [[X0 + 12, Y0], [X0 + 25, Y0], [X0 + 25, Y0 + 10], [X0 + 12, Y0 + 10], [X0 + 12, Y0]]),
        L('BLDG_BRICK', [[X0, Y0 + 20], [X0 + 9, Y0 + 20], [X0 + 9, Y0 + 28], [X0, Y0 + 28], [X0 + 0.03, Y0 + 20]]),
        L('BLDG_BRICK', [[X0 + 15, Y0 + 20], [X0 + 24, Y0 + 20], [X0 + 24, Y0 + 28], [X0 + 15, Y0 + 28], [X0 + 15.4, Y0 + 20]]),
        L('CONTOUR', [[X0 - 10, Y0 - 10], [X0 + 40, Y0 - 12], [X0 + 42, Y0 + 40], [X0 - 12, Y0 + 42], [X0 - 10, Y0 - 10]]),
        L('ROAD', [[X0 - 20, Y0 + 15], [X0 + 60, Y0 + 15]]),
        P('HYDRANT', [X0 + 30, Y0 + 5], null),
        P('HYDRANT', [X0 + 30.2, Y0 + 5], '3-19-1F1', 0),
        P('NOTE', [X0 + 35, Y0 + 16], '中山路', 15),
        P('NOTE', [X0 + 5, Y0 + 5], 'RC2', 0),
        P('NOTE', [X0 + 45, Y0 + 30], '', 0),
      ]
      return send(res, 200, {
        layers: [{
          name: 'entities', count: out.length, sourceCount: out.length, srsFrom: 'chosen', fields: [{ name: 'Layer', type: 'String' }, { name: 'Text', type: 'String' }],
          geojson: { type: 'FeatureCollection', features: out.map((o) => o.geo) }, plane: { type: 'FeatureCollection', features: out.map((o) => o.pl) },
        }],
        warnings: [],
      })
    }
    const lines = [['BLD', sq], ['RD', [[120.6866, 24.1388], [120.6890, 24.1388]]]]
    return send(res, 200, {
      layers: [{
        name: 'entities', count: 2, sourceCount: 3, srsFrom: 'chosen', fields: [{ name: 'Layer', type: 'String' }],
        geojson: { type: 'FeatureCollection', features: lines.map(([l, c]) => feat(l, c)) },
        plane: { type: 'FeatureCollection', features: lines.map(([l, c]) => feat(l, c.map(to3826))) },
      }],
      warnings: [],
    })
  }
  // 輸出向量檔（決策紀錄第 43 條）：只模擬回應的形狀（轉檔在後端容器的 GDAL，部署後實測）；請求內容記在 /__log，回一個假的檔
  if (u.pathname === '/api/edit/vector-export' && req.method === 'POST') {
    const chunks = []
    for await (const ch of req) chunks.push(ch)
    const b = JSON.parse(Buffer.concat(chunks).toString('utf8'))
    log.push({
      method: 'EXPORT', format: b.format, srs: b.srs, encoding: b.encoding, name: b.name,
      layers: (b.layers ?? []).map((l) => ({ name: l.name, located: l.located, fields: l.fields, count: l.features.length, first: l.features[0] })),
    })
    if (b.name === 'fail') return send(res, 422, { message: '圖層「x」轉不出來（ERROR 1: 假的錯誤）' })
    const type = b.format === 'gpkg' ? 'application/geopackage+sqlite3' : b.format === 'geojson' && b.layers.length === 1 ? 'application/geo+json' : 'application/zip'
    res.writeHead(200, { 'Content-Type': type, 'Cache-Control': 'no-store', 'X-Fgis-Warnings': encodeURIComponent(JSON.stringify(['假的警告：Value truncated'])) })
    return res.end(Buffer.from(`MOCK ${b.format} ${b.layers.length}`))
  }
  // 系統圖徵匯出（0112；開發期程第 12 項）：只模擬回應的形狀（選圖徵在資料庫、轉檔在後端，部署後實測）；請求記在 /__log
  if (u.pathname === '/api/edit/feature-export' && req.method === 'POST') {
    const chunks = []
    for await (const ch of req) chunks.push(ch)
    const b = JSON.parse(Buffer.concat(chunks).toString('utf8'))
    log.push({ method: 'FEATURE-EXPORT', ...b })
    if (b.mode === 'count') {
      const all = [
        { key: 'landmark_point:point', count: 12 }, { key: 'landmark_area:area', count: 3 }, { key: 'building:area', count: 30 },
        { key: 'transport:line', count: 5 }, { key: 'transport:area', count: 4 },
      ]
      const layers = b.layers ? all.filter((l) => b.layers.includes(l.key)) : all
      return send(res, 200, {
        layers, total: layers.reduce((n, l) => n + l.count, 0), features: 40,
        fields: [{ id: 5, name: '地上樓層', dataType: 'integer', ownerName: '建物' }, { id: 6, name: '建物結構', dataType: 'code', ownerName: '建物' },
          { id: 9, name: '地上樓層', dataType: 'integer', ownerName: '車站' }],
      })
    }
    if (b.name === 'fail') return send(res, 422, { message: '圖徵太多（超過 50,000 筆）：請多加條件或縮小範圍' })
    const type = b.format === 'gpkg' ? 'application/geopackage+sqlite3' : b.format === 'geojson' && b.layers.length === 1 ? 'application/geo+json' : 'application/zip'
    res.writeHead(200, { 'Content-Type': type, 'Cache-Control': 'no-store', 'X-Fgis-Warnings': encodeURIComponent(JSON.stringify([])) })
    return res.end(Buffer.from(`MOCK ${b.format} ${b.layers.length}`))
  }
  // 整批匯入成系統圖徵（0135）：只模擬回應的形狀（規則在資料庫 edit.import_*，NAS 冒煙測試第 347～350 項）；圖徵不會真的出現在地圖上。
  // 建物給點會被擋；名稱含「重複」的標成疑似重複；撤銷時名稱含「改過」的留下
  // 0136：外部識別碼匯入過的算更新（名稱一樣算沒有變動）；名稱含「人工」或「住宅」的多一個名稱的差異（zones 測試檔重新匯入時看得到差異）
  if (u.pathname.startsWith('/api/edit/import/')) {
    const chunks = []
    for await (const ch of req) chunks.push(ch)
    const b = chunks.length ? JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}') : {}
    const judge = (r) => (!r.type ? '請選擇主分類' : r.type.startsWith('STR.BLD') && r.g?.type === 'Point' ? '「建物」不能有點' : null)
    const bm = u.pathname.match(/^\/api\/edit\/import\/batches\/(\d+)\/(rows|finish|undo|problems|conflicts|resolve)$/)
    const info = (x) => ({ ...x.head, nOk: x.items.filter((i) => i.status === 'ok').length, nFailed: x.items.filter((i) => i.status === 'failed').length,
      nUndone: x.items.filter((i) => i.status === 'undone').length, nKept: x.items.filter((i) => i.status === 'kept').length,
      nNew: x.items.filter((i) => i.status !== 'failed' && i.action === 'new').length, nUpdated: x.items.filter((i) => i.status !== 'failed' && i.action === 'update').length,
      nSame: x.items.filter((i) => i.status !== 'failed' && i.action === 'same').length, nConflicts: x.conflicts.filter((c) => c.status === 'open').length })
    const actionOf = (scheme, r) => {
      const hit = r.ext && scheme ? importedExt.get(`${scheme}|${r.ext}`) : null
      if (!hit) return { action: 'new', conflicts: 0 }
      const conflicts = /人工|住宅/.test(r.name ?? '') ? 1 : 0
      return { action: hit.name === r.name && !conflicts ? 'same' : 'update', conflicts, id: hit.id, hit }
    }
    if (u.pathname === '/api/edit/import/missing' && req.method === 'POST') {
      const have = new Set(b.exts)
      const items = [...importedExt.entries()].filter(([k]) => k.startsWith(`${b.scheme}|`) && !have.has(k.slice(b.scheme.length + 1)))
        .map(([k, v]) => ({ id: v.id, name: v.name, ext: k.slice(b.scheme.length + 1) }))
      return send(res, 200, { missing: { n: items.length, items: items.slice(0, 100) } })
    }
    if (u.pathname === '/api/edit/import/check' && req.method === 'POST') {
      log.push({ method: 'IMPORT-CHECK', srid: b.srid, scheme: b.scheme, n: b.rows.length, first: b.rows[0] })
      return send(res, 200, { results: b.rows.map((r) => {
        const e = judge(r)
        const a = e ? {} : actionOf(b.scheme, r)
        return { row: r.row, ok: !e, ...(e ? { error: e } : { action: a.action, conflicts: a.conflicts, ...(a.id ? { id: a.id } : {}) }),
          dups: !a.id && /重複/.test(r.name ?? '') ? [{ id: 9805, name: '既有的', why: 'shape' }] : [] }
      }) })
    }
    if (u.pathname === '/api/edit/import/batches' && req.method === 'GET') return send(res, 200, { batches: [...importBatches.values()].reverse().map(info) })
    if (u.pathname === '/api/edit/import/batches' && req.method === 'POST') {
      const id = importBatches.size + 1
      importBatches.set(id, { head: { id, createdBy: 'mock', createdAt: new Date().toISOString(), fileName: b.fileName, layerName: b.layerName ?? '', srid: b.srid,
        scheme: b.scheme, mapping: b.mapping, nRows: b.nRows, status: 'running', finishedAt: null, undoneAt: null, undoneBy: null }, items: [], conflicts: [] })
      log.push({ method: 'IMPORT-BEGIN', ...b })
      return send(res, 200, { id })
    }
    const x = bm && importBatches.get(Number(bm[1]))
    if (!x) return send(res, 404, { message: '沒有這個匯入批次' })
    if (bm[2] === 'rows') {
      if (x.head.status !== 'running') return send(res, 400, { message: '這一批已經結束，不能再寫入' })
      await new Promise((ok) => setTimeout(ok, 300))
      const results = b.rows.filter((r) => !x.items.some((i) => i.row === r.row)).map((r) => {
        const e = judge(r)
        const a = e ? null : actionOf(x.head.scheme, r)
        const it = e ? { row: r.row, status: 'failed', error: e } : { row: r.row, status: 'ok', id: a.id ?? nextGeneric++, name: r.name, action: a.action }
        x.items.push(it)
        if (a?.hit) {
          if (a.conflicts) x.conflicts.push({ id: 7000 + x.conflicts.length + 100 * x.head.id, featureId: a.id, name: a.hit.name, path: 'name', status: 'open', current: { name: a.hit.name }, incoming: { name: r.name } })
          else a.hit.name = r.name
        } else if (a && r.ext && x.head.scheme) importedExt.set(`${x.head.scheme}|${r.ext}`, { id: it.id, name: r.name })
        return e ? { row: r.row, ok: false, error: e } : { row: r.row, ok: true, id: it.id, action: a.action, conflicts: a.conflicts }
      })
      log.push({ method: 'IMPORT-ROWS', id: x.head.id, n: b.rows.length })
      return send(res, 200, { results })
    }
    if (bm[2] === 'finish') {
      x.head.finishedAt = new Date().toISOString()
      if (mockReview.on) {   // 0139：自成一批送審
        x.head.status = 'pending'
        return send(res, 200, { batch: { ...info(x), review: queueImport(x.head.id, `import_run:${x.items.length}`, x.head.fileName) } })
      }
      x.head.status = 'done'
      return send(res, 200, { batch: info(x) })
    }
    if (mockReview.on && bm[2] === 'undo') return send(res, 200, { batch: { ...info(x), deleted: 0, kept: [], review: queueImport(x.head.id, 'import_undo', x.head.fileName) } })
    if (mockReview.on && bm[2] === 'resolve') {
      return send(res, 200, { results: [], review: queueImport(x.head.id, `import_resolve_${b.take ? 'take' : 'keep'}:${b.ids.length}`, x.head.fileName) })
    }
    if (bm[2] === 'conflicts') return send(res, 200, { conflicts: x.conflicts })
    if (bm[2] === 'resolve') {
      const results = x.conflicts.filter((c) => b.ids.includes(c.id) && c.status === 'open').map((c) => {
        c.status = b.take ? 'take_incoming' : 'keep_current'
        return { id: c.id, ok: true }
      })
      log.push({ method: 'IMPORT-RESOLVE', id: x.head.id, ids: b.ids, take: b.take })
      return send(res, 200, { results })
    }
    if (bm[2] === 'problems') return send(res, 200, { problems: x.items.filter((i) => i.status === 'failed' || i.status === 'kept').map((i) => ({ row: i.row, status: i.status, id: i.id, error: i.error })) })
    if (x.head.status === 'undone') return send(res, 400, { message: '這一批已經撤銷過了' })
    let deleted = 0
    let restored = 0
    const kept = []
    for (const i of x.items.filter((i) => i.status === 'ok' || i.status === 'kept')) {
      if (/改過/.test(i.name ?? '')) { i.status = 'kept'; i.error = '匯入後被修改過'; kept.push({ row: i.row, id: i.id, error: i.error }) } else {
        i.status = 'undone'
        if (i.action === 'update') restored++
        else if (i.action !== 'same') {
          deleted++
          for (const [k, v] of importedExt) if (v.id === i.id) importedExt.delete(k)
        }
      }
    }
    for (const c of x.conflicts) if (c.status === 'open') c.status = 'obsolete'
    x.head.status = kept.length ? 'partly_undone' : 'undone'
    x.head.undoneAt = new Date().toISOString()
    return send(res, 200, { batch: { ...info(x), deleted, restored, kept } })
  }
  // 地標、區塊、沒有幾何、建物、水系的舊路徑（0083 以前）：拿掉了（不要轉給 NAS，部署之前那裡還有舊的）
  if (/^\/api\/edit\/(landmarks|sites|bare|buildings|water)(\/|$)/.test(u.pathname)) return send(res, 404, { message: '這個路徑已經拿掉（改走通用編輯）' })
  // 其他：轉給 NAS（圖磚、樣式、搜尋…）
  const target = new URL(req.url, NAS)
  const p = http.request(target, { method: req.method, headers: { ...req.headers, host: target.host } }, (r) => {
    res.writeHead(r.statusCode, r.headers)
    r.pipe(res)
  })
  p.on('error', (e) => send(res, 502, { message: String(e) }))
  req.pipe(p)
}).listen(PORT, () => console.log(`mock edit api on ${PORT} → ${NAS}`))
