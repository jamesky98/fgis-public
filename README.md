# fGIS — 地標圖徵 Web 地圖系統

> **f** is for **F**eature, **F**uture, and **F**un.  
> fGIS 的 f 是圖徵（Feature），也是未來（Future）與有趣（Fun）。

fGIS 是一套以「圖徵（feature）」為核心的 Web 地圖系統：在網頁上瀏覽、查詢、編輯建物、地標、道路、水系等地物，
並把每一筆圖徵的分類、屬性、關係與歷史都保存在資料庫裡。

> English summary: fGIS is a web mapping system built around ISO 19109-style features (buildings, landmarks, roads, water, …),
> with a Vue 3 + OpenLayers front end, a PostgreSQL/PostGIS database as the single source of truth, Martin vector tiles,
> GeoServer for OGC services, and a Node.js back end. Deployed with Docker Compose. Licensed under AGPL-3.0-only;
> commercial licenses are available. See [Deployment](#部署) and [License](#授權).

## 特色

- **三個網頁入口**：地圖瀏覽（`/`，訪客可看，登入後查屬性）、地圖編輯（`/edit/`）、後台設定與管理（`/admin/`）。
- **圖徵模型**：幾何與圖徵分開存放、以角色連結（一個圖徵可以同時有點、線、面）；自訂分類樹，可對照外部分類；一個圖徵可以有多個分類。
- **歷史不刪除**：圖徵記錄存在時間與狀態，所有異動由資料庫觸發器寫入紀錄。
- **資料庫是唯一真相**：顯示的過濾條件、比例尺規則都寫在資料庫的 view 與函式，向量圖磚與 OGC 服務讀同一份。
- **編輯**：吸附、共端點連動、合併與拆分、群組、參考影像定位、臨時圖層、向量檔匯入與匯出。
- **後台**：分類與屬性欄位、地圖樣式與圖示、圖層與套疊順序、系統參數、帳號、群組與權限、語言檔。
- **多國語言**：介面有繁體中文與英文，語言檔可以在後台下載、修改後上傳。
- **坐標系統**：資料以 EPSG:3826（TWD97 TM2）儲存，面積、距離直接以公尺計算。

## 架構

```
瀏覽器 ──▶ nginx（唯一對外入口、統一認證）
              ├─ 前端靜態檔（Vue 3 + OpenLayers，三個入口）
              ├─ /api/      後端（Node.js + Fastify）
              ├─ /tiles/    Martin（向量圖磚，唯讀）
              └─ /geoserver/ GeoServer（查詢、OGC API – Features，唯讀）
                                  │
                         PostgreSQL + PostGIS
```

| 層 | 內容 | 目錄 |
|---|---|---|
| 前端 | Vue 3（`<script setup lang="ts">`）、OpenLayers、Tailwind 4、FlyonUI、Vite | `frontend/` |
| 後端 | Node.js、TypeScript、Fastify、node-postgres；cookie session | `backend/` |
| 資料庫 | PostgreSQL 17 + PostGIS 3.5；schema、view、函式、觸發器都在 migration | `db/` |
| 圖磚 | Martin | `martin/` |
| OGC 服務 | GeoServer（以 REST 腳本初始化） | `geoserver/` |
| 部署 | Docker Compose、nginx、部署與驗收腳本 | `deploy/` |

## 部署

### 需求

- 一台 **x86_64（amd64）** 的 Linux 主機，裝好 Docker 與 Docker Compose v2（PostGIS、GeoServer 的官方映像只有 amd64）。
- 建置前端用的 Node.js（建議 22，與後端映像相同；可以在另一台電腦建置後再上傳）。
- 記憶體建議 8 GB 以上（GeoServer 的 Java 堆積大小在 `GEOSERVER_JAVA_OPTS` 調整）。

### 步驟

1. **取得原始碼**

   ```bash
   git clone https://github.com/jamesky98/fgis-public.git fgis
   cd fgis
   ```

2. **建置前端**，把產物放到 nginx 讀取的目錄

   ```bash
   npm --prefix frontend ci
   npm --prefix frontend run build
   mkdir -p deploy/web/html && cp -r frontend/dist/. deploy/web/html/
   ```

3. **設定環境變數**：複製範本後逐項填寫（資料庫與各服務帳號的密碼、對外網址、埠等，說明在範本的註解裡）。
   `.env` 含有密碼，不要提交到版本控制。

   ```bash
   cp deploy/env.example deploy/.env
   ```

4. **部署**：腳本會依序預檢 → 拉映像 → 啟動 PostGIS → 備份 → 套用 migration → 啟動其餘服務 → 初始化 GeoServer → 驗收。
   可以重複執行，既有資料與設定會保留。

   ```bash
   bash deploy/scripts/deploy.sh prod
   ```

   結果寫在 `deploy/logs/last-deploy.txt`。驗收的每一項會標示「通過／失敗／無法驗證」；資料庫還沒有資料時，部分項目會是「無法驗證」。

5. **建立第一個管理者帳號**（在 `deploy/` 目錄下）

   ```bash
   docker compose -f compose.yaml exec backend \
     node dist/cli/create-user.js --username <帳號> --name <顯示名稱> --group sysadmin
   ```

   之後的帳號、群組與權限都在後台 `/admin/` 管理。

6. 用瀏覽器開 `.env` 裡設定的對外網址，登入後就可以在後台設定分類、樣式與圖層，到 `/edit/` 開始編輯。

### 注意

- **不要執行 `docker compose down -v`**：`-v` 會刪掉資料庫與 GeoServer 設定的 volume。
- GeoServer 管理介面只開放給 `deploy/nginx/admin-allow.conf` 列出的網段，不要對外開放。
- 想用 https 對外又不開路由器的埠，可以選用 Cloudflare Tunnel（`COMPOSE_PROFILES=tunnel`），做法見 [deploy/README.md](deploy/README.md)。
- 第一次從零建立服務的詳細步驟見 [docs/教學_服務建置.md](docs/教學_服務建置.md)。
- 更新版本：取得新的原始碼、重新建置前端，再執行一次 `deploy.sh`。資料庫的 migration 會自動套用；已套用的 migration 不會重跑。

## 開發

| 做什麼 | 指令 |
|---|---|
| 前端開發伺服器 | `npm --prefix frontend run dev` |
| 前端單元測試、型別檢查 | `npm --prefix frontend test`、`npm --prefix frontend run typecheck` |
| 後端單元測試、型別檢查 | `npm --prefix backend test`、`npm --prefix backend run typecheck` |
| 資料庫冒煙測試 | `db/tests/core_smoke.sql`（單一交易，最後 ROLLBACK；用法見檔頭） |

資料庫的結構變更一律新增 migration（`db/migrations/NNNN_說明.sql`），已套用的檔不可以修改。

## 授權

- 程式：**GNU Affero General Public License v3.0 only**（`AGPL-3.0-only`），全文見 [LICENSE](LICENSE)。
  修改後的版本放在網路上給人使用時，必須把修改後的完整原始碼提供給使用者。
- 附加條件（AGPL 第 7 條）：畫面上的「fGIS」標示與原始碼連結要保留；「fGIS」名稱不在授權範圍內。詳見 [NOTICE.md](NOTICE.md)。
- **商用授權**：不想公開修改後原始碼的使用方式（例如封閉的商用服務），可以向著作權人取得商用授權，請來信 jamesky98@gmail.com。
- 地圖資料不包含在本程式內；營運網站時的資料來源與授權顯示在網站的「關於」頁。程式內夾帶的少量第三方資料見 [NOTICE.md](NOTICE.md)。

## 貢獻

歡迎回饋與問題回報：

1. 程式的問題、建議：開 [Issue](https://github.com/jamesky98/fgis-public/issues)。
2. 其他事情（商用授權、合作）：來信 jamesky98@gmail.com。

目前不接受外部的修改（pull request），之後開放時會另外訂貢獻者協議（CLA）。

Copyright (C) 2026 許展祥
