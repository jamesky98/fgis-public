#!/bin/sh
# 唯讀驗收，在 tools 容器（compose 內部網路）裡執行，經由 nginx 檢查。
# 結果分三種：通過／失敗／無法驗證。「無法驗證」不算通過。
# 任何一項失敗 → 結束碼 1。
set -u

# 預設在 tools 容器裡經由 nginx 檢查；SMOKE_BASE 可改成對外網址（例如從開發機直接驗 http://NAS:8088）
BASE="${SMOKE_BASE:-http://nginx}"
# 在容器內時假裝成對外網址的 Host，才能檢查服務產生的網址是否正確
PUBLIC_HOST="${PUBLIC_ORIGIN#*://}"
# 對外網址的協定：前面有終結 HTTPS 的代理時（共用主機部署），內部直連要帶上它，Martin 才會產生 https 的圖磚網址
PUBLIC_SCHEME="${PUBLIC_ORIGIN%%://*}"
PASS=0; FAIL=0; SKIP=0
ok()   { echo "[通過]     $1"; PASS=$((PASS + 1)); }
bad()  { echo "[失敗]     $1"; FAIL=$((FAIL + 1)); }
skip() { echo "[無法驗證] $1"; SKIP=$((SKIP + 1)); }

# GeoServer 的資料服務經 nginx 要登入（決策紀錄第 13、15 條）：服務本身的檢查改在內部網路直連 GeoServer；
# 從開發機跑時設 SMOKE_GS_BASE（8080 只給 NAS 本機：先開 SSH 通道 ssh -L 8080:localhost:8080 nas，再用 http://localhost:8080/geoserver）
GS="${SMOKE_GS_BASE:-http://geoserver:8080/geoserver}"

# 回傳 HTTP 狀態碼，內容存到 /tmp/body（不跟隨轉址：要看到 302 本身）
get() { curl -s -o /tmp/body -w '%{http_code}' -H 'Cache-Control: no-cache' "$BASE$1"; }
gsget() { curl -s -o /tmp/body -w '%{http_code}' -H 'Cache-Control: no-cache' "$GS$1"; }
# 圖磚大小（bytes）；Martin 空圖磚回 204、無內容。不送 Accept-Encoding，取得未壓縮的大小
tile_size() { c=$(get "/tiles/$1"); [ "$c" = 200 ] && wc -c < /tmp/body | tr -d ' ' || echo "0:$c"; }

# 前端三個入口：瀏覽頁訪客可進；編輯、後台沒登入要被導回首頁登入（nginx auth_request）
c=$(get /); [ "$c" = 200 ] && ok "前端入口 /（訪客可進）" || bad "前端入口 / 回應 $c"
# 轉址要是相對路徑：絕對網址會帶容器內的埠 80，從 :8088 或 https 進來的瀏覽器會被導到別的地方
# （2026-10-12 實測：導到 http://192.168.1.20/?login=1…，少了 :8088）。這裡從容器網路連，埠剛好相同，只能看 Location 原文
for p in /edit/ /admin/; do
  c=$(curl -s -o /dev/null -D /tmp/hdr -w '%{http_code}' -H 'Cache-Control: no-cache' "$BASE$p")
  loc=$(tr -d '\r' < /tmp/hdr | sed -n 's/^[Ll]ocation: *//p' | head -n 1)
  case "$c $loc" in
    "302 /?login=1"*) ok "未登入擋 $p（導回首頁登入，相對路徑 $loc）" ;;
    302*login=1*) bad "未登入導回登入的網址不是相對路徑：$loc（從 :8088 或 https 進來會導錯地方）" ;;
    *) bad "未登入沒有擋 $p：回應 $c $loc（應為 302 導回 /?login=1）" ;;
  esac
done
# 確認上線的是建置產物（引用 Vite 打包的 /assets/*.js），不是舊的佔位頁或空目錄
c=$(get /)
if [ "$c" = 200 ] && grep -q 'src="/assets/[^"]*\.js"' /tmp/body; then
  ok "前端是建置產物（引用 /assets/*.js）"
else
  bad "前端不是建置產物（/ 回應 $c，沒有引用 /assets/*.js）：用 publish.ps1 部署才會建置上傳"
fi
# 快取（2026-10-17）：入口頁 no-cache（否則部署後瀏覽器仍用舊前端）；帶雜湊的 /assets/ 長期快取；不存在的舊檔回 404 而不是 index.html
asset=$(grep -o 'src="/assets/[^"]*\.js"' /tmp/body | head -1 | sed 's/^src="//; s/"$//')
hidx=$(curl -s -D - -o /dev/null "$BASE/" | tr -d '\r' | grep -i '^cache-control:' | head -1)
hasset=$( [ -n "$asset" ] && curl -s -D - -o /dev/null "$BASE$asset" | tr -d '\r' | grep -i '^cache-control:' | head -1)
c404=$(curl -s -D /tmp/a404-hdr -o /dev/null -w '%{http_code}' "$BASE/assets/zz-smoke-not-exist.js")
h404=$(tr -d '\r' < /tmp/a404-hdr | grep -i '^cache-control:' | head -1)
case "$hidx" in
  *no-cache*) ok "入口頁不快取（$hidx）" ;;
  *) bad "入口頁沒有 no-cache（${hidx:-沒有 Cache-Control}）：部署後瀏覽器可能仍用舊前端" ;;
esac
case "$hasset" in
  *immutable*) ok "打包檔長期快取（$asset：$hasset）" ;;
  *) bad "打包檔沒有長期快取（$asset：${hasset:-沒有 Cache-Control}）" ;;
