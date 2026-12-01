-- 5b（決策紀錄第 26 條：Group、重複於、停用設施分區與路線成員、同角色存成一個 Multi）開工前的筆數（唯讀；2026-10-28）
-- 第 26 條 2026-10-27 補充的筆數是 0054、0055 之前查的（counts_22_1_26.sql，0054 之後不能跑），0055 改過範圍連結，重查一次。
-- 不改任何資料：整段在唯讀交易裡，最後 ROLLBACK。
--
-- 執行（NAS，部署目錄的 deploy/ 下）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/counts_5b.sql
\pset footer off
BEGIN READ ONLY;

\echo '== C1 關係類型（ref.relation_type）'
SELECT * FROM ref.relation_type ORDER BY 1;

\echo '== C2 圖徵之間的關係（有效中／已結束）'
SELECT rel_type, count(*) FILTER (WHERE valid_to IS NULL) AS active, count(*) FILTER (WHERE valid_to IS NOT NULL) AS ended
FROM core.feature_relation GROUP BY 1 ORDER BY 1;

\echo '== C3 坐落於、範圍以外的關係逐筆（part_of、merged_into、split_from、successor_of…）'
SELECT r.rel_type, r.from_feature, f.name AS from_name, f.status AS from_status, r.to_feature, t.name AS to_name, t.status AS to_status,
       r.valid_from::date, r.valid_to::date
FROM core.feature_relation r JOIN core.feature f ON f.id = r.from_feature JOIN core.feature t ON t.id = r.to_feature
WHERE r.rel_type NOT IN ('located_in', 'footprint')
ORDER BY r.rel_type, r.from_feature LIMIT 100;

\echo '== C4 主分類是設施分區（LMK.PART）的圖徵：次要分類、part_of、幾何角色'
SELECT f.id, f.name, f.status,
       (SELECT string_agg(s.type_code, '、' ORDER BY s.type_code) FROM core.feature_class s WHERE s.feature_id = f.id AND NOT s.is_primary) AS secondary,
       (SELECT string_agg(COALESCE(t.name, '#' || t.id), '、') FROM core.feature_relation r JOIN core.feature t ON t.id = r.to_feature
        WHERE r.from_feature = f.id AND r.rel_type = 'part_of' AND r.valid_to IS NULL) AS part_of,
       (SELECT string_agg(g.role || '#' || g.geom_id, '、' ORDER BY g.geom_id) FROM core.feature_geom g WHERE g.feature_id = f.id) AS geoms,
       (SELECT string_agg(r.rel_type || '→' || COALESCE(t.name, '#' || t.id), '、') FROM core.feature_relation r JOIN core.feature t ON t.id = r.to_feature
        WHERE r.from_feature = f.id AND r.rel_type <> 'part_of' AND r.valid_to IS NULL) AS other_rel
FROM core.feature f JOIN core.feature_class p ON p.feature_id = f.id AND p.is_primary AND p.type_code = 'LMK.PART'
ORDER BY f.id;

\echo '== C5 用到設施分區的其他地方：次要分類是 LMK.PART、細類、顯示設定'
SELECT 'secondary' AS what, count(*) AS n FROM core.feature_class WHERE type_code = 'LMK.PART' AND NOT is_primary
UNION ALL SELECT 'subtypes', count(*) FROM core.type_ancestor WHERE ancestor = 'LMK.PART' AND type_code <> 'LMK.PART'
UNION ALL SELECT 'display_rows', count(*) FROM core.feature_type_display WHERE type_code = 'LMK.PART';

\echo '== C6 合併紀錄（core.merge_record，依保留者的主要分類；已解除的另計）'
SELECT split_part(p.type_code, '.', 1) AS main_of_keep, count(*) FILTER (WHERE m.undone_at IS NULL) AS active,
       count(*) FILTER (WHERE m.undone_at IS NOT NULL) AS undone,
       count(*) FILTER (WHERE m.undone_at IS NULL AND cardinality(m.moved_geom_ids) > 0) AS active_moved_geoms
FROM core.merge_record m JOIN core.feature_class p ON p.feature_id = m.keep_id AND p.is_primary
GROUP BY 1 ORDER BY 1;

