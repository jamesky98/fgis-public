-- 0059 關係調整之二：同一種角色存成一個形狀；接合不同筆的線改成新的 Merge；截斷改成一筆變兩筆
-- （決策紀錄第 26 條 2026-10-26～29 補充，使用者決定）
--
-- 1. 既有資料（2026-10-29 NAS 查，tools/check/counts_0059.sql）：同一筆、同一角色、同一單線標記有 2 個以上形狀的 3 筆，
--    各合成一個（Merge＝dissolve；兩塊都沿邊界相接，只收成 MultiPolygon 會是無效的幾何）：
--    二重溪 445563、大坑溪 445568 的河道面（水利署 H01＋同名 OSM 補的 H03）；測試資料「截斷接合甲」493200 的 2 段中心線。
--    留下 id 最小的形狀（來源照它的，兩筆都是水利署）；併進來的形狀 id、來源、建置方式、大小記在新的紀錄表 core.geom_dissolved
--    （使用者 2026-10-29 選；core.geom.provenance 由觸發器維護、寫進去的會被丟掉，決策紀錄第 11 條）。
--    併進來的形狀本身不刪（連結拿掉，異動有紀錄），同 0053 接合的做法。
-- 2. 唯一索引：同一筆、同一角色、同一單線標記只能有一個形狀；出入口除外（一個地標可以有好幾個出入口）。
--    只差在單線標記的（第 26 條 2026-10-27 例外二：水系 19、交通 1）照樣允許。
--    edit.add_water_geom 先擋、訊息看得懂（不等唯一索引報錯）；core.split_centerline_by_surface（0050）已有單線形狀時併進去。
-- 3. 截斷（edit.cut_water_line）：一筆水系變兩筆（使用者 2026-10-29）。斷點之後的段變成新的一筆，以「拆自」連回原本那筆；
--    新的一筆複製除外部識別碼以外的屬性（edit.clone_feature）；原本那筆的其他形狀（河道面、另一種單線標記的中心線）留著。
--    回傳值改成新的一筆的 id（原本是新形狀的 id）。拆開（edit.split_water）也改用 edit.clone_feature，並擋同一個形狀選兩次。
-- 4. 接合不同筆的線（edit.join_water_lines）＝新的 Merge：形狀接成一條、後選那筆的其他形狀依角色＋單線標記併進保留那筆
--    （有同一種的聯集，沒有的搬過去；主點保留那筆已經有就不留），後選那筆改為已合併、記「合併至」；
--    名稱、外部識別碼不帶過來；不寫 core.merge_record、不能解除。兩筆的版本號都要比對（參數多兩個，舊的 5 個參數版本拿掉）。
--    被合併那筆底下還有 Group 的子圖徵就擋下。edit.merge_water（0047，搬形狀、寫合併紀錄）不再使用，拿掉。
--
-- 本體複製自：edit.add_water_geom、edit.split_water（0049）；core.split_centerline_by_surface（0050）；
-- edit.water_line_link、edit.cut_water_line、edit.join_water_lines（0053）。只改註明 0059 的地方。
--
-- 改壞開關（冒煙測試檔頭）：one_shape_index_off、add_water_dup_raw、split_dup_geom（第 211 項）、dissolve_lines_no_merge、
-- center_split_new_shape（第 212 項）、cut_same_feature、cut_no_copy_names、cut_no_group、cut_no_length_check、cut_drops_single（第 197 項）、
-- merge_no_dissolve、merge_no_relation、merge_group_parent_ok（第 181 項）、join_no_drop_version（第 199 項）、
-- join_gap_ignored、join_keeps_b（第 198 項）。

SET LOCAL fgis.source = 'seed:0059';
SET LOCAL fgis.reason = '0059 同一種角色存成一個形狀；接合改成 Merge；截斷改成一筆變兩筆（決策紀錄第 26 條）';

-- ============================================================
-- 1. 共用函式
-- ============================================================

