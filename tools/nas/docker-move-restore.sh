#!/bin/bash
# 方案 E 的還原：Container Manager 重裝到 SSD 的磁碟區之後，把 fGIS 與 EMap MySQL 還原回來，並驗證資料一筆不差。
# （Docker 從 HDD 搬到 SSD，見踩過的坑第五節「NAS 硬碟一直有讀寫聲」）
#
# 前提（手動做完）：
#   1. 備份目錄裡有 fgis.dump（pg_dump -Fc，服務執行中匯出）、pgdata.tgz／gsdata.tgz（停機後 volume 內容）、
#      emap-before.sql（mysqldump --all-databases --skip-dump-date）、mysql-8.4.tar（docker save mysql:8.4）
#   2. Container Manager 已裝到 SSD 的磁碟區（不是 volume1）
#   3. 還沒執行 deploy-nas：它會讓 PostGIS 先初始化成空資料庫（這支腳本偵測到 volume 已有資料會停下，不覆寫）
#
# 用法（NAS）：sudo bash /volume1/docker/fgis/tools/nas/docker-move-restore.sh [備份目錄，預設 /volume1/docker/backup]
# 可重複執行：已完成的步驟會略過。完成後在 Windows 執行 .\deploy-nas
set -euo pipefail
export PATH="/usr/local/bin:$PATH"

BACKUP="${1:-/volume1/docker/backup}"
FGIS_DIR="${FGIS_DIR:-/volume1/docker/fgis}"
EMAP_CONTAINER=mysql-db
EMAP_PROJECT=/volume1/docker/emap_app
MYSQL_PARENT=/volume1/docker-db
MYSQL_DATA="$MYSQL_PARENT/mysql_data"
MYSQL_IMAGE=mysql:8.4
# 與 emap-before.sql 相同的匯出選項：選項不同，輸出就不同，無法比對
EMAP_DUMP_OPTS='--all-databases --single-transaction --routines --events --triggers --skip-dump-date'

TOTAL=9; STEP=0; T0=$SECONDS
dur()   { printf '%d:%02d' $(($1 / 60)) $(($1 % 60)); }
hsize() { numfmt --to=iec --suffix=B "${1:-0}"; }
info()  { printf '  %s\n' "$*"; }
die()   { printf '\n[失敗] %s\n' "$*" >&2; exit 1; }
step()  { STEP=$((STEP + 1)); printf '\n[%d/%d] %s（累計 %s）\n' "$STEP" "$TOTAL" "$*" "$(dur $((SECONDS - T0)))"; }

# 背景執行指令，每 2 秒更新一行進度。expected：預估總位元組（0＝不知道）；measure：印出目前位元組的指令，- 表示只顯示經過時間
progress_run() {
  local expected=$1 measure=$2; shift 2
  local start=$SECONDS pid rc=0 cur el pct eta
  "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    sleep 2
    el=$((SECONDS - start)); cur=0
    # 量測指令故意不加引號（要拆成指令與參數）；還量不到時當成 0
    # shellcheck disable=SC2086
    [ "$measure" != - ] && cur=$($measure 2>/dev/null | awk 'NR==1{print $1+0}' || true)
    cur=${cur:-0}
    if [ "$expected" -gt 0 ] && [ "$cur" -gt 0 ]; then
      pct=$((cur * 100 / expected)); [ "$pct" -gt 99 ] && pct=99
      eta=$((el * (expected - cur) / cur)); [ "$eta" -lt 0 ] && eta=0
      printf '\r  %3d%%  %s／約 %s  經過 %s  剩約 %s     ' "$pct" "$(hsize "$cur")" "$(hsize "$expected")" "$(dur "$el")" "$(dur "$eta")"
    elif [ "$measure" != - ]; then
      printf '\r  目前 %s  經過 %s     ' "$(hsize "$cur")" "$(dur "$el")"
    else
      printf '\r  經過 %s     ' "$(dur "$el")"
    fi
  done
  wait "$pid" || rc=$?
  printf '\r%-76s\r' ''
  [ "$rc" -eq 0 ] && info "完成（$(dur $((SECONDS - start)))）"
  return "$rc"
}

# tar.gz 的內容統計：「一般檔案數 總位元組」（還原後逐一比對；也順便確認整個檔讀得完）
tgz_stat()  { tar tzvf "$1" | awk '$1 ~ /^-/ {n++; s+=$3} END{printf "%d %d\n", n, s}'; }
tree_stat() { find "$1" -type f -printf '%s\n' | awk '{n++; s+=$1} END{printf "%d %d\n", n, s}'; }
vol_path()  { docker volume inspect -f '{{.Mountpoint}}' "$1"; }

