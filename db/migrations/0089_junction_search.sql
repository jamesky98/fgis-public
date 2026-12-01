-- 0089 路口的兩個後續（開發期程第 9 項；決策紀錄第 36 條，使用者 2026-11-13「幫我處理這兩件」）
--
-- 1. 搜尋找得到路口：api.search_features 的交通原本只回有中心線的（pub.transport_line），路口只有面（0087）。
--    多一支「只有面的交通」（pub.transport_area，圖層 transport_area）：有中心線的照舊取中心線，沒有才用面。
--    同一級（完全相同、開頭相同、包含）裡只有面的交通排在後面：路口名稱含路名，搜路名時不擠到道路前面。
--    回傳欄位不變（layer 多一個值 transport_area；GeoServer 已發布這個圖層）。
-- 2. 接合（Merge）時被合併那筆底下有路口：原本訊息是「底下還有 Group 的子圖徵…先把子圖徵歸到別的父圖徵」，
--    改成說明要先刪除路口（路口面會併回道路）再接合。其他 Group 子圖徵照舊擋、訊息不變。
--
-- 本體複製自：api.search_features（0085）、edit.merge_into（0076），只改註明 0089 的地方。CREATE OR REPLACE（保留權限）。
-- 改壞開關（冒煙測試檔頭）：search_no_junction、search_junction_first、merge_junction_msg_off（第 246 項）。

SET LOCAL fgis.source = 'seed:0089';
SET LOCAL fgis.reason = '0089 路口：搜尋找得到、接合時說明先刪除路口（開發期程第 9 項，決策紀錄第 36 條）';

-- ============================================================
-- 1. 搜尋找得到路口（0085 的本體）
-- ============================================================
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
  layer          text,      -- landmark_point、building、transport_line、water_line、water_area；0089 起多 transport_area（路口）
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
           -- 0089：同一級裡只有面的交通（路口）排在後面：路口名稱含路名（「惠中路／青海路二段口」），搜路名時不擠到道路前面
           row_number() OVER (ORDER BY CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END,
                                       k.demote,   -- 改壞開關 search_junction_first
                                       CASE WHEN p.near IS NOT NULL THEN COALESCE(vf.rep_point, k.rep_point) <-> p.near END NULLS LAST,
                                       b.tier, k.is_featured DESC, k.sort_key NULLS LAST, length(vf.name), b.fid) AS ord
    FROM best b
    CROSS JOIN p
    JOIN core.v_visible_feature vf ON vf.id = b.fid
    -- 種類與顯示設定一律取自 pub 的 view（地圖上有什麼，搜尋就只回什麼）；同時在兩者時算地標（地標性建物）。
    -- 分類比對到的只回地標
    CROSS JOIN LATERAL (
      SELECT x.kind, x.type_code, x.min_zoom, x.label_min_zoom, x.is_featured, x.sort_key, x.layer, x.query_id, x.geom_id, x.geom, x.rep_point,
             x.ord = 8 AS demote   -- 0089：只有面的交通（路口）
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
        UNION ALL
        -- 0089：只有面的交通（路口，0087；使用者 2026-11-13「搜尋找不到路口」）：有中心線的照舊取中心線（ord 3），沒有才用面
        SELECT 8, 'transport', ta.type_code, ta.min_zoom, NULL::smallint, false, NULL::smallint,
               'transport_area', ta.id, ta.geom_id, ta.geom, NULL::geometry
        FROM pub.transport_area ta WHERE split_part(vf.primary_type, '.', 1) = 'TRN' AND ta.id = b.fid AND b.match <> 'class'   -- 改壞開關 search_no_junction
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

-- ============================================================
-- 2. 接合時被合併那筆有路口：說要先刪除路口（0076 的本體）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.merge_into(p_keep bigint, p_drop bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  today date := core.today_tw();
  l     record;
  kg    bigint;
  jx    text;
BEGIN
  -- 0089：底下的子圖徵是路口（和它共用道路面，0087）：說要先刪除路口（使用者 2026-11-13）
  SELECT string_agg(COALESCE(c.name, '#' || c.id), '、' ORDER BY c.id) INTO jx
  FROM core.feature_relation r JOIN core.feature c ON c.id = r.from_feature
  WHERE r.to_feature = p_drop AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL AND core.is_junction_of(r.from_feature, p_drop);
  IF jx IS NOT NULL THEN   -- 改壞開關 merge_junction_msg_off
    RAISE EXCEPTION '「%」連結著路口：%。先刪除這些路口（路口面會併回道路），再接合；接合後要的話再切路口',
      COALESCE((SELECT name FROM core.feature WHERE id = p_drop), '#' || p_drop), jx;
  END IF;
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