esac
[ "$c404" = 404 ] && ok "不存在的打包檔回 404（不退回 index.html）" || bad "不存在的打包檔回應 $c404（應為 404）"
# 404 不可以長期快取：部署空窗時 Cloudflare 會把 404 存一年，網站恢復後照樣打不開（2026-11-15，踩過的坑第五節）
case "$h404" in
  *no-store*) ok "不存在的打包檔不快取（$h404）" ;;
  *) bad "不存在的打包檔沒有 no-store（${h404:-沒有 Cache-Control}）：部署空窗的 404 會被 Cloudflare 存下來" ;;
esac
# 地圖樣式由後端提供（0030；訪客可讀）：要有內容、帶 ETag；同一個 ETag 再問要回 304（瀏覽器靠它不重傳）
c=$(curl -s -o /tmp/body -D /tmp/style-hdr -w '%{http_code}' "$BASE/api/map-style")
tag=$(grep -i '^etag:' /tmp/style-hdr | head -1 | cut -d' ' -f2- | tr -d '\r')
n=$(grep -o '"kind"' /tmp/body | wc -l)
if [ "$c" = 200 ] && [ "$n" -ge 1 ] && [ -n "$tag" ]; then
  c2=$(curl -s -o /dev/null -w '%{http_code}' -H "If-None-Match: $tag" "$BASE/api/map-style")
  [ "$c2" = 304 ] && ok "地圖樣式 /api/map-style（訪客可讀、$n 個樣式、ETag 相同回 304）" || bad "地圖樣式 /api/map-style 帶同一個 ETag 再問回 $c2（應為 304）"
else
  bad "地圖樣式 /api/map-style 回應 $c、樣式 $n 個、ETag「$tag」（地圖會無法載入）"
fi
# 介面語言（0108；決策紀錄第 40 條）：索引目錄隨前端部署（後端靠它檢核、建立繁中與英文）；語言清單至少有繁中、英文；英文的譯文有內容
c=$(get /i18n/catalog.json); nk=$(grep -o '"params":' /tmp/body | wc -l)
[ "$c" = 200 ] && [ "$nk" -ge 100 ] && ok "語言的索引目錄 /i18n/catalog.json（$nk 個索引）" || bad "語言的索引目錄 /i18n/catalog.json 回應 $c、$nk 個索引（後端無法檢核語言檔）"
c=$(get /api/i18n/languages)
if [ "$c" = 200 ] && grep -q '"code":"zh-TW"' /tmp/body && grep -q '"code":"en"' /tmp/body; then
  c2=$(get /api/i18n/messages/en); ne=$(grep -o '":"' /tmp/body | wc -l)
  [ "$c2" = 200 ] && [ "$ne" -ge 100 ] && ok "介面語言（訪客可讀；繁中、英文都在，英文 $ne 個譯文）" || bad "英文的譯文 /api/i18n/messages/en 回應 $c2、$ne 個（英文介面會變回中文）"
else
  bad "語言清單 /api/i18n/languages 回應 $c、沒有繁中或英文（$(head -c 200 /tmp/body)）"
fi

