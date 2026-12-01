-- 0069 併成多塊、建物的拆開（22-4b 第二步；使用者 2026-11-01 決定分兩步，決策紀錄第 31 條）
--
-- 決策紀錄第 26 條 2026-10-29 補充：併成多塊＝各塊原樣收進同一個 Multi 幾何、不 dissolve；兩筆→一筆（另一筆已合併、記「合併至」）；
-- 用在同一個東西、分開沒有相接、每塊沒有自己的屬性（綠川暗渠斷開的兩段、被馬路切開的校區）。相接的擋下，提示用 Merge。
-- 1. edit.redirect_incoming(保留, 被合併)：坐落於、重複於被合併那筆的改指向保留那筆（0068 合併面的那一段抽出來，兩邊共用一份）。
-- 2. edit.merge_areas：本體複製自 0068，搬關係改呼叫 1。
-- 3. edit.collect_areas(保留, 版本, 被合併, 版本)：建物和建物、水系面和水系面。兩個面相距在共端點容許距離（edit.shared_vertex_m）以內
--    （相接、重疊、只差一條縫）的擋下，提示用「合併面」——共用邊的 MultiPolygon 是無效幾何。坐落於照合併面搬。
-- 4. edit.collect_water_lines(這條線, 版本, 另一條線, 版本, 保留水系的版本, 被合併水系的版本)：只做不同筆（同一筆就是「加一段」）。
--    兩條線的端點相距在共端點容許距離以內的擋下，提示用「接合」。參數同 edit.join_water_lines（形狀 id 與形狀版本號＋兩筆水系的版本號）。
-- 5. edit.split_building(建物, 版本, 塊的編號)：多塊的建物選幾塊變成新的一筆（照水系的拆開：edit.clone_feature 複製屬性、
--    「拆自」連回原本那筆）。坐落於這棟的地標留在原本那筆（同水系的拆開：其他關係不搬）。全部拿走、只有一塊的擋下。
-- 其餘（已結束的不能動、兩筆版本號都比對、被合併那筆的其他形狀與關係）照 edit.merge_into（0059）。
--
-- 改壞開關（冒煙測試檔頭）：collect_touching_ok、collect_line_touching_ok、collect_no_move_located（第 228 項）、
-- split_building_take_all_ok、split_building_no_copy（第 229 項）；merge_area_no_move_located 改成改壞共用的 edit.redirect_incoming。

SET LOCAL fgis.source = 'seed:0069';
SET LOCAL fgis.reason = '0069 併成多塊、建物的拆開（22-4b 第二步）';

-- ============================================================
-- 1. 被合併那筆的「坐落於」「重複於」改指向保留那筆（舊的結束、留歷史；保留那筆已經有就不重複建）。回傳搬了幾筆坐落於
-- ============================================================
CREATE OR REPLACE FUNCTION edit.redirect_incoming(p_keep bigint, p_drop bigint) RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE
  today date := core.today_tw();
  n     integer;
BEGIN
  WITH ended AS (
    UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
    WHERE to_feature = p_drop AND rel_type IN ('located_in', 'duplicate_of') AND valid_to IS NULL AND from_feature <> p_keep
    RETURNING from_feature, rel_type, review_status, evidence
  ), ins AS (
    INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status, evidence)
    SELECT e.from_feature, p_keep, e.rel_type, today, e.review_status, e.evidence
    FROM ended e
    WHERE NOT EXISTS (SELECT 1 FROM core.feature_relation x
                      WHERE x.from_feature = e.from_feature AND x.to_feature = p_keep AND x.rel_type = e.rel_type AND x.valid_to IS NULL)
    RETURNING rel_type
  )
  SELECT count(*) FILTER (WHERE rel_type = 'located_in') INTO n FROM ended;
  RETURN n;
END
$$;

