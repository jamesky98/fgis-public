-- 0059（水系同一種角色存成一個 Multi、唯一索引；決策紀錄第 26 條 2026-10-29 補充轉法第 3、4 點）開工前的筆數（唯讀）
-- （0059 開工前用的，留作紀錄；0131 起幾何是經緯度，下面的面積、長度、距離不再是公尺，要再用得先改成 core.area_m 等）
-- 不改任何資料：整段在唯讀交易裡，最後 ROLLBACK。
--
-- 執行（NAS，部署目錄的 deploy/ 下）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/counts_0059.sql
\pset footer off
BEGIN READ ONLY;

\echo '== D1 同一筆、同一角色、同一單線標記有 2 個以上形狀（出入口另計）：依主要分類'
SELECT split_part(p.type_code, '.', 1) AS main, fg.role, fg.as_shape, count(*) AS features, sum(n) AS shapes, max(n) AS max_shapes
FROM (SELECT feature_id, role, as_shape, count(*) AS n FROM core.feature_geom GROUP BY 1, 2, 3 HAVING count(*) > 1) fg
JOIN core.feature_class p ON p.feature_id = fg.feature_id AND p.is_primary
GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

\echo '== D2 上一項除了出入口的逐個形狀（來源、建置方式、型別、塊數、面積或長度、最後修改者）'
SELECT fg.feature_id, f.name, f.status, fg.role, fg.as_shape, g.id AS geom_id, g.source_code, g.method_code, fg.src,
       GeometryType(g.geom) AS gtype, ST_NumGeometries(g.geom) AS parts,
       round(CASE WHEN fg.role = 'surface' THEN ST_Area(g.geom) ELSE ST_Length(g.geom) END::numeric, 1) AS area_or_len,
       fg.min_zoom, fg.max_zoom, fg.type_code AS geom_type_code, g.version, g.updated_by, g.updated_at::date
FROM core.feature_geom fg
JOIN core.geom g ON g.id = fg.geom_id
JOIN core.feature f ON f.id = fg.feature_id
WHERE fg.role <> 'entrance'
  AND (fg.feature_id, fg.role, fg.as_shape) IN (SELECT feature_id, role, as_shape FROM core.feature_geom GROUP BY 1, 2, 3 HAVING count(*) > 1)
ORDER BY fg.feature_id, fg.role, g.id;

\echo '== D3 同一筆同角色的兩個形狀之間：相接、重疊面積、最近距離（合成一個後會不會變成一塊）'
SELECT a.feature_id, a.role, a.geom_id AS a_id, b.geom_id AS b_id,
       ST_Intersects(ga.geom, gb.geom) AS intersects,
       round(CASE WHEN a.role = 'surface' THEN ST_Area(ST_Intersection(ga.geom, gb.geom)) ELSE ST_Length(ST_Intersection(ga.geom, gb.geom)) END::numeric, 2) AS overlap,
       round(ST_Distance(ga.geom, gb.geom)::numeric, 3) AS dist_m,
       ST_NumGeometries(CASE WHEN a.role = 'surface' THEN ST_Multi(ST_Union(ga.geom, gb.geom)) ELSE ST_Multi(ST_LineMerge(ST_Collect(ga.geom, gb.geom))) END) AS parts_after
FROM core.feature_geom a
JOIN core.feature_geom b ON b.feature_id = a.feature_id AND b.role = a.role AND b.as_shape = a.as_shape AND b.geom_id > a.geom_id
JOIN core.geom ga ON ga.id = a.geom_id
JOIN core.geom gb ON gb.id = b.geom_id
WHERE a.role <> 'entrance'
ORDER BY a.feature_id, a.geom_id, b.geom_id;

\echo '== D4 出入口：一筆有幾個（參考；唯一索引不管出入口）'
SELECT n AS entrances, count(*) AS features
FROM (SELECT feature_id, count(*) AS n FROM core.feature_geom WHERE role = 'entrance' GROUP BY 1) x
GROUP BY 1 ORDER BY 1;

\echo '== D5 只差在單線標記的（例外二允許，不轉；參考）'
SELECT split_part(p.type_code, '.', 1) AS main, fg.role, count(*) AS features
FROM (SELECT feature_id, role FROM core.feature_geom GROUP BY 1, 2
      HAVING count(*) > 1 AND count(*) = count(DISTINCT as_shape)) fg
JOIN core.feature_class p ON p.feature_id = fg.feature_id AND p.is_primary
GROUP BY 1, 2 ORDER BY 1, 2;

\echo '== D6 合併紀錄與「合併至」關係（0059 起接合不同筆不再寫合併紀錄；參考）'
SELECT m.id, m.keep_id, m.drop_id, d.status AS drop_status, cardinality(m.moved_geom_ids) AS moved_geoms, m.merged_at::date, m.undone_at::date
FROM core.merge_record m JOIN core.feature d ON d.id = m.drop_id
WHERE m.undone_at IS NULL ORDER BY m.id;
SELECT r.from_feature, f.name, f.status, r.to_feature, t.name AS to_name, t.status AS to_status, r.valid_from, r.valid_to
FROM core.feature_relation r JOIN core.feature f ON f.id = r.from_feature JOIN core.feature t ON t.id = r.to_feature
WHERE r.rel_type = 'merged_into' ORDER BY r.id;

ROLLBACK;
