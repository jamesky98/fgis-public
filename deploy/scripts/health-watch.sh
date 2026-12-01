#!/bin/bash
# 服務整個停掉時寄信（0125；決策紀錄第 46 條，使用者決定：每 15 分鐘查一次，壞掉與恢復各寄一封，停著期間不重複寄）。
# 後端或資料庫停了就寄不出信，所以由主機的排程跑這支、用同目錄的 mail.sh 直接寄到 .env 的 FGIS_ALERT_EMAIL（要設 SMTP_*；主機要有 python3）。
#
# 檢查（經 nginx，整條路都要通）：
#   1. GET /api/health 回 200 且 "ok":true            nginx、後端
#   2. GET /api/auth/signup 回 200                     後端查得到資料庫（公開申請的開關在資料庫）
# 一次不通再等 20 秒重試，三次都不通才算停掉（避開部署重啟的那一兩分鐘）。
#
# 排程（Linux，cron；要讀 deploy/.env，用部署時的同一個使用者或 root）：
#   */15 * * * * bash /<部署目錄>/deploy/scripts/health-watch.sh >/dev/null 2>&1
# NAS（Synology）：DSM 任務排程表跑 tools/nas/nas-health-watch.sh（root、每 15 分鐘），它設好 NAS 的路徑再呼叫這支。
# 手動執行：bash deploy/scripts/health-watch.sh   （加 --dry-run 只檢查、狀態不變、不寄信）
# 原本在 tools/nas/nas-health-watch.sh（2026-12-01 搬來）。
#
# 狀態：$STATE_DIR/state（up 或 down 與開始時間）、$STATE_DIR/LAST（最後一次檢查的結果）；預設 deploy/logs/watch，FGIS_WATCH_DIR 可改
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=mail.sh
source "$HERE/mail.sh"
export PATH="/usr/local/bin:$PATH"   # Synology 的 docker 在這裡

STATE_DIR="${FGIS_WATCH_DIR:-$(cd "$HERE/.." && pwd)/logs/watch}"
DRY=0
[ "${1:-}" = --dry-run ] && DRY=1
PORT=$(fgis_env HTTP_PORT); PORT=${PORT:-80}
BASE="${FGIS_WATCH_BASE:-http://127.0.0.1:$PORT}"
now() { TZ=Asia/Taipei date '+%F %T'; }

check_once() {   # 通：回 0；不通：回 1 並在 stdout 印原因
  local c body
  body=$(curl -s -m 10 -o - -w '\n%{http_code}' "$BASE/api/health" 2>&1)
  c=${body##*$'\n'}
  if [ "$c" = 000 ] || [ -z "$c" ]; then
    echo "/api/health 連不上（nginx 沒有回應）"
    return 1
  fi
  if [ "$c" != 200 ] || ! printf '%s' "$body" | grep -q '"ok":true'; then
    echo "/api/health 回應 $c：$(printf '%s' "${body%$'\n'*}" | head -c 200)"
    return 1
  fi
  c=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$BASE/api/auth/signup")
  if [ "$c" != 200 ]; then
    echo "/api/auth/signup 回應 ${c}（後端查不到資料庫？）"
    return 1
  fi
  return 0
}

why=""
for i in 1 2 3; do
  if why=$(check_once); then why=""; break; fi
  [ "$i" -lt 3 ] && sleep 20
done

mkdir -p "$STATE_DIR"
prev=$(cut -d' ' -f1 "$STATE_DIR/state" 2>/dev/null || echo up)
since=$(cut -d' ' -f2- "$STATE_DIR/state" 2>/dev/null || true)

if [ -z "$why" ]; then
  echo "$(now) 正常" > "$STATE_DIR/LAST"
  echo "$(now) 正常"
  [ $DRY = 1 ] && exit 0
  if [ "$prev" = down ]; then
    if fgis_mail "[fGIS] 服務已恢復" "fGIS 的服務已經恢復正常（$(now) 檢查）。停掉的時間從 ${since:-（不明）} 開始。"; then
      echo "up $(now)" > "$STATE_DIR/state"
    fi
    # 寄不出去就維持 down：下次檢查再寄恢復通知
  else
    echo "up $(now)" > "$STATE_DIR/state"
  fi
  exit 0
fi

echo "$(now) 停掉：$why" > "$STATE_DIR/LAST"
echo "$(now) 停掉：$why" >&2
[ $DRY = 1 ] && exit 1
if [ "$prev" != down ]; then
  # 容器狀態一起附上（root 才能問 Docker；問不到就略過）
  ps_out=$(docker ps -a --format '{{.Names}}  {{.Status}}' 2>/dev/null | grep -i fgis | head -20)
  if fgis_mail "[fGIS] 服務停掉了" "fGIS 的服務在 $(now) 檢查時連續 3 次都不通（間隔 20 秒）：
$why

檢查的網址：$BASE
容器狀態：
${ps_out:-（讀不到；腳本要用 root 執行）}

恢復時會再寄一封。"; then
    echo "down $(now)" > "$STATE_DIR/state"
  fi
  # 寄不出去就不改狀態：下次檢查再寄一次（寄信失敗的原因在 fgis-mail.sh 的狀態檔）
fi
exit 1
