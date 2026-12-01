#!/bin/sh
# 後端容器裡的 GDAL（讀入向量檔，決策紀錄第 17 條 2026-10-20 補充）：唯讀檢查，deploy.sh 在驗收前執行
#   dc exec -T backend sh -s < deploy/scripts/gdal-check.sh
# 專驗壞掉時不報錯的：TWD67 → TWD97 TM2 要做基準轉換。PROJ 找不到轉換時會用不做基準轉換的「大約」轉換，偏約 830 m 照樣算出結果
# （2026-10-25 探測；踩過的坑第三節）
set -u
rc=0
if ! command -v ogr2ogr >/dev/null 2>&1; then
  echo "[失敗]     後端容器沒有 ogr2ogr（讀入向量檔不能用；backend/Dockerfile 的 apk add gdal-tools）"
  exit 1
fi
fmts=$(ogrinfo --formats 2>/dev/null)
missing=""
for d in "DGN" "DXF" "KML" "ESRI Shapefile" "GeoJSON"; do
  echo "$fmts" | grep -q " $d -vector-" || missing="$missing $d"
done
if [ -z "$missing" ]; then
  echo "[通過]     後端 GDAL 讀取器齊全（$(ogr2ogr --version | cut -d, -f1)：DGN、DXF、KML、Shapefile、GeoJSON）"
else
  echo "[失敗]     後端 GDAL 缺讀取器：$missing"
  rc=1
fi
# TWD67 TM2 的 E 215000 N 2675000 → TWD97 TM2 應為 E 215828.589 N 2674793.085（EPSG 的平移 +828.589、−206.915）
out=$(printf '%s' '{"type":"FeatureCollection","features":[{"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[215000,2675000]}}]}' \
  | ogr2ogr -f GeoJSON /vsistdout/ /vsistdin/ -s_srs EPSG:3828 -t_srs EPSG:3826 2>/dev/null \
  | tr -d '\n ' | sed -n 's/.*"coordinates":\[\([0-9.]*\),\([0-9.]*\)\].*/\1 \2/p')
if echo "$out" | awk '{ dx = $1 - 215828.589; dy = $2 - 2674793.085; exit !(NF == 2 && dx * dx + dy * dy < 0.01) }'; then
  echo "[通過]     TWD67 → TWD97 TM2 有做基準轉換（E 215000 N 2675000 → ${out}）"
else
  echo "[失敗]     TWD67 → TWD97 TM2 的結果不對：${out:-（沒有輸出）}（應為 215828.589 2674793.085；可能退回不做基準轉換的大約轉換，TWD67 的圖會偏約 830 m）"
  rc=1
fi
exit $rc
