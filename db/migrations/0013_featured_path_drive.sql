-- 0013 低比例尺精選路徑改為從精選清單出發（試作分析紀錄 A07）
--
-- 0012 之後，有精選地標的 z11～13 圖磚仍要 0.4～1.8 s。martin_ro、force_generic_plan 的執行計畫（z11/1710/882）：
--   精選路徑先用 feature_rep_point_gix 依範圍取出 314,476 筆圖徵，再逐筆查 featured_landmark_pkey（loops=314476），
--   最後留 19 筆 → Execution 1,054 ms。
-- 原因：Martin 以參數呼叫函式，通用計畫不知道 z，假設圖磚範圍小、空間索引划算；z11 一張圖磚卻涵蓋整個試作範圍。
--
-- 修法：精選路徑先在 MATERIALIZED 的 CTE 算出「全部精選地標」（不帶範圍條件，只能從精選表出發，數十筆），
-- 再在結果上篩範圍。CTE 只在精選路徑被掃描時才計算；一般路徑（z ≥ base_min_zoom）不受影響。
-- 「哪一級出現」仍只由 pub.landmark_point 決定。

CREATE OR REPLACE FUNCTION pub.tile_landmark_point(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH lz AS (SELECT min_zoom, COALESCE(base_min_zoom, min_zoom) AS base_min_zoom
              FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_point'),
  -- NOT MATERIALIZED：bb 被兩條路徑引用，預設會被存成暫存結果，空間索引就用不到（0012）
  bb AS NOT MATERIALIZED (
         SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
         WHERE z >= (SELECT min_zoom FROM lz)),
  -- MATERIALIZED：先算出全部精選地標，不讓規劃器改用空間索引從大範圍出發（0013）
  fp AS MATERIALIZED (SELECT * FROM pub.landmark_point WHERE is_featured),
  cand AS (
    -- 一般路徑：範圍內全部地標
    SELECT p.*, bb.env FROM pub.landmark_point p, bb
    WHERE z >= (SELECT base_min_zoom FROM lz) AND bb.q IS NOT NULL AND p.geom && bb.q
    UNION ALL
    -- 低比例尺路徑：只取精選地標（非精選在這些級數本來就不會出現）
    SELECT fp.*, bb.env FROM fp, bb
    WHERE z < (SELECT base_min_zoom FROM lz) AND bb.q IS NOT NULL AND fp.geom && bb.q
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
