#!/usr/bin/env bash
# fGIS 工作執行器：要用 root 跑的指令，一定要先由使用者親自看過內容、自己打 sudo 密碼才會執行；在手機上也能操作。
#
# 為什麼要有它（2026-11-11）：
#   Claude 把 `ssh -t nas 'sudo …'` 開在桌面 App 的 Terminal 分頁等密碼，使用者不在電腦前時，
#   sudo 5 分鐘就「timed out reading password」，指令沒跑就斷線。
#   Remote Control 不能在 Terminal 分頁打字，密碼也不能經過對話。
# 做法：
#   1. Claude 把指令寫成工作檔放進佇列（submit）。
#   2. 使用者在電腦前的 Terminal 分頁，或用手機（Tailscale＋SSH App）連進 NAS 執行這支，看過內容、自己打密碼。
#   3. 驗過密碼後工作在背景執行，SSH 斷線（例如手機切到背景）也不會中斷。
#   不改 sudoers：密碼仍由使用者親自輸入，這道關沒有拿掉。
#
# 安裝（Windows，專案根目錄，Git Bash；改了這支就重傳一次）：
#   tr -d '\r' < tools/nas/fgis-run.sh | ssh nas 'cat > ~/fgis-run.sh'
#
# 用法（NAS，用自己的帳號執行，不要加 sudo）：
#   bash ~/fgis-run.sh              看等待中的工作 → y 執行／n 先不要／d 丟掉 → 打 sudo 密碼 → 背景執行，可以離開
#   bash ~/fgis-run.sh status       最近一次工作的狀態與紀錄最後 20 行
#   bash ~/fgis-run.sh log          跟著看紀錄，工作結束就停（Ctrl+C 只離開畫面，不影響工作）
#   bash ~/fgis-run.sh state        一行狀態給程式讀（見下方）
#   bash ~/fgis-run.sh submit < 檔  放進佇列（Claude 用）；已有等待中的工作就拒絕（結束碼 3）
#
# state 的輸出：
#   none                     沒有任何工作
#   pending                  在佇列裡，等人執行
#   claimed <編號>           有人正在看內容或打密碼
#   running <編號>           背景執行中
#   done <編號> <結束碼>     執行完畢；98＝確認後工作檔被改過所以沒有執行，97＝建不了暫存檔
#   discarded <編號>         使用者選擇丟掉
#   lost <編號>              啟動了，但程序不在又沒有結束碼（例如 NAS 重開機）
#   abandoned <編號>         認領後沒啟動、也沒人在處理；下次執行這支會自動放回佇列
#
# 工作檔：一般的 bash 腳本，以 root 執行。PATH 已含 /usr/local/bin（docker），工作目錄要自己 cd。
# 檔案都在 ~/fgis-jobs（權限 700）：
#   pending.sh       等待中
#   <編號>.sh        已認領的內容
#   <編號>.log       輸出
#   <編號>.pid       啟動後寫入
#   <編號>.exit      結束碼
#   編號是認領時間（台灣時間）加上程序編號。
# 執行的是使用者確認當下那份內容：背景程序先複製到 root 擁有的暫存檔，比對 sha256 一致才執行。
set -uo pipefail

DIR="${FGIS_JOBS_DIR:-$HOME/fgis-jobs}"
PENDING="$DIR/pending.sh"
LOCK="$DIR/.lock"

die() { echo "錯誤：$*" >&2; exit 1; }

[ "$(id -u)" -ne 0 ] || die "不要用 sudo 或 root 執行這支，用自己的帳號：bash ~/fgis-run.sh"
mkdir -p "$DIR" && chmod 700 "$DIR" || die "建不了 $DIR"

last_id() { cat "$DIR/LAST" 2>/dev/null || true; }

job_state() {  # $1＝編號
  local id="$1" pid
  if [ -f "$DIR/$id.exit" ]; then echo "done $id $(cat "$DIR/$id.exit" 2>/dev/null || echo '?')"
  elif [ -f "$DIR/$id.discarded.sh" ]; then echo "discarded $id"
  elif [ -f "$DIR/$id.pid" ]; then
    pid=$(cat "$DIR/$id.pid")
    if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then echo "running $id"; else echo "lost $id"; fi
  elif [ -f "$DIR/$id.sh" ]; then
    # 處理中的那一邊（以及執行中的工作）握著鎖；拿得到鎖＝沒有人在處理
    if flock -n "$LOCK" true 2>/dev/null; then echo "abandoned $id"; else echo "claimed $id"; fi
  else echo "none"
  fi
}

state() {
  local id
  [ -f "$PENDING" ] && { echo pending; return; }
  id=$(last_id)
  [ -n "$id" ] || { echo none; return; }
  job_state "$id"
}

