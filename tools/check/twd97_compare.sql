-- 前端 TWD97 換算與 PostGIS 是否一致（唯讀；決策紀錄第 17 條補充「聚合端點與輔助工具」的未驗項目）
--
-- 前端拿到的坐標是後端給的經緯度（GeoJSON，小數 9 位），輸入坐標、量距離時用 proj4 換成 TWD97（frontend/src/shared/map/twd97.ts）。
-- 這裡列出幾棟建物的頂點：資料庫換算的 TWD97（ST_Transform 3826）與經緯度（資料庫存的，小數 9 位，與後端給前端的相同）。
-- 再用 tools/check/twd97_compare.mjs 以前端同一套定義把經緯度換回 TWD97，比對差多少。
-- 另列最近的帳號異動紀錄：0021 後正式環境（後端直接登入、沒有 SET ROLE）「誰改的」記成什麼（不應是 none 或擁有者）。
--
-- 執行（NAS，部署目錄的 deploy/ 下）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -A -F, -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/twd97_compare.sql

\echo '== vertices'
SELECT fg.feature_id AS id, (d).path[2] AS i,
       round(ST_X(ST_Transform((d).geom, 3826))::numeric, 4) AS x, round(ST_Y(ST_Transform((d).geom, 3826))::numeric, 4) AS y,
       round(ST_X((d).geom)::numeric, 9) AS lon, round(ST_Y((d).geom)::numeric, 9) AS lat
FROM core.feature_geom fg
JOIN core.geom g ON g.id = fg.geom_id
CROSS JOIN LATERAL ST_DumpPoints(g.geom) d
WHERE fg.role = 'footprint' AND fg.feature_id IN (189071, 196001, 195563, 186119)
ORDER BY 1, 2;

\echo '== recent auth change_log'
SELECT to_char(changed_at AT TIME ZONE 'Asia/Taipei', 'MM-DD HH24:MI') AS at, table_name, op, changed_by
FROM core.change_log WHERE table_name LIKE 'auth.%' ORDER BY id DESC LIMIT 8;
