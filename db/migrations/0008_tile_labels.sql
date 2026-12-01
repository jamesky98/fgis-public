-- 0008 建物圖磚的名稱標註（試作分析紀錄 A05 發現 6）
--
-- 0007 的 tile_building 沒有輸出名稱，建物名稱（決策紀錄第 10 條）在地圖上顯示不出來。
-- 標註規則：同一個名稱不標兩次。
--   - 建物有「地標性建物」次要分類（LMK.BLDG）時，它在 landmark_point 已有點與名稱 → 建物面不標
--   - 地標面（landmark_area）的圖徵在 landmark_point 一定有點（同一 feature id）→ 面不標，不加 label
--   - 其他有名稱的建物：z ≥ label_min_zoom（feature_type_display，STR.BLD 為 17）才輸出 label；label_field = short 時用簡稱

-- ============================================================
-- 1. pub.building：最後加上標註需要的欄位（CREATE OR REPLACE VIEW 只能在最後加欄位；既有欄位與 0005 相同）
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
  AND NOT EXISTS (SELECT 1 FROM core.v_landmark_face lf WHERE lf.geom_id = g.id AND lf.role = 'footprint');

-- ============================================================
-- 2. tile_building：加上 label（其餘與 0007 相同）
-- ============================================================
CREATE OR REPLACE FUNCTION pub.tile_building(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'building'))
  SELECT ST_AsMVT(t, 'building', 4096, 'geom', 'id') FROM (
    SELECT b.id, b.type_code, b.house_type, b.structure, b.floors_above, b.z_order, b.style_key,
           CASE WHEN NOT b.has_landmark_point AND z >= COALESCE(b.label_min_zoom, 0)
                THEN CASE WHEN b.label_field = 'short' THEN COALESCE(b.short_name, b.name) ELSE b.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(b.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.building b, bb
    WHERE bb.q IS NOT NULL AND b.geom && bb.q AND z BETWEEN b.min_zoom AND b.max_zoom
  ) t
  WHERE t.geom IS NOT NULL
$$;