-- 跨兩筆的面操作共用的前置檢查：同一種、沒有結束、兩筆版本號（依 id 順序上鎖）。回傳角色（footprint／surface）
CREATE OR REPLACE FUNCTION edit.area_pair_role(p_keep bigint, p_keep_base integer, p_drop bigint, p_drop_base integer, p_what text) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE r text; bad text;
BEGIN
  IF p_keep IS NULL OR p_drop IS NULL OR p_keep = p_drop THEN
    RAISE EXCEPTION '請選另一筆來%', p_what;
  END IF;
  r := CASE WHEN core.is_building(p_keep) AND core.is_building(p_drop) THEN 'footprint'
            WHEN core.is_water(p_keep) AND core.is_water(p_drop) THEN 'surface' END;
  IF r IS NULL THEN
    RAISE EXCEPTION '%只能合同一種：建物和建物、水系和水系', p_what;
  END IF;
  SELECT string_agg(format('「%s」（%s）', COALESCE(f.name, '#' || f.id), s.name_zh), '、') INTO bad
  FROM core.feature f JOIN ref.feature_status s ON s.code = f.status
  WHERE f.id IN (p_keep, p_drop) AND f.status IN ('merged', 'duplicate', 'demolished');
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '%已經結束，不能%', bad, p_what;
  END IF;
  PERFORM edit.check_version(LEAST(p_keep, p_drop), CASE WHEN p_keep < p_drop THEN p_keep_base ELSE p_drop_base END);
  PERFORM edit.check_version(GREATEST(p_keep, p_drop), CASE WHEN p_keep < p_drop THEN p_drop_base ELSE p_keep_base END);
  RETURN r;
END
$$;

-- ============================================================
-- 2. 合併面（0068 的本體）：前置檢查改用 edit.area_pair_role、搬關係改用 edit.redirect_incoming，其餘不變
-- ============================================================
CREATE OR REPLACE FUNCTION edit.merge_areas(p_keep bigint, p_keep_base integer, p_drop bigint, p_drop_base integer)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  r     text;
  what  text;
  kg    bigint;
  dg    bigint;
  ka    geometry;
  da    geometry;
  g     geometry;
  tol   numeric := core.setting_value('edit.shared_vertex_m');
  n     integer;
BEGIN
  PERFORM edit.require_actor();
  r := edit.area_pair_role(p_keep, p_keep_base, p_drop, p_drop_base, '合併面');
  what := CASE r WHEN 'footprint' THEN '建物面' ELSE '河道面' END;
  SELECT fg.geom_id, g0.geom INTO kg, ka FROM core.feature_geom fg JOIN core.geom g0 ON g0.id = fg.geom_id
  WHERE fg.feature_id = p_keep AND fg.role = r AND NOT fg.as_shape;
  SELECT fg.geom_id, g0.geom INTO dg, da FROM core.feature_geom fg JOIN core.geom g0 ON g0.id = fg.geom_id
  WHERE fg.feature_id = p_drop AND fg.role = r AND NOT fg.as_shape;
  IF kg IS NULL OR dg IS NULL THEN
    RAISE EXCEPTION '「%」沒有%，不能合併面', COALESCE((SELECT name FROM core.feature WHERE id = CASE WHEN kg IS NULL THEN p_keep ELSE p_drop END),
                                                   '#' || CASE WHEN kg IS NULL THEN p_keep ELSE p_drop END), what;
  END IF;
  IF NOT ST_DWithin(ka, da, tol) THEN
    RAISE EXCEPTION '兩個%沒有相接（最近相距 % m，要在 % m 以內）：沒有相接的要用「併成多塊」', what, round(ST_Distance(ka, da)::numeric, 3), tol;
  END IF;
  -- 吸附後聯集；塊數沒有變少＝只碰到一點（或一條縫以外沒有接上）
  g := core.dissolve_shapes(r, ARRAY[ka, ST_Snap(da, ka, tol)]);
  IF ST_NumGeometries(g) >= ST_NumGeometries(ka) + ST_NumGeometries(da) THEN
    RAISE EXCEPTION '兩個%只碰到一點、沒有共用的邊：沒有相接的要用「併成多塊」', what;
  END IF;
  IF NOT ST_IsValid(g) THEN
    RAISE EXCEPTION '合併後的%無效（%）：請先把兩個面的共用邊對齊（吸附）再合併', what, ST_IsValidReason(g);
  END IF;
  PERFORM core.note_dissolved(kg, dg, p_drop, 'Merge：合併面');
  UPDATE core.geom SET geom = g, method_code = 'manual_digitize' WHERE id = kg;
  DELETE FROM core.feature_geom WHERE feature_id = p_drop AND geom_id = dg;
  n := edit.redirect_incoming(p_keep, p_drop);
  PERFORM edit.merge_into(p_keep, p_drop);
  PERFORM edit.bump_version(p_keep);
  RETURN n;
END
$$;

-- ============================================================
-- 3. 併成多塊（面）：兩個面原樣收進保留那筆的 Multi，不聯集。相接（相距在容許距離內）的擋下，提示用合併面
-- ============================================================
CREATE OR REPLACE FUNCTION edit.collect_areas(p_keep bigint, p_keep_base integer, p_drop bigint, p_drop_base integer)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  r     text;
  what  text;
  kg    bigint;
  dg    bigint;
  ka    geometry;
  da    geometry;
  g     geometry;
  tol   numeric := core.setting_value('edit.shared_vertex_m');
  n     integer;
