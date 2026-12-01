-- 0125 系統寄信：帳號的 email、確認信、忘記密碼、邀請信與通知（開發期程第 14 項；決策紀錄第 46 條，使用者 2026-11-29 決定）
--
-- 1. 帳號的 email（auth.app_user.email）：每個帳號都要有、要經過確認信才生效；不分大小寫（存小寫）、不能重複。
--    後端（fgis_app）不能直接寫這一欄（觸發器擋），只有確認信的函式能寫（以擁有者身分執行）。
-- 2. 還沒填 email 的帳號登入後只能先填（auth.user_email_state 的 must_set；後端在權限檢查那一層擋）；
--    填了還沒確認的照常使用（確認前不收通知、不能用來重設密碼）。
-- 3. 確認連結、重設密碼的連結：auth.email_token（只存權杖的雜湊；確認 24 小時、重設 1 小時，都只能用一次）。
-- 4. 公開申請要填 email：申請時先寄確認信，確認過的申請才進待核准清單；核准時帳號直接帶這個 email。
--    沒確認的申請 24 小時後刪掉（auth.mail_purge）。拒絕、核准回傳申請者的 email 給後端寄通知（申請照舊立即刪）。
-- 5. 邀請信：被邀請者的 email 寄完不存（決策紀錄第 46 條第 2 點），邀請只記「已寄出」的時間（mailed_at）。
-- 6. 系統管理者的通知（新的申請）寄給誰：auth.notify_recipients（有 admin_r、帳號使用中、email 已確認）。
-- 7. 寄信紀錄 auth.mail_log：只記種類、對象的編號、成功與否與錯誤訊息，不記收件地址（邀請的 email 不存）；90 天後刪。
--
-- 冒煙測試第 326～331 項（第 321～324 項跟著改成要 email）；改壞開關 email_direct_ok、email_gate_off、email_token_reuse、
-- email_token_expired_ok、signup_unverified_listed、signup_email_dup、reset_reuse、reset_keeps_sessions、notify_all_users、
-- mail_tables_readable。

SET LOCAL fgis.source = 'seed:0125';
SET LOCAL fgis.reason = '0125 系統寄信（決策紀錄第 46 條）';

-- ============================================================
-- 1. 帳號的 email
-- ============================================================
-- email 的格式：小寫、有一個 @、網域有點、最長 254 字元（只擋明顯打錯的；真的收不收得到由確認信決定）
CREATE OR REPLACE FUNCTION auth.email_ok(p text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT p IS NOT NULL AND length(p) <= 254 AND p = lower(p) AND p ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
$$;
REVOKE ALL ON FUNCTION auth.email_ok(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.email_ok(text) TO fgis_app;

ALTER TABLE auth.app_user ADD COLUMN IF NOT EXISTS email text;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'app_user_email_format') THEN
    ALTER TABLE auth.app_user ADD CONSTRAINT app_user_email_format CHECK (email IS NULL OR auth.email_ok(email));
  END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS app_user_email_uq ON auth.app_user (email) WHERE email IS NOT NULL;
COMMENT ON COLUMN auth.app_user.email IS
  '確認過的 email（0125；決策紀錄第 46 條）：小寫、不重複；只有確認信的函式能寫（觸發器 t03_email_confirmed_only 擋後端直接寫）';

-- 後端直接寫 email 就擋：要經過確認信（auth.email_verify）或核准申請（申請時確認過）
CREATE OR REPLACE FUNCTION auth.trg_email_confirmed_only() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF current_user = 'fgis_app'
     AND NEW.email IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.email END) THEN
    RAISE EXCEPTION 'email 要經過確認信才能設定' USING ERRCODE = 'insufficient_privilege';   -- 改壞開關 email_direct_ok
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION auth.trg_email_confirmed_only() FROM PUBLIC;
DROP TRIGGER IF EXISTS t03_email_confirmed_only ON auth.app_user;
CREATE TRIGGER t03_email_confirmed_only BEFORE INSERT OR UPDATE OF email ON auth.app_user
  FOR EACH ROW EXECUTE FUNCTION auth.trg_email_confirmed_only();

