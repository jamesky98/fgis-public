/// <reference types="vitest/config" />
// Vite 多頁應用：三個入口各自打包（瀏覽頁不載入編輯與管理的程式碼）
//   /        index.html        地圖瀏覽
//   /edit/   edit/index.html   地圖編輯
//   /admin/  admin/index.html  後台設定與管理
//   /about/  about/index.html  關於：資料來源、程式授權、隱私權政策、服務條款（0128，訪客可看）
//
// 開發時圖磚與 GeoServer 經 Vite 轉送到 NAS 的 nginx（同源，不必處理 CORS）。
// 轉送目標由環境變數 FGIS_NAS_ORIGIN 指定，例如 PowerShell：
//   $env:FGIS_NAS_ORIGIN = 'http://<NAS>:8088'; npm run dev
import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'
import tailwindcss from '@tailwindcss/vite'
import { fileURLToPath, URL } from 'node:url'
import { readFileSync } from 'node:fs'
import { buildCatalog, parseLocaleYaml, textsOf } from './src/shared/i18nCatalog.ts'
import { thirdPartyLicenses } from './build/thirdPartyLicenses.ts'

const nasOrigin = process.env.FGIS_NAS_ORIGIN
// 建置的版本（publish.ps1 設成 commit 的短雜湊；本機是 dev）：入口頁的 <meta name="fgis-rev"> 與 <html data-rev>，
// 對外網址一眼看得出跑的是哪一版。也讓入口的打包檔每次部署都換檔名：2026-11-15 部署空窗時 Cloudflare 存下了
// browse-*.js 的 404（一年），內容沒變的檔名就一直拿到 404（踩過的坑第五節）
const buildRev = process.env.FGIS_REV || 'dev'

export default defineConfig(({ command }) => {
  if (command === 'serve' && !nasOrigin && !process.env.VITEST) {
    console.warn('[fgis] 沒有設定 FGIS_NAS_ORIGIN：/tiles、/geoserver 無法轉送，地圖會是空的')
  }
  const proxyTarget = nasOrigin ?? 'http://127.0.0.1:9'
  return {
    plugins: [
      vue(),
      tailwindcss(),
      // 第三方套件的授權全文（決策紀錄第 47 條）：打包會拿掉授權註解，另外輸出 third-party-licenses.txt
      thirdPartyLicenses(),
      {
        // 語言檔（決策紀錄第 40 條）：import 進來的 .yaml 只留譯文（打包的繁體中文退路）；
        // 建置時另外產生索引目錄 i18n/catalog.json（隨前端部署，後端用它檢核上傳的語言檔、建立初始內容）
        name: 'fgis-locale-yaml',
        transform(code, id) {
          if (!id.endsWith('.yaml')) return null
          return { code: `export default ${JSON.stringify(textsOf(parseLocaleYaml(code)))}`, map: null }
        },
        generateBundle() {
          const read = (n: string) => parseLocaleYaml(readFileSync(fileURLToPath(new URL(`./src/locales/${n}.yaml`, import.meta.url)), 'utf8'))
          this.emitFile({ type: 'asset', fileName: 'i18n/catalog.json', source: JSON.stringify(buildCatalog(read('zh-TW'), read('en'), buildRev)) })
        },
      },
      {
        name: 'fgis-rev',
        transformIndexHtml: () => [{ tag: 'meta', attrs: { name: 'fgis-rev', content: buildRev }, injectTo: 'head' }],
      },
    ],
    define: { __FGIS_REV__: JSON.stringify(buildRev) },
    resolve: {
      alias: { '@': fileURLToPath(new URL('./src', import.meta.url)) },
    },
    server: {
      port: 5173,
      strictPort: true,
      proxy: {
        '/tiles': { target: proxyTarget },
        '/geoserver': { target: proxyTarget },
        // 後端：登入的 POST 會檢查來源（Origin）。開發時頁面來源是 localhost:5173，轉送時改成 NAS 的對外網址
        '/api': { target: proxyTarget, headers: { origin: proxyTarget } },
      },
    },
    build: {
      outDir: 'dist',
      emptyOutDir: true,
      rollupOptions: {
        input: {
          browse: fileURLToPath(new URL('./index.html', import.meta.url)),
          edit: fileURLToPath(new URL('./edit/index.html', import.meta.url)),
          admin: fileURLToPath(new URL('./admin/index.html', import.meta.url)),
          about: fileURLToPath(new URL('./about/index.html', import.meta.url)),
        },
      },
    },
    test: {
      environment: 'node',
    },
  }
})
