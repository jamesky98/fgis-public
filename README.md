# fGIS 圖徵 Web GIS

> **f** is for **F**eature, **F**uture, and **F**un.  
> fGIS 的 f 是圖徵（Feature），也是未來（Future）與有趣（Fun）。

fGIS 是一套以「圖徵（feature）」為核心的 Web 地圖系統：在網頁上瀏覽、查詢、編輯建物、地標、道路、水系等地物，
並把每一筆圖徵的分類、屬性、關係與歷史都保存在資料庫裡。

**示範網址**：<https://map.fgis.win/>（試作資料，範圍是原臺中市 8 區；訪客可以看地圖，查屬性與編輯要登入。功能介紹與操作說明在網站的「關於」頁）

> **名稱說明**：本專案與農業部林業及自然保育署的「FGIS」地理資訊系統、美國威斯康辛州自然資源廳（Wisconsin DNR）的「Forestry GIS（fGIS）」都無關，不是它們的延伸或官方版本；fGIS 的 f 是圖徵（Feature）。
> This project is not affiliated with the "FGIS" geographic information system of the Forestry and Nature Conservation Agency (Ministry of Agriculture, Taiwan) or with "Forestry GIS (fGIS)" by the Wisconsin Department of Natural Resources, nor is it an extension or official version of either. The f in fGIS stands for Feature.

## 目的

這個專案的目的是**技術的研究與交流**：

1. 研究以圖徵為核心的資料模型（幾何與圖徵分開存放、一個圖徵多種幾何、分類與屬性可擴充、歷史不刪除）在 Web GIS 上的做法。
2. 實際驗證 PostGIS、向量圖磚（Martin）、OGC 服務（GeoServer）與網頁前端怎麼分工、怎麼保持一致。
3. 公開完整的程式與部署方式，和對 GIS、開放原始碼有興趣的人交流。

