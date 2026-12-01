# deploy — Docker Compose 部署

測試環境（NAS）與正式環境用同一份 `compose.yaml`；測試環境多疊一層 `compose.dev.yaml` 開放各服務的埠。
第一次建置請照 [docs/教學_服務建置.md](../docs/教學_服務建置.md) 一步一步做。

## 服務與映像

| 服務 | 映像 | 來源 | 對外 |
|---|---|---|---|
| postgis | `postgis/postgis:17-3.5` | PostGIS 專案官方（Docker Hub） | 只有 dev 開 5433（`PG_PORT`） |
| geoserver | `docker.osgeo.org/geoserver:3.0.2` | GeoServer 官方（OSGeo registry） | 只有 dev 開 8080 |
| martin | `ghcr.io/maplibre/martin:1.16.1` | MapLibre 官方（GitHub Container Registry） | 只有 dev 開 3000 |
| nginx | `nginx:1.30-alpine` | Docker 官方映像 | 唯一對外入口 `HTTP_PORT` |
| backend | `fgis-backend:local` | 本專案 `backend/`，部署時在主機上建置（`node:22-alpine`） | 不對外，經 nginx 的 `/api/` |
| tools | `curlimages/curl:8.22.0` | curl 官方 | 不常駐，部署腳本用 |
| cloudflared | `cloudflare/cloudflared:2026.9.3` | Cloudflare 官方（Docker Hub） | 選用（`COMPOSE_PROFILES=tunnel`）；主動連出到 Cloudflare，不開埠 |

- 版本在 2026-10-06 查過；GeoServer 2026-10-20 改用 3.0.2（決策紀錄第 21 條）。各映像的標籤可以在 `.env` 用 `POSTGIS_TAG`、`GEOSERVER_TAG`、`MARTIN_TAG`、`NGINX_TAG`、`CLOUDFLARED_TAG`、`CURL_TAG` 覆寫。
- PostGIS 與 GeoServer 的映像**只有 amd64**，NAS 或主機必須是 x86_64。
- 應用程式後端（認證、帳號、後台與編輯 API）是 Node.js＋TypeScript（Fastify），決策紀錄第 15 條；nginx 以 `auth_request` 接後端做統一認證。

## 檔案

| 路徑 | 用途 |
|---|---|
| `compose.yaml` | 服務定義（正式、測試共用） |
| `compose.dev.yaml` | 測試環境覆寫：開放 5433／8080／3000 |
| `env.example` | 環境變數範本；主機上複製成 `.env` 填值 |
| `nginx/default.conf` | 反向代理：`/`、`/edit/`、`/admin/`、`/about/`（前端）、`/api/`（後端）、`/tiles/`、`/tiles-r/`（Martin；`tiles-r` 是機敏版，要權限）、`/geoserver/`；`/edit/`、`/admin/` 經 `auth_request` 擋 |
| `nginx/admin-allow.conf` | 可進 GeoServer 管理介面與 REST 的內網網段 |
| `nginx/real-ip.none.conf`、`real-ip.proxy.conf`、`real-ip.cloudflare.conf` | 前置代理的真實來源 IP（`.env` 的 `NGINX_REAL_IP` 選用；預設不信任任何代理；Cloudflare Tunnel 用 `real-ip.cloudflare.conf`） |
| `共用主機部署.md`、`examples/host-nginx-fgis.conf` | 與既有 nginx（已佔用 80／443）共用同一台主機時的步驟與既有 nginx 的站台範例 |
| `web/html/` | 前端建置產物（`frontend/dist`），由 `publish.ps1` 建置後上傳替換，不進版控 |
| `scripts/publish.ps1` | Windows 執行：打包目前 commit → 上傳 → 遠端執行 deploy.sh |
| `scripts/deploy.sh` | 主機執行：預檢 → 拉映像 → PostGIS → 備份 → migration → 其餘服務 → GeoServer 初始化 → 驗收 |
| `scripts/migrate.sh` | 套用 `db/migrations/*.sql`（`--dry-run` 只列出） |
| `scripts/smoke.sh` | 唯讀驗收（通過／失敗／無法驗證） |
| `scripts/gdal-check.sh` | 後端容器的 GDAL 驗收（向量檔匯入匯出用），deploy.sh 第 8 步呼叫 |
| `scripts/smoke-breaks.sh` | 資料庫冒煙測試＋逐一改壞（開發用；`--pre` 可以先試跑還沒套用的 migration） |
| `scripts/common.sh` | 上面幾支共用的函式 |

相關：`../db/init/`（第一次初始化建角色）、`../db/migrations/`、`../martin/config.yaml`、`../geoserver/init.sh`。

## 常用指令

沒有 Windows 開發機時（例如從公開的原始碼部署），在主機上自己建置前端、放進 `web/html/` 再執行 `deploy.sh`，步驟見專案根目錄的 README.md。

從 Windows 部署到 NAS（測試）：

```powershell
.\deploy-nas          # 專案根目錄的捷徑，等同下一行；可加 -Backup
.\deploy\scripts\publish.ps1 -HostName nas -RemoteDir /volume1/docker/fgis -Target dev -Sudo
```

在主機上（`cd` 到部署目錄的 `deploy/`）：

```bash
bash scripts/deploy.sh dev                 # 完整部署
bash scripts/migrate.sh dev --dry-run      # 看有哪些 migration 待套用
docker compose -f compose.yaml -f compose.dev.yaml ps
docker compose -f compose.yaml -f compose.dev.yaml logs -f geoserver
cat logs/last-deploy.txt                   # 上次部署結果
```

