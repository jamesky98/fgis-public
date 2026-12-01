-- 0056 精選地標改名「重要地標」，擴充到建物、交通、水系（決策紀錄第 12 條 2026-10-28 補充、第 22 條 2026-10-27 補充第 1、2 點）
--
-- 「重要」不是分類，是任何圖徵都可以勾的標記：名稱在誰身上，就在誰身上勾。資料表、函式名稱照舊（core.featured_landmark、
-- admin.*featured*；使用者 2026-10-28 決定只改畫面與文件），內容擴充到所有圖層：
--   1. 建物：小比例尺畫代表點加名稱（使用者 2026-10-28 選），放在地標點圖層（pub.landmark_point 第三段），和其他重要地標一起避讓；
--      畫到建物面開始標名稱的前一級（建物面名稱級 − 1），之後換回建物面標名稱，同一級不會標兩次。
--      點的樣式、出現級、名稱級是「建物」分類的「點」（anchor）顯示設定（新增一列，樣式沿用 lmk.point.bldg），後台「分類」分頁可改；
--      重要地標的出現級、名稱級優先。主點分類是地標的建物（0054 的規則 A）本來就由地標點標名稱，照舊走第二段。
--   2. 交通、水系：線和名稱都提前（使用者 2026-10-28 選）。中心線（標名稱的那一層，core.v_line_area 的 centerline）與
--      單線／縮小時的中心線（core.v_line_single）的出現級都以重要地標優先，中心線的名稱級也是；面（surface）照舊，
--      換成面的級別仍由寬度決定（第 24 條）。
--   3. pub.tile_layer_zoom：重要地標的出現級依主分類計入對應的圖層（原本只計入地標點），否則提前的級數會被「整張回空」擋掉。
--   4. 後台：admin.set_featured 接受地圖上看得到的地標、建物、道路、水系（只有面的水系不行：面沒有名稱）；
--      admin.v_featured 依圖層算「分類設定的級數」與問題種類；admin.landmark_brief 點到建物、道路、水系也查得到；
--      core.v_featured_landmark_invalid 改成看全部圖層。
--
-- 改壞開關：冒煙測試第 206～208 項。

SET LOCAL fgis.source = 'seed:0056';
SET LOCAL fgis.reason = '0056 重要地標擴充到建物、交通、水系（決策紀錄第 12 條 2026-10-28 補充）';

COMMENT ON TABLE core.featured_landmark IS
  '重要地標（畫面上的名稱；原名精選地標）：個別提前出現級與名稱級（決策紀錄第 12 條）。0056 起適用地標、建物、交通、水系。'
  '指定者與時間見 core.change_log';

-- ============================================================
-- 1. 建物的「點」顯示設定：重要建物在小比例尺的代表點（沿用地標性建物原本的建物圖示樣式）
-- ============================================================
INSERT INTO core.feature_type_display
  (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key)
VALUES ('STR.BLD', 'anchor', 'landmark_point', 16, 16, 30, 0, 16, 'name', 'lmk.point.bldg')
ON CONFLICT (type_code, role) DO NOTHING;

-- ============================================================
-- 2. pub.landmark_point：第三段＝重要的建物（代表點）。前兩段與 0054 相同
-- ============================================================
CREATE OR REPLACE VIEW pub.landmark_point AS
SELECT
  vf.id,
  vf.name,
  sn.short_name,
  pt.code                                AS type_code,
  COALESCE(vf.display_rank, d.sort_key)          AS sort_key,
  COALESCE(fl.min_zoom, an.min_zoom, d.min_zoom) AS min_zoom,
  COALESCE(an.max_zoom, d.max_zoom)              AS max_zoom,
  COALESCE(fl.label_min_zoom, d.label_min_zoom)  AS label_min_zoom,
  d.label_field,
  d.style_key,
  left(vf.village_code, 5)               AS county_code,
  left(vf.village_code, 8)               AS town_code,
  vf.village_code,
  (an.feature_id IS NULL)                AS is_derived,
  vf.rep_point                           AS geom,
  (fl.feature_id IS NOT NULL)            AS is_featured