BEGIN
  PERFORM edit.require_actor();
  r := edit.area_pair_role(p_keep, p_keep_base, p_drop, p_drop_base, '併成多塊');
  what := CASE r WHEN 'footprint' THEN '建物面' ELSE '河道面' END;
  SELECT fg.geom_id, g0.geom INTO kg, ka FROM core.feature_geom fg JOIN core.geom g0 ON g0.id = fg.geom_id
  WHERE fg.feature_id = p_keep AND fg.role = r AND NOT fg.as_shape;
  SELECT fg.geom_id, g0.geom INTO dg, da FROM core.feature_geom fg JOIN core.geom g0 ON g0.id = fg.geom_id
  WHERE fg.feature_id = p_drop AND fg.role = r AND NOT fg.as_shape;
  IF kg IS NULL OR dg IS NULL THEN
    RAISE EXCEPTION '「%」沒有%，不能併成多塊', COALESCE((SELECT name FROM core.feature WHERE id = CASE WHEN kg IS NULL THEN p_keep ELSE p_drop END),
                                                     '#' || CASE WHEN kg IS NULL THEN p_keep ELSE p_drop END), what;
  END IF;
  IF ST_DWithin(ka, da, tol) THEN
    RAISE EXCEPTION '兩個%相接（或相距不到 % m）：相接的要用「合併面」', what, tol;
  END IF;
  g := ST_Multi(ST_Collect(ARRAY(SELECT (ST_Dump(x)).geom FROM unnest(ARRAY[ka, da]) x)));
  IF NOT ST_IsValid(g) THEN
    RAISE EXCEPTION '併成多塊後的%無效（%）', what, ST_IsValidReason(g);
  END IF;
  PERFORM core.note_dissolved(kg, dg, p_drop, 'Merge：併成多塊');
  UPDATE core.geom SET geom = g, method_code = 'manual_digitize' WHERE id = kg;
  DELETE FROM core.feature_geom WHERE feature_id = p_drop AND geom_id = dg;
  n := edit.redirect_incoming(p_keep, p_drop);
  PERFORM edit.merge_into(p_keep, p_drop);
  PERFORM edit.bump_version(p_keep);
  RETURN n;
END
$$;