describe() {  # 把 state 翻成給人看的一句
  set -- $(state)
  case "${1:-none}" in
    none) echo "目前沒有任何工作。" ;;
    pending) echo "有一個工作在等你執行：bash ~/fgis-run.sh" ;;
    claimed) echo "工作 $2 正在另一邊（電腦或手機）等確認或等密碼。" ;;
    running) echo "工作 $2 執行中。" ;;
    done) if [ "$3" = 0 ]; then echo "工作 $2 已完成（結束碼 0）。"; else echo "工作 $2 已結束，結束碼 $3（失敗）。"; fi ;;
    discarded) echo "工作 $2 已丟掉，沒有執行。" ;;
    lost) echo "工作 $2 啟動過，但程序已不在，又沒有結束碼（NAS 重開機？）；看紀錄判斷做到哪裡。" ;;
    abandoned) echo "工作 $2 認領後沒有啟動；下次執行 bash ~/fgis-run.sh 會放回佇列。" ;;
  esac
}

status() {
  local id
  describe
  id=$(last_id)
  if [ -n "$id" ] && [ -f "$DIR/$id.log" ]; then
    echo "── 紀錄最後 20 行（$DIR/$id.log）──"
    tail -n 20 "$DIR/$id.log"
  fi
}

follow() {
  local id tp
  id=$(last_id)
  [ -n "$id" ] && [ -f "$DIR/$id.log" ] || { describe; return 0; }
  echo "（Ctrl+C 只離開畫面，工作照常執行）"
  tail -n +1 -f "$DIR/$id.log" 9>&- &
  tp=$!
  while [ "$(job_state "$id" | cut -d' ' -f1)" = running ]; do sleep 2; done
  sleep 1
  kill "$tp" 2>/dev/null; wait "$tp" 2>/dev/null
  describe
}

submit() {
  local tmp
  [ ! -e "$PENDING" ] || { echo "已有等待中的工作，先處理它：bash ~/fgis-run.sh" >&2; exit 3; }
  tmp=$(mktemp "$DIR/.submit.XXXXXX") || die "建不了暫存檔"
  tr -d '\r' > "$tmp"
  [ -s "$tmp" ] || { rm -f "$tmp"; die "工作檔是空的"; }
  chmod 600 "$tmp"
  # ln 不會覆蓋既有檔，而且一次就位：執行的那一邊不會看到寫到一半的檔
  if ! ln "$tmp" "$PENDING" 2>/dev/null; then rm -f "$tmp"; echo "已有等待中的工作，先處理它：bash ~/fgis-run.sh" >&2; exit 3; fi
  rm -f "$tmp"
  echo "已放進佇列。請在電腦前的 Terminal 分頁或手機執行：bash ~/fgis-run.sh"
}

# 背景程序（以 root 執行）。參數：$1 工作檔 $2 pid 檔 $3 結束碼檔 $4 使用者確認時的 sha256
# umask 022：NAS 的 /etc/profile 是 umask 077，從手機等互動式登入時 sudo 會沿用，
# root 建的 pid、結束碼檔變成 600、使用者讀不到，state 的結束碼是空的（2026-11-11 第一個真實工作踩到；假 sudo 測不出來）
INNER='
umask 022
echo $$ > "$2"
export PATH="/usr/local/bin:$PATH"
t=$(mktemp /tmp/fgis-job.XXXXXX) || { echo 97 > "$3"; exit 97; }
cat "$1" > "$t"
if ! echo "$4  $t" | sha256sum -c --status; then
  echo "工作檔在你確認之後被改過，不執行（結束碼 98）。"
  rm -f "$t"; echo 98 > "$3"; exit 98
fi
echo "== 開始 $(TZ=Asia/Taipei date "+%F %T") =="
bash "$t"; rc=$?
rm -f "$t"
echo "== 結束 $(TZ=Asia/Taipei date "+%F %T")，結束碼 $rc =="
echo "$rc" > "$3.tmp" && mv -f "$3.tmp" "$3"
'

# 另一邊握著鎖。手機斷線時 NAS 不一定馬上察覺，舊的那一邊會一直停在確認或密碼畫面；
# 讓使用者確認後把它結束掉、接手（只結束自己帳號、而且確實是這支腳本的程序）。
takeover() {
  local pid ans
  pid=$(cat "$DIR/.owner" 2>/dev/null || true)
  echo "另一邊（電腦或手機）正在處理工作。"
  describe
  if [ -z "$pid" ] || [ ! -d "/proc/$pid" ] || [ "$(stat -c %u "/proc/$pid")" != "$(id -u)" ] \
     || ! tr '\0' ' ' < "/proc/$pid/cmdline" | grep -q 'fgis-run\.sh'; then
    echo "找不到處理中的程序，稍等幾秒再執行一次。"
    return 1
  fi
  echo "處理中的程序：PID $pid，從 $(ps -o lstart= -p "$pid" 2>/dev/null) 開始，終端機 $(ps -o tty= -p "$pid" 2>/dev/null)。"
  read -r -p "如果那一邊已經斷線（例如手機），要結束它、由這裡接手嗎？ y 接手／n 不要： " ans < /dev/tty || return 1
  [ "$ans" = y ] || [ "$ans" = Y ] || return 1
  kill -KILL "$pid" 2>/dev/null
  flock -w 10 9 || { echo "10 秒內拿不到鎖，接手失敗。"; return 1; }
  echo "已接手。"
}

