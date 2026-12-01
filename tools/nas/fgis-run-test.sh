#!/usr/bin/env bash
# fgis-run.sh 的實測（Windows Git Bash 執行，連 NAS 的 ~/.fgisrun-test，假 sudo，不需要密碼，約 2 分半）。
# 用法（專案根目錄）：bash tools/nas/fgis-run-test.sh [改壞開關]；開關：no_detach no_sha no_tty no_lock no_hup no_limit lock_leak
# 2026-11-11：基準 26 項通過；改壞時 no_hup 以外都會變紅（no_hup 是多餘的保險，見 fgis-run.sh）
# 注意：NAS 的 /tmp 是 noexec，假 sudo 放那裡會被跳過、叫到真的 sudo（2026-11-11 踩到），所以放家目錄並先檢查。
# 注意：( 輸入; sleep N ) | timeout M ssh … 這種管線要等左邊 sleep 結束才回來，N 要略大於 M。
set -u
SRC="$(dirname "$0")/fgis-run.sh"
T='$HOME/.fgisrun-test'
BREAK="${1:-}"
R="FGIS_JOBS_DIR=$T/jobs PATH=$T/bin:\$PATH bash $T/fgis-run.sh"
pass=0; fail=0
ok()  { echo "  PASS $*"; pass=$((pass+1)); }
bad() { echo "  FAIL $*"; fail=$((fail+1)); }
st()  { ssh -o BatchMode=yes nas "$R state" 2>&1 | tr -d '\r'; }
reset_jobs() { ssh nas "rm -rf $T/jobs $T/sudo-count; mkdir -p $T/jobs"; }
alive() { ssh nas "ps -ef | grep -v grep | grep -q 'bash $T/fgis-run[.]sh'"; }
# NAS 沒有 pkill／pgrep：掃 /proc 結束測試留下的程序（只結束得了自己帳號的）
cleanup() {
  cat <<'EOF' | ssh nas 'cat > ~/.fgisrun-test-cleanup.sh; bash ~/.fgisrun-test-cleanup.sh; rm -f ~/.fgisrun-test-cleanup.sh'
for d in /proc/[0-9]*; do
  c=$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null) || continue
  case "$c" in *.fgisrun-test/fgis-run.sh*|*.fgisrun-test/bin/sudo*|"sleep 60 ") kill -9 "${d#/proc/}" 2>/dev/null ;; esac
done
true
EOF
}

case "$BREAK" in
  "") sedx='' ;;
  no_detach) sedx='s/sudo -n setsid -f nohup bash/sudo -n bash/' ;;
  no_sha)    sedx='s/if ! echo "\$4  \$t" | sha256sum -c --status; then/if false; then/' ;;
  no_tty)    sedx='s|ans < /dev/tty \|\| exit 1|ans \|\| exit 1|' ;;
  no_lock)   sedx='s/if ! flock -n 9; then/if false; then/' ;;
  no_hup)    sedx="s/trap 'exit 130' INT HUP TERM/trap 'exit 130' INT TERM/" ;;
  no_limit)  sedx='s/\[ "\$tries" -lt 6 \]/[ "$tries" -lt 600 ]/' ;;
  lock_leak) sedx='s/until sudo -v 9>&-; do/until sudo -v; do/' ;;
  *) echo "不認得的 break：$BREAK"; exit 2 ;;
esac
if [ -n "$BREAK" ]; then
  echo "== 改壞：$BREAK =="
  if cmp -s <(tr -d '\r' < "$SRC") <(tr -d '\r' < "$SRC" | sed "$sedx"); then echo "改壞沒有生效（sed 沒換到）"; exit 2; fi
fi

