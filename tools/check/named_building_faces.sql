-- 22-1b 開工前：有名稱、建物面又是某個地標的範圍的建物（唯讀；2026-10-28；決策紀錄第 22 條 2026-10-27 補充第 3 點）
-- 不改任何資料：只建暫存表（唯讀交易不能建暫存表，所以用一般交易），最後 ROLLBACK；遇錯即停。
--
-- NAS 上執行（在部署目錄的 deploy/ 下）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/named_building_faces.sql

\set ON_ERROR_STOP on
BEGIN;

-- 建物（主分類是建物、有名稱）× 以同一個建物面為範圍（footprint）的地標（主分類是地標；不限狀態）
CREATE TEMP TABLE t_pair AS
SELECT b.id AS bid, b.name AS bname, b.status AS bstatus, fg.geom_id,
       l.id AS lid, l.name AS lname, l.status AS lstatus, lp.type_code AS ltype,
       EXISTS (SELECT 1 FROM core.v_visible_feature v WHERE v.id = l.id) AS l_visible,
       replace(btrim(b.name), '台', '臺') AS bn, replace(btrim(COALESCE(l.name, '')), '台', '臺') AS ln
FROM core.feature b
JOIN core.feature_class bp ON bp.feature_id = b.id AND bp.is_primary AND (bp.type_code = 'STR.BLD' OR bp.type_code LIKE 'STR.BLD.%')
JOIN core.feature_geom fg ON fg.feature_id = b.id AND fg.role = 'footprint'
JOIN core.feature_geom og ON og.geom_id = fg.geom_id AND og.feature_id <> b.id AND og.role = 'footprint'
JOIN core.feature l ON l.id = og.feature_id
JOIN core.feature_class lp ON lp.feature_id = l.id AND lp.is_primary AND split_part(lp.type_code, '.', 1) = 'LMK'
WHERE btrim(COALESCE(b.name, '')) <> '';

\echo '== 1. 總數：有名稱的建物、其中建物面是地標範圍的（建物數、配對數）'
SELECT (SELECT count(*) FROM core.feature b JOIN core.feature_class bp ON bp.feature_id = b.id AND bp.is_primary
        AND (bp.type_code = 'STR.BLD' OR bp.type_code LIKE 'STR.BLD.%') WHERE btrim(COALESCE(b.name, '')) <> '') AS 有名稱的建物,
       count(DISTINCT bid) AS 建物面是地標範圍的, count(*) AS 配對數,
       count(DISTINCT bid) FILTER (WHERE l_visible) AS 其中地標顯示中的
FROM t_pair;

\echo '== 2. 名稱關係（每棟建物取最接近的一個地標：相同 > 包含 > 不同）'
CREATE TEMP TABLE t_best AS
SELECT DISTINCT ON (bid) bid, bname, lid, lname, ltype, l_visible, lstatus,
       CASE WHEN bn = ln THEN '相同'
            WHEN ln <> '' AND (position(ln IN bn) > 0 OR position(bn IN ln) > 0) THEN '包含'
            ELSE '不同' END AS rel
FROM t_pair
ORDER BY bid, CASE WHEN bn = ln THEN 0 WHEN ln <> '' AND (position(ln IN bn) > 0 OR position(bn IN ln) > 0) THEN 1 ELSE 2 END, l_visible DESC, lid;
SELECT rel AS 名稱關係, count(*) AS 建物數, count(*) FILTER (WHERE l_visible) AS 地標顯示中, count(*) FILTER (WHERE NOT l_visible) AS 地標不顯示
FROM t_best GROUP BY rel ORDER BY 1;

\echo '== 3. 地標的分類（前 15）× 名稱關係'
SELECT t.name_zh AS 地標分類, count(*) FILTER (WHERE rel = '相同') AS 相同, count(*) FILTER (WHERE rel = '包含') AS 包含,
       count(*) FILTER (WHERE rel = '不同') AS 不同, count(*) AS 合計
FROM t_best JOIN core.feature_type t ON t.code = ltype
GROUP BY t.name_zh ORDER BY count(*) DESC LIMIT 15;

\echo '== 4. 抽樣：包含（20 筆）'
SELECT bid, bname AS 建物名稱, lid, lname AS 地標名稱, ltype, l_visible AS 顯示中 FROM t_best WHERE rel = '包含' ORDER BY bid LIMIT 20;
\echo '== 5. 抽樣：不同（30 筆）'
SELECT bid, bname AS 建物名稱, lid, lname AS 地標名稱, ltype, l_visible AS 顯示中 FROM t_best WHERE rel = '不同' ORDER BY bid LIMIT 30;
\echo '== 6. 一棟建物被兩個以上地標當範圍的'
SELECT count(*) AS 建物數 FROM (SELECT bid FROM t_pair GROUP BY bid HAVING count(DISTINCT lid) > 1) x;
\echo '== 7. 地標沒有名稱的（建物名稱可能就是地標的名稱）'
SELECT count(*) FROM t_best WHERE lname IS NULL OR btrim(lname) = '';
\echo '== 8. 建物另有別名、簡稱的（清空名稱前要決定別名怎麼辦）'
SELECT n.name_type, count(DISTINCT n.feature_id) FROM core.feature_name n JOIN t_best b ON b.bid = n.feature_id
WHERE n.valid_to IS NULL GROUP BY 1;

ROLLBACK;