# Martin
c=$(get /tiles/health); [ "$c" = 200 ] && ok "Martin 健康檢查" || bad "Martin /tiles/health 回應 $c"
c=$(get /tiles/catalog)
if [ "$c" = 200 ]; then
  ok "Martin 圖層目錄"
  # 只發布圖磚函式：pub 的 view 不經比例尺篩選（A05：building view 在 z14 一張 1.24 MB）
  views=$(grep -o '"\(building\|landmark_point\|landmark_area\)":{' /tmp/body | tr -d '":{' | tr '\n' ' ')
  [ -z "$views" ] && ok "Martin 只發布圖磚函式（沒有 view 圖層）" || bad "Martin 發布了 view 圖層：$views（martin/config.yaml 應為 tables: false）"
  layer=$(sed -n 's/^{"tiles":{"\([^"]*\)".*/\1/p' /tmp/body)
  if [ -z "$layer" ]; then
    skip "Martin 圖磚內容：目錄裡沒有任何圖層"
    skip "TileJSON 圖磚網址是否為對外網址：目錄裡沒有任何圖層"
  else
    # 已知圖磚：臺中車站一帶（120.6869°E, 24.1373°N；試作分析紀錄 A05）。只回 200 的空圖磚不算有內容。
    # 三張都空（或非 200）→ 可能是資料尚未匯入，也可能是圖層壞了，分不出來 → 無法驗證
    sb16=$(tile_size tile_building/16/54738/28237)
    sp14=$(tile_size tile_landmark_point/14/13684/7059)
    sa15=$(tile_size tile_landmark_area/15/27369/14118)
    nonzero=0
    for v in "$sb16" "$sp14" "$sa15"; do case "$v" in 0*|"") ;; *) nonzero=$((nonzero + 1)) ;; esac; done
    if [ "$nonzero" -eq 0 ]; then
      skip "Martin 圖磚有內容：臺中車站一帶三張圖磚都是空的（資料未匯入或圖層壞掉，無法區分）"
      skip "比例尺切換：沒有資料"
    else
      [ "$nonzero" -eq 3 ] && ok "Martin 圖磚有內容（建物 z16 ${sb16} B、地標點 z14 ${sp14} B、地標面 z15 ${sa15} B）" \
        || bad "Martin 圖磚有內容：有的圖層是空的（建物 z16 ${sb16}、地標點 z14 ${sp14}、地標面 z15 ${sa15}；0:狀態碼＝空圖磚）"
      # 回應時間：地標點圖磚（經 view 連多張表，最容易退化）。部署時 Martin 剛重啟、快取是空的，量到的是真的查詢時間；
      # 平常手動重跑可能取到快取而偏快。0011 的退化（每張 3～4 s，A07）就是這項沒有檢查才在部署後才發現。
      # 門檻 1.5 s：正常 z16 約 0.02～0.2 s（A05）。z11 走精選路徑（0011～0013），一張涵蓋整個試作範圍，最容易選錯計畫
      for tz in 16/54738/28237 11/1710/882; do
        tt=$(curl -s -o /dev/null -w '%{time_total}' "$BASE/tiles/tile_landmark_point/$tz")
        if awk "BEGIN { exit !($tt < 1.5) }"; then
          ok "地標點圖磚回應時間 ${tt} s（$tz，門檻 1.5 s）"
        else
          bad "地標點圖磚回應時間 ${tt} s 超過 1.5 s（$tz）——查詢可能退化成大範圍掃描，請看執行計畫"
        fi
      done
      # 交通、水系（0032、0039、0040）：低比例尺一張涵蓋整個試作範圍，通用計畫走空間索引時 z11 要 7 s（0039 之前）；
      # 0039 又讓 z15 以上變慢（z16 43 → 341 ms，0040 修正）。z11、z13 走「從圖層出發」、z16 走空間索引，三級都量。
      # 先量時間、再查內容：查內容會讓 Martin 快取那張圖磚，之後量到的是快取（0039 部署時 z11 量到 0.001 s 就是這樣）
      for tz in tile_transport_line/11/1710/882 tile_transport_line/13/6842/3529 tile_transport_line/16/54738/28237 \
                tile_water_line/11/1710/882 tile_water_area/13/6842/3529 tile_transport_area/16/54738/28237; do
        tt=$(curl -s -o /dev/null -w '%{time_total}' "$BASE/tiles/$tz")
        if awk "BEGIN { exit !($tt < 1.5) }"; then
          ok "交通、水系圖磚回應時間 ${tt} s（$tz，門檻 1.5 s）"
        else
          bad "交通、水系圖磚回應時間 ${tt} s 超過 1.5 s（$tz）——查詢可能退化成大範圍掃描，請看執行計畫"
        fi
      done
      # 四張都空 → 資料未匯入或圖層壞掉，無法區分
      tl11=$(tile_size tile_transport_line/11/1710/882); tl16=$(tile_size tile_transport_line/16/54738/28237)
      wl11=$(tile_size tile_water_line/11/1710/882); wa13=$(tile_size tile_water_area/13/6842/3529)
      case "$tl11$tl16$wl11$wa13" in
        0*0*0*0*) skip "交通、水系圖磚有內容：臺中車站一帶四張都是空的（資料未匯入或圖層壞掉，無法區分）" ;;
        *) nz=0; for v in "$tl11" "$tl16" "$wl11" "$wa13"; do case "$v" in 0*|"") ;; *) nz=$((nz + 1)) ;; esac; done
           [ "$nz" -eq 4 ] && ok "交通、水系圖磚有內容（交通線 z11 ${tl11} B、z16 ${tl16} B；水系線 z11 ${wl11} B；水系面 z13 ${wa13} B）" \
             || bad "交通、水系圖磚有內容：有的是空的（交通線 z11 ${tl11}、z16 ${tl16}；水系線 z11 ${wl11}；水系面 z13 ${wa13}；0:狀態碼＝空圖磚）" ;;
      esac
      # 單線（0049，決策紀錄第 23 條）：中心線預設關閉後，鐵路、捷運、溝渠只剩單線在畫；空的就是標記或圖層壞了（地圖上整個消失、不報錯）
      ts13=$(tile_size tile_transport_single/13/6842/3529); ws14=$(tile_size tile_water_single/14/13684/7059)
      ne=0; for v in "$ts13" "$ws14"; do case "$v" in 0*|"") ne=$((ne + 1)) ;; esac; done
      [ "$ne" -eq 0 ] && ok "單線圖磚有內容（交通 z13 ${ts13} B、水系 z14 ${ws14} B）"         || bad "單線圖磚有內容：${ne} 張是空的（交通 z13 ${ts13}、水系 z14 ${ws14}；0:狀態碼＝空圖磚）——中心線預設關閉時這些線會整個不見"
      # 比例尺切換：同一處 z14 不畫建物面、只有地標點；z16 才有建物面（feature_type_display，STR.BLD 起於 z15）
      sb14=$(tile_size tile_building/14/13684/7059)
      case "$sb14:$sb16" in
        0*:0*) bad "比例尺切換：建物 z16 也是空圖磚（${sb16}），無法說明是比例尺篩掉的" ;;
        0*:*)  ok "比例尺切換：建物 z14 空圖磚、z16 有內容" ;;
        *)     bad "比例尺切換：建物 z14 應為空圖磚，實際 ${sb14} B" ;;
      esac
    fi
    # TileJSON 裡的圖磚網址必須是瀏覽器連得到的對外網址（含埠號與 /tiles 前綴）
    if [ -z "${PUBLIC_ORIGIN:-}" ]; then
      skip "TileJSON 圖磚網址是否為對外網址：沒有 PUBLIC_ORIGIN"
    else
      if [ -n "${SMOKE_BASE:-}" ]; then
        c=$(get "/tiles/$layer")
      else
        c=$(curl -s -o /tmp/body -w '%{http_code}' -H 'Cache-Control: no-cache' -H "Host: $PUBLIC_HOST" -H "X-Forwarded-Proto: $PUBLIC_SCHEME" "$BASE/tiles/$layer")
      fi
      if [ "$c" = 200 ] && grep -q "\"$PUBLIC_ORIGIN/tiles/$layer/{z}/{x}/{y}\"" /tmp/body; then
        ok "TileJSON 圖磚網址為 $PUBLIC_ORIGIN/tiles/$layer/{z}/{x}/{y}"
      else
        bad "TileJSON 圖磚網址不是對外網址（回應 $c）：$(grep -o '"tiles":\[[^]]*\]' /tmp/body)"
      fi
    fi
  fi
