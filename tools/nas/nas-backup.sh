#!/bin/bash
# NAS 每日備份：Docker 搬到單顆 SSD（volume2，沒有備援）之後，SSD 壞掉就全沒了，所以每天把資料備份到 HDD（volume1）。
#   fGIS 資料庫      pg_dump -Fc                    fgis-<時間>.dump
#   GeoServer 設定   fgis_gsdata volume 打包        geoserver-<時間>.tgz
#   EMap MySQL       mysqldump --all-databases      emap-<時間>.sql.gz
# 每份都驗證讀得回來（pg_restore -l、gzip -t、結尾標記），保留 14 天。
# fGIS、GeoServer 由通用的 deploy/scripts/backup.sh 做（2026-12-01 搬過去），這支加上 EMap 並合併結果、失敗時寄信。
#
# 設定（DSM）：控制台 → 任務排程表 → 新增 → 排定的任務 → 使用者定義的指令碼
#   一般：使用者 root；排程：每天（例如 03:00）
#     「使用者」預設是目前登入的帳號，一定要改成 root（DSM 會要你輸入自己的登入密碼確認，不是 root 的密碼）；
#     沒改的話每次都以結束碼 2 失敗（踩過的坑第九節）。確認：synoschedtask --get id=<編號> 的 Owner 要是 root
#   任務設定：使用者定義的指令碼填  bash /volume1/docker/fgis/tools/nas/nas-backup.sh
#             勾「只在指令碼異常終止時寄送執行詳細資料」（通知設定要先填好電子郵件）——失敗時才看得到
# 手動執行：sudo bash /volume1/docker/fgis/tools/nas/nas-backup.sh
#
# 結果：<備份目錄>/LAST_STATUS 一行（成功或失敗於哪一項）；任一項失敗結束碼為 1（DSM 據此寄信）。
# 失敗時也用 tools/nas/fgis-mail.sh 寄到 .env 的 FGIS_ALERT_EMAIL（0125，決策紀錄第 46 條；寄信的結果在 <備份目錄>/LAST_MAIL）
set -uo pipefail
export PATH="/usr/local/bin:$PATH"

DEST="${NAS_BACKUP_DIR:-/volume1/docker/backup/daily}"
KEEP_DAYS="${NAS_BACKUP_KEEP_DAYS:-14}"
FGIS_DIR="${FGIS_DIR:-/volume1/docker/fgis}"
EMAP_CONTAINER="${EMAP_CONTAINER:-mysql-db}"
STAMP=$(TZ=Asia/Taipei date +%Y%m%d-%H%M)
T0=$SECONDS

[ "$(id -u)" = 0 ] || { echo "要用 root 執行（任務排程表選 root，或 sudo bash $0）" >&2; exit 2; }
mkdir -p "$DEST" && chmod 700 "$DEST"   # 匯出檔含帳號的密碼雜湊
STATUS="$DEST/LAST_STATUS"
ok=(); bad=()
note() { printf '%s %s\n' "$(TZ=Asia/Taipei date '+%F %T')" "$*"; }
hsize() { numfmt --to=iec --suffix=B "$(stat -c %s "$1")"; }
# 先寫 .part，驗證通過才改名：中途失敗不會留下看起來像完整備份的檔
finish() {   # 名稱 暫存檔 正式檔
  mv "$2" "$3" && ok+=("$1 $(hsize "$3")") && note "[完成] $1：$3（$(hsize "$3")）"
}
failed() {   # 名稱 原因 [暫存檔]
  bad+=("$1（$2）"); note "[失敗] $1：$2" >&2
  [ -n "${3:-}" ] && rm -f "$3"
}

# ---- fGIS 資料庫、GeoServer 設定：通用的 deploy/scripts/backup.sh（2026-12-01，從零部署第 7 點）----
# 同一個備份目錄、同樣的檔名與保留天數；它不寄信（這裡合併 EMap 的結果後一起寄），結果一行寫在它的 LAST_STATUS，這裡讀回來
if [ ! -f "$FGIS_DIR/deploy/scripts/backup.sh" ]; then
  failed fGIS "找不到 $FGIS_DIR/deploy/scripts/backup.sh"
else
  FGIS_BACKUP_DIR="$DEST" FGIS_BACKUP_KEEP_DAYS="$KEEP_DAYS" FGIS_BACKUP_NO_MAIL=1 bash "$FGIS_DIR/deploy/scripts/backup.sh" dev
  rc=$?
  r=$(cut -d' ' -f3- "$STATUS" 2>/dev/null)
  if [ "$rc" = 0 ]; then ok+=("fGIS、GeoServer（${r#成功：}）"); else bad+=("fGIS／GeoServer（${r:-見上方輸出}）"); fi
fi

# ---- EMap MySQL ----
f="$DEST/emap-$STAMP.sql.gz"
if [ "$(docker inspect -f '{{.State.Running}}' "$EMAP_CONTAINER" 2>/dev/null)" != true ]; then
  failed EMap "$EMAP_CONTAINER 沒有在執行"
# 密碼由容器自己的環境變數帶入，不出現在指令列
elif ! docker exec "$EMAP_CONTAINER" sh -c 'exec mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" --all-databases --single-transaction --routines --events --triggers' 2> "$f.err" | gzip > "$f.part"; then
  failed EMap "mysqldump 失敗：$(grep -v 'Using a password' "$f.err" | head -c 300)" "$f.part"
elif ! gzip -t "$f.part" || ! zcat "$f.part" | tail -n 3 | grep -q '^-- Dump completed'; then
  failed EMap "匯出檔不完整（沒有結尾標記）" "$f.part"
else
  finish EMap "$f.part" "$f"
fi
rm -f "$f.err"

# ---- 清掉超過保留天數的舊 EMap 備份（fGIS、GeoServer 的由 backup.sh 清）----
find "$DEST" -maxdepth 1 -type f -name 'emap-*.sql.gz' \
  -mtime +"$((KEEP_DAYS - 1))" -print -delete | sed 's/^/  刪除過期：/'

# ---- 結果 ----
used=$(df -Pk "$DEST" | awk 'NR==2{printf "%.0f%%", $3*100/$2}')
if [ ${#bad[@]} -eq 0 ]; then
  line="成功：${ok[*]}（$((SECONDS - T0)) 秒，磁碟使用 $used）"
  note "$line" | tee "$STATUS"
  exit 0
fi
line="失敗：${bad[*]}；成功：${ok[*]:-無}"
note "$line" | tee "$STATUS" >&2
# 寄信通知（0125）：寄不出去不改變結束碼，原因留在 LAST_MAIL
if [ -f "$(dirname "$0")/fgis-mail.sh" ]; then   # NAS 的路徑設定＋deploy/scripts/mail.sh
  FGIS_ENV_FILE="$FGIS_DIR/deploy/.env"
  FGIS_MAIL_STATUS="$DEST/LAST_MAIL"
  # shellcheck source=fgis-mail.sh
  source "$(dirname "$0")/fgis-mail.sh"
  fgis_mail "[fGIS] NAS 備份失敗" "$(hostname) 的每日備份有項目失敗：
$line

備份目錄：$DEST
完整的執行紀錄在 DSM 任務排程表的這個任務（或手動執行 sudo bash $0 看輸出）。" || note "備份失敗的通知信寄不出去（原因見 $DEST/LAST_MAIL）" >&2
fi
exit 1
