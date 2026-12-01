-- 22-1（幾何的分類）與決策紀錄第 26 條（Group、Merge、重複於）開工前的筆數（唯讀；2026-10-27）
-- 只在 0054 之前的資料庫能跑：用到的 core.v_cross_secondary、cross_main_rank 在 0054 拿掉了。
-- 不改任何資料：整段在唯讀交易裡，最後 ROLLBACK。
--
-- 執行（NAS，部署目錄的 deploy/ 下；或上傳到 /tmp 後指定路徑）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/counts_22_1_26.sql
\pset footer off
BEGIN READ ONLY;

\echo '== A1 22-1：有可跨主要分類次要分類的圖徵（core.v_cross_secondary，地圖上另畫一個點的）'
SELECT xs.type_code AS cross_type, split_part(p.type_code, '.', 1) AS main_of_primary, count(*) AS n,
       count(*) FILTER (WHERE st.has_station) AS shared_by_station,
       count(*) FILTER (WHERE an.has_anchor) AS has_anchor,
       count(*) FILTER (WHERE f.status IN (SELECT code FROM ref.feature_status WHERE is_visible)) AS visible
FROM core.v_cross_secondary xs
JOIN core.feature f ON f.id = xs.feature_id
JOIN core.feature_class p ON p.feature_id = f.id AND p.is_primary
CROSS JOIN LATERAL (SELECT EXISTS (
  SELECT 1 FROM core.feature_geom fg JOIN core.feature_geom o ON o.geom_id = fg.geom_id AND o.feature_id <> fg.feature_id AND o.role = 'footprint'
  JOIN core.feature_class c ON c.feature_id = o.feature_id AND c.is_primary
  JOIN core.type_ancestor a ON a.type_code = c.type_code AND a.ancestor = 'LMK.9960100'
  WHERE fg.feature_id = f.id AND fg.role = 'footprint') AS has_station) st
CROSS JOIN LATERAL (SELECT EXISTS (SELECT 1 FROM core.feature_geom a WHERE a.feature_id = f.id AND a.role = 'anchor') AS has_anchor) an
GROUP BY 1, 2 ORDER BY 1, 2;

\echo '== A2 22-1：逐筆（有站體車站共用的標 station）'
SELECT f.id, f.name, f.status, p.type_code AS primary_type, xs.type_code AS cross_type,
       (SELECT string_agg(COALESCE(l.name, '#' || l.id), '、')
        FROM core.feature_geom fg JOIN core.feature_geom o ON o.geom_id = fg.geom_id AND o.feature_id <> fg.feature_id AND o.role = 'footprint'
        JOIN core.feature l ON l.id = o.feature_id
        WHERE fg.feature_id = f.id AND fg.role = 'footprint') AS footprint_shared_with
FROM core.v_cross_secondary xs
JOIN core.feature f ON f.id = xs.feature_id
JOIN core.feature_class p ON p.feature_id = f.id AND p.is_primary
ORDER BY xs.type_code, f.id;

\echo '== A3 22-1：次要分類與主分類不同主要分類的（依現行規則只能是 cross_main_rank 的三個）'
SELECT s.type_code, split_part(p.type_code, '.', 1) AS main_of_primary, count(*) AS n
FROM core.feature_class s
JOIN core.feature_class p ON p.feature_id = s.feature_id AND p.is_primary
WHERE NOT s.is_primary AND split_part(s.type_code, '.', 1) <> split_part(p.type_code, '.', 1)
GROUP BY 1, 2 ORDER BY 1, 2;

\echo '== A4 22-1：各主要分類的幾何角色（圖徵依主分類的主要分類）'
SELECT split_part(p.type_code, '.', 1) AS main, fg.role, count(*) AS n, count(DISTINCT fg.feature_id) AS features
FROM core.feature_geom fg JOIN core.feature_class p ON p.feature_id = fg.feature_id AND p.is_primary
GROUP BY 1, 2 ORDER BY 1, 2;

\echo '== A5 22-1：建物的細類分布（棚架並排前）'
SELECT p.type_code, count(*) AS n FROM core.feature_class p
JOIN core.type_ancestor a ON a.type_code = p.type_code AND a.ancestor = 'STR.BLD'
WHERE p.is_primary GROUP BY 1 ORDER BY 1;

\echo '== A6 22-1b：有名稱的建物（之後「名稱只標在主點、補主點」）'
SELECT count(*) AS named_buildings,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM core.feature_geom a WHERE a.feature_id = f.id AND a.role = 'anchor')) AS with_anchor
FROM core.feature f JOIN core.feature_class p ON p.feature_id = f.id AND p.is_primary
JOIN core.type_ancestor a ON a.type_code = p.type_code AND a.ancestor = 'STR.BLD'
WHERE NULLIF(btrim(f.name), '') IS NOT NULL;

\echo '== B1 第 26 條：圖徵之間的關係（有效中／已結束）'
SELECT rel_type, count(*) FILTER (WHERE valid_to IS NULL) AS active, count(*) FILTER (WHERE valid_to IS NOT NULL) AS ended
FROM core.feature_relation GROUP BY 1 ORDER BY 1;

