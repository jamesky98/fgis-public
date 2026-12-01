-- 0087 交通的編輯 T2a：路口（開發期程第 9 項；決策紀錄第 36 條，使用者 2026-11-10、11-11 決定）
--
-- 路口是自己的圖徵（主分類「道路」TRN.9420000，名稱自動「甲路／乙路口」），帶一個路口面；路口面是兩條以上道路的道路面重疊、
-- 包含交會點的那一塊，從各條道路自己的道路面扣掉，改成道路與路口一起連結這個面（第 34 條：一個面可以被好幾筆連結）。
-- 路口以 Group 歸入交會的各條道路。只有地面道路參加（第 36 條：高架之間的交會不切、高架與平面交叉不算；地下道同理）。
--
-- 1. core.feature_geom.drawn：共用的面只由一筆畫。路口面在路口底下 true、在道路底下 false；其他形狀都是 true（預設）。
--    core.v_line_area（pub.transport_area → GeoServer、Martin 都讀它）只輸出 drawn 的列：同一個面只畫一次、點到的是路口。
--    路口面沒有自己的換成面級別（路口沒有中心線）：取共用它的道路裡最早換成面的（有一條路畫成面，路口就要在，路面才不會破洞）。
-- 2. core.refresh_shape_width 先融合再量：道路面被路口切成好幾塊，各塊周長相加會把切口算進去，寬度變小、換成面的級別往後延。
--    融合後往外、往內各 1 cm 閉合接縫（切開的面和路口面融合會留下幾乎沒有寬度的裂縫，周長把裂縫兩側都算進去）。
--    現有的面寬照新算法全部重算一次（同一筆的面原本就相接、重疊的，寬度會跟著變）。
-- 3. core.cut_junction(點)：在一個交會點切出路口（批次與 T2b 編輯頁的工具都用它，規則只寫這裡）。
--    參加的道路（core.junction_road）：使用中、主分類在「道路」底下（不含「道路」這一層本身＝路口、不含道路構造物及附屬設施）、
--    有中心線、地面（level 空或 ground）。
--    交會的道路＝中心線經過這一點（5 m 內）的參加道路；10 m 內要有 3 個以上的方向（只有 2 個是同一條路的接續或轉彎，不是路口）。
--    路口面＝交會的道路自己的道路面（不是共用的面）兩兩重疊的聯集，只取以這一點為圓心、半徑＝交會道路裡最寬兩條的面寬相加的圓內，
--    包含交會點（1 m 內）的那一塊（只用交會的道路、只取圓內：附近別條路的重疊不會一路接進來）。
--    道路面和路口面重疊 0.5 m² 以上的道路都扣掉、連結這個面、Group 歸入（使用者 2026-11-11：四級道路蓋在路口面上也一起）。
--    名稱：交會、而且有扣到的道路的名稱，以 core.search_norm 去重（台／臺、全形半形、空白算同一條），依級別（國道、省道、縣道、
--    鄉道、一～四級、其他）再依名稱排，以「／」連接加「口」；都沒有名稱時留空。
--    已經在路口面裡的點不能再切。只給擁有者（批次）；T2b 的編輯頁工具另包一層檢查操作者與版本號。
-- 4. 結束路口（歇業、已消失；表單、刪除、匯入每條路都經過，觸發器 t51_junction_end）：路口面併回每一條連結它的道路
--    （併進那條路自己碰到它的道路面；沒有就另加一個面），道路的連結拿掉、Group 結束（使用者 2026-11-11：面併回各條道路）。
--    三條以上交會時，併回的面可能比切之前多一點（另外兩條路重疊、這條路原本沒有的部分）：都在別條路的路面上，地圖看不出來。
-- 5. 結束道路：路口不擋（edit.check_no_active_parts、active_parts_of 不算路口），路口歸入這條路的 Group 結束；路口與它的面不動。
--    「路口」＝和它的 Group 父圖徵共用道路面的子圖徵（core.is_junction_of）。
-- 6. edit.shape 多一欄 drawn：編輯頁讀形狀時同一個形狀先列畫它的那筆（後端排序；點路口面選到路口）。
--
-- 本體複製自：core.v_line_area（0056）、core.refresh_shape_width（0051）、edit.check_no_active_parts、edit.active_parts_of（0062）、
-- edit.shape（0074），只改註明 0087 的地方。
-- 改壞開關（冒煙測試檔頭）：shared_face_twice、junction_zoom_own、width_no_dissolve、width_keeps_cracks、junction_blocks_road、
-- junction_end_keeps_face、junction_cut_elevated、junction_cut_no_lv4、junction_joint_ok、junction_no_clip、junction_other_roads、
-- junction_name_variant（第 244 項）。

