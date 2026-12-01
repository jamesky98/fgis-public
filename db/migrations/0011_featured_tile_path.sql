-- 0011 低比例尺地標圖磚只從精選清單取（效能；試作分析紀錄 A07）
--
-- 0009 讓精選地標在 z11～13 出現後，這些級數的地標圖磚不能再整張回空，必須掃描範圍內全部地標再依比例尺丟掉。
-- z11 一張就涵蓋整個試作範圍：實測 z11 圖磚 3.5 s（Martin 第一次取），以 martin_ro EXPLAIN ANALYZE 查詢本身 631 ms——
-- core.feature 整表平行掃描 31 萬筆（讀磁碟 5.9 萬頁），最後只留 7 筆。
--
-- 做法：只改取資料的路徑，不改規則。
--   低於「非精選地標的最小出現級」（base_min_zoom，試作為 z14）時，能出現的只可能是精選地標
--   （非精選的出現級 ≥ base_min_zoom），所以只從精選地標取；其餘級數照舊。
--   兩條路徑最後都經過同一個條件 z BETWEEN p.min_zoom AND p.max_zoom，「哪一級出現」仍只由 pub.landmark_point 決定。

-- ============================================================
-- 1. pub.tile_layer_zoom：最後加 base_min_zoom（不計精選設定的最小出現級；既有兩欄與 0009 相同）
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
               ('footprint', 'landmark_area'), ('site', 'landmark_area')) l (role, tile_layer) ON l.role = fg.role
  WHERE fg.min_zoom IS NOT NULL
  UNION ALL
  SELECT 'landmark_point', fl.min_zoom, true FROM core.featured_landmark fl WHERE fl.min_zoom IS NOT NULL
) x
GROUP BY x.tile_layer;

-- ============================================================
-- 2. tile_landmark_point：兩條取資料路徑（以 z 選一條，另一條不執行）
--    p.is_featured 的條件讓 landmark_point 對精選表的 LEFT JOIN 變成內連結，可以從精選表（數十筆）出發逐筆查
-- ============================================================
CREATE OR REPLACE FUNCTION pub.tile_landmark_point(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH lz AS (SELECT min_zoom, COALESCE(base_min_zoom, min_zoom) AS base_min_zoom
              FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_point'),
  bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
         WHERE z >= (SELECT min_zoom FROM lz)),
  cand AS (
    -- 一般路徑：範圍內全部地標
    SELECT p.*, bb.env FROM pub.landmark_point p, bb
    WHERE z >= (SELECT base_min_zoom FROM lz) AND bb.q IS NOT NULL AND p.geom && bb.q
    UNION ALL
    -- 低比例尺路徑：只取精選地標（非精選在這些級數本來就不會出現）
    SELECT p.*, bb.env FROM pub.landmark_point p, bb
    WHERE z < (SELECT base_min_zoom FROM lz) AND p.is_featured AND bb.q IS NOT NULL AND p.geom && bb.q
  )
  SELECT ST_AsMVT(t, 'landmark_point', 4096, 'geom', 'id') FROM (
    SELECT c.id, c.type_code, c.sort_key, c.style_key, c.is_derived, c.is_featured,
           CASE WHEN z >= COALESCE(c.label_min_zoom, 0)
                THEN CASE WHEN c.label_field = 'short' THEN COALESCE(c.short_name, c.name) ELSE c.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(c.geom, 3857), c.env, 4096, 64, true) AS geom
    FROM cand c
    WHERE z BETWEEN c.min_zoom AND c.max_zoom
    ORDER BY c.sort_key, c.id
  ) t
  WHERE t.geom IS NOT NULL
$$;