# 比對前的正規化：
#   pg_dump／pg_restore 17.6 起每次輸出 \restrict／\unrestrict 加隨機金鑰（CVE-2025-8714）；
#   重裝後拉到的 postgis 映像可能是較新的 17.x，版本註解行會不同
pg_normalize() { grep -v -E '^\\(un)?restrict |^-- Dumped (from database|by pg_dump) version' "$1" || true; }
# EMap 只比對使用者資料庫：mysql 系統庫的統計表帶有更新時間，重啟後會變（只列為參考）
my_section() {   # 檔案 名稱：只輸出該資料庫的段落；名稱為 !mysql 時輸出 mysql 以外的全部
  awk -v want="$2" '
    /^-- Current Database: `/ { db = $0; sub(/^-- Current Database: `/, "", db); sub(/`.*/, "", db) }
    want == "!mysql" ? db != "mysql" : db == want' "$1"
}

report_diff() {  # 名稱 前檔 後檔（已正規化的內容以 process substitution 傳入）
  printf '  [不一致] %s。前 40 行差異（< 搬家前、> 搬家後）：\n' "$1" >&2
  diff "$2" "$3" | head -40 >&2 || true
}

# ---------------------------------------------------------------------------------------------
step "預檢"
[ "$(id -u)" = 0 ] || die "要用 sudo 執行：sudo bash $0"
docker info >/dev/null 2>&1 || die "Docker 沒有回應：Container Manager 還沒裝好或沒啟動"
DOCKER_ROOT=$(readlink -f "$(docker info -f '{{.DockerRootDir}}')")
case "$DOCKER_ROOT" in
  /volume1/*) die "Docker 資料目錄還在 volume1（$DOCKER_ROOT）：Container Manager 要解除安裝後重裝到 SSD 的磁碟區" ;;
esac
info "Docker 資料目錄：$DOCKER_ROOT"
for f in fgis.dump pgdata.tgz gsdata.tgz emap-before.sql mysql-8.4.tar; do
  [ -s "$BACKUP/$f" ] || die "缺少備份檔：$BACKUP/$f"
done
[ -f "$FGIS_DIR/deploy/.env" ] || die "找不到 $FGIS_DIR/deploy/.env"
[ -f "$EMAP_PROJECT/docker-compose.yml" ] || die "找不到 EMap 的 $EMAP_PROJECT/docker-compose.yml"
[ -d "$MYSQL_DATA/mysql" ] || die "MySQL 資料目錄 $MYSQL_DATA 不完整（沒有 mysql 系統庫）：要先從冷備份還原，不能直接啟動"
ENV_NAME=dev
# shellcheck source=../../deploy/scripts/common.sh
source "$FGIS_DIR/deploy/scripts/common.sh"   # dc、wait_healthy
info "備份目錄：$BACKUP；fGIS：$FGIS_DIR；EMap：$EMAP_PROJECT"

# ---------------------------------------------------------------------------------------------
step "檢查備份檔"
[ "$(head -c 5 "$BACKUP/fgis.dump")" = PGDMP ] || die "fgis.dump 不是 pg_dump -Fc 格式"
tail -n 3 "$BACKUP/emap-before.sql" | grep -q '^-- Dump completed' || die "emap-before.sql 沒有結尾標記，匯出不完整"
# 管線後段不用 grep -q：它提早結束時前段收到 SIGPIPE，pipefail 下整條判成失敗（找到了反而當成沒找到）
grep -q "\"$MYSQL_IMAGE\"" <<<"$(tar xOf "$BACKUP/mysql-8.4.tar" manifest.json)" || die "mysql-8.4.tar 裡沒有 $MYSQL_IMAGE"
declare -A EXPECT
for v in pgdata gsdata; do
  info "讀取 $v.tgz 的內容清單"
  EXPECT[$v]=$(tgz_stat "$BACKUP/$v.tgz") || die "$v.tgz 讀不完（檔案損壞）"
  info "$v.tgz：$(cut -d' ' -f1 <<<"${EXPECT[$v]}") 個檔案，$(hsize "$(cut -d' ' -f2 <<<"${EXPECT[$v]}")")"
done
[ "$(tar tzf "$BACKUP/pgdata.tgz" | grep -cx './PG_VERSION' || true)" -ge 1 ] || die "pgdata.tgz 裡沒有 PG_VERSION，不是 PostgreSQL 資料目錄"

# ---------------------------------------------------------------------------------------------
step "MySQL 資料目錄冷備份（啟動前多留一份）"
if docker inspect "$EMAP_CONTAINER" >/dev/null 2>&1; then
  info "略過：$EMAP_CONTAINER 容器已存在（MySQL 可能已啟動，這時打包不是冷備份）"
elif [ -s "$BACKUP/mysql_data.tar" ]; then
  info "略過：$BACKUP/mysql_data.tar 已存在"
else
  size=$(du -sb "$MYSQL_DATA" | cut -f1)
  progress_run "$size" "stat -c %s $BACKUP/mysql_data.tar.part" \
    tar --numeric-owner -cf "$BACKUP/mysql_data.tar.part" -C "$MYSQL_PARENT" mysql_data
  mv "$BACKUP/mysql_data.tar.part" "$BACKUP/mysql_data.tar"
  info "$BACKUP/mysql_data.tar（$(hsize "$(stat -c %s "$BACKUP/mysql_data.tar")")）"
fi

# ---------------------------------------------------------------------------------------------
step "載入 MySQL 映像（用搬家前正在跑的同一個映像）"
if docker image inspect "$MYSQL_IMAGE" >/dev/null 2>&1; then
  info "略過：$MYSQL_IMAGE 已存在"
else
  progress_run 0 - sh -c "docker load -i '$BACKUP/mysql-8.4.tar' >/dev/null"
  docker image inspect "$MYSQL_IMAGE" >/dev/null 2>&1 || die "載入後仍找不到 $MYSQL_IMAGE"
fi

# ---------------------------------------------------------------------------------------------
step "啟動 EMap MySQL"
while ! docker inspect "$EMAP_CONTAINER" >/dev/null 2>&1; do
  cat <<EOF

  請到 DSM 的 Container Manager 重新建立 EMap 專案（資料在 $MYSQL_DATA，會直接沿用）：
    1. 專案 → 新增
    2. 專案名稱：emap；路徑：$EMAP_PROJECT
    3. 來源選「使用現有的 docker-compose.yml」→ 下一步到完成（會建立並啟動 $EMAP_CONTAINER）

EOF
  read -r -p "  建立好之後按 Enter 繼續（Ctrl-C 中止）… " _
done
[ "$(docker inspect -f '{{.State.Running}}' "$EMAP_CONTAINER")" = true ] || docker start "$EMAP_CONTAINER" >/dev/null
mysql_ready() {
  local i
  for i in $(seq 1 150); do
    docker exec "$EMAP_CONTAINER" sh -c 'exec mysqladmin -uroot -p"$MYSQL_ROOT_PASSWORD" ping --silent' >/dev/null 2>&1 && return 0
    sleep 2
  done
  return 1
}
info "等 MySQL 可以連線（最多 5 分鐘）"
progress_run 0 - mysql_ready || die "MySQL 5 分鐘內沒有回應；看 docker logs $EMAP_CONTAINER"
if [ "$(docker logs "$EMAP_CONTAINER" 2>&1 | grep -c 'Initializing database' || true)" -gt 0 ]; then
  die "MySQL 把資料目錄當成空的重新初始化了：先停掉 $EMAP_CONTAINER，資料目錄的冷備份在 $BACKUP/mysql_data.tar"
fi
info "MySQL 已啟動，沿用既有資料（沒有重新初始化）"

# ---------------------------------------------------------------------------------------------
step "比對 EMap 資料（搬家前後匯出）"
# shellcheck disable=SC2016
progress_run 0 "stat -c %s $BACKUP/emap-after.sql" sh -c \
  "docker exec $EMAP_CONTAINER sh -c 'exec mysqldump -uroot -p\"\$MYSQL_ROOT_PASSWORD\" $EMAP_DUMP_OPTS' > '$BACKUP/emap-after.sql' 2> '$BACKUP/emap-after.err'" ||
  die "mysqldump 失敗：$(grep -v 'Using a password' "$BACKUP/emap-after.err" | head -5)"
tail -n 3 "$BACKUP/emap-after.sql" | grep -q '^-- Dump completed' || die "emap-after.sql 沒有結尾標記，匯出不完整"
before=$(my_section "$BACKUP/emap-before.sql" '!mysql' | sha256sum | cut -d' ' -f1)
after=$(my_section "$BACKUP/emap-after.sql" '!mysql' | sha256sum | cut -d' ' -f1)
dbs=$(grep '^-- Current Database: `' "$BACKUP/emap-before.sql" | sed 's/^-- Current Database: `//; s/`.*//' | grep -vx mysql | tr '\n' ' ' || true)
if [ "$before" = "$after" ]; then
  info "[一致] 使用者資料庫（${dbs% }）：搬家前後匯出內容相同（sha256 $before）"
else
  report_diff "使用者資料庫（${dbs% }）" <(my_section "$BACKUP/emap-before.sql" '!mysql') <(my_section "$BACKUP/emap-after.sql" '!mysql')
  die "EMap 資料搬家前後不一致（見上方差異）；MySQL 繼續在跑，冷備份在 $BACKUP/mysql_data.tar"
fi
if cmp -s <(my_section "$BACKUP/emap-before.sql" mysql) <(my_section "$BACKUP/emap-after.sql" mysql); then
  info "（參考）mysql 系統庫也相同"
else
  info "（參考）mysql 系統庫有差異：通常是統計表的更新時間，帳號與權限以冷備份為準"
fi

# ---------------------------------------------------------------------------------------------
step "還原 fGIS 的 volume（PostGIS、GeoServer）"
compose_ver=$(docker compose version --short)
for v in pgdata gsdata; do
  name="fgis_$v"; marker="$BACKUP/.restored-$name"
  if docker volume inspect "$name" >/dev/null 2>&1; then
    mp=$(vol_path "$name")
    if [ -f "$marker" ]; then
      info "略過：$name 先前已由這支腳本還原"
      continue
    fi
    [ -z "$(ls -A "$mp")" ] || die "$name 已經有資料（$mp）但不是這支腳本還原的：是不是先執行過 deploy-nas？確認裡面不要了再手動 docker volume rm $name"
  else
    # 帶上 compose 的標籤：部署時 compose 直接沿用，不會警告「not created by Docker Compose」
    docker volume create --label com.docker.compose.project=fgis --label "com.docker.compose.volume=$v" \
      --label "com.docker.compose.version=$compose_ver" "$name" >/dev/null
    mp=$(vol_path "$name")
  fi
  info "$name → $mp"
  progress_run "$(cut -d' ' -f2 <<<"${EXPECT[$v]}")" "du -sb $mp" \
    tar --numeric-owner -xzpf "$BACKUP/$v.tgz" -C "$mp"
  got=$(tree_stat "$mp")
  [ "$got" = "${EXPECT[$v]}" ] || die "$name 還原後的檔案數／總大小（$got）與備份（${EXPECT[$v]}）不同"
  info "[一致] $name：$(cut -d' ' -f1 <<<"$got") 個檔案，$(hsize "$(cut -d' ' -f2 <<<"$got")")，與備份相同"
  touch "$marker"
done

# ---------------------------------------------------------------------------------------------
step "啟動 PostGIS"
dc up -d postgis
wait_healthy postgis 240
PG_CID=$(dc ps -q postgis)
# 正面確認：沿用既有資料目錄時，官方映像的啟動腳本會印這一行
[ "$(docker logs "$PG_CID" 2>&1 | grep -c 'Skipping initialization' || true)" -gt 0 ] ||
  die "PostGIS 記錄裡沒有「Skipping initialization」：可能重新初始化成空資料庫，沒有讀到還原的資料（docker logs $PG_CID）"

# ---------------------------------------------------------------------------------------------
step "比對 fGIS 資料（搬家前的 fgis.dump 與還原後的資料庫）"
# 兩邊都經過同一個 pg_restore 轉成 SQL，格式一致才能比
info "轉換搬家前的 fgis.dump"
progress_run 0 "stat -c %s $BACKUP/fgis-before.sql" \
  sh -c "docker exec -i $PG_CID pg_restore -f - < '$BACKUP/fgis.dump' > '$BACKUP/fgis-before.sql'"
info "匯出還原後的資料庫"
# shellcheck disable=SC2016
progress_run 0 "stat -c %s $BACKUP/fgis-after.sql" \
  sh -c "docker exec $PG_CID sh -c 'pg_dump -Fc -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" | pg_restore -f -' > '$BACKUP/fgis-after.sql'"
before=$(pg_normalize "$BACKUP/fgis-before.sql" | sha256sum | cut -d' ' -f1)
after=$(pg_normalize "$BACKUP/fgis-after.sql" | sha256sum | cut -d' ' -f1)
if [ "$before" = "$after" ]; then
  info "[一致] fGIS 資料庫：搬家前後內容相同（sha256 $before）"
else
  report_diff "fGIS 資料庫" <(pg_normalize "$BACKUP/fgis-before.sql") <(pg_normalize "$BACKUP/fgis-after.sql")
  cat >&2 <<EOF

  fgis.dump 是服務還在跑時匯出的，pgdata.tgz 是停機後打包的：兩者之間若有寫入（例如登入狀態 auth.session 的
  last_seen_at、有人編輯），差異會出現在上面。只有這類差異就可以繼續；資料表整批不見才是還原有問題。
EOF
  exit 1
fi

# ---------------------------------------------------------------------------------------------
cat <<EOF

==> 還原完成（$(dur $((SECONDS - T0)))）
  EMap MySQL：已啟動，資料與搬家前相同
  fGIS：PostGIS 已啟動，資料與搬家前相同；其餘服務（GeoServer、Martin、後端、nginx）還沒啟動

下一步：
  1. 在 Windows 的專案目錄執行 .\\deploy-nas（建置後端、啟動全部服務、GeoServer 初始化、部署驗收）
  2. 部署後等 5 分鐘量硬碟寫入：ssh -t nas sudo bash /tmp/io-top.sh 300
  3. 設定每日備份：tools/nas/nas-backup.sh（見檔頭）
  備份目錄 $BACKUP 先保留，確認一切正常一段時間後再刪
EOF