SET LOCAL fgis.source = 'seed:0087';
SET LOCAL fgis.reason = '0087 路口：共用的路口面、切路口、結束時併回（開發期程第 9 項，決策紀錄第 36 條）';

INSERT INTO ref.geom_method (code, name_zh) VALUES
  ('junction_overlap', '由交會道路的道路面重疊切出（路口面）')
ON CONFLICT (code) DO NOTHING;

-- ============================================================
-- 1. 共用的面只由一筆畫
-- ============================================================
ALTER TABLE core.feature_geom ADD COLUMN IF NOT EXISTS drawn boolean NOT NULL DEFAULT true;
COMMENT ON COLUMN core.feature_geom.drawn IS
  '地圖上由這一筆畫這個形狀（0087）。共用的路口面：路口 true、道路 false；其他形狀都是 true。core.cut_junction 設定，不要手動改';

CREATE OR REPLACE VIEW core.v_line_area AS
SELECT vf.id, g.id AS geom_id, vf.name, COALESCE(fg.type_code, vf.primary_type) AS type_code, fg.role,
       split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) AS main_code,
       CASE WHEN fg.role = 'surface'
            THEN COALESCE((SELECT sz.zoom FROM core.v_shape_zoom sz WHERE sz.feature_id = vf.id),
                          -- 0087：共用的面（路口面）沒有自己的換成面級別：取共用它的道路裡最早換成面的（有一條路畫成面，路口就要在）
                          (SELECT min(jz.zoom) FROM core.feature_geom o JOIN core.v_shape_zoom jz ON jz.feature_id = o.feature_id
                           WHERE o.geom_id = fg.geom_id AND o.role = 'surface' AND o.feature_id <> vf.id AND NOT o.drawn),   -- 改壞開關 junction_zoom_own
                          fg.min_zoom, d.min_zoom)
            ELSE COALESCE(fl.min_zoom, fg.min_zoom, d.min_zoom) END::smallint AS min_zoom,
       COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint AS z_order, d.sort_key, d.style_key,
       CASE WHEN fg.role = 'centerline' THEN COALESCE(fl.label_min_zoom, d.label_min_zoom) ELSE d.label_min_zoom END AS label_min_zoom,
       d.label_field,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role IN ('centerline', 'surface')
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = fg.role
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id                      -- 0056：重要地標
WHERE split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) IN ('TRN', 'WTR')
  AND fg.drawn   -- 0087：共用的面只由一筆畫（路口面由路口畫，道路不畫）；改壞開關 shared_face_twice
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type));

-- ============================================================
-- 2. 面寬先融合再量（0051 的本體）
-- ============================================================
CREATE OR REPLACE FUNCTION core.refresh_shape_width(p_feature bigint) RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE w double precision;
BEGIN
  -- 0087：先融合再量（路口切開之後道路面分成好幾塊，各塊周長相加會把切口算進去，寬度變小、換成面的級別往後延）。
  -- 融合後再往外 1 cm、往內 1 cm 閉合接縫：切開的面和路口面的邊差在浮點尾數，融合會留下幾乎沒有寬度的裂縫，
  -- 面積不變、周長卻把裂縫兩側都算進去（2026-11-11 真實資料：面積差 ≤ 0.36 m²，周長中位數多 22.9 m、最多 197.6 m）
  SELECT 2 * ST_Area(u.g) / NULLIF(ST_Perimeter(u.g), 0) INTO w   -- 改壞開關 width_no_dissolve
  FROM (SELECT ST_Buffer(ST_Buffer(ST_UnaryUnion(c.raw), 0.01, 'join=mitre'), -0.01, 'join=mitre') AS g, c.raw   -- 改壞開關 width_keeps_cracks
        FROM (SELECT ST_Collect(g.geom) AS raw
              FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
              WHERE fg.feature_id = p_feature AND fg.role = 'surface') c) u;
  IF w IS NULL OR w <= 0 THEN
    DELETE FROM core.feature_shape_width WHERE feature_id = p_feature;
  ELSE
    INSERT INTO core.feature_shape_width (feature_id, width_m) VALUES (p_feature, w)
    ON CONFLICT (feature_id) DO UPDATE SET width_m = EXCLUDED.width_m
    WHERE core.feature_shape_width.width_m IS DISTINCT FROM EXCLUDED.width_m;
  END IF;
