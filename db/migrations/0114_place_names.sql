-- 0114 行政區名稱（瀏覽頁的查詢面板；使用者 2026-11-25「點選圖徵後出現的資訊框中，目前顯示的是縣市或鄉鎮代碼，請改成顯示縣市及鄉鎮名稱」）
--
-- 查詢面板的屬性來自 GeoServer 的 pub view，只有 county_code（5 碼）、town_code（8 碼）、village_code（11 碼），
-- 前端沒有代碼對名稱的表（0109 的 api.i18n_names 只在英文介面載入，而且只有英文、沒有縣市）。
-- api.place_names()：有圖徵的鄉鎮市區（同 api.filter_options 的條件）所屬的縣市、鄉鎮市區、村里的中文名稱，代碼 → 名稱。
-- 公開資料（行政區名稱），訪客也可以讀；前端載入一次（數百筆）。英文介面另用 0109 的英文名稱（縣市沒有英文名稱，照中文）。
-- 冒煙測試第 295 項；改壞開關 place_names_no_village。

SET LOCAL fgis.source = 'seed:0114';
SET LOCAL fgis.reason = '0114 行政區名稱（查詢面板顯示名稱，不顯示代碼）';

CREATE OR REPLACE FUNCTION api.place_names() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH v AS (
    SELECT v.village_code, v.county_name, v.town_name, v.village_name
    FROM ref.village v
    WHERE left(v.village_code, 8) IN (SELECT DISTINCT left(f.village_code, 8) FROM core.feature f WHERE f.village_code IS NOT NULL)
  )
  SELECT jsonb_build_object(
    'counties', (SELECT COALESCE(jsonb_object_agg(c.code, c.name), '{}')
                 FROM (SELECT left(v.village_code, 5) AS code, min(v.county_name) AS name FROM v GROUP BY 1) c),
    'towns', (SELECT COALESCE(jsonb_object_agg(t.code, t.name), '{}')
              FROM (SELECT left(v.village_code, 8) AS code, min(v.town_name) AS name FROM v GROUP BY 1) t),
    -- 未編定村里沒有名稱（0003）：不列，查詢面板照代碼
    'villages', (SELECT COALESCE(jsonb_object_agg(v.village_code, v.village_name), '{}') FROM v WHERE v.village_name IS NOT NULL))   -- 改壞開關 place_names_no_village
$$;
REVOKE ALL ON FUNCTION api.place_names() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.place_names() TO fgis_app;
