-- 0101 地標點、地標面、建物的圖磚函式改成 PL/pgSQL：每張固定多 50～70 ms 的規劃時間拿掉
--
-- 症狀（2026-11-20，NAS，z17）：沒有資料的格也要花地標面 64 ms、地標點 45 ms、建物 13 ms，交通、水系等 7 支都在 1.5 ms 以下。
-- 原因（auto_explain）：地標面 z17 空的格，函式裡的查詢 0.4 ms、整個呼叫 76 ms（shared hit 2,023）；地標點 1.2 ms、整個 60 ms。
--   這三支是 LANGUAGE sql 而且不會被內嵌（回傳一個值、本文是 WITH … SELECT ST_AsMVT），每次呼叫都重新規劃本文，
--   view（pub.landmark_point、pub.landmark_area、pub.building_part、pub.tile_layer_zoom）層層展開，規劃比執行久得多。
--   交通、水系、新增圖層 0040 起是 PL/pgSQL，計畫在連線裡快取，沒有這個成本。
-- 做法：查詢本文一字不改，只包成 PL/pgSQL（SELECT … INTO mvt、RETURN mvt），SET jit = off 照舊；
--   計畫照舊用 $1～$3 參數（SQL 函式本來就是帶參數規劃，見 auto_explain 的 Query Parameters），快取後與原本相同。
-- 0100 起這三支在 tile schema（pub.tile_* 先查預先做好的圖磚）。
-- 冒煙測試第 269 項（圖磚的計算函式都是 PL/pgSQL）；改壞開關 tile_sql_language。


CREATE OR REPLACE FUNCTION tile.tile_building(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE mvt bytea;
BEGIN
  -- 0101：查詢本文照舊，只包成 PL/pgSQL（計畫在連線裡快取，不必每次重新規劃）
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'building'))
  SELECT ST_AsMVT(t, 'building', 4096, 'geom', 'id') INTO mvt FROM (
    -- 0079：每個建物面以空間索引篩，再依建物（與它的分類、樣式）合成一個圖磚圖徵
    SELECT b.id, b.type_code, b.house_type, b.structure, b.floors_above, b.z_order, b.style_key,
           CASE WHEN NOT b.has_landmark_point AND z >= COALESCE(b.label_min_zoom, 0)
                THEN CASE WHEN b.label_field = 'short' THEN COALESCE(b.short_name, b.name) ELSE b.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(ST_CollectionHomogenize(ST_Collect(b.geom)), 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.building_part b, bb
    WHERE bb.q IS NOT NULL AND b.geom && bb.q AND z BETWEEN b.min_zoom AND b.max_zoom
    GROUP BY b.id, b.type_code, b.house_type, b.structure, b.floors_above, b.z_order, b.style_key,
             b.has_landmark_point, b.label_min_zoom, b.label_field, b.short_name, b.name, bb.env
    OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
  ) t
  WHERE t.geom IS NOT NULL;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION tile.tile_landmark_point(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE mvt bytea;
BEGIN
  -- 0101：查詢本文照舊，只包成 PL/pgSQL（計畫在連線裡快取，不必每次重新規劃）
  WITH lz AS (SELECT min_zoom, COALESCE(base_min_zoom, min_zoom) AS base_min_zoom
              FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_point'),
  -- NOT MATERIALIZED：bb 被兩條路徑引用，預設會被存成暫存結果，空間索引就用不到（0012）
  bb AS NOT MATERIALIZED (
         SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
         WHERE z >= (SELECT min_zoom FROM lz)),
  -- MATERIALIZED：先算出全部精選地標，不讓規劃器改用空間索引從大範圍出發（0013）
  -- 0093：加上依密度提前到一般路徑門檻以下的（從結果表的幾十～幾百筆出發逐筆查；關閉時是空的）。
  -- 不寫成「is_featured OR min_zoom < 門檻」：規劃器就不能從重要地標清單出發，關閉時低比例尺的圖磚也要把全部地標算一遍
  fp AS MATERIALIZED (
    SELECT * FROM pub.landmark_point WHERE is_featured
    UNION ALL
    SELECT * FROM pub.landmark_point
    WHERE NOT is_featured AND id IN (SELECT e.feature_id FROM pub.landmark_density_early e WHERE e.min_zoom < (SELECT base_min_zoom FROM lz))),
  cand AS (
    -- 一般路徑：範圍內全部地標
    SELECT p.*, bb.env FROM pub.landmark_point p, bb
    WHERE z >= (SELECT base_min_zoom FROM lz) AND bb.q IS NOT NULL AND p.geom && bb.q
    UNION ALL
    -- 低比例尺路徑：只取精選地標與提前的（其他在這些級數本來就不會出現）
    SELECT fp.*, bb.env FROM fp, bb
    WHERE z < (SELECT base_min_zoom FROM lz) AND bb.q IS NOT NULL AND fp.geom && bb.q
  )
  SELECT ST_AsMVT(t, 'landmark_point', 4096, 'geom', 'id') INTO mvt FROM (
    SELECT c.id, c.type_code, c.sort_key, c.style_key, c.is_derived, c.is_featured,
           CASE WHEN z >= COALESCE(c.label_min_zoom, 0)
                THEN CASE WHEN c.label_field = 'short' THEN COALESCE(c.short_name, c.name) ELSE c.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(c.geom, 3857), c.env, 4096, 64, true) AS geom
    FROM cand c
    WHERE z BETWEEN c.min_zoom AND c.max_zoom
    ORDER BY c.sort_key, c.id
    OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
  ) t
  WHERE t.geom IS NOT NULL;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION tile.tile_landmark_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE mvt bytea;
BEGIN
  -- 0101：查詢本文照舊，只包成 PL/pgSQL（計畫在連線裡快取，不必每次重新規劃）
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_area'))
  SELECT ST_AsMVT(t, 'landmark_area', 4096, 'geom') INTO mvt FROM (
    SELECT a.id, a.geom_id, a.type_code, a.role, a.z_order, a.style_key,
           ST_AsMVTGeom(ST_Transform(a.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.landmark_area a, bb
    WHERE bb.q IS NOT NULL AND a.geom && bb.q AND z BETWEEN a.min_zoom AND a.max_zoom
    ORDER BY a.z_order, a.id
    OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
  ) t
  WHERE t.geom IS NOT NULL;
  RETURN mvt;
END $f$;


-- 檢查：tile 的圖磚計算函式都是 PL/pgSQL、都關 JIT
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(p.proname, '、') INTO bad
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN pg_language l ON l.oid = p.prolang
  WHERE n.nspname = 'tile' AND p.proname LIKE 'tile\_%' AND p.prorettype = 'bytea'::regtype
    AND (l.lanname <> 'plpgsql' OR NOT COALESCE('jit=off' = ANY (p.proconfig), false));
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0101：這些圖磚函式不是 PL/pgSQL 或沒有關 JIT：%', bad;
  END IF;
END $$;
