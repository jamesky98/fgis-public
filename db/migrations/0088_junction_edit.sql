-- 0088 交通的編輯 T2b：編輯頁的切路口工具、共用的路口面（開發期程第 9 項；決策紀錄第 36 條，使用者 2026-11-11 決定）
--
-- 1. edit.cut_junction(經度, 緯度, 預期)：編輯頁的「切路口」（規則照舊只寫在 core.cut_junction）。
--    先預覽再確認（使用者決定）：預覽＝後端在交易裡切一次、用 edit.junction_info 讀出路口面與道路、ROLLBACK；
--    確認時把預覽看到的道路與路口面送回來，切出來的不一樣（預覽之後道路被改過、別人先切了）就擋，請重新預覽。
--    切到的道路更新最後修改者（edit.touch_feature）。
-- 2. 共用的面（一個形狀被好幾筆連結；目前只有路口面）不能做形狀操作（使用者決定）：截斷、接合、合併面、併成多塊
--    （edit.shape_link）、拆開（edit.shape_split）、拿掉（edit.remove_shape）都擋（edit.check_not_shared）。
--    要重切路口：刪除路口（面併回道路，0087 的 t51_junction_end）再切。
-- 3. 道路那一邊的共用面只能看（使用者決定）：edit.shape 改形狀時，不是由這一筆畫的（drawn＝false）就擋，請選路口再改。
--    路口自己可以改頂點（drawn＝true）；相鄰道路面的共端點連動照舊（編輯頁的那個形狀屬於路口）。
-- 4. 編輯頁要知道共用給誰：edit.shape 多一欄 shared_with（[{id, name}]，重疊清單列出連結它的道路）；
--    edit.feature_shapes 每個形狀多 drawn、sharedWith（樹上標「共用，由誰畫」）。
-- 5. api.feature_sharers：瀏覽頁點到路口面時，重疊清單也列出連結它的道路（使用者 2026-11-11 T2 決定）；訪客也用得到
--    （道路本來就在地圖上），只回地圖上看得到的，帶查詢用的圖層與形狀 id（同 api.search_features）。
--
-- 本體複製自：edit.shape_link、edit.shape_split（0076）、edit.trg_shape、edit.remove_shape（0074）、edit.shape（0087）、
-- edit.feature_shapes（0086），只改註明 0088 的地方。
-- 改壞開關（冒煙測試檔頭）：shared_link_ok、shared_split_ok、shared_remove_ok、shared_road_edit_ok、junction_expect_unchecked、
-- sharers_include_self（第 245 項）。

SET LOCAL fgis.source = 'seed:0088';
SET LOCAL fgis.reason = '0088 路口 T2b：編輯頁切路口、共用的路口面（開發期程第 9 項，決策紀錄第 36 條）';

-- ============================================================
-- 1. 共用的面不能做形狀操作
-- ============================================================
-- 一個形狀被兩筆以上連結（共用的路口面）就擋
CREATE OR REPLACE FUNCTION edit.check_not_shared(p_gid bigint, p_what text) RETURNS void
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE who text;
BEGIN
  IF (SELECT count(DISTINCT feature_id) FROM core.feature_geom WHERE geom_id = p_gid) > 1 THEN
    SELECT COALESCE(f.name, '#' || f.id) INTO who
    FROM core.feature_geom fg JOIN core.feature f ON f.id = fg.feature_id
    WHERE fg.geom_id = p_gid AND fg.drawn ORDER BY fg.feature_id LIMIT 1;
    RAISE EXCEPTION '這是共用的面（「%」的路口面，道路一起連結），不能%：要重切路口請刪除路口（面會併回道路）再切',
      COALESCE(who, '#' || p_gid), p_what;
  END IF;
END
$$;
REVOKE ALL ON FUNCTION edit.check_not_shared(bigint, text) FROM PUBLIC;

-- 一筆的一個形狀（要改走通用編輯、不是已合併或重複）——0076 的本體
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
  PERFORM edit.check_not_shared(p_gid, p_what);   -- 0088：共用的面（截斷、接合、合併面、併成多塊）；改壞開關 shared_link_ok
  RETURN l;