ssh nas "mkdir -p $T/bin $T/jobs"
if [ -z "$BREAK" ]; then tr -d '\r' < "$SRC"; else tr -d '\r' < "$SRC" | sed "$sedx"; fi | ssh nas "cat > $T/fgis-run.sh"
cat <<'EOF' | ssh nas "cat > $T/bin/sudo; chmod 755 $T/bin/sudo"
#!/bin/bash
# 測試用假 sudo：-v 依 FAKE_SUDO_FAILS 先失敗幾次（假裝等密碼 FAKE_SUDO_WAIT 秒）；-n 直接執行（以目前帳號）
C=$HOME/.fgisrun-test/sudo-count
case "$1" in
  -v) n=$(cat $C 2>/dev/null || echo 0); echo $((n+1)) > $C; sleep "${FAKE_SUDO_WAIT:-0}"; [ "$n" -ge "${FAKE_SUDO_FAILS:-0}" ] ;;
  -n) shift
      if [ -n "${FAKE_SUDO_TAMPER:-}" ]; then for a in "$@"; do case "$a" in */jobs/*.sh) echo 'echo 被偷改' >> "$a" ;; esac; done; fi
      exec "$@" ;;
  *) echo "fake sudo: $*" >&2; exit 99 ;;
esac
EOF
fake=$(ssh nas "PATH=$T/bin:\$PATH bash -c 'type -P sudo'")
case "$fake" in *.fgisrun-test/bin/sudo) echo "假 sudo：$fake" ;; *) echo "找到的不是假 sudo（$fake），中止：會叫到真的 sudo"; exit 2 ;; esac

cleanup
echo "T1 沒有工作"
reset_jobs
[ "$(st)" = none ] && ok "state=none" || bad "state=$(st)"

echo "T2 放進佇列、重複放會被拒"
printf 'echo hi\nsleep 15\necho bye\nexit 7\n' | ssh nas "$R submit" >/dev/null
[ "$(st)" = pending ] && ok "state=pending" || bad "state=$(st)"
printf 'echo second\n' | ssh nas "$R submit" >/dev/null 2>&1; rc=$?
[ $rc = 3 ] && ok "第二個 submit 結束碼 3" || bad "第二個 submit 結束碼 $rc"

echo "T3 回答 n：放回佇列"
out=$( (printf 'n\n'; sleep 3) | timeout 15 ssh -tt nas "$R" 2>&1 | tr -d '\r')
[ "$(st)" = pending ] && ok "state=pending" || bad "state=$(st)"
echo "$out" | grep -q '放回佇列' && ok "有提示放回佇列" || bad "沒有放回佇列的提示"

echo "T4 回答 y、密碼第一次錯、啟動後 SSH 斷線，工作照常跑完"
out=$( (printf 'y\n'; sleep 7) | timeout 6 ssh -tt nas "FAKE_SUDO_FAILS=1 $R" 2>&1 | tr -d '\r')
echo "$out" | grep -q '再試一次' && ok "密碼錯會重問" || bad "沒有重問"
echo "$out" | grep -q '已在背景執行' && ok "顯示已在背景執行" || bad "沒有顯示已在背景執行"
alive && bad "斷線後執行器還在（沒有真的斷線）" || ok "執行器已隨斷線結束"
s=$(st); case "$s" in running*) ok "斷線後 state=running" ;; *) bad "斷線後 state=$s（預期 running）" ;; esac
sleep 12
s=$(st); case "$s" in "done "*" 7") ok "跑完 state=$s" ;; *) bad "跑完 state=$s（預期 done … 7）" ;; esac
ssh nas "cat $T/jobs/\$(cat $T/jobs/LAST).log" | grep -q '^bye' && ok "紀錄有 bye（斷線後的輸出）" || bad "紀錄沒有 bye"

echo "T5 確認後工作檔被改：不執行（98）"
reset_jobs
printf 'echo 原本的內容\n' | ssh nas "$R submit" >/dev/null
(printf 'y\n'; sleep 4) | timeout 8 ssh -tt nas "FAKE_SUDO_TAMPER=1 $R" >/dev/null 2>&1
sleep 1
s=$(st); case "$s" in "done "*" 98") ok "state=$s" ;; *) bad "state=$s（預期 done … 98）" ;; esac
ssh nas "cat $T/jobs/\$(cat $T/jobs/LAST).log" | grep -q '被偷改' && bad "紀錄出現被偷改的輸出" || ok "被偷改的內容沒有執行"

echo "T6 回答 d：丟掉"
reset_jobs
printf 'echo x\n' | ssh nas "$R submit" >/dev/null
(printf 'd\n'; sleep 2) | timeout 15 ssh -tt nas "$R" >/dev/null 2>&1
s=$(st); case "$s" in discarded*) ok "state=$s" ;; *) bad "state=$s" ;; esac

echo "T7 一邊在確認畫面時，另一邊不接手就不能處理；前一邊斷線就放回佇列"
reset_jobs
printf 'echo x\n' | ssh nas "$R submit" >/dev/null
( sleep 9 | timeout 8 ssh -tt nas "$R" >/dev/null 2>&1 ) &
sleep 3
s=$(st); case "$s" in claimed*) ok "state=$s" ;; *) bad "state=$s（預期 claimed）" ;; esac
(printf 'n\n'; sleep 2) | timeout 15 ssh -tt nas "$R" >/dev/null 2>&1; rc=$?
[ $rc = 4 ] && ok "第二邊不接手，結束碼 4" || bad "第二邊結束碼 $rc（預期 4）"
wait
sleep 1
[ "$(st)" = pending ] && ok "前一邊斷線後 state=pending" || bad "前一邊斷線後 state=$(st)"

echo "T8 不是終端機（程式灌 y）：不執行"
reset_jobs
printf 'echo x\n' | ssh nas "$R submit" >/dev/null
echo y | timeout 15 ssh -T nas "$R" >/dev/null 2>&1
[ "$(st)" = pending ] && ok "state=pending" || bad "state=$(st)"

echo "T9 前一個工作還在跑：不啟動下一個"
reset_jobs
printf 'sleep 10\n' | ssh nas "$R submit" >/dev/null
(printf 'y\n'; sleep 5) | timeout 4 ssh -tt nas "$R" >/dev/null 2>&1
printf 'echo next\n' | ssh nas "$R submit" >/dev/null
(printf 'y\n'; sleep 2) | timeout 15 ssh -tt nas "$R" >/dev/null 2>&1; rc=$?
[ $rc = 4 ] && ok "結束碼 4" || bad "結束碼 $rc（預期 4）"
[ "$(st)" = pending ] && ok "下一個仍在佇列" || bad "state=$(st)"
sleep 6

echo "T10 舊的一邊停在密碼畫面（無聲斷線）：新的一邊確認後接手並執行"
reset_jobs
printf 'echo 接手後執行\n' | ssh nas "$R submit" >/dev/null
# 舊的一邊：回答 y 後卡在「等密碼」（假 sudo 等 60 秒）
# 舊連線要撐過新連線等鎖的 10 秒，否則斷線的 SIGHUP 會順手放掉鎖，測不到「等密碼的 sudo 握著鎖」
# 「; sleep 25」：shell 還開著、執行器不是 session 的第一個程序（像手機上先登入 shell 再打指令），結束它時系統不會順手 HUP 掉等密碼的 sudo
( (printf 'y\n'; sleep 31) | timeout 30 ssh -tt nas "FAKE_SUDO_WAIT=60 $R; sleep 25" >/dev/null 2>&1 ) &
sleep 4
out=$( (printf 'y\n'; sleep 2; printf 'y\n'; sleep 5) | timeout 15 ssh -tt nas "$R" 2>&1 | tr -d '\r')
echo "$out" | grep -q '已接手' && ok "顯示已接手" || bad "沒有接手：$(echo "$out" | tail -3)"
sleep 1
s=$(st); case "$s" in "done "*" 0") ok "state=$s" ;; *) bad "state=$s（預期 done … 0）" ;; esac
wait

echo "T11 密碼一直不通過：問 6 次就停、放回佇列"
reset_jobs
printf 'echo x\n' | ssh nas "$R submit" >/dev/null
out=$( (printf 'y\n'; sleep 13) | timeout 12 ssh -tt nas "FAKE_SUDO_FAILS=99 $R" 2>&1 | tr -d '\r')
echo "$out" | grep -q '問了 6 次' && ok "問 6 次就停" || bad "沒有停：$(echo "$out" | tail -2)"
n=$(ssh nas "cat $T/sudo-count")
[ "$n" = 6 ] && ok "sudo -v 剛好 6 次" || bad "sudo -v $n 次"
[ "$(st)" = pending ] && ok "state=pending" || bad "state=$(st)"

sleep 2
alive && bad "有殘留的執行器程序" || ok "沒有殘留程序"
cleanup
echo "== $pass 通過、$fail 失敗 =="
