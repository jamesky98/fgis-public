#!/usr/bin/env bash
# 在部署主機（NAS 或正式主機）上執行的自動化部署。可重複執行。
#
# 用法：deploy/scripts/deploy.sh dev|prod [--no-backup]
#
# 步驟：
#   1. 預檢：docker compose、.env 必要變數
#   2. 拉映像
#   3. 啟動 PostGIS，等 healthy
#   4. 備份資料庫（prod 預設做；dev 預設略過）
#   5. 套用 migration（新程式碼配舊資料庫會直接壞，所以部署與遷移一定連著做）
#   6. 啟動其餘服務，等 GeoServer healthy；清掉懸空映像與 7 天前的建置快取
#   7. GeoServer 初始化（REST，可重複執行，既有設定保留）
#   8. 唯讀驗收（後端容器的 GDAL：gdal-check.sh；其餘：smoke.sh）
# 結果寫進 deploy/logs/last-deploy.txt，失敗也會留下紀錄。
set -euo pipefail

ENV_NAME="${1:-}"; OPT="${2:-}"
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

mkdir -p "$DEPLOY_DIR/logs" "$DEPLOY_DIR/backups"
STATUS_FILE="$DEPLOY_DIR/logs/last-deploy.txt"
REV="$(cat "$REPO_DIR/REVISION" 2>/dev/null || git -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
STEP="開始"; RESULT=""
# 不論哪種方式結束（含 fail 的 exit），都留下狀態
on_exit() {
  printf '%s  %s  rev=%s  %s\n' "$(date '+%F %T')" "$ENV_NAME" "$REV" "${RESULT:-失敗於：$STEP}" > "$STATUS_FILE"
}
trap on_exit EXIT

# 1. 預檢
STEP="預檢"; log "$STEP（環境：$ENV_NAME，版本：$REV）"
docker compose version >/dev/null 2>&1 || fail "找不到 docker compose（需要 Compose v2）"
[ -f "$DEPLOY_DIR/.env" ] || fail "缺少 deploy/.env，請從 env.example 複製後填值"
for v in PUBLIC_ORIGIN POSTGRES_DB POSTGRES_USER POSTGRES_PASSWORD GEOSERVER_DB_PASSWORD \
         MARTIN_DB_PASSWORD GEOSERVER_ADMIN_USER GEOSERVER_ADMIN_PASSWORD FGIS_APP_DB_PASSWORD; do
  grep -qE "^${v}=.+" "$DEPLOY_DIR/.env" || fail ".env 的 $v 沒有值"
done
dc config -q || fail "compose 設定有誤"
# Cloudflare Tunnel（COMPOSE_PROFILES=tunnel）：權杖沒填時 cloudflared 會一直重啟，先擋下
TUNNEL=0
grep -qE '^COMPOSE_PROFILES=.*\btunnel\b' "$DEPLOY_DIR/.env" && TUNNEL=1
if [ "$TUNNEL" = 1 ]; then
  grep -qE '^CLOUDFLARE_TUNNEL_TOKEN=.+' "$DEPLOY_DIR/.env" || fail ".env 設了 COMPOSE_PROFILES=tunnel，但 CLOUDFLARE_TUNNEL_TOKEN 沒有值"
  grep -qE '^NGINX_REAL_IP=real-ip\.cloudflare\.conf' "$DEPLOY_DIR/.env" \
    || echo "[提醒] 用了 Cloudflare Tunnel 但 NGINX_REAL_IP 不是 real-ip.cloudflare.conf：搜尋限速會把所有外部使用者當成同一個 IP"
fi
# 前端建置產物不在 git 裡，由 publish.ps1 建置後上傳到 deploy/web/html（直接在主機上跑 deploy.sh 時要先放好）
for f in index.html edit/index.html admin/index.html; do
  [ -f "$DEPLOY_DIR/web/html/$f" ] || fail "缺少前端：deploy/web/html/$f（從 GitHub 取得的公開版已附上建好的前端；用 publish.ps1 部署會自動建置上傳；自己建置見 README）"
done

# 2. 拉映像
STEP="拉映像"; log "$STEP"
dc pull postgis geoserver martin nginx
dc --profile tools pull tools

# 3. PostGIS
STEP="啟動 PostGIS"; log "$STEP"
# 健康檢查 60 秒一次（compose.yaml），剛啟動的容器最快 60 秒後才會變 healthy；逾時要留兩三次檢查的餘裕
dc up -d postgis
wait_healthy postgis 240

# 4. 備份
if [ "$ENV_NAME" = "prod" ] && [ "$OPT" != "--no-backup" ] || [ "$OPT" = "--backup" ]; then
  STEP="備份資料庫"; log "$STEP"
  out="$DEPLOY_DIR/backups/$(date +%Y%m%d-%H%M%S)_pre-deploy_${REV}.dump"
  dc exec -T postgis sh -c 'exec pg_dump -Fc -U "$POSTGRES_USER" -d "$POSTGRES_DB"' > "$out"
  [ -s "$out" ] || fail "備份檔是空的：$out"
  echo "備份：$out（$(du -h "$out" | cut -f1)）"