-- ============================================================
-- 2. 確認連結、重設密碼的連結
-- ============================================================
CREATE TABLE IF NOT EXISTS auth.email_token (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  purpose        text NOT NULL CHECK (purpose IN ('user_email', 'application', 'reset')),
  token_hash     bytea NOT NULL UNIQUE CHECK (octet_length(token_hash) = 32),   -- sha256(權杖)；權杖本身只在信裡
  user_id        bigint REFERENCES auth.app_user (id) ON DELETE CASCADE,
  application_id bigint REFERENCES auth.signup_application (id) ON DELETE CASCADE,
  email          text CHECK (email IS NULL OR auth.email_ok(email)),           -- user_email：待確認的 email
  created_at     timestamptz NOT NULL DEFAULT now(),
  expires_at     timestamptz NOT NULL,
  used_at        timestamptz,
  CHECK ((purpose = 'application') = (application_id IS NOT NULL)),
  CHECK (purpose = 'application' OR user_id IS NOT NULL),
  CHECK ((purpose = 'user_email') = (email IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS email_token_user_ix ON auth.email_token (user_id, purpose) WHERE user_id IS NOT NULL;
COMMENT ON TABLE auth.email_token IS
  '確認 email、重設密碼的連結（0125；決策紀錄第 46 條）：只存權杖的雜湊、只能用一次；用過或過期滿 30 天由 auth.mail_purge 刪。不寫異動紀錄';
-- auth 的預設權限會自動給 fgis_app 讀寫（0015），要明寫收回（踩過的坑第四節）
REVOKE ALL ON auth.email_token FROM PUBLIC;
REVOKE ALL ON auth.email_token FROM fgis_app;

-- 帳號的 email 狀態：確認過的、待確認的（最新一封）、要不要先填（沒有確認過的也沒有待確認的）
CREATE OR REPLACE FUNCTION auth.user_email_state(p_user_id bigint)
RETURNS TABLE (email text, pending text, must_set boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT u.email, p.email,
         u.email IS NULL AND p.email IS NULL   -- 改壞開關 email_gate_off
  FROM auth.app_user u
  LEFT JOIN LATERAL (SELECT t.email FROM auth.email_token t
                     WHERE t.user_id = u.id AND t.purpose = 'user_email' AND t.used_at IS NULL
                     ORDER BY t.created_at DESC LIMIT 1) p ON true
  WHERE u.id = p_user_id
$$;
REVOKE ALL ON FUNCTION auth.user_email_state(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.user_email_state(bigint) TO fgis_app;

-- 填或改 email：記下待確認的、回傳寄確認信要用的資料（權杖由後端產生，這裡只存雜湊）
CREATE OR REPLACE FUNCTION auth.email_request(p_user_id bigint, p_email text, p_token_hash bytea)
RETURNS TABLE (username text, display_name text, locale text, email text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE u auth.app_user; e text := lower(btrim(p_email));
BEGIN
  SELECT * INTO u FROM auth.app_user x WHERE x.id = p_user_id AND x.status = 'active';
  IF u.id IS NULL THEN
    RAISE EXCEPTION '找不到這個帳號' USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT auth.email_ok(e) THEN
    RAISE EXCEPTION '請填有效的 email（例如 name@example.com）' USING ERRCODE = 'check_violation';
  END IF;
  IF e = u.email THEN
    RAISE EXCEPTION '這已經是你的 email' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM auth.app_user x WHERE x.email = e AND x.id <> u.id) THEN
    RAISE EXCEPTION '這個 email 已有其他帳號使用' USING ERRCODE = 'unique_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM auth.email_token t WHERE t.user_id = u.id AND t.purpose = 'user_email'
             AND t.created_at > now() - interval '1 minute') THEN
    RAISE EXCEPTION '剛寄過確認信，請過一分鐘再試' USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM auth.email_token t WHERE t.user_id = u.id AND t.purpose = 'user_email' AND t.used_at IS NULL;
  INSERT INTO auth.email_token (purpose, token_hash, user_id, email, expires_at)
  VALUES ('user_email', p_token_hash, u.id, e, now() + interval '24 hours');
  RETURN QUERY SELECT u.username, u.display_name, u.locale, e;
END $$;
REVOKE ALL ON FUNCTION auth.email_request(bigint, text, bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.email_request(bigint, text, bytea) TO fgis_app;

-- 點確認連結（不用登入）：帳號的 email 生效，或申請的 email 確認過（之後才進待核准清單）。
-- 回傳帳號或申請的名稱、說明、語言：申請確認後後端寄通知給系統管理者
CREATE OR REPLACE FUNCTION auth.email_verify(p_token_hash bytea)
RETURNS TABLE (purpose text, user_id bigint, application_id bigint, email text, username text, display_name text, note text, locale text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t auth.email_token; who text;
BEGIN
  SELECT * INTO t FROM auth.email_token x WHERE x.token_hash = p_token_hash AND x.purpose IN ('user_email', 'application') FOR UPDATE;
  IF t.id IS NULL
     OR t.used_at IS NOT NULL   -- 改壞開關 email_token_reuse
     OR t.expires_at <= now()   -- 改壞開關 email_token_expired_ok
  THEN
    RAISE EXCEPTION '這個確認連結已經失效（過期或用過）' USING ERRCODE = 'no_data_found';
  END IF;
  UPDATE auth.email_token SET used_at = now() WHERE id = t.id;
  IF t.purpose = 'user_email' THEN
    SELECT u.username INTO who FROM auth.app_user u WHERE u.id = t.user_id;
    PERFORM set_config('fgis.user', who, true);
    PERFORM set_config('fgis.reason', '確認 email', true);
    BEGIN
      UPDATE auth.app_user SET email = t.email WHERE id = t.user_id;
    EXCEPTION WHEN unique_violation THEN
      RAISE EXCEPTION '這個 email 已有其他帳號使用' USING ERRCODE = 'unique_violation';
    END;
    DELETE FROM auth.email_token x WHERE x.user_id = t.user_id AND x.purpose = 'user_email' AND x.used_at IS NULL;
    RETURN QUERY SELECT t.purpose, t.user_id, NULL::bigint, t.email, u.username, u.display_name, NULL::text, u.locale
      FROM auth.app_user u WHERE u.id = t.user_id;
  ELSE
    UPDATE auth.signup_application a SET email_verified_at = now() WHERE a.id = t.application_id AND a.email_verified_at IS NULL;
    RETURN QUERY SELECT t.purpose, NULL::bigint, t.application_id, a.email, a.username, a.display_name, a.note, a.locale
      FROM auth.signup_application a WHERE a.id = t.application_id;
  END IF;
END $$;
REVOKE ALL ON FUNCTION auth.email_verify(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.email_verify(bytea) TO fgis_app;

-- 寄信用的聯絡資料（後台寄測試信給自己）
CREATE OR REPLACE FUNCTION auth.user_contact(p_username text)
RETURNS TABLE (user_id bigint, display_name text, email text, locale text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT u.id, u.display_name, u.email, u.locale FROM auth.app_user u WHERE u.username = p_username AND u.status = 'active'
$$;
REVOKE ALL ON FUNCTION auth.user_contact(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.user_contact(text) TO fgis_app;

-- ============================================================
-- 3. 忘記密碼
-- ============================================================
-- 輸入帳號或 email：找到使用中、email 確認過的帳號才建連結；5 分鐘內寄過就不再寄。
-- 找不到也不報錯（回 0 列）：後端一律回同一個訊息，不透露帳號是否存在
CREATE OR REPLACE FUNCTION auth.reset_request(p_who text, p_token_hash bytea)
RETURNS TABLE (user_id bigint, username text, display_name text, email text, locale text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE u auth.app_user; w text := lower(btrim(p_who));
BEGIN
  SELECT * INTO u FROM auth.app_user x
  WHERE (x.username = w OR x.email = w) AND x.status = 'active' AND x.email IS NOT NULL
  ORDER BY (x.username = w) DESC LIMIT 1;
  IF u.id IS NULL THEN
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM auth.email_token t WHERE t.user_id = u.id AND t.purpose = 'reset' AND t.created_at > now() - interval '5 minutes') THEN
    RETURN;
  END IF;
  DELETE FROM auth.email_token t WHERE t.user_id = u.id AND t.purpose = 'reset' AND t.used_at IS NULL;
  INSERT INTO auth.email_token (purpose, token_hash, user_id, expires_at) VALUES ('reset', p_token_hash, u.id, now() + interval '1 hour');
  RETURN QUERY SELECT u.id, u.username, u.display_name, u.email, u.locale;
END $$;
REVOKE ALL ON FUNCTION auth.reset_request(text, bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.reset_request(text, bytea) TO fgis_app;

-- 還能用的重設連結（沒用過、沒過期、帳號使用中）
CREATE OR REPLACE FUNCTION auth.reset_usable(p_token_hash bytea) RETURNS auth.email_token
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT t.* FROM auth.email_token t JOIN auth.app_user u ON u.id = t.user_id
  WHERE t.token_hash = p_token_hash AND t.purpose = 'reset' AND u.status = 'active'
    AND t.used_at IS NULL   -- 改壞開關 reset_reuse
    AND t.expires_at > now()
$$;
REVOKE ALL ON FUNCTION auth.reset_usable(bytea) FROM PUBLIC;

-- 打開重設連結時：是哪個帳號（後端用帳號名稱檢查密碼規則、畫面顯示）
CREATE OR REPLACE FUNCTION auth.reset_check(p_token_hash bytea)
RETURNS TABLE (username text, expires_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT u.username, t.expires_at FROM auth.reset_usable(p_token_hash) t JOIN auth.app_user u ON u.id = t.user_id WHERE t.id IS NOT NULL
$$;
REVOKE ALL ON FUNCTION auth.reset_check(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.reset_check(bytea) TO fgis_app;

-- 用重設連結設新密碼：同一個交易裡換密碼、清掉「須改密碼」與登入鎖定、全部裝置登出；回傳帳號名稱
CREATE OR REPLACE FUNCTION auth.reset_confirm(p_token_hash bytea, p_hash text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t auth.email_token; who text;
BEGIN
  SELECT * INTO t FROM auth.email_token x WHERE x.token_hash = p_token_hash AND x.purpose = 'reset' FOR UPDATE;
  IF t.id IS NULL OR (SELECT r.id FROM auth.reset_usable(p_token_hash) r) IS NULL THEN
    RAISE EXCEPTION '這個重設密碼的連結已經失效（過期或用過）' USING ERRCODE = 'no_data_found';
  END IF;
  SELECT u.username INTO who FROM auth.app_user u WHERE u.id = t.user_id;
  PERFORM set_config('fgis.user', who, true);
  PERFORM set_config('fgis.reason', '用 email 重設密碼', true);
  UPDATE auth.email_token SET used_at = now() WHERE id = t.id;
  DELETE FROM auth.email_token x WHERE x.user_id = t.user_id AND x.purpose = 'reset' AND x.used_at IS NULL;
  INSERT INTO auth.password_credential (user_id, password_hash, changed_at) VALUES (t.user_id, p_hash, now())
  ON CONFLICT (user_id) DO UPDATE SET password_hash = EXCLUDED.password_hash, changed_at = now();
  UPDATE auth.app_user SET must_change_password = false WHERE id = t.user_id AND must_change_password;
  UPDATE auth.login_state SET failed_count = 0, locked_until = NULL WHERE user_id = t.user_id;
  DELETE FROM auth.session s WHERE s.user_id = t.user_id;   -- 改壞開關 reset_keeps_sessions
  RETURN who;
END $$;
REVOKE ALL ON FUNCTION auth.reset_confirm(bytea, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.reset_confirm(bytea, text) TO fgis_app;

-- ============================================================
-- 4. 公開申請要填 email、先確認
-- ============================================================
ALTER TABLE auth.signup_application ADD COLUMN IF NOT EXISTS email text;
ALTER TABLE auth.signup_application ADD COLUMN IF NOT EXISTS email_verified_at timestamptz;
ALTER TABLE auth.signup_application ADD COLUMN IF NOT EXISTS locale text;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'signup_application_email_format') THEN
    ALTER TABLE auth.signup_application ADD CONSTRAINT signup_application_email_format CHECK (email IS NULL OR auth.email_ok(email));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'signup_application_locale_format') THEN
    ALTER TABLE auth.signup_application ADD CONSTRAINT signup_application_locale_format CHECK (locale IS NULL OR core.ui_locale_ok(locale));
  END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS signup_application_email_uq ON auth.signup_application (email) WHERE email IS NOT NULL;
COMMENT ON COLUMN auth.signup_application.locale IS '申請時的介面語言（0125）：寄確認信、核准或拒絕通知用';

-- 申請（0124 的版本沒有 email，拿掉）：回傳申請的編號；確認信的權杖由後端產生，這裡只存雜湊
DROP FUNCTION IF EXISTS auth.signup_apply(text, text, text, text);
CREATE OR REPLACE FUNCTION auth.signup_apply(p_username text, p_display text, p_note text, p_hash text,
                                             p_email text, p_locale text, p_token_hash bytea) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE cap numeric; e text := lower(btrim(p_email)); aid bigint;
BEGIN
  IF COALESCE((SELECT value FROM core.app_setting WHERE key = 'auth.signup_open'), 0) <> 1 THEN   -- 改壞開關 signup_closed_open
    RAISE EXCEPTION '目前沒有開放申請帳號' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('fgis.auth.username'));
  SELECT value INTO cap FROM core.app_setting WHERE key = 'auth.signup_pending_max';
  IF (SELECT count(*) FROM auth.signup_application) >= COALESCE(cap, 20) THEN   -- 改壞開關 signup_cap_open
    RAISE EXCEPTION '目前待核准的申請已滿，請過幾天再試' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM auth.signup_name_check(p_username, p_display);
  IF p_note IS NULL OR btrim(p_note) = '' OR length(p_note) > 200 THEN
    RAISE EXCEPTION '申請說明要填（單位或用途），最多 200 個字' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT auth.email_ok(e) THEN
    RAISE EXCEPTION '請填有效的 email（例如 name@example.com）' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM auth.app_user u WHERE u.email = e) THEN   -- 改壞開關 signup_email_dup
    RAISE EXCEPTION '這個 email 已有帳號使用：忘記密碼可以用登入畫面的「忘記密碼」重設' USING ERRCODE = 'unique_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM auth.signup_application a WHERE a.email = e) THEN
    RAISE EXCEPTION '這個 email 已經有人申請中' USING ERRCODE = 'unique_violation';
  END IF;
  INSERT INTO auth.signup_application (username, display_name, note, password_hash, email, locale)
  VALUES (p_username, btrim(p_display), btrim(p_note), p_hash, e, CASE WHEN core.ui_locale_ok(p_locale) THEN p_locale END)
  RETURNING id INTO aid;
  INSERT INTO auth.email_token (purpose, token_hash, application_id, expires_at) VALUES ('application', p_token_hash, aid, now() + interval '24 hours');
  RETURN aid;
END $$;
REVOKE ALL ON FUNCTION auth.signup_apply(text, text, text, text, text, text, bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.signup_apply(text, text, text, text, text, text, bytea) TO fgis_app;

-- 確認信寄不出去時收回這件申請（還沒確認的才能刪；名稱與 email 馬上可以再用）
CREATE OR REPLACE FUNCTION auth.signup_drop_unverified(p_id bigint) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  DELETE FROM auth.signup_application WHERE id = p_id AND email_verified_at IS NULL
$$;
REVOKE ALL ON FUNCTION auth.signup_drop_unverified(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.signup_drop_unverified(bigint) TO fgis_app;

-- 登入時找不到帳號：是不是還在申請中、email 確認過沒有（密碼對了才說，後端比對）
CREATE OR REPLACE FUNCTION auth.signup_pending(p_username text) RETURNS TABLE (password_hash text, verified boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT a.password_hash, a.email_verified_at IS NOT NULL FROM auth.signup_application a WHERE a.username = p_username
$$;
REVOKE ALL ON FUNCTION auth.signup_pending(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.signup_pending(text) TO fgis_app;

-- 公開申請能不能用：開關打開。寄信有沒有設定由後端另外判斷（沒設定時不顯示「申請帳號」）
-- （auth.signup_is_open 沿用 0124）

-- 後台：待核准的申請，只列 email 確認過的
DROP FUNCTION IF EXISTS admin.signup_list(text);
CREATE OR REPLACE FUNCTION admin.signup_list(p_actor text)
RETURNS TABLE (id bigint, username text, display_name text, note text, email text, applied_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM auth.require_grantable(p_actor, '{}');
  RETURN QUERY SELECT a.id, a.username, a.display_name, a.note, a.email, a.applied_at FROM auth.signup_application a
    WHERE a.email_verified_at IS NOT NULL   -- 改壞開關 signup_unverified_listed
    ORDER BY a.applied_at;
END $$;
REVOKE ALL ON FUNCTION admin.signup_list(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.signup_list(text) TO fgis_app;

-- 核准：建帳號（檢視者、不用改密碼、email 就是申請時確認過的）、刪掉申請；回傳寄通知要用的資料
DROP FUNCTION IF EXISTS admin.signup_approve(text, bigint);
CREATE OR REPLACE FUNCTION admin.signup_approve(p_actor text, p_id bigint)
RETURNS TABLE (user_id bigint, username text, display_name text, email text, locale text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE a auth.signup_application; gid bigint; uid bigint;
BEGIN
  SELECT g.id INTO gid FROM auth.user_group g WHERE g.code = 'viewer';
  PERFORM auth.require_grantable(p_actor, ARRAY(SELECT gp.permission FROM auth.group_permission gp WHERE gp.group_id = gid));   -- 改壞開關 signup_approve_any
  PERFORM pg_advisory_xact_lock(hashtext('fgis.auth.username'));
  SELECT * INTO a FROM auth.signup_application x WHERE x.id = p_id FOR UPDATE;
  IF a.id IS NULL THEN
    RAISE EXCEPTION '找不到這件申請（可能已經處理過）' USING ERRCODE = 'no_data_found';
  END IF;
  IF a.email_verified_at IS NULL OR a.email IS NULL THEN
    RAISE EXCEPTION '這件申請的 email 還沒確認' USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM auth.signup_application x WHERE x.id = p_id;   -- 先刪：建帳號的觸發器會擋申請中的名稱
  PERFORM set_config('fgis.reason', '核准帳號申請', true);
  uid := auth.signup_create_user(a.username, a.display_name, a.password_hash, ARRAY[gid]);
  BEGIN
    UPDATE auth.app_user u SET email = a.email WHERE u.id = uid;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION '這個 email 已有其他帳號使用：請拒絕這件申請' USING ERRCODE = 'unique_violation';
  END;
  RETURN QUERY SELECT uid, a.username, a.display_name, a.email, a.locale;
END $$;
REVOKE ALL ON FUNCTION admin.signup_approve(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.signup_approve(text, bigint) TO fgis_app;

-- 拒絕：刪掉申請；回傳寄通知要用的資料（email 確認過的才回）；異動紀錄只記誰在何時拒絕了哪個帳號名稱
DROP FUNCTION IF EXISTS admin.signup_reject(text, bigint);
CREATE OR REPLACE FUNCTION admin.signup_reject(p_actor text, p_id bigint)
RETURNS TABLE (username text, display_name text, email text, locale text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE a auth.signup_application;
BEGIN
  PERFORM auth.require_grantable(p_actor, '{}');
  DELETE FROM auth.signup_application x WHERE x.id = p_id RETURNING * INTO a;
  IF a.id IS NULL THEN
    RAISE EXCEPTION '找不到這件申請（可能已經處理過）' USING ERRCODE = 'no_data_found';
  END IF;
  INSERT INTO core.change_log (table_name, row_key, op, changed_by, source, reason)
  VALUES ('auth.signup_application', jsonb_build_object('username', a.username), 'D', p_actor, core.current_src(), '拒絕帳號申請');
  RETURN QUERY SELECT a.username, a.display_name, CASE WHEN a.email_verified_at IS NOT NULL THEN a.email END, a.locale;
END $$;
REVOKE ALL ON FUNCTION admin.signup_reject(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.signup_reject(text, bigint) TO fgis_app;

-- ============================================================
-- 5. 邀請信：只記寄出的時間，不存 email
-- ============================================================
ALTER TABLE auth.signup_invite ADD COLUMN IF NOT EXISTS mailed_at timestamptz;
COMMENT ON COLUMN auth.signup_invite.mailed_at IS '邀請信寄出的時間（0125）；被邀請者的 email 不存（決策紀錄第 46 條第 2 點）';

DROP FUNCTION IF EXISTS admin.invite_list(text);
CREATE OR REPLACE FUNCTION admin.invite_list(p_actor text)
RETURNS TABLE (id bigint, note text, group_ids bigint[], created_by text, created_at timestamptz, expires_at timestamptz,
               used_at timestamptz, used_by text, revoked_at timestamptz, revoked_by text, mailed_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM auth.require_grantable(p_actor, '{}');
  RETURN QUERY
    SELECT i.id, i.note, ARRAY(SELECT ig.group_id FROM auth.signup_invite_group ig WHERE ig.invite_id = i.id ORDER BY ig.group_id),
           i.created_by, i.created_at, i.expires_at, i.used_at, i.used_by, i.revoked_at, i.revoked_by, i.mailed_at
    FROM auth.signup_invite i ORDER BY i.created_at DESC;
END $$;
REVOKE ALL ON FUNCTION admin.invite_list(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.invite_list(text) TO fgis_app;

CREATE OR REPLACE FUNCTION admin.invite_mailed(p_actor text, p_id bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM auth.require_grantable(p_actor, '{}');
  UPDATE auth.signup_invite SET mailed_at = now() WHERE id = p_id;
END $$;
REVOKE ALL ON FUNCTION admin.invite_mailed(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.invite_mailed(text, bigint) TO fgis_app;

-- ============================================================
-- 6. 通知寄給誰：系統管理者（有 admin_r、使用中、email 確認過）
-- ============================================================
CREATE OR REPLACE FUNCTION auth.notify_recipients()
RETURNS TABLE (username text, display_name text, email text, locale text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT u.username, u.display_name, u.email, u.locale FROM auth.app_user u
  WHERE u.status = 'active' AND u.email IS NOT NULL
    AND 'admin_r' = ANY (auth.user_permissions(u.id))   -- 改壞開關 notify_all_users
  ORDER BY u.id
$$;
REVOKE ALL ON FUNCTION auth.notify_recipients() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.notify_recipients() TO fgis_app;

-- ============================================================
-- 7. 寄信紀錄（不記收件地址）
-- ============================================================
CREATE TABLE IF NOT EXISTS auth.mail_log (
  id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  kind    text NOT NULL CHECK (kind IN ('email_verify', 'application_verify', 'application_new', 'application_approved',
                                        'application_rejected', 'invite', 'password_reset', 'test')),
  ref_id  bigint,                                   -- 帳號、申請或邀請的編號（依種類）
  ok      boolean NOT NULL,
  error   text CHECK (error IS NULL OR length(error) <= 500),
  sent_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS mail_log_sent_ix ON auth.mail_log (sent_at DESC);
COMMENT ON TABLE auth.mail_log IS '寄信紀錄（0125）：種類、對象編號、成功與否；不記收件地址與內容；90 天後由 auth.mail_purge 刪';
REVOKE ALL ON auth.mail_log FROM PUBLIC;
REVOKE ALL ON auth.mail_log FROM fgis_app;

CREATE OR REPLACE FUNCTION auth.mail_log_add(p_kind text, p_ref_id bigint, p_ok boolean, p_error text) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  INSERT INTO auth.mail_log (kind, ref_id, ok, error) VALUES (p_kind, p_ref_id, p_ok, left(p_error, 500))
$$;
REVOKE ALL ON FUNCTION auth.mail_log_add(text, bigint, boolean, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.mail_log_add(text, bigint, boolean, text) TO fgis_app;

CREATE OR REPLACE FUNCTION admin.mail_log(p_actor text, p_limit integer)
RETURNS TABLE (id bigint, kind text, ref_id bigint, ok boolean, error text, sent_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM auth.require_grantable(p_actor, '{}');
  RETURN QUERY SELECT l.id, l.kind, l.ref_id, l.ok, l.error, l.sent_at FROM auth.mail_log l
    ORDER BY l.sent_at DESC, l.id DESC LIMIT LEAST(GREATEST(COALESCE(p_limit, 50), 1), 200);
END $$;
REVOKE ALL ON FUNCTION admin.mail_log(text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.mail_log(text, integer) TO fgis_app;

-- ============================================================
-- 8. 清除（後端每小時呼叫，同 auth.signup_purge）：沒確認的申請 24 小時、用過或過期的連結 30 天、寄信紀錄 90 天
-- ============================================================
CREATE OR REPLACE FUNCTION auth.mail_purge() RETURNS TABLE (applications integer, tokens integer, logs integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE na integer; nt integer; nl integer;
BEGIN
  DELETE FROM auth.signup_application WHERE email_verified_at IS NULL AND email IS NOT NULL AND applied_at < now() - interval '24 hours';
  GET DIAGNOSTICS na = ROW_COUNT;
  DELETE FROM auth.email_token WHERE COALESCE(used_at, expires_at) < now() - interval '30 days';
  GET DIAGNOSTICS nt = ROW_COUNT;
  DELETE FROM auth.mail_log WHERE sent_at < now() - interval '90 days';
  GET DIAGNOSTICS nl = ROW_COUNT;
  RETURN QUERY SELECT na, nt, nl;
END $$;
REVOKE ALL ON FUNCTION auth.mail_purge() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.mail_purge() TO fgis_app;
