-- 0108 介面的語言檔存在資料庫、帳號記住語言（開發期程第 9 項 L1；決策紀錄第 40 條「修改」，使用者 2026-11-23 第二次）
--
-- 使用者：「語言檔……存進資料庫比較好，編輯者還是使用 YAML 檔，所以後台需要一個可以上傳 YAML 語言檔的地方」、
-- 「語言切換的紀錄，我覺得還是紀錄在帳號中，至於訪客則依瀏覽器的語言決定」。
-- 1. core.ui_language：一種語言一列（代碼、英文名稱、當地文字名稱、內容、上傳的檔名與時間）。
--    內容 messages 是 {索引: {text: 譯文, en: 英文對照}}（en 只是給譯者看的，畫面只用 text）；格式由 core.ui_messages_ok 檢查。
--    YAML 的解析、與程式用到的索引比對（檢核）在前端與後端（索引目錄隨前端部署），這裡只擋格式。
-- 2. 繁體中文（zh-TW，缺譯文的退路）、英文（en，英文對照的來源）不能刪除，可以上傳覆蓋；初始內容由後端依索引目錄建立（admin.ui_language_seed，已經有就不動）。
-- 3. auth.app_user.locale：登入者選的語言（NULL＝依瀏覽器）。不連到 core.ui_language：語言被刪掉時帳號的設定照舊，前端退回瀏覽器的語言。
-- 冒煙測試第 280～282 項；改壞開關 ui_messages_unchecked、ui_language_delete_base、ui_language_seed_overwrite。

SET LOCAL fgis.source = 'seed:0108';
SET LOCAL fgis.reason = '0108 介面的語言檔存資料庫、帳號記住語言（決策紀錄第 40 條）';

-- ============================================================
-- 1. 語言表
-- ============================================================
CREATE OR REPLACE FUNCTION core.ui_locale_ok(p text) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog AS $$
  -- BCP 47 的常用寫法：語言（2～3 個小寫字母）＋文字（4 個字母，首字大寫，可省）＋地區（2 個大寫字母或 3 個數字，可省）。例：zh-TW、en、ja、zh-Hant-TW
  SELECT p ~ '^[a-z]{2,3}(-[A-Z][a-z]{3})?(-([A-Z]{2}|[0-9]{3}))?$'
$$;

-- 內容的格式：物件；索引是「英文字母開頭、以點分段」（如 browse.title、layers.loadImage）；每個值是 {text, en?}，都是字串、最長 2,000 字；最多 20,000 個索引
CREATE OR REPLACE FUNCTION core.ui_messages_ok(p jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog AS $$
DECLARE k text; v jsonb; n integer := 0;
BEGIN
  IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RETURN false; END IF;
  FOR k, v IN SELECT * FROM jsonb_each(p) LOOP
    n := n + 1;
    IF n > 20000 OR k !~ '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$' OR length(k) > 120 THEN RETURN false; END IF;
    IF jsonb_typeof(v) IS DISTINCT FROM 'object' OR jsonb_typeof(v -> 'text') IS DISTINCT FROM 'string' OR length(v ->> 'text') > 2000 THEN RETURN false; END IF;
    IF v ? 'en' AND (jsonb_typeof(v -> 'en') IS DISTINCT FROM 'string' OR length(v ->> 'en') > 2000) THEN RETURN false; END IF;
    IF EXISTS (SELECT 1 FROM jsonb_object_keys(v) x WHERE x NOT IN ('text', 'en')) THEN RETURN false; END IF;
  END LOOP;
  RETURN true;
END $$;

CREATE TABLE IF NOT EXISTS core.ui_language (
  code        text PRIMARY KEY CONSTRAINT ui_language_code_format CHECK (core.ui_locale_ok(code)),
  name_en     text NOT NULL CONSTRAINT ui_language_name_en CHECK (length(btrim(name_en)) BETWEEN 1 AND 60),
  name_native text NOT NULL CONSTRAINT ui_language_name_native CHECK (length(btrim(name_native)) BETWEEN 1 AND 60),
  messages    jsonb NOT NULL DEFAULT '{}' CONSTRAINT ui_language_messages_ok CHECK (core.ui_messages_ok(messages)),
  file_name   text CONSTRAINT ui_language_file_name CHECK (file_name IS NULL OR length(file_name) BETWEEN 1 AND 200),
  uploaded_at timestamptz,
  uploaded_by text,
  version     integer NOT NULL DEFAULT 1,
  updated_at  timestamptz NOT NULL DEFAULT now(),
  updated_by  text
);
COMMENT ON TABLE core.ui_language IS '介面的語言檔（0108；決策紀錄第 40 條）：messages＝{索引: {text, en}}。後台「語言」分頁上傳 YAML；zh-TW、en 不能刪';

DROP TRIGGER IF EXISTS t10_touch ON core.ui_language;
CREATE TRIGGER t10_touch BEFORE INSERT OR UPDATE ON core.ui_language
  FOR EACH ROW EXECUTE FUNCTION core.trg_touch_style();
DROP TRIGGER IF EXISTS t90_change_log ON core.ui_language;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.ui_language
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('code');

-- 繁體中文、英文不能刪（直接改 SQL 也一樣）
CREATE OR REPLACE FUNCTION core.trg_ui_language_keep_base() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF OLD.code IN ('zh-TW', 'en') THEN
    RAISE EXCEPTION '「%」不能刪除：繁體中文是缺譯文時的退路、英文是給譯者的英文對照；要改內容請上傳新的語言檔', OLD.name_native
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN OLD;
END $$;
DROP TRIGGER IF EXISTS t20_keep_base ON core.ui_language;
CREATE TRIGGER t20_keep_base BEFORE DELETE ON core.ui_language
  FOR EACH ROW EXECUTE FUNCTION core.trg_ui_language_keep_base();

-- ============================================================
-- 2. 帳號記住語言
-- ============================================================
ALTER TABLE auth.app_user ADD COLUMN IF NOT EXISTS locale text;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'auth.app_user'::regclass AND conname = 'app_user_locale_format') THEN
    ALTER TABLE auth.app_user ADD CONSTRAINT app_user_locale_format CHECK (locale IS NULL OR core.ui_locale_ok(locale));
  END IF;
