-- 0040 交通、水系圖磚改成 plpgsql 明確分支（0039 的再修正；2026-10-17 部署 0039 後實測）
--
-- 0039 在同一個 SQL 函式裡用 UNION ALL 放兩條路徑，以「z <= 14」「z >= 15」只有參數的條件切換，
-- 以為沒選到的那一支不會執行。部署後第一次取：z15、z16 的時間等於「從圖層出發」那一支的成本——交通線 z16 43 → 341 ms、
-- 交通面 z16 42 → 316 ms、水系線、水系面 z15～z16 約 150 ms。z15 以上是最常用的比例尺，0039 讓它們變慢。
-- 0039 的 A/B 只比了「一律現行」與「一律從圖層出發」，沒有量合在一起之後的版本（踩過的坑第二節）。
-- 改為 plpgsql：IF z <= 14 THEN 從圖層出發（OFFSET 0 的子查詢，不讓範圍條件推進去）ELSE 空間索引 END IF，兩支各自有計畫；
-- 還沒到這個圖層最小的出現級、或範圍外，一開始就回傳 NULL（Martin 回 204）。
-- 實測（NAS，martin_ro，交易內 A/B 後回復；各跑 6 次取最後一次（plpgsql 第 6 次起用通用計畫，同 Martin 長時間執行）；
-- 四個圖層 × z11～z16 × 兩個位置，圖磚 md5 全部與 0039 相同；ms）：
--                 z11    z13    z14    z15    z16
--   交通線 0039   264    269    261    334    337
--          本次   250    246    243    142     35
--   交通面 z16：297 → 39；水系線 z16：144 → 30；水系面 z16：137 → 27；未到出現級時 22 → 2
-- 欄位、權限、說明（Martin 讀的 JSON）不變（CREATE OR REPLACE 保留；語言由 sql 改為 plpgsql 可以直接取代）。

CREATE OR REPLACE FUNCTION pub.tile_transport_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  IF z < (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'transport_line') THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  IF z <= 14 THEN
    SELECT ST_AsMVT(t, 'transport_line', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.sort_key, c.style_key, c.level,
             CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                  THEN CASE WHEN c.label_field = 'short' THEN COALESCE(c.short_name, c.name) ELSE c.name END
             END AS label,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.transport_line l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.sort_key, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'transport_line', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.sort_key, c.style_key, c.level,
             CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                  THEN CASE WHEN c.label_field = 'short' THEN COALESCE(c.short_name, c.name) ELSE c.name END
             END AS label,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.transport_line c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.sort_key, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_transport_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  IF z < (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'transport_area') THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  IF z <= 14 THEN
    SELECT ST_AsMVT(t, 'transport_area', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key, c.level,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.transport_area l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'transport_area', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key, c.level,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.transport_area c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_water_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  IF z < (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'water_line') THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  IF z <= 14 THEN
    SELECT ST_AsMVT(t, 'water_line', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.sort_key, c.style_key,
             CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                  THEN CASE WHEN c.label_field = 'short' THEN COALESCE(c.short_name, c.name) ELSE c.name END
             END AS label,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.water_line l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.sort_key, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'water_line', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.sort_key, c.style_key,
             CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                  THEN CASE WHEN c.label_field = 'short' THEN COALESCE(c.short_name, c.name) ELSE c.name END
             END AS label,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.water_line c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.sort_key, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_water_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  IF z < (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'water_area') THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  IF z <= 14 THEN
    SELECT ST_AsMVT(t, 'water_area', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.water_area l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'water_area', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.water_area c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.id
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;
