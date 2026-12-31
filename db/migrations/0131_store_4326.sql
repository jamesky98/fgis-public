-- 0131 儲存坐標系改成 4326（開發期程第 23 項 B 階段；決策紀錄第 1 條 2026-12-02 定案）
--
-- ⚠️ 要和後端、GeoServer（D 階段）同一次部署：單獨套用時，後端寫入與範圍查詢會因 SRID 不同而失敗。
--
-- 為什麼不是只改欄位：函式裡的 ST_DWithin、ST_Area、ST_Snap… 沒有寫 3826，卻把結果當公尺。
-- 欄位變成度之後它們不會報錯，只會算錯（0.01 m 變成 0.01 度，約 1 公里），所以逐一改。規則：
--   1. 量測（面積、長度、距離）用 core.*_m（geography，0130）。
--   2. 平面運算（吸附、緩衝、Hausdorff）轉到當地投影（core.local_srid，0130）算；兩個幾何一定用同一個投影。
--   3. 聯集、相交、切開這類只看拓撲的直接在經緯度上做：沒動到的頂點逐位元不變，相鄰的邊不會因為來回轉換出現裂縫。
--
-- 既有資料的轉換（2026-12-03 NAS 真實資料量過：core.geom 335,376 筆、ref.village 7,690 筆）：
--   a. 頂點往返最大 2.2e-9 m。
--   b. 邊：3826 的直線在經緯度上不是直線，長邊中段會偏（1 km 約 1 cm、5 km 約 24 cm；實測村里界最大 22.5 cm、361 條超過 1 cm）。
--      所以超過 500 m 的邊先在 3826 上等分加點（偏移壓到 2.4 mm 以內）再轉。
--   c. 有效性：276 筆轉換後無效，表有 ST_IsValid 的 CHECK，要修。274 筆是面（幾乎貼在一起的頂點，尾數改變後自相交），
--      2 筆是線（極短，頂點轉換後變成同一點）。
--   d. 整支在一個交易裡逐筆驗證（第 4 節），不合就整個退回。結果記在 core.crs_convert_log。
--   用 ALTER … TYPE … USING 轉換：不觸發異動紀錄，圖徵的版本號、最後修改者不變。
--   異動紀錄（core.change_log）裡舊的幾何值照原樣留著（GeoJSON，3826 的帶 crs 標示）。
--
-- 冒煙測試第 338～341 項。

SET LOCAL fgis.source = 'seed:0131';
SET LOCAL fgis.reason = '0131 儲存坐標系改成 4326';
SET LOCAL client_min_messages = warning;   -- 修幾何時 ST_IsValid 逐筆發 NOTICE
SET LOCAL jit = off;

-- ============================================================
-- 1. 共用函式
-- ============================================================
-- 存進資料庫前換成儲存坐標系（取代 edit.to_3826）。沒有 SRID 的擋下：不知道單位是度還是公尺，猜錯不會報錯
CREATE FUNCTION edit.to_store(g geometry) RETURNS geometry
LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  IF g IS NULL THEN RETURN NULL; END IF;
  IF ST_SRID(g) = 0 THEN
    RAISE EXCEPTION '幾何沒有坐標系統（SRID）';
  END IF;
  RETURN CASE WHEN ST_SRID(g) = 4326 THEN ST_Force2D(g) ELSE ST_Transform(ST_Force2D(g), 4326) END;
END $$;

-- 兩個形狀的 Hausdorff 距離（公尺）、相距是否在容許值內：兩個都轉到第一個的當地投影
CREATE FUNCTION core.hausdorff_m(a geometry, b geometry) RETURNS double precision
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT ST_HausdorffDistance(ST_Transform(a, s), ST_Transform(b, s)) FROM (SELECT core.local_srid(a) AS s) x
$$;
CREATE FUNCTION core.dwithin_m(a geometry, b geometry, tol double precision) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT ST_DWithin(ST_Transform(a, s), ST_Transform(b, s), tol) FROM (SELECT core.local_srid(a) AS s) x
$$;

-- 融合：一般的先試，失敗才逐塊修正（轉過投影後可能自相交）再融合，還不行用格子（0.0001 mm 起，到 0.01 mm），都不行就報錯。
-- 原本重合的邊轉過投影後差在浮點尾數，GEOS 會拋 TopologyException（2026-12-03 試跑）。不一律用格子：存回資料庫的形狀，
-- 沒動到的頂點要和相鄰的形狀逐位元相同。不用 ST_Buffer(g, 0)：自相交的形狀會靜靜少掉一塊；
-- ST_MakeValid 要逐塊做：整個 MultiPolygon 一起修，重疊的地方會變成洞
CREATE FUNCTION core.union_safe(g geometry) RETURNS geometry
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  unit constant double precision := CASE WHEN ST_SRID(g) = 4326 THEN 1e-12 ELSE 1e-7 END;
  v geometry := g;
BEGIN
  FOR k IN 0 .. 4 LOOP   -- 改壞開關 union_no_grid
    BEGIN
      IF k = 1 THEN SELECT ST_Collect(ST_MakeValid(d.geom)) INTO v FROM ST_Dump(g) d; END IF;
      RETURN CASE WHEN k < 2 THEN ST_UnaryUnion(v) ELSE ST_UnaryUnion(v, unit * 10 ^ (k - 2)) END;
    EXCEPTION WHEN internal_error THEN NULL;
    END;
  END LOOP;
  RAISE EXCEPTION '形狀融合失敗';
END $$;

