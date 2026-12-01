-- 0065 搜尋框用「#編號」找圖徵（開發期程第 13 項；使用者 2026-11-01 決定規則）
--
-- 1. 瀏覽頁、編輯頁共用的搜尋（api.search_features）：查詢字是「#」或全形「＃」接數字時，那個編號的圖徵排第一（match＝id）。
--    純數字不當編號（會和門牌、名稱裡的數字混在一起），照舊比對名稱。能不能回傳照舊由 pub view 決定：
--    地圖上看不到的（歇業、已消失、重複、不顯示的分類）找不到——訪客也用得到這支，不透露地圖上沒有的圖徵。
--    本體從 0060 複製，只改註明 0065 的地方；回傳欄位不變：CREATE OR REPLACE（保留權限）。
-- 2. edit.locate_feature(id)：編輯頁的「#編號」改用這支，任何狀態都找得到（使用者選）：關係樹同一份的編號、名稱、狀態、分類、種類
--    （edit.relation_item），加上重複於誰、接合到誰（還有效的那一筆關係），位置（代表點 rep_point）與外接範圍（經緯度）。
--    代表點由觸發器維護（core.feature_rep_point，0004），只有線的也有（取線上的一點）；這裡不另寫一份規則。
--    沒有形狀時位置是 null。圖徵不存在時回 NULL（後端回 404）。只給後端（fgis_app）。
--    搜到標為重複的，編輯頁選它本身、說明重複於誰（使用者選）。
--
-- 改壞開關（冒煙測試檔頭）：search_no_id、search_id_bare（第 222 項；search_all_status 也會讓第 222 項變紅）、locate_no_duplicate、locate_active_only（第 223 項）。

SET LOCAL fgis.source = 'seed:0065';
SET LOCAL fgis.reason = '0065 用「#編號」找圖徵（開發期程第 13 項）';

-- ============================================================
-- 1. 搜尋認得「#編號」（0060 的本體）
-- ============================================================
CREATE OR REPLACE FUNCTION api.search_features(
  q        text,
  near_lon double precision DEFAULT NULL,
  near_lat double precision DEFAULT NULL,
  lim      integer DEFAULT 10
) RETURNS TABLE (
  kind           text,      -- landmark（GeoServer 圖層 landmark_point）或 building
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
          WHERE r.shape IS NOT NULL AND vt.geom && r.shape AND ST_Intersects(vt.geom, r.shape)) z
    HAVING count(*) > 1
  ) tw ON true
  LEFT JOIN core.feature_type t ON t.code = r.type_code
  LEFT JOIN ref.village v ON v.village_code = r.village_code
  ORDER BY r.ord
$$;

-- ============================================================
-- 2. 編輯頁用編號找一筆（任何狀態）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.locate_feature(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT edit.relation_item(f.id) || jsonb_build_object(
    'duplicateOf', (SELECT jsonb_build_object('id', o.id, 'name', o.name)
                    FROM core.feature_relation r JOIN core.feature o ON o.id = r.to_feature
                    WHERE r.from_feature = f.id AND r.rel_type = 'duplicate_of' AND r.valid_to IS NULL
                    ORDER BY r.id DESC LIMIT 1),
    'mergedInto', (SELECT jsonb_build_object('id', o.id, 'name', o.name)
                   FROM core.feature_relation r JOIN core.feature o ON o.id = r.to_feature
                   WHERE r.from_feature = f.id AND r.rel_type = 'merged_into' AND r.valid_to IS NULL
                   ORDER BY r.id DESC LIMIT 1),
    'lon', round(ST_X(c.p)::numeric, 7), 'lat', round(ST_Y(c.p)::numeric, 7),
    'bbox', CASE WHEN bx.e IS NOT NULL THEN jsonb_build_array(round(ST_XMin(bx.e)::numeric, 7), round(ST_YMin(bx.e)::numeric, 7),
                                                              round(ST_XMax(bx.e)::numeric, 7), round(ST_YMax(bx.e)::numeric, 7)) END)
  FROM core.feature f
  -- 外接範圍：所有形狀（含已不在地圖上的圖徵）
  LEFT JOIN LATERAL (
    SELECT ST_Transform(ST_Envelope(ST_Collect(g.geom)), 4326) AS e
    FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
    WHERE fg.feature_id = f.id
  ) bx ON true
  -- 位置：代表點（觸發器依 core.feature_rep_point 維護，0004、0007；只有線的也有）
  CROSS JOIN LATERAL (SELECT ST_Transform(f.rep_point, 4326) AS p) c
  WHERE f.id = p_id
$$;
REVOKE ALL ON FUNCTION edit.locate_feature(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.locate_feature(bigint) TO fgis_app;
