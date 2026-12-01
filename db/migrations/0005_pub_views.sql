-- 0005 對服務公開的 view（資料表設計第 5 節、2.7；決策紀錄第 6、8、10 條）
-- Martin、GeoServer 只讀 pub；讀取權由 0001 的 pub 預設權限自動給予 martin_ro、geoserver_rw。
-- 每個 view 都登記到 pub.gt_pk_metadata，否則 GeoServer 的 feature id 每次查詢都不同（踩過的坑）。
--
-- 權限：view 以擁有者權限讀表，但 view 中呼叫的函式以查詢者身分執行；
-- 此處呼叫的 core.feature_rep_point 已是 SECURITY DEFINER（0004）。驗收要用 martin_ro 實際取圖磚。
--
-- 效能：building、landmark_area 直接輸出 core.geom.geom 原欄位（不包 ST_Multi 等函式），
-- 依範圍篩選時才用得到空間索引。landmark_point 的點由 core.feature_rep_point 計算，用不到索引；
-- 試作量約一萬多筆可接受，正式圖磚改用 Martin 圖磚函式（之後的 migration）。
-- 比例尺篩選：此處只輸出 min_zoom、max_zoom，實際「此比例尺出不出現」在圖磚函式中篩。

-- ============================================================
-- 共用基底（規則只寫一處）
-- ============================================================

-- 顯示設定的繼承：某分類在某角色沒有設定時，沿用最近的上層分類設定
CREATE OR REPLACE VIEW core.v_type_display_resolved AS
WITH RECURSIVE anc AS (
  SELECT code AS type_code, code AS ancestor, 0 AS depth FROM core.feature_type
  UNION ALL
  SELECT anc.type_code, t.parent_code, anc.depth + 1
  FROM anc JOIN core.feature_type t ON t.code = anc.ancestor
  WHERE t.parent_code IS NOT NULL
)
SELECT DISTINCT ON (anc.type_code, d.role)
  anc.type_code, d.role, d.tile_layer, d.min_zoom, d.max_zoom, d.sort_key, d.z_order,
  d.label_min_zoom, d.label_field, d.style_key, d.rules,
  anc.ancestor AS defined_at
FROM anc JOIN core.feature_type_display d ON d.type_code = anc.ancestor
ORDER BY anc.type_code, d.role, anc.depth;

-- 可見的圖徵與其主分類
CREATE OR REPLACE VIEW core.v_visible_feature AS
SELECT f.*, fc.type_code AS primary_type
FROM core.feature f
JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
JOIN ref.feature_status s  ON s.code = f.status AND s.is_visible;

-- 營業中地標所連結的面（範圍、區塊）：landmark_area 的內容，也是 building 要排除的面
CREATE OR REPLACE VIEW core.v_landmark_face AS
SELECT vf.id AS feature_id, fg.geom_id, fg.role, fg.min_zoom, fg.max_zoom, vf.primary_type
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role IN ('footprint', 'site')
WHERE vf.primary_type = 'LMK' OR vf.primary_type LIKE 'LMK.%';

-- ============================================================
-- pub.building：建物（已是營業中地標之範圍的面不畫，由 landmark_area 顯示，同一個面不畫兩次）
-- ============================================================

CREATE OR REPLACE VIEW pub.building AS
SELECT
  vf.id,
  vf.name,
  vf.primary_type                     AS type_code,
  vf.attrs ->> 'house_type'           AS house_type,
  vf.attrs ->> 'structure'            AS structure,
  CASE WHEN jsonb_typeof(vf.attrs -> 'floors_above') = 'number'
       THEN round((vf.attrs ->> 'floors_above')::numeric)::int END AS floors_above,
  left(vf.village_code, 5)            AS county_code,   -- 跨域共同規範 CountyCode
  left(vf.village_code, 8)            AS town_code,     -- TownCode
  vf.village_code,                                      -- VillageCode
  COALESCE(fg.min_zoom, d.min_zoom)   AS min_zoom,
  COALESCE(fg.max_zoom, d.max_zoom)   AS max_zoom,
  d.z_order,
  d.style_key,
  g.geom
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'footprint'
JOIN core.geom g          ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = 'footprint'
WHERE (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%')
  AND NOT EXISTS (SELECT 1 FROM core.v_landmark_face lf WHERE lf.geom_id = g.id AND lf.role = 'footprint');

-- ============================================================
-- pub.landmark_point：地標點
--   主分類為地標者：有主點用主點，否則由範圍或區塊面推導（core.feature_rep_point，與村里代碼同一套規則）
--   主分類不是地標、但有次要分類「地標性建物」（LMK.BLDG）者：由建物面推導（決策紀錄第 10 條）
--   兩段互斥，id 不重複
-- ============================================================

CREATE OR REPLACE VIEW pub.landmark_point AS
WITH x AS (
  SELECT vf.id, vf.name, vf.display_rank, vf.village_code, vf.primary_type AS type_code
  FROM core.v_visible_feature vf
  WHERE vf.primary_type = 'LMK' OR vf.primary_type LIKE 'LMK.%'
  UNION ALL
  SELECT vf.id, vf.name, vf.display_rank, vf.village_code, 'LMK.BLDG'
  FROM core.v_visible_feature vf
  JOIN core.feature_class fc ON fc.feature_id = vf.id AND fc.type_code = 'LMK.BLDG' AND NOT fc.is_primary
  WHERE NOT (vf.primary_type = 'LMK' OR vf.primary_type LIKE 'LMK.%')
)
SELECT
  x.id,
  x.name,
  sn.short_name,
  x.type_code,
  COALESCE(x.display_rank, d.sort_key)  AS sort_key,
  COALESCE(an.min_zoom, d.min_zoom)     AS min_zoom,   -- 主點連結上的個別覆寫優先
  COALESCE(an.max_zoom, d.max_zoom)     AS max_zoom,
  d.label_min_zoom,
  d.label_field,
  d.style_key,
  left(x.village_code, 5)               AS county_code,
  left(x.village_code, 8)               AS town_code,
  x.village_code,
  (an.feature_id IS NULL)               AS is_derived,  -- true＝沒有主點，由面推導
  rp.pt::geometry(Point, 3826)          AS geom
FROM x
CROSS JOIN LATERAL (SELECT core.feature_rep_point(x.id) AS pt) rp
LEFT JOIN LATERAL (
  SELECT a.feature_id, a.min_zoom, a.max_zoom FROM core.feature_geom a
  WHERE a.feature_id = x.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = x.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN core.v_type_display_resolved d ON d.type_code = x.type_code AND d.role = 'anchor'
WHERE rp.pt IS NOT NULL;

-- ============================================================
-- pub.landmark_area：地標的範圍面（專用建物共用的建物面）與區塊面
-- 一個地標可能有多個面，主鍵為 (id, geom_id)；同一圖徵不可把同一幾何連成兩種角色（0003 唯一索引）
-- ============================================================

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
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = lf.role;

-- ============================================================
-- GeoServer 主鍵登記（0002）
-- ============================================================

INSERT INTO pub.gt_pk_metadata (table_schema, table_name, pk_column, pk_column_idx, pk_policy, pk_sequence) VALUES
  ('pub', 'building',       'id',      NULL, 'assigned', NULL),
  ('pub', 'landmark_point', 'id',      NULL, 'assigned', NULL),
  ('pub', 'landmark_area',  'id',      1,    'assigned', NULL),
  ('pub', 'landmark_area',  'geom_id', 2,    'assigned', NULL)
ON CONFLICT DO NOTHING;
