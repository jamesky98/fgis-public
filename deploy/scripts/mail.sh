#!/bin/bash
# 主機腳本寄信（0125；決策紀錄第 46 條）：服務整個停掉（health-watch.sh）、備份失敗（backup.sh）時寄給 .env 的 FGIS_ALERT_EMAIL。
# 後端與資料庫都停掉時讀不到帳號，所以不經後端，直接用主機的 python3（smtplib）走 SMTP（設定與後端共用 deploy/.env 的 SMTP_*）。
# 主機沒有 python3 就寄不出去（原因寫進狀態檔）。原本在 tools/nas/fgis-mail.sh（2026-12-01 搬來，那裡留一層給 NAS 用）。
# 原本用 curl，但 Synology 內建的 curl 沒編 SMTP（2026-11-30 實測），改 python3。
#
# 用法（其他腳本 source 這支之後）：
#   fgis_mail "<主旨>" "<內文>"          寄出；失敗回非 0，原因印在 stderr 並寫進 $FGIS_MAIL_STATUS
#   FGIS_MAIL_DRY_RUN=1 fgis_mail …       只印出要寄的信（不讀密碼、不連線）
# 單獨執行：bash deploy/scripts/mail.sh --dry-run "主旨" "內文"   或   bash deploy/scripts/mail.sh "主旨" "內文"（真的寄）
#
# .env 只讀需要的幾個鍵，不 source（不執行裡面的任何東西）；密碼從 stdin 傳給 python3，不出現在指令列（ps 看不到）
set -uo pipefail

_fgis_deploy_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FGIS_ENV_FILE="${FGIS_ENV_FILE:-$_fgis_deploy_dir/.env}"
FGIS_MAIL_STATUS="${FGIS_MAIL_STATUS:-$_fgis_deploy_dir/logs/LAST_MAIL}"

# .env 的值：KEY=VALUE，去掉頭尾空白與成對的引號；沒有就回空字串
fgis_env() {
  [ -r "$FGIS_ENV_FILE" ] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$FGIS_ENV_FILE" | tail -n 1 | sed -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}

# 主旨用 RFC 2047（UTF-8 base64）：中文主旨不會變亂碼
fgis_mail_subject() { printf '=?UTF-8?B?%s?=' "$(printf '%s' "$1" | base64 | tr -d '\n')"; }

fgis_mail_note() {   # 結果寫進狀態檔（下次會被看見的地方；使用者全域設定「背景作業的失敗只寫進 log 等於沒講」）
  mkdir -p "$(dirname "$FGIS_MAIL_STATUS")" 2>/dev/null
  printf '%s %s\n' "$(TZ=Asia/Taipei date '+%F %T')" "$1" > "$FGIS_MAIL_STATUS" 2>/dev/null || true
}

# SMTP 寄出（python3 smtplib）：參數 信件檔 主機 埠 帳號 寄件 收件，密碼從 stdin；失敗印「錯誤類別: 訊息」、結束碼 1
FGIS_MAIL_PY='
import smtplib, ssl, sys
msg, host, port, user, frm, to = sys.argv[1:7]
pw = sys.stdin.read().strip()
port = int(port)
ctx = ssl.create_default_context()
try:
    if port == 465:
        s = smtplib.SMTP_SSL(host, port, timeout=60, context=ctx)
    else:
        s = smtplib.SMTP(host, port, timeout=60)
        s.ehlo()
        s.starttls(context=ctx)
        s.ehlo()
    s.login(user, pw)
    with open(msg, "rb") as f:
        s.sendmail(frm, [to], f.read())
    s.quit()
except Exception as e:
    print("%s: %s" % (type(e).__name__, e), file=sys.stderr)
    sys.exit(1)
'

fgis_mail() {
  local subject="$1" body="$2"
  local to user pass host port from url msg
  to=$(fgis_env FGIS_ALERT_EMAIL)
  host=$(fgis_env SMTP_HOST); host=${host:-smtp.gmail.com}
  port=$(fgis_env SMTP_PORT); port=${port:-587}
  user=$(fgis_env SMTP_USER)
  from=$(fgis_env MAIL_FROM); from=${from:-$user}
  msg=$(mktemp) || return 1
  {
    printf 'From: fGIS NAS <%s>\r\n' "$from"
    printf 'To: <%s>\r\n' "$to"
    printf 'Subject: %s\r\n' "$(fgis_mail_subject "$subject")"
    printf 'Date: %s\r\n' "$(LC_ALL=C date -R)"
    printf 'MIME-Version: 1.0\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n'
    printf '%s\n\n--\n%s 的 fGIS 腳本自動寄出（tools/nas/fgis-mail.sh）\n' "$body" "$(hostname)" | sed 's/$/\r/'
  } > "$msg"
  if [ "${FGIS_MAIL_DRY_RUN:-0}" = 1 ]; then
    echo "（試跑，不寄）寄給：${to:-（.env 沒填 FGIS_ALERT_EMAIL）}，經 $host:$port，寄件 ${from:-（沒填）}"
    tr -d '\r' < "$msg"
    rm -f "$msg"
    return 0
  fi
  if [ -z "$to" ] || [ -z "$user" ]; then
    rm -f "$msg"
    echo "寄信失敗：.env 沒填 FGIS_ALERT_EMAIL 或 SMTP_USER" >&2
    fgis_mail_note "寄信失敗（$subject）：.env 沒填 FGIS_ALERT_EMAIL 或 SMTP_USER"
    return 2
  fi
  pass=$(fgis_env SMTP_PASSWORD | tr -d '[:space:]')
  # 用 python3 的 smtplib 寄：Synology 內建的 curl 沒編 SMTP（2026-11-30 實測「Protocol "smtp" not supported」，踩過的坑第九節）。
  # 465 一開始就加密；其他（587）用 STARTTLS，伺服器不支援就失敗（不送明文）；驗證伺服器憑證。密碼從 stdin 傳，不在指令列
  local err rc
  err=$(printf '%s' "$pass" | python3 -c "$FGIS_MAIL_PY" "$msg" "$host" "$port" "$user" "$from" "$to" 2>&1)
  rc=$?
  rm -f "$msg"
  if [ $rc -ne 0 ]; then
    echo "寄信失敗（python3 結束碼 $rc）：$err" >&2
    fgis_mail_note "寄信失敗（$subject）：$(printf '%s' "$err" | tail -n 1 | head -c 200)"
    return $rc
  fi
  fgis_mail_note "寄出：$subject"
  return 0
}

# 單獨執行
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  if [ "${1:-}" = --dry-run ]; then
    shift
    FGIS_MAIL_DRY_RUN=1 fgis_mail "${1:-[fGIS] 測試}" "${2:-這是 fGIS 主機腳本的測試信。}"
  else
    fgis_mail "${1:-[fGIS] 測試}" "${2:-這是 fGIS 主機腳本的測試信。}"
  fi
fi
