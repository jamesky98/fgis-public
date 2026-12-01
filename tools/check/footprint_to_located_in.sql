-- 拿掉「範圍」開工前的筆數（唯讀；2026-10-28；決策紀錄第 27 條）
-- 不改任何資料：只建暫存表（唯讀交易不能建暫存表，所以用一般交易），最後 ROLLBACK；遇錯即停。
--
-- NAS 上執行（在部署目錄的 deploy/ 下）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/footprint_to_located_in.sql

\set ON_ERROR_STOP on
BEGIN;

-- 地標（主分類是地標）的 footprint 連結，以及那個面是不是某棟建物的建物面
CREATE TEMP TABLE t_fp AS
SELECT l.id AS lid, l.name AS lname, l.status AS lstatus, lp.type_code AS ltype, fg.geom_id, fg.type_code AS geom_type,
       fg.min_zoom, fg.max_zoom,
       EXISTS (SELECT 1 FROM core.v_visible_feature v WHERE v.id = l.id) AS l_visible,
       EXISTS (SELECT 1 FROM core.feature_geom a WHERE a.feature_id = l.id AND a.role = 'anchor') AS has_anchor,
       (SELECT b.id FROM core.feature_geom bg
        JOIN core.feature_class bp ON bp.feature_id = bg.feature_id AND bp.is_primary AND (bp.type_code = 'STR.BLD' OR bp.type_code LIKE 'STR.BLD.%')
        JOIN core.feature b ON b.id = bg.feature_id
        WHERE bg.geom_id = fg.geom_id AND bg.role = 'footprint' AND bg.feature_id <> l.id
        ORDER BY b.id LIMIT 1) AS bid
FROM core.feature l
JOIN core.feature_class lp ON lp.feature_id = l.id AND lp.is_primary AND split_part(lp.type_code, '.', 1) = 'LMK'
JOIN core.feature_geom fg ON fg.feature_id = l.id AND fg.role = 'footprint';

\echo '== 1. footprint 連結：總數、地標數、顯示中、有沒有主點、面是不是建物的'
SELECT count(*) AS 連結, count(DISTINCT lid) AS 地標,
       count(DISTINCT lid) FILTER (WHERE l_visible) AS 顯示中的地標,
       count(DISTINCT lid) FILTER (WHERE NOT has_anchor) AS 沒有主點的地標,
       count(*) FILTER (WHERE bid IS NULL) AS 面不是建物的,
       count(*) FILTER (WHERE geom_type IS NOT NULL) AS 連結有指定分類,
       count(*) FILTER (WHERE min_zoom IS NOT NULL OR max_zoom IS NOT NULL) AS 連結有自己的比例尺
FROM t_fp;

\echo '== 2. 地標的狀態'
SELECT lstatus, count(DISTINCT lid) FROM t_fp GROUP BY 1 ORDER BY 2 DESC;

\echo '== 3. 地標的分類（前 20）：連結數、沒有主點的'
SELECT t.name_zh, x.ltype, count(*) AS 連結, count(DISTINCT x.lid) FILTER (WHERE NOT x.has_anchor) AS 沒有主點
FROM t_fp x JOIN core.feature_type t ON t.code = x.ltype
GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 20;

\echo '== 4. 一個地標有兩個以上 footprint'
SELECT lid, lname, count(*) FROM t_fp GROUP BY 1, 2 HAVING count(*) > 1 ORDER BY 3 DESC LIMIT 10;

\echo '== 5. 面不是建物的 footprint（地標自己的形狀？）：抽樣'
SELECT lid, lname, ltype, geom_id, has_anchor FROM t_fp WHERE bid IS NULL ORDER BY lid LIMIT 15;

\echo '== 6. 已經有坐落於同一棟的（轉換時不重建）、坐落於別棟的（同時有範圍與坐落於，要看）'
SELECT count(*) FILTER (WHERE EXISTS (SELECT 1 FROM core.feature_relation r WHERE r.from_feature = x.lid AND r.to_feature = x.bid
                                       AND r.rel_type = 'located_in' AND r.valid_to IS NULL)) AS 已坐落於同一棟,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM core.feature_relation r WHERE r.from_feature = x.lid AND r.to_feature <> x.bid
                                       AND r.rel_type = 'located_in' AND r.valid_to IS NULL)) AS 坐落於別棟
FROM t_fp x WHERE x.bid IS NOT NULL;

\echo '== 7. 轉換後的同名重複：建物名稱與（將）坐落於它的地標名稱相同（台／臺視為相同）'
SELECT count(DISTINCT b.id) AS 建物數
FROM core.feature b
JOIN core.feature_class bp ON bp.feature_id = b.id AND bp.is_primary AND (bp.type_code = 'STR.BLD' OR bp.type_code LIKE 'STR.BLD.%')
JOIN (SELECT bid, lid FROM t_fp WHERE bid IS NOT NULL
      UNION SELECT r.to_feature, r.from_feature FROM core.feature_relation r WHERE r.rel_type = 'located_in' AND r.valid_to IS NULL) x ON x.bid = b.id
JOIN core.feature l ON l.id = x.lid
WHERE btrim(COALESCE(b.name, '')) <> '' AND replace(btrim(b.name), '台', '臺') = replace(btrim(COALESCE(l.name, '')), '台', '臺');

\echo '== 8. 精選地標裡以範圍定位、沒有主點的（轉換後要有主點才會留在地圖上）'
SELECT fl.feature_id, f.name FROM core.featured_landmark fl JOIN core.feature f ON f.id = fl.feature_id
WHERE fl.feature_id IN (SELECT lid FROM t_fp WHERE NOT has_anchor) ORDER BY 1;

\echo '== 9. 分類的預設連結方式是 footprint 的（編輯頁新增地標時的預設）'
SELECT count(*) AS 分類數, string_agg(code, '、' ORDER BY code) FILTER (WHERE parent_code IS NULL OR parent_code = 'LMK') AS 上層
FROM core.feature_type WHERE default_link = 'footprint';

\echo '== 10. 現在的坐落於'
SELECT count(*) AS 坐落於 FROM core.feature_relation WHERE rel_type = 'located_in' AND valid_to IS NULL;

ROLLBACK;
