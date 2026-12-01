import { describe, expect, it } from 'vitest'
import { clampSplit, splitAt, splitByKey, SPLIT_DEFAULT, SPLIT_MAX, SPLIT_MIN } from './paneSplit'

describe('對位模式的分隔條（使用者 2026-11-22）', () => {
  it('游標位置換成比例：左緣到右緣之間', () => {
    expect(splitAt(300, 100, 1100)).toBe(0.2)
    expect(splitAt(800, 100, 1100)).toBe(0.7)
    // 窗格不是從 0 開始（左邊還有東西）：要扣掉左緣
    expect(splitAt(600, 100, 1100)).toBe(0.5)
  })
  it('拖到太邊邊：兩邊都至少留 15%', () => {
    expect(splitAt(100, 100, 1100)).toBe(SPLIT_MIN)
    expect(splitAt(-500, 100, 1100)).toBe(SPLIT_MIN)
    expect(splitAt(1100, 100, 1100)).toBe(SPLIT_MAX)
    expect(splitAt(9999, 100, 1100)).toBe(SPLIT_MAX)
    // 剛好在邊界上不夾
    expect(splitAt(250, 100, 1100)).toBe(0.15)
    expect(splitAt(950, 100, 1100)).toBe(0.85)
  })
  it('寬度是 0 或反過來：回預設，不除以 0', () => {
    expect(splitAt(500, 500, 500)).toBe(SPLIT_DEFAULT)
    // 左右反過來：不擋的話會算成 (300−900)/(100−900)＝0.75（不能選剛好算成 0.5 的位置，錯的也會蒙對）
    expect(splitAt(300, 900, 100)).toBe(SPLIT_DEFAULT)
  })
  it('讀設定：壞掉的值回預設、超出範圍夾回、存到 0.1%', () => {
    expect(clampSplit(undefined)).toBe(SPLIT_DEFAULT)
    expect(clampSplit('0.3')).toBe(SPLIT_DEFAULT)
    expect(clampSplit(Number.NaN)).toBe(SPLIT_DEFAULT)
    expect(clampSplit(0)).toBe(SPLIT_MIN)
    expect(clampSplit(1)).toBe(SPLIT_MAX)
    expect(clampSplit(0.33333)).toBe(0.333)
    expect(clampSplit(0.6666)).toBe(0.667)
  })
  it('鍵盤：左右一次 5%、Home／End 到兩端、其他鍵不處理', () => {
    expect(splitByKey(0.5, 'ArrowLeft')).toBe(0.45)
    expect(splitByKey(0.5, 'ArrowRight')).toBe(0.55)
    expect(splitByKey(0.17, 'ArrowLeft')).toBe(SPLIT_MIN)
    expect(splitByKey(0.83, 'ArrowRight')).toBe(SPLIT_MAX)
    expect(splitByKey(0.5, 'Home')).toBe(SPLIT_MIN)
    expect(splitByKey(0.5, 'End')).toBe(SPLIT_MAX)
    expect(splitByKey(0.5, 'Enter')).toBeNull()
  })
})
