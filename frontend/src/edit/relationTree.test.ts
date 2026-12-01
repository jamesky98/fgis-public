import { describe, expect, it } from 'vitest'
import type { RelationItem, Relations } from '@/shared/edit/api'
import { relationRows, type TreeInput } from './relationTree'

const it_ = (id: number, name: string, kind: RelationItem['kind'] = 'landmark', extra: Partial<RelationItem> = {}): RelationItem =>
  ({ id, name, status: 'active', statusName: '使用中', version: 3, typeCode: 'LMK.X', typeName: '百貨公司', kind, ...extra })

const base = (self: RelationItem, more: Partial<Relations> = {}): Relations =>
  ({ self, locatedIn: [], occupants: [], parents: [], children: [], history: [], ...more })

const input = (relations: Relations, more: Partial<TreeInput> = {}): TreeInput =>
  ({ relations, located: null, pendingUnlink: new Set(), closed: new Set(), ...more })

const labels = (rows: ReturnType<typeof relationRows>) => rows.map((r) => '  '.repeat(r.level - 1) + r.label)

describe('relationRows（0061：屬性頁籤第 3 區的關係樹）', () => {
  it('地標：這一筆是根；坐落於照表單、歸屬於、底下的、歷史；空的群組放一列「沒有」', () => {
    const rows = relationRows(input(base(it_(1, '中友百貨'), {
      children: [it_(2, 'A 棟'), it_(3, 'B 棟')],
    }), { located: { mode: 'located_in', buildingId: 9, buildingName: '中友大樓' } }))
    expect(labels(rows)).toEqual([
      '中友百貨',
      '  坐落於', '    中友大樓',
      '  歸屬於', '    沒有',
      '  底下的', '    A 棟', '    B 棟',
      '  歷史', '    沒有',
    ])
    const loc = rows.find((r) => r.label === '中友大樓')!
    expect([loc.canUnlink, loc.icon, loc.item?.id]).toEqual([true, 'building', 9])
    expect(rows.find((r) => r.label === '底下的')!.count).toBe(2)
  })

  it('建物：坐落在這棟的取代坐落於；待解除的畫成灰色、不能再解除', () => {
    const rows = relationRows(input(base(it_(9, '綜合大樓', 'building'), {
      occupants: [it_(11, '文學院'), it_(12, '中文系')],
    }), { pendingUnlink: new Set([12]) }))
    expect(rows.map((r) => r.label).slice(0, 4)).toEqual(['綜合大樓', '坐落在這棟的', '文學院', '中文系'])
    expect(rows.some((r) => r.label === '坐落於')).toBe(false)
    const a = rows.find((r) => r.label === '文學院')!
    const b = rows.find((r) => r.label === '中文系')!
    expect([a.canUnlink, a.pendingUnlink, b.canUnlink, b.pendingUnlink, b.muted]).toEqual([true, false, false, true, true])
  })

  it('以區塊為範圍的地標：坐落於沒有「＋」（區塊與坐落於只能擇一）', () => {
    const rows = relationRows(input(base(it_(1, '中興大學')), { located: { mode: 'site', buildingId: null, buildingName: '' } }))
    const g = rows.find((r) => r.label === '坐落於')!
    expect([g.addHint, g.note.includes('區塊')]).toEqual(['', true])
  })

  it('歷史：依方向寫「重複於」「被標為重複的」；只能看；重複的那一筆動作是「取消重複…」', () => {
    const keep = relationRows(input(base(it_(1, '審計新村'), {
      history: [it_(5, '審計新村', 'landmark', { relType: 'duplicate_of', dir: 'in', validFrom: '2026-10-29' })],
    })))
    const h = keep.find((r) => r.kind === 'item' && r.group === 'history')!
    expect([h.label, h.canUnlink, h.canShow, h.muted]).toEqual(['被標為重複的：審計新村', false, true, true])
    expect(keep.find((r) => r.label === '歷史')!.action).toBe('標為重複…')
    const dup = relationRows(input(base(it_(5, '審計新村', 'landmark', { status: 'duplicate', statusName: '重複' }), {
      history: [it_(1, '審計新村', 'landmark', { relType: 'duplicate_of', dir: 'out' })],
    })))
    expect(dup.find((r) => r.label === '歷史')!.action).toBe('取消重複…')
    // 0070：歸屬於可以新增沒有形狀的上級（台灣大道、組織）
    expect(keep.find((r) => r.label === '歸屬於')!.action).toBe('新增沒有形狀的上級…')
    expect(dup.find((r) => r.group === 'history' && r.kind === 'item')!.label).toBe('重複於：審計新村')
  })

  it('歷史：結束的 Group 寫「曾歸屬於」「曾在底下的」，帶結束日期（0062）', () => {
    const bld = relationRows(input(base(it_(9, '中友百貨A棟', 'building'), {
      history: [it_(1, '中友百貨', 'landmark', { relType: 'grouped_in', dir: 'out', validFrom: '2026-10-29', validTo: '2026-11-03', status: 'inactive', statusName: '停用／歇業' })],
    })))
    const h = bld.find((r) => r.group === 'history' && r.kind === 'item')!
    expect([h.label, h.muted, h.canUnlink, h.canShow]).toEqual(['曾歸屬於：中友百貨', true, false, true])
    expect(h.note).toBe('百貨公司・停用／歇業・2026-10-29 起・2026-11-03 止')
    const unit = relationRows(input(base(it_(1, '中友百貨'), {
      history: [it_(9, '中友百貨A棟', 'building', { relType: 'grouped_in', dir: 'in', validTo: '2026-11-03' })],
    })))
    expect(unit.find((r) => r.group === 'history' && r.kind === 'item')!.label).toBe('曾在底下的：中友百貨A棟')
  })

  it('收合：收起來的群組不列下層，但仍標可以展開；導引線：後面還有兄弟的畫到底、最後一個畫一半', () => {
    const rel = base(it_(1, '甲'), { parents: [it_(2, '乙')], children: [it_(3, '丙'), it_(4, '丁')] })
    const rows = relationRows(input(rel, { closed: new Set(['children']) }))
    const kids = rows.find((r) => r.label === '底下的')!
    expect([kids.expandable, kids.open]).toEqual([true, false])
    expect(rows.some((r) => r.label === '丙')).toBe(false)
    const open = relationRows(input(rel))
    // 歸屬於（不是最後一個群組）：自己那一格直線畫到底；它底下的乙：上一層（歸屬於）後面還有兄弟 → 那一格畫直線
    const par = open.find((r) => r.label === '歸屬於')!
    const b = open.find((r) => r.label === '乙')!
    expect(par.cells).toEqual([{ v: 'full', h: true }])
    expect(b.cells).toEqual([{ v: 'full', h: false }, { v: 'half', h: true }])
    // 歷史是最後一個群組：自己那一格畫一半；它底下那一列的上一層格子不畫直線
    const his = open.find((r) => r.label === '歷史')!
    const none = open[open.length - 1]
    expect(his.cells).toEqual([{ v: 'half', h: true }])
    expect(none.cells).toEqual([{ v: 'none', h: false }, { v: 'half', h: true }])
  })
})