\echo '== B2 第 26 條：主分類是設施分區的圖徵（主分類要改回次要分類）'
SELECT count(*) AS part_features,
       count(*) FILTER (WHERE ns = 0) AS no_secondary,
       count(*) FILTER (WHERE ns = 1) AS one_secondary,
       count(*) FILTER (WHERE ns > 1) AS several_secondary,
       count(*) FILTER (WHERE has_part_of) AS with_part_of
FROM (SELECT f.id,
             (SELECT count(*) FROM core.feature_class s WHERE s.feature_id = f.id AND NOT s.is_primary) AS ns,
             EXISTS (SELECT 1 FROM core.feature_relation r WHERE r.from_feature = f.id AND r.rel_type = 'part_of' AND r.valid_to IS NULL) AS has_part_of
      FROM core.feature f JOIN core.feature_class p ON p.feature_id = f.id AND p.is_primary AND p.type_code = 'LMK.PART') x;

\echo '== B3 第 26 條：設施分區逐筆（次要分類）'
SELECT f.id, f.name, f.status,
       (SELECT string_agg(s.type_code, '、' ORDER BY s.type_code) FROM core.feature_class s WHERE s.feature_id = f.id AND NOT s.is_primary) AS secondary,
       (SELECT string_agg(COALESCE(t.name, '#' || t.id), '、') FROM core.feature_relation r JOIN core.feature t ON t.id = r.to_feature
        WHERE r.from_feature = f.id AND r.rel_type = 'part_of' AND r.valid_to IS NULL) AS part_of
FROM core.feature f JOIN core.feature_class p ON p.feature_id = f.id AND p.is_primary AND p.type_code = 'LMK.PART'
ORDER BY f.id LIMIT 200;

\echo '== B4 第 26 條：合併紀錄（依保留者的主要分類；已解除的另計）'
SELECT split_part(p.type_code, '.', 1) AS main_of_keep, count(*) FILTER (WHERE m.undone_at IS NULL) AS active,
       count(*) FILTER (WHERE m.undone_at IS NOT NULL) AS undone,
       count(*) FILTER (WHERE m.undone_at IS NULL AND cardinality(m.moved_geom_ids) > 0) AS active_moved_geoms
FROM core.merge_record m JOIN core.feature_class p ON p.feature_id = m.keep_id AND p.is_primary
GROUP BY 1 ORDER BY 1;

\echo '== B5 第 26 條：合併紀錄逐筆（未解除的）'
SELECT m.id, m.keep_id, k.name AS keep_name, m.drop_id, d.name AS drop_name, d.status AS drop_status,
       cardinality(m.moved_geom_ids) AS moved_geoms, m.merged_at::date, m.merged_by
FROM core.merge_record m JOIN core.feature k ON k.id = m.keep_id JOIN core.feature d ON d.id = m.drop_id
WHERE m.undone_at IS NULL ORDER BY m.id LIMIT 200;

\echo '== B6 第 26 條：狀態為「已合併」的圖徵'
SELECT split_part(p.type_code, '.', 1) AS main, count(*) AS n
FROM core.feature f JOIN core.feature_class p ON p.feature_id = f.id AND p.is_primary
WHERE f.status = 'merged' GROUP BY 1 ORDER BY 1;

\echo '== B7 第 26 條：同一筆圖徵、同一種角色有兩個以上形狀的（要合成一個 Multi）'
SELECT split_part(p.type_code, '.', 1) AS main, fg.role, count(*) AS features, sum(n) AS shapes, max(n) AS max_shapes
FROM (SELECT feature_id, role, count(*) AS n FROM core.feature_geom GROUP BY 1, 2 HAVING count(*) > 1) fg
JOIN core.feature_class p ON p.feature_id = fg.feature_id AND p.is_primary
GROUP BY 1, 2 ORDER BY 1, 2;

\echo '== B8 第 26 條：同角色多形狀的前 30 筆（水系以外的也列）'
SELECT fg.feature_id, f.name, p.type_code, fg.role, fg.n
FROM (SELECT feature_id, role, count(*) AS n FROM core.feature_geom GROUP BY 1, 2 HAVING count(*) > 1) fg
JOIN core.feature f ON f.id = fg.feature_id
JOIN core.feature_class p ON p.feature_id = fg.feature_id AND p.is_primary
ORDER BY fg.n DESC, fg.feature_id LIMIT 30;

\echo '== B9 第 26 條：路線成員（路線分類、路線數、成員列數）'
SELECT p.type_code AS route_type, count(DISTINCT rm.route_id) AS routes, count(*) AS member_rows,
       count(*) FILTER (WHERE rm.valid_to IS NULL) AS active_rows
FROM core.route_member rm JOIN core.feature_class p ON p.feature_id = rm.route_id AND p.is_primary
GROUP BY 1 ORDER BY 1;

ROLLBACK;
