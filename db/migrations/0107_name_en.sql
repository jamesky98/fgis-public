-- 0107 英文名稱欄位 core.feature.name_en（開發期程第 9 項 L1；決策紀錄第 40 條，2026-11-23 使用者定案）
--
-- 使用者：「地圖中的地標名稱，提供 2 個欄位：主要名稱欄位就是當地使用語言的名稱（目前地圖中範圍是臺灣則是繁體中文），
-- 另一個輔助名稱使用的是英文（做為世界共通語言，在沒有主要名稱時提供顯示）」。
-- 1. core.feature 加 name_en（一筆一個英文名稱；空白不存）。
-- 2. 原本放在「其他名稱」的英文名（core.feature_name 的 name_type＝en，0003 起）搬過來：每筆取一個（有效的、最早的），
--    搬過來的那幾列刪掉（異動紀錄留著）；其餘還有效的改成別名、已失效的改成歷史名稱（lang＝en，仍搜得到），之後不能再存 en。
--    OSM 的 name:en（匯入時只留在 attrs.osm，import_pilot.py 的 KEEP_OSM_KEYS）：還沒有英文名稱的補上。attrs.osm 照舊（原始資料）。
-- 3. 圖磚多帶英文名稱：有 label 的多 label_en（出現條件同 label）；面與新增圖層的形狀多 name_en（點選清單用）。
--    前端依介面語言選畫哪一個（英文介面 label_en、沒有用 label；其他語言反過來，決策紀錄第 40 條「已定」第 4 點）。
--    圖磚函式以 martin_ro 執行、只讀得到 pub：英文名稱經 pub.feature_name_en 取（以 id 逐筆查，只查出現在這張圖磚的）。
--    同一張圖磚帶兩種名稱，不分語言各做一份；改了圖磚函式，部署時預先做好的圖磚全部重做（deploy.sh 比對定義的指紋）。
--    pub 的 view（GeoServer）這一期不加英文名稱：查詢面板的英文名稱另議（L2 之後）。
-- 4. 搜尋：英文名稱也比對（原本由其他名稱的 en 比對，搬過來後改比對 name_en；match 照舊是 en）。
-- 5. 通用編輯：edit.feature 多 name_en（新增、修改時可寫）；截斷、拆開時新的一筆複製英文名稱（edit.clone_feature）。
-- 冒煙測試第 276～279 項；改壞開關 name_en_tile_building、name_en_tile_landmark、search_no_name_en、name_en_edit_ignored、name_en_clone_lost。
--
-- 本體複製自：圖磚 tile.tile_building、tile.tile_landmark_point（0101）、tile.tile_transport_line／area、tile.tile_water_line／area、
-- tile.tile_extra（0099，0100 起在 tile）、api.search_features（0104）、edit.feature 與 edit.trg_feature（0082）、edit.clone_feature（0059），
-- 只改註明 0107 的地方（tools 產生，每處替換都檢查恰好一次）。CREATE OR REPLACE（保留權限、註解）。

SET LOCAL fgis.source = 'seed:0107';
SET LOCAL fgis.reason = '0107 英文名稱欄位（決策紀錄第 40 條）';

-- ============================================================
-- 1. 欄位
-- ============================================================
ALTER TABLE core.feature ADD COLUMN IF NOT EXISTS name_en text;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'core.feature'::regclass AND conname = 'feature_name_en_check') THEN
    ALTER TABLE core.feature ADD CONSTRAINT feature_name_en_check CHECK (name_en IS NULL OR (name_en = btrim(name_en) AND name_en <> ''));
  END IF;
END $$;
COMMENT ON COLUMN core.feature.name_en IS '英文名稱（輔助名稱；主要名稱 name 是當地語言）。英文介面的地圖標英文名稱，沒有時標主要名稱（0107，決策紀錄第 40 條）';