**不要**執行 `docker compose down -v`：`-v` 會刪掉資料庫與 GeoServer 設定的 volume。

## Cloudflare Tunnel（選用：外部以 https 連進來、不必開路由器的埠）

決策紀錄第 28 條。服務照舊在這台主機上，`cloudflared` 容器主動連到 Cloudflare，外部使用者連 `https://你的網域`。
區網照樣可以用 `http://<主機 IP>:<HTTP_PORT>` 直連，兩條路同時可用。

前提：網域要由 Cloudflare 管 DNS（網域的 nameserver 改到 Cloudflare）。No-IP 的免費網域不行，要另外有自己的網域。
NAS 測試站的實際設定過程（含 Access、WAF、每一步的畫面與驗收）見 `docs/教學_服務建置.md` 第 13 步；這裡是摘要。

1. Cloudflare 控制台（Zero Trust → 網路 → Tunnels）建立一個 Tunnel，類型 Cloudflared、環境選 Docker，複製畫面上的**權杖**（`--token` 後面那一長串）。
   畫面上的 `docker run` 指令不要執行（compose 已有 cloudflared 服務）。
2. 主機的 `deploy/.env` 加上（權杖只放這裡，不進 git、不貼在對話或文件裡）：
   ```
   COMPOSE_PROFILES=tunnel
   CLOUDFLARE_TUNNEL_TOKEN=<步驟 1 的權杖>
   NGINX_REAL_IP=real-ip.cloudflare.conf
   ```
   `PUBLIC_ORIGIN`：**NAS 測試站維持區網網址**（GeoServer 的 `PROXY_BASE_URL`、CSP 依它，改成外部網址後區網開不了管理介面；外部登入靠同源檢查，不需要它）。
   正式機若只從外部網址使用，才改成 `https://map.example.com`。
3. 照常部署（`.\deploy-nas`）。deploy.sh 會檢查權杖有填、cloudflared 有在執行。
4. **部署之後**才回到 Cloudflare 繼續：新版精靈要等連接器連上（狀態「健康」）才能按下一步（2026-10-31 實測）。
   新增**路由**（舊名 Public Hostname，類型「已發佈的應用程式」）：子網域、網域填要用的網址，服務 **`http://nginx:80`**
   （compose 內部網路的 nginx；不要填主機 IP）。其餘選項維持預設（保留 Host 標頭）。
5. 驗證：外部網路（手機關 Wi-Fi）開 `https://map.example.com`，登入、查屬性、進編輯頁；區網再用 IP 直連登入一次。
   nginx 紀錄（`docker logs fgis-nginx-1`）裡經 Tunnel 的請求，來源要是使用者的公網 IP，不是 172.x。
6. 建議的保護（教學第 13 步有畫面操作）：
   - **Cloudflare Access** 保護 `admin`、`api/admin` 兩個路徑（自我託管應用程式；登入方式要另外新增「一次性 PIN」，
     新組織預設只有「Cloudflare」帳號登入）。看地圖、登入、查屬性、編輯不經過 Access（編輯也加過，太麻煩，決策紀錄第 28 條 2026-11-01 修訂）。
   - **WAF 自訂規則**封鎖 `/geoserver/web`、`/geoserver/rest`、`/geoserver/j_spring_security`（nginx 已擋，這是第二道）。
   - 路由器上轉給 nginx 的埠關掉（見下方）。

說明與注意：
- **登入的來源檢查**：後端放行「與網址列同一個主機與埠」的請求（`backend/src/origin.ts`），所以 Tunnel 的網域、區網 IP、No-IP 都不必登記；
  別的網站送出的請求照樣被擋。只有網頁與 API 不同網址時才要設 `EXTRA_ALLOWED_ORIGINS`。
- **cookie 的 Secure**：依每個請求的協定決定（nginx 轉來的 `X-Forwarded-Proto`），https 進來的加 Secure、區網 http 的不加，兩邊都能登入。
- **真實來源 IP**：沒設 `NGINX_REAL_IP=real-ip.cloudflare.conf` 時，nginx 看到的來源都是 cloudflared 容器，搜尋限速會把所有外部使用者當成同一個人。
- **GeoServer 管理介面**：經 Cloudflare 進來的請求（帶 `CF-Connecting-IP`）在 nginx 一律 403（`nginx/admin-allow*.conf`；smoke.sh 驗）。
  測試環境的 `admin-allow.dev.conf` 是 `allow all`，少了這行，接上 Tunnel 外部就能開管理介面（2026-10-31 實測：302、401）。
- **改用 Tunnel 之後**，路由器上轉給 nginx 的埠（No-IP 那條）建議關掉，正式機 nginx 只綁本機（`HTTP_BIND=127.0.0.1`）：
  埠對外開著時，外部直連可能偽造 `CF-Connecting-IP`（見 `nginx/real-ip.cloudflare.conf` 的說明）。
- **快取**：Cloudflare 預設只快取有副檔名的靜態檔（`/assets/` 的 js、css 等），HTML 與圖磚（`/tiles/…` 沒有副檔名）不快取，編輯後不用另外清 Cloudflare 的快取。
  之後若在 Cloudflare 開圖磚快取，編輯後要一起清（CLAUDE.md 第一節「資料更新」）。
- 要停用：`.env` 拿掉 `COMPOSE_PROFILES=tunnel` 後重新部署，再手動 `docker compose stop cloudflared`（profile 關掉的服務 compose 不會自己停）。