-- 外框往外擴若干公尺（經緯度的外框，給空間索引用）：只多不少。1 度緯度最短 110,574 m，用 110,000；
-- 經度用離赤道最遠的那一側，兩極附近用整圈
CREATE FUNCTION core.expand_m(g geometry, m double precision) RETURNS geometry
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT ST_Expand(g, m / (110000 * GREATEST(cos(radians(LEAST(GREATEST(abs(ST_YMin(g)), abs(ST_YMax(g))) + m / 110000, 89.9))), 0.001)), m / 110000)
$$;

-- 依離中心遠近排序用的數值（不是公尺）：經度依中心的緯度縮放，跨 180 度取短的那一邊。
-- 直接用度的 <-> 會把東西向的距離放大（臺灣約 10%、北緯 60 度 2 倍），排出來的不是最近的。不設 search_path 讓它能展開
CREATE FUNCTION core.near_key(p geometry, c geometry) RETURNS double precision
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT power(LEAST(abs(public.ST_X(p) - public.ST_X(c)), 360 - abs(public.ST_X(p) - public.ST_X(c))) * cos(radians(public.ST_Y(c))), 2)
         + power(public.ST_Y(p) - public.ST_Y(c), 2)
$$;

-- 把 3826 的形狀轉成 4326：長邊加點、修轉換後無效的面
CREATE FUNCTION core.geom_to_4326(g geometry) RETURNS geometry
LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE r geometry; v geometry;
BEGIN
  IF g IS NULL THEN RETURN NULL; END IF;
  r := ST_Transform(CASE WHEN ST_Dimension(g) = 0 THEN g ELSE ST_Segmentize(g, 500) END, 4326);
  IF ST_IsValid(r) THEN RETURN r; END IF;
  IF ST_Dimension(g) = 1 THEN
    -- 極短的線段：各頂點轉換後變成同一點（無效）。最後一點往東移 1e-11 度（約 0.001 mm），段數與頂點數不變，不丟資料
    SELECT ST_Collect(CASE WHEN ST_IsValid(d.geom) THEN d.geom
                           ELSE ST_SetPoint(d.geom, ST_NPoints(d.geom) - 1, ST_Translate(ST_EndPoint(d.geom), 1e-11, 0)) END ORDER BY d.path) INTO v
    FROM ST_Dump(r) d;
    IF GeometryType(g) = 'LINESTRING' THEN v := ST_GeometryN(v, 1); END IF;
  ELSE
    -- 面自相交：只留面，去掉小於 1 平方公分的碎屑（交錯的那一小塊）
    SELECT ST_Multi(ST_Collect(d.geom ORDER BY d.path)) INTO v
    FROM ST_Dump(ST_CollectionExtract(ST_MakeValid(r), 3)) d WHERE core.area_m(d.geom) >= 0.0001;
    IF GeometryType(g) = 'POLYGON' AND ST_NumGeometries(v) = 1 THEN v := ST_GeometryN(v, 1); END IF;
  END IF;
  IF v IS NULL OR NOT ST_IsValid(v) THEN
    RAISE EXCEPTION '0131：修不好的形狀（%，在 % 附近）', GeometryType(g), ST_AsText(ST_StartPoint(ST_Boundary(ST_Envelope(g))), 1);
  END IF;
  RETURN v;
END $$;

-- 代表點：由面、線推導的在當地投影上取（ST_PointOnSurface 依外框中間那條橫線取點，直接在經緯度上取會換一個位置）。
-- 下面轉換 core.feature.rep_point 時就用它，和之後即時計算的逐位元相同（第 75 項）
CREATE OR REPLACE FUNCTION core.feature_rep_point(p_id bigint) RETURNS geometry
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT CASE WHEN fg.role IN ('anchor', 'entrance') THEN g.geom ELSE ST_Transform(ST_PointOnSurface(core.to_local(g.geom)), 4326) END
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.feature_id = p_id
  ORDER BY CASE fg.role WHEN 'anchor' THEN 1 WHEN 'footprint' THEN 2 WHEN 'site' THEN 3 ELSE 4 END, fg.geom_id
  LIMIT 1
$$;

-- ============================================================
-- 2. 幾何欄位：先記下並拿掉依賴的 view、觸發器，轉換後照原樣建回
-- ============================================================
CREATE TABLE core.crs_convert_log (
  table_name text NOT NULL,
  row_id     text NOT NULL,
  repaired   boolean NOT NULL,          -- 轉換後無效、修過
  points_old integer NOT NULL,
  points_new integer NOT NULL,
  diff_m2    double precision,          -- 修過的：和原本形狀的差（對稱差的面積，3826）
  wide       boolean,                   -- 修過的：差異有沒有任何一處寬達 5 mm（應該都沒有）
  hausdorff_m double precision,         -- 修過的：和原本形狀的 Hausdorff 距離（拿掉沒有寬度的尖刺時會大，面積差仍接近 0）
  PRIMARY KEY (table_name, row_id)
);
COMMENT ON TABLE core.crs_convert_log IS '0131 從 3826 轉成 4326 時頂點數改變或修過形狀的幾何、代表點移動超過 1 公分或換了村里的圖徵（只在轉換時寫一次）';

CREATE TEMP TABLE crs_old ON COMMIT DROP AS
  SELECT 'core.geom'::text AS t, id::text AS id, geom AS g FROM core.geom
  UNION ALL SELECT 'ref.village', village_code::text, geom FROM ref.village
  UNION ALL SELECT 'core.feature', id::text, rep_point FROM core.feature WHERE rep_point IS NOT NULL;

