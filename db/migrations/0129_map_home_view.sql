-- 0129 地圖的起始位置改成系統參數（開發期程第 20 項第 5 點；使用者 2026-12-01：用後台系統參數、預設臺灣全島）
--
-- 原本寫死在前端（臺中車站一帶、縮放 15，試作範圍）：公開版給別人部署、之後一站涵蓋全世界（決策紀錄第 1 條 2026-12-01 補充），
-- 起始位置要能由管理者在後台「系統參數」改。網址帶著畫面（#map=…）時照舊用網址的。
--
-- 1. 系統參數 view.home_lon、view.home_lat、view.home_zoom：上下限照全世界訂（經度 ±180、緯度 ±85：Web Mercator 的範圍）。
-- 2. 改這三個不讓預先做好的圖磚全部重做（auth.trg_setting_tile_dirty 原本只排除 auth.*）：起始位置跟圖磚無關。
--    函式在 auth schema，不在部署比對的 pub、tile、core 指紋裡，這支 migration 本身也不會讓圖磚全部重做。
-- 3. api.map_home()：訪客可讀，與 /api/map-style 一起回傳（三個頁面開頁時本來就讀那一支）。
--
-- 冒煙測試第 334 項；改壞開關 home_setting_rebuilds。

SET LOCAL fgis.source = 'seed:0129';
SET LOCAL fgis.reason = '0129 地圖的起始位置改成系統參數';

-- ============================================================
-- 1. 系統參數
-- ============================================================
-- 預設：臺灣全島（含澎湖；2026-12-01 瀏覽器實測 1280×800 的畫面在 z8 剛好放得下本島）
INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('view.home_lon', 120.97, -180, 180, '度', 'system',
   '地圖起始位置的經度（網址沒帶畫面時，三個頁面一打開看到的中心；重新整理後生效）'),
  ('view.home_lat', 23.7, -85, 85, '度', 'system',
   '地圖起始位置的緯度（網址沒帶畫面時，三個頁面一打開看到的中心；重新整理後生效）'),
  ('view.home_zoom', 8, 2, 18, '級', 'system',
   '地圖起始位置的縮放級數（編輯頁小於它能編輯的最小級數時，改用編輯頁的最小級數）')
ON CONFLICT (key) DO NOTHING;

-- ============================================================
-- 2. 改起始位置不重做圖磚（0124 的版本加上 view.*）
-- ============================================================
CREATE OR REPLACE FUNCTION auth.trg_setting_tile_dirty() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp SET jit = off AS $$
DECLARE other boolean; keys text[] := '{}';
BEGIN
  -- 變動的鍵（新增、修改看新值；修改、刪除看舊值）。auth.*（申請、寄信）與 view.*（起始位置）跟圖磚無關；其他參數照舊全部重做。
  -- 條件只寫一處（冒煙測試的改壞開關要找到恰好一處）
  IF TG_OP <> 'DELETE' THEN SELECT keys || COALESCE(array_agg(n.key), '{}') INTO keys FROM n; END IF;
  IF TG_OP <> 'INSERT' THEN SELECT keys || COALESCE(array_agg(o.key), '{}') INTO keys FROM o; END IF;
  SELECT EXISTS (SELECT 1 FROM unnest(keys) k WHERE k NOT LIKE 'auth.%' AND k NOT LIKE 'view.%') INTO other;
  IF other THEN   -- 改壞開關 signup_setting_rebuilds、home_setting_rebuilds
    PERFORM tile.invalidate_all();
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION auth.trg_setting_tile_dirty() FROM PUBLIC;

-- ============================================================
-- 3. 給前端（訪客可讀）
-- ============================================================
CREATE OR REPLACE FUNCTION api.map_home() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object(
    'lon',  (SELECT value FROM core.app_setting WHERE key = 'view.home_lon'),
    'lat',  (SELECT value FROM core.app_setting WHERE key = 'view.home_lat'),
    'zoom', (SELECT value FROM core.app_setting WHERE key = 'view.home_zoom'))
$$;
REVOKE ALL ON FUNCTION api.map_home() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.map_home() TO fgis_app;
COMMENT ON FUNCTION api.map_home() IS
  '地圖的起始位置（0129）：經緯度與縮放級數，來自系統參數 view.home_*；與 /api/map-style 一起回傳';