else
  bad "Martin /tiles/catalog 回應 $c"
fi

# 應用程式後端
c=$(get /api/health); [ "$c" = 200 ] && ok "後端健康檢查 /api/health" || bad "後端 /api/health 回應 $c"
# 編輯後清除圖磚快取（決策紀錄第 17 條）：後端連著資料庫通知、最近一次清除沒有失敗。背景作業的失敗只在 log 等於沒講
if grep -q '"tilePurge":null' /tmp/body; then
  skip "編輯後清除圖磚快取：後端沒有設定 MARTIN_URL"
else
  # 0100 起 /api/health 另有 tileBuild（也有 lastError）：只看 tilePurge 那一段
  tp="$(grep -o '"tilePurge":{[^}]*}' /tmp/body)"
  if printf '%s' "$tp" | grep -q '"listening":true' && printf '%s' "$tp" | grep -q '"lastError":null' && ! printf '%s' "$tp" | grep -q '"lastPurgeAt":null'; then
    ok "編輯後清除圖磚快取：後端已監聽資料庫通知，啟動時清除 Martin 快取成功"
  else
    bad "編輯後清除圖磚快取不正常：$(printf '%s' "$tp" | head -c 300)"
  fi
fi
# 預先做好的圖磚（0100；決策紀錄第 39 條）：後端的背景補做在跑、最近沒有失敗（部署後補做要幾分鐘，這裡不等做完）
tb="$(grep -o '"tileBuild":{"workers":[0-9]*,"builtSinceStart":[0-9]*,"lastBuiltAt":[^,]*,"lastError":[^,]*' /tmp/body)"
if grep -q '"tileBuild":null' /tmp/body || [ -z "$tb" ]; then
  bad "預先做好的圖磚：/api/health 沒有 tileBuild（後端沒有啟動背景補做）"
elif printf '%s' "$tb" | grep -q '"lastError":null'; then
  ok "預先做好的圖磚：後端背景補做中（$(printf '%s' "$tb" | grep -o '"builtSinceStart":[0-9]*')）"
else
  bad "預先做好的圖磚：背景補做出錯 $(printf '%s' "$tb" | head -c 300)"
fi
c=$(get /api/auth/me); [ "$c" = 401 ] && ok "未登入查詢目前使用者回 401" || bad "未登入 /api/auth/me 回應 $c（應為 401）"
# 來源檢查（CSRF 第二道，backend/src/origin.ts）：同源（Origin 與 Host 相同）可以送出，別的網站不行。
# 空帳密的登入：通過來源檢查是 400（請輸入帳號與密碼），被擋是 403。
# 同源用一個不在允許清單裡的網域驗（外部 IP、No-IP、Cloudflare Tunnel 的網域都靠這條規則，不必登記）
login_origin() { curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -H "Host: $1" -H "Origin: $2" --data-binary '{}' "$BASE/api/auth/login"; }
c=$(login_origin smoke-check.invalid https://evil.example); [ "$c" = 403 ] && ok "別的網站送出的登入被擋（403）" || bad "別的網站送出的登入回應 $c（應為 403）"
c=$(login_origin smoke-check.invalid:8088 http://smoke-check.invalid:8088); [ "$c" = 400 ] && ok "同源（不在允許清單的網域）的登入通過來源檢查" || bad "同源的登入回應 $c（應為 400；403 表示來源檢查擋錯，外部網址會登入不了）"
# 地圖編輯 API 只給編輯者（決策紀錄第 17 條；驗收是唯讀的，只驗「擋得住」，不實際寫入）
# 0083 起地標也走通用編輯（舊的 /api/edit/landmarks 拿掉，打它是 404）
EDIT_Q='/api/edit/shapes?layer=landmark_point&bbox=120.68,24.13,120.69,24.14'
c=$(get "$EDIT_Q"); [ "$c" = 401 ] && ok "未登入讀不到編輯資料（$EDIT_Q 回 401）" || bad "未登入讀編輯資料回應 $c（應為 401）"
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data '{}' "$BASE/api/edit/features")
[ "$c" = 401 ] && ok "未登入不能新增地標（POST /api/edit/features 回 401）" || bad "未登入新增地標回應 $c（應為 401）"
# 後台 API 只給管理者（決策紀錄第 19 條；唯讀驗收：只驗擋得住）
c=$(get '/api/admin/users'); [ "$c" = 401 ] && ok "未登入讀不到帳號清單（/api/admin/users 回 401）" || bad "未登入讀帳號清單回應 $c（應為 401）"
c=$(curl -s -o /dev/null -w '%{http_code}' -X PUT -H 'Content-Type: application/json' --data '{"value":10}' "$BASE/api/admin/settings/edit.snap_px")
[ "$c" = 401 ] && ok "未登入不能改系統參數（PUT /api/admin/settings 回 401）" || bad "未登入改系統參數回應 $c（應為 401）"
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/octet-stream' --data-binary 'x' "$BASE/api/edit/vector-import?name=a.dxf")
[ "$c" = 401 ] && ok "未登入不能讀入向量檔（POST /api/edit/vector-import 回 401）" || bad "未登入讀入向量檔回應 $c（應為 401）"
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data '{}' "$BASE/api/edit/vector-export")
[ "$c" = 401 ] && ok "未登入不能輸出向量檔（POST /api/edit/vector-export 回 401）" || bad "未登入輸出向量檔回應 $c（應為 401）"
# 參考影像的定位檔（0098；決策紀錄第 35 條 3b2）：編輯者以上才能讀寫自己的
SHA0=0000000000000000000000000000000000000000000000000000000000000000
c=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/edit/georef/$SHA0")
[ "$c" = 401 ] && ok "未登入讀不到定位檔（GET /api/edit/georef/… 回 401）" || bad "未登入讀定位檔回應 $c（應為 401）"
c=$(curl -s -o /dev/null -w '%{http_code}' -X PUT -H 'Content-Type: application/json' --data '{}' "$BASE/api/edit/georef/$SHA0")
[ "$c" = 401 ] && ok "未登入不能存定位檔（PUT /api/edit/georef/… 回 401）" || bad "未登入存定位檔回應 $c（應為 401）"
# 列出、刪除自己的（0105）
c=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/edit/georef")
[ "$c" = 401 ] && ok "未登入列不出定位檔（GET /api/edit/georef 回 401）" || bad "未登入列定位檔回應 $c（應為 401）"
c=$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "$BASE/api/edit/georef/$SHA0")
[ "$c" = 401 ] && ok "未登入不能刪定位檔（DELETE /api/edit/georef/… 回 401）" || bad "未登入刪定位檔回應 $c（應為 401）"

