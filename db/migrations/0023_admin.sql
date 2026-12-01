-- 0023 後台第 1 階段：帳號的保護規則、系統參數與精選地標的管理函式（決策紀錄第 19 條）
--
-- 後端（fgis_app）在 /api/admin/ 檢查呼叫者是管理者，再呼叫這裡的函式。
-- 系統參數與精選地標：後端不給表的寫入權（冒煙測試第 122 項），只能經由以擁有者身分執行的函式，函式自己檢查範圍與對象。
-- 帳號：後端本來就能新增、修改帳號（0015，建帳號、改密碼要用）；保護規則寫成觸發器，命令列工具也繞不過。
-- 異動紀錄照常由各表的觸發器寫，操作者取 fgis.user（後端每個請求以登入者設定）。

SET LOCAL fgis.source = 'seed:0023';
SET LOCAL fgis.reason = '0023 後台：帳號保護、系統參數與精選地標的管理函式（決策紀錄第 19 條）';

CREATE SCHEMA IF NOT EXISTS admin;
REVOKE ALL ON SCHEMA admin FROM PUBLIC;
GRANT USAGE ON SCHEMA admin TO fgis_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA admin REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- ============================================================
-- 1. 帳號的保護規則（使用中的管理者被降級或停用時檢查）
--    - 不能降級、停用自己（fgis.user 是登入者的帳號）
--    - 至少要留一個使用中的管理者。先鎖住其他使用中的管理者再數：兩個管理者同時互相停用，一個會等另一個
--    以呼叫者身分執行（不需要額外權限：fgis_app 對 app_user 有 UPDATE，FOR UPDATE 用得到）
-- ============================================================
CREATE OR REPLACE FUNCTION auth.trg_admin_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE others integer;
BEGIN
  IF OLD.role = 'admin' AND OLD.status = 'active' AND (NEW.role <> 'admin' OR NEW.status <> 'active') THEN
    IF current_setting('fgis.user', true) = OLD.username THEN
      RAISE EXCEPTION '不能停用或降級自己的帳號' USING ERRCODE = 'check_violation';
    END IF;
    SELECT count(*) INTO others
    FROM (SELECT 1 FROM auth.app_user u
          WHERE u.role = 'admin' AND u.status = 'active' AND u.id <> OLD.id
          FOR UPDATE) s;
    IF others = 0 THEN
      RAISE EXCEPTION '至少要留一個使用中的管理者' USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION auth.trg_admin_guard() FROM PUBLIC;

DROP TRIGGER IF EXISTS t05_admin_guard ON auth.app_user;
CREATE TRIGGER t05_admin_guard BEFORE UPDATE ON auth.app_user
  FOR EACH ROW EXECUTE FUNCTION auth.trg_admin_guard();

-- ============================================================
-- 2. 系統參數（0019 core.app_setting）：列出、改值（只改 value；上下限、說明只能由 migration 改）
-- ============================================================
CREATE OR REPLACE FUNCTION admin.settings()
RETURNS TABLE (key text, value numeric, min_value numeric, max_value numeric, unit text, scope text,
               description text, updated_at timestamptz, updated_by text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT s.key, s.value, s.min_value, s.max_value, s.unit, s.scope, s.description, s.updated_at, s.updated_by
  FROM core.app_setting s ORDER BY s.key
$$;

CREATE OR REPLACE FUNCTION admin.set_setting(p_key text, p_value numeric) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE s core.app_setting;
BEGIN
  SELECT * INTO s FROM core.app_setting WHERE key = p_key FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個參數：%', p_key USING ERRCODE = 'no_data_found';
  END IF;
  IF p_value IS NULL OR p_value < s.min_value OR p_value > s.max_value THEN
    RAISE EXCEPTION '超出範圍：要在 % ～ %（%）之間', s.min_value, s.max_value, s.unit
      USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.app_setting SET value = p_value WHERE key = p_key;
END $$;

-- ============================================================
-- 3. 精選地標（0009 core.featured_landmark）：列出、新增或修改、移除
--    只能精選地圖上看得到的地標（pub.landmark_point 裡有的）；出現級、名稱級至少要提前一項（表的 CHECK）
--    改了會影響圖磚：core.featured_landmark 已有 t99_tiles_notify（0018），提交後後端清 Martin 快取
-- ============================================================
CREATE OR REPLACE FUNCTION admin.featured()
RETURNS TABLE (feature_id bigint, name text, type_code text, type_name text, status text,
               min_zoom smallint, label_min_zoom smallint, reason text, lon double precision, lat double precision)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT fl.feature_id, f.name, fc.type_code, t.name_zh, f.status,
         fl.min_zoom, fl.label_min_zoom, fl.reason,
         ST_X(ST_Transform(f.rep_point, 4326)), ST_Y(ST_Transform(f.rep_point, 4326))
  FROM core.featured_landmark fl
  JOIN core.feature f ON f.id = fl.feature_id
  LEFT JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
  LEFT JOIN core.feature_type t ON t.code = fc.type_code
  ORDER BY COALESCE(fl.min_zoom, fl.label_min_zoom), f.name
$$;

CREATE OR REPLACE FUNCTION admin.set_featured(p_id bigint, p_min_zoom smallint, p_label_min_zoom smallint, p_reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pub.landmark_point lp WHERE lp.id = p_id) THEN
    RAISE EXCEPTION '只能精選地圖上看得到的地標（#% 不是、或已歇業）', p_id USING ERRCODE = 'check_violation';
  END IF;
  IF p_min_zoom IS NULL AND p_label_min_zoom IS NULL THEN
    RAISE EXCEPTION '出現級與名稱級至少要提前一項' USING ERRCODE = 'check_violation';
  END IF;
  IF p_reason IS NULL OR btrim(p_reason) = '' THEN
    RAISE EXCEPTION '請填精選的理由' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO core.featured_landmark (feature_id, min_zoom, label_min_zoom, reason)
  VALUES (p_id, p_min_zoom, p_label_min_zoom, btrim(p_reason))
  ON CONFLICT (feature_id) DO UPDATE
    SET min_zoom = EXCLUDED.min_zoom, label_min_zoom = EXCLUDED.label_min_zoom, reason = EXCLUDED.reason;
END $$;

CREATE OR REPLACE FUNCTION admin.remove_featured(p_id bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  DELETE FROM core.featured_landmark WHERE feature_id = p_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION '#% 不在精選清單上', p_id USING ERRCODE = 'no_data_found';
  END IF;
END $$;

-- ============================================================
-- 4. 權限：只給後端；PUBLIC 逐一收回（schema 的預設權限收不回 PUBLIC，踩過的坑第四節）
-- ============================================================
REVOKE ALL ON FUNCTION admin.settings() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.set_setting(text, numeric) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.featured() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.set_featured(bigint, smallint, smallint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.remove_featured(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.settings() TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.set_setting(text, numeric) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.featured() TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.set_featured(bigint, smallint, smallint, text) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.remove_featured(bigint) TO fgis_app;
