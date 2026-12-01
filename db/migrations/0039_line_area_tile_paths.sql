-- 0039 交通、水系圖磚：低比例尺從圖層出發（2026-10-17 匯入後實測；踩過的坑第二節「Martin 呼叫圖磚函式用通用計畫」）
--
-- 匯入交通、水系 7,821 個圖徵後，Martin 第一次取圖磚：交通線 z11 7.1 s、z12 3.3 s、z13 1.6 s，水系線同級幾乎一樣。
-- 原因：Martin 以參數呼叫，SQL 函式的查詢以通用計畫執行，一律走 core.geom 的空間索引；z11 一張圖磚涵蓋整個試作範圍，
-- 空間索引先取出範圍內所有幾何 329,493 個（多半是建物），再逐一查是不是中心線，只留 7,142 個（martin_ro、force_generic_plan 下 1,485 ms；
-- 擁有者帶常數的客製計畫 126 ms）。交通與水系共用 core.v_line_area，所以時間一樣。
-- 做法：z14 以下從這個圖層出發——MATERIALIZED、不帶範圍條件的 CTE（只取出現級內的），範圍條件放外面（同 0013 精選地標的做法）；
-- z15 以上範圍小，維持走空間索引。只有參數的條件（z <= 14、z >= 15）是一次性的判斷，沒選到的那一支不執行。
-- 實測（NAS，martin_ro，同一交易內 A/B 後回復；圖磚 md5 四個圖層 × z11～z16 全部相同；ms）：
--                 z11     z12     z13    z14    z15    z16
--   交通線 現行  7,128   3,330   1,622   540    135     43
--          新      258     273     276   270    491    482
--   水系線 現行  7,070   3,299   1,597   529    128     40
--          新      210     180     158   155    153    154
--   水系面 現行     12      12   1,606   528    126     38
--          新        9       9     152   148    146    146
-- 所以 z14 以下用新寫法、z15 以上用現行寫法。欄位、權限、說明（Martin 讀的 JSON）不變（CREATE OR REPLACE 保留）。

CREATE OR REPLACE FUNCTION pub.tile_transport_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'transport_line')),
  -- z14 以下：從這個圖層出發（MATERIALIZED、不帶範圍條件），範圍條件放外面
  wide AS MATERIALIZED (
    SELECT l.* FROM pub.transport_line l WHERE z <= 14 AND z BETWEEN l.min_zoom AND l.max_zoom
  ),
  cand AS (
    SELECT w.* FROM wide w, bb WHERE w.geom && bb.q
    UNION ALL
    -- z15 以上：範圍小，走空間索引（0032 原本的寫法）
    SELECT l.* FROM pub.transport_line l, bb WHERE z >= 15 AND l.geom && bb.q AND z BETWEEN l.min_zoom AND l.max_zoom
  )
  SELECT ST_AsMVT(t, 'transport_line', 4096, 'geom') FROM (
    SELECT c.id, c.geom_id, c.type_code, c.z_order, c.sort_key, c.style_key, c.level,
           CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                THEN CASE WHEN c.label_field = 'short' THEN COALESCE(c.short_name, c.name) ELSE c.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(c.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM cand c, bb
    WHERE bb.q IS NOT NULL
    ORDER BY c.z_order, c.sort_key, c.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION pub.tile_transport_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'transport_area')),
  -- z14 以下：從這個圖層出發（MATERIALIZED、不帶範圍條件），範圍條件放外面
  wide AS MATERIALIZED (
    SELECT l.* FROM pub.transport_area l WHERE z <= 14 AND z BETWEEN l.min_zoom AND l.max_zoom
  ),
  cand AS (
    SELECT w.* FROM wide w, bb WHERE w.geom && bb.q
    UNION ALL
    -- z15 以上：範圍小，走空間索引（0032 原本的寫法）
    SELECT l.* FROM pub.transport_area l, bb WHERE z >= 15 AND l.geom && bb.q AND z BETWEEN l.min_zoom AND l.max_zoom
  )
  SELECT ST_AsMVT(t, 'transport_area', 4096, 'geom') FROM (
    SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key, c.level,
           ST_AsMVTGeom(ST_Transform(c.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM cand c, bb
    WHERE bb.q IS NOT NULL
    ORDER BY c.z_order, c.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION pub.tile_water_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'water_line')),
  -- z14 以下：從這個圖層出發（MATERIALIZED、不帶範圍條件），範圍條件放外面
  wide AS MATERIALIZED (
    SELECT l.* FROM pub.water_line l WHERE z <= 14 AND z BETWEEN l.min_zoom AND l.max_zoom
  ),
  cand AS (
    SELECT w.* FROM wide w, bb WHERE w.geom && bb.q
    UNION ALL
    -- z15 以上：範圍小，走空間索引（0032 原本的寫法）
    SELECT l.* FROM pub.water_line l, bb WHERE z >= 15 AND l.geom && bb.q AND z BETWEEN l.min_zoom AND l.max_zoom
  )
  SELECT ST_AsMVT(t, 'water_line', 4096, 'geom') FROM (
    SELECT c.id, c.geom_id, c.type_code, c.z_order, c.sort_key, c.style_key,
           CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                THEN CASE WHEN c.label_field = 'short' THEN COALESCE(c.short_name, c.name) ELSE c.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(c.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM cand c, bb
    WHERE bb.q IS NOT NULL
    ORDER BY c.z_order, c.sort_key, c.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION pub.tile_water_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'water_area')),
  -- z14 以下：從這個圖層出發（MATERIALIZED、不帶範圍條件），範圍條件放外面
  wide AS MATERIALIZED (
    SELECT l.* FROM pub.water_area l WHERE z <= 14 AND z BETWEEN l.min_zoom AND l.max_zoom
  ),
  cand AS (
    SELECT w.* FROM wide w, bb WHERE w.geom && bb.q
    UNION ALL
    -- z15 以上：範圍小，走空間索引（0032 原本的寫法）
    SELECT l.* FROM pub.water_area l, bb WHERE z >= 15 AND l.geom && bb.q AND z BETWEEN l.min_zoom AND l.max_zoom
  )
  SELECT ST_AsMVT(t, 'water_area', 4096, 'geom') FROM (
    SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key,
           ST_AsMVTGeom(ST_Transform(c.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM cand c, bb
    WHERE bb.q IS NOT NULL
    ORDER BY c.z_order, c.id
  ) t
  WHERE t.geom IS NOT NULL
$$;