# ---- Martin 清快取端點不可從外部呼叫（決策紀錄第 17 條；nginx 的 /tiles/ 只放行 GET）----
c=$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "$BASE/tiles/cache/tile_building")
[ "$c" = 403 ] && ok "外部無法清 Martin 快取（DELETE /tiles/cache/… 回 403）" || bad "經 nginx 送 DELETE /tiles/cache/… 回應 $c（應為 403）"

# ---- 機敏圖磚（0118，決策紀錄第 44 條 P3）：公開的 /tiles/ 取不到 tile_r_*（含逗號合併、網址編碼），/tiles-r/ 沒登入回 401 ----
for path in tile_r_landmark_point/14/13684/7059 'tile_building,tile_r_building/16/54738/28237' '%74ile_r_building/16/54738/28237' tile_r_building; do
  c=$(get "/tiles/$path")
  [ "$c" = 404 ] && ok "公開的 /tiles/ 取不到機敏圖磚（/tiles/$path 回 404）" || bad "/tiles/$path 回應 $c（應為 404：機敏圖磚只能經 /tiles-r/）"
done
c=$(get /tiles-r/tile_r_landmark_point/14/13684/7059)
[ "$c" = 401 ] && ok "未登入取不到機敏圖磚（/tiles-r/… 回 401）" || bad "未登入取 /tiles-r/… 回應 $c（應為 401）"
c=$(get /tiles-r/tile_landmark_point/14/13684/7059)
[ "$c" = 404 ] && ok "/tiles-r/ 只放行機敏來源（tile_landmark_point 回 404）" || bad "/tiles-r/tile_landmark_point/… 回應 $c（應為 404）"

# ---- 地圖搜尋（決策紀錄第 16 條；訪客可用）----
# 中文搜尋取名稱「中段」查（CLAUDE.md 第五節）：臺中車站是精選地標（db/seed），試作資料一定有
search() { curl -s -o /tmp/body -w '%{http_code} %{time_total}' -G --data-urlencode "q=$1" "$BASE/api/search"; }
search_data=1
set -- $(search '中車')
if [ "$1" != 200 ]; then
  bad "訪客搜尋「中車」回應 $1（應為 200）"
elif grep -q '"results":\[\]' /tmp/body; then
  skip "訪客搜尋「中車」沒有結果：資料未匯入或搜尋函式壞掉，無法區分"
  search_data=0
elif grep -q '"name":"臺中車站"' /tmp/body; then
  ok "訪客搜尋名稱中段「中車」找得到臺中車站（$2 s）"
else
  bad "訪客搜尋「中車」找不到臺中車站：$(head -c 200 /tmp/body)"
fi
set -- $(search '台中車站')
if [ "$1" = 200 ] && grep -q '"name":"臺中車站"' /tmp/body; then
  ok "搜尋「台中車站」找得到「臺中車站」（台／臺視為相同）"
elif [ "$1" = 200 ] && [ "$search_data" = 0 ]; then
  # 從零部署（地圖是空的）：上面「中車」也沒有結果，找不到是因為沒有資料，不是台／臺的判斷壞掉（2026-12-01 從零部署實測誤判成失敗）
  skip "搜尋「台中車站」：沒有資料（同上），無法驗證台／臺視為相同"
else
  bad "搜尋「台中車站」找不到「臺中車站」（回應 $1）"
fi
# 回應時間，兩種最慢的情況（決策紀錄第 16 條）：
#   「店」：1 個字取不出 trigram，要掃全部有名稱的圖徵
#   「地標」：命中地標分類的根節點，全部地標都是候選，每筆都要查 pub view
for sq in 店 地標; do
  set -- $(search "$sq")
  if [ "$1" = 200 ] && awk "BEGIN { exit !($2 < 1.5) }"; then
    ok "搜尋「$sq」回應時間 $2 s（門檻 1.5 s）"
  else
    bad "搜尋「$sq」回應 $1、$2 s（門檻 1.5 s；後端逾時 3 s）——請看執行計畫"
  fi
