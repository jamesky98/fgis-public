-- 0076 通用的形狀操作（全面整合 U3；決策紀錄第 34 條「U3 開工前的決定」，使用者 2026-11-03）
--
-- 形狀操作依點線面，不依種類：線都能截斷、接合、拆開、併成多塊；面都能合併面、併成多塊、拆開（反轉在編輯頁算好、照一般改形狀存）。
-- 以「圖徵＋形狀」指定對象（同一個形狀可以共用在好幾筆底下；新圖層同一角色可以好幾個，0074）。
--
-- 1. edit.shape_cut、edit.shape_join、edit.shape_merge_area、edit.shape_collect、edit.shape_split：本體照水系、建物的
--    edit.cut_water_line、join_water_lines、merge_areas、collect_areas／collect_water_lines、split_water（0059、0068、0069），
--    差在：對象是指定的那個形狀（不是「這一筆的那一種角色」）；角色要是線或面；跨兩筆的要同一個主要分類、同一角色（使用者決定）；
--    同一筆的兩個面也能合併、兩條線也能接合（新圖層同一角色可以好幾個）。
--    只有改走通用編輯的才能用（edit.require_generic，U4～U6 各類搬過來時打開）；水系、建物照舊用原本的函式，搬過來時改用這一套、拿掉舊的。
-- 2. 併成多塊依角色數量規則（使用者決定）：保留那筆這個角色還有空位（core.type_role_rule 的最多）就把形狀搬過去、成為另一個獨立形狀；
--    沒有空位就照舊收進同一個 Multi。
-- 3. edit.merge_into（0059；Merge 時被合併那筆的其他形狀）也依角色數量規則：有空位就搬過去，沒有才聯集（原本是有同一種就聯集）。
--    建物、水系最多 1 個，結果與原本相同（冒煙測試第 181、199、227、228 項照舊）。
--
-- 改壞開關（冒煙測試檔頭）：shape_room_off、shape_main_any、shape_cut_no_clone、shape_join_gap_ignored、shape_collect_touch_ok（第 236 項）；
-- generic_gate_open 也讓第 236 項變紅。

SET LOCAL fgis.source = 'seed:0076';
SET LOCAL fgis.reason = '0076 通用的形狀操作（全面整合 U3，決策紀錄第 34 條）';

-- ============================================================
-- 1. 共用
-- ============================================================
-- 這一筆的這個角色（同一單線標記）還能再放 p_extra 個嗎（core.type_role_rule 的最多；沒有規則＝不限）
CREATE OR REPLACE FUNCTION edit.role_room(p_id bigint, p_role text, p_as_shape boolean, p_extra integer DEFAULT 1) RETURNS boolean
LANGUAGE sql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT COALESCE(
    (SELECT r.max_n IS NULL
            OR (SELECT count(*) FROM core.feature_geom fg WHERE fg.feature_id = p_id AND fg.role = p_role AND fg.as_shape = p_as_shape) + p_extra <= r.max_n
     FROM core.type_role_rules((SELECT type_code FROM core.feature_class WHERE feature_id = p_id AND is_primary)) r
     WHERE r.role = p_role),
    true)   -- 改壞開關 shape_room_off
$$;
REVOKE ALL ON FUNCTION edit.role_room(bigint, text, boolean, integer) FROM PUBLIC;

-- 一筆的一個形狀（要改走通用編輯、不是已合併或重複）
CREATE OR REPLACE FUNCTION edit.shape_link(p_id bigint, p_gid bigint, p_what text) RETURNS core.feature_geom
LANGUAGE plpgsql AS $$
DECLARE l core.feature_geom%ROWTYPE;
BEGIN
  PERFORM edit.require_generic(p_id);
  SELECT fg.* INTO l FROM core.feature_geom fg WHERE fg.feature_id = p_id AND fg.geom_id = p_gid;
  IF NOT FOUND THEN
    RAISE EXCEPTION '形狀 % 不屬於圖徵 %，不能%', p_gid, p_id, p_what;
  END IF;
  IF (SELECT status FROM core.feature WHERE id = p_id) IN ('merged', 'duplicate') THEN
    RAISE EXCEPTION '這一筆已經被合併（或標為重複），不能%', p_what;
  END IF;
  RETURN l;