-- 候選先分兩段（結果不變，pt 的判斷照舊）：主分類是地標的（與 0054 之前同一條路），以及主分類不是地標、但有指定分類主點的（極少數，
-- 由部分索引 feature_geom_typed_idx 出發）。2026-10-28 NAS 試跑：不先篩時圖磚範圍內每一棟建物都要先查主點，z14 由 0.21 s 變 0.30 s；
-- 寫成一個 OR 條件時規劃器改成整張 feature_class 循序掃描，z16 由 0.026 s 變 0.13 s（踩過的坑第二節）
FROM (
  SELECT * FROM core.v_visible_feature WHERE is_landmark
  UNION ALL
  -- 從這一小撮出發、逐筆以主鍵查（OFFSET 0 不讓規劃器攤平）：攤平時它會先把圖磚範圍內的圖徵全掃一遍（空間索引的筆數估得太低）
  SELECT x.* FROM (SELECT DISTINCT g.feature_id FROM core.feature_geom g WHERE g.role = 'anchor' AND g.type_code IS NOT NULL) tg
  CROSS JOIN LATERAL (SELECT * FROM core.v_visible_feature v WHERE v.id = tg.feature_id OFFSET 0) x
  WHERE x.is_landmark IS NOT TRUE
) vf
LEFT JOIN LATERAL (
  SELECT a.feature_id, a.min_zoom, a.max_zoom, COALESCE(a.type_code, vf.primary_type) AS type_code FROM core.feature_geom a
  WHERE a.feature_id = vf.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
LEFT JOIN LATERAL (
  SELECT CASE WHEN an.feature_id IS NOT NULL THEN CASE WHEN split_part(an.type_code, '.', 1) = 'LMK' THEN an.type_code END
              WHEN vf.is_landmark THEN vf.primary_type END AS code
) pt ON true
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = pt.code
WHERE vf.rep_point IS NOT NULL
  AND pt.code IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th
                  WHERE th.code = pt.code)
UNION ALL
-- 第三段（0056）：重要的建物，畫到建物面開始標名稱的前一級。從重要地標清單（幾十筆）出發逐筆查，不掃建物
SELECT
  vb.id,
  vb.name,
  sb.short_name,
  vb.primary_type,
  COALESCE(vb.display_rank, db.sort_key),
  COALESCE(fb.min_zoom, db.min_zoom),
  LEAST(db.max_zoom, (COALESCE(bf.label_min_zoom, 25) - 1)::smallint),
  COALESCE(fb.label_min_zoom, db.label_min_zoom),
  db.label_field,
  db.style_key,
  left(vb.village_code, 5),
  left(vb.village_code, 8),
  vb.village_code,
  true,
  vb.rep_point,
  true
FROM core.featured_landmark fb
CROSS JOIN LATERAL (SELECT * FROM core.v_visible_feature v WHERE v.id = fb.feature_id OFFSET 0) vb
-- 在建物圖層（看得到、分類沒有設成不顯示）、而且名稱不是由地標類的主點標的
JOIN LATERAL (SELECT b.label_min_zoom FROM pub.building b WHERE b.id = vb.id AND NOT b.has_landmark_point LIMIT 1) bf ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vb.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sb ON true
JOIN core.v_type_display_resolved db ON db.role = 'anchor' AND db.type_code = vb.primary_type
WHERE vb.is_landmark IS NOT TRUE
  AND vb.rep_point IS NOT NULL;

-- ============================================================
-- 3. 交通、水系：中心線與單線的出現級、中心線的名稱級以重要地標優先（其餘與 0054 相同）
-- ============================================================
CREATE OR REPLACE VIEW core.v_line_area AS
SELECT vf.id, g.id AS geom_id, vf.name, COALESCE(fg.type_code, vf.primary_type) AS type_code, fg.role,
       split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) AS main_code,
       CASE WHEN fg.role = 'surface'
            THEN COALESCE((SELECT sz.zoom FROM core.v_shape_zoom sz WHERE sz.feature_id = vf.id), fg.min_zoom, d.min_zoom)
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
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type));

