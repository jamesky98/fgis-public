-- 0141 使用 Google 帳號登入：補強 0015 預留的 auth.external_identity（決策紀錄第 50 條，使用者 2026-12-26 決定）
--
-- 1. 一個外部帳號（provider＋subject，0015 已有唯一限制）只對應一個使用者；一個使用者同一種登入方式只綁一個。
--    之後要加其他登入方式，放寬 provider 的 CHECK 就可以。
-- 2. 登入只用 provider＋subject 找帳號，不用 email（email 會換人用；相同不代表是同一個人）。找不到就不能登入，不建帳號。
-- 3. 後端（fgis_app）不能直接讀寫這張表，只能經函式。目前密碼、ID token 由後端先驗過。
-- 4. 異動紀錄只記誰、何時、哪一種登入方式，不記 subject 與 email（解除之後不留個資）。
-- 5. 忘記密碼、管理者重設密碼時一併解除：帳號被盜後重設密碼，對方綁上的外部帳號也不能再登入。自己正常改密碼則保留。
-- 6. 綁定、解除寄信通知本人（mail_log 的種類加兩個）。
--
-- 冒煙測試第 364～367 項；改壞開關 identity_other_user、identity_disabled_ok、identity_last_ok、identity_table_readable、
-- identity_log_full、identity_reset_keeps、identity_clear_anyone、identity_stale_password。

SET LOCAL fgis.source = 'seed:0141';
SET LOCAL fgis.reason = '0141 Google 帳號登入（決策紀錄第 50 條）';

-- ============================================================
-- 1. 限制與權限
-- ============================================================
ALTER TABLE auth.external_identity
  ADD CONSTRAINT external_identity_provider_ck CHECK (provider IN ('google')),
  ADD CONSTRAINT external_identity_subject_ck CHECK (subject ~ '^[!-~]{1,255}$'),
  ADD CONSTRAINT external_identity_user_provider_uq UNIQUE (user_id, provider);
COMMENT ON TABLE auth.external_identity IS
  '外部登入帳號（0015 預留、0141 啟用；決策紀錄第 50 條）：provider＋subject 對應一個使用者；email 只供顯示，不可用來找帳號。後端只能經 auth.identity_* 存取';

-- 0015 直接給了 fgis_app 讀寫，要明寫收回（踩過的坑第四節）
REVOKE ALL ON auth.external_identity FROM PUBLIC;
REVOKE ALL ON auth.external_identity FROM fgis_app;

-- ============================================================
-- 2. 異動紀錄：不記 subject 與 email（通用的 trg_change_log 會記整列，不能用）
-- ============================================================
CREATE OR REPLACE FUNCTION auth.trg_identity_log() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE r auth.external_identity;
BEGIN
  IF TG_OP = 'DELETE' THEN r := OLD; ELSE r := NEW; END IF;
  INSERT INTO core.change_log (table_name, row_key, op, changed_by, source, reason)
  VALUES ('auth.external_identity', jsonb_build_object('user_id', r.user_id, 'provider', r.provider), left(TG_OP, 1),
          COALESCE(NULLIF(current_setting('fgis.user', true), ''), core.caller_role()),
          core.current_src(), NULLIF(current_setting('fgis.reason', true), ''));
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION auth.trg_identity_log() FROM PUBLIC;
DROP TRIGGER IF EXISTS t90_change_log ON auth.external_identity;
CREATE TRIGGER t90_identity_log AFTER INSERT OR UPDATE OR DELETE ON auth.external_identity
  FOR EACH ROW EXECUTE FUNCTION auth.trg_identity_log();

-- ============================================================
-- 3. 登入、清單、綁定、解除
-- ============================================================
-- 登入：找使用中的帳號；沒綁定、停用都回 NULL
CREATE OR REPLACE FUNCTION auth.identity_user(p_provider text, p_subject text) RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT u.id FROM auth.external_identity i JOIN auth.app_user u ON u.id = i.user_id
  WHERE i.provider = p_provider AND i.subject = p_subject
    AND u.status = 'active'   -- 改壞開關 identity_disabled_ok
