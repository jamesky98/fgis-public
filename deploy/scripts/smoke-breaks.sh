#!/usr/bin/env bash
# 資料庫冒煙測試＋逐一「故意改壞」（CLAUDE.md 第八節），畫面顯示進度與每個開關的結果。
#
# 用法（NAS，部署目錄 /volume1/docker/fgis 下）：
#   sudo bash deploy/scripts/smoke-breaks.sh dev                       # 基準＋檔頭列出的全部改壞開關
#   sudo bash deploy/scripts/smoke-breaks.sh dev edit_no_history ...   # 只跑指定的開關
#   sudo bash deploy/scripts/smoke-breaks.sh dev --from search_no_norm # 從某個開關接著跑（中斷後續跑）
#   sudo bash deploy/scripts/smoke-breaks.sh dev --no-base ...         # 不跑基準
#   sudo bash deploy/scripts/smoke-breaks.sh dev --base-only           # 只跑基準（不帶開關＝檔頭的全部開關，四百多個要跑好幾天）
#   sudo bash deploy/scripts/smoke-breaks.sh dev --pre /tmp/x/0043_x.sql --smoke /tmp/x/core_smoke.sql
#       還沒套用的 migration 先試跑：同一個交易裡先執行 --pre 的 SQL 再跑冒煙測試，最後一起 ROLLBACK（不留資料）。
#       migration 套用後就不能改（比對 sha256），先這樣驗過再提交、部署（2026-10-18；踩過的坑第五節）
#
#   sudo bash deploy/scripts/smoke-breaks.sh dev --db <副本> ...   # 在另一個資料庫（正式資料的副本）上跑：可以好幾份同時跑，
#       也不會鎖到線上的編輯。同時跑時 CREATE ROLE smoke_nobody 會互等（角色是全主機共用的），每份的 --smoke 檔要換掉那個名稱
#
# 每個開關的預期（應該變紅的項目）取自 db/tests/core_smoke.sql 檔頭的「→ 第 N 項應 FAIL」，自動對照：
#   符合          預期的項目都 FAIL（另外連帶 FAIL 的列在後面，供參考）
#   ⚠ 沒變紅      預期的項目有的沒 FAIL：測試抓不到這個改壞，要查
#   ⚠ 執行錯誤    psql 報錯或「改壞失敗」（要替換的字串找不到）：改壞沒生效，結果不能算
# 改壞時略過第 75 項（掃全部圖徵，一次數十秒），除非那個開關預期第 75 項變紅。
# 完整輸出存在 /tmp/smoke-breaks-<時間>.log（可用 LOG=路徑 指定）。
set -uo pipefail
# 以位元組比對中文（不依賴主機的語系設定；sudo 下常是 C／POSIX）
export LC_ALL=C

ENV_NAME="${1:-}"; shift || true
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SMOKE="$REPO_DIR/db/tests/core_smoke.sql"
PRE=""
DB=""
LOG="${LOG:-/tmp/smoke-breaks-$(date +%Y%m%d-%H%M).log}"
: > "$LOG" || fail "寫不了紀錄檔 $LOG"

base=1; base_only=0; from=""; names=()
while [ $# -gt 0 ]; do
  case "$1" in
    --no-base) base=0 ;;
    --base-only) base_only=1 ;;
    --from) from="${2:-}"; shift ;;
    --pre) PRE="${2:-}"; shift ;;
    --smoke) SMOKE="${2:-}"; shift ;;
    --db) DB="${2:-}"; shift ;;
    *) names+=("$1") ;;
  esac
  shift
done
[ -f "$SMOKE" ] || fail "找不到 $SMOKE"
[ -z "$PRE" ] || [ -f "$PRE" ] || fail "找不到 $PRE"
[ $base_only = 0 ] || [ $base = 1 ] || fail "--base-only 與 --no-base 不能一起用"
# --pre 的檔自帶交易控制時，裡面的 COMMIT 會把它提交進資料庫，最後的 ROLLBACK 退不回（2026-11-19 0098；踩過的坑第五節）
[ -z "$PRE" ] || ! grep -qiE '^[[:space:]]*(BEGIN|COMMIT|ROLLBACK|START[[:space:]]+TRANSACTION)[[:space:]]*;' "$PRE" \
  || fail "$PRE 裡有 BEGIN／COMMIT／ROLLBACK：試跑的 ROLLBACK 退不回，請拿掉（migration 的交易由 migrate.sh 包）"
[ -z "$PRE" ] || echo "先在同一個交易裡試跑 $PRE（最後 ROLLBACK，不留資料）"