DO $$
DECLARE
  views  oid[];
  r      record;
  a      record;
  drops  text;
  mk     text[] := '{}';      -- 建回 view、註解、權限、view 的觸發器
  trg    text[] := '{}';      -- 建回三張表上依賴欄位的觸發器
  n_view integer;
BEGIN
  -- 依賴這三張表的 view（含 view 的 view），由下往上排
  WITH RECURSIVE d AS (
    SELECT rw.ev_class AS v, 1 AS lv
    FROM pg_depend p JOIN pg_rewrite rw ON p.classid = 'pg_rewrite'::regclass AND rw.oid = p.objid
    WHERE p.refclassid = 'pg_class'::regclass AND p.refobjid IN ('core.geom'::regclass, 'core.feature'::regclass, 'ref.village'::regclass)
    UNION
    SELECT rw.ev_class, d.lv + 1
    FROM d JOIN pg_depend p ON p.refclassid = 'pg_class'::regclass AND p.refobjid = d.v
    JOIN pg_rewrite rw ON p.classid = 'pg_rewrite'::regclass AND rw.oid = p.objid AND rw.ev_class <> d.v
  )
  SELECT array_agg(x.v ORDER BY x.lv, x.v) INTO views FROM (SELECT v, max(lv) AS lv FROM d GROUP BY v) x;

  FOR r IN
    SELECT c.oid, c.relkind, c.relname, n.nspname, format('%I.%I', n.nspname, c.relname) AS nm, c.reloptions, c.relacl, c.relowner, u.n
    FROM unnest(views) WITH ORDINALITY u (v, n) JOIN pg_class c ON c.oid = u.v JOIN pg_namespace n ON n.oid = c.relnamespace ORDER BY u.n
  LOOP
    IF r.relkind <> 'v' THEN RAISE EXCEPTION '% 不是一般的 view，轉換沒有處理這種', r.nm; END IF;
    IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = r.oid AND attacl IS NOT NULL) THEN RAISE EXCEPTION '% 有欄位層級的權限，轉換沒有處理', r.nm; END IF;
    IF EXISTS (SELECT 1 FROM pg_attrdef WHERE adrelid = r.oid) THEN RAISE EXCEPTION '% 有欄位預設值，轉換沒有處理', r.nm; END IF;
    mk := mk || format('CREATE VIEW %s%s AS %s', r.nm,
                       COALESCE(' WITH (' || array_to_string(r.reloptions, ', ') || ')', ''),
                       replace(replace(pg_get_viewdef(r.oid), ',3826)', ',4326)'), ', 3826)', ', 4326)'));
    mk := mk || format('ALTER VIEW %s OWNER TO %I', r.nm, pg_get_userbyid(r.relowner));
    -- 先收回預設權限給的，再照原本的給
    mk := mk || format($q$DO $d$ DECLARE x record; BEGIN
      FOR x IN SELECT DISTINCT e.grantee FROM pg_class c, aclexplode(c.relacl) e WHERE c.oid = %L::regclass AND e.grantee <> c.relowner LOOP
        EXECUTE 'REVOKE ALL ON %s FROM ' || CASE WHEN x.grantee = 0 THEN 'PUBLIC' ELSE quote_ident(pg_get_userbyid(x.grantee)) END;
      END LOOP; END $d$ $q$, r.nm, r.nm);
    FOR a IN SELECT e.* FROM aclexplode(r.relacl) e WHERE e.grantee <> r.relowner LOOP
      mk := mk || format('GRANT %s ON %s TO %s%s', a.privilege_type, r.nm,
                         CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE quote_ident(pg_get_userbyid(a.grantee)) END,
                         CASE WHEN a.is_grantable THEN ' WITH GRANT OPTION' ELSE '' END);
    END LOOP;
    IF obj_description(r.oid, 'pg_class') IS NOT NULL THEN
      mk := mk || format('COMMENT ON VIEW %s IS %L', r.nm, obj_description(r.oid, 'pg_class'));
    END IF;
    FOR a IN SELECT attname, col_description(r.oid, attnum) AS d FROM pg_attribute WHERE attrelid = r.oid AND attnum > 0 AND col_description(r.oid, attnum) IS NOT NULL LOOP
      mk := mk || format('COMMENT ON COLUMN %s.%I IS %L', r.nm, a.attname, a.d);
    END LOOP;
    FOR a IN SELECT pg_get_triggerdef(oid) AS d FROM pg_trigger WHERE tgrelid = r.oid AND NOT tgisinternal ORDER BY tgname LOOP
      mk := mk || a.d;
    END LOOP;
  END LOOP;

  -- 綁在幾何欄位上的觸發器（UPDATE OF geom、WHEN 用到 geom）
  FOR r IN
    SELECT DISTINCT t.oid, t.tgname, t.tgrelid::regclass::text AS tb, t.tgenabled
    FROM pg_trigger t JOIN pg_attribute c ON c.attrelid = t.tgrelid
    JOIN pg_depend p ON p.classid = 'pg_trigger'::regclass AND p.objid = t.oid AND p.refclassid = 'pg_class'::regclass AND p.refobjid = t.tgrelid AND p.refobjsubid = c.attnum
    WHERE NOT t.tgisinternal
      AND (t.tgrelid, c.attname) IN (('core.geom'::regclass, 'geom'), ('core.feature'::regclass, 'rep_point'), ('ref.village'::regclass, 'geom'))
  LOOP
    IF r.tgenabled <> 'O' THEN RAISE EXCEPTION '觸發器 %（%）不是一般啟用狀態', r.tgname, r.tb; END IF;
    trg := trg || pg_get_triggerdef(r.oid);
    EXECUTE format('DROP TRIGGER %I ON %s', r.tgname, r.tb);
  END LOOP;

  SELECT count(*), string_agg(v::regclass::text, ', ') INTO n_view, drops FROM unnest(views) v;
  EXECUTE 'DROP VIEW ' || drops;   -- 不用 CASCADE：還有別的東西依賴就失敗，不要靜靜跟著不見

  ALTER TABLE core.geom    ALTER COLUMN geom      TYPE geometry(Geometry, 4326)     USING core.geom_to_4326(geom);
  ALTER TABLE ref.village  ALTER COLUMN geom      TYPE geometry(MultiPolygon, 4326) USING core.geom_to_4326(geom);
  ALTER TABLE core.feature ALTER COLUMN rep_point TYPE geometry(Point, 4326)        USING core.feature_rep_point(id);   -- core.geom 已經轉好

  FOREACH drops IN ARRAY mk LOOP EXECUTE drops; END LOOP;
  FOREACH drops IN ARRAY trg LOOP EXECUTE drops; END LOOP;

  IF (SELECT count(*) FROM public.geometry_columns
      WHERE f_table_schema IN ('core', 'pub', 'edit', 'admin', 'ref') AND f_table_name <> 'crs_old' AND srid NOT IN (4326, 0)) > 0 THEN
    RAISE EXCEPTION '還有幾何欄位不是 4326';
  END IF;
