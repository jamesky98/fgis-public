-- 0028 「不在地圖上顯示」改成在 pub view 裡做相等比對（0026 的效能修正）
--
-- 2026-10-13 部署 0026 後 smoke.sh 量到：搜尋「地標」0.85 → 1.22 s（API 實測 1.19～1.31 s）、
-- 地標點圖磚（16/54738/28237）0.018 → 0.036 s。原因：0026 在三個 pub view 裡每一列呼叫 pub.type_hidden()，
-- 以擁有者身分執行的函式不能被 PostgreSQL 展開，變成每一列一次函式呼叫（搜「地標」比對到最上層分類，要掃過所有地標）。
-- 改為：core.v_type_hidden 列出「自己或上層設為不顯示」的分類（分類表只有幾十列，算一次），
-- pub view 以 NOT EXISTS … WHERE code = 主分類 排除（可以做成一次雜湊比對）。
-- view 裡讀的表以 view 擁有者的權限檢查，服務帳號不需要另外授權。規則只寫在 core.v_type_hidden 一處，
-- pub.type_hidden 也改成讀它（後台、冒煙測試用）。
-- 三個 pub view 從 0026 原樣複製，只換排除的寫法；欄位不變。

SET LOCAL fgis.source = 'seed:0028';
SET LOCAL fgis.reason = '0028 不在地圖上顯示改用相等比對（0026 的效能修正）';

CREATE OR REPLACE VIEW core.v_type_hidden AS
SELECT t.code
FROM core.feature_type t
WHERE EXISTS (
  SELECT 1 FROM core.feature_type h
  WHERE h.map_hidden AND (t.code = h.code OR left(t.code, length(h.code) + 1) = h.code || '.')
);
COMMENT ON VIEW core.v_type_hidden IS '不在地圖上顯示的分類（自己或上層設了 map_hidden；0028）。pub view 以相等比對排除';
REVOKE ALL ON core.v_type_hidden FROM PUBLIC;

CREATE OR REPLACE FUNCTION pub.type_hidden(p_code text) RETURNS boolean
LANGUAGE sql STABLE PARALLEL SAFE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM core.v_type_hidden h WHERE h.code = p_code)
$$;

CREATE OR REPLACE VIEW pub.landmark_point AS
SELECT
  vf.id,
  vf.name,
  sn.short_name,
  CASE WHEN vf.is_landmark THEN vf.primary_type ELSE 'LMK.BLDG' END AS type_code,
  COALESCE(vf.display_rank, d.sort_key)          AS sort_key,
  COALESCE(fl.min_zoom, an.min_zoom, d.min_zoom) AS min_zoom,
  COALESCE(an.max_zoom, d.max_zoom)              AS max_zoom,
  COALESCE(fl.label_min_zoom, d.label_min_zoom)  AS label_min_zoom,
  d.label_field,
  d.style_key,
  left(vf.village_code, 5)               AS county_code,
  left(vf.village_code, 8)               AS town_code,
  vf.village_code,
  (an.feature_id IS NULL)                AS is_derived,
  vf.rep_point                           AS geom,
  (fl.feature_id IS NOT NULL)            AS is_featured
FROM core.v_visible_feature vf
LEFT JOIN core.feature_class bc ON bc.feature_id = vf.id AND bc.type_code = 'LMK.BLDG' AND NOT bc.is_primary
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id
LEFT JOIN LATERAL (
  SELECT a.feature_id, a.min_zoom, a.max_zoom FROM core.feature_geom a
  WHERE a.feature_id = vf.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = CASE WHEN vf.is_landmark THEN vf.primary_type ELSE 'LMK.BLDG' END
WHERE vf.rep_point IS NOT NULL
  AND (vf.is_landmark OR bc.feature_id IS NOT NULL)
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th
                  WHERE th.code = CASE WHEN vf.is_landmark THEN vf.primary_type ELSE 'LMK.BLDG' END);

CREATE OR REPLACE VIEW pub.landmark_area AS
SELECT
  vf.id,
  g.id                                AS geom_id,
  vf.name,
  vf.primary_type                     AS type_code,
  lf.role,
  COALESCE(lf.min_zoom, d.min_zoom)   AS min_zoom,
  COALESCE(lf.max_zoom, d.max_zoom)   AS max_zoom,
  d.z_order,
  d.style_key,
  left(vf.village_code, 5)            AS county_code,
  left(vf.village_code, 8)            AS town_code,
  vf.village_code,
  g.geom
FROM core.v_landmark_face lf
JOIN core.v_visible_feature vf ON vf.id = lf.feature_id
JOIN core.geom g               ON g.id = lf.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = lf.role
WHERE NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = vf.primary_type);

CREATE OR REPLACE VIEW pub.building AS
SELECT
  vf.id,
  vf.name,
  vf.primary_type                     AS type_code,
  vf.attrs ->> 'house_type'           AS house_type,
  vf.attrs ->> 'structure'            AS structure,
  CASE WHEN jsonb_typeof(vf.attrs -> 'floors_above') = 'number'
       THEN round((vf.attrs ->> 'floors_above')::numeric)::int END AS floors_above,
  left(vf.village_code, 5)            AS county_code,
  left(vf.village_code, 8)            AS town_code,
  vf.village_code,
  COALESCE(fg.min_zoom, d.min_zoom)   AS min_zoom,
  COALESCE(fg.max_zoom, d.max_zoom)   AS max_zoom,
  d.z_order,
  d.style_key,
  g.geom,
  sn.short_name,
  d.label_min_zoom,
  d.label_field,
  (bc.feature_id IS NOT NULL)         AS has_landmark_point   -- 名稱由 landmark_point 標，建物面不標
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'footprint'
JOIN core.geom g          ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = 'footprint'
LEFT JOIN core.feature_class bc ON bc.feature_id = vf.id AND bc.type_code = 'LMK.BLDG' AND NOT bc.is_primary
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
WHERE (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%')
  AND NOT EXISTS (SELECT 1 FROM core.v_landmark_face lf
                  WHERE lf.geom_id = g.id AND lf.role = 'footprint' AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = lf.primary_type));