-- 同一種角色的幾個形狀合成一個（Merge＝dissolve）：面聯集（共用的邊消失）；線把頭尾相接的段接起來，每一段轉回原本的方向
-- （ST_Collect 兩個 MultiLineString 會變成 GeometryCollection，ST_LineMerge 對它回傳空的：先拆成單段再收）
CREATE OR REPLACE FUNCTION core.dissolve_shapes(p_role text, p_geoms geometry[]) RETURNS geometry
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT CASE WHEN p_role = 'centerline'
              THEN core.orient_like(ST_LineMerge(d.lines), d.lines)
              ELSE ST_Multi(ST_CollectionExtract(ST_Union(p_geoms), 3)) END
  FROM (SELECT ST_Collect(ARRAY(SELECT (ST_Dump(x)).geom FROM unnest(p_geoms) x)) AS lines) d
$$;
COMMENT ON FUNCTION core.dissolve_shapes(text, geometry[]) IS
  '同一種角色的形狀合成一個（面聯集、線頭尾接起來並保留方向）；0059，決策紀錄第 26 條 2026-10-29 補充';

-- 形狀合成的紀錄：哪個形狀併進了哪個形狀（使用者 2026-10-29 選另開一張表；provenance 由觸發器維護，寫進去的會被丟掉）。
-- 併進來的形狀本身留在 core.geom（連結拿掉）；匯入時水利署河道面補上的 OSM 部分沒有自己的形狀，from_geom_id 是 NULL
CREATE TABLE IF NOT EXISTS core.geom_dissolved (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  geom_id         bigint NOT NULL REFERENCES core.geom (id) ON DELETE CASCADE,   -- 保留的形狀（重新匯入換掉形狀時紀錄跟著刪）
  from_geom_id    bigint REFERENCES core.geom (id) ON DELETE SET NULL,           -- 併進來的形狀
  from_feature_id bigint REFERENCES core.feature (id) ON DELETE SET NULL,        -- 它原本屬於哪一筆
  source_code     text,
  method_code     text,
  area_m2         double precision,
  length_m        double precision,
  why             text NOT NULL,
  dissolved_at    timestamptz NOT NULL DEFAULT now(),
  dissolved_by    text
);
CREATE INDEX IF NOT EXISTS geom_dissolved_geom_idx ON core.geom_dissolved (geom_id);
CREATE INDEX IF NOT EXISTS geom_dissolved_from_idx ON core.geom_dissolved (from_geom_id);
COMMENT ON TABLE core.geom_dissolved IS
  '形狀合成的紀錄：併進來的形狀 id、原本屬於哪一筆、來源、建置方式、大小、原因（0059，決策紀錄第 26 條 2026-10-29 補充）';
REVOKE ALL ON core.geom_dissolved FROM PUBLIC;

-- 記一筆：形狀 p_gid（原本屬於 p_fid）併進了形狀 p_keep。要在 p_gid 的形狀還沒被改之前呼叫（記的是它當時的大小）
CREATE OR REPLACE FUNCTION core.note_dissolved(p_keep bigint, p_gid bigint, p_fid bigint, p_why text) RETURNS void
LANGUAGE sql SET search_path = pg_catalog, public, pg_temp AS $$
  INSERT INTO core.geom_dissolved (geom_id, from_geom_id, from_feature_id, source_code, method_code, area_m2, length_m, why, dissolved_by)
  SELECT p_keep, g.id, p_fid, g.source_code, g.method_code,
         CASE WHEN ST_Dimension(g.geom) = 2 THEN ST_Area(g.geom) END, CASE WHEN ST_Dimension(g.geom) = 1 THEN ST_Length(g.geom) END,
         p_why, core.current_actor()
  FROM core.geom g WHERE g.id = p_gid
$$;

