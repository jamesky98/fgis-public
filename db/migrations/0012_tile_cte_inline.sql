-- 0012 修正 0011：圖磚範圍的 CTE 不可被存成暫存結果（試作分析紀錄 A07、踩過的坑第二節）
--
-- 0011 的 tile_landmark_point 在兩條路徑各引用一次 CTE bb。PostgreSQL 12 起，被引用兩次以上的 CTE 預設會先算好存起來
-- （materialize），範圍條件於是變成 Join Filter「f.rep_point && bb.q」：先把全部 1.2 萬個地標經過 view 算完，再逐筆比對範圍，
-- 用不到 feature_rep_point_gix。症狀：每一張地標點圖磚（連 z9 空圖磚）都要 3～4 s；建物、地標面圖磚不受影響（bb 只引用一次）。
-- 實測（martin_ro、force_generic_plan，z16）：Execution 753 ms，Gather 掃 12,337 筆。
--
-- 修法：bb 加 NOT MATERIALIZED，強制展開到兩條路徑，範圍條件回到可用索引的形式。其餘與 0011 相同。

CREATE OR REPLACE FUNCTION pub.tile_landmark_point(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH lz AS (SELECT min_zoom, COALESCE(base_min_zoom, min_zoom) AS base_min_zoom
              FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_point'),
  -- NOT MATERIALIZED：bb 被兩條路徑引用，預設會被存成暫存結果，空間索引就用不到（0012）
  bb AS NOT MATERIALIZED (
         SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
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