else
  log "略過備份（dev 預設不備份；要備份加 --backup）"
fi

# 5. migration
STEP="migration"; log "$STEP"
# 圖磚相關定義的指紋：pub、tile、core 裡全部函式與 view 的定義（圖磚函式讀 pub 的 view，pub 的 view 再讀 core 的 view 與函式）。
# 排除確定和圖磚無關的 core 函式（2026-11-22：0106 只改定位檔的 core.georef_*，卻讓預先做好的圖磚全部重做 17,938 格；踩過的坑第五節）。
# 只排除「確定無關」的：漏排頂多多重做一次；反過來只算「圖磚用到的」會漏掉 PL/pgSQL 圖磚函式裡用到的物件（pg_depend 查不到），地圖就會舊
# 觸發器函式也排除（0109）：它們只在之後寫入時起作用，已經存的資料不會因為改了它而變；之後的寫入由 t98_tile_dirty_* 標要重做的格
tile_fp() {
  psql_owner -At -c "SELECT md5(COALESCE(string_agg(x, '|' ORDER BY x), '')) FROM (
      SELECT p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)) AS x
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname IN ('pub', 'tile', 'core') AND p.prokind = 'f'
        AND p.prorettype <> 'trigger'::regtype
        AND NOT (n.nspname = 'core' AND (left(p.proname, 7) IN ('georef_', 'review_') OR left(p.proname, 8) = '_review_'))
      UNION ALL
      SELECT c.oid::regclass::text || ':' || md5(pg_get_viewdef(c.oid))
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname IN ('pub', 'core') AND c.relkind IN ('v', 'm')) s"
}
mig_before="$(psql_owner -At -c "SELECT count(*) FROM public.schema_migrations" 2>/dev/null || echo 0)"
fp_before="$(tile_fp 2>/dev/null || echo none)"
bash "$DEPLOY_DIR/scripts/migrate.sh" "$ENV_NAME"
mig_after="$(psql_owner -At -c "SELECT count(*) FROM public.schema_migrations")"
fp_after="$(tile_fp)"

# 5c. 更新規劃器的統計資料：自動更新看「上次之後改了幾筆」，資料庫異常停止時這個計數會歸零，大量匯入後就可能一直不更新
#     （2026-12-30 實測：core.feature_geom 記成 13 萬列、實際 33 萬，最後更新是兩個月前；編輯頁讀圖層因此慢 4 倍。踩過的坑第五節）。
#     只抽樣，不改資料、不擋讀寫；不成功不影響部署
STEP="更新資料庫統計資料"; log "$STEP"
psql_owner -q -c "SET statement_timeout = '10min'" -c "ANALYZE" || echo "⚠ 統計資料沒有更新完（不影響部署；查詢可能比較慢）"

# 5b. 預先做好的圖磚（0100；決策紀錄第 39 條）：migration 改了圖磚相關的定義（上面的指紋）才全部重做。
#     只改搜尋（api）、後台等的 migration 不重做（2026-11-21 使用者：0103 只改搜尋卻讓 NAS 白忙 5 分鐘）；
#     migration 裡改到的資料由觸發器自己標要重做的格（全面性的設定表改了會要求全部重做），不靠這一步。
#     這裡只清快取、記下要求（幾毫秒），由後端背景補做；做完之前地圖照常即時算。進度看 /api/health 的 tileBuild
if [ "$mig_after" != "$mig_before" ] && [ "$fp_after" = "$fp_before" ]; then
  log "預先做好的圖磚：這次的 migration 沒有改圖磚相關的定義，不重做"
fi
if [ "$fp_after" != "$fp_before" ]; then
  STEP="預先做好的圖磚全部重做（圖磚相關的定義改了）"; log "$STEP"
  psql_owner -At -c "SELECT CASE WHEN to_regnamespace('tile') IS NULL THEN '（還沒有 tile schema，略過）'
                                 ELSE '已要求全部重做（後端背景補做）' || left(tile.invalidate_all()::text, 0) END"
fi

# 5a. 服務角色的密碼：每次部署依 .env 設定，改 .env 就會同步。
#     fgis_app：migration 0015 只建角色、不設密碼。geoserver_rw、martin_ro：db/init 只在資料庫第一次建立時設一次，
#     之後改 .env 不會同步（GeoServer、Martin 會用新密碼去連而連不上），所以這裡也每次設。
#     Martin 的連線字串在 compose 的環境變數，.env 改了 compose 會重建它；GeoServer 的密碼另外存在資料儲存，由 geoserver/init.sh 同步。
#     已連線的不會斷（ALTER ROLE 只影響之後的登入）。密碼只在 postgis 容器裡以 psql 變數帶入（不出現在指令列）；
#     log_statement 先關掉，明文不進伺服器紀錄。postgis 容器的環境變數在上面 up -d postgis 時已依 .env 更新
STEP="設定服務資料庫角色密碼"; log "$STEP"
dc exec -T postgis sh -c 'exec psql -X -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v pw="$FGIS_APP_DB_PASSWORD" -v gs_pw="$GEOSERVER_DB_PASSWORD" -v martin_pw="$MARTIN_DB_PASSWORD"' <<'SQL'
SET log_statement = 'none';
ALTER ROLE fgis_app PASSWORD :'pw';
ALTER ROLE geoserver_rw PASSWORD :'gs_pw';
ALTER ROLE martin_ro PASSWORD :'martin_pw';
SQL
echo "fgis_app、geoserver_rw、martin_ro：已依 .env 設定密碼"

