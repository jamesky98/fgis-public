#!/usr/bin/env bash
# fGIS 的定期備份（從零部署第 7 點；原本只有 NAS 版 tools/nas/nas-backup.sh，通用的部分搬到這裡）。
#   fGIS 資料庫      pg_dump -Fc                    fgis-<時間>.dump
#   GeoServer 設定   GeoServer 資料目錄的 volume     geoserver-<時間>.tgz
# 每份都驗證讀得回來（pg_restore -l、gzip -t），先寫 .part、驗證通過才改名；保留天數到了就刪（只刪這支產生的檔名）。
#
# 用法：bash deploy/scripts/backup.sh [dev|prod，預設 prod]
#   備份目錄：FGIS_BACKUP_DIR（預設 deploy/backups/daily）；保留天數：FGIS_BACKUP_KEEP_DAYS（預設 14）
#   要能用 docker（root、docker 群組，或 Windows 的 Docker Desktop）。
# 排程（Linux，cron；每天 03:00）：
#   0 3 * * * bash /<部署目錄>/deploy/scripts/backup.sh prod >/dev/null 2>&1
# NAS（Synology）：DSM 任務排程表跑 tools/nas/nas-backup.sh，它呼叫這支再加 EMap 的備份。
#
# **備份和資料在同一顆硬碟上時，硬碟壞掉會一起不見**：請另外把備份目錄複製到別的地方（另一顆硬碟、另一台機器、雲端）。
#
# 結果：<備份目錄>/LAST_STATUS 一行（成功或失敗於哪一項）；任一項失敗結束碼為 1。
# 失敗時用同目錄的 mail.sh 寄到 .env 的 FGIS_ALERT_EMAIL（FGIS_BACKUP_NO_MAIL=1 不寄：nas-backup.sh 自己合併後再寄）。
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ENV_NAME=${1:-prod}
# shellcheck source=common.sh
source "$here/common.sh"   # dc、DEPLOY_DIR

DEST="${FGIS_BACKUP_DIR:-$DEPLOY_DIR/backups/daily}"
KEEP_DAYS="${FGIS_BACKUP_KEEP_DAYS:-14}"
STAMP=$(TZ=Asia/Taipei date +%Y%m%d-%H%M)
T0=$SECONDS

mkdir -p "$DEST" && chmod 700 "$DEST" 2>/dev/null   # 匯出檔含帳號的密碼雜湊
STATUS="$DEST/LAST_STATUS"
ok=(); bad=()
note() { printf '%s %s\n' "$(TZ=Asia/Taipei date '+%F %T')" "$*"; }
hsize() { local b; b=$(wc -c < "$1" | tr -d ' '); if command -v numfmt >/dev/null 2>&1; then numfmt --to=iec --suffix=B "$b"; else echo "${b}B"; fi; }
finish() {   # 名稱 暫存檔 正式檔
  mv "$2" "$3" && ok+=("$1 $(hsize "$3")") && note "[完成] $1：$3（$(hsize "$3")）"
}
failed() {   # 名稱 原因 [暫存檔]
  bad+=("$1（$2）"); note "[失敗] $1：$2" >&2
  [ -n "${3:-}" ] && rm -f "$3"
}

# ---- fGIS 資料庫 ----
f="$DEST/fgis-$STAMP.dump"
if [ -z "$(dc ps -q postgis 2>/dev/null)" ]; then
  failed fGIS "postgis 容器沒有在執行"
elif ! dc exec -T postgis sh -c 'exec pg_dump -Fc -U "$POSTGRES_USER" -d "$POSTGRES_DB"' > "$f.part" 2> "$f.err"; then
  failed fGIS "pg_dump 失敗：$(head -c 300 "$f.err")" "$f.part"
elif [ "$(dc exec -T postgis pg_restore -l < "$f.part" 2>/dev/null | grep -c ' TABLE DATA ' || true)" -eq 0 ]; then
  failed fGIS "匯出檔讀不回來（pg_restore -l 沒有任何資料表）" "$f.part"
else
  finish fGIS "$f.part" "$f"
fi
rm -f "$f.err"

# ---- GeoServer 設定 ----
# 用臨時容器打包 volume，不直接讀主機上 volume 的路徑：Docker Desktop（Windows、macOS）從主機看不到那個路徑，也不需要 root。
# volume 由 compose 的標籤找（專案名稱可能不是 fgis）；打包用的映像借 postgis 那一個（已經拉過，有 tar、gzip）
f="$DEST/geoserver-$STAMP.tgz"
proj=$(dc config 2>/dev/null | sed -n 's/^name: *//p' | head -1); proj=${proj:-fgis}
vol=$(docker volume ls -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.volume=gsdata" | head -1)
img=$(docker inspect -f '{{.Config.Image}}' "$(dc ps -q postgis 2>/dev/null)" 2>/dev/null || true)
if [ -z "$vol" ]; then
  failed GeoServer "找不到專案 $proj 的 gsdata volume"
elif [ -z "$img" ]; then
  failed GeoServer "找不到打包用的映像（postgis 容器沒有在執行）"
elif ! docker run --rm -v "$vol:/src:ro" --entrypoint tar "$img" --numeric-owner -czf - -C /src . > "$f.part" 2> "$f.err"; then
  failed GeoServer "打包失敗：$(head -c 300 "$f.err")" "$f.part"
elif ! gzip -t "$f.part" 2>/dev/null; then
  failed GeoServer "壓縮檔驗證失敗" "$f.part"
else
  finish GeoServer "$f.part" "$f"
fi
rm -f "$f.err"

# ---- 清掉超過保留天數的舊備份（只動這支腳本產生的檔名）----
find "$DEST" -maxdepth 1 -type f \( -name 'fgis-*.dump' -o -name 'geoserver-*.tgz' \) \
  -mtime +"$((KEEP_DAYS - 1))" -print -delete | sed 's/^/  刪除過期：/'

# ---- 結果 ----
used=$(df -Pk "$DEST" | awk 'NR==2{printf "%.0f%%", $3*100/$2}')
if [ ${#bad[@]} -eq 0 ]; then
  note "成功：${ok[*]}（$((SECONDS - T0)) 秒，磁碟使用 $used）" | tee "$STATUS"
  exit 0
fi
line="失敗：${bad[*]}；成功：${ok[*]:-無}"
note "$line" | tee "$STATUS" >&2
if [ "${FGIS_BACKUP_NO_MAIL:-0}" != 1 ]; then
  # 寄不出去不改變結束碼，原因留在 mail.sh 的狀態檔（deploy/logs/LAST_MAIL）
  # shellcheck source=mail.sh
  source "$here/mail.sh"
  fgis_mail "[fGIS] 備份失敗" "$(hostname) 的備份有項目失敗：
$line

備份目錄：$DEST
手動執行 bash $here/backup.sh $ENV_NAME 看完整輸出。" || note "備份失敗的通知信寄不出去（原因見 $FGIS_MAIL_STATUS）" >&2
fi
exit 1