END $$;

-- ============================================================
-- 3. 函式
-- ============================================================
-- 3a. 小的整支改寫
CREATE OR REPLACE FUNCTION edit.geom_moved(a geometry, b geometry) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN a IS NULL AND b IS NULL THEN false
              WHEN a IS NULL OR b IS NULL THEN true
              -- 0081：加了或刪了頂點（加在直邊上的點 Hausdorff 距離是 0）
              WHEN ST_NPoints(a) <> ST_NPoints(b) THEN true   -- 改壞開關 moved_ignores_vertices
              -- 0131：在當地投影上比（公尺）
              WHEN core.hausdorff_m(edit.to_store(a), edit.to_store(b)) > core.setting_value('edit.geom_moved_m') THEN true
              -- 0049：線反轉方向（或在頂點切成兩段）時 Hausdorff 距離是 0，另外比對各段的起點、終點
              WHEN ST_Dimension(a) = 1 AND ST_Dimension(b) = 1
                THEN edit.line_ends_changed(edit.to_store(a), edit.to_store(b), core.setting_value('edit.geom_moved_m'))
              ELSE false END
$$;

-- 圖磚範圍（含 64/4096 的緩衝）的經緯度外框：圖磚的邊就是經緯線，直接由公式算，不經 3857 轉換
-- （z0 的緩衝超出 180 度，轉換會繞到另一邊）。全世界都回（原本只有臺灣範圍）
CREATE OR REPLACE FUNCTION pub.tile_query_box(z integer, x integer, y integer) RETURNS geometry
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT CASE WHEN z BETWEEN 0 AND 30 AND x >= 0 AND y >= 0 AND x < 2 ^ z AND y < 2 ^ z THEN
    ST_MakeEnvelope(
      GREATEST(-180, (x - 64.0 / 4096)::float8 / 2 ^ z * 360 - 180),
      degrees(atan(sinh(pi() * (1 - 2 * LEAST(1, (y + 1 + 64.0 / 4096)::float8 / 2 ^ z))))),
      LEAST(180, (x + 1 + 64.0 / 4096)::float8 / 2 ^ z * 360 - 180),
      degrees(atan(sinh(pi() * (1 - 2 * GREATEST(0, (y - 64.0 / 4096)::float8 / 2 ^ z))))),
      4326) END
$$;

-- 3b. 其餘照生效中的定義代換（0117、0118 之後生效的不一定是哪一支 migration 的原文）；每一處都要恰好出現指定的次數，否則整支退回
CREATE FUNCTION pg_temp.sub(fn text, VARIADIC p text[]) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE def text := replace(pg_get_functiondef(fn::regprocedure), E'\r', ''); i int := 1; c int; want int;
BEGIN
  WHILE i < cardinality(p) LOOP
    want := p[i]::int;
    c := (length(def) - length(replace(def, p[i + 1], ''))) / length(p[i + 1]);
    IF c <> want THEN RAISE EXCEPTION '0131：% 裡「%」出現 % 次（應 %）', fn, p[i + 1], c, want; END IF;
    def := replace(def, p[i + 1], p[i + 2]);
    i := i + 3;
  END LOOP;
  EXECUTE def;
END $f$;

