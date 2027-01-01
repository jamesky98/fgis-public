#!/usr/bin/env bash
# 產生公開用的乾淨原始碼（決策紀錄第 47 條決定一第 4、6 點；開發期程第 16 項）
#
# 用法（Git Bash，在哪個資料夾執行都可以）：bash tools/release/export-public.sh <輸出目錄> [commit，預設 HEAD]
#   環境變數 FGIS_EXPORT_WEB=1：一併建置前端、放進 deploy/web/html（sync-public.sh 會設）。
#   1. 用 git archive 取出指定 commit 的檔案（只有已提交的；工作目錄裡沒提交的改動不會帶出去），放到 <輸出目錄>（必須不存在或是空的）。
#   2. 拿掉不公開的：docs/designs/（論文材料，含 NAS、網域等內部細節）、db/seed/（試作資料，圖徵 id 是這個資料庫專屬的）、
#      CLAUDE.md、.claude/（開發助手的設定與內部環境說明）、EXTRACT.md（抽取套件的內部筆記）、deploy-nas.cmd（NAS 專用）。
#   3. 掃描剩下的檔案有沒有內部資訊：NAS 的實際位址、測試站網域、個人帳號與 email（從 git config 取，不寫在這裡）、測試帳號名稱、金鑰與權杖的樣式。
#      有找到就列出「檔案:行號: 符合的樣式」並以結束碼 1 結束——要逐一看過、改掉或確認沒問題，再重新產生。
#   4. 沒有歷史紀錄：輸出目錄不是 git repo，公開時在那裡 git init、第一個 commit，推到新的 repo（不要推現在這個 repo 的歷史，
#      commit 歷史裡有 NAS 細節、內部網域、測試帳號名稱與 email）。
#
# 只讀不改這個 repo；不連網路、不推送。
set -euo pipefail

out=${1:?用法：bash tools/release/export-public.sh <輸出目錄> [commit]}
rev=${2:-HEAD}
# 依腳本自己的位置決定專案，不看目前所在的資料夾：從別的專案執行時，原本會匯出那個專案
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(git -C "$here" rev-parse --show-toplevel)

if [ -e "$out" ] && [ -n "$(ls -A "$out" 2>/dev/null)" ]; then
  echo "輸出目錄不是空的：$out" >&2
  exit 2
fi
mkdir -p "$out"
commit=$(git -C "$root" rev-parse --short "$rev")
echo "==> 取出 $commit 的檔案到 $out"
git -C "$root" archive --format=tar "$rev" | tar -x -C "$out"

echo "==> 拿掉不公開的檔案"
for p in docs/designs db/seed CLAUDE.md EXTRACT.md .claude deploy-nas.cmd; do
  if [ -e "$out/$p" ]; then
    rm -rf "${out:?}/$p"
    echo "    - $p"
  fi
done

# 前端建置產物（開發期程第 20 項第 1 點：對方 clone 後不用建置就能部署）：FGIS_EXPORT_WEB=1 時在匯出的檔案裡建置，
# 放到 deploy/web/html（deploy.sh 從那裡讀），並讓公開版追蹤它。建置在掃描之前，打包後的檔案也會被掃到。
# 用匯出的那一份原始碼建置，所以和公開的原始碼一定是同一版；需要 Node.js（npm）
if [ "${FGIS_EXPORT_WEB:-0}" = 1 ]; then
  echo "==> 建置前端（$commit）"
  ( cd "$out/frontend" && npm ci --no-audit --no-fund >/dev/null && FGIS_REV="$commit" npm run build >/dev/null )     || { echo "前端建置失敗" >&2; exit 2; }
  rm -rf "${out:?}/deploy/web/html"
  mkdir -p "$out/deploy/web"
  mv "$out/frontend/dist" "$out/deploy/web/html"
  rm -rf "${out:?}/frontend/node_modules"
  # 主 repo 不追蹤建置產物；公開版要追蹤，拿掉那一行
  sed -i '/^deploy\/web\/html\/\?$/d' "$out/.gitignore"
  grep -q '^deploy/web/html' "$out/.gitignore" && { echo ".gitignore 還排除 deploy/web/html" >&2; exit 2; }
  echo "    deploy/web/html：$(find "$out/deploy/web/html" -type f | wc -l) 個檔"
fi