done
c=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/search?q=")
[ "$c" = 400 ] && ok "搜尋空字串回 400" || bad "搜尋空字串回應 $c（應為 400）"
# 限速：同時送 40 次（每秒 5 次、可瞬間多 20 次）應有被擋的。放在搜尋檢查的最後，不影響前面幾項。
# 要同時送：一個接一個送時，每次 0.135 s（0042 之後的「zz」）就讓 40 次拉長到 5.4 s，期間補回 27 次額度，永遠不會 429（2026-10-18）
n429=$(for i in $(seq 1 40); do curl -s -o /dev/null -w '%{http_code}\n' "$BASE/api/search?q=zz" & done; wait)
n429=$(printf '%s\n' "$n429" | grep -c '^429$')
[ "$n429" -gt 0 ] && ok "搜尋限速：同時 40 次有 $n429 次回 429" || bad "搜尋限速沒有作用：同時 40 次都沒有回 429"

# 申請帳號、邀請連結（0124，決策紀錄第 45 條）：開關查得到；不存在的邀請 404；POST 有限速（每分鐘 3 次、可瞬間多 5 次）。
# 都不會建出資料（假權杖查不到東西）；限速會讓這台機器一分鐘內不能申請
c=$(curl -s -o /tmp/body -w '%{http_code}' "$BASE/api/auth/signup")
if [ "$c" = 200 ] && grep -q '"open":' /tmp/body; then ok "公開申請的開關查得到（$(cat /tmp/body)）"; else bad "GET /api/auth/signup 回應 $c（應為 200 並帶 open）"; fi
FAKE_TOKEN=$(printf 'a%.0s' $(seq 1 43))
c=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d "{\"token\":\"$FAKE_TOKEN\"}" "$BASE/api/auth/invite/check")
[ "$c" = 404 ] && ok "不存在的邀請連結回 404" || bad "不存在的邀請連結回應 $c（應為 404）"
n429=$(for i in $(seq 1 10); do curl -s -o /dev/null -w '%{http_code}\n' -H 'Content-Type: application/json' -d "{\"token\":\"$FAKE_TOKEN\"}" "$BASE/api/auth/invite/check" & done; wait)
n429=$(printf '%s\n' "$n429" | grep -c '^429$')
[ "$n429" -gt 0 ] && ok "邀請連結限速：同時 10 次有 $n429 次回 429" || bad "邀請連結限速沒有作用：同時 10 次都沒有回 429"

# 系統寄信（0125，決策紀錄第 46 條）：設定了沒有（/api/health 的 mail）；假的確認連結 404；忘記密碼有限速。
# 忘記密碼用不存在的帳號：不建連結、不寄信（回應一律 202）。不寄任何信
c=$(curl -s -o /tmp/body -w '%{http_code}' "$BASE/api/health")
if grep -q '"mail":{"enabled":true' /tmp/body; then ok "系統寄信已設定"
elif grep -q '"mail":{"enabled":false' /tmp/body; then skip "系統寄信沒設定：.env 的 SMTP_USER、SMTP_PASSWORD（申請帳號、忘記密碼不能用）"
else bad "/api/health 沒有 mail（回應 $c）"; fi
# 訪客也讀得到 /api/health：不可以有 email 地址（寄件帳號、錯誤原文裡的收件人）
if [ "$c" != 200 ]; then skip "/api/health 有沒有 email 地址：回應 $c"
elif grep -q '@' /tmp/body; then bad "/api/health 看得到 email 地址（訪客也讀得到）"
else ok "/api/health 沒有 email 地址"; fi
sleep 21   # 等上面邀請連結的限速額度回來一點（同一個 zone，每 20 秒 1 次）
c=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d "{\"token\":\"$FAKE_TOKEN\"}" "$BASE/api/auth/email/verify")
case "$c" in 404) ok "不存在的確認連結回 404" ;; 429) skip "確認連結：被限速擋下（429），沒驗到 404" ;; *) bad "不存在的確認連結回應 $c（應為 404）" ;; esac
n429=$(for i in $(seq 1 10); do curl -s -o /dev/null -w '%{http_code}\n' -H 'Content-Type: application/json' -d '{"who":"smoke-nobody-xyz"}' "$BASE/api/auth/password-reset" & done; wait)
n429=$(printf '%s\n' "$n429" | grep -c '^429$')
[ "$n429" -gt 0 ] && ok "忘記密碼限速：同時 10 次有 $n429 次回 429" || bad "忘記密碼限速沒有作用：同時 10 次都沒有回 429"

# Google 登入（0141，決策紀錄第 50 條）：有沒有設定；假的 token 不能登入；POST 有限速
c=$(curl -s -o /tmp/body -w '%{http_code}' "$BASE/api/auth/google")
if grep -q '"enabled":true' /tmp/body; then
  ok "Google 登入已設定"
  c=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"credential":"smoke"}' "$BASE/api/auth/google/login")
  [ "$c" = 401 ] && ok "假的 Google token 回 401" || bad "假的 Google token 回應 $c（應為 401）"
elif [ "$c" = 200 ]; then skip "Google 登入沒設定：.env 的 GOOGLE_CLIENT_ID"
else bad "GET /api/auth/google 回應 $c（應為 200）"; fi
n429=$(for i in $(seq 1 20); do curl -s -o /dev/null -w '%{http_code}\n' -H 'Content-Type: application/json' -d '{"credential":"smoke"}' "$BASE/api/auth/google/login" & done; wait)
n429=$(printf '%s\n' "$n429" | grep -c '^429$')
[ "$n429" -gt 0 ] && ok "Google 登入限速：同時 20 次有 $n429 次回 429" || bad "Google 登入限速沒有作用：同時 20 次都沒有回 429"