CREATE OR REPLACE VIEW core.v_line_single AS
SELECT vf.id, g.id AS geom_id, vf.name, COALESCE(fg.type_code, vf.primary_type) AS type_code,
       split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) AS main_code,
       COALESCE(fl.min_zoom, fg.min_zoom, d.min_zoom) AS min_zoom, COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint AS z_order, d.sort_key, d.style_key,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom, false AS overview
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'centerline' AND fg.as_shape
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = 'single'
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id                      -- 0056：重要地標
WHERE split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type))
UNION ALL
SELECT vf.id, g.id, vf.name, COALESCE(fg.type_code, vf.primary_type), split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1),
       COALESCE(fo.min_zoom, fg.min_zoom, d.min_zoom), LEAST(COALESCE(fg.max_zoom, d.max_zoom), sz.zoom - 1)::smallint,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint, d.sort_key, d.style_key,
       vf.attrs ->> 'level', vf.village_code, g.geom, true
FROM core.v_visible_feature vf
JOIN core.v_shape_zoom sz ON sz.feature_id = vf.id
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'centerline' AND NOT fg.as_shape
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = 'single'
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
LEFT JOIN core.featured_landmark fo ON fo.feature_id = vf.id                      -- 0056：重要地標（縮小時的中心線）
WHERE split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type));

-- ============================================================
-- 4. 圖層最小出現級：重要地標依主分類計入對應的圖層（0049 只計入地標點）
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
  -- 重要地標：地標與建物（代表點）在地標點圖層，交通、水系在中心線與單線圖層
  SELECT ml.tile_layer, fl.min_zoom, true
  FROM core.featured_landmark fl
  JOIN core.feature_class fc ON fc.feature_id = fl.feature_id AND fc.is_primary
  JOIN (VALUES ('LMK', 'landmark_point'), ('STR', 'landmark_point'),
               ('TRN', 'transport_line'), ('TRN', 'transport_single'),
               ('WTR', 'water_line'), ('WTR', 'water_single')) ml (main_code, tile_layer)
    ON ml.main_code = split_part(fc.type_code, '.', 1)
  WHERE fl.min_zoom IS NOT NULL
) x
GROUP BY x.tile_layer;

-- ============================================================
-- 5. 後台與檢查
-- ============================================================
-- 地圖上看不到的重要地標（地標點、建物的代表點、道路與水系的中心線或單線都沒有），或出現級大於最大級
-- （例如重要建物的出現級晚於建物面開始標名稱的級數：點一級都畫不出來）
CREATE OR REPLACE VIEW core.v_featured_landmark_invalid AS
SELECT fl.feature_id, f.name, f.status,
       CASE WHEN p.id IS NULL THEN '不在地圖上（地標點、建物的代表點、道路與水系的線都沒有）' ELSE '出現級大於最大級' END AS problem
FROM core.featured_landmark fl
JOIN core.feature f ON f.id = fl.feature_id
LEFT JOIN pub.landmark_point p ON p.id = fl.feature_id
CROSS JOIN LATERAL (
  SELECT p.id IS NOT NULL
      OR EXISTS (SELECT 1 FROM pub.transport_line t WHERE t.id = fl.feature_id)
      OR EXISTS (SELECT 1 FROM pub.water_line w WHERE w.id = fl.feature_id)
      OR EXISTS (SELECT 1 FROM pub.transport_single ts WHERE ts.id = fl.feature_id)
      OR EXISTS (SELECT 1 FROM pub.water_single ws WHERE ws.id = fl.feature_id) AS on_map
) om
WHERE NOT om.on_map OR p.min_zoom > p.max_zoom;

