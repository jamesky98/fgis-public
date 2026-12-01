import { describe, expect, it } from 'vitest'
import { sanitizeSvg } from './svg.js'

const ok = (s: string) => {
  const r = sanitizeSvg(s)
  if ('error' in r) throw new Error(r.error)
  return r
}

describe('sanitizeSvg（上傳圖示的清理，0048）', () => {
  it('一般的單色圖示：只留圖形，顏色改成 currentColor、none 保留，加上 xmlns', () => {
    const r = ok('<?xml version="1.0"?><!-- 註解 --><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24px">'
      + '<path d="M3 3h18v18H3z" fill="#ff0000"/><circle cx="12" cy="12" r="4" fill="none" stroke="#000"/></svg>')
    expect(r.svg).toBe('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M3 3h18v18H3z" fill="currentColor"/>'
      + '<circle cx="12" cy="12" r="4" fill="none" stroke="currentColor"/></svg>')
  })

  it('程式、樣式、連結、內嵌文件連同內容拿掉，並列出拿掉了什麼', () => {
    const r = ok('<svg viewBox="0 0 24 24" onload="alert(1)"><script>alert(2)</script><style>path{fill:red}</style>'
      + '<defs><linearGradient id="a"/></defs><title>標題</title><image href="https://x.example/a.png"/>'
      + '<a href="javascript:alert(3)"><path d="M0 0h1"/></a><path d="M1 1h2" style="fill:url(#a)" onclick="x()"/></svg>')
    expect(r.svg).toBe('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M1 1h2"/></svg>')
    expect(r.removed).toEqual(expect.arrayContaining(['svg 的 onload', 'script', 'style', 'defs', 'title', 'image', 'a', 'path 的 style', 'path 的 onclick']))
  })

  it('命名空間宣告不列在「拿掉了什麼」（根元素一律重新加上 xmlns）', () => {
    const r = ok('<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 24 24" onload="x()"><path d="M0 0h1"/></svg>')
    expect(r.removed).toEqual(['svg 的 onload'])
    expect(r.svg.startsWith('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">')).toBe(true)
  })

  it('屬性值有奇怪的字元就丟掉那個屬性（不是整個拒絕）', () => {
    const r = ok('<svg viewBox="0 0 10 10"><path d="M0 0&#x3c;script" transform="translate(1,2) rotate(45)"/><rect x="1" y="1" width="2" height="2" transform="url(#x)"/></svg>')
    expect(r.svg).toBe('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><path transform="translate(1,2) rotate(45)"/><rect x="1" y="1" width="2" height="2"/></svg>')
  })

  it('沒有 viewBox 時用 width、height 補；都沒有就拒絕', () => {
    expect(ok('<svg width="32" height="16px"><path d="M0 0h1"/></svg>').svg).toContain('viewBox="0 0 32 16"')
    expect(sanitizeSvg('<svg><path d="M0 0h1"/></svg>')).toEqual({ error: expect.stringContaining('viewBox') })
  })

  it('拒絕：DOCTYPE／實體／CDATA、不是 svg 開頭、兩個根、沒關閉、標籤對不上、圖形之間的文字、清理後沒有圖形、太大', () => {
    const bad = [
      '<!DOCTYPE svg [<!ENTITY x "y">]><svg viewBox="0 0 1 1"><path d="M0 0"/></svg>',
      '<svg viewBox="0 0 1 1"><![CDATA[x]]><path d="M0 0"/></svg>',
      '<div><svg viewBox="0 0 1 1"></svg></div>',
      '<svg viewBox="0 0 1 1"><path d="M0 0"/></svg><svg viewBox="0 0 1 1"></svg>',
      '<svg viewBox="0 0 1 1"><g><path d="M0 0"/></svg>',
      '<svg viewBox="0 0 1 1"><g><path d="M0 0"/></rect></g></svg>',
      '<svg viewBox="0 0 1 1">文字<path d="M0 0"/></svg>',
      '<svg viewBox="0 0 1 1"><text>A</text></svg>',
      '<svg viewBox="0 0 1 1"><path d="' + 'M0 0h1'.repeat(20000) + '"/></svg>',
      '',
    ]
    for (const b of bad) expect(sanitizeSvg(b)).toHaveProperty('error')
  })

  it('巢狀的 svg 當成要拿掉的元素（只留一層根）', () => {
    const r = ok('<svg viewBox="0 0 2 2"><svg viewBox="0 0 1 1"><path d="M9 9"/></svg><path d="M0 0h1"/></svg>')
    expect(r.svg).toBe('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2 2"><path d="M0 0h1"/></svg>')
  })

  it('清理結果過得了資料庫那一關的檢查（core.map_icon_svg_ok 的規則，在這裡照抄驗一次）', () => {
    const r = ok('<svg viewBox="0 0 24 24"><g fill="#123456" stroke-linecap="round"><path d="M1 1L23 23"/></g></svg>')
    const dbOk = (s: string) => s.length >= 20 && s.length <= 20000 && /^<svg[\s>]/i.test(s.trim()) && /<\/svg>$/i.test(s.trim())
      && !/<\s*(script|foreignobject|iframe|image|use|style|a)[\s>/]/i.test(s) && !/<!(doctype|entity|\[cdata)/i.test(s)
      && !/\son[a-z]+\s*=/i.test(s) && !/(href|javascript:|url\(|@import)/i.test(s)
    expect(dbOk(r.svg)).toBe(true)
  })
})