DO $$
BEGIN
  -- 寫入前的檢查
  PERFORM pg_temp.sub('edit.check_area(geometry, text)', '1', 'edit.to_3826(', 'edit.to_store(');
  PERFORM pg_temp.sub('edit.check_line(geometry, text)', '1', 'edit.to_3826(', 'edit.to_store(');
  PERFORM pg_temp.sub('edit.check_shape(geometry, text)', '1', 'edit.to_3826(', 'edit.to_store(');
  -- 端點都是點：geography 的距離
  PERFORM pg_temp.sub('edit.line_ends_changed(geometry, geometry, numeric)', '2', 'ST_Distance(', 'core.dist_m(');
  PERFORM pg_temp.sub('core.apply_import_geom(bigint, geometry)',
    '1', E'  IF p_value IS NULL THEN\n    RETURN ''skipped'';\n  END IF;', E'  IF p_value IS NULL THEN\n    RETURN ''skipped'';\n  END IF;\n  p_value := edit.to_store(p_value);   -- 0131',
    '1', 'ST_HausdorffDistance(g, p_value)', 'core.hausdorff_m(g, p_value)');

  -- 量測
  PERFORM pg_temp.sub('core.note_dissolved(bigint, bigint, bigint, text)',
    '1', 'ST_Area(g.geom)', 'core.area_m(g.geom)', '1', 'ST_Length(g.geom)', 'core.len_m(g.geom)');
  PERFORM pg_temp.sub('edit.junction_info(bigint)', '1', 'ST_Area(g.geom)', 'core.area_m(g.geom)');
  PERFORM pg_temp.sub('edit.feature_shapes_all(bigint)',
    '1', '-- 面積、長度直接在 3826 上量（公尺；CLAUDE.md：不要先轉 4326／3857）', '-- 面積、長度以 geography 量（公尺；0131）',
    '1', 'ST_Area(g.geom)', 'core.area_m(g.geom)', '1', 'ST_Length(g.geom)', 'core.len_m(g.geom)', '1', 'ST_Length(d.geom)', 'core.len_m(d.geom)');
  -- 寬度＝2 × 面積 ÷ 周長，要往外往內 1 公分閉合接縫：在當地投影上算
  PERFORM pg_temp.sub('core.refresh_shape_width(bigint)', '1', 'SELECT ST_Collect(g.geom) AS raw', 'SELECT core.to_local(ST_Collect(g.geom)) AS raw',
    '1', 'ST_UnaryUnion(', 'core.union_safe(');
  PERFORM pg_temp.sub('core.dissolve_shapes(text, geometry[])', '1', 'ST_Union(p_geoms)', 'core.union_safe(ST_Collect(p_geoms))',
    '1', ' PARALLEL SAFE', '');   -- union_safe 有子交易，不能平行
  PERFORM pg_temp.sub('core.split_centerline_by_surface(bigint, numeric)',
    '1', 'SELECT ST_Union(g.geom) INTO surf', 'SELECT core.union_safe(ST_Collect(g.geom)) INTO surf',
    '1', 'ST_Length(outs)', 'core.len_m(outs)', '1', 'ST_Length(ins)', 'core.len_m(ins)');

  -- 共用頂點跟著移：點對點，geography；移到的新坐標照給的（不來回轉換）
  PERFORM pg_temp.sub('edit.move_vertices(geometry, geometry[], geometry[], double precision)',
    '1', 'ST_DWithin(p, olds[j], tol)', 'ST_DWithin(p::geography, olds[j]::geography, tol)',
    '1', 'ST_DWithin(g, olds[j], tol)', 'ST_DWithin(g::geography, olds[j]::geography, tol)');
  PERFORM pg_temp.sub('edit.comove_hidden(bigint, text, geometry, geometry)',
    '1', 'ST_DWithin(o[i], nw[i], moved_tol)', 'ST_DWithin(o[i]::geography, nw[i]::geography, moved_tol)',
    '1', 'ST_Expand(ST_Collect(olds), tol)', 'core.expand_m(ST_Collect(olds), tol)');

  -- 併成多塊、截斷、接合、合併面
  PERFORM pg_temp.sub('edit.shape_collect(bigint, bigint, integer, bigint, bigint, integer)',
    '1', 'ST_Distance(x.p, y.p)', 'core.dist_m(x.p, y.p)', '1', 'ST_DWithin(ka, da, sv)', 'core.dwithin_m(ka, da, sv)');
  PERFORM pg_temp.sub('edit.shape_cut(bigint, bigint, integer, geometry, geometry)',
    '1', 'ST_HausdorffDistance(', 'core.hausdorff_m(',
    '1', 'ST_Length(kg) + ST_Length(tg) - ST_Length(og)', 'core.len_m(kg) + core.len_m(tg) - core.len_m(og)');
  PERFORM pg_temp.sub('edit.shape_join(bigint, bigint, integer, bigint, bigint, integer, geometry, integer, integer)',
    '1', 'ST_Distance(x.p, y.p)', 'core.dist_m(x.p, y.p)', '1', 'ST_HausdorffDistance(', 'core.hausdorff_m(',
    '1', 'ST_Length(g) - ST_Length(ga) - ST_Length(gb)', 'core.len_m(g) - core.len_m(ga) - core.len_m(gb)');
  -- 吸附與聯集都在當地投影上做完再轉回：只把吸附過的轉回來，會和另一個面差在尾數，聯集留下裂縫。
  -- 轉回後再吸附到原本的頂點（1e-10 度，約 0.01 mm）：沒動到的頂點要和相鄰的形狀逐位元相同
  PERFORM pg_temp.sub('edit.shape_merge_area(bigint, bigint, integer, bigint, bigint, integer)',
    '1', E'  n   integer := 0;\n', E'  n   integer := 0;\n  ls  integer;   -- 0131：當地投影\n',
    '1', 'IF NOT ST_DWithin(ka, da, tol) THEN', 'IF NOT core.dwithin_m(ka, da, tol) THEN',
    '1', 'ST_Distance(ka, da)', 'core.dist_m(ka, da)',
    '1', '  g := core.dissolve_shapes(lk.role, ARRAY[ka, ST_Snap(da, ka, tol)]);',
         $q$  ls := core.local_srid(ka);
  g := (SELECT core.dissolve_shapes(lk.role, ARRAY[l.ka, ST_Snap(l.da, l.ka, tol)]) FROM (SELECT ST_Transform(ka, ls) AS ka, ST_Transform(da, ls) AS da) l);
  g := ST_Snap(ST_Transform(g, 4326), ST_Collect(ka, da), 1e-10);$q$);

  -- 切路口
  PERFORM pg_temp.sub('edit.cut_junction(double precision, double precision, jsonb)',
    '1', 'core.cut_junction(ST_Transform(ST_SetSRID(ST_MakePoint(p_lon, p_lat), 4326), 3826))', 'core.cut_junction(ST_SetSRID(ST_MakePoint(p_lon, p_lat), 4326))',
    '1', $q$ST_Transform(ST_SetSRID(ST_GeomFromGeoJSON(p_expect ->> 'face'), 4326), 3826)$q$, $q$ST_SetSRID(ST_GeomFromGeoJSON(p_expect ->> 'face'), 4326)$q$,
    '1', 'ST_HausdorffDistance(face, jgeom)', 'core.hausdorff_m(face, jgeom)');
  -- 圓、方向數、距離在當地投影上算；路口面（兩條路面的重疊）和扣掉它都在 4326 上做：路口面的邊要正好在道路面的邊上。
  -- 在當地投影上切再轉回，1 km 的長邊會差約 1 cm（直線在兩邊不是同一條），路口和道路之間留下細縫（2026-12-03 試跑，第 244 項）
  PERFORM pg_temp.sub('core.cut_junction(geometry, double precision)',
    '3', 'ST_UnaryUnion(', 'core.union_safe(',
    '1', E'  roads bigint[] := ''{}'';\n', E'  roads bigint[] := ''{}'';\n  ls    int;        -- 0131：當地投影\n',
    '1', 'ST_SRID(p_pt) <> 3826', 'ST_SRID(p_pt) = 0',
    '1', '切路口要給一個點（EPSG:3826）', '切路口要給一個點（要有坐標系統）',
    '1', E'  -- 已經在路口面裡\n', E'  ls := core.local_srid(p_pt);\n  p_pt := ST_Transform(p_pt, ls);   -- 以下的點在當地投影；查表的外框轉回 4326\n  -- 已經在路口面裡\n',
    '1', 'AND ST_DWithin(g.geom, p_pt, p_tol)) THEN', 'AND g.geom && core.expand_m(ST_Transform(p_pt, 4326), p_tol) AND ST_DWithin(ST_Transform(g.geom, ls), p_pt, p_tol)) THEN',
    '1', 'g.geom && ST_Expand(p_pt, cl_tol) AND ST_DWithin(g.geom, p_pt, cl_tol)',
         'g.geom && core.expand_m(ST_Transform(p_pt, 4326), cl_tol) AND ST_DWithin(ST_Transform(g.geom, ls), p_pt, cl_tol)',
    '1', 'ST_Intersection(g.geom, ST_Expand(p_pt, 2 * arm_r))', 'ST_Intersection(ST_Transform(g.geom, ls), ST_Expand(p_pt, 2 * arm_r))',
    '1', 'g.geom && ST_Expand(p_pt, 2 * arm_r)', 'g.geom && core.expand_m(ST_Transform(p_pt, 4326), 3 * arm_r)',
    '1', E'  WITH s AS (\n', E'  disk := ST_Transform(disk, 4326);\n  WITH s AS (\n',
    '1', 'ST_DWithin(d.geom, p_pt, p_tol) AND ST_Area(d.geom) >= 1', 'ST_DWithin(ST_Transform(d.geom, ls), p_pt, p_tol) AND core.area_m(d.geom) >= 1',
    '1', 'ORDER BY ST_Distance(d.geom, p_pt), ST_Area(d.geom) DESC', 'ORDER BY ST_Distance(ST_Transform(d.geom, ls), p_pt), core.area_m(d.geom) DESC',
    '1', 'AND ST_Area(ST_Intersection(g.geom, j)) >= 0.5', 'AND core.area_m(ST_Intersection(g.geom, j)) >= 0.5',
    '1', E'    WHERE ST_Area(d.geom) >= 0.5;\n', E'    WHERE core.area_m(d.geom) >= 0.5;\n');

  PERFORM pg_temp.sub('core.trg_junction_end()', '1', 'ST_UnaryUnion(', 'core.union_safe(');

  -- 輸出與範圍查詢
  PERFORM pg_temp.sub('admin.featured_in_view(double precision, double precision, double precision, double precision, integer)',
    '1', 'ST_Transform(ST_MakeEnvelope(p_west, p_south, p_east, p_north, 4326), 3826)', 'ST_MakeEnvelope(p_west, p_south, p_east, p_north, 4326)');
  PERFORM pg_temp.sub('api.export_geoms_sql(jsonb, text)',
    '1', '-- 經緯度的範圍換成 3826 的外框（四個角都轉，取外框）', '-- 0131：資料就是經緯度，範圍直接用',
    '2', 'ST_Transform(ST_MakeEnvelope(%s, %s, %s, %s, 4326), 3826)', 'ST_MakeEnvelope(%s, %s, %s, %s, 4326)');
  PERFORM pg_temp.sub('api.export_features(jsonb, text)',
    '1', 'ST_AsGeoJSON(s.geom, 4, 0),   -- 0113：options 0＝不附 crs（預設 8 會在每個幾何裡附 EPSG:3826）',
         'ST_AsGeoJSON(s.geom, 9, 0),   -- 0131：經緯度 9 位（約 0.1 mm）；0113：options 0＝不附 crs');
  PERFORM pg_temp.sub('api.feature_outline(bigint)',
    '1', 'ST_AsGeoJSON(ST_Transform(ST_SimplifyPreserveTopology(sh.geom, 0.5), 4326), 7)',
         'ST_AsGeoJSON(ST_Transform(ST_SimplifyPreserveTopology(core.to_local(sh.geom), 0.5), 4326), 8)');
  PERFORM pg_temp.sub('api.filter_features(jsonb, text)',
    '1', E'->> 3)::float8, 4326), 3826);', E'->> 3)::float8, 4326);', '1', 'bbox := ST_Transform(ST_MakeEnvelope(', 'bbox := ST_MakeEnvelope(',
    '1', E'->> 1)::float8), 4326), 3826);', E'->> 1)::float8), 4326);', '1', 'ctr := ST_Transform(ST_SetSRID(', 'ctr := ST_SetSRID(',
    '1', 'c.rep_point <-> $2', 'core.near_key(c.rep_point, $2)');
  PERFORM pg_temp.sub('api.filter_in_view(jsonb, text)',
    '1', E'->> 3)::float8, 4326), 3826);', E'->> 3)::float8, 4326);', '1', 'bbox := ST_Transform(ST_MakeEnvelope(', 'bbox := ST_MakeEnvelope(');
  PERFORM pg_temp.sub('api.search_features(text, double precision, double precision, integer)',
    '1', 'ST_Transform(ST_SetSRID(ST_MakePoint(near_lon, near_lat), 4326), 3826)', 'ST_SetSRID(ST_MakePoint(near_lon, near_lat), 4326)',
    '1', 'COALESCE(vf.rep_point, k.rep_point) <-> p.near', 'core.near_key(COALESCE(vf.rep_point, k.rep_point), p.near)');
  PERFORM pg_temp.sub('tile.enqueue_all()', '1', 'ST_SetSRID(e::geometry, 3826)', 'ST_SetSRID(e::geometry, 4326)');