-- ============================================================
-- 2. 既有資料：同一筆、同一角色、同一單線標記的形狀合成一個（出入口除外）
-- ============================================================
DO $$
DECLARE r record; keep bigint; rest bigint[]; x bigint; before float8; after float8; ok boolean; n_feat int := 0; n_shape int := 0;
BEGIN
  FOR r IN
    SELECT fg.feature_id, fg.role, fg.as_shape, array_agg(fg.geom_id ORDER BY fg.geom_id) AS gids, f.name
    FROM core.feature_geom fg JOIN core.feature f ON f.id = fg.feature_id
    WHERE fg.role <> 'entrance'
    GROUP BY fg.feature_id, fg.role, fg.as_shape, f.name HAVING count(*) > 1
    ORDER BY fg.feature_id, fg.role, fg.as_shape
  LOOP
    IF r.role NOT IN ('centerline', 'surface', 'site', 'footprint') THEN
      RAISE EXCEPTION '0059：圖徵 %（%）的 % 有 % 個形狀，點不能合成一個：請先人工處理', r.feature_id, r.name, r.role, cardinality(r.gids);
    END IF;
    keep := r.gids[1];
    rest := r.gids[2:];
    -- 合成前的總量（面：聯集的面積；線：長度和），合成後要相同
    SELECT CASE WHEN r.role = 'centerline' THEN sum(ST_Length(g.geom)) ELSE ST_Area(ST_Union(g.geom)) END INTO before
    FROM core.geom g WHERE g.id = ANY (r.gids);
    FOREACH x IN ARRAY rest LOOP
      PERFORM core.note_dissolved(keep, x, r.feature_id, '0059：同一種角色存成一個形狀');
    END LOOP;
    UPDATE core.geom
    SET geom = core.dissolve_shapes(r.role, ARRAY(SELECT g.geom FROM core.geom g WHERE g.id = ANY (r.gids) ORDER BY g.id))
    WHERE id = keep;
    SELECT ST_IsValid(g.geom), CASE WHEN r.role = 'centerline' THEN ST_Length(g.geom) ELSE ST_Area(g.geom) END INTO ok, after
    FROM core.geom g WHERE g.id = keep;
    IF NOT ok OR abs(after - before) > 0.01 THEN
      RAISE EXCEPTION '0059：圖徵 %（%）合成後的形狀不對（有效 %、合成前 %、合成後 %）', r.feature_id, r.name, ok, before, after;
    END IF;
    DELETE FROM core.feature_geom_class WHERE feature_id = r.feature_id AND geom_id = ANY (rest);
    DELETE FROM core.feature_geom WHERE feature_id = r.feature_id AND geom_id = ANY (rest);
    RAISE NOTICE '0059 合成一個形狀：% %（%）% 個 → 形狀 %（% 塊，%）', r.feature_id, r.name,
      r.role || CASE WHEN r.as_shape THEN '、單線' ELSE '' END, cardinality(r.gids), keep,
      (SELECT ST_NumGeometries(geom) FROM core.geom WHERE id = keep),
      round(after::numeric, 1) || CASE WHEN r.role = 'centerline' THEN ' m' ELSE ' m²' END;
    n_feat := n_feat + 1;
    n_shape := n_shape + cardinality(rest);
  END LOOP;
  RAISE NOTICE '0059 合成一個形狀：共 % 筆、併掉 % 個形狀', n_feat, n_shape;
END $$;
-- 上面刪連結留下延後的完整性檢查（t95_integrity）：排隊中的觸發器事件沒跑完不能建索引（cannot CREATE INDEX … pending trigger events），
-- 先在這裡跑完（2026-10-29 NAS 試跑踩到）。延後的約束只有各表的 t95_integrity（0004、0054），跑完改回延後
SET CONSTRAINTS core.t95_integrity IMMEDIATE;
SET CONSTRAINTS core.t95_integrity DEFERRED;

-- ============================================================
-- 3. 唯一索引
-- ============================================================
CREATE UNIQUE INDEX IF NOT EXISTS feature_geom_one_shape_uq ON core.feature_geom (feature_id, role, as_shape) WHERE role <> 'entrance';
COMMENT ON INDEX core.feature_geom_one_shape_uq IS
  '同一筆、同一角色、同一單線標記只能有一個形狀（多塊收進同一個 Multi）；出入口除外（0059，決策紀錄第 26 條）';

