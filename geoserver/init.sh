#!/bin/sh
# GeoServer 初始化（REST API），由 deploy.sh 在 tools 容器裡執行。可重複執行。
# 原則：先查現況，已存在的一律保留不覆寫，只補缺的。
# 圖層也一律在這裡（或同資料夾的腳本）用 REST 建，不要在管理介面手動點。
set -eu

GS="${GEOSERVER_REST_URL:-http://geoserver:8080/geoserver/rest}"
WS="${GEOSERVER_WORKSPACE:-fgis}"
STORE="postgis"

# 帳密寫進暫存的 curl 設定檔，不出現在指令列。
# 不可以用 `-K -` 從 stdin 讀：stdin 要留給 `--data-binary @-` 送 JSON，
# 兩者共用時 JSON 被蓋掉、POST 送出空內容（實測：建資料儲存時靜靜失敗）。
CURL_CFG="$(mktemp)"
trap 'rm -f "$CURL_CFG" /tmp/gs_resp' EXIT
chmod 600 "$CURL_CFG"
printf 'user = "%s:%s"\n' "$GEOSERVER_ADMIN_USER" "$GEOSERVER_ADMIN_PASSWORD" > "$CURL_CFG"

curl_gs() { curl -sS -K "$CURL_CFG" "$@"; }
status() { curl_gs -o /dev/null -w '%{http_code}' "$1"; }

# 從 stdin 讀 JSON 並 POST；非 2xx 時印出狀態碼與回應內容再中止，不要靜靜失敗
post_json() {
  code=$(curl_gs -o /tmp/gs_resp -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data-binary @- "$1")
  case "$code" in
    2??) ;;
    *) echo "[失敗] POST $1 回應 $code：$(head -c 500 /tmp/gs_resp)" >&2; exit 1 ;;
  esac
}

# 確認帳密正確
c=$(status "$GS/about/version.json")
[ "$c" = 200 ] || { echo "[失敗] GeoServer REST 無法登入（回應 $c），檢查 .env 的管理者帳密" >&2; exit 1; }

# 工作區
c=$(status "$GS/workspaces/$WS.json")
case "$c" in
  200) echo "[保留] 工作區 $WS" ;;
  404)
    printf '{"workspace":{"name":"%s"}}' "$WS" | post_json "$GS/workspaces"
    echo "[新增] 工作區 $WS" ;;
  *) echo "[失敗] 查詢工作區回應 $c" >&2; exit 1 ;;
esac

# PostGIS 資料儲存（只讀 pub schema，以 geoserver_rw 連線）
c=$(status "$GS/workspaces/$WS/datastores/$STORE.json")
case "$c" in
  200)
    # 既有連線參數保留，只同步密碼（.env 改了 GEOSERVER_DB_PASSWORD，deploy.sh 會改資料庫角色的密碼；這裡不跟著換，GeoServer 就連不上）。
    # 讀出現在的設定、只換 passwd 那一欄再 PUT 回去；GeoServer 存的是加密後的值，比不出有沒有變，所以每次都設
    case "$GEOSERVER_DB_PASSWORD" in
      *[!0-9A-Za-z]*) echo "[失敗] GEOSERVER_DB_PASSWORD 只能用英數字（env.example 建議 hex）" >&2; exit 1 ;;
    esac
    curl_gs -o /tmp/gs_ds "$GS/workspaces/$WS/datastores/$STORE.json"
    sed 's/"@key":"passwd","\$":"[^"]*"/"@key":"passwd","$":"'"$GEOSERVER_DB_PASSWORD"'"/' /tmp/gs_ds > /tmp/gs_ds2
    if grep -q "\"@key\":\"passwd\",\"\\$\":\"$GEOSERVER_DB_PASSWORD\"" /tmp/gs_ds2; then
      code=$(curl_gs -o /tmp/gs_resp -w '%{http_code}' -X PUT -H 'Content-Type: application/json' --data-binary @/tmp/gs_ds2 "$GS/workspaces/$WS/datastores/$STORE.json")
      case "$code" in
        2??) echo "[保留] 資料儲存 $WS:$STORE（既有連線參數不覆寫；密碼依 .env 同步）" ;;
        *) echo "[失敗] PUT 資料儲存回應 $code：$(head -c 500 /tmp/gs_resp)" >&2; exit 1 ;;
      esac
    else
      echo "[警告] 資料儲存 $WS:$STORE 的設定裡找不到密碼欄位，沒有同步密碼；改過 .env 的 GEOSERVER_DB_PASSWORD 時 GeoServer 會連不上資料庫" >&2
    fi
    rm -f /tmp/gs_ds /tmp/gs_ds2 ;;
  404)
    cat <<JSON | post_json "$GS/workspaces/$WS/datastores"
{"dataStore": {
  "name": "$STORE",
  "connectionParameters": {"entry": [
    {"@key": "dbtype",   "\$": "postgis"},
    {"@key": "host",     "\$": "postgis"},
    {"@key": "port",     "\$": "5432"},
    {"@key": "database", "\$": "$POSTGRES_DB"},
    {"@key": "schema",   "\$": "pub"},
    {"@key": "user",     "\$": "geoserver_rw"},
    {"@key": "passwd",   "\$": "$GEOSERVER_DB_PASSWORD"},
    {"@key": "Expose primary keys", "\$": "true"}
  ]}
}}
JSON
    echo "[新增] 資料儲存 $WS:$STORE" ;;
  *) echo "[失敗] 查詢資料儲存回應 $c" >&2; exit 1 ;;
