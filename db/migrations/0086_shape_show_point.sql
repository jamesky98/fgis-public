-- 0086 編輯頁的「顯示對象」移到形狀上（使用者 2026-11-10）
--
-- 屬性頁籤「分類與形狀」樹上每個形狀的「顯示對象」原本移到外接範圍的中心：彎曲的路（中區建國路）中心落在形狀外面。
-- edit.feature_shapes 每個形狀多一欄 at（經緯度），編輯頁改移到這一點：
--   - 線：最長那一段沿線長度的中點（ST_LineInterpolatePoint 0.5）。不用 ST_PointOnSurface：GEOS 對線取最靠近重心的內部頂點，
--     只有兩個頂點的直線沒有內部頂點，會取到端點。
--   - 面、點：ST_PointOnSurface（同代表點的規則，CLAUDE.md：只有面的由面推導，不用 ST_Centroid）。
-- 其他欄位不變（外接範圍照舊回傳，地圖要縮放到整個形狀時用）。
--
-- 本體複製自：edit.feature_shapes（0063），只改註明 0086 的地方。回傳 jsonb，CREATE OR REPLACE 保留權限，REVOKE／GRANT 照抄。
-- 改壞開關（冒煙測試檔頭）：shape_at_line_bbox、shape_at_area_bbox（第 243 項）。

SET LOCAL fgis.source = 'seed:0086';
SET LOCAL fgis.reason = '0086 顯示對象移到形狀上（使用者 2026-11-10）';

CREATE OR REPLACE FUNCTION edit.feature_shapes(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  -- 圖徵不存在時回 NULL（後端回 404）；存在但沒有形狀時回 []
  SELECT (SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'geomId', fg.geom_id, 'role', fg.role, 'roleName', r.name_zh, 'asShape', fg.as_shape,
           'typeCode', COALESCE(fg.type_code, pc.type_code), 'ownType', fg.type_code IS NOT NULL,
           'kind', x.kind, 'parts', ST_NumGeometries(g.geom),
           -- 面積、長度直接在 3826 上量（公尺；CLAUDE.md：不要先轉 4326／3857）
           'size', CASE x.kind WHEN 'ar' THEN round(ST_Area(g.geom)::numeric) WHEN 'ln' THEN round(ST_Length(g.geom)::numeric) END,
           'bbox', jsonb_build_array(round(ST_XMin(b.e)::numeric, 7), round(ST_YMin(b.e)::numeric, 7),
                                     round(ST_XMax(b.e)::numeric, 7), round(ST_YMax(b.e)::numeric, 7)),
           -- 0086：「顯示對象」移到的點（經緯度），一定在形狀上
           'at', jsonb_build_array(round(ST_X(a.p)::numeric, 7), round(ST_Y(a.p)::numeric, 7)))
         ORDER BY array_position(ARRAY['anchor', 'entrance', 'centerline', 'surface', 'site', 'footprint'], fg.role), fg.as_shape, fg.geom_id), '[]')
  FROM core.feature_geom fg
  JOIN core.geom g ON g.id = fg.geom_id
  JOIN ref.geom_role r ON r.code = fg.role
  LEFT JOIN core.feature_class pc ON pc.feature_id = fg.feature_id AND pc.is_primary
  CROSS JOIN LATERAL (SELECT CASE WHEN ST_Dimension(g.geom) = 0 THEN 'pt' WHEN ST_Dimension(g.geom) = 1 THEN 'ln' ELSE 'ar' END AS kind) x
  CROSS JOIN LATERAL (SELECT ST_Transform(ST_Envelope(g.geom), 4326) AS e) b
  -- 0086：線取最長那一段沿線長度的中點（改壞開關 shape_at_line_bbox）；面、點取 ST_PointOnSurface（改壞開關 shape_at_area_bbox）。
  -- 線不用 ST_PointOnSurface：GEOS 對線取最靠近重心的內部頂點，只有兩個頂點的直線會取到端點
  CROSS JOIN LATERAL (SELECT ST_Transform(CASE x.kind
           WHEN 'ln' THEN (SELECT ST_LineInterpolatePoint(d.geom, 0.5) FROM ST_Dump(g.geom) d ORDER BY ST_Length(d.geom) DESC, d.path LIMIT 1)
           ELSE ST_PointOnSurface(g.geom) END, 4326) AS p) a
  WHERE fg.feature_id = p_id)
  WHERE EXISTS (SELECT 1 FROM core.feature WHERE id = p_id)
$$;
REVOKE ALL ON FUNCTION edit.feature_shapes(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.feature_shapes(bigint) TO fgis_app;