-- ============================================================
-- 4. 新增水系的線、面：已經有同一種的先擋（0049 的本體）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.add_water_geom(p_id bigint, p_role text, p_geom geometry) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE gid bigint;
BEGIN
  -- 0059：同一種角色、同一單線標記只能有一個形狀（唯一索引）；訊息講清楚要用什麼工具
  IF EXISTS (SELECT 1 FROM core.feature_geom fg WHERE fg.feature_id = p_id AND fg.role = p_role
             AND fg.as_shape = (p_role = 'centerline'
                                AND NOT EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = p_id AND s.role = 'surface'))) THEN
    RAISE EXCEPTION '這筆水系已經有%了：要多畫一%，請選它的%用「%」',
      CASE WHEN p_role = 'centerline' THEN '中心線' ELSE '河道面' END, CASE WHEN p_role = 'centerline' THEN '段' ELSE '塊' END,
      CASE WHEN p_role = 'centerline' THEN '線' ELSE '面' END, CASE WHEN p_role = 'centerline' THEN '加一段' ELSE '加一塊' END;
  END IF;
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

-- ============================================================
-- 5. 中心線在自己的面的邊界切開（0050 的本體）：已經有單線的形狀時，面外那段併進去
-- ============================================================
CREATE OR REPLACE FUNCTION core.split_centerline_by_surface(p_feature bigint, p_min_m numeric DEFAULT 5) RETURNS integer
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  surf geometry;
  r    record;
  ins  geometry;
  outs geometry;
  gid  bigint;
  sg   bigint;
  n    integer := 0;
BEGIN
  SELECT ST_Union(g.geom) INTO surf
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.feature_id = p_feature AND fg.role = 'surface';
  IF surf IS NULL THEN
    RETURN 0;
  END IF;
  FOR r IN
    SELECT fg.geom_id, fg.min_zoom, fg.max_zoom, fg.src, g.geom, g.source_code, g.method_code
    FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
    WHERE fg.feature_id = p_feature AND fg.role = 'centerline' AND NOT fg.as_shape
    ORDER BY fg.geom_id
  LOOP
    -- 0059：這筆已經有標單線的中心線（同一種只能有一個形狀）
    SELECT fg.geom_id INTO sg FROM core.feature_geom fg WHERE fg.feature_id = p_feature AND fg.role = 'centerline' AND fg.as_shape;
    -- 用面的邊界切開，每一段以中點判斷在面裡還是面外
    SELECT ST_Collect(p.geom) FILTER (WHERE ST_Covers(surf, ST_LineInterpolatePoint(p.geom, 0.5))),
           ST_Collect(p.geom) FILTER (WHERE NOT ST_Covers(surf, ST_LineInterpolatePoint(p.geom, 0.5)))
    INTO ins, outs
    FROM ST_Dump(ST_Split(r.geom, ST_Boundary(surf))) p
    WHERE ST_GeometryType(p.geom) = 'ST_LineString' AND ST_Length(p.geom) > 0;
    IF outs IS NULL OR ST_Length(outs) < p_min_m THEN
      CONTINUE;
    END IF;
    IF ins IS NULL OR ST_Length(ins) < p_min_m THEN
      IF sg IS NULL THEN
        UPDATE core.feature_geom SET as_shape = true WHERE feature_id = p_feature AND geom_id = r.geom_id AND role = 'centerline';
      ELSE
        -- 0059：整條併進已有的單線形狀
        UPDATE core.geom SET geom = core.dissolve_shapes('centerline', ARRAY[geom, r.geom]) WHERE id = sg;
        DELETE FROM core.feature_geom WHERE feature_id = p_feature AND geom_id = r.geom_id AND role = 'centerline';
      END IF;
      n := n + 1;
      CONTINUE;
    END IF;
    -- 相連的段接起來，再把每一段轉回原本的方向。一般的 ST_LineMerge 可能把方向接反；保留方向的 ST_LineMerge(g, true)
    -- 要 GEOS 3.11，NAS 的 postgis/postgis:17-3.5 是對 GEOS 3.9 編譯的，不能用（2026-10-24 試跑；踩過的坑第三節）
    ins := core.orient_like(ST_LineMerge(ins), r.geom);
    outs := core.orient_like(ST_LineMerge(outs), r.geom);
    UPDATE core.geom SET geom = ins WHERE id = r.geom_id;
    IF sg IS NOT NULL THEN
      -- 0059：面外那段併進已有的單線形狀
      UPDATE core.geom SET geom = core.dissolve_shapes('centerline', ARRAY[geom, outs]) WHERE id = sg;
    ELSE
      INSERT INTO core.geom (geom, source_code, method_code) VALUES (outs, r.source_code, r.method_code) RETURNING id INTO gid;
      INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom, max_zoom, src, as_shape)
      VALUES (p_feature, gid, 'centerline', r.min_zoom, r.max_zoom, r.src, true);
    END IF;
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;
COMMENT ON FUNCTION core.split_centerline_by_surface(bigint, numeric) IS
  '中心線在自己的面的邊界切開，面外那段標單線（已有單線形狀時併進去）；回傳處理了幾條（0050、0059）';