esac

# 圖層：pub 的 view（查 → 不存在才建；已存在的不覆寫）
# - 主鍵靠 pub.gt_pk_metadata（0005），feature id 才固定；新增 view 時兩邊都要補
# - 範圍固定寫全世界（0133；與 Martin 圖磚來源的說明相同），不讓 GeoServer 掃整個 view 計算
# - 坐標系統是 EPSG:4326（資料庫存經緯度，0131）。已有的圖層是舊的 3826 時改過來（set_layer_srs）：幾何是度、圖層卻宣告 3826，
#   GeoServer 照 3826 轉出去，查得到但位置全跑到赤道附近，不報錯
# - numDecimals：GeoServer 預設 8 位小數（經緯度約 1 mm），設 9 位（0.1 mm，與後端相同）
# - maxFeatures：單次查詢上限，避免一個 GetFeature 把 30 萬棟建物整包吐出來；以 id 或範圍查詢不受影響
# - 只讀：geoserver_rw 對 pub 只有 SELECT，這些圖層不能經 WFS-T 寫入；編輯走之後的 edit schema（決策第 9 條）
CRS_PART='"srs": "EPSG:4326", "nativeCRS": "EPSG:4326", "projectionPolicy": "FORCE_DECLARED", "numDecimals": 9,
  "nativeBoundingBox": {"minx": -180, "maxx": 180, "miny": -90, "maxy": 90, "crs": "EPSG:4326"},
  "latLonBoundingBox": {"minx": -180, "maxx": 180, "miny": -90, "maxy": 90, "crs": "EPSG:4326"}'

# 已有的圖層：坐標系統不是 4326、或範圍還是舊的臺灣範圍（0133）就只改坐標系統、範圍、小數位數（其他設定保留），再讀回來確認真的改了
layer_json() { curl_gs "$1" | tr -d '\n '; }
# 參數＝圖層的 JSON（去掉空白）。坐標系統只看範圍之前的那一段（舊的 3826 圖層 nativeCRS 是整段 WKT），範圍兩個都要是全世界
layer_ok() {
  case "${1%%\"nativeBoundingBox\"*}" in *TWD97*|*3826*) return 1 ;; *'"srs":"EPSG:4326"'*) ;; *) return 1 ;; esac
  case "$1" in *'"nativeBoundingBox":{"minx":-180'*'"latLonBoundingBox":{"minx":-180'*) return 0 ;; *) return 1 ;; esac
}
set_layer_srs() {
  url="$GS/workspaces/$WS/datastores/$STORE/featuretypes/$1.json"
  if layer_ok "$(layer_json "$url")"; then echo "[保留] 圖層 $WS:$1"; return; fi
  code=$(printf '{"featureType": {"name": "%s", %s}}' "$1" "$CRS_PART" \
    | curl_gs -o /tmp/gs_resp -w '%{http_code}' -X PUT -H 'Content-Type: application/json' --data-binary @- "$url")
  case "$code" in 2??) ;; *) echo "[失敗] PUT 圖層 $1 回應 $code：$(head -c 500 /tmp/gs_resp)" >&2; exit 1 ;; esac
  layer_ok "$(layer_json "$url")" || { echo "[失敗] 圖層 $1 的坐標系統（EPSG:4326）與範圍（全世界）沒有生效" >&2; exit 1; }
  echo "[更新] 圖層 $WS:$1 的坐標系統（EPSG:4326）與範圍（全世界）"
}

