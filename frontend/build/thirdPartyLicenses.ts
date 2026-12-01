// 第三方套件的授權清單（決策紀錄第 47 條決定一第 4 點；開發期程第 16 項）：
// 打包時壓縮會拿掉套件的授權註解，MIT、BSD、ISC 都要求散布時附上授權聲明，所以另外產生 third-party-licenses.txt
// （「關於」頁的程式授權連到它）。只列實際打進產物的套件：從各個輸出 chunk 的模組路徑找出 node_modules 底下的套件，
// 讀它的 package.json（名稱、版本、授權）與授權檔全文。建置工具（Vite、Tailwind 的編譯器等）不進產物，不列。
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Plugin } from 'vite'

/** 模組路徑 → 套件目錄（取最後一個 node_modules 之後的套件；@scope/name 兩層） */
export function packageDirOf(id: string): string | null {
  const p = id.replace(/\\/g, '/').replace(/^\0/, '').split('?')[0]
  const i = p.lastIndexOf('/node_modules/')
  if (i < 0) return null
  const rest = p.slice(i + '/node_modules/'.length).split('/')
  const n = rest[0].startsWith('@') ? 2 : 1
  if (rest.length <= n) return null
  return p.slice(0, i + '/node_modules/'.length) + rest.slice(0, n).join('/')
}

const LICENSE_FILE = /^(licen[cs]e|copying|notice)(\.(md|txt|markdown))?$/i

export type PackageLicense = { name: string; version: string; license: string; text: string | null }

export function readPackageLicense(dir: string): PackageLicense | null {
  const pj = join(dir, 'package.json')
  if (!existsSync(pj)) return null
  const p = JSON.parse(readFileSync(pj, 'utf8')) as { name?: string; version?: string; license?: unknown; licenses?: unknown }
  const lic = typeof p.license === 'string' ? p.license
    : Array.isArray(p.licenses) ? p.licenses.map((l) => (l as { type?: string }).type ?? '?').join(' OR ') : 'UNKNOWN'
  const files = readdirSync(dir).filter((f) => LICENSE_FILE.test(f)).sort()
  const text = files.length ? files.map((f) => readFileSync(join(dir, f), 'utf8').trim()).join('\n\n') : null
  return { name: p.name ?? dir, version: p.version ?? '?', license: lic, text }
}

export function formatLicenses(list: PackageLicense[], header: string): string {
  const parts = [...list].sort((a, b) => a.name.localeCompare(b.name)).map((p) =>
    [`${p.name}@${p.version}  (${p.license})`, '-'.repeat(72), p.text ?? '(no license file in the package; see the license field above)'].join('\n'))
  return [header, ...parts].join('\n\n\n') + '\n'
}

/**
 * extra：只進 CSS 的套件（FlyonUI、Tailwind 的 preflight）——CSS 不在 chunk 的模組清單裡，所以另外列（root 底下的 node_modules）
 */
export function thirdPartyLicenses(extra: readonly string[] = ['flyonui', 'tailwindcss'], fileName = 'third-party-licenses.txt'): Plugin {
  let root = process.cwd()
  return {
    name: 'fgis-third-party-licenses',
    apply: 'build',
    configResolved(c) {
      root = c.root
    },
    generateBundle(_opts, bundle) {
      const dirs = new Set<string>()
      for (const out of Object.values(bundle)) {
        if (out.type !== 'chunk') continue
        for (const id of out.moduleIds) {
          const d = packageDirOf(id)
          if (d) dirs.add(d)
        }
      }
      for (const name of extra) dirs.add(join(root, 'node_modules', name))
      const list = [...dirs].map(readPackageLicense).filter((x): x is PackageLicense => !!x)
      // 同一個套件被巢狀安裝成不同版本時各列一次；完全相同的只列一次
      const uniq = [...new Map(list.map((p) => [`${p.name}@${p.version}`, p])).values()]
      const header = [
        'Third-party software included in the fGIS web front end',
        'fGIS 網頁前端內含的第三方軟體與其授權',
        '',
        `Packages: ${uniq.length}. fGIS itself is licensed under AGPL-3.0-only (see /about/#license).`,
      ].join('\n')
      this.emitFile({ type: 'asset', fileName, source: formatLicenses(uniq, header) })
    },
  }
}