END
$$;
REVOKE ALL ON FUNCTION edit.shape_link(bigint, bigint, text) FROM PUBLIC;

-- 拆開：選的段（塊）變成新的一筆——0076 的本體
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
    PERFORM edit.check_not_shared(gid, '拆開');   -- 0088：共用的面；改壞開關 shared_split_ok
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
REVOKE ALL ON FUNCTION edit.shape_split(bigint, integer, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.shape_split(bigint, integer, jsonb) TO fgis_app;

-- 拿掉一筆的一個形狀——0074 的本體
CREATE OR REPLACE FUNCTION edit.remove_shape(p_id bigint, p_base integer, p_gid bigint, p_gbase integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
BEGIN
  PERFORM edit.require_actor();
  PERFORM set_config('fgis.edit_self', p_id::text, true);
  PERFORM edit.require_generic(p_id);
  PERFORM edit.check_version(p_id, p_base);
  PERFORM edit.check_geom_version(p_gid, p_gbase);
  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND geom_id = p_gid) THEN
    RAISE EXCEPTION '形狀 % 不屬於圖徵 %', p_gid, p_id;
  END IF;
  PERFORM edit.check_not_shared(p_gid, '拿掉');   -- 0088：共用的面（路口、道路兩邊都擋）；改壞開關 shared_remove_ok
  DELETE FROM core.feature_geom WHERE feature_id = p_id AND geom_id = p_gid;
  -- 最後一個形狀：地圖上會看不到（整筆不要了請刪除，改成歇業或已消失）
  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN   -- 改壞開關 remove_last_shape_ok
    RAISE EXCEPTION '這是「%」的最後一個形狀，拿掉之後地圖上會看不到：整筆不要了請刪除',
      (SELECT COALESCE(name, '#' || id) FROM core.feature WHERE id = p_id);
  END IF;
  PERFORM edit.bump_version(p_id, true);
END
$$;
REVOKE ALL ON FUNCTION edit.remove_shape(bigint, integer, bigint, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.remove_shape(bigint, integer, bigint, integer) TO fgis_app;

-- ============================================================
-- 2. 編輯頁的形狀：共用給誰（0087 的本體，欄位加在最後）
-- ============================================================
CREATE OR REPLACE VIEW edit.shape AS
SELECT
  g.id,                                            -- 形狀的 id（共用的形狀在好幾筆底下各一列：修改時同時指定 feature_id）
  fg.feature_id,
  fg.role,
  fg.as_shape,
  fg.type_code                                     AS own_type,   -- 這個形狀自己的分類（NULL＝跟著主分類，0054）
  COALESCE(fg.type_code, pc.type_code)             AS type_code,
  core.shape_layer(COALESCE(fg.type_code, pc.type_code), fg.role) AS layer,
  CASE ST_Dimension(g.geom) WHEN 0 THEN 'point' WHEN 1 THEN 'line' ELSE 'area' END AS dim,
  ST_NumGeometries(g.geom)                         AS parts,
  f.name,
  f.status,
  sh.shared_by,                                    -- 共用這個形狀的其他圖徵（只讀；改形狀前提示）
  g.source_code,
  g.method_code,
  g.version,
  NULL::integer  AS base_version,                  -- 改形狀時必填：編輯前讀到的形狀版本號
  f.version      AS feature_version,
  NULL::integer  AS feature_base_version,          -- 新增形狀時必填：編輯前讀到的圖徵版本號
  g.updated_at,
  g.updated_by,
  g.geom,
  fg.drawn,                                        -- 0087：地圖上由這一筆畫（共用的路口面：路口 true、道路 false）；編輯頁同一個形狀先列畫它的那筆
  sh.shared_with                                   -- 0088：共用這個形狀的其他圖徵 [{id, name}]（只讀；重疊清單列出連結路口面的道路）
FROM core.feature_geom fg
JOIN core.geom g ON g.id = fg.geom_id
JOIN core.feature f ON f.id = fg.feature_id
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
LEFT JOIN LATERAL (
  SELECT string_agg(COALESCE(x.name, '#' || x.id), '、' ORDER BY x.id) AS shared_by,
         jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name) ORDER BY x.id) AS shared_with
  FROM core.feature_geom o JOIN core.feature x ON x.id = o.feature_id
  WHERE o.geom_id = g.id AND o.feature_id <> f.id
) sh ON true
WHERE f.status <> 'merged';
COMMENT ON VIEW edit.shape IS '通用編輯：每個（圖徵、形狀、角色）一列（0074）。拿掉一個形狀用 edit.remove_shape';