-- ============================================================
-- 6. 複製一筆圖徵（截斷、拆開共用；使用者 2026-10-29：除外部識別碼以外全部）：
--    名稱、簡稱、別名等所有名稱、分類與分類屬性、狀態、存在時間、屬性、換成面的級別、所屬的 Group（當子圖徵）。
--    欄位來源（provenance）由觸發器重新蓋章，不複製。
--    不複製：外部識別碼（留在原本那筆，重新匯入才對得回去）、形狀、其他關係、重要地標設定。回傳新的一筆的 id
-- ============================================================
CREATE OR REPLACE FUNCTION edit.clone_feature(p_id bigint) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE nid bigint;
BEGIN
  INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec, attrs, display_rank, shape_zoom)
  SELECT name, status, exist_from, exist_from_prec, exist_to, exist_to_prec, attrs, display_rank, shape_zoom
  FROM core.feature WHERE id = p_id
  RETURNING id INTO nid;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary, attrs)
  SELECT nid, type_code, is_primary, attrs FROM core.feature_class WHERE feature_id = p_id;
  INSERT INTO core.feature_name (feature_id, name, name_type, lang, valid_from, valid_to)
  SELECT nid, name, name_type, lang, valid_from, valid_to FROM core.feature_name WHERE feature_id = p_id ORDER BY id;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status, evidence)
  SELECT nid, to_feature, rel_type, valid_from, review_status, evidence
  FROM core.feature_relation WHERE from_feature = p_id AND rel_type = 'grouped_in' AND valid_to IS NULL;
  RETURN nid;
END
$$;

-- ============================================================
-- 7. 拆開（0049 的本體）：新的一筆用 edit.clone_feature；同一個形狀選兩次擋下；拆出去的形狀沿用連結的比例尺、分類
-- ============================================================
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
  glink  core.feature_geom%ROWTYPE;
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
  -- 0059：同一個形狀只能列一次（列兩次會替新的一筆建兩個同一種的形狀）
  IF (SELECT count(*) <> count(DISTINCT e ->> 'geomId') FROM jsonb_array_elements(p_take) e) THEN
    RAISE EXCEPTION '同一條線（同一個面）只能列一次：要拆出去的段（塊）請放在同一項的 parts 裡';
  END IF;

  -- 新的一筆：複製原本的屬性（0059：除外部識別碼以外全部；使用者決定：先複製再改）
  nid := edit.clone_feature(p_id);

  FOR item IN SELECT * FROM jsonb_array_elements(p_take) LOOP
    gid := (item ->> 'geomId')::bigint;
    SELECT fg.* INTO glink FROM core.feature_geom fg
    WHERE fg.feature_id = p_id AND fg.geom_id = gid AND fg.role IN ('centerline', 'surface');
    IF NOT FOUND THEN
      RAISE EXCEPTION '形狀 % 不是這筆水系的線或面', gid;
    END IF;
    PERFORM edit.check_geom_version(gid, (item ->> 'version')::integer);
    SELECT * INTO g FROM core.geom WHERE id = gid;
    cur := g.geom;
    IF item ? 'geometry' AND item -> 'geometry' <> 'null'::jsonb THEN
      cur := ST_Transform(ST_SetSRID(ST_Force2D(ST_GeomFromGeoJSON(item ->> 'geometry')), 4326), 3826);
      cur := CASE WHEN glink.role = 'centerline' THEN edit.check_line(cur, '水系') ELSE ST_Multi(edit.check_area(cur, '水系')) END;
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
      -- 0049：拆出去的那幾段沿用原本的「單線」標記；0059：也沿用比例尺與形狀的分類
      INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom, max_zoom, src, as_shape, type_code)
      VALUES (nid, ngid, glink.role, glink.min_zoom, glink.max_zoom, glink.src, glink.as_shape, glink.type_code);
      INSERT INTO core.feature_geom_class (feature_id, geom_id, type_code)
      SELECT nid, ngid, type_code FROM core.feature_geom_class WHERE feature_id = p_id AND geom_id = gid;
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
-- 8. 形狀 p_gid 是不是水系的線（0053 的本體）：0059 起「重複」的也擋
-- ============================================================
CREATE OR REPLACE FUNCTION edit.water_line_link(p_gid bigint, p_what text) RETURNS core.feature_geom
LANGUAGE plpgsql AS $$
DECLARE l core.feature_geom%ROWTYPE;
BEGIN
  SELECT fg.* INTO l FROM core.feature_geom fg
  WHERE fg.geom_id = p_gid AND fg.role = 'centerline' AND core.is_water(fg.feature_id)
  ORDER BY fg.feature_id LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION '形狀 % 不是水系的線，不能%', p_gid, p_what;
  END IF;
  IF (SELECT status FROM core.feature WHERE id = l.feature_id) IN ('merged', 'duplicate') THEN
    RAISE EXCEPTION '這條線所屬的水系已經被合併（或標為重複），不能%', p_what;
  END IF;
  RETURN l;
