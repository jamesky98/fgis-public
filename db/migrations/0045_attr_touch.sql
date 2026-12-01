-- 0045 改分類屬性時更新圖徵的最後修改者與時間（使用者 2026-10-18 要求；決策紀錄第 20 條 2026-10-18 補充）
--
-- 0043 的 edit.patch_class_attrs 只改 feature_class.attrs，圖徵的 updated_by／updated_at 不變，編輯頁看不出誰改了屬性。
-- 改為：屬性真的有變時，以 fgis.touch_feature＝圖徵編號更新 core.feature 的 updated_at；core.trg_touch 遇到這個設定時
-- 更新最後修改者與時間，**不加版本號**——屬性有逐欄的衝突檢查；編輯頁同一次存檔先存屬性、再以編輯前的版本號存基本資料，
-- 版本號若被屬性改掉，基本資料就會被自己擋下（409）。比較過「也加版本號」（要讓前端改用新版本號再存基本資料，
-- 而且另一位只改基本資料的編輯者也會被擋）。
-- 函式本體由 tools/dev/mk_0045.py 從 0017、0043 複製後加上新的一段產生。

SET LOCAL fgis.source = 'seed:0045';
SET LOCAL fgis.reason = '0045 改屬性時更新最後修改者';

CREATE OR REPLACE FUNCTION core.trg_touch() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_TABLE_NAME = 'feature' AND COALESCE(current_setting('fgis.village_refresh', true), '') <> 'on' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.village_code := NULL;
      NEW.rep_point    := NULL;
    ELSIF NEW.village_code IS DISTINCT FROM OLD.village_code THEN
      RAISE EXCEPTION 'village_code 由系統依幾何計算，不可手動修改（圖徵 %）', NEW.id;
    ELSIF NEW.rep_point IS DISTINCT FROM OLD.rep_point THEN
      RAISE EXCEPTION 'rep_point 由系統依幾何計算，不可手動修改（圖徵 %）', NEW.id;
    END IF;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.created_at := now();
    NEW.created_by := core.current_actor();
    NEW.updated_at := NEW.created_at;
    NEW.updated_by := NEW.created_by;
    NEW.version    := 1;
  ELSE
    NEW.created_at := OLD.created_at;
    NEW.created_by := OLD.created_by;
    IF core.row_payload(to_jsonb(NEW)) IS DISTINCT FROM core.row_payload(to_jsonb(OLD))
       OR (TG_TABLE_NAME = 'feature' AND current_setting('fgis.bump_feature', true) = NEW.id::text) THEN
      NEW.updated_at := now();
      NEW.updated_by := core.current_actor();
      NEW.version    := OLD.version + 1;
    ELSIF TG_TABLE_NAME = 'feature' AND current_setting('fgis.touch_feature', true) = NEW.id::text THEN
      -- 0045：只改了分類屬性（值存在 feature_class）：更新最後修改者與時間，不動版本號
      -- （屬性有逐欄的衝突檢查；同一次存檔接著存基本資料時，版本號不能被屬性改掉，否則自己擋自己）
      NEW.updated_at := now();
      NEW.updated_by := core.current_actor();
      NEW.version    := OLD.version;
    ELSE
      -- 只有衍生欄位變動：不算使用者修改，不動版本號，避免編輯者被誤判並發衝突
      NEW.updated_at := OLD.updated_at;
      NEW.updated_by := OLD.updated_by;
      NEW.version    := OLD.version;
    END IF;
  END IF;
  RETURN NEW;
END
$$;


CREATE OR REPLACE FUNCTION edit.patch_class_attrs(p_id bigint, p_type text, p_patch jsonb, p_expected jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE cur jsonb; prev jsonb; k text; nm text;
BEGIN
  PERFORM edit.require_actor();
  IF p_patch IS NULL OR jsonb_typeof(p_patch) <> 'object' OR p_patch = '{}' THEN
    RAISE EXCEPTION '沒有要改的屬性' USING ERRCODE = 'check_violation';
  END IF;
  IF p_expected IS NOT NULL AND jsonb_typeof(p_expected) <> 'object' THEN
    RAISE EXCEPTION 'p_expected 要是物件' USING ERRCODE = 'check_violation';
  END IF;
  SELECT attrs INTO cur FROM core.feature_class WHERE feature_id = p_id AND type_code = p_type FOR NO KEY UPDATE;
  prev := cur;
  IF NOT FOUND THEN
    RAISE EXCEPTION '圖徵 % 沒有分類「%」', p_id, p_type USING ERRCODE = 'no_data_found';
  END IF;
  FOR k IN SELECT jsonb_object_keys(p_patch) LOOP
    IF NULLIF(cur -> k, 'null') IS DISTINCT FROM NULLIF(COALESCE(p_expected, '{}') -> k, 'null') THEN
      SELECT name_zh INTO nm FROM core.type_attr_def WHERE id::text = k;
      -- P0001 且訊息含「已被其他人修改」：後端轉成 409 並原樣轉出訊息（toEditError），編輯者看得到是哪一個欄位
      RAISE EXCEPTION '「%」已被其他人修改，請重新載入後再改', COALESCE(nm, k);
    END IF;
  END LOOP;
  UPDATE core.feature_class SET attrs = attrs || p_patch WHERE feature_id = p_id AND type_code = p_type RETURNING attrs INTO cur;
  -- 0045：真的改了才記最後修改者與時間（使用者 2026-10-18）；版本號不動（core.trg_touch 的 fgis.touch_feature）
  IF cur IS DISTINCT FROM prev THEN
    PERFORM set_config('fgis.touch_feature', p_id::text, true);
    UPDATE core.feature SET updated_at = now() WHERE id = p_id;
    PERFORM set_config('fgis.touch_feature', '', true);
  END IF;
  RETURN cur;
END $$;

