-- 0142 沒有帳號的人直接用 Google 帳號建立檢視者帳號（決策紀錄第 50 條第 5 節，使用者 2026-12-27 決定；改掉 0141「不自動開新帳號」）
--
-- 1. 開關 auth.google_signup_open（預設關閉）與每 24 小時的上限 auth.google_signup_daily_max；和公開申請（0124）分開。
-- 2. 建好就能登入，不用核准、沒有密碼，只進內建的檢視者群組（內建群組的權限不能改，0115）。
-- 3. email 和現有帳號相同就不建、也不合併：先用原本的帳號登入再綁定。
-- 4. Google 能擔保的 email（Gmail、Workspace；後端判斷）算確認過；其他的照舊寄確認信。
-- 5. 沒有密碼的帳號第一次用「忘記密碼」設密碼時，Google 綁定保留（原本就是他唯一的登入方式）；其他情況照 0141 一併解除。
--
-- 冒煙測試第 368～370 項；改壞開關 gsignup_closed_open、gsignup_no_cap、gsignup_email_merge、gsignup_editor、
-- gsignup_email_trusted、gsignup_disabled_again、gsignup_reset_unlinks。

SET LOCAL fgis.source = 'seed:0142';
SET LOCAL fgis.reason = '0142 用 Google 帳號建立檢視者帳號（決策紀錄第 50 條）';

INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('auth.google_signup_open', 0, 0, 1, '開關', 'system',
   '用 Google 建立帳號：1＝開放（沒有帳號的人用 Google 登入時可以直接建立檢視者帳號，不用核准）、0＝關閉；已經綁定的照常登入'),
  ('auth.google_signup_daily_max', 50, 1, 1000, '個', 'system',
   '用 Google 建立帳號，24 小時內最多幾個：滿了就暫停（防機器大量建立）')
ON CONFLICT (key) DO NOTHING;

