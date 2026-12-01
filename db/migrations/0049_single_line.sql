-- 0049 單線道路、單線水：中心線與「形狀」分開顯示（決策紀錄第 23 條，2026-10-22 定案；開發期程 23-1）
-- 由 tools/dev/mk_0049.py 產生（第 9 節的兩個函式從 0047 原樣複製再改幾行）。
--
-- 問題（使用者 2026-10-22）：中心線是記屬性、做路網與河系用的，不是形狀；太窄不畫面的道路、水道，形狀就是一條線（單線）。
-- 把中心線關掉時，單線道路與單線水不能跟著不見。
-- 做法（第 23 條「做法」）：
--   1. core.feature_geom.as_shape：「這條中心線也是形狀」的標記（只有 centerline 可以設；不另存一條線，拆開合併時標記跟著那一列走）
--   2. ref.geom_role 加只用於顯示的 single：分類的顯示設定以（分類, single）設單線的比例尺與樣式；不能用來存連結
--   3. 新的圖磚來源 transport_single、water_single（pub view＋圖磚函式；單線不帶名稱，名稱沿中心線排、歸在「形狀」的開關底下，前端做）
--   4. 樣式：單線用原本中心線的實線樣式；中心線改成細虛線＋下層白實線（trn.center、wtr.center；水系的中心線加流向箭頭）
--   5. 線的形狀變動判定加上方向：edit.geom_moved（Hausdorff 距離）把反轉判成沒有變動；線另外比對每一段的起點、終點
--   6. 單線道路的路寬門檻（系統參數，值先保留：0＝還沒設定，維持全部推面）
--   7. 既有資料：交通、水系的圖徵沒有任何面時，它的中心線標為單線（使用者 2026-10-23：不必先確認筆數，直接做）。
--      涵蓋 OSM 水道、沒有河道面的河川、鐵路、捷運，以及沒有路寬的 7 段道路；沒標的話中心線預設關閉時它們會整個不見
-- 中心線圖層預設關閉、名稱的歸屬、形狀／中心線兩組開關由前端做（23-2）；GeoServer 圖層由 geoserver/init.sh 建。

SET LOCAL fgis.source = 'seed:0049';
SET LOCAL fgis.reason = '0049 單線道路、單線水：中心線與形狀分開顯示（決策紀錄第 23 條）';

-- ============================================================
-- 1. 單線標記（只有中心線可以設）
-- ============================================================
ALTER TABLE core.feature_geom ADD COLUMN IF NOT EXISTS as_shape boolean NOT NULL DEFAULT false;
ALTER TABLE core.feature_geom DROP CONSTRAINT IF EXISTS feature_geom_as_shape_role;
ALTER TABLE core.feature_geom ADD CONSTRAINT feature_geom_as_shape_role CHECK (NOT as_shape OR role = 'centerline');
COMMENT ON COLUMN core.feature_geom.as_shape IS
  '這條中心線也是形狀（單線道路、單線水；0049、決策紀錄第 23 條）。只有 centerline 可以設';

-- ============================================================
-- 2. 只用於顯示的角色「單線」：顯示設定用，不能拿來存連結
-- ============================================================
INSERT INTO ref.geom_role (code, name_zh, allowed_types) VALUES
  ('single', '單線（只用於顯示：標為形狀的中心線）', '{ST_LineString,ST_MultiLineString}')
ON CONFLICT (code) DO NOTHING;
ALTER TABLE core.feature_geom DROP CONSTRAINT IF EXISTS feature_geom_role_not_single;
ALTER TABLE core.feature_geom ADD CONSTRAINT feature_geom_role_not_single CHECK (role <> 'single');

-- 圖磚圖層多兩個（0032 的 CHECK 換掉）
DO $$
DECLARE c record;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
           WHERE conrelid = 'core.feature_type_display'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) LIKE '%tile_layer%'
  LOOP
    EXECUTE format('ALTER TABLE core.feature_type_display DROP CONSTRAINT %I', c.conname);
  END LOOP;
END $$;
ALTER TABLE core.feature_type_display ADD CONSTRAINT feature_type_display_tile_layer_check
  CHECK (tile_layer IN ('building', 'landmark_point', 'landmark_area',
                        'transport_line', 'transport_area', 'water_line', 'water_area',
                        'transport_single', 'water_single'));