-- ============================================================
-- 2. 搬資料
-- ============================================================
DO $$
DECLARE n_moved int; n_dup int; n_alias int; n_osm int; t0 timestamptz := clock_timestamp();
BEGIN
  -- 其他名稱的 en：每筆取一個（還有效的、最早的）
  WITH pick AS (
    SELECT DISTINCT ON (n.feature_id) n.feature_id, btrim(n.name) AS name
    FROM core.feature_name n
    WHERE n.name_type = 'en' AND n.valid_to IS NULL AND btrim(n.name) <> ''
    ORDER BY n.feature_id, n.id)
  UPDATE core.feature f SET name_en = p.name FROM pick p WHERE f.id = p.feature_id AND f.name_en IS NULL;
  GET DIAGNOSTICS n_moved = ROW_COUNT;
  -- 搬過去的（含同名重複的）刪掉
  DELETE FROM core.feature_name n USING core.feature f
  WHERE n.name_type = 'en' AND n.valid_to IS NULL AND f.id = n.feature_id AND btrim(n.name) = f.name_en;
  GET DIAGNOSTICS n_dup = ROW_COUNT;
  -- 剩下的：還有效的改成別名、已失效的改成歷史名稱（都記 lang＝en，搜尋照樣找得到）
  UPDATE core.feature_name SET name_type = CASE WHEN valid_to IS NULL THEN 'alias' ELSE 'historical' END, lang = COALESCE(lang, 'en')
  WHERE name_type = 'en';
  GET DIAGNOSTICS n_alias = ROW_COUNT;
  -- OSM 的 name:en（attrs.osm）：還沒有英文名稱的補上
  UPDATE core.feature f SET name_en = btrim(f.attrs #>> '{osm,name:en}')
  WHERE f.name_en IS NULL AND btrim(COALESCE(f.attrs #>> '{osm,name:en}', '')) <> '';
  GET DIAGNOSTICS n_osm = ROW_COUNT;
  RAISE NOTICE '0107：其他名稱的 en 搬過來 % 筆（刪掉 % 列、改成別名或歷史名稱 % 列）；OSM 的 name:en 補上 % 筆（%）',
    n_moved, n_dup, n_alias, n_osm, clock_timestamp() - t0;
END $$;

-- 之後「其他名稱」不再存 en（英文名稱只有 name_en 一個地方）
DO $$
DECLARE c text;
BEGIN
  SELECT conname INTO c FROM pg_constraint
  WHERE conrelid = 'core.feature_name'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) LIKE '%name_type%';
  IF c IS NOT NULL THEN
    EXECUTE format('ALTER TABLE core.feature_name DROP CONSTRAINT %I', c);
  END IF;
  ALTER TABLE core.feature_name ADD CONSTRAINT feature_name_name_type_check CHECK (name_type IN ('short', 'alias', 'historical', 'brand'));
END $$;

-- ============================================================
-- 3. 圖磚
-- ============================================================
-- 圖磚函式（martin_ro）讀英文名稱用：只有 id 與英文名稱，沒有幾何（Martin 只發布函式，GeoServer 沒有這個圖層）
CREATE OR REPLACE VIEW pub.feature_name_en AS
SELECT f.id, f.name_en FROM core.feature f WHERE f.name_en IS NOT NULL;
COMMENT ON VIEW pub.feature_name_en IS '圖徵的英文名稱（圖磚函式的 label_en、name_en 用；0107）';
GRANT SELECT ON pub.feature_name_en TO martin_ro;

CREATE OR REPLACE FUNCTION tile.tile_building(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE mvt bytea;
BEGIN
  -- 0101：查詢本文照舊，只包成 PL/pgSQL（計畫在連線裡快取，不必每次重新規劃）
  -- 0107：多帶英文名稱 label_en（出現條件同 label；前端依介面語言選一個畫，決策紀錄第 40 條）
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'building'))
  SELECT ST_AsMVT(t, 'building', 4096, 'geom', 'id') INTO mvt FROM (
    -- 0079：每個建物面以空間索引篩，再依建物（與它的分類、樣式）合成一個圖磚圖徵
    SELECT b.id, b.type_code, b.house_type, b.structure, b.floors_above, b.z_order, b.style_key,
           CASE WHEN NOT b.has_landmark_point AND z >= COALESCE(b.label_min_zoom, 0)
                THEN CASE WHEN b.label_field = 'short' THEN COALESCE(b.short_name, b.name) ELSE b.name END
           END AS label,
           CASE WHEN NOT b.has_landmark_point AND z >= COALESCE(b.label_min_zoom, 0)
                THEN (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = b.id)
           END AS label_en,   -- 0107；改壞開關 name_en_tile_building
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
  -- 0107：多帶英文名稱 label_en（出現條件同 label）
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
           CASE WHEN z >= COALESCE(c.label_min_zoom, 0)
                THEN (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id)
           END AS label_en,   -- 0107；改壞開關 name_en_tile_landmark
           ST_AsMVTGeom(ST_Transform(c.geom, 3857), c.env, 4096, 64, true) AS geom
    FROM cand c
    WHERE z BETWEEN c.min_zoom AND c.max_zoom
    ORDER BY c.sort_key, c.id
    OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
  ) t
  WHERE t.geom IS NOT NULL;
  RETURN mvt;
END $f$;

CREATE OR REPLACE FUNCTION tile.tile_transport_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  -- 0107：多帶英文名稱 label_en（出現條件同 label）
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
             CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                  THEN (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id)
             END AS label_en,   -- 0107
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
             CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                  THEN (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id)
             END AS label_en,   -- 0107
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

CREATE OR REPLACE FUNCTION tile.tile_water_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  -- 0107：多帶英文名稱 label_en（出現條件同 label）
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
             CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                  THEN (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id)
             END AS label_en,   -- 0107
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
             CASE WHEN z >= COALESCE(c.label_min_zoom, 99)
                  THEN (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id)
             END AS label_en,   -- 0107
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

CREATE OR REPLACE FUNCTION tile.tile_transport_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  -- 0107：多帶英文名稱 name_en（點選清單、重疊清單用；面不標字）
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
             (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id) AS name_en,   -- 0107：點選清單用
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
             (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id) AS name_en,   -- 0107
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

CREATE OR REPLACE FUNCTION tile.tile_water_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE env geometry; q geometry; mvt bytea;
BEGIN
  -- 0107：多帶英文名稱 name_en（點選清單、重疊清單用；面不標字）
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
             (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id) AS name_en,   -- 0107：點選清單用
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
             (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id) AS name_en,   -- 0107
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

CREATE OR REPLACE FUNCTION tile.tile_extra(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE env geometry; q geometry; part bytea; mvt bytea := ''::bytea; l text;
BEGIN
  -- 0107：多帶英文名稱 label_en、name_en；只有英文名稱的面也送名稱點（label 是 NULL，前端改畫英文名稱）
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
      SELECT c.id, c.geom_id, c.type_code, c.style_key, c.z_order, c.sort_key, c.label, c.label_en, c.label_only, c.name, c.name_en, c.geom
      FROM (
        -- 形狀：線、點的名稱跟著形狀（線沿線排）；面的名稱另外送點（下一段）
        SELECT s.id, s.geom_id, s.type_code, s.style_key, s.z_order, s.sort_key,
               CASE WHEN s.role <> 'surface' AND z >= COALESCE(s.label_min_zoom, 99)
                    THEN CASE WHEN s.label_field = 'short' THEN COALESCE(s.short_name, s.name) ELSE s.name END END AS label,
               CASE WHEN s.role <> 'surface' AND z >= COALESCE(s.label_min_zoom, 99)
                    THEN (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = s.id) END AS label_en,   -- 0107
               false AS label_only,
               s.name AS name,   -- 0073：點選清單的名稱（面不帶 label）；改壞開關 extra_shape_no_name
               (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = s.id) AS name_en,   -- 0107
               CASE s.role WHEN 'surface' THEN 0 WHEN 'centerline' THEN 1 ELSE 2 END AS ord,
               ST_AsMVTGeom(ST_Transform(s.geom, 3857), env, 4096, 64, true) AS geom
        FROM pub.extra_feature s
        WHERE s.layer = l AND s.geom && q AND z BETWEEN s.min_zoom AND s.max_zoom
        UNION ALL
        -- 面的名稱：一個點，名稱級到最大級之間都送（名稱級早於形狀級時，形狀還沒出現就先標名稱；決策紀錄第 33 條）
        SELECT s.id, s.geom_id, s.type_code, s.style_key, s.z_order, s.sort_key,
               CASE WHEN s.label_field = 'short' THEN COALESCE(s.short_name, s.name) ELSE s.name END,
               (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = s.id),
               true, NULL::text, NULL::text, 3,
               ST_AsMVTGeom(ST_Transform(ST_PointOnSurface(s.geom), 3857), env, 4096, 64, true)
        FROM pub.extra_feature s
        WHERE s.layer = l AND s.role = 'surface' AND s.geom && q
          AND (s.name IS NOT NULL OR EXISTS (SELECT 1 FROM pub.feature_name_en e WHERE e.id = s.id))   -- 0107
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

-- ============================================================
-- 4. 搜尋
-- ============================================================
CREATE OR REPLACE FUNCTION api.search_features(
  q        text,
  near_lon double precision DEFAULT NULL,
  near_lat double precision DEFAULT NULL,
  lim      integer DEFAULT 10
) RETURNS TABLE (
  kind           text,      -- landmark（GeoServer 圖層 landmark_point）、building、transport、water；0070 起多一個 group（沒有幾何的圖徵）；
                             -- 0072 起多一個 extra（後台新增的圖層，GeoServer 圖層 extra_feature）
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
  layer          text,      -- landmark_point、building、transport_line、water_line、water_area；0089 起多 transport_area（路口）
  query_id       bigint,
  geom_id        bigint,    -- 主鍵 (id, geom_id) 的圖層才有
  min_lon        double precision,
  min_lat        double precision,
  max_lon        double precision,
  max_lat        double precision
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp SET jit = off SET random_page_cost = 1.1 AS $$
#variable_conflict use_column
BEGIN
  -- 0107：多比對英文名稱（下方 hit 的第三段）。
  -- 0104：查詢本文照舊，只包成 PL/pgSQL（計畫在連線裡快取）。回傳欄位與 RETURNS TABLE 同名（kind、id、name…），
  --       查詢裡的同名欄位一律指欄位（#variable_conflict use_column）；參數 q、near_lon、near_lat、lim 沒有同名欄位
  RETURN QUERY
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
    -- 0107：英文名稱（core.feature.name_en；原本是其他名稱的 en，搬過來了）。級數同其他名稱、match 照舊是 en；改壞開關 search_no_name_en
    SELECT f.id,
           CASE WHEN core.search_norm(f.name_en) = p.nq THEN 3
                WHEN core.search_norm(f.name_en) LIKE p.pat || '%' THEN 4 ELSE 6 END,
           f.name_en, 'en'::text
    FROM core.feature f, p
    WHERE f.name_en IS NOT NULL AND core.search_norm(f.name_en) LIKE '%' || p.pat || '%'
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
  -- 0103：分類比對到的很多時（「地標」比對到最上層分類＝全部 12,303 筆），逐筆查 pub.landmark_point 要 1 秒以上（2026-11-20 NAS：整個函式 1.38～1.46 s）。
  --       超過 3,000 筆就把 pub.landmark_point 整個算一次（約 0.18 s）放進以 id 為鍵的對照表，每個候選查表；少的照舊逐筆查
  --       （「醫院」23 筆逐筆 88 ms；改成一次對起來反而 845 ms，所以不能一律批次）。改壞開關 search_big_class_featured
  big AS (SELECT count(*) > 3000 AS is_big FROM best WHERE match = 'class'),
  lpmap AS MATERIALIZED (
    SELECT jsonb_object_agg(lp.id::text, jsonb_build_array(lp.type_code, lp.min_zoom, lp.label_min_zoom, lp.is_featured, lp.sort_key)) AS m
    FROM pub.landmark_point lp
    WHERE (SELECT bg.is_big FROM big bg)
  ),
  ranked AS (
    SELECT k.kind, b.fid, vf.name, b.matched_name, b.match, k.type_code, k.min_zoom, k.label_min_zoom,
           COALESCE(vf.rep_point, k.rep_point) AS rep_point, vf.village_code, k.layer, k.query_id, k.geom_id, k.geom AS shape,
           -- 第 5～7 級（包含、別名包含、分類相符）併成一組、組內依距離（0022）；沒有 near 時距離都是 NULL，等於照舊依級數
           -- 0089：同一級裡只有面的交通（路口）排在後面：路口名稱含路名（「惠中路／青海路二段口」），搜路名時不擠到道路前面
           row_number() OVER (ORDER BY CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END,
                                       k.demote,   -- 改壞開關 search_junction_first
                                       CASE WHEN p.near IS NOT NULL THEN COALESCE(vf.rep_point, k.rep_point) <-> p.near END NULLS LAST,
                                       b.tier, k.is_featured DESC, k.sort_key NULLS LAST, length(vf.name), b.fid) AS ord
    FROM best b
    CROSS JOIN p
    CROSS JOIN big bg        -- 0103
    CROSS JOIN lpmap lm      -- 0103：一列（不是很多筆時 m 是 NULL）
    JOIN core.v_visible_feature vf ON vf.id = b.fid
    -- 種類與顯示設定一律取自 pub 的 view（地圖上有什麼，搜尋就只回什麼）；同時在兩者時算地標（地標性建物）。
    -- 分類比對到的只回地標
    CROSS JOIN LATERAL (
      SELECT x.kind, x.type_code, x.min_zoom, x.label_min_zoom, x.is_featured, x.sort_key, x.layer, x.query_id, x.geom_id, x.geom, x.rep_point,
             x.ord = 8 AS demote   -- 0089：只有面的交通（路口）
      FROM (
        -- 0103：分類比對、很多筆：查一次算好的對照表（欄位同下一支；pub.landmark_point 的 id 是唯一的，與逐筆查的 LIMIT 1 相同）
        SELECT 1 AS ord, 'landmark'::text AS kind, jj.j ->> 0 AS type_code, (jj.j ->> 1)::smallint AS min_zoom, (jj.j ->> 2)::smallint AS label_min_zoom,
               (jj.j ->> 3)::boolean AS is_featured, (jj.j ->> 4)::smallint AS sort_key,
               'landmark_point'::text AS layer, b.fid AS query_id, NULL::bigint AS geom_id, NULL::geometry AS geom, NULL::geometry AS rep_point
        FROM (SELECT lm.m -> b.fid::text AS j) jj
        WHERE bg.is_big AND b.match = 'class' AND jj.j IS NOT NULL
        UNION ALL
        SELECT 1, 'landmark'::text, lp.type_code, lp.min_zoom, lp.label_min_zoom, lp.is_featured, lp.sort_key,
               'landmark_point'::text, lp.id, NULL::bigint, NULL::geometry, NULL::geometry
        FROM pub.landmark_point lp WHERE lp.id = b.fid AND NOT (bg.is_big AND b.match = 'class')   -- 0103：很多筆的分類比對改查上面的表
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
        UNION ALL
        -- 0072：後台新增的圖層（界線、控制點、管線…；決策紀錄第 33 條）。先依候選圖徵的主要分類擋（同 0042），分類比對不回（同交通、水系）。
        --       出現級取形狀與名稱較早的那一個（界線先出現名稱）
        SELECT 6, 'extra', ex.type_code, LEAST(ex.min_zoom, COALESCE(ex.label_min_zoom, ex.min_zoom)), ex.label_min_zoom, false, ex.sort_key,
               'extra_feature', ex.id, ex.geom_id, ex.geom, NULL::geometry
        FROM pub.extra_feature ex
        WHERE EXISTS (SELECT 1 FROM core.map_layer_main mm WHERE mm.main_code = split_part(vf.primary_type, '.', 1))
          AND ex.id = b.fid AND b.match <> 'class'   -- 改壞開關 search_no_extra
        UNION ALL
        -- 0070：沒有幾何的圖徵（使用者 2026-11-01：兩頁都找得到）。成員＝使用中的 Group 子圖徵、地圖上看得到的；成員有形狀才回。
        --       外接範圍＝成員的形狀合起來、代表點＝它的中心；沒有圖層（查詢用 api.feature_members）。分類比對不回（同交通、水系）
        SELECT 7, 'group', vf.primary_type, NULL::smallint, NULL::smallint, false, NULL::smallint,
               NULL::text, b.fid, NULL::bigint, m.geom, ST_Centroid(ST_Envelope(m.geom))
        FROM (SELECT ST_Collect(g.geom) AS geom
              FROM core.feature f0
              JOIN core.feature_relation r ON r.to_feature = f0.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
              JOIN core.v_visible_feature cv ON cv.id = r.from_feature AND NOT pub.type_hidden(cv.primary_type)
              JOIN core.feature_geom fg ON fg.feature_id = cv.id AND fg.role IN ('anchor', 'site', 'footprint', 'surface', 'centerline')
              JOIN core.geom g ON g.id = fg.geom_id
              WHERE f0.id = b.fid AND f0.no_geom) m
        WHERE m.geom IS NOT NULL AND b.match <> 'class' AND NOT pub.type_hidden(vf.primary_type)
        UNION ALL
        -- 0089：只有面的交通（路口，0087；使用者 2026-11-13「搜尋找不到路口」）：有中心線的照舊取中心線（ord 3），沒有才用面
        SELECT 8, 'transport', ta.type_code, ta.min_zoom, NULL::smallint, false, NULL::smallint,
               'transport_area', ta.id, ta.geom_id, ta.geom, NULL::geometry
        FROM pub.transport_area ta WHERE split_part(vf.primary_type, '.', 1) = 'TRN' AND ta.id = b.fid AND b.match <> 'class'   -- 改壞開關 search_no_junction
      ) x
      ORDER BY x.ord, x.geom_id LIMIT 1
    ) k
    WHERE COALESCE(vf.rep_point, k.rep_point) IS NOT NULL
    ORDER BY ord
    LIMIT least(greatest(COALESCE(lim, 10), 1), 50)
  )
  -- 坐標轉換、外接範圍、村里名稱只對取出的這幾筆做。線、面跨好幾個區時列出經過的區（0041），村里不列
  SELECT r.kind::text, r.fid::bigint, r.name::text, r.matched_name::text, r.match::text, r.type_code::text, t.name_zh::text,
         COALESCE(tw.towns, v.town_name)::text, (CASE WHEN tw.towns IS NULL THEN v.village_name END)::text,
         ST_X(ll.g)::double precision, ST_Y(ll.g)::double precision, r.min_zoom::smallint, r.label_min_zoom::smallint,
         r.layer::text, r.query_id::bigint, r.geom_id::bigint,
         ST_XMin(bx.e)::double precision, ST_YMin(bx.e)::double precision, ST_XMax(bx.e)::double precision, ST_YMax(bx.e)::double precision
  FROM ranked r
  CROSS JOIN LATERAL (SELECT ST_Transform(r.rep_point, 4326) AS g) ll
  LEFT JOIN LATERAL (SELECT ST_Transform(ST_Envelope(r.shape), 4326) AS e WHERE r.shape IS NOT NULL) bx ON true
  LEFT JOIN LATERAL (
    SELECT string_agg(z.town_name, '、' ORDER BY z.town_name) AS towns
    FROM (SELECT DISTINCT vt.town_name FROM ref.village vt
          CROSS JOIN LATERAL ST_Dump(r.shape) d   -- 0085：逐塊判斷（沒有幾何的圖徵是成員形狀的集合，重疊的面一起判斷會拋拓撲錯誤）
          WHERE r.shape IS NOT NULL AND vt.geom && d.geom AND ST_Relate(vt.geom, d.geom, 'T********')) z   -- 0073：相接不算；改壞開關 towns_touch
    -- 0070：沒有幾何的圖徵沒有村里代碼（使用者選留空），只在一個區時也列成員所在的區
    HAVING count(*) > 1 OR (r.kind = 'group' AND count(*) > 0)
  ) tw ON true
  LEFT JOIN core.feature_type t ON t.code = r.type_code
  LEFT JOIN ref.village v ON v.village_code = r.village_code
  ORDER BY r.ord;
END
$$;

-- ============================================================
-- 5. 通用編輯
-- ============================================================
-- edit.feature（0082 的本體）最後加英文名稱
CREATE OR REPLACE VIEW edit.feature AS
SELECT
  f.id,
  f.name,
  sn.short_name,
  pc.type_code,
  sc.extra_types,
  split_part(pc.type_code, '.', 1)                AS main_code,
  f.status,
  f.no_geom,
  f.exist_from,
  f.exist_from_prec,
  f.exist_to,
  f.exist_to_prec,
  f.shape_zoom,                                    -- 換成面的級別（手動；NULL＝依寬度自動算，0052）
  edit.generic_ready(split_part(pc.type_code, '.', 1), f.no_geom) AS generic,   -- 這一筆可以用通用編輯寫入嗎（只讀）
  ns.n_shapes,                                     -- 形狀幾個（只讀）
  mb.n_members,                                    -- 使用中的 Group 子圖徵幾筆（只讀）
  f.version,
  NULL::integer  AS base_version,                  -- 修改時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  NULL::text     AS new_role,                      -- 新增時的第一個形狀（只寫）
  NULL::geometry AS new_geom,
  edit.end_status(split_part(pc.type_code, '.', 1)) AS end_status,   -- 0075；改壞開關 feature_end_status_fixed
  -- 0077：依寬度算的換成面級別、面寬（只讀；沒有中心線或沒有面時 NULL）
  sz.auto_zoom                                     AS shape_zoom_auto,
  round(sz.width_m::numeric, 1)::double precision  AS shape_width_m,
  -- 0082：坐落於哪一棟建物（圖徵 id；新增、修改時可寫，NULL＝沒有）與確認狀態（auto／pending＝自動配對待確認；只讀）
  li.to_feature                                    AS located_in,
  li.review_status                                 AS located_review,
  f.name_en                                        -- 0107：英文名稱（新增、修改時可寫；空白＝沒有）
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
LEFT JOIN LATERAL (
  SELECT string_agg(c.type_code, ',' ORDER BY c.type_code) AS extra_types
  FROM core.feature_class c WHERE c.feature_id = f.id AND NOT c.is_primary
) sc ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = f.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN LATERAL (SELECT count(*)::int AS n_shapes FROM core.feature_geom g WHERE g.feature_id = f.id) ns ON true
LEFT JOIN LATERAL (
  SELECT count(*)::int AS n_members
  FROM core.feature_relation r JOIN core.v_visible_feature m ON m.id = r.from_feature
  WHERE r.to_feature = f.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
) mb ON true
LEFT JOIN core.v_shape_zoom sz ON sz.feature_id = f.id
LEFT JOIN LATERAL (   -- 同 edit.landmark（0058）：有效、沒有被否決的第一筆
  SELECT r.to_feature, r.review_status FROM core.feature_relation r
  WHERE r.from_feature = f.id AND r.rel_type = 'located_in' AND r.valid_to IS NULL AND r.review_status <> 'rejected'
  ORDER BY r.id LIMIT 1
) li ON true
WHERE f.status <> 'merged';
COMMENT ON VIEW edit.feature IS '通用編輯：每筆圖徵一列（0074）。located_in 是坐落於（0082）；name_en 是英文名稱（0107）';

-- edit.feature 的觸發器（0082 的本體，加英文名稱；註明 0107 的地方）
CREATE OR REPLACE FUNCTION edit.trg_feature() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  fid     bigint;
  v0      integer;
  changed boolean := false;
  nm      text;
  tc      text;
  mc      text;
  et      date;
  etp     char(1);
  st      text;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    tc := NULLIF(btrim(NEW.type_code), '');
    IF tc IS NULL THEN
      RAISE EXCEPTION '請選擇主分類';
    END IF;
    mc := split_part(tc, '.', 1);
    IF NOT edit.generic_ready(mc, COALESCE(NEW.no_geom, false)) THEN
      RAISE EXCEPTION '「%」還沒改走通用編輯，請用原本的新增（決策紀錄第 34 條）', COALESCE((SELECT name_zh FROM core.feature_type WHERE code = mc), mc);
    END IF;
    IF COALESCE(NEW.no_geom, false) THEN
      -- 0078：沒有幾何的圖徵（原 edit.create_bare，0070）：名稱必填（地圖上看不到，靠名稱找）、不能是建物、不帶形狀
      IF NULLIF(btrim(NEW.name), '') IS NULL THEN   -- 改壞開關 bare_new_name_empty_ok
        RAISE EXCEPTION '請填名稱：沒有幾何的圖徵在地圖上看不到，靠名稱找';
      END IF;
      IF tc = 'STR.BLD' OR tc LIKE 'STR.BLD.%' THEN
        RAISE EXCEPTION '建物一定要有建物面，不能新增沒有幾何的建物';
      END IF;
      IF NEW.new_geom IS NOT NULL OR NEW.new_role IS NOT NULL THEN
        RAISE EXCEPTION '沒有幾何的圖徵不能帶形狀';
      END IF;
    ELSIF NEW.new_geom IS NULL OR NEW.new_role IS NULL THEN
      RAISE EXCEPTION '請在地圖上畫出形狀';
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN COALESCE(NEW.exist_to, core.today_tw()) ELSE NEW.exist_to END;
    INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec, no_geom, name_en)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            NEW.exist_from, CASE WHEN NEW.exist_from IS NOT NULL THEN COALESCE(NEW.exist_from_prec, 'D') END,
            et,             CASE WHEN et IS NOT NULL THEN COALESCE(NEW.exist_to_prec, 'D') END,
            COALESCE(NEW.no_geom, false),
            NULLIF(btrim(NEW.name_en), ''))   -- 0107
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    PERFORM edit.set_classes_main(fid, mc, COALESCE((SELECT name_zh FROM core.feature_type WHERE code = mc), mc), tc, NEW.extra_types);
    PERFORM edit.set_short_name(fid, NULL, NEW.short_name);
    IF NOT COALESCE(NEW.no_geom, false) THEN
      PERFORM edit.add_shape(fid, NEW.new_role, NEW.new_geom);
    END IF;
    -- 0082：新增時一起建立坐落於（使用者 2026-11-09）；新增成歇業等結束的狀態時照舊結束
    IF NEW.located_in IS NOT NULL THEN
      PERFORM edit.set_located_in(fid, NEW.located_in);
      IF edit.is_terminal(COALESCE(NEW.status, 'active')) THEN
        PERFORM edit.end_located_in(fid, et);
      END IF;
    END IF;
    NEW.id := fid;
    NEW.version := (SELECT version FROM core.feature WHERE id = fid);
    RETURN NEW;
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  PERFORM edit.require_generic(fid);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改成這個主要分類結束時的狀態（地標歇業、其他已消失）；已不顯示的不能再刪
    st := edit.end_status(OLD.main_code);
    PERFORM edit.check_status(st, OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    PERFORM edit.check_no_active_parts(fid);
    PERFORM edit.check_no_occupants(fid);
    et := core.today_tw();
    UPDATE core.feature SET status = st, exist_to = COALESCE(exist_to, et),
                            exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
    WHERE id = fid;
    PERFORM edit.end_located_in(fid, et);
    RETURN OLD;
  END IF;

  -- UPDATE
  PERFORM edit.check_version(fid, NEW.base_version);
  IF NEW.id IS DISTINCT FROM OLD.id THEN
    RAISE EXCEPTION 'id 不可修改';
  END IF;
  IF NEW.no_geom IS DISTINCT FROM OLD.no_geom THEN
    RAISE EXCEPTION '有沒有幾何不能在這裡改';
  END IF;
  IF NEW.new_geom IS NOT NULL THEN
    RAISE EXCEPTION '要加形狀請新增到 edit.shape';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM edit.check_status(NEW.status, OLD.status);
    IF edit.is_visible(OLD.status) AND NOT edit.is_visible(NEW.status) THEN
      PERFORM edit.check_no_active_parts(fid);
      PERFORM edit.check_no_occupants(fid);
    END IF;
  END IF;
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  IF OLD.no_geom AND nm IS NULL THEN   -- 0078（原 edit.trg_bare，0071）；改壞開關 bare_name_empty_ok
    RAISE EXCEPTION '請填名稱：沒有幾何的圖徵在地圖上看不到，靠名稱找';
  END IF;
  et := NEW.exist_to;
  etp := CASE WHEN NEW.exist_to IS NULL THEN NULL
              ELSE COALESCE(NEW.exist_to_prec, CASE WHEN NEW.exist_to IS NOT DISTINCT FROM OLD.exist_to THEN OLD.exist_to_prec END, 'D') END;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    et := COALESCE(et, core.today_tw());
    etp := COALESCE(etp, 'D');
  ELSIF NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN
    et := NULL;
    etp := NULL;
  END IF;
  UPDATE core.feature
  SET name = nm,
      status = NEW.status,
      exist_from = NEW.exist_from,
      exist_from_prec = CASE WHEN NEW.exist_from IS NULL THEN NULL
                             ELSE COALESCE(NEW.exist_from_prec, CASE WHEN NEW.exist_from IS NOT DISTINCT FROM OLD.exist_from THEN OLD.exist_from_prec END, 'D') END,
      exist_to = et,
      exist_to_prec = etp,
      -- 0107：英文名稱（沒有改就不動；空白＝清掉）。改壞開關 name_en_edit_ignored
      name_en = CASE WHEN NEW.name_en IS DISTINCT FROM OLD.name_en THEN NULLIF(btrim(NEW.name_en), '') ELSE OLD.name_en END
  WHERE id = fid;
  changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;
  -- 0082：坐落於換一棟或解除（先於下面的結束：同一次存檔又改成歇業時，新的那筆也一起結束）
  IF NEW.located_in IS DISTINCT FROM OLD.located_in THEN
    changed := edit.set_located_in(fid, NEW.located_in) OR changed;   -- 改壞開關 located_in_ignored
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    PERFORM edit.end_located_in(fid, et);
  END IF;
  tc := NULLIF(btrim(NEW.type_code), '');
  IF tc IS DISTINCT FROM OLD.type_code
     OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN
    IF OLD.no_geom THEN
      -- 0078（使用者 2026-11-04，同 0071）：沒有幾何的可以換到別的主要分類（沒有形狀，不會和圖層衝突）；建物除外
      IF tc = 'STR.BLD' OR tc LIKE 'STR.BLD.%' THEN   -- 改壞開關 bare_building_ok
        RAISE EXCEPTION '建物一定要有建物面，沒有幾何的圖徵不能把主分類改成建物';
      END IF;
      PERFORM edit.set_classes_main(fid, split_part(COALESCE(tc, ''), '.', 1), '圖徵', tc, NEW.extra_types);
    ELSE
      -- 主分類只能在自己的主要分類內改（使用者決定第 5 點）：要換主要分類就另建一筆、再標為重複
      IF split_part(COALESCE(tc, ''), '.', 1) IS DISTINCT FROM OLD.main_code THEN   -- 改壞開關 main_change_ok
        RAISE EXCEPTION '主分類只能在「%」底下改：要換到別的主要分類，請另建一筆再把這筆標為重複',
          COALESCE((SELECT name_zh FROM core.feature_type WHERE code = OLD.main_code), OLD.main_code);
      END IF;
      PERFORM edit.set_classes_main(fid, OLD.main_code, COALESCE((SELECT name_zh FROM core.feature_type WHERE code = OLD.main_code), OLD.main_code),
                                    tc, NEW.extra_types);
    END IF;
    changed := true;
  END IF;
  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
  -- 換成面的級別（0052；同水系）
  IF NEW.shape_zoom IS DISTINCT FROM OLD.shape_zoom THEN
    IF NEW.shape_zoom IS NOT NULL AND NEW.shape_zoom NOT BETWEEN 10 AND 22 THEN
      RAISE EXCEPTION '換成面的級別要在 z10～z22 之間（空白＝依寬度自動算）';
    END IF;
    UPDATE core.feature SET shape_zoom = NEW.shape_zoom WHERE id = fid;
    changed := true;
  END IF;
  -- 0082：儲存即確認自動配對的坐落於（同 edit.trg_landmark，使用者決定）
  changed := edit.confirm_link(fid) OR changed;   -- 改壞開關 save_no_confirm
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

CREATE OR REPLACE FUNCTION edit.clone_feature(p_id bigint) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE nid bigint;
BEGIN
  -- 0107：英文名稱也複製（同名稱）
  INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec, attrs, display_rank, shape_zoom, name_en)
  SELECT name, status, exist_from, exist_from_prec, exist_to, exist_to_prec, attrs, display_rank, shape_zoom, name_en
  FROM core.feature WHERE id = p_id
  RETURNING id INTO nid;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary, attrs)
  SELECT nid, type_code, is_primary, attrs FROM core.feature_class WHERE feature_id = p_id;
  INSERT INTO core.feature_name (feature_id, name, name_type, lang, valid_from, valid_to)
  SELECT nid, name, name_type, lang, valid_from, valid_to FROM core.feature_name WHERE feature_id = p_id ORDER BY id;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status, evidence)
  SELECT nid, to_feature, rel_type, valid_from, review_status, evidence
  FROM core.feature_relation WHERE from_feature = p_id AND rel_type = 'grouped_in' AND valid_to IS NULL;
  RETURN nid;