-- 重要地標清單：分類設定的級數（去掉重要地標那一項）與問題種類，依圖層算
CREATE OR REPLACE VIEW admin.v_featured AS
SELECT fl.feature_id, f.name, f.status, fc.type_code, t.name_zh AS type_name,
       left(f.village_code, 5) AS county_code, left(f.village_code, 8) AS town_code, f.village_code,
       fl.min_zoom, fl.label_min_zoom, fl.reason,
       df.min_zoom       AS default_min_zoom,
       df.label_min_zoom AS default_label_min_zoom,
       f.rep_point,
       CASE
         WHEN NOT COALESCE(df.on_map, false) THEN 'hidden'
         WHEN fl.min_zoom > df.min_zoom OR fl.label_min_zoom > df.label_min_zoom THEN 'later'
         WHEN (fl.min_zoom IS NULL OR fl.min_zoom >= df.min_zoom)
          AND (fl.label_min_zoom IS NULL OR fl.label_min_zoom >= df.label_min_zoom) THEN 'no_effect'
       END AS issue
FROM core.featured_landmark fl
JOIN core.feature f ON f.id = fl.feature_id
LEFT JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
LEFT JOIN core.feature_type t ON t.code = fc.type_code
LEFT JOIN LATERAL (
  -- 地標、建物：地標點圖層（建物是代表點，0056）的點顯示設定（與 pub.landmark_point 的 COALESCE 去掉重要地標那一項相同）
  SELECT lp.type_code IS NOT NULL AS on_map, COALESCE(an.min_zoom, d.min_zoom) AS min_zoom, d.label_min_zoom
  FROM (SELECT 1) one
  LEFT JOIN LATERAL (SELECT x.type_code FROM pub.landmark_point x WHERE x.id = f.id) lp ON true
  LEFT JOIN LATERAL (
    SELECT a.min_zoom FROM core.feature_geom a
    WHERE a.feature_id = f.id AND a.role = 'anchor'
    ORDER BY a.geom_id LIMIT 1
  ) an ON true
  LEFT JOIN core.v_type_display_resolved d ON d.role = 'anchor' AND d.type_code = COALESCE(lp.type_code, fc.type_code)
  WHERE split_part(fc.type_code, '.', 1) NOT IN ('TRN', 'WTR')
  UNION ALL
  -- 交通、水系：中心線的顯示設定（各段取最早的）
  SELECT EXISTS (SELECT 1 FROM pub.transport_line tl WHERE tl.id = f.id) OR EXISTS (SELECT 1 FROM pub.water_line wl WHERE wl.id = f.id)
           OR EXISTS (SELECT 1 FROM pub.transport_single ts WHERE ts.id = f.id) OR EXISTS (SELECT 1 FROM pub.water_single ws WHERE ws.id = f.id),
         min(COALESCE(g.min_zoom, d.min_zoom))::smallint, min(d.label_min_zoom)::smallint
  FROM core.feature_geom g
  LEFT JOIN core.v_type_display_resolved d ON d.role = 'centerline' AND d.type_code = COALESCE(g.type_code, fc.type_code)
  WHERE g.feature_id = f.id AND g.role = 'centerline' AND split_part(fc.type_code, '.', 1) IN ('TRN', 'WTR')
  HAVING count(*) > 0
) df ON true;

