-- 0041 搜尋納入交通、水系與公路路線（決策紀錄第 20 條補充 2026-10-18，使用者決定）
--
-- 1. 有編號的公路（國道、省道）做「路線＋路段」：路段依行政區各一個圖徵（tools/data/import_transport_water.py），
--    另建路線圖徵（分類「公路路線」TRN.ROUTE.HIGHWAY，自己不存幾何，以 core.route_member 依序連結路段；0032 的結構）。
-- 2. 搜尋（api.search_features，本體從 0031 複製，只改註明 0041 的地方）：
--    - 交通、水系依名稱、其他名稱比對（不比對分類名稱：「市區道路」有 7 千多筆，全部回傳沒有意義）；
--    - 是路線成員的路段由路線代表（搜「中山高速公路」回傳國道1號，不是每一區的路段）；
--    - 路線的位置、縮放範圍、點選查詢都用離地圖中心最近的路段；
--    - 結果多帶 layer、query_id、geom_id（前端以 GeoServer 查詢；交通、水系的主鍵是 (id, geom_id)）與外接範圍（點選後縮放到整條，
--      使用者決定）；線、面跨好幾個區時 town_name 列出經過的區。
--    - 排序不分種類，照原本的規則（完全相同 > 開頭相同 > 包含，同級依距離；使用者決定）。
--    回傳欄位改變不能 CREATE OR REPLACE：DROP 後重建，權限、jit = off（0036）、random_page_cost = 1.1（0037）寫回定義。

SET LOCAL fgis.source = 'seed:0041';
SET LOCAL fgis.reason = '0041 搜尋納入交通、水系與公路路線';

INSERT INTO core.feature_type (code, parent_code, name_zh, name_en, default_link, allowed_geom, sort_order, note) VALUES
  ('TRN.ROUTE.HIGHWAY', 'TRN.ROUTE', '公路路線', 'Highway route', 'none', '{}', 3,
   '有編號的公路（國道、省道、縣道）：路線自己不存幾何，以 core.route_member 依序連結各區的路段（決策紀錄第 20 條補充 2026-10-18）')
ON CONFLICT (code) DO NOTHING;

INSERT INTO core.classification_scheme (code, name, version, url, note) VALUES
  ('FGIS_ROUTE', '本系統的路線種類', '2026-10-18', NULL, '匯入腳本建立路線時用（tools/data/import_transport_water.py）')
ON CONFLICT (code) DO NOTHING;
INSERT INTO core.feature_type_mapping (scheme_code, external_code, feature_type_code, external_label, match_kind) VALUES
  ('FGIS_ROUTE', 'highway', 'TRN.ROUTE.HIGHWAY', '公路路線', 'exact')
ON CONFLICT DO NOTHING;

DROP FUNCTION IF EXISTS api.search_features(text, double precision, double precision, integer);
CREATE FUNCTION api.search_features(
  q        text,
  near_lon double precision DEFAULT NULL,
  near_lat double precision DEFAULT NULL,
  lim      integer DEFAULT 10
) RETURNS TABLE (
  kind           text,      -- landmark（GeoServer 圖層 landmark_point）或 building
  id             bigint,
  name           text,
  matched_name   text,      -- 不是主名稱比對到時：比對到的其他名稱或分類名稱
  match          text,      -- name、short、alias、historical、brand、en、class
  type_code      text,
  type_name      text,
  town_name      text,
  village_name   text,
  lon            double precision,
  lat            double precision,
  min_zoom       smallint,
  label_min_zoom smallint,
  -- 0041：點選與查詢用的圖層與 feature（路線是離地圖中心最近的路段）；線、面的外接範圍（縮放用；點為 NULL）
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
        -- 是路線成員的路段由路線代表，不單獨回傳（搜「中山高速公路」回傳國道1號，不是每一區的路段）
        SELECT 3, 'transport', tl.type_code, tl.min_zoom, tl.label_min_zoom, false, tl.sort_key,
               'transport_line', tl.id, tl.geom_id, tl.geom, NULL::geometry
        FROM pub.transport_line tl WHERE tl.id = b.fid AND b.match <> 'class'
          AND NOT EXISTS (SELECT 1 FROM core.route_member rm WHERE rm.member_id = tl.id AND rm.valid_to IS NULL)
        UNION ALL
        SELECT 4, 'water', wl.type_code, wl.min_zoom, wl.label_min_zoom, false, wl.sort_key,
               'water_line', wl.id, wl.geom_id, wl.geom, NULL::geometry
        FROM pub.water_line wl WHERE wl.id = b.fid AND b.match <> 'class'
        UNION ALL
        SELECT 5, 'water', wa.type_code, wa.min_zoom, NULL::smallint, false, NULL::smallint,
               'water_area', wa.id, wa.geom_id, wa.geom, NULL::geometry
        FROM pub.water_area wa WHERE wa.id = b.fid AND b.match <> 'class'
        UNION ALL
        -- 路線（公路路線，0041）：自己不存幾何（0032）；位置、縮放範圍、查詢都用離地圖中心最近的路段（使用者 2026-10-18 決定）
        SELECT 6, 'route', vf.primary_type, ms.min_zoom, ms.label_min_zoom, false, NULL::smallint,
               'transport_line', ms.id, ms.geom_id, ms.geom, ms.rep_point
        FROM (
          SELECT tl.id, tl.geom_id, tl.geom, tl.min_zoom, tl.label_min_zoom, sf.rep_point
          FROM core.route_member rm
          JOIN pub.transport_line tl ON tl.id = rm.member_id
          JOIN core.feature sf ON sf.id = rm.member_id
          WHERE rm.route_id = b.fid AND rm.valid_to IS NULL AND b.match <> 'class'
          ORDER BY CASE WHEN p.near IS NOT NULL THEN tl.geom <-> p.near END NULLS LAST, rm.seq, tl.geom_id
          LIMIT 1
        ) ms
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

REVOKE ALL ON FUNCTION api.search_features(text, double precision, double precision, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.search_features(text, double precision, double precision, integer) TO fgis_app;