-- ============================================================
-- 3. 樣式與顯示設定
-- ============================================================
-- 中心線：細虛線＋下層白實線（看得出是參考線）；水系的中心線加流向箭頭（流向＝畫線方向，方向由人工修正，第 23 條）
INSERT INTO core.map_style (style_key, kind, style) VALUES
  ('trn.center', 'line', '{"stroke":"#3d6fa8","strokeWidth":1,"dash":"dash","casing":{"color":"#ffffff","width":3}}'),
  ('wtr.center', 'line', '{"stroke":"#2f6fb3","strokeWidth":1,"dash":"dash","casing":{"color":"#ffffff","width":3},'
                         '"arrow":{"color":"#2f6fb3","halo":"#ffffff","size":14,"spacing":120,"offset":7}}')
ON CONFLICT (style_key) DO NOTHING;

-- 單線的顯示設定：從現在的中心線設定複製（比例尺、排序一樣；樣式用原本的實線樣式），名稱不在單線上標
INSERT INTO core.feature_type_display
  (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules)
SELECT d.type_code, 'single', CASE WHEN split_part(d.type_code, '.', 1) = 'TRN' THEN 'transport_single' ELSE 'water_single' END,
       d.min_zoom, d.max_zoom, d.sort_key, d.z_order, NULL, d.label_field, d.style_key, d.rules
FROM core.feature_type_display d
WHERE d.role = 'centerline' AND split_part(d.type_code, '.', 1) IN ('TRN', 'WTR')
ON CONFLICT (type_code, role) DO NOTHING;
-- 中心線改用虛線樣式（名稱級不變：名稱仍沿中心線排，前端把名稱畫在「形狀」那一組）
UPDATE core.feature_type_display
SET style_key = CASE WHEN split_part(type_code, '.', 1) = 'TRN' THEN 'trn.center' ELSE 'wtr.center' END
WHERE role = 'centerline' AND split_part(type_code, '.', 1) IN ('TRN', 'WTR');

-- 單線道路的路寬門檻（使用者 2026-10-22：做成系統參數，值先保留）；0＝還沒設定，維持現狀（全部推面）
INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('import.single_road_width_m', 0, 0, 30, 'm', 'system',
   '單線道路的路寬門檻：路寬小於這個值的道路不推道路面、中心線標為單線（0＝還沒設定，全部推面）。改了要重新推面、重標單線（批次作業，決策紀錄第 23 條）')
ON CONFLICT (key) DO NOTHING;

-- ============================================================
-- 4. 線的形狀變動判定加上方向（第 23 條：反轉方向要算一次修改；Hausdorff 距離對反轉是 0）
-- ============================================================
-- 段數不同，或任一段的起點、終點移動超過容許誤差 → 有變動（a、b 都是 3826）
CREATE OR REPLACE FUNCTION edit.line_ends_changed(a geometry, b geometry, tol numeric) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT ST_NumGeometries(ST_Multi(a)) <> ST_NumGeometries(ST_Multi(b))
      OR EXISTS (
        SELECT 1 FROM generate_series(1, ST_NumGeometries(ST_Multi(a))) i
        WHERE ST_Distance(ST_StartPoint(ST_GeometryN(ST_Multi(a), i)), ST_StartPoint(ST_GeometryN(ST_Multi(b), i))) > tol
           OR ST_Distance(ST_EndPoint(ST_GeometryN(ST_Multi(a), i)), ST_EndPoint(ST_GeometryN(ST_Multi(b), i))) > tol)
$$;

CREATE OR REPLACE FUNCTION edit.geom_moved(a geometry, b geometry) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN a IS NULL AND b IS NULL THEN false
              WHEN a IS NULL OR b IS NULL THEN true
              WHEN ST_HausdorffDistance(edit.to_3826(a), edit.to_3826(b)) > core.setting_value('edit.geom_moved_m') THEN true
              -- 0049：線反轉方向（或在頂點切成兩段）時 Hausdorff 距離是 0，另外比對各段的起點、終點
              WHEN ST_Dimension(a) = 1 AND ST_Dimension(b) = 1
                THEN edit.line_ends_changed(edit.to_3826(a), edit.to_3826(b), core.setting_value('edit.geom_moved_m'))
              ELSE false END
$$;