# 6. 其餘服務
STEP="建置後端"; log "$STEP"
dc build backend
STEP="啟動服務"; log "$STEP"
dc up -d --remove-orphans
# nginx、Martin 的設定是單一檔案掛載：只改檔案內容時 compose 不會重建容器，
# 而 tar 解壓是刪檔重建，容器仍綁著舊檔（實測：改了 default.conf 部署後 nginx 仍用舊設定）。
# 兩者無狀態，每次部署都強制重建；Martin 也藉此重新掃描 pub 裡的 view。
dc up -d --no-deps --force-recreate nginx martin
wait_healthy geoserver 420
wait_healthy backend 180
wait_healthy nginx 180
if [ "$TUNNEL" = 1 ]; then
  # cloudflared 沒有 healthcheck（映像沒有 shell）：權杖錯誤時它會連不上、一直重啟，等一下再看狀態
  sleep 10
  dc ps --status running --services | grep -qx cloudflared \
    || fail "cloudflared 沒有在執行（權杖錯誤或連不上 Cloudflare），用 'docker compose logs cloudflared' 查原因"
  echo "cloudflared：執行中"
fi

# 6a. 清掉舊版留下的東西：每次建置後端，舊映像就變成懸空映像（<none>），建置快取也一直累積。
#     只佔空間、不影響執行中的服務；清不掉不算部署失敗。建置快取保留最近 7 天，下次建置仍有快取可用
#     （NAS 上整台 Docker 共用：別的專案的懸空映像也會一起清掉，使用中的映像不受影響）
STEP="清理舊映像與建置快取"; log "$STEP"
docker image prune -f || echo "（清理懸空映像失敗，略過）"
docker builder prune -f --filter until=168h || echo "（清理建置快取失敗，略過）"

# 7. GeoServer 初始化
STEP="GeoServer 初始化"; log "$STEP"
tools_run /work/geoserver/init.sh || fail "GeoServer 初始化失敗（原因見上方 [失敗] 訊息）"

# 7a. 第一個管理者：一個帳號都沒有時（從零部署）問要不要現在建立。帳號已存在就不問（既有環境照舊）。
#     密碼不經過這裡：create-user 產生臨時密碼、只印一次，第一次登入一定要改。
#     沒有人看著（stdin 不是終端機，例如排程）或不建就跳過，最後印出指令
users=$(psql_owner -At -c "SELECT count(*) FROM auth.app_user" | tr -d '[:space:]')
if [ "$users" = 0 ]; then
  STEP="建立第一個管理者"; log "$STEP"
  create_cmd="cd $DEPLOY_DIR && docker compose ${COMPOSE_ARGS[*]} exec backend node dist/cli/create-user.js --username <帳號> --name <顯示名稱> --group sysadmin"
  made=0
  if [ -t 0 ]; then
    read -r -p "系統裡還沒有任何帳號，現在建立第一個系統管理者嗎？[Y/n] " ans || ans=n
    if [ "${ans:-Y}" != n ] && [ "${ans:-Y}" != N ]; then
      while :; do
        read -r -p "帳號（小寫英數字開頭，可用 . _ -，3～32 字）：" u || break
        printf '%s' "$u" | grep -qE '^[a-z0-9][a-z0-9._-]{2,31}$' && break
        echo "格式不對，再輸入一次"
      done
      read -r -p "顯示名稱（例：系統管理者）：" nm || nm=
      if [ -n "${u:-}" ]; then
        dc exec -T backend node dist/cli/create-user.js --username "$u" --name "${nm:-系統管理者}" --group sysadmin && made=1
      fi
    fi
  fi
  if [ "$made" = 1 ]; then
    echo "上面是臨時密碼（只顯示這一次）：用它登入後會要求改密碼"
  else
    echo "[提醒] 還沒有任何帳號，之後在主機上執行（docker 需要 root 時前面加 sudo）：$create_cmd"
  fi
fi

# 8. 驗收：後端容器的 GDAL（讀入向量檔；smoke.sh 在 tools 容器裡看不到後端容器）＋ smoke.sh
STEP="驗收"; log "$STEP"
set +e
dc exec -T backend sh -s < "$DEPLOY_DIR/scripts/gdal-check.sh"
gdal_rc=$?
tools_run /work/scripts/smoke.sh
smoke_rc=$?
set -e

if [ "$smoke_rc" -eq 0 ] && [ "$gdal_rc" -eq 0 ]; then
  RESULT="成功（「無法驗證」的項目不算通過，見驗收輸出）"
  log "部署完成"
else
  RESULT="服務已更新，但驗收失敗"
  fail "驗收有失敗項目（服務已啟動，請看上方輸出）"
fi
