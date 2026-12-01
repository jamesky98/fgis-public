-- 0090 交通面、水系面的圖磚帶名稱（name）：點選、重疊清單才看得到是哪一筆（使用者 2026-11-13「先修道路面名稱」）
--
-- 症狀（T1、T2b 部署後對外網址實測）：瀏覽頁點道路面、路口面，重疊清單寫「（沒有名稱）」；屬性面板（GeoServer）有名稱。
-- 原因：pub.tile_transport_area、pub.tile_water_area 只輸出 id、geom_id、分類、樣式；名稱只在中心線的圖磚（label，沿線標）。
-- 做法：兩個面的圖磚多一欄 name（不叫 label：地圖樣式只用 label 畫字，面照舊不標名稱，決策紀錄第 20 條 2026-10-16 補充）。
--       pub view 本來就有 name（GeoServer 照舊），一致性驗收 tools/check/martin_geoserver.py 兩個面加比對 name。
--       圖磚變大一點（每筆多一個字串；同名的面共用一個值）。
--
-- 本體複製自：pub.tile_transport_area、pub.tile_water_area（0040），只改註明 0090 的地方。CREATE OR REPLACE 保留權限與說明（Martin 讀的 JSON）。
-- 改壞開關（冒煙測試檔頭）：transport_area_tile_no_name、water_area_tile_no_name（第 247 項；只驗 z15 起那一支，z14 以下那一支同樣加了 name）。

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
             c.name,   -- 0090
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.transport_area l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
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
             c.name,   -- 0090
             ST_AsMVTGeom(ST_Transform(c.geom, 3857), env, 4096, 64, true) AS geom
      FROM (SELECT w.* FROM (SELECT l.* FROM pub.water_area l WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0) w
            WHERE w.geom && q) c
      ORDER BY c.z_order, c.id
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
    ) t
    WHERE t.geom IS NOT NULL;
  END IF;
  RETURN mvt;
END $f$;