echo "==> 掃描內部資訊"
# 帳號名稱、email 不寫死在這支腳本裡（腳本本身也會公開）：執行時從 git 設定取
me_name=$(git -C "$root" config user.name || true)
me_mail=$(git -C "$root" config user.email || true)
me_local=${me_mail%@*}
# 樣式（延伸正規表示式，不分大小寫）。誤判可以在這裡加註解說明後調整，不要直接拿掉整條
gmail_re='[A-Za-z0-9._%+-]+@gmail\.com'
patterns=(
  '192\.168\.0\.103'                         # NAS 的實際位址（文件的範例位址 192.168.1.20 不算）
  'fgis\.win'                                # 測試站的網域
  "$gmail_re"                                # 個人 email（範例請寫成 <你的帳號>@gmail.com 或 @example.com，才不會被列出）
  '\bmail-[acde]\b|\btest[AB]\b'             # 保留的測試帳號
  'BEGIN [A-Z ]*PRIVATE KEY'                 # 私鑰
  'ghp_[A-Za-z0-9]{20,}|github_pat_|sk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|xox[bp]-'   # 權杖
  'eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{10,}'   # JWT（兩段以上，以點分開；package-lock 的雜湊不算）
  '(PASSWORD|SECRET)=[^ $<{*]+'              # 寫死的密碼（範本的空值、${VAR}、腳本裡 case 比對的 PASSWORD=*) 不算）
)
for v in "$me_name" "$me_local"; do
  [ -n "$v" ] && patterns+=("$(printf '%s' "$v" | sed 's/[.[\*^$()+?{|]/\\&/g')")   # git 的帳號名稱、email 的帳號部分
done
# 刻意公開的聯絡資訊（使用者 2026-12-01 決定）：只在 README.md、NOTICE.md、SECURITY.md 裡放行，其他檔出現照樣列出。
# 從 git 設定組出來，不寫死：作者 email、公開 repo 的網址
allow=()
[ -n "$me_mail" ] && allow+=("$me_mail")
[ -n "$me_name" ] && allow+=("github.com/$me_name/fgis-public")
# 示範網址（使用者 2026-12-02 決定公開）：同樣只在這三個檔放行，程式與其他文件裡出現照樣列出
allow+=("https://map.fgis.win/")
# 自己做的套件（使用者決定公開：Google 登入兩個 2026-12-31；taiwan-crs、basemaps、gdal-vector 2027-01-01）：套件名稱帶帳號名稱，每個檔都放行，但只放行清單裡套件的完整名稱與壓縮檔名；
# 帳號名稱單獨出現（含同一行的其他位置）照樣列出。壓縮檔（vendor/*.tgz）掃描看不進去，換版本時要自己解開看過
pkgs=()
if [ -n "$me_name" ]; then
  for p in google-login-server google-login-vue taiwan-crs basemaps gdal-vector; do pkgs+=("@$me_name/$p" "$me_name-$p-"); done
fi
strip_allowed() {   # 讀「檔案:行號:內容」，公開檔裡拿掉放行字串後還符合樣式的才留下
  local re=$1 line file rest a had
  while IFS= read -r line; do
    rest=${line#"$out"/}            # 先拿掉輸出目錄（Windows 路徑本身帶冒號），再切「檔案:」
    file=${rest%%:*}; rest=${rest#*:}
    had=$rest
    for a in ${pkgs[@]+"${pkgs[@]}"}; do rest=${rest//"$a"/}; done
    # 有拿掉套件名稱的才重新比對；沒有的照原本的判斷
    if [ "$rest" != "$had" ]; then printf '%s\n' "$rest" | grep -qE -- "$re" || continue; fi
    case "$file" in
      README.md|NOTICE.md|SECURITY.md)
        for a in "${allow[@]}"; do rest=${rest//"$a"/}; done
        printf '%s\n' "$rest" | grep -qE -- "$re" || continue ;;
      deploy/web/html/third-party-licenses.txt)
        # 第三方套件的授權條文（建置時產生），裡面是原作者的 email，條文要原樣保留；只對 email 這條樣式放行
        [ "$re" = "$gmail_re" ] && continue
        # 自己做的 MIT 套件（taiwan-crs、basemaps、gdal-vector）的著作權聲明，MIT 規定要保留；整行剛好是這一句才放行（rest 前面還有行號）
        [ -n "$me_name" ] && [[ "${rest%$'\r'}" =~ ^[0-9]+:Copyright\ \(c\)\ [0-9]{4}\ (.*)$ ]] && [ "${BASH_REMATCH[1]}" = "$me_name" ] && continue ;;
    esac
    printf '%s\n' "$line"
  done
  return 0
}
hits=0
for re in "${patterns[@]}"; do
  found=$(grep -rInE --exclude-dir=node_modules --exclude=export-public.sh -- "$re" "$out" 2>/dev/null | strip_allowed "$re" || true)
  if [ -n "$found" ]; then
    echo "--- 樣式：$re"
    echo "$found" | sed "s|^$out/||" | head -50
    n=$(echo "$found" | wc -l)
    hits=$((hits + n))
    [ "$n" -gt 50 ] && echo "    （另外 $((n - 50)) 處沒列出）"
  fi
done

files=$(find "$out" -type f | wc -l)
if [ "$hits" -gt 0 ]; then
  echo "==> 找到 $hits 處要看過（共 $files 個檔）。改掉或確認沒問題後重新產生" >&2
  exit 1
fi
echo "==> 沒有找到內部資訊（共 $files 個檔）。更新公開版用 tools/release/sync-public.sh"