END $$;
COMMENT ON COLUMN auth.app_user.locale IS '介面語言（0108；NULL＝依瀏覽器）。不連到 core.ui_language：語言被刪掉時前端退回瀏覽器的語言';

-- ============================================================
-- 3. 前端讀（公開）
-- ============================================================
CREATE OR REPLACE FUNCTION api.ui_languages() RETURNS TABLE (code text, name_en text, name_native text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  -- 繁體中文、英文在前，其他依代碼
  SELECT l.code, l.name_en, l.name_native FROM core.ui_language l
  ORDER BY CASE l.code WHEN 'zh-TW' THEN 0 WHEN 'en' THEN 1 ELSE 2 END, l.code
$$;

-- 一種語言的譯文 {索引: text}（en 對照不送）與版本標記；沒有這個語言時沒有列
CREATE OR REPLACE FUNCTION api.ui_messages(p_code text) RETURNS TABLE (messages jsonb, etag text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE((SELECT jsonb_object_agg(e.key, e.value ->> 'text') FROM jsonb_each(l.messages) e WHERE e.value ->> 'text' <> ''), '{}'::jsonb),
         md5(l.code || ':' || l.version)
  FROM core.ui_language l WHERE l.code = p_code
$$;

-- ============================================================
-- 4. 後台
-- ============================================================
CREATE OR REPLACE FUNCTION admin.ui_languages()
RETURNS TABLE (code text, name_en text, name_native text, messages jsonb, file_name text, uploaded_at timestamptz, uploaded_by text,
               version integer, updated_at timestamptz, updated_by text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT l.code, l.name_en, l.name_native, l.messages, l.file_name, l.uploaded_at, l.uploaded_by, l.version, l.updated_at, l.updated_by
  FROM core.ui_language l
  ORDER BY CASE l.code WHEN 'zh-TW' THEN 0 WHEN 'en' THEN 1 ELSE 2 END, l.code
$$;

CREATE OR REPLACE FUNCTION admin._check_ui_language(p_code text, p_name_en text, p_name_native text) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF p_code IS NULL OR NOT core.ui_locale_ok(p_code) THEN
    RAISE EXCEPTION '語言代碼的寫法：語言 2～3 個小寫字母，可以接「-地區」（2 個大寫字母），例如 ja、ko、vi、zh-TW' USING ERRCODE = 'check_violation';
  END IF;
  IF p_name_en IS NULL OR length(btrim(p_name_en)) NOT BETWEEN 1 AND 60 OR p_name_native IS NULL OR length(btrim(p_name_native)) NOT BETWEEN 1 AND 60 THEN
    RAISE EXCEPTION '英文語言名稱、當地文字的語言名稱都要填（1～60 字）' USING ERRCODE = 'check_violation';
  END IF;
END $$;

-- 新增一種語言（內容先空著，接著上傳）
CREATE OR REPLACE FUNCTION admin.ui_language_add(p_code text, p_name_en text, p_name_native text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM admin._check_ui_language(p_code, p_name_en, p_name_native);
  IF EXISTS (SELECT 1 FROM core.ui_language WHERE code = p_code) THEN
    RAISE EXCEPTION '已經有「%」這個語言', p_code USING ERRCODE = 'unique_violation';
  END IF;
  INSERT INTO core.ui_language (code, name_en, name_native) VALUES (p_code, btrim(p_name_en), btrim(p_name_native));
END $$;

-- 改語言名稱（比對版本號）
CREATE OR REPLACE FUNCTION admin.ui_language_rename(p_code text, p_name_en text, p_name_native text, p_version integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE v integer;
BEGIN
  PERFORM admin._check_ui_language(p_code, p_name_en, p_name_native);
  SELECT version INTO v FROM core.ui_language WHERE code = p_code FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION '沒有這個語言：%', p_code USING ERRCODE = 'no_data_found'; END IF;
  IF v IS DISTINCT FROM p_version THEN
    RAISE EXCEPTION '這個語言已被其他人修改（目前版本 %，你看到的是版本 %），請重新整理' , v, p_version USING ERRCODE = 'serialization_failure';
  END IF;
  UPDATE core.ui_language SET name_en = btrim(p_name_en), name_native = btrim(p_name_native) WHERE code = p_code;
END $$;

-- 上傳：整份取代內容（比對版本號；檢核由後端做完、問題照樣存）
CREATE OR REPLACE FUNCTION admin.ui_language_upload(p_code text, p_file_name text, p_messages jsonb, p_version integer) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE v integer;
BEGIN
  SELECT version INTO v FROM core.ui_language WHERE code = p_code FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION '沒有這個語言：%（請先新增）', p_code USING ERRCODE = 'no_data_found'; END IF;
  IF v IS DISTINCT FROM p_version THEN
    RAISE EXCEPTION '這個語言已被其他人修改（目前版本 %，你看到的是版本 %），請重新整理', v, p_version USING ERRCODE = 'serialization_failure';
  END IF;
  IF NOT COALESCE(core.ui_messages_ok(p_messages), false) THEN
    RAISE EXCEPTION '語言檔的內容格式不正確：要是「索引: {text: 譯文, en: 英文對照}」，索引以點分段（如 browse.title），每個譯文最長 2,000 字' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.ui_language SET messages = p_messages, file_name = left(p_file_name, 200), uploaded_at = now(), uploaded_by = core.current_actor()
  WHERE code = p_code;
  RETURN v + 1;
END $$;

CREATE OR REPLACE FUNCTION admin.ui_language_delete(p_code text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  DELETE FROM core.ui_language WHERE code = p_code;   -- 繁體中文、英文由 t20_keep_base 擋下並說明
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個語言：%', p_code USING ERRCODE = 'no_data_found';
  END IF;
END $$;

-- 初始內容（後端啟動時依索引目錄呼叫）：已經有這個語言就不動，回傳有沒有建立
CREATE OR REPLACE FUNCTION admin.ui_language_seed(p_code text, p_name_en text, p_name_native text, p_messages jsonb) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE n integer;
BEGIN
  PERFORM admin._check_ui_language(p_code, p_name_en, p_name_native);
  INSERT INTO core.ui_language (code, name_en, name_native, messages, file_name, uploaded_at, uploaded_by)
  VALUES (p_code, btrim(p_name_en), btrim(p_name_native), p_messages, 'catalog.json', now(), core.current_actor())
  ON CONFLICT (code) DO NOTHING;   -- 改壞開關 ui_language_seed_overwrite
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n > 0;
END $$;

-- ============================================================
-- 5. 權限（新增的函式逐一收回 PUBLIC）
-- ============================================================
REVOKE ALL ON TABLE core.ui_language FROM PUBLIC;
REVOKE ALL ON FUNCTION core.ui_locale_ok(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.ui_messages_ok(jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.trg_ui_language_keep_base() FROM PUBLIC;
REVOKE ALL ON FUNCTION api.ui_languages() FROM PUBLIC;
REVOKE ALL ON FUNCTION api.ui_messages(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.ui_languages() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin._check_ui_language(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.ui_language_add(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.ui_language_rename(text, text, text, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.ui_language_upload(text, text, jsonb, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.ui_language_delete(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.ui_language_seed(text, text, text, jsonb) FROM PUBLIC;
-- 後端（fgis_app）直接改 auth.app_user.locale：CHECK 裡的函式以寫入者的身分執行，要給執行權
GRANT EXECUTE ON FUNCTION core.ui_locale_ok(text) TO fgis_app;
GRANT EXECUTE ON FUNCTION api.ui_languages(), api.ui_messages(text) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.ui_languages(), admin.ui_language_add(text, text, text), admin.ui_language_rename(text, text, text, integer),
  admin.ui_language_upload(text, text, jsonb, integer), admin.ui_language_delete(text), admin.ui_language_seed(text, text, text, jsonb) TO fgis_app;
