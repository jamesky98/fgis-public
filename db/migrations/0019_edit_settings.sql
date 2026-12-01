-- 0019 編輯的容許誤差改為系統參數（決策紀錄第 17 條補充「容許誤差與吸附」）
--
-- 使用者決定：容許誤差放參數設定。系統預設存資料庫、由管理者改（後台畫面做好前先用 SQL）；
-- 其中「吸附距離（像素）」屬於操作手感，編輯者可以在編輯頁於上下限內自己調（存在各自的瀏覽器）。
-- 編輯頁經 edit.options() 讀取；資料庫判斷「形狀有沒有改」也讀同一份，前後端不各寫一個數字。
--
-- 參數（單位寫在 unit，上下限是 CHECK，改出範圍會被擋）：
--   edit.snap_px            吸附距離：游標離點或邊幾個像素內會被吸過去（OpenLayers 預設 10）  personal
--   edit.shared_vertex_m    共端點容許距離：相鄰圖徵的端點相距多少公尺內視為同一點、一起移動     system
--   edit.geom_moved_m       形狀變動判定：移動多少公尺以內不算修改（經緯度往返的誤差）           system
--                           下限 0.5 mm：GeoJSON 經緯度 9 位小數往返約差 0.1 mm，設得比它小，原樣送回的形狀每次都算修改，
--                           版本號一直 +1，共用形狀的圖徵也跟著 +1，別人無端遇到「已被其他人修改」（不報錯）
--   edit.suggest_building_m 建議建物距離：新增地標不在任何建物裡時，建議多少公尺內最近的一棟     system
--
-- 改參數（NAS，以擁有者執行）：UPDATE core.app_setting SET value = 0.02 WHERE key = 'edit.shared_vertex_m';
-- 編輯頁重新整理後生效；資料庫的判斷立即生效。

SET LOCAL fgis.source = 'seed:0019';
SET LOCAL fgis.reason = '0019 編輯的容許誤差改為系統參數（決策紀錄第 17 條）';

CREATE TABLE IF NOT EXISTS core.app_setting (
  key         text PRIMARY KEY,
  value       numeric NOT NULL,
  min_value   numeric NOT NULL,
  max_value   numeric NOT NULL,
  unit        text NOT NULL,
  scope       text NOT NULL,
  description text NOT NULL,
  updated_at  timestamptz NOT NULL DEFAULT now(),
  updated_by  text,
  CONSTRAINT app_setting_scope CHECK (scope IN ('system', 'personal')),
  CONSTRAINT app_setting_bounds CHECK (min_value <= max_value),
  CONSTRAINT app_setting_range CHECK (value BETWEEN min_value AND max_value)
);
COMMENT ON TABLE core.app_setting IS
  '系統參數（0019）。scope=personal：這是系統預設，編輯者可在 min～max 內自己調；system：所有人共用';

-- 誰在什麼時候改的（參數會影響資料判斷，要查得到）：最後一次記在列上，每一次的前後值記進異動紀錄（照 0004 設定類的做法）
CREATE OR REPLACE FUNCTION core.trg_app_setting_touch() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW IS NOT DISTINCT FROM OLD THEN
    RETURN NEW;
  END IF;
  NEW.updated_at := now();
  NEW.updated_by := core.current_actor();
  RETURN NEW;
END
$$;
DROP TRIGGER IF EXISTS t10_touch ON core.app_setting;
CREATE TRIGGER t10_touch BEFORE INSERT OR UPDATE ON core.app_setting
  FOR EACH ROW EXECUTE FUNCTION core.trg_app_setting_touch();
DROP TRIGGER IF EXISTS t90_change_log ON core.app_setting;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.app_setting
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('key');

-- 既有的值保留（重跑或管理者改過都不覆寫），只補缺的
INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('edit.snap_px',            10,    1,   30,   'px', 'personal', '吸附距離：游標離點或邊幾個像素內會被吸過去'),
  ('edit.shared_vertex_m',    0.01,  0,   0.5,  'm',  'system',   '共端點容許距離：相鄰圖徵的端點相距多少公尺內視為同一點、一起移動'),
  ('edit.geom_moved_m',       0.001, 0.0005, 0.01, 'm', 'system', '形狀變動判定：位置或形狀移動多少公尺以內不算修改（經緯度往返的誤差約 0.1 mm，下限要大於它）'),
  ('edit.suggest_building_m', 30,    0,   200,  'm',  'system',   '建議建物距離：新增地標不在任何建物裡時，建議多少公尺內最近的一棟')
ON CONFLICT (key) DO NOTHING;

-- 取參數值；沒有這一列就報錯（不在程式裡另放一個預設值，避免兩份數字）
CREATE OR REPLACE FUNCTION core.setting_value(p_key text) RETURNS numeric
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE v numeric;
BEGIN
  SELECT s.value INTO v FROM core.app_setting s WHERE s.key = p_key;
  IF v IS NULL THEN
    RAISE EXCEPTION '缺少系統參數 %（core.app_setting，migration 0019）', p_key;
  END IF;
  RETURN v;
END
$$;

-- 位置或形狀是否真的動了：相差 edit.geom_moved_m 以內不算（取代 0017 的固定 1 mm）。
-- 由 SECURITY DEFINER 的觸發器呼叫（以擁有者身分讀參數）。
CREATE OR REPLACE FUNCTION edit.geom_moved(a geometry, b geometry) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN a IS NULL AND b IS NULL THEN false
              WHEN a IS NULL OR b IS NULL THEN true
              ELSE ST_HausdorffDistance(edit.to_3826(a), edit.to_3826(b)) > core.setting_value('edit.geom_moved_m') END
$$;

-- 編輯頁的選單＋參數。CREATE OR REPLACE 要把 SECURITY DEFINER 與 search_path 寫全（踩過的坑：漏寫就變回查詢者身分）
CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')))
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.is_active AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code <> 'merged'),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;

-- 權限：參數只有擁有者能改；後端只經 edit.options() 讀（fgis_app 有 core 的 USAGE〔0015，寫異動紀錄用〕，但沒有這張表的權限）。
-- 後台畫面做好時再另給管理者的修改路徑。
REVOKE ALL ON core.app_setting FROM PUBLIC;
REVOKE ALL ON FUNCTION core.setting_value(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.options() TO fgis_app;
