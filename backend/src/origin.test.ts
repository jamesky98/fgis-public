import { describe, expect, it } from 'vitest'
import { originAllowed, parseOriginList } from './origin.js'

describe('originAllowed（會改變狀態的請求的來源檢查）', () => {
  it('與 Host 同主機同埠就放行：區網 IP、對外 IP、No-IP、Cloudflare 的網域都不必登記', () => {
    expect(originAllowed('http://192.168.1.20:8088', '192.168.1.20:8088', [])).toBe(true)
    expect(originAllowed('http://203.0.113.7:8088', '203.0.113.7:8088', [])).toBe(true)
    expect(originAllowed('http://fgis.ddns.net:8088', 'fgis.ddns.net:8088', [])).toBe(true)
    expect(originAllowed('https://map.example.com', 'map.example.com', [])).toBe(true)
  })

  it('大小寫、Host 帶預設埠不影響', () => {
    expect(originAllowed('https://Map.Example.com', 'map.example.COM:443', [])).toBe(true)
    expect(originAllowed('http://map.example.com', 'map.example.com:80', [])).toBe(true)
  })

  it('別的網站、埠不同、只差在子網域都擋', () => {
    expect(originAllowed('https://evil.example', 'map.example.com', [])).toBe(false)
    expect(originAllowed('http://192.168.1.20:9999', '192.168.1.20:8088', [])).toBe(false)
    expect(originAllowed('https://evil.map.example.com', 'map.example.com', [])).toBe(false)
    // 預設埠只對自己的協定去掉：http 的 443 不是預設埠
    expect(originAllowed('http://map.example.com', 'map.example.com:443', [])).toBe(false)
  })

  it('Origin 是 null、不是網址、不是 http(s)，或沒有 Host 都擋', () => {
    expect(originAllowed('null', 'map.example.com', [])).toBe(false)
    expect(originAllowed('not a url', 'map.example.com', [])).toBe(false)
    expect(originAllowed('file://map.example.com', 'map.example.com', [])).toBe(false)
    expect(originAllowed('https://map.example.com', undefined, [])).toBe(false)
  })

  it('不同源但在允許清單裡就放行（開發用的網址）', () => {
    expect(originAllowed('http://localhost:5173', '192.168.1.20:8088', ['http://localhost:5173'])).toBe(true)
    expect(originAllowed('http://localhost:5174', '192.168.1.20:8088', ['http://localhost:5173'])).toBe(false)
  })
})

describe('parseOriginList', () => {
  it('逗號分隔、去空白與結尾斜線、空值不算', () => {
    expect(parseOriginList(' http://a.com/ ,, https://b.com:8443 ')).toEqual(['http://a.com', 'https://b.com:8443'])
    expect(parseOriginList('')).toEqual([])
    expect(parseOriginList(undefined)).toEqual([])
  })
})