END
$$;
REVOKE ALL ON FUNCTION edit.shape_link(bigint, bigint, text) FROM PUBLIC;

-- 跨兩筆：同一個主要分類（使用者決定）；結束的不能合
CREATE OR REPLACE FUNCTION edit.shape_pair_check(p_a bigint, p_b bigint, p_what text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE bad text;
BEGIN
  IF split_part((SELECT type_code FROM core.feature_class WHERE feature_id = p_a AND is_primary), '.', 1)
     IS DISTINCT FROM split_part((SELECT type_code FROM core.feature_class WHERE feature_id = p_b AND is_primary), '.', 1) THEN   -- 改壞開關 shape_main_any
    RAISE EXCEPTION '%只能對同一個主要分類的圖徵做（例如界線和界線）', p_what;
  END IF;
  SELECT string_agg(format('「%s」（%s）', COALESCE(f.name, '#' || f.id), s.name_zh), '、') INTO bad
  FROM core.feature f JOIN ref.feature_status s ON s.code = f.status
  WHERE f.id IN (p_a, p_b) AND f.status IN ('merged', 'duplicate', 'demolished');
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '%已經結束，不能%', bad, p_what;
  END IF;
END
$$;
REVOKE ALL ON FUNCTION edit.shape_pair_check(bigint, bigint, text) FROM PUBLIC;

-- 兩筆的版本號依 id 順序比對（上鎖的順序一致，不會互卡）；同一筆只比一次
CREATE OR REPLACE FUNCTION edit.check_versions(p_a bigint, p_a_base integer, p_b bigint, p_b_base integer) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_a = p_b THEN
    PERFORM edit.check_version(p_a, p_a_base);
    RETURN;
  END IF;
  PERFORM edit.check_version(LEAST(p_a, p_b), CASE WHEN p_a < p_b THEN p_a_base ELSE p_b_base END);
  PERFORM edit.check_version(GREATEST(p_a, p_b), CASE WHEN p_a < p_b THEN p_b_base ELSE p_a_base END);
END
$$;
REVOKE ALL ON FUNCTION edit.check_versions(bigint, integer, bigint, integer) FROM PUBLIC;

-- ============================================================
-- 2. Merge 時被合併那筆的其他形狀：依角色數量規則（0059 的本體）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.merge_into(p_keep bigint, p_drop bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  today date := core.today_tw();
  l     record;
  kg    bigint;
BEGIN
  IF EXISTS (SELECT 1 FROM core.feature_relation WHERE to_feature = p_drop AND rel_type = 'grouped_in' AND valid_to IS NULL) THEN
    RAISE EXCEPTION '「%」底下還有 Group 的子圖徵，不能合併掉：先把子圖徵歸到別的父圖徵',
      COALESCE((SELECT name FROM core.feature WHERE id = p_drop), '#' || p_drop);
  END IF;
  FOR l IN SELECT fg.geom_id, fg.role, fg.as_shape FROM core.feature_geom fg WHERE fg.feature_id = p_drop ORDER BY fg.role, fg.geom_id LOOP
    -- 形狀的分類是被合併那筆的屬性，不帶過來
    DELETE FROM core.feature_geom_class WHERE feature_id = p_drop AND geom_id = l.geom_id;
    kg := NULL;
    SELECT fg.geom_id INTO kg FROM core.feature_geom fg WHERE fg.feature_id = p_keep AND fg.role = l.role AND fg.as_shape = l.as_shape
    ORDER BY fg.geom_id LIMIT 1;
    -- 0076：保留那筆這個角色還有空位（角色數量規則；出入口、新圖層不限）就直接搬過去
    IF l.role = 'entrance' OR kg IS NULL OR edit.role_room(p_keep, l.role, l.as_shape) THEN
      UPDATE core.feature_geom SET feature_id = p_keep, type_code = NULL WHERE feature_id = p_drop AND geom_id = l.geom_id;
    ELSIF l.role IN ('centerline', 'surface', 'site', 'footprint') THEN
      PERFORM core.note_dissolved(kg, l.geom_id, p_drop, 'Merge：接合不同筆');
      UPDATE core.geom
      SET geom = core.dissolve_shapes(l.role, ARRAY[geom, (SELECT x.geom FROM core.geom x WHERE x.id = l.geom_id)]),
          method_code = 'manual_digitize'
      WHERE id = kg;
      DELETE FROM core.feature_geom WHERE feature_id = p_drop AND geom_id = l.geom_id;
    ELSE
      -- 主點：保留那筆已經有，被合併那筆的不留
      DELETE FROM core.feature_geom WHERE feature_id = p_drop AND geom_id = l.geom_id;
    END IF;
  END LOOP;
  -- 被合併那筆自己的關係、保留那筆指向它的關係結束；建立「合併至」
  UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
  WHERE (from_feature = p_drop OR (from_feature = p_keep AND to_feature = p_drop)) AND valid_to IS NULL;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (p_drop, p_keep, 'merged_into', today, 'confirmed');
  UPDATE core.feature SET status = 'merged', exist_to = COALESCE(exist_to, today),
                          exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
  WHERE id = p_drop;
END
$$;

-- ============================================================
-- 3. 截斷線：斷點之後那段變成新的一筆（複製屬性，「拆自」連回）——edit.cut_water_line（0059）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.shape_cut(p_id bigint, p_gid bigint, p_base integer, p_keep geometry, p_take geometry)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  l    core.feature_geom%ROWTYPE;
  og   geometry;
  kg   geometry;
  tg   geometry;
  tol  numeric := GREATEST(core.setting_value('edit.shared_vertex_m'), core.setting_value('edit.geom_moved_m'));
  nid  bigint;
  ngid bigint;
BEGIN
  PERFORM edit.require_actor();
  l := edit.shape_link(p_id, p_gid, '截斷');
  IF l.role <> 'centerline' THEN
    RAISE EXCEPTION '只有線能截斷';
  END IF;
  PERFORM 1 FROM core.feature WHERE id = p_id FOR NO KEY UPDATE;   -- 要複製它的屬性，先鎖住
  PERFORM edit.check_geom_version(p_gid, p_base);
  SELECT geom INTO og FROM core.geom WHERE id = p_gid;
  kg := edit.check_line(p_keep, '截斷後留下的那條線');
  tg := edit.check_line(p_take, '截斷出來的那條線');
  IF ST_HausdorffDistance(ST_Collect(kg, tg), og) > tol
     OR abs(ST_Length(kg) + ST_Length(tg) - ST_Length(og)) > tol THEN
    RAISE EXCEPTION '截斷後的兩條線和原本的線對不起來（截斷時不能改形狀；請重新載入後再截斷）';
  END IF;
  UPDATE core.geom SET geom = kg, method_code = 'manual_digitize' WHERE id = p_gid;
  nid := edit.clone_feature(p_id);   -- 改壞開關 shape_cut_no_clone
  INSERT INTO core.geom (geom, source_code, method_code)
  SELECT tg, g.source_code, 'manual_digitize' FROM core.geom g WHERE g.id = p_gid
  RETURNING id INTO ngid;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom, max_zoom, src, as_shape, type_code)
  VALUES (nid, ngid, 'centerline', l.min_zoom, l.max_zoom, l.src, l.as_shape, l.type_code);
  INSERT INTO core.feature_geom_class (feature_id, geom_id, type_code)
  SELECT nid, ngid, type_code FROM core.feature_geom_class WHERE feature_id = p_id AND geom_id = p_gid;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (nid, p_id, 'split_from', core.today_tw(), 'confirmed');
  PERFORM edit.bump_version(p_id);
  RETURN nid;
END
$$;

-- ============================================================
-- 4. 接合兩條線（端點接在一起）——edit.join_water_lines（0059）。不同筆＝Merge（後選那筆改為已合併）；同一筆的兩條線也可以
-- ============================================================
CREATE OR REPLACE FUNCTION edit.shape_join(p_fa bigint, p_a bigint, p_a_base integer, p_fb bigint, p_b bigint, p_b_base integer,
                                           p_geom geometry, p_keep_base integer, p_drop_base integer)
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
  g   geometry;
  sv  numeric := core.setting_value('edit.shared_vertex_m');
  tol numeric := GREATEST(core.setting_value('edit.shared_vertex_m'), core.setting_value('edit.geom_moved_m'));
  gap float8;
BEGIN
  PERFORM edit.require_actor();
  IF p_a IS NULL OR p_b IS NULL OR p_a = p_b THEN
    RAISE EXCEPTION '請選另一條線來接合';
  END IF;
  la := edit.shape_link(p_fa, p_a, '接合');
  lb := edit.shape_link(p_fb, p_b, '接合');
  IF la.role <> 'centerline' OR lb.role <> 'centerline' THEN
    RAISE EXCEPTION '只有線能接合';
  END IF;
  IF p_fa <> p_fb THEN
    PERFORM edit.shape_pair_check(p_fa, p_fb, '接合');
  END IF;
  PERFORM edit.check_versions(p_fa, p_keep_base, p_fb, p_drop_base);
  PERFORM edit.check_geom_version(LEAST(p_a, p_b), CASE WHEN p_a < p_b THEN p_a_base ELSE p_b_base END);
  PERFORM edit.check_geom_version(GREATEST(p_a, p_b), CASE WHEN p_a < p_b THEN p_b_base ELSE p_a_base END);
  SELECT geom INTO ga FROM core.geom WHERE id = p_a;
  SELECT geom INTO gb FROM core.geom WHERE id = p_b;
  SELECT min(ST_Distance(x.p, y.p)) INTO gap
  FROM (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(ga) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(ga) d) x
  CROSS JOIN (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(gb) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(gb) d) y;
  IF gap IS NULL OR gap > sv THEN   -- 改壞開關 shape_join_gap_ignored
    RAISE EXCEPTION '兩條線的端點沒有接在一起（最近相距 % m，要在 % m 以內）：先把端點拖到一起（吸附）再接合', round(gap::numeric, 3), sv;
  END IF;
  g := edit.check_line(p_geom, '接合後的線');
  IF ST_NumGeometries(g) <> ST_NumGeometries(ga) + ST_NumGeometries(gb) - 1 THEN
    RAISE EXCEPTION '接合後應該是 % 段（現在 % 段）：請重新載入後再接合', ST_NumGeometries(ga) + ST_NumGeometries(gb) - 1, ST_NumGeometries(g);
  END IF;
  IF ST_HausdorffDistance(g, ST_Collect(ga, gb)) > tol
     OR abs(ST_Length(g) - ST_Length(ga) - ST_Length(gb)) > tol THEN
    RAISE EXCEPTION '接合後的線和原本的兩條對不起來（接合時不能改形狀；請重新載入後再接合）';
  END IF;
  PERFORM core.note_dissolved(p_a, p_b, p_fb, '接合');
  UPDATE core.geom SET geom = g, method_code = 'manual_digitize' WHERE id = p_a;
  DELETE FROM core.feature_geom WHERE feature_id = p_fb AND geom_id = p_b;
  IF p_fa <> p_fb THEN
    PERFORM edit.merge_into(p_fa, p_fb);
    PERFORM edit.bump_version(p_fa);
  ELSE
    PERFORM edit.bump_version(p_fa, true);   -- 同一筆少了一個形狀
  END IF;
END
$$;

-- ============================================================
-- 5. 合併面（相接的兩個面 dissolve 成一個）——edit.merge_areas（0068、0069）。不同筆＝Merge；同一筆的兩個面也可以
-- ============================================================
CREATE OR REPLACE FUNCTION edit.shape_merge_area(p_fk bigint, p_k bigint, p_k_base integer, p_fd bigint, p_d bigint, p_d_base integer)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  lk  core.feature_geom%ROWTYPE;
  ld  core.feature_geom%ROWTYPE;
  ka  geometry;
  da  geometry;
  g   geometry;
  tol numeric := core.setting_value('edit.shared_vertex_m');
  n   integer := 0;
BEGIN
  PERFORM edit.require_actor();
  IF p_k = p_d THEN
    RAISE EXCEPTION '請選另一個面來合併';
  END IF;
  lk := edit.shape_link(p_fk, p_k, '合併面');
  ld := edit.shape_link(p_fd, p_d, '合併面');
  IF lk.role NOT IN ('surface', 'site', 'footprint') OR lk.role <> ld.role THEN
    RAISE EXCEPTION '合併面只能合同一種的面';
  END IF;
  IF p_fk <> p_fd THEN
    PERFORM edit.shape_pair_check(p_fk, p_fd, '合併面');
  END IF;
  PERFORM edit.check_versions(p_fk, p_k_base, p_fd, p_d_base);
  SELECT geom INTO ka FROM core.geom WHERE id = p_k;
  SELECT geom INTO da FROM core.geom WHERE id = p_d;
  IF NOT ST_DWithin(ka, da, tol) THEN
    RAISE EXCEPTION '兩個面沒有相接（最近相距 % m，要在 % m 以內）：沒有相接的要用「併成多塊」', round(ST_Distance(ka, da)::numeric, 3), tol;
  END IF;
  -- 吸附後聯集；塊數沒有變少＝只碰到一點（或一條縫以外沒有接上）
  g := core.dissolve_shapes(lk.role, ARRAY[ka, ST_Snap(da, ka, tol)]);
  IF ST_NumGeometries(g) >= ST_NumGeometries(ka) + ST_NumGeometries(da) THEN
    RAISE EXCEPTION '兩個面只碰到一點、沒有共用的邊：沒有相接的要用「併成多塊」';
  END IF;
  IF NOT ST_IsValid(g) THEN
    RAISE EXCEPTION '合併後的面無效（%）：請先把兩個面的共用邊對齊（吸附）再合併', ST_IsValidReason(g);
  END IF;
  PERFORM core.note_dissolved(p_k, p_d, p_fd, 'Merge：合併面');
  UPDATE core.geom SET geom = g, method_code = 'manual_digitize' WHERE id = p_k;
  DELETE FROM core.feature_geom WHERE feature_id = p_fd AND geom_id = p_d;
  IF p_fk <> p_fd THEN
    n := edit.redirect_incoming(p_fk, p_fd);
    PERFORM edit.merge_into(p_fk, p_fd);
    PERFORM edit.bump_version(p_fk);
  ELSE
    PERFORM edit.bump_version(p_fk, true);
  END IF;
  RETURN n;
END
$$;

-- ============================================================
-- 6. 併成多塊（不相接的兩筆收成一筆）——collect_areas、collect_water_lines（0069）。
--    保留那筆這個角色還有空位就搬過去成為另一個形狀，沒有空位就收進同一個 Multi（使用者決定：依角色數量規則）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.shape_collect(p_fk bigint, p_k bigint, p_k_base integer, p_fd bigint, p_d bigint, p_d_base integer)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  lk  core.feature_geom%ROWTYPE;
  ld  core.feature_geom%ROWTYPE;
  ka  geometry;
  da  geometry;
  g   geometry;
  sv  numeric := core.setting_value('edit.shared_vertex_m');
  gap float8;
  n   integer;
BEGIN
  PERFORM edit.require_actor();
  IF p_fk = p_fd THEN
    RAISE EXCEPTION '請選另一筆來併成多塊（同一筆的形狀已經在一起了）';
  END IF;
  lk := edit.shape_link(p_fk, p_k, '併成多塊');
  ld := edit.shape_link(p_fd, p_d, '併成多塊');
  IF lk.role NOT IN ('centerline', 'surface', 'site', 'footprint') OR lk.role <> ld.role THEN
    RAISE EXCEPTION '併成多塊只能收同一種的線或面';
  END IF;
  PERFORM edit.shape_pair_check(p_fk, p_fd, '併成多塊');
  PERFORM edit.check_versions(p_fk, p_k_base, p_fd, p_d_base);
  SELECT geom INTO ka FROM core.geom WHERE id = p_k;
  SELECT geom INTO da FROM core.geom WHERE id = p_d;
  IF lk.role = 'centerline' THEN
    SELECT min(ST_Distance(x.p, y.p)) INTO gap
    FROM (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(ka) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(ka) d) x
    CROSS JOIN (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(da) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(da) d) y;
    IF gap <= sv THEN   -- 改壞開關 shape_collect_touch_ok
      RAISE EXCEPTION '兩條線的端點接在一起（相距 % m）：頭尾相接的要用「接合」', round(gap::numeric, 3);
    END IF;
  ELSIF ST_DWithin(ka, da, sv) THEN
    RAISE EXCEPTION '兩個面相接（或相距不到 % m）：相接的要用「合併面」', sv;
  END IF;
  IF edit.role_room(p_fk, ld.role, ld.as_shape) THEN
    -- 有空位：搬過去成為另一個形狀（形狀的分類是被合併那筆的屬性，不帶過來）
    DELETE FROM core.feature_geom_class WHERE feature_id = p_fd AND geom_id = p_d;
    UPDATE core.feature_geom SET feature_id = p_fk, type_code = NULL WHERE feature_id = p_fd AND geom_id = p_d;
  ELSE
    g := ST_Multi(ST_Collect(ARRAY(SELECT (ST_Dump(x)).geom FROM unnest(ARRAY[ka, da]) x)));
    IF NOT ST_IsValid(g) THEN
      RAISE EXCEPTION '併成多塊後的形狀無效（%）', ST_IsValidReason(g);
    END IF;
    PERFORM core.note_dissolved(p_k, p_d, p_fd, 'Merge：併成多塊');
    UPDATE core.geom SET geom = g, method_code = 'manual_digitize' WHERE id = p_k;
    DELETE FROM core.feature_geom WHERE feature_id = p_fd AND geom_id = p_d;
  END IF;
  n := edit.redirect_incoming(p_fk, p_fd);
  PERFORM edit.merge_into(p_fk, p_fd);
  PERFORM edit.bump_version(p_fk);
  RETURN n;
END
$$;

-- ============================================================
-- 7. 拆開：選的段（塊）變成新的一筆（複製屬性，「拆自」連回）——edit.split_water（0059）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.shape_split(p_id bigint, p_base integer, p_take jsonb)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  nid    bigint;
  item   jsonb;
  gid    bigint;
  glink  core.feature_geom%ROWTYPE;
  g      core.geom%ROWTYPE;
  cur    geometry;
  n      integer;
  parts  integer[];
  take   geometry;
  rest   geometry;
  ngid   bigint;
BEGIN
  PERFORM edit.require_actor();
  PERFORM edit.require_generic(p_id);
  PERFORM edit.check_version(p_id, p_base);
  IF (SELECT status FROM core.feature WHERE id = p_id) IN ('merged', 'duplicate') THEN
    RAISE EXCEPTION '這一筆已經被合併（或標為重複），不能拆開';
  END IF;
  IF p_take IS NULL OR jsonb_typeof(p_take) <> 'array' OR jsonb_array_length(p_take) = 0 THEN
    RAISE EXCEPTION '請在地圖上點要拆出去的線段或面塊';
  END IF;
  IF (SELECT count(*) <> count(DISTINCT e ->> 'geomId') FROM jsonb_array_elements(p_take) e) THEN
    RAISE EXCEPTION '同一條線（同一個面）只能列一次：要拆出去的段（塊）請放在同一項的 parts 裡';
  END IF;
  nid := edit.clone_feature(p_id);
  FOR item IN SELECT * FROM jsonb_array_elements(p_take) LOOP
    gid := (item ->> 'geomId')::bigint;
    SELECT fg.* INTO glink FROM core.feature_geom fg
    WHERE fg.feature_id = p_id AND fg.geom_id = gid AND fg.role IN ('centerline', 'surface', 'site', 'footprint');
    IF NOT FOUND THEN
      RAISE EXCEPTION '形狀 % 不是這一筆的線或面', gid;
    END IF;
    PERFORM edit.check_geom_version(gid, (item ->> 'version')::integer);
    SELECT * INTO g FROM core.geom WHERE id = gid;
    cur := g.geom;
    IF item ? 'geometry' AND item -> 'geometry' <> 'null'::jsonb THEN
      cur := edit.check_shape(ST_SetSRID(ST_GeomFromGeoJSON(item ->> 'geometry'), 4326), glink.role);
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
      UPDATE core.feature_geom_class SET feature_id = nid WHERE feature_id = p_id AND geom_id = gid;
    ELSE
      SELECT ST_Multi(ST_Collect(ST_GeometryN(cur, i) ORDER BY i)) INTO take FROM unnest(parts) i;
      SELECT ST_Multi(ST_Collect(ST_GeometryN(cur, i) ORDER BY i)) INTO rest
      FROM generate_series(1, n) i WHERE NOT (i = ANY (parts));
      UPDATE core.geom SET geom = rest, method_code = 'manual_digitize' WHERE id = gid;
      INSERT INTO core.geom (geom, source_code, method_code) VALUES (take, g.source_code, 'manual_digitize') RETURNING id INTO ngid;
      INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom, max_zoom, src, as_shape, type_code)
      VALUES (nid, ngid, glink.role, glink.min_zoom, glink.max_zoom, glink.src, glink.as_shape, glink.type_code);
      INSERT INTO core.feature_geom_class (feature_id, geom_id, type_code)
      SELECT nid, ngid, type_code FROM core.feature_geom_class WHERE feature_id = p_id AND geom_id = gid;
    END IF;
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN
    RAISE EXCEPTION '全部都拆出去了，原本那一筆會沒有形狀：要改名稱或分類，直接改原本那一筆';
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (nid, p_id, 'split_from', core.today_tw(), 'confirmed');
  PERFORM edit.bump_version(p_id, true);
  RETURN nid;
END
$$;

-- ============================================================
-- 8. 權限：只給後端
-- ============================================================
REVOKE ALL ON FUNCTION edit.shape_cut(bigint, bigint, integer, geometry, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.shape_join(bigint, bigint, integer, bigint, bigint, integer, geometry, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.shape_merge_area(bigint, bigint, integer, bigint, bigint, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.shape_collect(bigint, bigint, integer, bigint, bigint, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.shape_split(bigint, integer, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.shape_cut(bigint, bigint, integer, geometry, geometry) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.shape_join(bigint, bigint, integer, bigint, bigint, integer, geometry, integer, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.shape_merge_area(bigint, bigint, integer, bigint, bigint, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.shape_collect(bigint, bigint, integer, bigint, bigint, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.shape_split(bigint, integer, jsonb) TO fgis_app;