END $$;
-- 現有的面寬照新的算法重算（換成面的級別可能跟著變：同一筆的面彼此相接、重疊時，原本把相接的邊與重疊算了兩次）
SELECT count(core.refresh_shape_width(x.feature_id)) AS "0087 面寬重算筆數"
FROM (SELECT DISTINCT feature_id FROM core.feature_geom WHERE role = 'surface') x;

-- ============================================================
-- 3. 路口
-- ============================================================
-- 路口＝和它的 Group 父圖徵共用道路面的子圖徵
CREATE OR REPLACE FUNCTION core.is_junction_of(p_child bigint, p_parent bigint) RETURNS boolean
LANGUAGE sql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM core.feature_geom c
                 JOIN core.feature_geom p ON p.geom_id = c.geom_id AND p.feature_id = p_parent AND p.role = 'surface'
                 WHERE c.feature_id = p_child AND c.role = 'surface')
$$;
REVOKE ALL ON FUNCTION core.is_junction_of(bigint, bigint) FROM PUBLIC;

-- 參加路口的道路：使用中、主分類在「道路」底下（不含道路這一層本身＝路口、不含道路構造物及附屬設施）、有中心線、地面
CREATE OR REPLACE FUNCTION core.junction_road(p_id bigint) RETURNS boolean
LANGUAGE sql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT EXISTS (
    SELECT 1 FROM core.v_visible_feature vf
    WHERE vf.id = p_id
      AND vf.primary_type LIKE 'TRN.942%' AND vf.primary_type <> 'TRN.9420000' AND vf.primary_type NOT LIKE 'TRN.94209%'
      AND COALESCE(NULLIF(vf.attrs ->> 'level', ''), 'ground') = 'ground'   -- 改壞開關 junction_cut_elevated
      AND EXISTS (SELECT 1 FROM core.feature_geom c WHERE c.feature_id = vf.id AND c.role = 'centerline'))
$$;
REVOKE ALL ON FUNCTION core.junction_road(bigint) FROM PUBLIC;

-- 在交會點切出路口，回傳路口的圖徵 id（點是 EPSG:3826）
-- 1. 交會的道路：中心線經過這一點（5 m 內）的地面道路。這一點 10 m 內的中心線要有 3 個以上的方向
--    （只有 2 個＝同一條路的兩段接在一起、或轉彎換名，不是路口）。
-- 2. 路口面：交會的道路自己的道路面兩兩重疊的聯集，只取以這一點為圓心、半徑＝交會道路裡最寬兩條的面寬相加的圓內，
--    包含這一點（p_tol 內）的那一塊。只用交會的道路、只取圓內：附近別條路的重疊不會接進來（2026-11-11 第一次試跑，
--    用範圍內所有道路時最大的路口面 4,556 m²、連到 7 條道路）。
-- 3. 道路面和路口面重疊 0.5 m² 以上的地面道路都扣掉、連結這個面、Group 歸入（四級道路蓋在路口面上也一起，使用者 2026-11-11）。
-- 4. 名稱：交會、而且有扣到的道路，名稱以 core.search_norm 去重（台／臺、全形半形、空白算同一個；顯示級別高的那筆的寫法），
--    依級別再依名稱排，以「／」連接加「口」；都沒有名稱時留空。
CREATE OR REPLACE FUNCTION core.cut_junction(p_pt geometry, p_tol double precision DEFAULT 1.0) RETURNS bigint
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  cl_tol constant double precision := 5;    -- 中心線離這一點多近算經過（批次的交會點 3 m 內聚成一處、取中心）
  arm_r  constant double precision := 10;   -- 數方向的圓半徑
  xr    bigint[];
  arms  int;
  rad   double precision;
  disk  geometry;
  ov    geometry;
  j     geometry;
  jid   bigint;
  nid   bigint;
  nm    text;
  srcc  text;
  r     record;
  rem   geometry;
  roads bigint[] := '{}';