END
$$;

-- ============================================================
-- 9. 截斷（0053 的本體）：0059 起一筆變兩筆。p_keep 留在原本那筆、p_take 變成新的一筆（複製屬性、「拆自」連回原本那筆）；
--    原本那筆的其他形狀留著。回傳新的一筆的 id
-- ============================================================
CREATE OR REPLACE FUNCTION edit.cut_water_line(p_gid bigint, p_base integer, p_keep geometry, p_take geometry)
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
  l := edit.water_line_link(p_gid, '截斷');
  PERFORM 1 FROM core.feature WHERE id = l.feature_id FOR NO KEY UPDATE;   -- 0059：要複製它的屬性，先鎖住
  PERFORM edit.check_geom_version(p_gid, p_base);
  SELECT geom INTO og FROM core.geom WHERE id = p_gid;
  kg := edit.check_line(p_keep, '截斷後留下的那條線');
  tg := edit.check_line(p_take, '截斷出來的那條線');
  IF ST_HausdorffDistance(ST_Collect(kg, tg), og) > tol
     OR abs(ST_Length(kg) + ST_Length(tg) - ST_Length(og)) > tol THEN
    RAISE EXCEPTION '截斷後的兩條線和原本的線對不起來（截斷時不能改形狀；請重新載入後再截斷）';
  END IF;
  UPDATE core.geom SET geom = kg, method_code = 'manual_digitize' WHERE id = p_gid;
  nid := edit.clone_feature(l.feature_id);
  INSERT INTO core.geom (geom, source_code, method_code)
  SELECT tg, g.source_code, 'manual_digitize' FROM core.geom g WHERE g.id = p_gid
  RETURNING id INTO ngid;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom, max_zoom, src, as_shape, type_code)
  VALUES (nid, ngid, 'centerline', l.min_zoom, l.max_zoom, l.src, l.as_shape, l.type_code);
  INSERT INTO core.feature_geom_class (feature_id, geom_id, type_code)
  SELECT nid, ngid, type_code FROM core.feature_geom_class WHERE feature_id = l.feature_id AND geom_id = p_gid;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (nid, l.feature_id, 'split_from', core.today_tw(), 'confirmed');
  PERFORM edit.bump_version(l.feature_id);
  RETURN nid;
END
$$;

