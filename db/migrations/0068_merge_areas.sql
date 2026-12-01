-- 0068 合併面：建物、水系面跨兩筆的 Merge（22-4b 第一步；使用者 2026-11-01 決定）
--
-- 決策紀錄第 26 條 2026-10-29 補充：Merge＝dissolve，共用的邊消失；兩筆→一筆（另一筆已合併、記「合併至」），彼此要相接或重疊。
-- 22-4b 分兩步（使用者選）：這一步只做合併面；併成多塊（不相接、收進 Multi）與建物的拆開在下一步。
-- 1. edit.merge_areas(保留, 保留的版本號, 被合併, 被合併的版本號)：先選的保留（同接合）。只合同一種——建物和建物（建物面 footprint）、
--    水系和水系（河道面 surface）；區塊不做跨兩筆（使用者選：區塊是地標的形狀，跨兩筆等於合併兩個地標，點不做 Merge）。
--    已結束的（已合併、重複、已消失）不能合。
-- 2. 相接的判斷與縫：被合併那筆的面先吸附（ST_Snap）到保留那筆，距離用共端點容許距離（系統參數 edit.shared_vertex_m）——
--    相鄰的面常差 1e-6 m 而不是剛好共邊，直接聯集會留細縫（CLAUDE.md 第三節）。吸附後聯集，塊數要比兩邊加起來少（真的接上了）；
--    只碰到一點、或離太遠的擋下，提示下一步的「併成多塊」。
-- 3. 坐落於被合併那棟的地標改坐落於保留那棟（使用者選）；被標為重複於被合併那筆的改成重複於保留那筆。舊的關係結束（不刪，留歷史），
--    保留那筆已經有同一筆的就不重複建。回傳搬了幾筆坐落於。
-- 4. 其餘照 edit.merge_into（0059）：被合併那筆的其他形狀（水系的中心線、主點）併進來、它自己的關係結束、改為已合併、記「合併至」；
--    它底下還有 Group 子圖徵時擋下。
-- 5. 完整性檢查（core.check_feature_integrity，0054 的本體）：已合併、而且已經沒有任何形狀的圖徵，跳過形狀相關的檢查（主分類照查）。
--    NAS 試跑第一次（2026-11-01）：被合併那棟的建物面拿掉後，延後到提交時的檢查擋下「建物圖徵必須恰好有一個建物面（目前 0 個）」——
--    Merge 規定被合併那筆不留形狀（決策紀錄第 26 條），與「建物恰好一個建物面」衝突；規則 A（跨主要分類的分類要掛在某個形狀上）同理。
--    水系的 Merge（0059 接合）沒有「恰好一個」的規則，所以之前沒遇到。
--
-- 改壞開關（冒煙測試檔頭）：merge_area_no_snap、merge_area_point_touch_ok、merge_area_no_move_located、merge_area_any_kind、
-- merged_needs_shapes（第 227 項）。

SET LOCAL fgis.source = 'seed:0068';
SET LOCAL fgis.reason = '0068 合併面（22-4b 第一步）';

