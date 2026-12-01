-- 換成面的級別的分布（唯讀；決策紀錄第 24 條、0051）：各分類有幾筆圖徵在第幾級從中心線換成面、寬度的中位數
-- NAS deploy/ 下：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/shape_zoom_stats.sql
\pset footer off
SELECT value AS "門檻（px）" FROM core.app_setting WHERE key = 'map.surface_min_px';

SELECT t.name_zh AS 分類, sz.zoom AS 換成面, count(*) AS 圖徵,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY sz.width_m)::numeric, 1) AS "寬度中位（m）"
FROM core.v_shape_zoom sz
JOIN core.feature_class c ON c.feature_id = sz.feature_id AND c.is_primary
JOIN core.feature_type t ON t.code = c.type_code
GROUP BY t.code, t.name_zh, sz.zoom
ORDER BY t.code, sz.zoom;

SELECT 'transport' AS 圖層, count(*) FILTER (WHERE overview) AS 縮小時的中心線, count(*) FILTER (WHERE NOT overview) AS 單線
FROM pub.transport_single
UNION ALL
SELECT 'water', count(*) FILTER (WHERE overview), count(*) FILTER (WHERE NOT overview) FROM pub.water_single;