BEGIN
  IF p_pt IS NULL OR ST_SRID(p_pt) <> 3826 OR GeometryType(p_pt) <> 'POINT' THEN
    RAISE EXCEPTION '切路口要給一個點（EPSG:3826）';
  END IF;
  -- 已經在路口面裡
  IF EXISTS (SELECT 1 FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
             WHERE fg.role = 'surface' AND NOT fg.drawn AND ST_DWithin(g.geom, p_pt, p_tol)) THEN
    RAISE EXCEPTION '這裡已經有路口';
  END IF;

  -- 1. 交會的道路與方向數
  SELECT array_agg(DISTINCT fg.feature_id ORDER BY fg.feature_id) INTO xr
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.role = 'centerline' AND g.geom && ST_Expand(p_pt, cl_tol) AND ST_DWithin(g.geom, p_pt, cl_tol)
    AND core.junction_road(fg.feature_id);
  IF COALESCE(cardinality(xr), 0) < 2 THEN
    RAISE EXCEPTION '這裡沒有兩條以上的地面道路經過，不是路口';
  END IF;
  SELECT count(*) INTO arms
  FROM ST_Dump(ST_CollectionExtract(ST_Intersection(
         ST_ExteriorRing(ST_Buffer(p_pt, arm_r, 16)),
         (SELECT ST_UnaryUnion(ST_Collect(ST_Intersection(g.geom, ST_Expand(p_pt, 2 * arm_r))))
          FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
          WHERE fg.role = 'centerline' AND fg.feature_id = ANY (xr) AND g.geom && ST_Expand(p_pt, 2 * arm_r))), 1)) d;
  IF COALESCE(arms, 0) < 3 THEN   -- 改壞開關 junction_joint_ok
    RAISE EXCEPTION '這裡不是路口：交會的道路只有 % 個方向（同一條路的接續或轉彎）', COALESCE(arms, 0);
  END IF;

  -- 2. 路口面
  SELECT GREATEST(COALESCE(sum(t.w), 0), 10) INTO rad
  FROM (SELECT COALESCE(sw.width_m, 20) AS w FROM unnest(xr) x LEFT JOIN core.feature_shape_width sw ON sw.feature_id = x
        ORDER BY 1 DESC LIMIT 2) t;
  disk := ST_Buffer(p_pt, rad, 16);   -- 改壞開關 junction_no_clip
  WITH s AS (
    SELECT fg.feature_id AS fid, ST_UnaryUnion(ST_Collect(ST_Intersection(g.geom, disk))) AS geom
    FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
    WHERE fg.role = 'surface' AND fg.drawn AND g.geom && disk
      AND NOT EXISTS (SELECT 1 FROM core.feature_geom o WHERE o.geom_id = fg.geom_id AND o.feature_id <> fg.feature_id)
      AND fg.feature_id = ANY (xr)   -- 改壞開關 junction_other_roads
    GROUP BY fg.feature_id
  )
  SELECT ST_UnaryUnion(ST_Collect(ST_CollectionExtract(ST_Intersection(a.geom, b.geom), 3))) INTO ov
  FROM s a JOIN s b ON a.fid < b.fid AND ST_Intersects(a.geom, b.geom);
  SELECT d.geom INTO j FROM ST_Dump(ov) d
  WHERE ST_DWithin(d.geom, p_pt, p_tol) AND ST_Area(d.geom) >= 1
  ORDER BY ST_Distance(d.geom, p_pt), ST_Area(d.geom) DESC LIMIT 1;
  IF j IS NULL THEN
    RAISE EXCEPTION '這裡沒有兩條地面道路的道路面重疊，切不出路口';
  END IF;
  j := ST_Multi(j);

  -- 3. 道路面和路口面重疊的道路：扣掉、連結、Group 歸入（四級道路蓋在路口面上也一起）
  FOR r IN
    SELECT fg.feature_id AS fid, fg.geom_id AS gid, g.geom, g.source_code
    FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
    WHERE fg.role = 'surface' AND fg.drawn AND g.geom && j
      AND NOT EXISTS (SELECT 1 FROM core.feature_geom o WHERE o.geom_id = fg.geom_id AND o.feature_id <> fg.feature_id)
      AND core.junction_road(fg.feature_id)
      AND ST_Area(ST_Intersection(g.geom, j)) >= 0.5   -- 改壞開關 junction_cut_no_lv4
    ORDER BY fg.feature_id, fg.geom_id
  LOOP
    srcc := COALESCE(srcc, r.source_code);
    SELECT ST_Multi(ST_Collect(d.geom)) INTO rem
    FROM ST_Dump(ST_CollectionExtract(ST_MakeValid(ST_Difference(r.geom, j)), 3)) d
    WHERE ST_Area(d.geom) >= 0.5;
    IF rem IS NULL THEN
      DELETE FROM core.feature_geom WHERE feature_id = r.fid AND geom_id = r.gid;   -- 整塊都在路口裡
    ELSE
      UPDATE core.geom SET geom = rem WHERE id = r.gid;
    END IF;
    IF NOT r.fid = ANY (roads) THEN
      roads := roads || r.fid;
    END IF;
  END LOOP;
  IF cardinality(roads) < 2 THEN
    RAISE EXCEPTION '路口要有兩條以上的道路（只找到 % 條）', cardinality(roads);
  END IF;

  -- 4. 名稱：交會而且有扣到的道路，台／臺等寫法不同算同一條，顯示級別高的那筆的寫法
  SELECT string_agg(x.nm, '／' ORDER BY x.rk, x.nm) || '口' INTO nm
  FROM (SELECT (array_agg(btrim(f.name) ORDER BY y.rk, btrim(f.name) DESC))[1] AS nm, min(y.rk) AS rk
        FROM core.feature f
        JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
        CROSS JOIN LATERAL (SELECT CASE
          WHEN fc.type_code LIKE 'TRN.9420100%' THEN 0 WHEN fc.type_code LIKE 'TRN.9420200%' THEN 1
          WHEN fc.type_code LIKE 'TRN.9420300%' THEN 2 WHEN fc.type_code LIKE 'TRN.9420400%' THEN 3
          WHEN fc.type_code = 'TRN.9420600.LV1' THEN 4 WHEN fc.type_code = 'TRN.9420600.LV2' THEN 5
          WHEN fc.type_code = 'TRN.9420600.LV3' THEN 6 WHEN fc.type_code = 'TRN.9420600.LV4' THEN 7 ELSE 8 END AS rk) y
        WHERE f.id = ANY (xr) AND f.id = ANY (roads) AND NULLIF(btrim(f.name), '') IS NOT NULL
        GROUP BY core.search_norm(btrim(f.name))) x;   -- 改壞開關 junction_name_variant

  INSERT INTO core.feature (name, status) VALUES (nm, 'active') RETURNING id INTO nid;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (nid, 'TRN.9420000', true);
  INSERT INTO core.geom (geom, source_code, method_code) VALUES (j, srcc, 'junction_overlap') RETURNING id INTO jid;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, drawn) VALUES (nid, jid, 'surface', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role, drawn) SELECT x, jid, 'surface', false FROM unnest(roads) x;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  SELECT nid, x, 'grouped_in', core.today_tw(), 'confirmed' FROM unnest(roads) x;
  RETURN nid;
