-- 0021 收緊 M4：後端（fgis_app）不再能直接寫異動紀錄（決策紀錄第 15 條「已知風險，第 2 階段再收緊」）
--
-- 原本：異動紀錄的觸發器以呼叫者身分執行，所以 fgis_app 要有 core.change_log 的 INSERT（帳號的異動要記得進去）。
-- 後端被入侵時，就能直接 INSERT 偽造任何表的異動紀錄（不能改、不能刪既有的）。
-- 改為：兩個寫異動紀錄的觸發器函式改成 SECURITY DEFINER（以擁有者身分寫入），收回 fgis_app 的 INSERT；
-- 異動紀錄只能經由真的資料變動產生。
--
-- 為什麼 0015 時沒有直接這樣做：觸發器裡有兩處依賴「呼叫者是誰」，改成擁有者身分後 current_user 就變成擁有者：
--   1. 沒有設 fgis.user 時，「誰改的」退回 current_user（core.current_actor）——會全部記成擁有者。
--   2. fgis.change_log=keys（只記主鍵，首次大量匯入用）只限擁有者——判斷 current_user 會永遠成立，誰都能關掉內容記錄。
-- 這裡改用「呼叫者」：session 有 SET ROLE 時取那個角色，否則取登入角色（session_user）。
-- SECURITY DEFINER 不會改 role 設定值，所以在函式裡看到的是外面的 SET ROLE（冒煙測試以 SET LOCAL ROLE fgis_app 模擬後端）。
--
-- 另外：收回 PUBLIC 對「以擁有者身分執行的觸發器函式」的 EXECUTE（擁有者與 superuser 仍可執行）。
-- 建立觸發器需要函式的 EXECUTE 權限，收回後別人無法把它們掛到自己的暫存表上、用假資料觸發來偽造紀錄或越權寫入；
-- 既有的觸發器照常執行（觸發時不檢查 EXECUTE）。範圍不只這兩個：edit.trg_landmark、edit.trg_building、
-- core.trg_feature_integrity 也是 SECURITY DEFINER 的觸發器函式，而 0015～0017 以
-- ALTER DEFAULT PRIVILEGES IN SCHEMA … REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC 想收回的預設權限其實沒有作用
-- （PostgreSQL 文件：以 schema 為單位的預設權限只能「加」，收不回全域預設；審查 L2，冒煙測試第 125 項實測）。
--
-- 其他（審查 0021）：
-- - fgis_app 對 core 的 USAGE 仍要保留：auth.trg_touch_user（查詢者身分）會呼叫 core.current_actor()。
-- - 這兩個函式的擁有者是 superuser（POSTGRES_USER），search_path 含 public：public 不可開放 CREATE，否則可藉同名函式提權。
-- - 「操作者」有兩套取法：core.current_actor() 退回 current_user（updated_by 等）、這裡退回 core.caller_role()（changed_by）。
--   在 SECURITY DEFINER 巢狀呼叫又沒設 fgis.user 時兩者會不同；edit 路徑一律要求 fgis.user（require_actor），目前不會發生。

SET LOCAL fgis.source = 'seed:0021';
SET LOCAL fgis.reason = '0021 收緊 M4：異動紀錄的觸發器改以擁有者身分寫入、收回 fgis_app 的 INSERT';

-- 呼叫者：SET ROLE 的角色，沒有就用登入角色（SECURITY DEFINER 函式裡也是外面的那個）
-- 不加 SET 子句：只用 pg_catalog 的函式（一定最先找），不加才能被內嵌（每列異動都會呼叫，大量匯入時有差）
CREATE OR REPLACE FUNCTION core.caller_role() RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(NULLIF(current_setting('role'), 'none'), session_user::text)
$$;

CREATE OR REPLACE FUNCTION core.trg_change_log() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  mode   text  := COALESCE(NULLIF(current_setting('fgis.change_log', true), ''), 'full');
  caller text  := core.caller_role();
  o      jsonb := CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END;
  n      jsonb := CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END;
  r      jsonb := COALESCE(n, o);
  key    jsonb := '{}';
  c      text;
BEGIN
  IF mode NOT IN ('full', 'keys') THEN
    RAISE EXCEPTION 'fgis.change_log 只能是 full 或 keys（收到 %）；異動紀錄不可關閉', mode;
  END IF;
  -- 以呼叫者判斷（不是 current_user：這個函式以擁有者身分執行，current_user 永遠是擁有者）
  IF mode = 'keys' AND NOT COALESCE((SELECT rolsuper FROM pg_roles WHERE rolname = caller), false) THEN
    RAISE EXCEPTION 'fgis.change_log=keys 只限資料庫擁有者在首次大量匯入時使用';
  END IF;
  -- 只有系統欄位或衍生欄位變動時不記
  IF TG_OP = 'UPDATE' AND core.row_payload(o) IS NOT DISTINCT FROM core.row_payload(n) THEN
    RETURN NULL;
  END IF;
  FOREACH c IN ARRAY TG_ARGV LOOP
    key := key || jsonb_build_object(c, r -> c);
  END LOOP;
  INSERT INTO core.change_log (table_name, row_key, op, old_row, new_row, changed_by, source, reason)
  VALUES (TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, key, left(TG_OP, 1),
          CASE WHEN mode = 'full' THEN o END,
          CASE WHEN mode = 'full' THEN n END,
          COALESCE(NULLIF(current_setting('fgis.user', true), ''), caller),
          core.current_src(), NULLIF(current_setting('fgis.reason', true), ''));
  RETURN NULL;
END
$$;

-- 改密碼：記「誰、何時、哪個帳號」，不記雜湊（0015）；同樣改以擁有者身分寫入
CREATE OR REPLACE FUNCTION auth.trg_password_log() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  INSERT INTO core.change_log (table_name, row_key, op, old_row, new_row, changed_by, source, reason)
  VALUES ('auth.password_credential', jsonb_build_object('user_id', NEW.user_id), left(TG_OP, 1),
          CASE WHEN TG_OP = 'UPDATE' THEN jsonb_build_object('changed_at', OLD.changed_at) END,
          jsonb_build_object('changed_at', NEW.changed_at),
          COALESCE(NULLIF(current_setting('fgis.user', true), ''), core.caller_role()),
          core.current_src(), NULLIF(current_setting('fgis.reason', true), ''));
  RETURN NULL;
END
$$;

REVOKE INSERT ON core.change_log FROM fgis_app;

-- 以擁有者身分執行的觸發器函式，一律收回 PUBLIC 的 EXECUTE（見檔頭；之後新增的也要收，冒煙測試第 125 項會檢查）
DO $$
DECLARE f regprocedure;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE p.prosecdef AND p.prorettype = 'trigger'::regtype AND n.nspname IN ('core', 'auth', 'edit', 'pub', 'api', 'ref')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
  END LOOP;
END $$;