# 未登入送 WFS-T（POST）也要被擋（不論登入與否，GeoServer 一律只能讀；這裡擋在 nginx，401 或 403 都算擋下）
printf '%s' '<wfs:Transaction service="WFS" version="2.0.0" xmlns:wfs="http://www.opengis.net/wfs/2.0"/>' > /tmp/wfst0.xml
c=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: text/xml' --data-binary @/tmp/wfst0.xml "$BASE/geoserver/fgis/ows?service=WFS")
case "$c" in 401|403) ok "未登入送 WFS-T（POST）被擋（$c）" ;; *) bad "未登入送 WFS-T 回應 $c（應為 401 或 403）" ;; esac

# 未登入經 nginx 查 GeoServer 屬性要被擋（訪客只能看地圖，決策紀錄第 13 條）。不帶 cookie、不用快取（CLAUDE.md 第四節）
# 單一圖層服務（/geoserver/<工作區>/<圖層>/ows）曾經繞過登入（2026-10-09 實測，踩過的坑第四節）
for q in "/geoserver/fgis/ows?service=WFS&version=2.0.0&request=GetFeature&typeNames=fgis:landmark_point&count=1" \
         "/geoserver/fgis/landmark_point/ows?service=WFS&version=2.0.0&request=GetFeature&typeNames=fgis:landmark_point&count=1" \
         "/geoserver/ogc/features/v1/collections" "/geoserver/wms?service=WMS&request=GetCapabilities"; do
  c=$(get "$q")
  [ "$c" = 401 ] && ok "未登入擋 GeoServer：${q%%\?*}" || bad "未登入沒有擋 GeoServer：$q 回應 $c（應為 401）"
done

# 以最低權限帳號（檢視者）實測：可查屬性、進不了後台。帳號由 .env 的 SMOKE_USER／SMOKE_PASSWORD 提供（選填）
if [ -z "${SMOKE_USER:-}" ] || [ -z "${SMOKE_PASSWORD:-}" ]; then
  skip "以檢視者帳號實測（可查屬性、進不了後台）：.env 沒有 SMOKE_USER／SMOKE_PASSWORD"
elif [ "$PUBLIC_SCHEME" = https ] && [ -z "${SMOKE_BASE:-}" ]; then
  skip "以檢視者帳號實測：對外是 https，session cookie 有 Secure，內部 http 直連送不出 cookie；從外部以 SMOKE_BASE 跑"
else
  # session cookie 不交給 curl 的 cookie 機制，自己從登入回應的 Set-Cookie 取出、以 Cookie 標頭帶上：
  # 2026-10-09 實測用 -c／-b 的 cookie 檔時，登入成功（200、角色正確）但後續請求都被當成沒登入（401、導回登入頁），
  # 瀏覽器同樣的流程正常；原因待查（tools 容器的 curl 8.22，本機 curl 7.83 重現不出來）。
  printf '{"username":"%s","password":"%s"}' "$SMOKE_USER" "$SMOKE_PASSWORD" > /tmp/login.json
  c=$(curl -s -o /tmp/body -D /tmp/login-headers -w '%{http_code}' -H 'Content-Type: application/json' --data-binary @/tmp/login.json "$BASE/api/auth/login")
  rm -f /tmp/login.json
  sess=$(tr -d '\r' < /tmp/login-headers | sed -n 's/^[Ss]et-[Cc]ookie: *\(fgis_session=[^;]*\).*/\1/p' | head -n 1)
  # cookie 屬性（不含 session 值）印出來，供查 curl cookie 檔失效的原因（例如誤帶 Secure、Domain）
  attrs=$(tr -d '\r' < /tmp/login-headers | sed -n 's/^[Ss]et-[Cc]ookie: *fgis_session=[^;]*//p' | head -n 1)
  rm -f /tmp/login-headers
  [ -n "$sess" ] && echo "  （登入回應的 cookie 屬性：${attrs:-無}）"
  if [ "$c" != 200 ]; then
    bad "檢視者帳號登入失敗（回應 $c）：$(head -c 200 /tmp/body)"
  elif grep -q '"mustChangePassword":true' /tmp/body; then
    skip "以檢視者帳號實測：這個帳號還沒改過臨時密碼，先登入改密碼"
  elif grep -q '"mustSetEmail":true' /tmp/body; then
    skip "以檢視者帳號實測：這個帳號還沒填 email（0125），先用它登入一次填 email"
  elif [ -z "$sess" ]; then
    bad "檢視者登入回 200，但回應沒有 fgis_session 的 Set-Cookie"
  else
    # 0115 起看權限：最低權限＝只有 view（內建群組「檢視者」）
    grep -q '"permissions":\["view"\]' /tmp/body || bad "SMOKE_USER 不是只有檢視權限（最低權限實測要用檢視者帳號）：$(head -c 200 /tmp/body)"
    c=$(curl -s -o /tmp/body -w '%{http_code}' -H "Cookie: $sess" -H 'Cache-Control: no-cache' "$BASE/api/auth/me")
    [ "$c" = 200 ] && ok "檢視者登入後 session 有效（/api/auth/me）" || bad "檢視者登入後 /api/auth/me 回應 $c（session 沒被認得）"
    c=$(curl -s -o /tmp/body -w '%{http_code}' -H "Cookie: $sess" -H 'Cache-Control: no-cache' \
      "$BASE/geoserver/fgis/ows?service=WFS&version=2.0.0&request=GetFeature&typeNames=fgis:landmark_point&count=1&outputFormat=application/json")
    [ "$c" = 200 ] && grep -q '"features"' /tmp/body && ok "檢視者登入後可查 GeoServer 屬性" || bad "檢視者登入後查 GeoServer 回應 $c"
    # GeoServer 只能讀：檢視者送 WFS-T 寫入（Transaction 一定是 POST）要被 nginx 擋下（limit_except；決策紀錄第 17 條修訂）
    printf '%s' '<wfs:Transaction service="WFS" version="2.0.0" xmlns:wfs="http://www.opengis.net/wfs/2.0" xmlns:fes="http://www.opengis.net/fes/2.0"><wfs:Delete typeName="fgis:landmark_point"><fes:Filter><fes:ResourceId rid="landmark_point.-1"/></fes:Filter></wfs:Delete></wfs:Transaction>' > /tmp/wfst.xml
    c=$(curl -s -o /tmp/body -w '%{http_code}' -H "Cookie: $sess" -H 'Content-Type: text/xml' --data-binary @/tmp/wfst.xml "$BASE/geoserver/fgis/ows?service=WFS")
    [ "$c" = 403 ] && ok "GeoServer 只能讀：檢視者送 WFS-T（POST）回 403" || bad "檢視者送 WFS-T 回應 $c（應為 403）：$(head -c 200 /tmp/body)"
    c=$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: $sess" -H 'Cache-Control: no-cache' "$BASE$EDIT_Q")
    [ "$c" = 403 ] && ok "檢視者讀不到編輯資料（/api/edit/ 回 403）" || bad "檢視者讀編輯資料回應 $c（應為 403）"
    c=$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: $sess" -H 'Cache-Control: no-cache' "$BASE/api/admin/users")
    [ "$c" = 403 ] && ok "檢視者讀不到帳號清單（/api/admin/users 回 403）" || bad "檢視者讀帳號清單回應 $c（應為 403）"
    c=$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: $sess" -X PUT -H 'Content-Type: application/json' --data '{"value":10}' "$BASE/api/admin/settings/edit.snap_px")
    [ "$c" = 403 ] && ok "檢視者不能改系統參數（PUT /api/admin/settings 回 403）" || bad "檢視者改系統參數回應 $c（應為 403）"
    c=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "Cookie: $sess" "$BASE/admin/")
    case "$c" in
      302*forbidden=1*) ok "檢視者進不了後台（/admin/ 導回並說明權限不足）" ;;
      *) bad "檢視者進得了後台或回應不對：$c" ;;
    esac
    curl -s -o /dev/null -H "Cookie: $sess" -X POST "$BASE/api/auth/logout"
    # 登出後同一個 session 不能再用
    c=$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: $sess" -H 'Cache-Control: no-cache' "$BASE/api/auth/me")
    [ "$c" = 401 ] && ok "登出後 session 失效" || bad "登出後 session 仍可用（/api/auth/me 回應 $c）"
  fi