END
$$;
REVOKE ALL ON FUNCTION core.cut_junction(geometry, double precision) FROM PUBLIC;

-- ============================================================
-- 4. 結束路口：面併回各條道路；結束道路：路口的 Group 結束
-- ============================================================
CREATE OR REPLACE FUNCTION core.trg_junction_end() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  d     date := COALESCE(NEW.exist_to, core.today_tw());
  roads bigint[];
  l     record;
  jg    geometry;
  k     bigint;
BEGIN
  -- 這一筆是路口：記下它歸入的道路（共用道路面的父圖徵）
  SELECT array_agg(r.to_feature) INTO roads
  FROM core.feature_relation r
  WHERE r.from_feature = NEW.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL AND core.is_junction_of(NEW.id, r.to_feature);
  IF roads IS NOT NULL THEN
    FOR l IN
      SELECT p.feature_id AS road, p.geom_id
      FROM core.feature_geom c JOIN core.feature_geom p ON p.geom_id = c.geom_id AND p.role = 'surface' AND p.feature_id = ANY (roads)
      WHERE c.feature_id = NEW.id AND c.role = 'surface'
      ORDER BY p.feature_id, p.geom_id
    LOOP
      SELECT geom INTO jg FROM core.geom WHERE id = l.geom_id;
      -- 併進那條路自己碰到它的道路面（不是共用的面）；沒有就另加一個面
      k := NULL;
      SELECT fg.geom_id INTO k
      FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
      WHERE fg.feature_id = l.road AND fg.role = 'surface' AND fg.geom_id <> l.geom_id AND fg.drawn
        AND NOT EXISTS (SELECT 1 FROM core.feature_geom o WHERE o.geom_id = fg.geom_id AND o.feature_id <> fg.feature_id)
        AND ST_Intersects(g.geom, jg)
      ORDER BY fg.geom_id LIMIT 1;
      IF k IS NOT NULL THEN
        UPDATE core.geom SET geom = ST_Multi(ST_CollectionExtract(ST_UnaryUnion(ST_Collect(geom, jg)), 3)) WHERE id = k;
      ELSE
        INSERT INTO core.geom (geom, source_code, method_code)
        SELECT geom, source_code, method_code FROM core.geom WHERE id = l.geom_id RETURNING id INTO k;
        INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (l.road, k, 'surface');
      END IF;
      DELETE FROM core.feature_geom WHERE feature_id = l.road AND geom_id = l.geom_id;   -- 改壞開關 junction_end_keeps_face
    END LOOP;
    UPDATE core.feature_relation SET valid_to = GREATEST(d, COALESCE(valid_from, d))
    WHERE from_feature = NEW.id AND rel_type = 'grouped_in' AND valid_to IS NULL AND to_feature = ANY (roads);
  END IF;
  -- 這一筆是道路：歸入它的路口的 Group 結束（路口與它的面不動）
  UPDATE core.feature_relation r SET valid_to = GREATEST(d, COALESCE(r.valid_from, d))
  WHERE r.to_feature = NEW.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL AND core.is_junction_of(r.from_feature, NEW.id);
  RETURN NULL;
