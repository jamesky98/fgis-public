import { describe, expect, it } from 'vitest'
import { DYN_START, parseDynInput } from './dynInput'

describe('移動、複製時游標旁的輸入（仿 AutoCAD 動態輸入）', () => {
  it('點基準點：x,y 是絕對坐標（TWD97）；@ 相對、單一數字不行', () => {
    expect(parseDynInput('217940.5,2670320', 'base')).toEqual({ kind: 'abs', x: 217940.5, y: 2670320 })
    expect(parseDynInput('#217940,2670320', 'base')).toEqual({ kind: 'abs', x: 217940, y: 2670320 })
    expect(parseDynInput('@1,2', 'base')).toHaveProperty('error')
    expect(parseDynInput('12', 'base')).toHaveProperty('error')
  })
  it('點目的點：預設是相對（位移）；# 是絕對、@ 也是相對；單一數字是沿游標方向的距離', () => {
    expect(parseDynInput('10,-5.5', 'dest')).toEqual({ kind: 'rel', dx: 10, dy: -5.5 })
    expect(parseDynInput('@-3,0', 'dest')).toEqual({ kind: 'rel', dx: -3, dy: 0 })
    expect(parseDynInput('#217900,2670368', 'dest')).toEqual({ kind: 'abs', x: 217900, y: 2670368 })
    expect(parseDynInput('25', 'dest')).toEqual({ kind: 'dist', d: 25 })
    expect(parseDynInput('-2.5', 'dest')).toEqual({ kind: 'dist', d: -2.5 })
  })
  it('全形數字、逗號、空白都收；格式不對、空的、距離 0 回說明', () => {
    expect(parseDynInput(' １０ ， ５ ', 'dest')).toEqual({ kind: 'rel', dx: 10, dy: 5 })
    expect(parseDynInput('10,5,3', 'dest')).toHaveProperty('error')
    expect(parseDynInput('a,5', 'dest')).toHaveProperty('error')
    expect(parseDynInput('', 'dest')).toHaveProperty('error')
    expect(parseDynInput('0', 'dest')).toHaveProperty('error')
    expect(parseDynInput('@5', 'dest')).toHaveProperty('error')
  })
  it('開始打字的按鍵：數字、正負號、小數點、逗號、@、#；字母不算', () => {
    expect(['1', '-', '.', ',', '@', '#', '+'].every((k) => DYN_START.test(k))).toBe(true)
    expect(['a', 'Enter', ' '].some((k) => DYN_START.test(k))).toBe(false)
  })
})
