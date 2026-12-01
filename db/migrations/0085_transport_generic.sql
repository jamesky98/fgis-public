-- 0085：交通的編輯 T1（開發期程第 9 項；決策紀錄第 36 條，使用者 2026-11-10）——交通改走通用編輯、同一角色可以多個形狀、
-- 公路路線的成員轉成 Group。
--
-- 1. edit.generic_ready 打開交通（TRN）：交通的分類出現在編輯頁選單的 layerTypes（圖層 transport，core.shape_layer 0077 起就是），
--    edit.feature、edit.shape、0076 的形狀操作都能寫交通。內建圖層到這裡全部打開。
-- 2. 交通的角色數量規則拿掉（同水系 0077；使用者「照水系，同一角色可以多個」）：0074 照唯一索引設的「每個角色最多 1 個」刪掉。
--    現有資料不動（每條路仍是一條 Multi 中心線、一塊道路面），之後可以拆開、接合、併成多塊；系統不依名稱自動合併。
--    道路面不跟著中心線重算（使用者「不重算，面獨立編輯」）：推出的面是一般的形狀，之後有正式路面資料再整批替換。
-- 3. 公路路線轉成 Group（使用者「轉成 Group」）：core.route_member 有效的成員（2026-11-10 NAS：2 條路線、8 列）
--    轉成「路段 grouped_in 路線」（同一對只建一次，已有的不重複）；路線成員的順序、方向、variant 不保留。
--    接著拿掉 core.route_member（含觸發器 t00_route_member_frozen、t05_route_member_check、t10_src、t90_change_log）、
--    core.v_route_geom、core.trg_route_member_check、core.trg_route_member_frozen。
--    拿掉前在本機掃過所有 migration 的最新函式、view 本體與後端、工具：只有 0032 的 view 與兩個觸發器函式、
--    冒煙測試第 146、156 項與兩個改壞開關（route_frozen_off、search_member_hidden）用到；搜尋 0060 起就不讀它。
-- 4. 搜尋（api.search_features）與成員查詢（api.feature_members）算經過的區時逐塊判斷：路線有了 Group 的路段之後，
--    成員的道路面彼此重疊，收成一個集合再判斷會拋拓撲錯誤（NAS 試跑時搜「國1」）。
--
-- 改壞開關（冒煙測試檔頭）：transport_not_generic（第 242 項）、transport_role_max（第 242 項）。

SET LOCAL fgis.source = 'seed:0085';
SET LOCAL fgis.reason = '0085 交通改走通用編輯、公路路線轉成 Group（開發期程第 9 項，決策紀錄第 36 條）';