END $$;

DROP FUNCTION edit.to_3826(geometry);

-- ============================================================
-- 4. 逐筆驗證（不合就整支退回）
-- ============================================================
DO $$
DECLARE
  bad bigint; n bigint; mx float8; vc bigint;
BEGIN
  CREATE TEMP TABLE crs_cmp ON COMMIT DROP AS
  SELECT o.t, o.id, o.g AS g, x.geom AS n FROM crs_old o JOIN core.geom x ON o.t = 'core.geom' AND x.id = o.id::bigint
  UNION ALL SELECT o.t, o.id, o.g, x.geom FROM crs_old o JOIN ref.village x ON o.t = 'ref.village' AND x.village_code = o.id
  UNION ALL SELECT o.t, o.id, o.g, x.rep_point FROM crs_old o JOIN core.feature x ON o.t = 'core.feature' AND x.id = o.id::bigint;
  SELECT (SELECT count(*) FROM crs_old) - count(*) INTO bad FROM crs_cmp;
  IF bad <> 0 THEN RAISE EXCEPTION '0131 驗證：少了 % 筆', bad; END IF;
  ANALYZE crs_cmp;

  -- 頂點數改變的（長邊加點或修過）。對稱差用 1e-6 m 的格子：兩個形狀的邊幾乎重疊，不給格子 GEOS 會拋 TopologyException
  INSERT INTO core.crs_convert_log (table_name, row_id, repaired, points_old, points_new, diff_m2, wide, hausdorff_m)
  SELECT c.t, c.id, r.fixed, ST_NPoints(c.g), ST_NPoints(c.n),
         ST_Area(d.g), NOT ST_IsEmpty(ST_Buffer(d.g, -0.0025)),
         CASE WHEN r.fixed THEN ST_HausdorffDistance(c.g, ST_Transform(c.n, 3826)) END
  FROM crs_cmp c CROSS JOIN LATERAL (SELECT ST_Dimension(c.g) = 2 AND NOT ST_IsValid(ST_Transform(ST_Segmentize(c.g, 500), 4326)) AS fixed) r
  CROSS JOIN LATERAL (SELECT CASE WHEN r.fixed THEN
    ST_SymDifference(c.g, ST_CollectionExtract(ST_MakeValid(ST_Transform(c.n, 3826)), 3), 1e-6) END AS g OFFSET 0) d
  WHERE c.t <> 'core.feature' AND (r.fixed OR ST_NPoints(c.g) <> ST_NPoints(c.n));
  -- 代表點是推導的：移動超過 1 公分的記下來（形狀修過、長邊加過點的可能換位置；點在形狀上由 ST_PointOnSurface 保證）
  INSERT INTO core.crs_convert_log (table_name, row_id, repaired, points_old, points_new, hausdorff_m)
  SELECT c.t, c.id, false, 1, 1, ST_Distance(c.g, ST_Transform(c.n, 3826)) FROM crs_cmp c
  WHERE c.t = 'core.feature' AND ST_Distance(c.g, ST_Transform(c.n, 3826)) > 0.01;
  SELECT count(*) INTO n FROM crs_cmp c WHERE c.t = 'core.feature' AND c.n IS NULL;
  IF n > 0 THEN RAISE EXCEPTION '0131 驗證：% 筆圖徵轉換後沒有代表點', n; END IF;

