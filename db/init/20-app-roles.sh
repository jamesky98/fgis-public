#!/bin/sh
# PostGIS 容器第一次初始化（資料 volume 為空）時自動執行，建立服務專用的登入角色。
# 之後改 .env 裡的密碼由 deploy/scripts/deploy.sh 每次部署同步（第 5a 步；GeoServer 資料儲存的密碼由 geoserver/init.sh 同步）。
# schema 與權限不放這裡，放 db/migrations（版本控制、可重複執行）。
set -e

psql -v ON_ERROR_STOP=1 -X -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
  -v gs_pw="$GEOSERVER_DB_PASSWORD" \
  -v martin_pw="$MARTIN_DB_PASSWORD" <<'SQL'
CREATE ROLE geoserver_rw LOGIN PASSWORD :'gs_pw';
CREATE ROLE martin_ro    LOGIN PASSWORD :'martin_pw';
SQL