-- 改形狀、單線標記；新增形狀——0074 的本體
CREATE OR REPLACE FUNCTION edit.trg_shape() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  gid bigint;
  ng  geometry;
  x   bigint;
  who text;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION '要拿掉一個形狀請用 edit.remove_shape（要比對圖徵與形狀的版本號）';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.feature_id IS NULL THEN
      RAISE EXCEPTION '請指定要加形狀的圖徵';
    END IF;
    PERFORM set_config('fgis.edit_self', NEW.feature_id::text, true);
    PERFORM edit.require_generic(NEW.feature_id);
    PERFORM edit.check_version(NEW.feature_id, NEW.feature_base_version);
    IF (SELECT status FROM core.feature WHERE id = NEW.feature_id) = 'merged' THEN
      RAISE EXCEPTION '已合併的圖徵不能再修改';
    END IF;
    gid := edit.add_shape(NEW.feature_id, NEW.role, NEW.geom, NEW.own_type, NEW.as_shape);
    PERFORM edit.bump_version(NEW.feature_id, true);
    NEW.id := gid;
    NEW.version := (SELECT version FROM core.geom WHERE id = gid);
    NEW.feature_version := (SELECT version FROM core.feature WHERE id = NEW.feature_id);
    RETURN NEW;
  END IF;

  -- UPDATE：改形狀、單線標記（比對形狀的版本號；圖徵的版本號不動，只更新最後修改者，同水系 0047）
  PERFORM set_config('fgis.edit_self', OLD.feature_id::text, true);
  PERFORM edit.require_generic(OLD.feature_id);
  -- 0088：共用的面只能由畫它的那筆改（路口面在道路那一邊只能看，使用者 2026-11-11）；改壞開關 shared_road_edit_ok
  IF NOT OLD.drawn THEN
    SELECT COALESCE(f.name, '#' || f.id) INTO who
    FROM core.feature_geom fg JOIN core.feature f ON f.id = fg.feature_id
    WHERE fg.geom_id = OLD.id AND fg.drawn ORDER BY fg.feature_id LIMIT 1;
    RAISE EXCEPTION '這是共用的面，由「%」畫：在道路底下只能看，要改請選路口再改', COALESCE(who, '#' || OLD.id);
  END IF;
  PERFORM edit.check_geom_version(OLD.id, NEW.base_version);   -- 改壞開關 shape_version_unchecked
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.feature_id IS DISTINCT FROM OLD.feature_id OR NEW.role IS DISTINCT FROM OLD.role THEN
    RAISE EXCEPTION '形狀的 id、所屬圖徵、角色不可修改';
  END IF;
  IF NEW.own_type IS DISTINCT FROM OLD.own_type THEN
    RAISE EXCEPTION '形狀自己的分類不能在這裡改';
  END IF;
  IF NEW.as_shape IS DISTINCT FROM OLD.as_shape THEN
    IF OLD.role <> 'centerline' THEN
      RAISE EXCEPTION '只有中心線可以標成單線';
    END IF;
    UPDATE core.feature_geom SET as_shape = NEW.as_shape WHERE feature_id = OLD.feature_id AND geom_id = OLD.id AND role = OLD.role;
    PERFORM edit.touch_feature(OLD.feature_id);
  END IF;
  ng := edit.check_shape(NEW.geom, OLD.role);
  IF edit.geom_moved(OLD.geom, ng) THEN
    UPDATE core.geom SET geom = ng, method_code = 'manual_digitize' WHERE id = OLD.id;
    -- 共用這個形狀的每一筆都更新最後修改者（形狀的版本號已經加一）
    FOR x IN SELECT DISTINCT feature_id FROM core.feature_geom WHERE geom_id = OLD.id ORDER BY 1 LOOP
      PERFORM edit.touch_feature(x);
    END LOOP;
  END IF;
  NEW.version := (SELECT version FROM core.geom WHERE id = OLD.id);
  RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION edit.trg_shape() FROM PUBLIC;