END $$;

DO $$
DECLARE bad bigint; n bigint; mx float8; vc bigint;
BEGIN
  -- 沒修過的：每個頂點轉回 3826，和原本（長邊加過點的）逐點比，差不到 0.01 mm；點數不同時另一邊是 NULL，也算對不上
  SELECT count(*), max(ST_Distance(q.a, q.b)), count(*) FILTER (WHERE q.a IS NULL OR q.b IS NULL OR ST_Distance(q.a, q.b) > 1e-5)
  INTO n, mx, bad
  FROM (SELECT (ST_DumpPoints(CASE WHEN ST_Dimension(c.g) = 0 THEN c.g ELSE ST_Segmentize(c.g, 500) END)).geom AS a,
               (ST_DumpPoints(ST_Transform(c.n, 3826))).geom AS b
        FROM crs_cmp c
        WHERE c.t <> 'core.feature' AND NOT EXISTS (SELECT 1 FROM core.crs_convert_log l WHERE l.table_name = c.t AND l.row_id = c.id AND l.repaired)) q;
  IF n = 0 AND EXISTS (SELECT 1 FROM crs_old) THEN RAISE EXCEPTION '0131 驗證：沒有比到任何頂點'; END IF;
  IF bad <> 0 THEN RAISE EXCEPTION '0131 驗證：% 個頂點對不上（共 %，最大 % m）', bad, n, mx; END IF;