-- ============================================================
-- 10. Merge 的後半（接合不同筆的線用）：p_drop 的其他形狀依角色＋單線標記併進 p_keep，p_drop 改為已合併、記「合併至」。
--     名稱、外部識別碼不帶過來（Merge：另一筆的屬性不保留）；不寫 core.merge_record、不能解除。呼叫端先比對兩筆的版本號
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
    SELECT fg.geom_id INTO kg FROM core.feature_geom fg WHERE fg.feature_id = p_keep AND fg.role = l.role AND fg.as_shape = l.as_shape;
    IF l.role = 'entrance' OR kg IS NULL THEN
      -- 保留那筆沒有這一種（出入口可以好幾個）：直接搬過去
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
-- 11. 接合（0053 的本體）：同一筆的兩條線（只差在單線標記）照舊；不同筆＝Merge（p_keep_base、p_drop_base 是兩筆的版本號）
-- ============================================================
DROP FUNCTION IF EXISTS edit.join_water_lines(bigint, integer, bigint, integer, geometry);
CREATE OR REPLACE FUNCTION edit.join_water_lines(p_a bigint, p_a_base integer, p_b bigint, p_b_base integer, p_geom geometry,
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
  g   geometry;
  sv  numeric := core.setting_value('edit.shared_vertex_m');
  tol numeric := GREATEST(core.setting_value('edit.shared_vertex_m'), core.setting_value('edit.geom_moved_m'));
  gap float8;
BEGIN
  PERFORM edit.require_actor();
  IF p_a IS NULL OR p_b IS NULL OR p_a = p_b THEN
    RAISE EXCEPTION '請選另一條線來接合';
  END IF;
  la := edit.water_line_link(p_a, '接合');
  lb := edit.water_line_link(p_b, '接合');
  -- 0059：不同筆＝Merge，兩筆的版本號都要比對（依 id 順序上鎖）
  IF la.feature_id <> lb.feature_id THEN
    PERFORM edit.check_version(LEAST(la.feature_id, lb.feature_id),
                               CASE WHEN la.feature_id < lb.feature_id THEN p_keep_base ELSE p_drop_base END);
    PERFORM edit.check_version(GREATEST(la.feature_id, lb.feature_id),
                               CASE WHEN la.feature_id < lb.feature_id THEN p_drop_base ELSE p_keep_base END);
  END IF;
  -- 依 id 順序上鎖（同合併）
  PERFORM edit.check_geom_version(LEAST(p_a, p_b), CASE WHEN p_a < p_b THEN p_a_base ELSE p_b_base END);
  PERFORM edit.check_geom_version(GREATEST(p_a, p_b), CASE WHEN p_a < p_b THEN p_b_base ELSE p_a_base END);
  SELECT geom INTO ga FROM core.geom WHERE id = p_a;
  SELECT geom INTO gb FROM core.geom WHERE id = p_b;
  SELECT min(ST_Distance(x.p, y.p)) INTO gap
  FROM (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(ga) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(ga) d) x
  CROSS JOIN (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(gb) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(gb) d) y;
  IF gap IS NULL OR gap > sv THEN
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
  PERFORM core.note_dissolved(p_a, p_b, lb.feature_id, '接合');
  UPDATE core.geom SET geom = g, method_code = 'manual_digitize' WHERE id = p_a;
  DELETE FROM core.feature_geom WHERE feature_id = lb.feature_id AND geom_id = p_b AND role = 'centerline';
  IF la.feature_id <> lb.feature_id THEN
    PERFORM edit.merge_into(la.feature_id, lb.feature_id);
    PERFORM edit.bump_version(la.feature_id);
  ELSE
    PERFORM edit.touch_feature(la.feature_id);
  END IF;
END
$$;

-- ============================================================
-- 12. 舊的水系合併（0047：搬形狀、寫合併紀錄）不再使用
-- ============================================================
DROP FUNCTION IF EXISTS edit.merge_water(bigint, bigint, integer, integer);

-- ============================================================
-- 13. 權限：新函式不給 PUBLIC（踩過的坑第四節）；截斷、接合、拆開只給後端
-- ============================================================
REVOKE ALL ON FUNCTION core.dissolve_shapes(text, geometry[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.note_dissolved(bigint, bigint, bigint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.clone_feature(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.merge_into(bigint, bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.add_water_geom(bigint, text, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.water_line_link(bigint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.split_centerline_by_surface(bigint, numeric) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.split_water(bigint, integer, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.cut_water_line(bigint, integer, geometry, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.join_water_lines(bigint, integer, bigint, integer, geometry, integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.split_water(bigint, integer, jsonb) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.cut_water_line(bigint, integer, geometry, geometry) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.join_water_lines(bigint, integer, bigint, integer, geometry, integer, integer) TO fgis_app;