run() {
  local id job prev sum ans st i tries
  # 鎖握到這支結束：電腦和手機不會同時處理同一個工作。
  # 背景程序拿不到這個鎖（sudo 預設關掉 3 號以上的 fd），所以「還在執行」另外看 pid。
  # 呼叫 sudo、tail 時都加 9>&-：不讓它們繼承這個鎖，否則 sudo 等密碼期間別人接手不了。
  exec 9>>"$LOCK"
  if ! flock -n 9; then
    takeover || exit 4
  fi
  echo "$$" > "$DIR/.owner"

  prev=$(last_id)
  if [ -n "$prev" ] && [ "$(job_state "$prev" | cut -d' ' -f1)" = running ]; then
    echo "上一個工作 $prev 還在執行，等它結束再執行下一個（bash ~/fgis-run.sh log 看進度）。"
    exit 4
  fi

  # 上次認領後沒啟動（處理的那一邊被強制關掉）：放回佇列
  if [ -n "$prev" ] && [ -f "$DIR/$prev.sh" ] && [ ! -f "$DIR/$prev.pid" ] && [ ! -f "$DIR/$prev.exit" ] && [ ! -e "$PENDING" ]; then
    mv "$DIR/$prev.sh" "$PENDING" && echo "（上次沒有啟動的工作 $prev 已放回佇列）"
  fi

  [ -f "$PENDING" ] || { echo "沒有等待中的工作。"; status; exit 0; }

  id="$(TZ=Asia/Taipei date +%Y%m%d-%H%M%S)-$$"
  job="$DIR/$id.sh"
  mv "$PENDING" "$job" 2>/dev/null || { echo "工作已被另一邊認領。"; exit 4; }
  echo "$id" > "$DIR/LAST"

  settled=0
  release() {
    [ "$settled" -eq 1 ] && return
    [ -f "$job" ] || return
    if [ ! -e "$PENDING" ] && mv "$job" "$PENDING"; then
      if [ -n "$prev" ]; then echo "$prev" > "$DIR/LAST"; else rm -f "$DIR/LAST"; fi
      echo
      echo "工作放回佇列，之後再執行一次 bash ~/fgis-run.sh 即可。"
    fi
  }
  trap release EXIT
  # HUP 只是保險：bash 被 SIGHUP 結束時本來就會跑 EXIT（2026-11-11 實測，拿掉 HUP 測試照樣通過）
  trap 'exit 130' INT HUP TERM

  echo "════ 等待執行的工作（會以 root 執行）════"
  cat -n "$job"
  echo "════════════════════════════════════"
  sum=$(sha256sum "$job" | cut -d' ' -f1)

  # 一定要從終端機讀：程式從 stdin 灌 y 進來不算數
  read -r -p "執行這個工作嗎？ y 執行／n 先不要／d 丟掉： " ans < /dev/tty || exit 1
  case "$ans" in
    y|Y) ;;
    d|D) mv "$job" "$DIR/$id.discarded.sh"; settled=1; echo "已丟掉，沒有執行。"; exit 0 ;;
    *) exit 0 ;;
  esac

  echo "接著輸入 sudo 密碼（打錯或逾時會再問，最多 6 次；Ctrl+C 取消，工作放回佇列）。"
  # 有上限：連線無聲斷掉時（手機網路），NAS 這邊的終端機還在，不設上限會每 5 分鐘問一次、永遠問下去
  tries=0
  until sudo -v 9>&-; do
    tries=$((tries + 1))
    [ "$tries" -lt 6 ] || { echo "問了 6 次都沒有通過，先停下。"; exit 1; }
    { : < /dev/tty; } 2>/dev/null || exit 1   # 終端機不在了（斷線）：不要空轉
    echo "再試一次……"
    sleep 1
  done

  : > "$DIR/$id.log"
  # setsid -f：另開 session，SSH 斷線的 SIGHUP 傳不到；nohup：sudo 轉送過來的 SIGHUP 也忽略
  sudo -n setsid -f nohup bash -c "$INNER" fgis-job "$job" "$DIR/$id.pid" "$DIR/$id.exit" "$sum" \
    >> "$DIR/$id.log" 2>&1 < /dev/null 9>&- || { echo "啟動失敗（sudo -n 被拒？）"; exit 1; }
  settled=1

  for i in $(seq 1 20); do
    [ -f "$DIR/$id.pid" ] || [ -f "$DIR/$id.exit" ] && break
    sleep 0.5
  done
  st=$(job_state "$id")
  case "$st" in
    running*|done*) echo "已在背景執行（編號 $id）。現在可以關掉 App；之後看進度：bash ~/fgis-run.sh log" ;;
    *) echo "啟動後 10 秒還沒看到程序（狀態：$st）；看紀錄：$DIR/$id.log"; exit 1 ;;
  esac
  trap - INT HUP TERM
  follow
}

case "${1:-run}" in
  run) run ;;
  submit) submit ;;
  state) state ;;
  status) status ;;
  log) follow ;;
  -h|--help|help) sed -n '2,/^set -uo/p' "$0" | sed '$d' ;;
  *) echo "不認得的指令：$1（bash ~/fgis-run.sh help）" >&2; exit 2 ;;
esac