END
$$;
REVOKE ALL ON FUNCTION core.trg_junction_end() FROM PUBLIC;

DROP TRIGGER IF EXISTS t51_junction_end ON core.feature;
CREATE TRIGGER t51_junction_end AFTER UPDATE OF status ON core.feature
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status AND edit.is_terminal(NEW.status) AND NOT edit.is_terminal(OLD.status))
  EXECUTE FUNCTION core.trg_junction_end();

-- ============================================================
-- 5. 父圖徵結束的檢查不算路口（0062 的本體）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.check_no_active_parts(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE names text;
BEGIN
  PERFORM 1 FROM core.feature WHERE id = p_id FOR NO KEY UPDATE;   -- 與「歸到它底下」排隊
  SELECT string_agg(COALESCE(vf.name, '#' || vf.id), '、' ORDER BY vf.id) INTO names
  FROM core.feature_relation r JOIN core.v_visible_feature vf ON vf.id = r.from_feature
  WHERE r.to_feature = p_id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
    AND NOT core.is_junction_of(vf.id, p_id)   -- 0087：路口不擋（道路結束時路口的 Group 結束）；改壞開關 junction_blocks_road
    AND NOT (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%');   -- 0062：建物不擋（歇業時 Group 結束）
  IF names IS NOT NULL THEN
    RAISE EXCEPTION '底下還有使用中的子圖徵，請先處理（逐一歇業，或選「全部一起歇業」）：%', names;
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION edit.active_parts_of(p_id bigint)
RETURNS TABLE (id bigint, name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT vf.id, vf.name
  FROM core.feature_relation r JOIN core.v_visible_feature vf ON vf.id = r.from_feature
  WHERE r.to_feature = p_id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
    AND NOT core.is_junction_of(vf.id, p_id)   -- 0087：路口不列（不跟著一起結束）
    AND NOT (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%')   -- 0062：建物不列（不跟著一起歇業）
  ORDER BY vf.id
$$;

-- ============================================================
-- 6. 編輯頁的形狀多一欄 drawn（0074 的本體，欄位加在最後）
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
  fg.drawn                                         -- 0087：地圖上由這一筆畫（共用的路口面：路口 true、道路 false）；編輯頁同一個形狀先列畫它的那筆
FROM core.feature_geom fg
JOIN core.geom g ON g.id = fg.geom_id
JOIN core.feature f ON f.id = fg.feature_id
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
LEFT JOIN LATERAL (
  SELECT string_agg(COALESCE(x.name, '#' || x.id), '、' ORDER BY x.id) AS shared_by
  FROM core.feature_geom o JOIN core.feature x ON x.id = o.feature_id
  WHERE o.geom_id = g.id AND o.feature_id <> f.id
) sh ON true
WHERE f.status <> 'merged';
