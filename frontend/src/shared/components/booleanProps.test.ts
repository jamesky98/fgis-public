// Vue 把沒傳的 boolean prop 當成 false（不是 undefined）。可省略的 boolean prop 沒寫預設值時，
// 「沒傳＝用預設行為」的判斷（如 `props.x !== false`）永遠不成立，而且不報錯。
// 2026-10-13～18：MapView 的 syncHash 因此在瀏覽、編輯頁都是 false，兩頁互換時地圖回到預設畫面（使用者回報；踩過的坑第七節）。
// 這裡編譯每個 .vue，檢查型別含 Boolean、可省略的 prop 都有 default；語意本來就是「沒傳＝false」的列在 ALLOW 並寫理由。
import { compileScript, parse } from 'vue/compiler-sfc'
import { describe, expect, it } from 'vitest'

// 所有 .vue 的原始碼（Vite 在測試時展開；鍵是 /src/… 的路徑）
const SOURCES = import.meta.glob<string>('/src/**/*.vue', { query: '?raw', import: 'default', eager: true })
const ALLOW: Record<string, string> = {
  'shared/components/MapView.vue:basemap': '「false 或不給＝沒有底圖」，沒傳當 false 正是要的意思',
}

/** 編譯後的 props 定義裡，型別含 Boolean、required: false、沒有 default 的 prop 名稱 */
function optionalBooleansWithoutDefault(code: string): string[] {
  const out: string[] = []
  for (const m of code.matchAll(/^\s+(\w+): \{ type: ([^}]*?), required: false(, default)?/gm)) {
    if (/\bBoolean\b/.test(m[2]) && !m[3]) out.push(m[1])
  }
  return out
}

describe('可省略的 boolean prop 都要有預設值', () => {
  it('偵測函式本身：沒有 default 的抓得到、有 default 的不抓', () => {
    const bad = parse('<script setup lang="ts">defineProps<{ a?: boolean; b?: number }>()</script>').descriptor
    const good = parse('<script setup lang="ts">withDefaults(defineProps<{ a?: boolean }>(), { a: true })</script>').descriptor
    expect(optionalBooleansWithoutDefault(compileScript(bad, { id: 'bad' }).content)).toEqual(['a'])
    expect(optionalBooleansWithoutDefault(compileScript(good, { id: 'good' }).content)).toEqual([])
  })

  const files = Object.keys(SOURCES)
  it('有找到 .vue 檔（避免路徑錯了變成什麼都沒檢查）', () => {
    expect(files.length).toBeGreaterThan(10)
    expect(files.some((f) => f.endsWith('/MapView.vue'))).toBe(true)
  })

  for (const f of files) {
    const rel = f.replace(/^\/src\//, '')
    it(rel, () => {
      const { descriptor } = parse(SOURCES[f], { filename: rel })
      if (!descriptor.scriptSetup && !descriptor.script) return
      const code = compileScript(descriptor, { id: rel }).content
      const missing = optionalBooleansWithoutDefault(code).filter((p) => !ALLOW[`${rel}:${p}`])
      expect(missing, `${rel} 的 ${missing.join('、')} 沒有預設值：沒傳時 Vue 會給 false`).toEqual([])
    })
  }
})
