#!/bin/bash
# 找出 NAS 上持續讀寫硬碟的程序與容器（唯讀，不改任何東西）
# 用法（Windows）：scp -O tools/check/nas_io_top.sh nas:/tmp/ 後 ssh -t nas sudo bash /tmp/nas_io_top.sh [取樣秒數，預設 60]
# NAS 的 /tmp 是 tmpfs（不影響量測，重開機會清掉）且 noexec，要用 bash 帶起來
#   部署後就在 /volume1/docker/fgis/tools/check/nas_io_top.sh，不用另外上傳
# 磁碟：md0 是 DSM 系統分割區（4 顆 HDD 的 RAID1，每筆寫入 4 顆都寫）、md2 是資料磁碟區、md3 是 SSD 磁碟區（Docker）
SEC=${1:-60}
DOCKER=/usr/local/bin/docker
# 沒有 root 讀不到其他程序的 /proc/<pid>/io、連不上 docker：照跑會印出一張空的排名表，看起來像「沒有程序在寫」
if [ "$(id -u)" != 0 ]; then
  echo "要用 root 執行（sudo bash $0）：否則程序排名是空的，不代表沒有程序在寫" >&2
  exit 2
fi
TMP=$(mktemp -d)

# /proc/<pid>/io 第 5、6 行是實際落到儲存裝置的 read_bytes、write_bytes
snap() {
  for f in /proc/[0-9]*/io; do
    p=${f#/proc/}; p=${p%/io}
    { read -r _ _; read -r _ _; read -r _ _; read -r _ _; read -r _ r; read -r _ w; } 2>/dev/null < "$f" || continue
    echo "$p $r $w"
  done
}
disk() { awk '$3 ~ /^(sata[0-9]+|nvme[0-9]n[0-9]|md[0-9]+)$/ {print $3, $4, $8}' /proc/diskstats; }

snap > "$TMP/p1"; disk > "$TMP/d1"
for ((i = SEC; i > 0; i--)); do
  printf '\r取樣中…已經過 %3d 秒，剩 %3d 秒 ' $((SEC - i)) "$i"; sleep 1
done
printf '\r取樣完成（%d 秒）                    \n\n' "$SEC"
snap > "$TMP/p2"; disk > "$TMP/d2"

echo "== 各磁碟（每秒 I/O 次數）=="
awk -v s="$SEC" 'NR==FNR{r[$1]=$2; w[$1]=$3; next}
  {printf "  %-8s 讀 %6.1f 次/秒   寫 %6.1f 次/秒\n", $1, ($2-r[$1])/s, ($3-w[$1])/s}' "$TMP/d1" "$TMP/d2"

echo; echo "== 寫入量前 20 名的程序 =="
printf '  %10s %10s  %-7s %-16s %s\n' '寫 KB/s' '讀 KB/s' 'PID' '程序' '容器'
awk -v s="$SEC" 'NR==FNR{r[$1]=$2; w[$1]=$3; next}
  ($1 in w){dw=$3-w[$1]; dr=$2-r[$1]; if (dw+dr > 0) printf "%.1f %.1f %s\n", dw/1024/s, dr/1024/s, $1}' \
  "$TMP/p1" "$TMP/p2" | sort -rn | head -20 |
while read -r dw dr pid; do
  comm=$(cat "/proc/$pid/comm" 2>/dev/null || echo '(已結束)')
  cid=$(grep -oE '[0-9a-f]{64}' "/proc/$pid/cgroup" 2>/dev/null | head -1)
  name='-'; [ -n "$cid" ] && name=$($DOCKER inspect -f '{{.Name}}' "$cid" 2>/dev/null | sed 's#^/##')
  printf '  %10s %10s  %-7s %-16s %s\n' "$dw" "$dr" "$pid" "$comm" "$name"
done

echo; echo "== 容器的記錄檔大小（json-file 預設不輪替）=="
$DOCKER ps -q | xargs -r $DOCKER inspect -f '{{.Name}} {{.LogPath}}' | while read -r n p; do
  printf '  %-28s %s\n' "${n#/}" "$(du -h "$p" 2>/dev/null | cut -f1)"
done

echo; echo "== Docker 空間（映像、建置快取）=="
$DOCKER system df
echo "  懸空映像（<none>）數量：$($DOCKER images -f dangling=true -q | wc -l)"

rm -rf "$TMP"