END $$;

DO $$
DECLARE bad bigint; n bigint; mx float8; vc bigint;
BEGIN
  -- 修過的：和原本形狀的差異，任何一處都不到 5 mm 寬（往內縮 2.5 mm 就不見）。不用面積當標準：
  -- 長邊上差 1 mm 面積就超過，小面積的一塊真的不見反而會過。Hausdorff 也不能用：拿掉沒有寬度的尖刺會到 43 m
  SELECT count(*), count(*) FILTER (WHERE wide IS DISTINCT FROM false), max(diff_m2) INTO n, bad, mx FROM core.crs_convert_log WHERE repaired;
  IF bad > 0 THEN RAISE EXCEPTION '0131 驗證：修過的 % 筆裡有 % 筆的差異寬達 5 mm（面積差最大 % 平方公尺）', n, bad, mx; END IF;
END $$;

DO $$
DECLARE bad bigint; n bigint; mx float8; vc bigint;
BEGIN
  -- 邊：每條邊的中點偏移小於 5 mm
  SELECT max(ST_Distance(s.geom, ST_Transform(ST_LineInterpolatePoint(ST_Transform(s.geom, 4326), 0.5), 3826))) INTO mx
  FROM crs_cmp c CROSS JOIN LATERAL ST_DumpSegments(ST_Segmentize(c.g, 500)) s WHERE ST_Dimension(c.g) > 0 AND ST_Length(s.geom) > 100;
  IF mx > 0.005 THEN RAISE EXCEPTION '0131 驗證：邊的中點偏 % m（應小於 5 mm）', mx; END IF;
END $$;

DO $$
DECLARE bad bigint; n bigint; mx float8; vc bigint;
BEGIN
  -- 代表點落在的村里不變（轉換前就不在的不算）。以村里為外層、逐村里查它的點：同一個村里的形狀連續用，
  -- 才不會每一點都重新解壓縮、重建索引（2026-12-03：任意順序的寫法跑 6 分鐘還沒結束）
  CREATE TEMP TABLE crs_pt ON COMMIT DROP AS
    SELECT f.id, f.village_code::text AS vc, o.g AS a, f.rep_point AS b
    FROM core.feature f JOIN crs_old o ON o.t = 'core.feature' AND o.id = f.id::text WHERE f.village_code IS NOT NULL;
  CREATE INDEX ON crs_pt (vc);
  ANALYZE crs_pt;
  CREATE TEMP TABLE crs_moved ON COMMIT DROP AS
    SELECT x.id, ST_Distance(ST_Boundary(v.g), x.a) AS d, ST_Distance(x.a, ST_Transform(x.b, 3826)) AS moved
    FROM crs_cmp v CROSS JOIN LATERAL (
      SELECT q.id, q.a, q.b FROM crs_pt q WHERE q.vc = v.id AND ST_Intersects(v.g, q.a) AND NOT ST_Intersects(v.n, q.b) OFFSET 0) x
    WHERE v.t = 'ref.village';
  -- 只有本來就在界線上（5 mm 內）、或推導的位置換過的才可以變
  SELECT count(*), max(d) INTO n, mx FROM crs_moved WHERE d > 0.005 AND moved <= 0.01;
  IF n > 0 THEN RAISE EXCEPTION '0131 驗證：% 筆圖徵的代表點不在原本的村里，離界線最遠 % m', n, mx; END IF;
  PERFORM core.refresh_feature_village(id) FROM crs_moved;
  INSERT INTO core.crs_convert_log (table_name, row_id, repaired, points_old, points_new, hausdorff_m)
    SELECT 'core.feature', id::text, false, 1, 1, moved FROM crs_moved ON CONFLICT DO NOTHING;
END $$;

DROP FUNCTION core.geom_to_4326(geometry);   -- 只有轉換時用

-- 改欄位型別會清掉那一欄的統計資料，不重算規劃器會選錯（症狀：圖磚、篩選突然變慢）
ANALYZE core.geom;
ANALYZE core.feature;
ANALYZE ref.village;

-- ============================================================
-- 5. 權限
-- ============================================================
REVOKE ALL ON FUNCTION edit.to_store(geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.hausdorff_m(geometry, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.dwithin_m(geometry, geometry, double precision) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.expand_m(geometry, double precision) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.near_key(geometry, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.union_safe(geometry) FROM PUBLIC;