# 檔頭的開關清單：「--   名稱  說明 → 第 N 項應 FAIL」
header() { sed -n '1,/^\\set ON_ERROR_STOP/p' "$SMOKE"; }
if [ ${#names[@]} -eq 0 ]; then
  mapfile -t names < <(header | grep -E '^--   [a-z][a-z0-9_]+ .*→' | awk '{print $2}')
fi
if [ -n "$from" ]; then
  rest=(); on=0
  for n in "${names[@]}"; do [ "$n" = "$from" ] && on=1; [ $on = 1 ] && rest+=("$n"); done
  [ ${#rest[@]} -gt 0 ] || fail "清單裡沒有 $from"
  names=("${rest[@]}")
fi

# 某個開關預期變紅的項目：取「→ 第 … 項（起）應」之間，「、」分隔、「～」是範圍，括號說明（不含數字）整段丟掉。
# 「第 N 項起」只檢查第 N 項（之後的連帶變紅列在「連帶 FAIL」）；「第 N 項（說明）應」的說明不算
expected_for() {
  header | grep -m1 -E "^--   $1 " | sed -nE 's/.*→ 第 (.*) 項.*應 FAIL.*/\1/p' | sed 's/、/ /g; s/～/-/g' \
    | tr -cd '0-9 -' | tr ' ' '\n' | while read -r t || [ -n "$t" ]; do
        [ -z "$t" ] && continue
        case "$t" in *-*) seq "${t%-*}" "${t#*-}" ;; *) echo "$t" ;; esac
      done
}

run_smoke() { # $1 開關（空＝基準） $2 1＝略過第 75 項
  local args=()
  [ -n "$1" ] && args+=(-v "break=$1")
  [ "$2" = 1 ] && args+=(-v skip_slow=1)
  # 單一指令上限 15 分鐘：改壞後若有無限遞迴，報錯而不是卡住（審查 2026-10-17）
  dc exec -T -e PGOPTIONS='-c statement_timeout=900s' ${DB:+-e POSTGRES_DB="$DB"} postgis sh -c 'exec psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"' psql "${args[@]}" < <(smoke_input) 2>&1
}

# 送進 psql 的內容：有 --pre 時先開交易、執行它，冒煙測試自己的 BEGIN 只會警告，最後的 ROLLBACK 連 --pre 一起退回
smoke_input() {
  if [ -n "$PRE" ]; then
    echo '\set ON_ERROR_STOP on'
    echo 'BEGIN;'
    cat "$PRE"
    echo
  fi
  cat "$SMOKE"
}

fails_of() { grep -E '^ *[0-9]+ \| FAIL' <<<"$1" | awk -F'|' '{gsub(/ /, "", $1); print $1}' | sort -n | tr '\n' ' ' | sed 's/ $//'; }

# psql 報錯、改壞失敗、或根本沒跑到最後的統計表（docker／連線失敗）
broken() { grep -qE 'ERROR|改壞失敗' <<<"$1" || ! grep -qE '通過 *\| *失敗 *\| *無法驗證' <<<"$1"; }

fmt() { local s=$1; printf '%d:%02d' $((s / 60)) $((s % 60)); }

bar() { # $1 已完成 $2 總數
  local w=20 f=$(( $1 * 20 / $2 )) i out=""
  for ((i = 0; i < w; i++)); do [ $i -lt $f ] && out+="█" || out+="░"; done
  printf '%s %3d%%' "$out" $(( $1 * 100 / $2 ))
}

total=${#names[@]}
echo "紀錄檔：$LOG"
start=$(date +%s)

if [ $base = 1 ]; then
  printf '基準（不改壞、含第 75 項）執行中…'
  t0=$(date +%s); out="$(run_smoke "" 0)"; t1=$(date +%s)
  { echo "===== 基準"; echo "$out"; } >> "$LOG"
  f="$(fails_of "$out")"
  summary="$(grep -E -A2 '通過 *\| *失敗 *\| *無法驗證' <<<"$out" | tail -1 | tr -s ' ')"
  if broken "$out"; then verdict="⚠ 執行錯誤（看紀錄檔）"
  elif [ -n "$f" ]; then verdict="⚠ 有 FAIL：$f（基準不是全綠，改壞的對照會不準）"
  else verdict="全綠"; fi
  printf '\r\033[K基準 %s → %s（通過｜失敗｜無法驗證：%s）\n' "$(fmt $((t1 - t0)))" "$verdict" "$summary"
fi
if [ $base_only = 1 ]; then
  echo "紀錄檔：$LOG"
  [ "${verdict:-}" = "全綠" ]
  exit $?
fi

ok=0; bad=()
i=0; run_start=$(date +%s)
for b in "${names[@]}"; do
  i=$((i + 1))
  exp="$(expected_for "$b" | sort -n | uniq | tr '\n' ' ' | sed 's/ $//')"
  slow=1; grep -qw 75 <<<"$exp" && slow=0
  printf '[%2d/%d] %s  %-28s 執行中…' "$i" "$total" "$(bar $((i - 1)) "$total")" "$b"
  t0=$(date +%s); out="$(run_smoke "$b" "$slow")"; t1=$(date +%s)
  { echo "===== $b（預期 FAIL：${exp:-未寫}）"; echo "$out"; } >> "$LOG"
  f="$(fails_of "$out")"
  missing=""; for e in $exp; do grep -qw "$e" <<<"$f" || missing+="$e "; done
  extra=""; for x in $f; do grep -qw "$x" <<<"$exp" || extra+="$x "; done
  if broken "$out"; then verdict="⚠ 執行錯誤（看紀錄檔）"; bad+=("$b：執行錯誤")
  elif [ -z "$exp" ]; then verdict="（檔頭沒寫預期）FAIL：${f:-無}"; bad+=("$b：沒有預期")
  elif [ -n "$missing" ]; then verdict="⚠ 沒變紅：${missing% }（FAIL：${f:-無}）"; bad+=("$b：沒變紅 ${missing% }")
  else verdict="符合 ${exp}${extra:+（連帶 FAIL：${extra% }）}"; ok=$((ok + 1)); fi
  elapsed=$((t1 - run_start)); remain=$(( elapsed * (total - i) / i ))
  printf '\r\033[K[%2d/%d] %s  %-28s %s → %s　經過 %s，預估剩 %s\n' \
    "$i" "$total" "$(bar "$i" "$total")" "$b" "$(fmt $((t1 - t0)))" "$verdict" "$(fmt "$elapsed")" "$(fmt "$remain")"
done

echo
echo "改壞 $total 個：符合 $ok，要看 ${#bad[@]}（總時間 $(fmt $(( $(date +%s) - start ))))"
for x in "${bad[@]}"; do echo "  - $x"; done
echo "紀錄檔：$LOG"
[ ${#bad[@]} -eq 0 ]
