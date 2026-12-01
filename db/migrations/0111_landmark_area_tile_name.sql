-- 0111 地標範圍與區塊的圖磚帶名稱（使用者 2026-11-23）
--
-- 使用者：瀏覽頁點「忠孝國小」的範圍區塊，重疊清單顯示「（沒有名稱）」，但屬性的名稱是「忠孝國小」；所有範圍區塊都這樣。
-- 原因：tile.tile_landmark_area 只帶 id、分類、角色（名稱由地標點標在地圖上），重疊清單（前端 overlap.ts 的 featureName）讀圖磚的
-- name、name_en，這一層兩個都沒有。交通面、水系面 0090 補了 name、0107 補了 name_en，這一層漏了。
-- 做法同交通面、水系面：多帶 name 與 name_en（點選清單用）；不帶 label，地圖上不會多標字（樣式只畫 label）。
-- 圖磚內容改了：部署時預先做好的圖磚會全部重做一次（deploy.sh 比對圖磚函式的指紋）。
-- 冒煙測試第 290 項；改壞開關 landmark_area_tile_no_name。

SET LOCAL fgis.source = 'seed:0111';
SET LOCAL fgis.reason = '0111 地標範圍與區塊的圖磚帶名稱（重疊清單用）';

CREATE OR REPLACE FUNCTION tile.tile_landmark_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE mvt bytea;
BEGIN
  -- 0101：查詢本文照舊，只包成 PL/pgSQL（計畫在連線裡快取，不必每次重新規劃）
  -- 0111：多帶名稱 name、英文名稱 name_en（點選清單、重疊清單用；面不標字）
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_area'))
  SELECT ST_AsMVT(t, 'landmark_area', 4096, 'geom') INTO mvt FROM (
    SELECT a.id, a.geom_id, a.type_code, a.role, a.z_order, a.style_key,
           a.name AS name,   -- 0111；改壞開關 landmark_area_tile_no_name
           (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = a.id) AS name_en,   -- 0111
           ST_AsMVTGeom(ST_Transform(a.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.landmark_area a, bb
    WHERE bb.q IS NOT NULL AND a.geom && bb.q AND z BETWEEN a.min_zoom AND a.max_zoom
    ORDER BY a.z_order, a.id
    OFFSET 0  -- 0099：外層的 geom IS NOT NULL 不往內推（否則範圍內每個幾何都先轉換裁切）
  ) t
  WHERE t.geom IS NOT NULL;
  RETURN mvt;
END $f$;
