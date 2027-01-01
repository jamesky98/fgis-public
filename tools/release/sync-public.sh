#!/usr/bin/env bash
# 更新公開版 repo（fgis-public）：匯出＋掃描 → 換進公開版的工作資料夾 → commit。**不推送**。
#
# 用法（Git Bash，在哪個資料夾執行都可以）：bash tools/release/sync-public.sh [公開版資料夾] [commit，預設 HEAD]
#   公開版資料夾預設是專案旁邊的 ../fgis-public（在專案外：不受 watcher 影響、不會像 scratchpad 被清掉）。
#
#   1. 公開版資料夾不存在就 clone（網址：https://github.com/<git config user.name>/fgis-public.git，不寫死帳號；
#      可以用環境變數 FGIS_PUBLIC_REPO 指定別的網址）。存在時先確認沒有未提交的改動、與遠端同步（pull --ff-only）。
#   2. 用 export-public.sh 匯出到暫存資料夾、建置前端放進 deploy/web/html（對方不用建置），再掃描。**掃描有發現就停**，公開版資料夾不動。需要 Node.js。
#   3. 公開版資料夾裡除了 .git 全部換成匯出的內容（刪掉的檔也會刪掉），列出這次改了哪些檔。
#   4. 用 GitHub 的匿名信箱 commit（<id>+<帳號>@users.noreply.github.com，從 gh 取；拿不到就停，不用 git 設定的 email）。
#      commit 訊息預設「同步 <日期>」（不用主 repo 的 commit 標題：那裡常寫 NAS、部署驗收等內部細節），用環境變數 FGIS_PUBLIC_MSG 指定。
#   5. 印出推送指令。看過「改了哪些檔」再自己推（推出去就收不回來）。
#
# 主 repo 只讀不改。需要：git、gh（已登入）。
set -euo pipefail

# 依腳本自己的位置決定專案，不看目前所在的資料夾：從別的專案執行時，原本會匯出那個專案
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(git -C "$here" rev-parse --show-toplevel)
pub=${1:-"$root/../fgis-public"}
rev=${2:-HEAD}

login=$(git -C "$root" config user.name || true)
url=${FGIS_PUBLIC_REPO:-"https://github.com/$login/fgis-public.git"}

echo "==> 公開版資料夾：$pub"
if [ ! -d "$pub/.git" ]; then
  if [ -e "$pub" ] && [ -n "$(ls -A "$pub" 2>/dev/null)" ]; then
    echo "資料夾存在但不是 git repo，也不是空的：$pub" >&2
    exit 2
  fi
  echo "==> clone $url"
  git clone -q "$url" "$pub"
else
  if [ -n "$(git -C "$pub" status --porcelain)" ]; then
    echo "公開版資料夾有未提交的改動，先處理掉再同步：" >&2
    git -C "$pub" status --short >&2
    exit 2
  fi
  echo "==> 與遠端同步"
  git -C "$pub" pull -q --ff-only
fi

author_mail=$(gh api user -q '"\(.id)+\(.login)@users.noreply.github.com"' 2>/dev/null || true)
author_name=$(gh api user -q .login 2>/dev/null || true)
if [ -z "$author_mail" ] || [ -z "$author_name" ]; then
  echo "拿不到 GitHub 的匿名信箱（gh 沒登入？）；不用 git 設定的 email，停止" >&2
  exit 2
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if ! FGIS_EXPORT_WEB=1 bash "$here/export-public.sh" "$tmp/out" "$rev"; then
  echo "==> 掃描有發現或匯出失敗，公開版資料夾沒有動。改掉之後提交，再重跑" >&2
  exit 1
fi

echo "==> 換進公開版資料夾"
find "$pub" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
cp -a "$tmp/out/." "$pub/"
git -C "$pub" add -A
if git -C "$pub" diff --cached --quiet; then
  echo "==> 沒有變動，不 commit"
  exit 0
fi
echo "==> 這次改了這些檔："
git -C "$pub" diff --cached --stat | tail -40

# 用 CST-8 不用 Asia/Taipei：Windows 的 Git Bash 沒有時區資料，不認得的名稱會當成 UTC，臺灣早上 8 點前日期少一天
msg=${FGIS_PUBLIC_MSG:-"同步 $(TZ=CST-8 date +%Y-%m-%d)"}
git -C "$pub" -c user.name="$author_name" -c user.email="$author_mail" commit -q -m "$msg"
echo "==> 已 commit（還沒推送）：$(git -C "$pub" log -1 --format='%h %s')"
echo "    看過上面的檔案清單，沒問題再推：git -C \"$pub\" push"