-- 本體複製自 0054，只加 0068 那一段
CREATE OR REPLACE FUNCTION core.check_feature_integrity(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  n   integer;
  bad text;
  pt  text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature WHERE id = p_id) THEN
    RETURN;
  END IF;
  SELECT count(*), min(type_code) INTO n, pt FROM core.feature_class WHERE feature_id = p_id AND is_primary;
  IF n <> 1 THEN
    RAISE EXCEPTION '圖徵 % 必須恰好有一個主分類（目前 % 個）', p_id, n;
  END IF;
  -- 0068：已合併（Merge 掉、不留形狀，決策紀錄第 26 條）而且已經沒有任何形狀的，下面形狀相關的檢查都不適用
  IF EXISTS (SELECT 1 FROM core.feature WHERE id = p_id AND status = 'merged')
     AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN
    RETURN;
  END IF;
  -- 幾何角色由幾何的有效分類決定（0054；0010 起原本是圖徵的主分類）
  SELECT fg.role INTO bad
  FROM core.feature_geom fg
  WHERE fg.feature_id = p_id
    AND NOT EXISTS (
      SELECT 1 FROM core.feature_class fc
      WHERE fc.feature_id = p_id AND fc.type_code = COALESCE(fg.type_code, pt) AND fg.role = ANY (COALESCE(core.type_allowed_roles(fc.type_code), '{}'))
    )
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的幾何分類不允許幾何角色 %', p_id, bad;
  END IF;
  -- 規則 A（0054，決策紀錄第 22 條 2026-10-27 補充）：和主分類不同主要分類的分類，要掛在它自己的某個幾何上
  -- （湖心亭：面是棚架、點是亭）；沒有幾何代表它的，多半是在它裡面或上面運作的另一個單位
  SELECT s.type_code INTO bad
  FROM core.feature_class s
  WHERE s.feature_id = p_id AND NOT s.is_primary
    AND split_part(s.type_code, '.', 1) <> split_part(pt, '.', 1)
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom g WHERE g.feature_id = p_id AND g.type_code = s.type_code)
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom_class gc WHERE gc.feature_id = p_id AND gc.type_code = s.type_code)
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的分類 % 和主分類不屬於同一個主要分類，又沒有用在它的任何一個面或點上：如果是在它裡面或上面運作的另一個單位，請另建地標，以範圍（共用同一個面）或坐落於連結；如果是它本身的性質，請設成它某個面或點的分類（決策紀錄第 22 條）', p_id, bad;
  END IF;
  -- 建物面（角色 footprint、有效分類是建物）：主分類是建物的圖徵恰好一個；任何圖徵最多一個（pub.building 以圖徵 id 為主鍵）
  SELECT count(*) INTO n FROM core.feature_geom fg
  WHERE fg.feature_id = p_id AND fg.role = 'footprint'
    AND (COALESCE(fg.type_code, pt) = 'STR.BLD' OR COALESCE(fg.type_code, pt) LIKE 'STR.BLD.%');
  IF (pt = 'STR.BLD' OR pt LIKE 'STR.BLD.%') AND n <> 1 THEN
    RAISE EXCEPTION '建物圖徵 % 必須恰好有一個建物面（目前 % 個）', p_id, n;
  ELSIF n > 1 THEN
    RAISE EXCEPTION '圖徵 % 最多只能有一個建物面（目前 % 個）：好幾棟建物請各自建圖徵，再以 Group 歸到這一筆（決策紀錄第 26 條）', p_id, n;
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION edit.merge_areas(p_keep bigint, p_keep_base integer, p_drop bigint, p_drop_base integer)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  today date := core.today_tw();
  r     text;
  what  text;
  kg    bigint;
  dg    bigint;
  ka    geometry;
  da    geometry;
  g     geometry;
  tol   numeric := core.setting_value('edit.shared_vertex_m');
  n     integer := 0;
  bad   text;
BEGIN
  PERFORM edit.require_actor();
  IF p_keep IS NULL OR p_drop IS NULL OR p_keep = p_drop THEN
    RAISE EXCEPTION '請選另一筆來合併面';
  END IF;
  r := CASE WHEN core.is_building(p_keep) AND core.is_building(p_drop) THEN 'footprint'
            WHEN core.is_water(p_keep) AND core.is_water(p_drop) THEN 'surface' END;
  IF r IS NULL THEN
    RAISE EXCEPTION '合併面只能合同一種：建物和建物、水系和水系';
  END IF;
  what := CASE r WHEN 'footprint' THEN '建物面' ELSE '河道面' END;
  SELECT string_agg(format('「%s」（%s）', COALESCE(f.name, '#' || f.id), s.name_zh), '、') INTO bad
  FROM core.feature f JOIN ref.feature_status s ON s.code = f.status
  WHERE f.id IN (p_keep, p_drop) AND f.status IN ('merged', 'duplicate', 'demolished');
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '%已經結束，不能合併面', bad;
  END IF;
  -- 兩筆的版本號都要比對（依 id 順序上鎖，同接合）
  PERFORM edit.check_version(LEAST(p_keep, p_drop), CASE WHEN p_keep < p_drop THEN p_keep_base ELSE p_drop_base END);
  PERFORM edit.check_version(GREATEST(p_keep, p_drop), CASE WHEN p_keep < p_drop THEN p_drop_base ELSE p_keep_base END);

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

  -- 坐落於被合併那棟的、重複於被合併那筆的：改指向保留那筆（舊的結束，留歷史；保留那筆已經有就不重複建）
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

  PERFORM edit.merge_into(p_keep, p_drop);
  PERFORM edit.bump_version(p_keep);
  RETURN n;
END
$$;
REVOKE ALL ON FUNCTION edit.merge_areas(bigint, integer, bigint, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.merge_areas(bigint, integer, bigint, integer) TO fgis_app;