歡迎參考、試用與討論（見[貢獻](#貢獻)）。

> English summary: fGIS is a feature-centric web GIS, built as a project for technical research and exchange. It is built around ISO 19109-style features (buildings, landmarks, roads, water, …),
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

### 適用範圍

- **目前只適用於臺灣地區**：資料以 EPSG:3826（TWD97 TM2）儲存，這是臺灣專用的投影；臺灣以外的地方面積、距離、吸附都會不準。
  改成全世界通用（WGS84 經緯度）列在之後的開發計畫。
- **部署後地圖是空的**：程式不含地圖資料，資料表、分類、樣式、系統參數由 migration 建好，圖徵是 0 筆。
  登入後到 `/edit/` 開始畫；大量匯入向量檔的功能之後提供。
- **行政區界要另外匯入**：沒匯入時圖徵的鄉鎮市區代碼是空的，地圖照常可以用。
- 地圖的起始位置預設是臺灣全島，管理者可以在後台「系統參數」改（`view.home_*`）。

### 方法一：Linux 主機（建議，適合長期對外服務）

需求：一台 **x86_64（amd64）** 的 Linux 主機（PostGIS、GeoServer 的官方映像只有 amd64），記憶體建議 8 GB 以上。
Docker 還沒裝也可以：Ubuntu、Debian 上安裝腳本會問你要不要照 Docker 官方文件安裝，其他系統會告訴你去哪裡裝。

```bash
git clone https://github.com/jamesky98/fgis-public.git fgis
cd fgis
bash deploy/scripts/install.sh
```

安裝腳本會依序：

1. 檢查環境（CPU 架構、記憶體、磁碟、Docker、Compose v2、埠有沒有被佔用）。
2. 產生 `deploy/.env`：資料庫與各服務的密碼自動隨機產生，只問你對外網址與埠（都有預設值，直接按 Enter 就好）。
3. 部署：拉映像 → 啟動 PostGIS → 套用 migration → 啟動其餘服務 → 初始化 GeoServer → 驗收。
4. 系統裡還沒有帳號時，問你要不要建立第一個系統管理者。你輸入帳號與顯示名稱，畫面會顯示一組臨時密碼（只顯示這一次），
   第一次登入時會要求你改密碼。

完成後用瀏覽器開畫面上顯示的網址就可以用了。前端已經建好放在 `deploy/web/html`，主機不用裝 Node.js。

### 方法二：Windows（適合試用、展示、個人使用）

需求：64 位元的 Windows（x86_64）、[Docker Desktop](https://docs.docker.com/desktop/setup/install/windows-install/)、
[Git for Windows](https://git-scm.com/download/win)（部署腳本用它附的 Git Bash 執行）。記憶體建議 8 GB 以上。

在 PowerShell 裡：

```powershell
git clone https://github.com/jamesky98/fgis-public.git fgis
cd fgis
powershell -ExecutionPolicy Bypass -File .\deploy\scripts\install.ps1
```

- 沒有 Docker Desktop 時，腳本會問你要不要用 winget 安裝。裝完要重新開機、打開 Docker Desktop 等它顯示「Engine running」，再執行一次。
- 之後的步驟（產生 `.env`、部署、建立第一個管理者）和方法一相同。
- Docker Desktop 的授權：個人、教育、小型企業（員工少於 250 人且年營收低於 1,000 萬美元）免費，更大的組織要付費訂閱。
- Windows 電腦通常不是一直開著的伺服器，長期對外服務建議用方法一。

### 部署之後

- **更新版本**：取得新的原始碼（`git pull`）後執行 `bash deploy/scripts/deploy.sh prod`（Windows 在 Git Bash 裡執行）。
  migration 會自動套用，已套用的不會重跑；`.env` 改過的服務密碼也會在這時同步。
- **https**：nginx 本身只提供 http。對外服務一定要有 https（瀏覽頁的定位功能也只能在 https 下使用），兩種做法：
  1. **Cloudflare Tunnel**：主機在內網、不想開路由器的埠時用。網域要由 Cloudflare 管 DNS，做法見 [deploy/README.md](deploy/README.md)。
  2. **接在既有的反向代理後面**（主機上已經有 nginx、Caddy 等）：做法見 [deploy/共用主機部署.md](deploy/共用主機部署.md)。
- **備份**：`bash deploy/scripts/backup.sh prod` 備份資料庫與 GeoServer 設定到 `deploy/backups/daily`（保留 14 天）。用 cron 每天執行：

  ```
  0 3 * * * bash /<部署目錄>/deploy/scripts/backup.sh prod >/dev/null 2>&1
  ```

  **備份和資料在同一顆硬碟上時，硬碟壞了會一起不見**：請另外把備份目錄複製到別的地方（另一顆硬碟、另一台機器、雲端）。
- **服務停掉時寄信**：在 `deploy/.env` 設好寄信（`SMTP_*`）與收件人 `FGIS_ALERT_EMAIL`，用 cron 每 15 分鐘執行
  `bash /<部署目錄>/deploy/scripts/health-watch.sh`（主機要有 python3）。
- **不要執行 `docker compose down -v`**：`-v` 會刪掉資料庫與 GeoServer 設定的 volume。
- GeoServer 管理介面只開放給 `deploy/nginx/admin-allow.conf` 列出的網段，不要對外開放。
- 同一台主機要另開一套（例如測試）：安裝時加 `--project <名稱>`，否則會接管既有那一套的容器與資料。
- 從零手動建立各個服務的詳細步驟見 [docs/教學_服務建置.md](docs/教學_服務建置.md)。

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
- 附加條件（AGPL 第 7 條）：畫面上的「fGIS」標示與原始碼連結要保留；修改版要標示為修改版，不得冒充本專案的官方版本。詳見 [NOTICE.md](NOTICE.md)。
- **商用授權**：不想公開修改後原始碼的使用方式（例如封閉的商用服務），可以向著作權人取得商用授權，請來信 jamesky98@gmail.com。
- 地圖資料不包含在本程式內；營運網站時的資料來源與授權顯示在網站的「關於」頁。程式內夾帶的少量第三方資料見 [NOTICE.md](NOTICE.md)。

## 貢獻

歡迎回饋與問題回報：

1. 程式的問題、建議：開 [Issue](https://github.com/jamesky98/fgis-public/issues)。
2. 其他事情（商用授權、合作）：來信 jamesky98@gmail.com。

目前不接受外部的修改（pull request），之後開放時會另外訂貢獻者協議（CLA）。

Copyright (C) 2026 許展祥
