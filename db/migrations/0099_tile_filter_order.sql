-- 0099 圖磚函式變慢的兩個原因（2026-11-19；主地圖沒快取時一格一格出現，對外網址開圖約 8.5 s）
--
-- 量測（NAS 直接呼叫函式、一張一張、資料在記憶體；北屯 z15 21 張）：一格 10 層合計約 1.55 s，
-- 交通單線 372 ms、水系單線 323 ms、地標面 186 ms、新增圖層 143 ms、其他各約 100 ms。auto_explain 看到兩個原因：
--
-- 1. 外層的 WHERE t.geom IS NOT NULL 被規劃器推進最裡面的空間索引查詢：
--    範圍內約 4,700 個幾何（建物、地標、道路全部）每個都先 ST_Transform＋ST_AsMVTGeom，才去接 feature_geom 挑出這一層的
--    （交通單線最後用到 12 個、地標面 13 個），每張約 95～100 ms。
--    做法：內層子查詢加 OFFSET 0（有 OFFSET 的子查詢不接受外層條件下推），條件留在外層、只對挑出來的算；結果不變。
-- 2. 單線（core.v_line_single 的「縮小時的中心線」那一段）JOIN core.v_shape_zoom：估計 10 筆、實際 7,868 筆，
--    規劃器從 feature_shape_width 出發把全部中心線的換面級算完，最後才比圖磚範圍（用到 125 條），每張固定 0.3 s（z11～z15 都一樣）。
--    做法：改成 LATERAL 逐筆查（OFFSET 0 不讓它被攤平回 JOIN），先由範圍挑中心線再算；欄位與結果不變。
--    逐筆查在 z11～14（照級數先篩、幾乎全部中心線都要算）比整批慢（交通單線 372 → 522 ms），
--    所以單線圖磚 z13～14 也先比範圍（→ 129～232 ms）；z11～12 一張圖磚涵蓋整個範圍，先比範圍反而更慢（→ 634 ms），維持照級數先篩。
--
-- 試跑（2026-11-20，NAS，88 張 × 10 支）：一格 10 層 z15 1,569 → 376 ms、z16 1,034 → 300 ms、z13 4,184 → 2,794 ms、z11 4,265 → 2,306 ms。
-- 圖磚內容：34 張 md5 不同但長度相同，全部都有排序鍵相同的列（同一筆圖徵有多個幾何，ORDER BY 沒有分出先後），只是這幾列換了順序。
--
-- 函式本文照最新的定義（0079 建物、0093 地標點、0007 地標面、0040 交通線／水系線、0090 交通面／水系面、0049 單線、0073 新增圖層）
-- 只加 OFFSET 0 那一行；SET jit = off 寫在定義裡（CREATE OR REPLACE 會整組取代 SET 子句，0094）。
-- 試跑時逐張比對修改前後的圖磚內容（md5）一致。
-- 冒煙測試：第 262 項（圖磚函式的外層條件都有 OFFSET 0 擋著）、第 263 項（單線 view 由範圍出發）；
-- 改壞開關 tile_filter_pushdown、line_single_eager。

CREATE OR REPLACE VIEW core.v_line_single AS
SELECT vf.id, g.id AS geom_id, vf.name, COALESCE(fg.type_code, vf.primary_type) AS type_code,
       split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) AS main_code,
       COALESCE(fl.min_zoom, fg.min_zoom, d.min_zoom) AS min_zoom, COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint AS z_order, d.sort_key, d.style_key,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom, false AS overview
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'centerline' AND fg.as_shape
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = 'single'
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id                      -- 0056：重要地標
WHERE split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type))
UNION ALL
SELECT vf.id, g.id, vf.name, COALESCE(fg.type_code, vf.primary_type), split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1),
       COALESCE(fo.min_zoom, fg.min_zoom, d.min_zoom), LEAST(COALESCE(fg.max_zoom, d.max_zoom), sz.zoom - 1)::smallint,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint, d.sort_key, d.style_key,
       vf.attrs ->> 'level', vf.village_code, g.geom, true
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'centerline' AND NOT fg.as_shape
JOIN core.geom g ON g.id = fg.geom_id
-- 0099：換成面的級數逐筆查（LATERAL＋OFFSET 0 不讓規劃器攤平）：先用圖磚範圍挑出中心線，再算這幾條的；
-- 原本 JOIN core.v_shape_zoom 時規劃器把全部中心線（7,867 條）的換面級先算完才比範圍，每張單線圖磚固定多 0.3 秒
CROSS JOIN LATERAL (SELECT s.zoom FROM core.v_shape_zoom s WHERE s.feature_id = vf.id OFFSET 0) sz
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = 'single'
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
LEFT JOIN core.featured_landmark fo ON fo.feature_id = vf.id                      -- 0056：重要地標（縮小時的中心線）
WHERE split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type));