$$;
REVOKE ALL ON FUNCTION auth.identity_user(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.identity_user(text, text) TO fgis_app;

CREATE OR REPLACE FUNCTION auth.identity_list(p_user_id bigint)
RETURNS TABLE (provider text, email text, linked_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT i.provider, i.email, i.created_at FROM auth.external_identity i
  WHERE i.user_id = p_user_id   -- 改壞開關 identity_other_user
  ORDER BY i.provider
$$;
REVOKE ALL ON FUNCTION auth.identity_list(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.identity_list(bigint) TO fgis_app;

-- p_password_hash：後端剛驗過的那一份密碼雜湊。鎖住帳號後再比一次：驗完到綁定之間密碼被重設了，就不能綁
CREATE OR REPLACE FUNCTION auth.identity_link(p_user_id bigint, p_provider text, p_subject text, p_email text, p_password_hash text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE u auth.app_user; e text := lower(btrim(p_email));
BEGIN
  SELECT * INTO u FROM auth.app_user x WHERE x.id = p_user_id AND x.status = 'active' FOR UPDATE;
  IF u.id IS NULL THEN
    RAISE EXCEPTION '找不到這個帳號' USING ERRCODE = 'no_data_found';
  END IF;
  IF u.must_change_password THEN
    RAISE EXCEPTION '請先變更密碼' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.password_credential c WHERE c.user_id = u.id AND c.password_hash = p_password_hash) THEN
    RAISE EXCEPTION '密碼剛剛換過，請重新登入再綁定' USING ERRCODE = 'insufficient_privilege';   -- 改壞開關 identity_stale_password
  END IF;
  IF EXISTS (SELECT 1 FROM auth.external_identity i WHERE i.user_id = u.id AND i.provider = p_provider) THEN
    RAISE EXCEPTION '已經綁定過這種登入方式：要換帳號請先解除' USING ERRCODE = 'unique_violation';
  END IF;
  PERFORM set_config('fgis.user', u.username, true);
  PERFORM set_config('fgis.reason', '綁定外部登入', true);
  BEGIN
    INSERT INTO auth.external_identity (user_id, provider, subject, email)
    VALUES (u.id, p_provider, p_subject, CASE WHEN auth.email_ok(e) THEN e END);
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION '這個外部帳號已經綁定其他使用者' USING ERRCODE = 'unique_violation';
  END;
END $$;
REVOKE ALL ON FUNCTION auth.identity_link(bigint, text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.identity_link(bigint, text, text, text, text) TO fgis_app;

-- 解除：不能拿掉最後一種登入方式（沒有密碼、也沒有別的外部帳號）
CREATE OR REPLACE FUNCTION auth.identity_unlink(p_user_id bigint, p_provider text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE who text;
BEGIN
  SELECT x.username INTO who FROM auth.app_user x WHERE x.id = p_user_id FOR UPDATE;
  IF NOT EXISTS (SELECT 1 FROM auth.external_identity i WHERE i.user_id = p_user_id AND i.provider = p_provider) THEN
    RAISE EXCEPTION '沒有綁定這種登入方式' USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.password_credential c WHERE c.user_id = p_user_id)
     AND NOT EXISTS (SELECT 1 FROM auth.external_identity i WHERE i.user_id = p_user_id AND i.provider <> p_provider) THEN
    RAISE EXCEPTION '這是唯一的登入方式，不能解除' USING ERRCODE = 'check_violation';   -- 改壞開關 identity_last_ok
  END IF;
  PERFORM set_config('fgis.user', who, true);
  PERFORM set_config('fgis.reason', '解除外部登入', true);
  DELETE FROM auth.external_identity i WHERE i.user_id = p_user_id AND i.provider = p_provider;
END $$;
REVOKE ALL ON FUNCTION auth.identity_unlink(bigint, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.identity_unlink(bigint, text) TO fgis_app;

-- ============================================================
-- 4. 重設密碼時一併解除
-- ============================================================
-- 管理者重設（後端 admin.resetPassword 在同一個交易呼叫）：誰能管這個帳號照重設密碼的規則
CREATE OR REPLACE FUNCTION admin.identity_clear(p_actor text, p_user_id bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM admin.check_manage_user(p_actor, p_user_id);   -- 改壞開關 identity_clear_anyone
  DELETE FROM auth.external_identity i WHERE i.user_id = p_user_id;
END $$;
REVOKE ALL ON FUNCTION admin.identity_clear(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.identity_clear(text, bigint) TO fgis_app;

-- 忘記密碼：0125 的定義加兩處（鎖住帳號、解除外部登入）
CREATE OR REPLACE FUNCTION auth.reset_confirm(p_token_hash bytea, p_hash text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t auth.email_token; who text;
BEGIN
  SELECT * INTO t FROM auth.email_token x WHERE x.token_hash = p_token_hash AND x.purpose = 'reset' FOR UPDATE;
  IF t.id IS NULL OR (SELECT r.id FROM auth.reset_usable(p_token_hash) r) IS NULL THEN
    RAISE EXCEPTION '這個重設密碼的連結已經失效（過期或用過）' USING ERRCODE = 'no_data_found';
  END IF;
  -- 鎖住帳號（0141 新增 FOR UPDATE）：和同時進行的綁定（auth.identity_link）排隊，下面才刪得到剛綁上的
  SELECT u.username INTO who FROM auth.app_user u WHERE u.id = t.user_id FOR UPDATE;
  PERFORM set_config('fgis.user', who, true);
  PERFORM set_config('fgis.reason', '用 email 重設密碼', true);
  UPDATE auth.email_token SET used_at = now() WHERE id = t.id;
  DELETE FROM auth.email_token x WHERE x.user_id = t.user_id AND x.purpose = 'reset' AND x.used_at IS NULL;
  INSERT INTO auth.password_credential (user_id, password_hash, changed_at) VALUES (t.user_id, p_hash, now())
  ON CONFLICT (user_id) DO UPDATE SET password_hash = EXCLUDED.password_hash, changed_at = now();
  UPDATE auth.app_user SET must_change_password = false WHERE id = t.user_id AND must_change_password;
  UPDATE auth.login_state SET failed_count = 0, locked_until = NULL WHERE user_id = t.user_id;
  DELETE FROM auth.external_identity i WHERE i.user_id = t.user_id;   -- 改壞開關 identity_reset_keeps
  DELETE FROM auth.session s WHERE s.user_id = t.user_id;   -- 改壞開關 reset_keeps_sessions
  RETURN who;
END $$;
REVOKE ALL ON FUNCTION auth.reset_confirm(bytea, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.reset_confirm(bytea, text) TO fgis_app;

-- ============================================================
-- 5. 寄信種類：綁定、解除的通知
-- ============================================================
ALTER TABLE auth.mail_log DROP CONSTRAINT mail_log_kind_check;
ALTER TABLE auth.mail_log ADD CONSTRAINT mail_log_kind_check
  CHECK (kind IN ('email_verify', 'application_verify', 'application_new', 'application_approved',
                  'application_rejected', 'invite', 'password_reset', 'test',
                  'review_submitted', 'review_approved', 'review_returned',
                  'identity_linked', 'identity_unlinked'));
