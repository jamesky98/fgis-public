import { describe, expect, it } from 'vitest'
import { createReadGate, readKey } from './readGate'

const box = [120.68, 24.13, 120.69, 24.14]
const key = readKey(['building', 'water'], box, false)

describe('readGate', () => {
  it('自動觸發、和上一次完全相同：不送', () => {
    const g = createReadGate()
    expect(g.begin(key, true)).toBe(true)
    expect(g.begin(key, true)).toBe(false)
  })
  it('主動要求的一律送（剛存檔，同一個範圍資料也變了），送過之後自動的不再送', () => {
    const g = createReadGate()
    g.begin(key, true)
    expect(g.begin(key, false)).toBe(true)
    expect(g.begin(key, true)).toBe(false)
  })
  it('只和最後一次比：移走再移回來要重讀', () => {
    const g = createReadGate()
    g.begin(key, true)
    expect(g.begin(readKey(['building', 'water'], [120.7, 24.13, 120.71, 24.14], false), true)).toBe(true)
    expect(g.begin(key, true)).toBe(true)
  })
  it('讀失敗之後同一個範圍要再讀', () => {
    const g = createReadGate()
    g.begin(key, true)
    g.reset()
    expect(g.begin(key, true)).toBe(true)
  })
  it('圖層、範圍、含歇業任一不同就是不同的一次；浮點尾數不算', () => {
    expect(readKey(['building'], box, false)).not.toBe(key)
    expect(readKey(['building', 'water'], [120.68, 24.13, 120.69, 24.1401], false)).not.toBe(key)
    expect(readKey(['building', 'water'], box, true)).not.toBe(key)
    expect(readKey(['building', 'water'], box.map((v) => v + 1e-12), false)).toBe(key)
  })
})
