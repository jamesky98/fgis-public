// 第三方套件的授權清單（決策紀錄第 47 條）：模組路徑找套件目錄、輸出格式
import { describe, expect, it } from 'vitest'
import { formatLicenses, packageDirOf } from './thirdPartyLicenses'

describe('packageDirOf', () => {
  it('取最後一個 node_modules 之後的套件；scope 兩層；Windows 路徑與查詢字串', () => {
    expect(packageDirOf('/w/node_modules/ol/layer/VectorTile.js')).toBe('/w/node_modules/ol')
    expect(packageDirOf(String.raw`E:\w\node_modules\@vue\runtime-core\dist\x.js`)).toBe('E:/w/node_modules/@vue/runtime-core')
    expect(packageDirOf('/w/node_modules/a/node_modules/b/index.js?commonjs-proxy')).toBe('/w/node_modules/a/node_modules/b')
    expect(packageDirOf('/w/src/main.ts')).toBeNull()
    expect(packageDirOf('/w/node_modules/@scope')).toBeNull()
  })
})

describe('formatLicenses', () => {
  it('依名稱排序，每個套件附授權全文；沒有授權檔時寫明', () => {
    const out = formatLicenses([
      { name: 'zeta', version: '1.0.0', license: 'MIT', text: 'MIT License\nCopyright (c) Z' },
      { name: 'alpha', version: '2.0.0', license: 'ISC', text: null },
    ], 'HEADER')
    expect(out.indexOf('alpha@2.0.0  (ISC)')).toBeLessThan(out.indexOf('zeta@1.0.0  (MIT)'))
    expect(out).toContain('Copyright (c) Z')
    expect(out).toContain('(no license file in the package')
    expect(out.startsWith('HEADER')).toBe(true)
  })
})