END
$$;

-- ============================================================
-- 6. 檢查
-- ============================================================
DO $$
DECLARE bad text;
BEGIN
  -- 圖磚的計算函式都是 PL/pgSQL、都關 JIT（0101 的檢查）
  SELECT string_agg(p.proname, '、') INTO bad
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN pg_language l ON l.oid = p.prolang
  WHERE n.nspname = 'tile' AND p.proname LIKE 'tile\_%' AND p.prorettype = 'bytea'::regtype
    AND (l.lanname <> 'plpgsql' OR NOT COALESCE('jit=off' = ANY (p.proconfig), false));
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0107：這些圖磚函式不是 PL/pgSQL 或沒有關 JIT：%', bad;
  END IF;
  -- 帶名稱的圖磚都帶英文名稱
  SELECT string_agg(p.proname, '、') INTO bad
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'tile' AND p.proname = ANY (ARRAY['tile_building', 'tile_landmark_point', 'tile_transport_line', 'tile_transport_area',
                                                       'tile_water_line', 'tile_water_area', 'tile_extra'])
    AND p.prosrc NOT LIKE '%pub.feature_name_en%';
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0107：這些圖磚函式沒有帶英文名稱：%', bad;
  END IF;
  IF EXISTS (SELECT 1 FROM core.feature_name WHERE name_type = 'en') THEN
    RAISE EXCEPTION '0107：其他名稱還有 en';
  END IF;
END $$;