-- ============================================================
-- 4. 併成多塊（水系線）：不同筆的兩條線收成一條 MultiLineString，不接起來。端點相接的擋下，提示用接合
-- ============================================================
CREATE OR REPLACE FUNCTION edit.collect_water_lines(p_a bigint, p_a_base integer, p_b bigint, p_b_base integer,
                                                    p_keep_base integer, p_drop_base integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  la  core.feature_geom%ROWTYPE;
  lb  core.feature_geom%ROWTYPE;
  ga  geometry;
  gb  geometry;
  sv  numeric := core.setting_value('edit.shared_vertex_m');
  gap float8;
BEGIN
  PERFORM edit.require_actor();
  IF p_a IS NULL OR p_b IS NULL OR p_a = p_b THEN
    RAISE EXCEPTION '請選另一條線來併成多塊';
  END IF;
  la := edit.water_line_link(p_a, '併成多塊');
  lb := edit.water_line_link(p_b, '併成多塊');
  IF la.feature_id = lb.feature_id THEN
    RAISE EXCEPTION '兩條線已經是同一筆水系：同一筆的線用「加一段」';
  END IF;
  PERFORM edit.check_version(LEAST(la.feature_id, lb.feature_id),
                             CASE WHEN la.feature_id < lb.feature_id THEN p_keep_base ELSE p_drop_base END);
  PERFORM edit.check_version(GREATEST(la.feature_id, lb.feature_id),
                             CASE WHEN la.feature_id < lb.feature_id THEN p_drop_base ELSE p_keep_base END);
  PERFORM edit.check_geom_version(LEAST(p_a, p_b), CASE WHEN p_a < p_b THEN p_a_base ELSE p_b_base END);
  PERFORM edit.check_geom_version(GREATEST(p_a, p_b), CASE WHEN p_a < p_b THEN p_b_base ELSE p_a_base END);
  SELECT geom INTO ga FROM core.geom WHERE id = p_a;
  SELECT geom INTO gb FROM core.geom WHERE id = p_b;
  SELECT min(ST_Distance(x.p, y.p)) INTO gap
  FROM (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(ga) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(ga) d) x
  CROSS JOIN (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(gb) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(gb) d) y;
  IF gap <= sv THEN
    RAISE EXCEPTION '兩條線的端點接在一起（相距 % m）：頭尾相接的要用「接合」', round(gap::numeric, 3);
  END IF;
  PERFORM core.note_dissolved(p_a, p_b, lb.feature_id, 'Merge：併成多塊');
  UPDATE core.geom SET geom = ST_Multi(ST_Collect(ARRAY(SELECT (ST_Dump(x)).geom FROM unnest(ARRAY[ga, gb]) x))),
                       method_code = 'manual_digitize'
  WHERE id = p_a;
  DELETE FROM core.feature_geom WHERE feature_id = lb.feature_id AND geom_id = p_b AND role = 'centerline';
  PERFORM edit.redirect_incoming(la.feature_id, lb.feature_id);
  PERFORM edit.merge_into(la.feature_id, lb.feature_id);
  PERFORM edit.bump_version(la.feature_id);
END
$$;

-- ============================================================
-- 5. 建物的拆開：多塊建物選幾塊（1 起算的編號）變成新的一筆
-- ============================================================
CREATE OR REPLACE FUNCTION edit.split_building(p_id bigint, p_base integer, p_parts integer[])
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  glink core.feature_geom%ROWTYPE;
  g     core.geom%ROWTYPE;
  cur   geometry;
  n     integer;
  parts integer[];
  nid   bigint;
  ngid  bigint;
BEGIN
  PERFORM edit.require_actor();
  IF NOT core.is_building(p_id) THEN
    RAISE EXCEPTION '只有建物能用這個拆開';
  END IF;
  PERFORM edit.check_version(p_id, p_base);
  IF (SELECT status FROM core.feature WHERE id = p_id) IN ('merged', 'duplicate', 'demolished') THEN
    RAISE EXCEPTION '這棟建物已經結束，不能拆開';
  END IF;
  SELECT fg.* INTO glink FROM core.feature_geom fg WHERE fg.feature_id = p_id AND fg.role = 'footprint';
  SELECT * INTO g FROM core.geom WHERE id = glink.geom_id;
  cur := ST_Multi(g.geom);
  n := ST_NumGeometries(cur);
  SELECT array_agg(DISTINCT x ORDER BY x) INTO parts FROM unnest(p_parts) x;
  IF parts IS NULL OR parts[1] < 1 OR parts[array_upper(parts, 1)] > n THEN
    RAISE EXCEPTION '請在地圖上點要拆出去的塊（這棟有 % 塊）', n;
  END IF;
  IF cardinality(parts) = n THEN
    RAISE EXCEPTION '全部都拆出去了，原本那一棟會沒有建物面：至少要留一塊';
  END IF;
  nid := edit.clone_feature(p_id);
  UPDATE core.geom SET geom = (SELECT ST_Multi(ST_Collect(ST_GeometryN(cur, i) ORDER BY i)) FROM generate_series(1, n) i WHERE NOT (i = ANY (parts))),
                       method_code = 'manual_digitize'
  WHERE id = g.id;
  INSERT INTO core.geom (geom, source_code, method_code)
  VALUES ((SELECT ST_Multi(ST_Collect(ST_GeometryN(cur, i) ORDER BY i)) FROM unnest(parts) i), g.source_code, 'manual_digitize')
  RETURNING id INTO ngid;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom, max_zoom, src, as_shape, type_code)
  VALUES (nid, ngid, 'footprint', glink.min_zoom, glink.max_zoom, glink.src, glink.as_shape, glink.type_code);
  INSERT INTO core.feature_geom_class (feature_id, geom_id, type_code)
  SELECT nid, ngid, type_code FROM core.feature_geom_class WHERE feature_id = p_id AND geom_id = g.id;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (nid, p_id, 'split_from', core.today_tw(), 'confirmed');
  PERFORM edit.bump_version(p_id);
  RETURN nid;
END
$$;

REVOKE ALL ON FUNCTION edit.redirect_incoming(bigint, bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.area_pair_role(bigint, integer, bigint, integer, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.collect_areas(bigint, integer, bigint, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.collect_water_lines(bigint, integer, bigint, integer, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.split_building(bigint, integer, integer[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.collect_areas(bigint, integer, bigint, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.collect_water_lines(bigint, integer, bigint, integer, integer, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.split_building(bigint, integer, integer[]) TO fgis_app;