-- ============================================================
-- 1. 交通打開通用編輯（其餘同 0082）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.generic_ready(p_main text, p_no_geom boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(p_no_geom, false)   -- 改壞開關 bare_not_generic
      OR p_main = 'LMK'   -- 改壞開關 landmark_not_generic
      OR p_main = 'STR'   -- 改壞開關 building_not_generic
      OR p_main = 'TRN'   -- 改壞開關 transport_not_generic
      OR p_main = 'WTR' OR NOT core.builtin_main(p_main)   -- 改壞開關 water_not_generic、generic_gate_open
$$;
REVOKE ALL ON FUNCTION edit.generic_ready(text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.generic_ready(text, boolean) TO fgis_app;

-- ============================================================
-- 2. 交通同一角色可以有多個形狀
-- ============================================================
DELETE FROM core.type_role_rule WHERE type_code = 'TRN';

-- ============================================================
-- 3. 公路路線的成員轉成 Group，拿掉路線成員表
-- ============================================================
INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status, src)
SELECT DISTINCT rm.member_id, rm.route_id, 'grouped_in', COALESCE(rm.valid_from, core.today_tw()), 'confirmed', 'seed:0085'
FROM core.route_member rm
WHERE rm.valid_to IS NULL
  AND NOT EXISTS (SELECT 1 FROM core.feature_relation r
                  WHERE r.from_feature = rm.member_id AND r.to_feature = rm.route_id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL);

DROP VIEW core.v_route_geom;
DROP TABLE core.route_member;
DROP FUNCTION core.trg_route_member_check();
DROP FUNCTION core.trg_route_member_frozen();

-- ============================================================
-- 4. 搜尋與成員查詢：經過的區逐塊判斷（0073 的本體，只改這一處）
-- ============================================================
-- 0085 讓公路路線（沒有幾何的圖徵）有了 Group 的路段：搜「國1」比對到路線的別名「中山高速公路(國1)」，
-- 搜尋把成員的形狀 ST_Collect 成一個集合再和村里 ST_Relate，路段的道路面彼此重疊，GEOS 拋
-- 「TopologyException: side location conflict」（NAS 試跑冒煙測試第 156 項）。改成逐塊（ST_Dump）判斷；成員查詢改成一列一個形狀。
-- 回傳欄位不變：CREATE OR REPLACE（保留權限、SECURITY DEFINER 與 SET 照抄）。
CREATE OR REPLACE FUNCTION api.search_features(
  q        text,
  near_lon double precision DEFAULT NULL,
  near_lat double precision DEFAULT NULL,
  lim      integer DEFAULT 10
) RETURNS TABLE (
  kind           text,      -- landmark（GeoServer 圖層 landmark_point）、building、transport、water；0070 起多一個 group（沒有幾何的圖徵）；
                             -- 0072 起多一個 extra（後台新增的圖層，GeoServer 圖層 extra_feature）
  id             bigint,
  name           text,
  matched_name   text,      -- 不是主名稱比對到時：比對到的其他名稱或分類名稱
  match          text,      -- name、short、alias、historical、brand、en、class；0065 起多一個 id（以「#編號」找到）
  type_code      text,
  type_name      text,
  town_name      text,
  village_name   text,
  lon            double precision,
  lat            double precision,
  min_zoom       smallint,
  label_min_zoom smallint,
  -- 0041：點選與查詢用的圖層與 feature；線、面的外接範圍（縮放用；點為 NULL）。0060 起不回傳路線（kind 不會是 route）
  layer          text,      -- landmark_point、building、transport_line、water_line、water_area
  query_id       bigint,
  geom_id        bigint,    -- 主鍵 (id, geom_id) 的圖層才有
  min_lon        double precision,
  min_lat        double precision,
  max_lon        double precision,
  max_lat        double precision
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp SET jit = off SET random_page_cost = 1.1 AS $$
  WITH p AS (
    SELECT n.nq,
           replace(replace(replace(n.nq, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') AS pat,
           CASE WHEN near_lon BETWEEN 118 AND 124 AND near_lat BETWEEN 21 AND 27
                THEN ST_Transform(ST_SetSRID(ST_MakePoint(near_lon, near_lat), 4326), 3826) END AS near
    FROM (SELECT core.search_norm(q) AS nq) n
    WHERE n.nq <> ''
  ),
  hit AS (
    -- 0065：「#編號」直接找那一筆，排在最前面（第 0 級）。只認 # 或全形＃接數字；純數字照舊比對名稱（門牌、名稱裡的數字）。
    --       找到了能不能回傳，照樣由下方的 pub view 決定：地圖上看不到的（歇業、重複、不顯示的分類）瀏覽頁找不到
    SELECT f.id AS fid, 0 AS tier, NULL::text AS matched_name, 'id'::text AS match
    FROM core.feature f
    WHERE f.id = substring(q FROM '^\s*[#＃]\s*([0-9]{1,18})\s*$')::bigint
    UNION ALL
    SELECT f.id AS fid,
           CASE WHEN core.search_norm(f.name) = p.nq THEN 1
                WHEN core.search_norm(f.name) LIKE p.pat || '%' THEN 2 ELSE 5 END AS tier,
           NULL::text AS matched_name, 'name'::text AS match
    FROM core.feature f, p
    WHERE f.name IS NOT NULL AND core.search_norm(f.name) LIKE '%' || p.pat || '%'
    UNION ALL
    -- 其他名稱：已失效的也搜（改名後搜舊名仍找得到，編輯情境 1）
    SELECT fn.feature_id,
           CASE WHEN core.search_norm(fn.name) = p.nq THEN 3
                WHEN core.search_norm(fn.name) LIKE p.pat || '%' THEN 4 ELSE 6 END,
           fn.name, fn.name_type
    FROM core.feature_name fn, p
    WHERE core.search_norm(fn.name) LIKE '%' || p.pat || '%'
    UNION ALL
    -- 分類：先找出名稱相符的分類並展開下層（feature_type 只有幾十列），再以等號連 feature_class（用得到索引）。
    -- 主分類與次要分類都算。只比對地標分類（LMK 之下，含地標性建物 LMK.BLDG；與 core.v_visible_feature.is_landmark 同一個定義），
    -- 否則搜「建物」會先撈出 30 萬棟再丟掉；最後是否算地標仍以 pub.landmark_point 為準（見下方）
    -- 0026：整理中的分類也比對（拆分還沒移完的圖徵仍在它底下）；合併留下的舊名稱（core.feature_type_alias）也算，回傳比對到的名稱
    SELECT fc.feature_id, 7, s.name_zh, 'class'
    FROM (
      SELECT sub.type_code AS code, m.name_zh
      FROM core.feature_type t
      CROSS JOIN p
      CROSS JOIN LATERAL (
        SELECT t.name_zh WHERE core.search_norm(t.name_zh) LIKE '%' || p.pat || '%'
        UNION ALL
        SELECT al.name FROM core.feature_type_alias al
        WHERE al.type_code = t.code AND core.search_norm(al.name) LIKE '%' || p.pat || '%'
        LIMIT 1
      ) m
      -- 0031：下層依分類樹（parent_code）展開，不再看代碼前綴
      JOIN core.type_ancestor sub ON sub.ancestor = t.code
      WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')
    ) s
    JOIN core.feature_class fc ON fc.type_code = s.code
  ),
  best AS (
    SELECT DISTINCT ON (h.fid) h.fid, h.tier, h.matched_name, h.match
    FROM hit h
    ORDER BY h.fid, h.tier, h.matched_name
  ),
  ranked AS (
    SELECT k.kind, b.fid, vf.name, b.matched_name, b.match, k.type_code, k.min_zoom, k.label_min_zoom,
           COALESCE(vf.rep_point, k.rep_point) AS rep_point, vf.village_code, k.layer, k.query_id, k.geom_id, k.geom AS shape,
           -- 第 5～7 級（包含、別名包含、分類相符）併成一組、組內依距離（0022）；沒有 near 時距離都是 NULL，等於照舊依級數
           row_number() OVER (ORDER BY CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END,
                                       CASE WHEN p.near IS NOT NULL THEN COALESCE(vf.rep_point, k.rep_point) <-> p.near END NULLS LAST,
                                       b.tier, k.is_featured DESC, k.sort_key NULLS LAST, length(vf.name), b.fid) AS ord
    FROM best b
    CROSS JOIN p
    JOIN core.v_visible_feature vf ON vf.id = b.fid
    -- 種類與顯示設定一律取自 pub 的 view（地圖上有什麼，搜尋就只回什麼）；同時在兩者時算地標（地標性建物）。
    -- 分類比對到的只回地標
    CROSS JOIN LATERAL (
      SELECT x.kind, x.type_code, x.min_zoom, x.label_min_zoom, x.is_featured, x.sort_key, x.layer, x.query_id, x.geom_id, x.geom, x.rep_point
      FROM (
        SELECT 1 AS ord, 'landmark'::text AS kind, lp.type_code, lp.min_zoom, lp.label_min_zoom, lp.is_featured, lp.sort_key,
               'landmark_point'::text AS layer, lp.id AS query_id, NULL::bigint AS geom_id, NULL::geometry AS geom, NULL::geometry AS rep_point
        FROM pub.landmark_point lp WHERE lp.id = b.fid
        UNION ALL
        SELECT 2, 'building', bd.type_code, bd.min_zoom, bd.label_min_zoom, false, NULL::smallint,
               'building', bd.id, NULL::bigint, NULL::geometry, NULL::geometry
        FROM pub.building bd WHERE bd.id = b.fid AND b.match <> 'class'
        UNION ALL
        -- 0041：交通、水系（分類比對不回傳：使用者 2026-10-18 決定只比對名稱）。一個圖徵可有多個幾何：取中心線（geom_id 小的）
        -- 0060：路線停用，路線成員的路段照一般的路段回傳（原本由路線代表、不單獨回傳）
        -- 0042：新加的支先依候選圖徵的主要分類擋（只引用外層 vf，每個候選一次性判斷）；不擋時每個候選都把交通、水系的 view 整個算一遍
        SELECT 3, 'transport', tl.type_code, tl.min_zoom, tl.label_min_zoom, false, tl.sort_key,
               'transport_line', tl.id, tl.geom_id, tl.geom, NULL::geometry
        FROM pub.transport_line tl WHERE split_part(vf.primary_type, '.', 1) = 'TRN' AND tl.id = b.fid AND b.match <> 'class'
        UNION ALL
        SELECT 4, 'water', wl.type_code, wl.min_zoom, wl.label_min_zoom, false, wl.sort_key,
               'water_line', wl.id, wl.geom_id, wl.geom, NULL::geometry
        FROM pub.water_line wl WHERE split_part(vf.primary_type, '.', 1) = 'WTR' AND wl.id = b.fid AND b.match <> 'class'
        UNION ALL
        SELECT 5, 'water', wa.type_code, wa.min_zoom, NULL::smallint, false, NULL::smallint,
               'water_area', wa.id, wa.geom_id, wa.geom, NULL::geometry
        FROM pub.water_area wa WHERE split_part(vf.primary_type, '.', 1) = 'WTR' AND wa.id = b.fid AND b.match <> 'class'
        UNION ALL
        -- 0072：後台新增的圖層（界線、控制點、管線…；決策紀錄第 33 條）。先依候選圖徵的主要分類擋（同 0042），分類比對不回（同交通、水系）。
        --       出現級取形狀與名稱較早的那一個（界線先出現名稱）
        SELECT 6, 'extra', ex.type_code, LEAST(ex.min_zoom, COALESCE(ex.label_min_zoom, ex.min_zoom)), ex.label_min_zoom, false, ex.sort_key,
               'extra_feature', ex.id, ex.geom_id, ex.geom, NULL::geometry
        FROM pub.extra_feature ex
        WHERE EXISTS (SELECT 1 FROM core.map_layer_main mm WHERE mm.main_code = split_part(vf.primary_type, '.', 1))
          AND ex.id = b.fid AND b.match <> 'class'   -- 改壞開關 search_no_extra
        UNION ALL
        -- 0070：沒有幾何的圖徵（使用者 2026-11-01：兩頁都找得到）。成員＝使用中的 Group 子圖徵、地圖上看得到的；成員有形狀才回。
        --       外接範圍＝成員的形狀合起來、代表點＝它的中心；沒有圖層（查詢用 api.feature_members）。分類比對不回（同交通、水系）
        SELECT 7, 'group', vf.primary_type, NULL::smallint, NULL::smallint, false, NULL::smallint,
               NULL::text, b.fid, NULL::bigint, m.geom, ST_Centroid(ST_Envelope(m.geom))
        FROM (SELECT ST_Collect(g.geom) AS geom
              FROM core.feature f0
              JOIN core.feature_relation r ON r.to_feature = f0.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
              JOIN core.v_visible_feature cv ON cv.id = r.from_feature AND NOT pub.type_hidden(cv.primary_type)
              JOIN core.feature_geom fg ON fg.feature_id = cv.id AND fg.role IN ('anchor', 'site', 'footprint', 'surface', 'centerline')
              JOIN core.geom g ON g.id = fg.geom_id
              WHERE f0.id = b.fid AND f0.no_geom) m
        WHERE m.geom IS NOT NULL AND b.match <> 'class' AND NOT pub.type_hidden(vf.primary_type)
      ) x
      ORDER BY x.ord, x.geom_id LIMIT 1
    ) k
    WHERE COALESCE(vf.rep_point, k.rep_point) IS NOT NULL
    ORDER BY ord
    LIMIT least(greatest(COALESCE(lim, 10), 1), 50)
  )
  -- 坐標轉換、外接範圍、村里名稱只對取出的這幾筆做。線、面跨好幾個區時列出經過的區（0041），村里不列
  SELECT r.kind, r.fid, r.name, r.matched_name, r.match, r.type_code, t.name_zh,
         COALESCE(tw.towns, v.town_name), CASE WHEN tw.towns IS NULL THEN v.village_name END,
         ST_X(ll.g), ST_Y(ll.g), r.min_zoom, r.label_min_zoom,
         r.layer, r.query_id, r.geom_id, ST_XMin(bx.e), ST_YMin(bx.e), ST_XMax(bx.e), ST_YMax(bx.e)
  FROM ranked r
  CROSS JOIN LATERAL (SELECT ST_Transform(r.rep_point, 4326) AS g) ll
  LEFT JOIN LATERAL (SELECT ST_Transform(ST_Envelope(r.shape), 4326) AS e WHERE r.shape IS NOT NULL) bx ON true
  LEFT JOIN LATERAL (
    SELECT string_agg(z.town_name, '、' ORDER BY z.town_name) AS towns
    FROM (SELECT DISTINCT vt.town_name FROM ref.village vt
          CROSS JOIN LATERAL ST_Dump(r.shape) d   -- 0085：逐塊判斷（沒有幾何的圖徵是成員形狀的集合，重疊的面一起判斷會拋拓撲錯誤）
          WHERE r.shape IS NOT NULL AND vt.geom && d.geom AND ST_Relate(vt.geom, d.geom, 'T********')) z   -- 0073：相接不算；改壞開關 towns_touch
    -- 0070：沒有幾何的圖徵沒有村里代碼（使用者選留空），只在一個區時也列成員所在的區
    HAVING count(*) > 1 OR (r.kind = 'group' AND count(*) > 0)
  ) tw ON true
  LEFT JOIN core.feature_type t ON t.code = r.type_code
  LEFT JOIN ref.village v ON v.village_code = r.village_code
  ORDER BY r.ord
$$;

CREATE OR REPLACE FUNCTION api.feature_members(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH me AS (
    SELECT vf.id, vf.name, vf.primary_type FROM core.v_visible_feature vf WHERE vf.id = p_id AND NOT pub.type_hidden(vf.primary_type)
  ),
  mem AS (
    SELECT cv.id, cv.name, cv.primary_type
    FROM me
    JOIN core.feature_relation r ON r.to_feature = me.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
    JOIN core.v_visible_feature cv ON cv.id = r.from_feature AND NOT pub.type_hidden(cv.primary_type)
  ),
  -- 0085：一列一個形狀、逐個判斷經過的區（原本先 ST_Collect 成一個集合，成員的面彼此重疊時 ST_Relate 拋拓撲錯誤：國道1號的路段）
  shp AS (
    SELECT g.geom AS g
    FROM mem JOIN core.feature_geom fg ON fg.feature_id = mem.id AND fg.role IN ('anchor', 'site', 'footprint', 'surface', 'centerline')
    JOIN core.geom g ON g.id = fg.geom_id
  )
  SELECT jsonb_build_object(
    'id', me.id, 'name', me.name, 'typeCode', me.primary_type, 'typeName', t.name_zh, 'noGeom', f.no_geom,
    'members', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'name', m.name, 'typeName', mt.name_zh)
                                          ORDER BY m.name NULLS LAST, m.id)
                         FROM mem m LEFT JOIN core.feature_type mt ON mt.code = m.primary_type), '[]'::jsonb),
    'towns', COALESCE((SELECT jsonb_agg(z.town_name ORDER BY z.town_name)
                       FROM (SELECT DISTINCT vt.town_name FROM ref.village vt, shp
                             WHERE shp.g IS NOT NULL AND vt.geom && shp.g AND ST_Relate(vt.geom, shp.g, 'T********')) z), '[]'::jsonb))
  FROM me
  JOIN core.feature f ON f.id = me.id
  LEFT JOIN core.feature_type t ON t.code = me.primary_type
$$;
