-- 依密度決定出現級（0093）：匯出資料庫的輸入與兩種算法的結果，給 tools/analysis/density_sim.py verify 逐筆比對；
-- 順便量整批計算與圖磚的時間（關閉 vs 格子配額）。唯讀：整個在一個交易內，最後 ROLLBACK（重算寫進的結果也一起退回）。
--
-- NAS（deploy/ 下）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/density_export.sql
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml cp postgis:/tmp/density_export.csv /tmp/density_export.csv
-- 還沒套用 0093 時，在前面接上 migration（同一個交易）：{ echo 'BEGIN;'; cat 0093_density_zoom.sql; cat density_export.sql; } | …
-- Windows：.venv\Scripts\python tools\analysis\density_sim.py verify --csv <下載的 CSV>
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL fgis.source = 'test:density_export';

SELECT core.density_params() AS "參數";

\timing on
CREATE TEMP TABLE x_in AS SELECT * FROM core.density_inputs(NULL);
CREATE TEMP TABLE x_g AS SELECT * FROM core.density_compute(1, core.density_params(), NULL);
CREATE TEMP TABLE x_d AS SELECT * FROM core.density_compute(2, core.density_params(), NULL);
\timing off

SELECT count(*) AS "地標點", count(*) FILTER (WHERE early IS NULL) AS "固定的" FROM x_in;
SELECT z AS "級", count(*) FILTER (WHERE g.min_zoom = z) AS "格子：圖示", count(*) FILTER (WHERE g.label_min_zoom = z) AS "格子：名稱",
       count(*) FILTER (WHERE d.min_zoom = z) AS "距離：圖示", count(*) FILTER (WHERE d.label_min_zoom = z) AS "距離：名稱"
FROM generate_series(11, 17) z CROSS JOIN x_g g JOIN x_d d USING (feature_id)
GROUP BY z ORDER BY z;

\o /tmp/density_export.csv
COPY (
  SELECT i.id, i.x, i.y, i.label, i.chars, i.width, i.fixed_icon, i.fixed_label, i.early, i.late, i.label_late, i.sort_key,
         g.min_zoom AS g_icon, g.label_min_zoom AS g_label, d.min_zoom AS d_icon, d.label_min_zoom AS d_label
  FROM x_in i LEFT JOIN x_g g ON g.feature_id = i.id LEFT JOIN x_d d ON d.feature_id = i.id
  ORDER BY i.id
) TO STDOUT WITH (FORMAT csv, HEADER);
\o

-- 整批重算（寫入結果表，最後退回）
\timing on
SELECT core.density_recompute('test', NULL, 1) AS "整批重算（格子配額）";
\timing off

-- 圖磚時間：臺中車站一帶（14/13684/7059）與低密度（14/13681/7059）中心所在的 z11～z16 圖磚，關閉 vs 格子配額，各跑 2 次取第 2 次
DO $$
DECLARE w record; z int; tx int; ty int; t0 timestamptz; ms_off numeric; ms_on numeric; n_off int; n_on int; b bytea; k int;
BEGIN
  RAISE NOTICE '範圍 z 圖磚 | 關閉 ms（位元組） | 格子 ms（位元組）';
  FOR w IN SELECT * FROM (VALUES ('市中心', 13684.5, 7059.5), ('低密度', 13681.5, 7059.5)) v(nm, cx, cy) LOOP
    FOR z IN 11..16 LOOP
      tx := floor(w.cx * power(2, z - 14));
      ty := floor(w.cy * power(2, z - 14));
      UPDATE core.app_setting SET value = 0 WHERE key = 'map.density_algo';
      FOR k IN 1..2 LOOP t0 := clock_timestamp(); b := pub.tile_landmark_point(z, tx, ty); END LOOP;
      ms_off := round(extract(epoch FROM clock_timestamp() - t0)::numeric * 1000, 1); n_off := COALESCE(length(b), 0);
      UPDATE core.app_setting SET value = 1 WHERE key = 'map.density_algo';
      FOR k IN 1..2 LOOP t0 := clock_timestamp(); b := pub.tile_landmark_point(z, tx, ty); END LOOP;
      ms_on := round(extract(epoch FROM clock_timestamp() - t0)::numeric * 1000, 1); n_on := COALESCE(length(b), 0);
      RAISE NOTICE '% z% %/% | % (%) | % (%)', w.nm, z, tx, ty, ms_off, n_off, ms_on, n_on;
    END LOOP;
  END LOOP;
  UPDATE core.app_setting SET value = 0 WHERE key = 'map.density_algo';
END $$;

ROLLBACK;