fi

# GeoServer（內部直連：服務本身是否正常、圖層、feature id）
c=$(gsget "/ows?service=WFS&version=2.0.0&request=GetCapabilities")
if [ "$c" = 200 ] && grep -q 'WFS_Capabilities' /tmp/body; then
  ok "GeoServer WFS GetCapabilities"
  # 三個圖層都已發布（geoserver/init.sh）
  missing=""
  for l in building landmark_point landmark_area; do
    grep -q "<Name>fgis:$l</Name>" /tmp/body || missing="$missing $l"
  done
  [ -z "$missing" ] && ok "GeoServer 已發布 building、landmark_point、landmark_area" || bad "GeoServer 缺圖層：$missing"
  # feature id 固定為 <圖層>.<id>：pub.gt_pk_metadata 沒生效時是 fid-xxxx 這種每次不同的臨時編號
  c=$(gsget "/fgis/ows?service=WFS&version=2.0.0&request=GetFeature&typeNames=fgis:landmark_point&count=1&outputFormat=application/json")
  if [ "$c" = 200 ] && grep -q '"id":"landmark_point\.[0-9][0-9]*"' /tmp/body; then
    ok "GeoServer feature id 固定（landmark_point.<id>）"
  elif [ "$c" = 200 ] && grep -q '"features":\[\]' /tmp/body; then
    skip "GeoServer feature id：landmark_point 沒有資料"
  else
    bad "GeoServer feature id 不是 landmark_point.<id>（回應 $c）：$(head -c 200 /tmp/body)"
  fi
else
  bad "GeoServer WFS GetCapabilities 回應 $c"
fi

# 尚未能驗證的項目，明列出來，避免被當成通過
# 一致性要解 MVT 圖磚，tools 容器（curl 映像）做不到，改在開發機跑 Python 腳本
skip "Martin ↔ GeoServer 一致性：在開發機執行 tools/check/martin_geoserver.py --base <對外網址>"
# 經 Cloudflare Tunnel 進來的請求（帶 CF-Connecting-IP）進不了 GeoServer 管理介面與 REST（nginx/admin-allow*.conf；決策紀錄第 28 條）
for p in /geoserver/web/ /geoserver/rest/about/version.json; do
  c=$(curl -s -o /dev/null -w '%{http_code}' -H 'Cache-Control: no-cache' -H 'CF-Connecting-IP: 203.0.113.9' "$BASE$p")
  [ "$c" = 403 ] && ok "經 Cloudflare 進來的請求進不了 $p（403）" || bad "經 Cloudflare 進來的請求打 $p 回應 $c（應為 403；外部能進 GeoServer 管理介面）"
done
skip "外部無法進入 /geoserver/web、/geoserver/rest（路由器轉埠、No-IP 等非 Cloudflare 的路）：要從內網以外的機器測"

echo
echo "通過 $PASS／失敗 $FAIL／無法驗證 $SKIP"
[ "$FAIL" -eq 0 ]