-- 一筆的全部形狀（屬性面板第 2 區的樹）——0086 的本體；回傳 jsonb，CREATE OR REPLACE 保留權限，REVOKE／GRANT 照抄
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
           'at', jsonb_build_array(round(ST_X(a.p)::numeric, 7), round(ST_Y(a.p)::numeric, 7)),
           -- 0088：共用的面（路口面）：這一筆畫不畫它、還有誰連結它（樹上標「共用」，道路那一邊只能看、按一下換選路口）
           'drawn', fg.drawn, 'sharedWith', sw.w)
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
  -- 0088：共用這個形狀的其他圖徵（畫它的那筆排前面）
  CROSS JOIN LATERAL (SELECT jsonb_agg(jsonb_build_object('id', o.feature_id, 'name', f.name, 'drawn', o.drawn)
                                       ORDER BY o.drawn DESC, o.feature_id) AS w
                      FROM core.feature_geom o JOIN core.feature f ON f.id = o.feature_id
                      WHERE o.geom_id = fg.geom_id AND o.feature_id <> fg.feature_id) sw
  WHERE fg.feature_id = p_id)
  WHERE EXISTS (SELECT 1 FROM core.feature WHERE id = p_id)
$$;
REVOKE ALL ON FUNCTION edit.feature_shapes(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.feature_shapes(bigint) TO fgis_app;

-- ============================================================
-- 3. 編輯頁的切路口：先預覽再確認
-- ============================================================
-- 一個路口的路口面與連結它的道路（預覽、切完之後的提示都用）
CREATE OR REPLACE FUNCTION edit.junction_info(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'id', f.id, 'name', f.name, 'version', f.version,
    'geomId', j.geom_id,
    'area', round(ST_Area(g.geom)::numeric, 1),
    -- 經緯度小數 9 位（約 0.1 mm）：確認時送回來和切出來的比對
    'face', ST_AsGeoJSON(ST_Transform(g.geom, 4326), 9)::jsonb,
    'roads', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'typeName', t.name_zh) ORDER BY r.id)
                       FROM core.feature_geom o
                       JOIN core.feature r ON r.id = o.feature_id
                       LEFT JOIN core.feature_class rc ON rc.feature_id = r.id AND rc.is_primary
                       LEFT JOIN core.feature_type t ON t.code = rc.type_code
                       WHERE o.geom_id = j.geom_id AND o.feature_id <> f.id), '[]'::jsonb))
  FROM core.feature f
  JOIN LATERAL (SELECT fg.geom_id FROM core.feature_geom fg WHERE fg.feature_id = f.id AND fg.role = 'surface' AND fg.drawn
                ORDER BY fg.geom_id LIMIT 1) j ON true
  JOIN core.geom g ON g.id = j.geom_id
  WHERE f.id = p_id
