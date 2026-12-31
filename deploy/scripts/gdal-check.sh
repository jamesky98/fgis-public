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
# 系統圖徵輸出經緯度（0131 起資料庫存 4326）：4326 → 4326 要原樣，經度在前（軸順序弄反時臺灣會跑到北極附近，不報錯）
out=$(printf '%s' '{"type":"FeatureCollection","features":[{"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[120.123456789,24.987654321]}}]}' \
  | ogr2ogr -f GeoJSON /vsistdout/ /vsistdin/ -lco RFC7946=YES -lco COORDINATE_PRECISION=9 -s_srs EPSG:4326 -t_srs EPSG:4326 2>/dev/null \
  | tr -d '\n ' | sed -n 's/.*"coordinates":\[\([0-9.]*\),\([0-9.]*\)\].*/\1 \2/p')
if [ "$out" = "120.123456789 24.987654321" ]; then
  echo "[通過]     經緯度原樣輸出（經度在前、9 位小數）"
else
  echo "[失敗]     經緯度輸出不對：${out:-（沒有輸出）}（應為 120.123456789 24.987654321）"
  rc=1
fi
# 國外的檔（決策紀錄第 1 條 F2）：奈洛比 經緯度 → UTM 37S → 經緯度。平面坐標用 3826 時這裡算不回來
out=$(printf '%s' '{"type":"FeatureCollection","features":[{"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[36.82,-1.29]}}]}' \
  | ogr2ogr -f GeoJSON /vsistdout/ /vsistdin/ -lco COORDINATE_PRECISION=4 -s_srs EPSG:4326 -t_srs EPSG:32737 2>/dev/null)
xy=$(echo "$out" | tr -d '\n ' | sed -n 's/.*"coordinates":\[\([0-9.]*\),\([0-9.]*\)\].*/\1 \2/p')
back=$(printf '%s' "$out" | ogr2ogr -f GeoJSON /vsistdout/ /vsistdin/ -lco COORDINATE_PRECISION=9 -s_srs EPSG:32737 -t_srs EPSG:4326 2>/dev/null \
  | tr -d '\n ' | sed -n 's/.*"coordinates":\[\([0-9.-]*\),\([0-9.-]*\)\].*/\1 \2/p')
if echo "$xy $back" | awk '{ dx = $1 - 257422.780; dy = $2 - 9857312.068; a = $3 - 36.82; b = $4 + 1.29; exit !(NF == 4 && dx * dx + dy * dy < 0.0001 && a * a + b * b < 1e-16) }'; then
  echo "[通過]     國外的平面坐標（奈洛比 UTM 37S）往返不變（$xy → $back）"
else
  echo "[失敗]     國外的平面坐標不對：${xy:-（沒有輸出）} → ${back:-（沒有輸出）}（應為 257422.780 9857312.068 → 36.82 -1.29）"
  rc=1
fi
exit $rc
