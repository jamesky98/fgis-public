-- 面的寬度兩種估法的比較（唯讀；決策紀錄第 24 條、0051 部署後實測）
--   A：2 × 面積 ÷ 周長（0051 用的）——面切成很多塊時，每塊的切邊都算進周長，寬度被低估（切成長寬相近的塊時約只剩一半）
--   B：面積 ÷ 中心線（沒標單線的，也就是面裡那段）的長度——不受面切成幾塊影響
-- NAS deploy/ 下：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/shape_width_compare.sql
\pset footer off
WITH s AS (
  SELECT fg.feature_id, sum(core.area_m(g.geom)) AS area, sum(core.perim_m(g.geom)) AS perim, sum(ST_NumGeometries(g.geom)) AS parts
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.role = 'surface' GROUP BY fg.feature_id
), c AS (
  SELECT fg.feature_id, sum(core.len_m(g.geom)) AS len
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.role = 'centerline' AND NOT fg.as_shape GROUP BY fg.feature_id
), x AS (
  SELECT f.id, f.name, t.code, t.name_zh, s.parts, 2 * s.area / s.perim AS w_a, s.area / c.len AS w_b
  FROM s JOIN c ON c.feature_id = s.feature_id
  JOIN core.feature f ON f.id = s.feature_id
  JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
  JOIN core.feature_type t ON t.code = pc.type_code
  WHERE c.len > 0 AND s.perim > 0
)
SELECT name_zh AS 分類, count(*) AS 圖徵,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY w_a)::numeric, 1) AS "A 中位（m）",
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY w_b)::numeric, 1) AS "B 中位（m）",
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY w_b / w_a)::numeric, 2) AS "B÷A 中位",
       round(min(w_b / w_a)::numeric, 2) AS "B÷A 最小", round(max(w_b / w_a)::numeric, 2) AS "B÷A 最大"
FROM x GROUP BY code, name_zh ORDER BY code;

-- 河川逐筆（有面、也有面裡的中心線的）
WITH s AS (
  SELECT fg.feature_id, sum(core.area_m(g.geom)) AS area, sum(core.perim_m(g.geom)) AS perim, sum(ST_NumGeometries(g.geom)) AS parts
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.role = 'surface' GROUP BY fg.feature_id
), c AS (
  SELECT fg.feature_id, sum(core.len_m(g.geom)) AS len
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.role = 'centerline' AND NOT fg.as_shape GROUP BY fg.feature_id
)
SELECT f.name AS 名稱, s.parts AS 面的塊數, round(c.len::numeric) AS "中心線（m）",
       round((2 * s.area / s.perim)::numeric, 1) AS "A（m）", round((s.area / c.len)::numeric, 1) AS "B（m）"
FROM s JOIN c ON c.feature_id = s.feature_id
JOIN core.feature f ON f.id = s.feature_id
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND pc.type_code LIKE 'WTR%'
WHERE c.len > 0
ORDER BY s.area / c.len DESC;