CREATE OR REPLACE FUNCTION pub.tile_building(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE SET jit = off AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'building'))
  SELECT ST_AsMVT(t, 'building', 4096, 'geom', 'id') FROM (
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
  WHERE t.geom IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION pub.tile_landmark_point(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE SET jit = off AS $$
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
  SELECT ST_AsMVT(t, 'landmark_point', 4096, 'geom', 'id') FROM (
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
  WHERE t.geom IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION pub.tile_landmark_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE SET jit = off AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_area'))
  SELECT ST_AsMVT(t, 'landmark_area', 4096, 'geom') FROM (
    SELECT a.id, a.geom_id, a.type_code, a.role, a.z_order, a.style_key,
           ST_AsMVTGeom(ST_Transform(a.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.landmark_area a, bb
    WHERE bb.q IS NOT NULL AND a.geom && bb.q AND z BETWEEN a.min_zoom AND a.max_zoom
    ORDER BY a.z_order, a.id
    OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
  ) t
  WHERE t.geom IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION pub.tile_transport_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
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
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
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
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_transport_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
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
             c.name,   -- 0090
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.transport_area l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'transport_area', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key, c.level,
             c.name AS name,   -- 0090；改壞開關 transport_area_tile_no_name
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.transport_area c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_transport_single(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  IF z < (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'transport_single') THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  -- 0099：z<=12 一張圖磚幾乎涵蓋整個範圍，照級數先篩；z13～14 先比範圍（單線的換面級是逐筆查的，0099 的 v_line_single），
  -- 試跑（交通單線）：z13 521 → 232 ms、z14 522 → 129 ms；z11～12 先比範圍反而 518 → 634 ms，所以分開
  IF z <= 12 THEN
    SELECT ST_AsMVT(t, 'transport_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key, c.level,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.transport_single l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  ELSIF z <= 14 THEN
    SELECT ST_AsMVT(t, 'transport_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key, c.level,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.transport_single l WHERE z BETWEEN l.min_zoom AND l.max_zoom AND l.geom && q OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'transport_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key, c.level,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.transport_single c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_water_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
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
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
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
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_water_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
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
             c.name,   -- 0090
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.water_area l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'water_area', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key,
             c.name AS name,   -- 0090；改壞開關 water_area_tile_no_name
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.water_area c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_water_single(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  IF z < (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'water_single') THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  -- 0099：z<=12 一張圖磚幾乎涵蓋整個範圍，照級數先篩；z13～14 先比範圍（單線的換面級是逐筆查的，0099 的 v_line_single），
  -- 試跑（交通單線）：z13 521 → 232 ms、z14 522 → 129 ms；z11～12 先比範圍反而 518 → 634 ms，所以分開
  IF z <= 12 THEN
    SELECT ST_AsMVT(t, 'water_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.water_single l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  ELSIF z <= 14 THEN
    SELECT ST_AsMVT(t, 'water_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.water_single l WHERE z BETWEEN l.min_zoom AND l.max_zoom AND l.geom && q OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  ELSE
    SELECT ST_AsMVT(t, 'water_single', 4096, 'geom') INTO mvt FROM (
      SELECT c.id, c.geom_id, c.type_code, c.z_order, c.style_key,
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM pub.water_single c
      WHERE c.geom && q AND z BETWEEN c.min_zoom AND c.max_zoom
      ORDER BY c.z_order, c.id
      OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION pub.tile_extra(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE env geometry; q geometry; part bytea; mvt bytea := ''::bytea; l text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pub.extra_layer) THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  FOR l IN SELECT el.layer FROM pub.extra_layer el ORDER BY 1 LOOP
    SELECT ST_AsMVT(t, l, 4096, 'geom') INTO part FROM (
      SELECT c.id, c.geom_id, c.type_code, c.style_key, c.z_order, c.sort_key, c.label, c.label_only, c.name, c.geom
      FROM (
        -- 形狀：線、點的名稱跟著形狀（線沿線排）；面的名稱另外送點（下一段）
        SELECT s.id, s.geom_id, s.type_code, s.style_key, s.z_order, s.sort_key,
               CASE WHEN s.role <> 'surface' AND z >= COALESCE(s.label_min_zoom, 99)
                    THEN CASE WHEN s.label_field = 'short' THEN COALESCE(s.short_name, s.name) ELSE s.name END END AS label,
               false AS label_only,
               s.name AS name,   -- 0073：點選清單的名稱（面不帶 label）；改壞開關 extra_shape_no_name
               CASE s.role WHEN 'surface' THEN 0 WHEN 'centerline' THEN 1 ELSE 2 END AS ord,
               ST_AsMVTGeom(ST_Transform(s.geom, 3857), env, 4096, 64, true) AS geom
        FROM pub.extra_feature s
        WHERE s.layer = l AND s.geom && q AND z BETWEEN s.min_zoom AND s.max_zoom
        UNION ALL
        -- 面的名稱：一個點，名稱級到最大級之間都送（名稱級早於形狀級時，形狀還沒出現就先標名稱；決策紀錄第 33 條）
        SELECT s.id, s.geom_id, s.type_code, s.style_key, s.z_order, s.sort_key,
               CASE WHEN s.label_field = 'short' THEN COALESCE(s.short_name, s.name) ELSE s.name END,
               true, NULL::text, 3,
               ST_AsMVTGeom(ST_Transform(ST_PointOnSurface(s.geom), 3857), env, 4096, 64, true)
        FROM pub.extra_feature s
        WHERE s.layer = l AND s.role = 'surface' AND s.name IS NOT NULL AND s.geom && q
          AND z >= s.label_min_zoom AND z <= s.max_zoom   -- 改壞開關 extra_label_with_shape
        OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
      ) c
      WHERE c.geom IS NOT NULL
      ORDER BY c.ord, c.z_order, c.id
    ) t;
    mvt := mvt || COALESCE(part, ''::bytea);
  END LOOP;
  RETURN NULLIF(mvt, ''::bytea);
END $f$;

-- 漏了哪一支就擋下（0094 的 jit 檢查；新增圖磚函式時一起照這個寫法）
DO $$
DECLARE missing text;
BEGIN
  SELECT string_agg(p.oid::regprocedure::text, '、') INTO missing
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'pub' AND p.proname LIKE 'tile\_%' AND p.prorettype = 'bytea'::regtype
    AND (NOT COALESCE('jit=off' = ANY (p.proconfig), false) OR p.prosrc NOT LIKE '%OFFSET 0  -- 0099%');
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION '0099：這些圖磚函式沒有關 JIT 或沒有加 OFFSET 0：%', missing;
  END IF;
END $$;
