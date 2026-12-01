-- 0022 搜尋排序：後段（包含、分類相符）依地圖中心距離排（決策紀錄第 16 條補充）
--
-- 2026-10-12 NAS 實測：審計新村合併後次要分類是「市場」，在審計新村旁搜「市場」卻排不進清單——
-- 分類相符是最後一級（7），全市名稱含「市場」的（第 5 級）就超過 20 筆上限。
-- 打分類詞多半是要找「這附近的○○」；名稱包含與分類相符都是「包含」，不該依比對來源拆開。
-- 改為：1～4 級（完全相同、開頭相同）照舊排最前面；5～7 級併成一組，組內依離 near 的距離，同距離再比原本的級數。
-- 沒有 near（搜尋時沒給地圖中心）時，組內的距離都是 NULL，次序與 0016 完全相同。
-- 函式本體從 0016 原樣複製，只改排序（ranked 的 row_number）。
SET LOCAL fgis.source = 'seed:0022';
SET LOCAL fgis.reason = '0022 搜尋排序：後段依地圖中心距離（決策紀錄第 16 條補充）';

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
  match          text,      -- name、short、alias、historical、brand、en、class
  type_code      text,
  type_name      text,
  town_name      text,
  village_name   text,
  lon            double precision,
  lat            double precision,
  min_zoom       smallint,
  label_min_zoom smallint
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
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
    SELECT fc.feature_id, 7, s.name_zh, 'class'
    FROM (
      SELECT sub.code, t.name_zh
      FROM core.feature_type t, p, core.feature_type sub
      WHERE t.is_active AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')
        AND core.search_norm(t.name_zh) LIKE '%' || p.pat || '%'
        AND (sub.code = t.code OR left(sub.code, length(t.code) + 1) = t.code || '.')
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
           vf.rep_point, vf.village_code,
           -- 第 5～7 級（包含、別名包含、分類相符）併成一組、組內依距離（0022）；沒有 near 時距離都是 NULL，等於照舊依級數
           row_number() OVER (ORDER BY CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END,
                                       CASE WHEN p.near IS NOT NULL THEN vf.rep_point <-> p.near END NULLS LAST,
                                       b.tier, k.is_featured DESC, k.sort_key NULLS LAST, length(vf.name), b.fid) AS ord
    FROM best b
    CROSS JOIN p
    JOIN core.v_visible_feature vf ON vf.id = b.fid
    -- 種類與顯示設定一律取自 pub 的 view（地圖上有什麼，搜尋就只回什麼）；同時在兩者時算地標（地標性建物）。
    -- 分類比對到的只回地標
    CROSS JOIN LATERAL (
      SELECT x.kind, x.type_code, x.min_zoom, x.label_min_zoom, x.is_featured, x.sort_key
      FROM (
        SELECT 1 AS ord, 'landmark'::text AS kind, lp.type_code, lp.min_zoom, lp.label_min_zoom, lp.is_featured, lp.sort_key
        FROM pub.landmark_point lp WHERE lp.id = b.fid
        UNION ALL
        SELECT 2, 'building', bd.type_code, bd.min_zoom, bd.label_min_zoom, false, NULL::smallint
        FROM pub.building bd WHERE bd.id = b.fid AND b.match <> 'class'
      ) x
      ORDER BY x.ord LIMIT 1
    ) k
    WHERE vf.rep_point IS NOT NULL
    ORDER BY ord
    LIMIT least(greatest(COALESCE(lim, 10), 1), 50)
  )
  -- 坐標轉換與村里名稱只對取出的這幾筆做
  SELECT r.kind, r.fid, r.name, r.matched_name, r.match, r.type_code, t.name_zh, v.town_name, v.village_name,
         ST_X(ll.g), ST_Y(ll.g), r.min_zoom, r.label_min_zoom
  FROM ranked r
  CROSS JOIN LATERAL (SELECT ST_Transform(r.rep_point, 4326) AS g) ll
  LEFT JOIN core.feature_type t ON t.code = r.type_code
  LEFT JOIN ref.village v ON v.village_code = r.village_code
  ORDER BY r.ord
$$;
COMMENT ON FUNCTION api.search_features(text, double precision, double precision, integer) IS
  '地圖搜尋（決策紀錄第 16 條）；後端 /api/search 呼叫，只回傳地圖上看得到的圖徵';

REVOKE ALL ON FUNCTION api.search_features(text, double precision, double precision, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.search_features(text, double precision, double precision, integer) TO fgis_app;