add_layer() {
  name="$1"; title="$2"; abstract="$3"
  c=$(status "$GS/workspaces/$WS/datastores/$STORE/featuretypes/$name.json")
  case "$c" in
    200) set_layer_srs "$name" ;;
    404)
      cat <<JSON | post_json "$GS/workspaces/$WS/datastores/$STORE/featuretypes"
{"featureType": {
  "name": "$name", "nativeName": "$name",
  "title": "$title", "abstract": "$abstract",
  "enabled": true, "maxFeatures": 10000,
  $CRS_PART
}}
JSON
      echo "[新增] 圖層 $WS:$name" ;;
    *) echo "[失敗] 查詢圖層 $name 回應 $c" >&2; exit 1 ;;
  esac
}

add_layer building       "建物"   "建物面；已是營業中地標範圍的面不在此圖層（由 landmark_area 顯示）"
add_layer landmark_point "地標點" "地標的代表點：有主點用主點，否則由範圍或區塊面推導；含主點分類是地標的建物（如古蹟）"
add_layer landmark_area  "地標面" "地標的範圍面（專用建物）與區塊面；主鍵為 (id, geom_id)"
# 0032：交通與水系（決策紀錄第 20 條補充）；主鍵都是 (id, geom_id)
add_layer transport_line "交通（線）" "道路中心線、鐵路、捷運；主鍵為 (id, geom_id)"
add_layer transport_area "交通（面）" "道路面等交通的面；主鍵為 (id, geom_id)"
add_layer water_line     "水系（線）" "河川、溝渠中心線；主鍵為 (id, geom_id)"
add_layer water_area     "水系（面）" "河道面、湖泊、埤塘等水域；主鍵為 (id, geom_id)"
# 0049：單線（標為形狀的中心線，決策紀錄第 23 條）；主鍵都是 (id, geom_id)
add_layer transport_single "交通（單線）" "標為形狀的中心線：鐵路、捷運、沒有路面的道路；主鍵為 (id, geom_id)"
add_layer water_single     "水系（單線）" "標為形狀的中心線：沒有水域面的溝渠、小河；主鍵為 (id, geom_id)"
# 0072：後台新增的圖層（界線、控制點、管線…；決策紀錄第 33 條）共用一個圖層，以 layer 欄位區分；點、線、面都有。
# 後台新增圖層時不用再改這裡
add_layer extra_feature    "其他圖層" "後台新增的圖層（界線、控制點、管線…）的點、線、面，layer＝圖層代碼；主鍵為 (id, geom_id)"

# 重設 GeoServer 的資源快取：圖層的欄位清單取自資料庫並快取起來，migration 改了 pub view 的欄位之後
# （例如 0009 的 landmark_point.is_featured），不重設就看不到新欄位，WFS 靜靜少一欄（一致性驗收會抓到）。
# 部署時本腳本在 migration 之後執行，所以每次都重設；只清快取，不動設定。
code=$(curl_gs -o /tmp/gs_resp -w '%{http_code}' -X POST "$GS/reset")
case "$code" in
  2??) echo "[重設] GeoServer 資源快取（讀取最新的 view 欄位）" ;;
  *) echo "[失敗] POST $GS/reset 回應 $code：$(head -c 300 /tmp/gs_resp)" >&2; exit 1 ;;
esac
