// 前端 TWD97 換算與 PostGIS 比對（唯讀）：讀 twd97_compare.sql 的輸出（vertices 那一段，逗號分隔），
// 以前端同一套 proj4 定義（frontend/src/shared/map/twd97.ts）把經緯度換成 TWD97，與資料庫的 TWD97 比較。
// 用法（本機，在專案根目錄）：node tools/check/twd97_compare.mjs <twd97_compare.sql 的輸出檔>
import fs from 'node:fs'
import { createRequire } from 'node:module'

const require = createRequire(new URL('../../frontend/package.json', import.meta.url))
const proj4 = require('proj4')
// 與 frontend/src/shared/map/twd97.ts 相同
proj4.defs('EPSG:3826', '+proj=tmerc +lat_0=0 +lon_0=121 +k=0.9999 +x_0=250000 +y_0=0 +ellps=GRS80 +towgs84=0,0,0,0,0,0,0 +units=m +no_defs +type=crs')

const text = fs.readFileSync(process.argv[2], 'utf8')
const rows = text.split(/\r?\n/).map((l) => l.split(',')).filter((c) => c.length === 6 && /^\d+$/.test(c[0]))
if (!rows.length) {
  console.error('沒有讀到頂點（要給 twd97_compare.sql 的輸出，psql 加 -A -F,）')
  process.exit(2)
}
let max = 0
for (const [id, i, x, y, lon, lat] of rows) {
  const [fx, fy] = proj4('EPSG:4326', 'EPSG:3826', [Number(lon), Number(lat)])
  const d = Math.hypot(fx - Number(x), fy - Number(y))
  max = Math.max(max, d)
  console.log(`${id} 第${i}點 資料庫 ${x}, ${y}  前端 ${fx.toFixed(4)}, ${fy.toFixed(4)}  差 ${(d * 1000).toFixed(2)} mm`)
}
console.log(`共 ${rows.length} 點，最大差 ${(max * 1000).toFixed(2)} mm（經緯度取 9 位小數約 0.1 mm）`)
process.exit(max < 0.001 ? 0 : 1)