$$;
REVOKE ALL ON FUNCTION edit.junction_info(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.junction_info(bigint) TO fgis_app;

-- 編輯頁的切路口：點的經緯度；p_expect＝預覽看到的 {roads: [道路 id], face: GeoJSON}（NULL＝預覽，後端切完讀 edit.junction_info 後 ROLLBACK）
CREATE OR REPLACE FUNCTION edit.cut_junction(p_lon double precision, p_lat double precision, p_expect jsonb DEFAULT NULL) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  nid   bigint;
  jg    bigint;
  jgeom geometry;
  roads bigint[];
  want  bigint[];
  face  geometry;
  tol   numeric := GREATEST(core.setting_value('edit.shared_vertex_m'), core.setting_value('edit.geom_moved_m'));
  x     bigint;
BEGIN
  PERFORM edit.require_actor();
  IF p_lon IS NULL OR p_lat IS NULL THEN
    RAISE EXCEPTION '請在地圖上點道路的交會點';
  END IF;
  nid := core.cut_junction(ST_Transform(ST_SetSRID(ST_MakePoint(p_lon, p_lat), 4326), 3826));
  SELECT fg.geom_id, g.geom INTO jg, jgeom
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = nid AND fg.role = 'surface' AND fg.drawn;
  SELECT array_agg(feature_id ORDER BY feature_id) INTO roads FROM core.feature_geom WHERE geom_id = jg AND feature_id <> nid;
  IF p_expect IS NOT NULL THEN
    SELECT array_agg(v::bigint ORDER BY v::bigint) INTO want FROM jsonb_array_elements_text(COALESCE(p_expect -> 'roads', '[]')) v;
    IF p_expect -> 'face' IS NOT NULL AND jsonb_typeof(p_expect -> 'face') = 'object' THEN
      face := ST_Transform(ST_SetSRID(ST_GeomFromGeoJSON(p_expect ->> 'face'), 4326), 3826);
    END IF;
    IF roads IS DISTINCT FROM want OR face IS NULL OR ST_HausdorffDistance(face, jgeom) > tol THEN   -- 改壞開關 junction_expect_unchecked
      RAISE EXCEPTION '預覽之後這裡的道路被改過（或已經有人切了），切出來的會和預覽不同：請重新預覽';
    END IF;
  END IF;
  FOREACH x IN ARRAY roads LOOP
    PERFORM edit.touch_feature(x);
  END LOOP;
  RETURN nid;
END
$$;
REVOKE ALL ON FUNCTION edit.cut_junction(double precision, double precision, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.cut_junction(double precision, double precision, jsonb) TO fgis_app;

-- ============================================================
-- 4. 瀏覽頁：連結這一筆的形狀的其他圖徵（路口面 → 道路），只回地圖上看得到的
-- ============================================================
CREATE OR REPLACE FUNCTION api.feature_sharers(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'typeCode', s.primary_type, 'typeName', t.name_zh,
                                               'layer', q.layer, 'geomId', q.geom_id)
                            ORDER BY s.name NULLS LAST, s.id), '[]'::jsonb)
  FROM (SELECT DISTINCT vf.id, vf.name, vf.primary_type
        FROM core.feature_geom m
        JOIN core.feature_geom o ON o.geom_id = m.geom_id AND o.feature_id <> m.feature_id   -- 改壞開關 sharers_include_self
        JOIN core.v_visible_feature vf ON vf.id = o.feature_id AND NOT pub.type_hidden(vf.primary_type)
        WHERE m.feature_id = p_id) s
  LEFT JOIN core.feature_type t ON t.code = s.primary_type
  -- 查詢用的圖層與形狀（同 api.search_features：中心線優先，沒有才用面）；地圖上沒有就不列
  JOIN LATERAL (
    SELECT c.layer, c.geom_id FROM (
      SELECT 1 AS ord, 'transport_line'::text AS layer, tl.geom_id FROM pub.transport_line tl WHERE tl.id = s.id
      UNION ALL SELECT 2, 'transport_area', ta.geom_id FROM pub.transport_area ta WHERE ta.id = s.id
      UNION ALL SELECT 3, 'water_line', wl.geom_id FROM pub.water_line wl WHERE wl.id = s.id
      UNION ALL SELECT 4, 'water_area', wa.geom_id FROM pub.water_area wa WHERE wa.id = s.id
      UNION ALL SELECT 5, 'extra_feature', ex.geom_id FROM pub.extra_feature ex WHERE ex.id = s.id
    ) c ORDER BY c.ord, c.geom_id LIMIT 1
  ) q ON true
$$;
REVOKE ALL ON FUNCTION api.feature_sharers(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.feature_sharers(bigint) TO fgis_app;