\echo '== C7 合併紀錄逐筆（含已解除）'
SELECT m.id, m.keep_id, k.name AS keep_name, k.status AS keep_status, m.drop_id, d.name AS drop_name, d.status AS drop_status,
       cardinality(m.moved_geom_ids) AS moved_geoms, m.merged_at::date, m.merged_by, m.undone_at::date
FROM core.merge_record m JOIN core.feature k ON k.id = m.keep_id JOIN core.feature d ON d.id = m.drop_id
ORDER BY m.id LIMIT 100;

\echo '== C8 狀態為「已合併」的圖徵'
SELECT f.id, f.name, p.type_code, f.exist_to
FROM core.feature f JOIN core.feature_class p ON p.feature_id = f.id AND p.is_primary
WHERE f.status = 'merged' ORDER BY f.id;

\echo '== C9 同一筆圖徵、同一種角色、同一種單線標記有兩個以上形狀的（例外二之後仍要合成 Multi 的）'
SELECT split_part(p.type_code, '.', 1) AS main, fg.role, fg.as_shape, count(*) AS features, sum(n) AS shapes, max(n) AS max_shapes
FROM (SELECT feature_id, role, COALESCE(as_shape, false) AS as_shape, count(*) AS n FROM core.feature_geom
      GROUP BY 1, 2, 3 HAVING count(*) > 1) fg
JOIN core.feature_class p ON p.feature_id = fg.feature_id AND p.is_primary
GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

\echo '== C10 上一項逐筆（前 40 筆；status 看是否已消失）'
SELECT fg.feature_id, f.name, f.status, p.type_code, fg.role, fg.as_shape, fg.n,
       (SELECT string_agg(GeometryType(g.geom), '、' ORDER BY g.id) FROM core.feature_geom x JOIN core.geom g ON g.id = x.geom_id
        WHERE x.feature_id = fg.feature_id AND x.role = fg.role AND COALESCE(x.as_shape, false) = fg.as_shape) AS geom_types
FROM (SELECT feature_id, role, COALESCE(as_shape, false) AS as_shape, count(*) AS n FROM core.feature_geom
      GROUP BY 1, 2, 3 HAVING count(*) > 1) fg
JOIN core.feature f ON f.id = fg.feature_id
JOIN core.feature_class p ON p.feature_id = fg.feature_id AND p.is_primary
ORDER BY fg.n DESC, fg.feature_id LIMIT 40;

\echo '== C11 同角色兩個以上形狀、只差在單線標記的（例外二允許，不用轉；參考）'
SELECT split_part(p.type_code, '.', 1) AS main, fg.role, count(*) AS features
FROM (SELECT feature_id, role FROM core.feature_geom GROUP BY 1, 2
      HAVING count(*) > 1 AND count(*) = count(DISTINCT COALESCE(as_shape, false))) fg
JOIN core.feature_class p ON p.feature_id = fg.feature_id AND p.is_primary
GROUP BY 1, 2 ORDER BY 1, 2;

\echo '== C12 路線成員（路線分類、路線數、成員列數）與路線圖徵'
SELECT p.type_code AS route_type, count(DISTINCT rm.route_id) AS routes, count(*) AS member_rows,
       count(*) FILTER (WHERE rm.valid_to IS NULL) AS active_rows
FROM core.route_member rm JOIN core.feature_class p ON p.feature_id = rm.route_id AND p.is_primary
GROUP BY 1 ORDER BY 1;
SELECT f.id, f.name, f.status, p.type_code,
       (SELECT count(*) FROM core.route_member rm WHERE rm.route_id = f.id AND rm.valid_to IS NULL) AS members
FROM core.feature f JOIN core.feature_class p ON p.feature_id = f.id AND p.is_primary
JOIN core.type_ancestor a ON a.type_code = p.type_code AND a.ancestor = 'TRN.ROUTE'
ORDER BY f.id LIMIT 30;

\echo '== C13 搜尋「國道」目前會回傳的路線結果（停用路線後會消失的）'
SELECT kind, layer, name, type_code FROM api.search_features('國道', 120.68, 24.14, 10);

ROLLBACK;