-- ============================================================
-- 5. 單線的 view（GeoServer 查詢；圖磚函式也讀這裡）。主鍵 (id, geom_id)，與中心線相同
-- ============================================================
CREATE OR REPLACE VIEW core.v_line_single AS
SELECT vf.id, g.id AS geom_id, vf.name, vf.primary_type AS type_code, split_part(vf.primary_type, '.', 1) AS main_code,
       COALESCE(fg.min_zoom, d.min_zoom) AS min_zoom, COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint AS z_order, d.sort_key, d.style_key,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'centerline' AND fg.as_shape
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = 'single'
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
WHERE split_part(vf.primary_type, '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = vf.primary_type);
COMMENT ON VIEW core.v_line_single IS '交通、水系標為形狀的中心線（單線；兩個 pub view 的共同基底；0049）';
REVOKE ALL ON core.v_line_single FROM PUBLIC;

CREATE OR REPLACE VIEW pub.transport_single AS
SELECT x.id, x.geom_id, x.name, x.type_code, x.min_zoom, x.max_zoom, x.z_order, x.style_key, x.level,
       left(x.village_code, 5) AS county_code, left(x.village_code, 8) AS town_code, x.village_code, x.geom
FROM core.v_line_single x
WHERE x.main_code = 'TRN';

CREATE OR REPLACE VIEW pub.water_single AS
SELECT x.id, x.geom_id, x.name, x.type_code, x.min_zoom, x.max_zoom, x.z_order, x.style_key,
       left(x.village_code, 5) AS county_code, left(x.village_code, 8) AS town_code, x.village_code, x.geom
FROM core.v_line_single x
WHERE x.main_code = 'WTR';

-- GeoServer 的 feature id 要固定（CLAUDE.md 第一節對照表）
INSERT INTO pub.gt_pk_metadata (table_schema, table_name, pk_column, pk_column_idx, pk_policy, pk_sequence) VALUES
  ('pub', 'transport_single', 'id', 1, 'assigned', NULL), ('pub', 'transport_single', 'geom_id', 2, 'assigned', NULL),
  ('pub', 'water_single',     'id', 1, 'assigned', NULL), ('pub', 'water_single',     'geom_id', 2, 'assigned', NULL)
ON CONFLICT DO NOTHING;

-- ============================================================
-- 6. 圖磚：各圖層最小的出現比例尺（0032 的本體，角色對照加上兩個單線圖層）
-- ============================================================
CREATE OR REPLACE VIEW pub.tile_layer_zoom AS
SELECT x.tile_layer,
       min(x.min_zoom) AS min_zoom,
       min(x.min_zoom) FILTER (WHERE NOT x.featured) AS base_min_zoom
FROM (
  SELECT d.tile_layer, d.min_zoom, false AS featured FROM core.feature_type_display d
  UNION ALL
  SELECT l.tile_layer, fg.min_zoom, false
  FROM core.feature_geom fg
  JOIN (VALUES ('anchor', 'landmark_point'), ('footprint', 'building'),
               ('footprint', 'landmark_area'), ('site', 'landmark_area'),
               ('centerline', 'transport_line'), ('centerline', 'water_line'),
               ('surface', 'transport_area'), ('surface', 'water_area'),
               ('centerline', 'transport_single'), ('centerline', 'water_single')) l (role, tile_layer) ON l.role = fg.role
  WHERE fg.min_zoom IS NOT NULL
  UNION ALL
  SELECT 'landmark_point', fl.min_zoom, true FROM core.featured_landmark fl WHERE fl.min_zoom IS NOT NULL
) x
GROUP BY x.tile_layer;

-- ============================================================
-- 7. 單線的圖磚函式（同 0040 的 tile_transport_area：z14 以下從圖層出發、z15 起用空間索引）。不帶名稱
-- ============================================================
CREATE OR REPLACE FUNCTION pub.tile_transport_single(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  IF z < (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'transport_single') THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  IF z <= 14 THEN
    SELECT ST_AsMVT(t, 'transport_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key, c.level,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.transport_single l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'transport_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key, c.level,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.transport_single c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_water_single(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  IF z < (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'water_single') THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  IF z <= 14 THEN
    SELECT ST_AsMVT(t, 'water_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.water_single l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'water_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.water_single c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

COMMENT ON FUNCTION pub.tile_transport_single(integer, integer, integer) IS
  '{"description":"交通的單線（標為形狀的中心線：鐵路、捷運、沒有路面的道路；不帶名稱）","bounds":[118,21,124,27]}';
COMMENT ON FUNCTION pub.tile_water_single(integer, integer, integer) IS
  '{"description":"水系的單線（標為形狀的中心線：沒有水域面的溝渠、小河；不帶名稱）","bounds":[118,21,124,27]}';

-- ============================================================
-- 8. 圖磚函式的權限：逐一收回 PUBLIC 再給 martin_ro（schema 的預設權限收不回 PUBLIC，踩過的坑第四節）
-- ============================================================
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['pub.tile_transport_single(integer, integer, integer)', 'pub.tile_water_single(integer, integer, integer)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO martin_ro', f);
  END LOOP;
END $$;

-- ============================================================
-- 9. 編輯：新畫的水系線預設當單線（只有線、還沒有面時）；拆開時拆出去的段沿用標記
--    （0047 的兩個函式原樣複製，只改這幾行：tools/dev/mk_0049.py）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.add_water_geom(p_id bigint, p_role text, p_geom geometry) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE gid bigint;
BEGIN
  INSERT INTO core.geom (geom, method_code)
  VALUES (CASE WHEN p_role = 'centerline' THEN edit.check_line(p_geom, '水系') ELSE ST_Multi(edit.check_area(p_geom, '水系')) END, 'manual_digitize')
  RETURNING id INTO gid;
  -- 0049（第 23 條第 5 點）：只畫一條線的水系（還沒有面）預設當單線；之後畫了面由編輯頁提醒取消，這裡不自動改
  INSERT INTO core.feature_geom (feature_id, geom_id, role, as_shape)
  VALUES (p_id, gid, p_role, p_role = 'centerline'
          AND NOT EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = p_id AND s.role = 'surface'));
  RETURN gid;
END
$$;

CREATE OR REPLACE FUNCTION edit.split_water(p_id bigint, p_base integer, p_take jsonb)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  f      core.feature%ROWTYPE;
  nid    bigint;
  item   jsonb;
  gid    bigint;
  grole  text;
  gshape boolean;
  g      core.geom%ROWTYPE;
  cur    geometry;
  n      integer;
  parts  integer[];
  take   geometry;
  rest   geometry;
  ngid   bigint;
  moved  integer := 0;
BEGIN
  PERFORM edit.require_actor();
  IF NOT core.is_water(p_id) THEN
    RAISE EXCEPTION '只有水系能用「拆開」';
  END IF;
  PERFORM edit.check_version(p_id, p_base);
  SELECT * INTO f FROM core.feature WHERE id = p_id;
  IF f.status = 'merged' THEN
    RAISE EXCEPTION '這一筆已經被合併，不能拆開';
  END IF;
  IF p_take IS NULL OR jsonb_typeof(p_take) <> 'array' OR jsonb_array_length(p_take) = 0 THEN
    RAISE EXCEPTION '請在地圖上點要拆出去的線段或面塊';
  END IF;

  -- 新的一筆：名稱、分類、狀態、存在時間複製原本的（使用者決定：先複製再改）
  INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec)
  VALUES (f.name, f.status, f.exist_from, f.exist_from_prec, f.exist_to, f.exist_to_prec)
  RETURNING id INTO nid;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary)
  SELECT nid, type_code, is_primary FROM core.feature_class WHERE feature_id = p_id;

  FOR item IN SELECT * FROM jsonb_array_elements(p_take) LOOP
    gid := (item ->> 'geomId')::bigint;
    SELECT fg.role, fg.as_shape INTO grole, gshape FROM core.feature_geom fg
    WHERE fg.feature_id = p_id AND fg.geom_id = gid AND fg.role IN ('centerline', 'surface');
    IF grole IS NULL THEN
      RAISE EXCEPTION '形狀 % 不是這筆水系的線或面', gid;
    END IF;
    PERFORM edit.check_geom_version(gid, (item ->> 'version')::integer);
    SELECT * INTO g FROM core.geom WHERE id = gid;
    cur := g.geom;
    IF item ? 'geometry' AND item -> 'geometry' <> 'null'::jsonb THEN
      cur := ST_Transform(ST_SetSRID(ST_Force2D(ST_GeomFromGeoJSON(item ->> 'geometry')), 4326), 3826);
      cur := CASE WHEN grole = 'centerline' THEN edit.check_line(cur, '水系') ELSE ST_Multi(edit.check_area(cur, '水系')) END;
    END IF;
    cur := ST_Multi(cur);
    n := ST_NumGeometries(cur);
    SELECT array_agg(DISTINCT x ORDER BY x) INTO parts
    FROM jsonb_array_elements_text(COALESCE(item -> 'parts', '[]')) j(v), LATERAL (SELECT j.v::integer AS x) c;
    IF parts IS NULL OR parts[1] < 1 OR parts[array_upper(parts, 1)] > n THEN
      RAISE EXCEPTION '形狀 % 的段（塊）編號不對（共 % 段）', gid, n;
    END IF;
    IF cardinality(parts) = n THEN
      -- 全部拿走：連結整個搬過去（有切斷時先存切斷後的形狀）
      IF edit.geom_moved(g.geom, cur) THEN
        UPDATE core.geom SET geom = cur, method_code = 'manual_digitize' WHERE id = gid;
      END IF;
      UPDATE core.feature_geom SET feature_id = nid WHERE feature_id = p_id AND geom_id = gid;
    ELSE
      SELECT ST_Multi(ST_Collect(ST_GeometryN(cur, i) ORDER BY i)) INTO take FROM unnest(parts) i;
      SELECT ST_Multi(ST_Collect(ST_GeometryN(cur, i) ORDER BY i)) INTO rest
      FROM generate_series(1, n) i WHERE NOT (i = ANY (parts));
      UPDATE core.geom SET geom = rest, method_code = 'manual_digitize' WHERE id = gid;
      INSERT INTO core.geom (geom, source_code, method_code) VALUES (take, g.source_code, 'manual_digitize') RETURNING id INTO ngid;
      -- 0049：拆出去的那幾段沿用原本的「單線」標記
      INSERT INTO core.feature_geom (feature_id, geom_id, role, as_shape) VALUES (nid, ngid, grole, gshape);
    END IF;
    moved := moved + 1;
  END LOOP;

  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND role IN ('centerline', 'surface')) THEN
    RAISE EXCEPTION '全部都拆出去了，原本那一筆會沒有形狀：要改名稱或分類，直接改原本那一筆';
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (nid, p_id, 'split_from', core.today_tw(), 'confirmed');
  PERFORM edit.bump_version(p_id);
  RETURN nid;
END
$$;

-- ============================================================
-- 10. 既有資料：交通、水系的圖徵沒有任何面時，它的中心線標為單線（使用者 2026-10-23：直接做，不先確認筆數）
--     有面的不標（水利署河川有河道面、道路由路寬推出了道路面）。各類筆數寫在 NOTICE，部署紀錄看得到
-- ============================================================
DO $$
DECLARE counts jsonb; r record; n_all int := 0;
BEGIN
  -- 改資料的 WITH 只能在最上層（不能放在 FOR … IN 的查詢裡）：先改、把各分類的筆數收進 jsonb，再逐一印出
  WITH u AS (
    UPDATE core.feature_geom fg SET as_shape = true
    FROM core.feature_class pc
    WHERE pc.feature_id = fg.feature_id AND pc.is_primary AND split_part(pc.type_code, '.', 1) IN ('TRN', 'WTR')
      AND fg.role = 'centerline' AND NOT fg.as_shape
      AND NOT EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = fg.feature_id AND s.role = 'surface')
    RETURNING pc.type_code
  )
  SELECT COALESCE(jsonb_object_agg(type_code, n), '{}') INTO counts
  FROM (SELECT type_code, count(*) AS n FROM u GROUP BY type_code) c;
  FOR r IN SELECT e.key AS code, t.name_zh, e.value::int AS n
           FROM jsonb_each(counts) e LEFT JOIN core.feature_type t ON t.code = e.key ORDER BY e.key LOOP
    RAISE NOTICE '0049 標為單線：% %：% 條', r.code, r.name_zh, r.n;
    n_all := n_all + r.n;
  END LOOP;
  RAISE NOTICE '0049 標為單線：共 % 條中心線', n_all;
END $$;

-- ============================================================
-- 11. 新函式收回 PUBLIC（CLAUDE.md 第一節「改權限」）
-- ============================================================
REVOKE ALL ON FUNCTION edit.line_ends_changed(geometry, geometry, numeric) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.add_water_geom(bigint, text, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.split_water(bigint, integer, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.split_water(bigint, integer, jsonb) TO fgis_app;