-- 建立的時間（只用來算上限，30 天後刪）：不能數 external_identity（解除綁定就少一筆）
CREATE TABLE IF NOT EXISTS auth.external_signup (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id    bigint NOT NULL REFERENCES auth.app_user (id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS external_signup_at_ix ON auth.external_signup (created_at);
COMMENT ON TABLE auth.external_signup IS '用外部登入建立帳號的時間（0142）：算 24 小時的上限用，30 天後刪';
REVOKE ALL ON auth.external_signup FROM PUBLIC;
REVOKE ALL ON auth.external_signup FROM fgis_app;   -- auth 的預設權限會自動給（踩過的坑第四節）

-- 這個外部帳號能不能建立帳號：ok、closed（沒開放）、bound（已經綁過，含停用的帳號）、email_taken。
-- p_email 只給 Google 能擔保的（其他的不比：會讓人用別人的 email 試出有沒有帳號）
CREATE OR REPLACE FUNCTION auth.identity_signup_state(p_provider text, p_subject text, p_email text) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT CASE
    WHEN COALESCE((SELECT s.value FROM core.app_setting s WHERE s.key = 'auth.google_signup_open'), 0) <> 1 THEN 'closed'
    WHEN EXISTS (SELECT 1 FROM auth.external_identity i WHERE i.provider = p_provider AND i.subject = p_subject) THEN 'bound'   -- 改壞開關 gsignup_disabled_again
    WHEN EXISTS (SELECT 1 FROM auth.app_user u WHERE u.email = lower(btrim(p_email))) THEN 'email_taken'
    ELSE 'ok' END
$$;
REVOKE ALL ON FUNCTION auth.identity_signup_state(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.identity_signup_state(text, text, text) TO fgis_app;

-- 建立：ID token 由後端先驗過。p_email_trusted＝false 時 email 記成待確認（p_token_hash 是確認信的權杖）
CREATE OR REPLACE FUNCTION auth.identity_signup(p_provider text, p_subject text, p_email text, p_email_trusted boolean,
                                                p_username text, p_display text, p_locale text, p_token_hash bytea) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE uid bigint; gid bigint; cap numeric; e text := lower(btrim(p_email)); st text;
BEGIN
  -- 同時建立的排隊：上限與名稱重複才算得準
  PERFORM pg_advisory_xact_lock(hashtext('fgis.auth.username'));
  IF NOT auth.email_ok(e) THEN
    e := NULL;   -- 沒有可用的 email：登入後照 0125 的關卡先填
  END IF;
  st := auth.identity_signup_state(p_provider, p_subject, e);
  IF st = 'closed' THEN
    RAISE EXCEPTION '目前沒有開放用 Google 建立帳號' USING ERRCODE = 'check_violation';   -- 改壞開關 gsignup_closed_open
  ELSIF st = 'bound' THEN
    RAISE EXCEPTION '這個外部帳號已經綁定其他使用者' USING ERRCODE = 'unique_violation';
  ELSIF st = 'email_taken' THEN
    RAISE EXCEPTION '這個 Google 帳號的 email 已有帳號使用：請先用原本的帳號登入，再從帳號選單的「登入方式」綁定' USING ERRCODE = 'unique_violation';   -- 改壞開關 gsignup_email_merge
  END IF;
  SELECT s.value INTO cap FROM core.app_setting s WHERE s.key = 'auth.google_signup_daily_max';
  IF (SELECT count(*) FROM auth.external_signup x WHERE x.created_at > now() - interval '24 hours') >= COALESCE(cap, 50) THEN   -- 改壞開關 gsignup_no_cap
    RAISE EXCEPTION '今天用 Google 建立帳號的人數已滿，請明天再試' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM auth.signup_name_check(p_username, p_display);
  SELECT g.id INTO STRICT gid FROM auth.user_group g WHERE g.code = 'viewer';   -- 改壞開關 gsignup_editor
  PERFORM set_config('fgis.user', p_username, true);
  PERFORM set_config('fgis.reason', '用 Google 建立帳號', true);
  INSERT INTO auth.app_user (username, display_name, must_change_password, locale, email)
  VALUES (p_username, btrim(p_display), false, CASE WHEN core.ui_locale_ok(p_locale) THEN p_locale END,
          CASE WHEN p_email_trusted THEN e END)   -- 改壞開關 gsignup_email_trusted
  RETURNING id INTO uid;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (uid, gid);
  INSERT INTO auth.external_identity (user_id, provider, subject, email) VALUES (uid, p_provider, p_subject, e);
  IF e IS NOT NULL AND p_email_trusted IS NOT TRUE THEN
    INSERT INTO auth.email_token (purpose, token_hash, user_id, email, expires_at)
    VALUES ('user_email', p_token_hash, uid, e, now() + interval '24 hours');
  END IF;
  DELETE FROM auth.external_signup x WHERE x.created_at < now() - interval '30 days';
  INSERT INTO auth.external_signup (user_id) VALUES (uid);
  RETURN uid;
END $$;
REVOKE ALL ON FUNCTION auth.identity_signup(text, text, text, boolean, text, text, text, bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.identity_signup(text, text, text, boolean, text, text, text, bytea) TO fgis_app;

-- 忘記密碼：0141 的定義，只改「原本沒有密碼的（用 Google 建立的）第一次設密碼時，保留外部登入」
CREATE OR REPLACE FUNCTION auth.reset_confirm(p_token_hash bytea, p_hash text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t auth.email_token; who text; had_pw boolean;
BEGIN
  SELECT * INTO t FROM auth.email_token x WHERE x.token_hash = p_token_hash AND x.purpose = 'reset' FOR UPDATE;
  IF t.id IS NULL OR (SELECT r.id FROM auth.reset_usable(p_token_hash) r) IS NULL THEN
    RAISE EXCEPTION '這個重設密碼的連結已經失效（過期或用過）' USING ERRCODE = 'no_data_found';
  END IF;
  -- 鎖住帳號（0141）：和同時進行的綁定（auth.identity_link）排隊，下面才刪得到剛綁上的
  SELECT u.username INTO who FROM auth.app_user u WHERE u.id = t.user_id FOR UPDATE;
  had_pw := EXISTS (SELECT 1 FROM auth.password_credential c WHERE c.user_id = t.user_id);
  PERFORM set_config('fgis.user', who, true);
  PERFORM set_config('fgis.reason', '用 email 重設密碼', true);
  UPDATE auth.email_token SET used_at = now() WHERE id = t.id;
  DELETE FROM auth.email_token x WHERE x.user_id = t.user_id AND x.purpose = 'reset' AND x.used_at IS NULL;
  INSERT INTO auth.password_credential (user_id, password_hash, changed_at) VALUES (t.user_id, p_hash, now())
  ON CONFLICT (user_id) DO UPDATE SET password_hash = EXCLUDED.password_hash, changed_at = now();
  UPDATE auth.app_user SET must_change_password = false WHERE id = t.user_id AND must_change_password;
  UPDATE auth.login_state SET failed_count = 0, locked_until = NULL WHERE user_id = t.user_id;
  IF had_pw THEN   -- 改壞開關 gsignup_reset_unlinks
    DELETE FROM auth.external_identity i WHERE i.user_id = t.user_id;   -- 改壞開關 identity_reset_keeps
  END IF;
  DELETE FROM auth.session s WHERE s.user_id = t.user_id;   -- 改壞開關 reset_keeps_sessions
  RETURN who;
END $$;
REVOKE ALL ON FUNCTION auth.reset_confirm(bytea, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.reset_confirm(bytea, text) TO fgis_app;