CREATE OR REPLACE FUNCTION admin.set_featured(p_id bigint, p_min_zoom smallint, p_label_min_zoom smallint, p_reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  -- 0056：地圖上看得到的地標、建物、道路、水系都可以設（只有面的水系不行：面上沒有名稱）
  IF NOT EXISTS (SELECT 1 FROM pub.landmark_point lp WHERE lp.id = p_id)
     AND NOT EXISTS (SELECT 1 FROM pub.building b WHERE b.id = p_id)
     AND NOT EXISTS (SELECT 1 FROM pub.transport_line t WHERE t.id = p_id)
     AND NOT EXISTS (SELECT 1 FROM pub.water_line w WHERE w.id = p_id)
     AND NOT EXISTS (SELECT 1 FROM pub.transport_single ts WHERE ts.id = p_id)
     AND NOT EXISTS (SELECT 1 FROM pub.water_single ws WHERE ws.id = p_id) THEN
    RAISE EXCEPTION '只能把地圖上看得到的地標、建物、道路或水系設成重要地標（#% 不是、已不在地圖上，或只有面）', p_id
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_min_zoom IS NULL AND p_label_min_zoom IS NULL THEN
    RAISE EXCEPTION '出現級與名稱級至少要提前一項' USING ERRCODE = 'check_violation';
  END IF;
  IF p_reason IS NULL OR btrim(p_reason) = '' THEN
    RAISE EXCEPTION '請填設成重要地標的理由' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO core.featured_landmark (feature_id, min_zoom, label_min_zoom, reason)
  VALUES (p_id, p_min_zoom, p_label_min_zoom, btrim(p_reason))
  ON CONFLICT (feature_id) DO UPDATE
    SET min_zoom = EXCLUDED.min_zoom, label_min_zoom = EXCLUDED.label_min_zoom, reason = EXCLUDED.reason;
END $$;

-- 後台地圖上點到的圖徵：名稱、分類、目前的出現級與名稱級、是否已是重要地標。依序找地標點（含重要建物的代表點）、建物、道路與水系
CREATE OR REPLACE FUNCTION admin.landmark_brief(p_id bigint)
RETURNS TABLE (feature_id bigint, name text, type_name text, min_zoom smallint, label_min_zoom smallint, featured boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  RETURN QUERY
  SELECT lp.id, lp.name, t.name_zh, lp.min_zoom, lp.label_min_zoom, lp.is_featured
  FROM pub.landmark_point lp LEFT JOIN core.feature_type t ON t.code = lp.type_code
  WHERE lp.id = p_id;
  IF FOUND THEN RETURN; END IF;
  RETURN QUERY
  SELECT b.id, b.name, t.name_zh, b.min_zoom, b.label_min_zoom,
         EXISTS (SELECT 1 FROM core.featured_landmark fl WHERE fl.feature_id = b.id)
  FROM pub.building b LEFT JOIN core.feature_type t ON t.code = b.type_code
  WHERE b.id = p_id
  LIMIT 1;
  IF FOUND THEN RETURN; END IF;
  RETURN QUERY
  SELECT f.id, f.name, t.name_zh, min(l.min_zoom)::smallint, min(l.label_min_zoom)::smallint,
         EXISTS (SELECT 1 FROM core.featured_landmark fl WHERE fl.feature_id = f.id)
  FROM (SELECT x.id, x.min_zoom, x.label_min_zoom FROM pub.transport_line x WHERE x.id = p_id
        UNION ALL SELECT x.id, x.min_zoom, x.label_min_zoom FROM pub.water_line x WHERE x.id = p_id
        UNION ALL SELECT x.id, x.min_zoom, NULL::smallint FROM pub.transport_single x WHERE x.id = p_id
        UNION ALL SELECT x.id, x.min_zoom, NULL::smallint FROM pub.water_single x WHERE x.id = p_id) l
  JOIN core.feature f ON f.id = l.id
  LEFT JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
  LEFT JOIN core.feature_type t ON t.code = fc.type_code
  GROUP BY f.id, f.name, t.name_zh;
END $$;

REVOKE ALL ON FUNCTION admin.set_featured(bigint, smallint, smallint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.landmark_brief(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.set_featured(bigint, smallint, smallint, text) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.landmark_brief(bigint) TO fgis_app;

-- ============================================================
-- 6. 驗收：既有的重要地標都還在地圖上（只警告：資料由後台修正）
-- ============================================================
DO $$
DECLARE n int; s text;
BEGIN
  SELECT count(*), string_agg(feature_id || ' ' || COALESCE(name, '') || '：' || problem, '、') INTO n, s
  FROM core.v_featured_landmark_invalid;
  IF n > 0 THEN
    RAISE WARNING '0056：% 筆重要地標在地圖上看不到或設定無效：%', n, s;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.v_type_display_resolved WHERE type_code = 'STR.BLD.HIGHRISE' AND role = 'anchor'
                 AND style_key = 'lmk.point.bldg') THEN
    RAISE EXCEPTION '0056 驗收：建物的點顯示設定沒有沿用到下層分類';
  END IF;
  RAISE NOTICE '0056 驗收：重要地標 % 筆（無效 % 筆）', (SELECT count(*) FROM core.featured_landmark), n;
END $$;
