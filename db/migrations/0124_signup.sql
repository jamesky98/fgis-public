-- 0124 使用者自己申請帳號、邀請連結（開發期程第 8 項；決策紀錄第 45 條，使用者 2026-11-29 決定）
--
-- 1. 系統參數：公開申請的開關（預設關閉）、待核准的申請上限。
--    改 auth.* 的參數不讓預先做好的圖磚全部重做（0100 起 core.app_setting 任何改動都會全部重做）。
-- 2. 申請另放 auth.signup_application，核准才建帳號：帳號表的每次異動都把整列寫進異動紀錄、後端也沒有刪除帳號的權限，
--    申請直接建成帳號的話，拒絕時個資刪不乾淨（使用者決定「拒絕就刪、30 天沒處理自動刪」）。申請表不寫異動紀錄。
--    帳號名稱在帳號表與申請表之間不能重複（兩邊都擋，同一把 advisory lock）。
-- 3. 邀請：auth.signup_invite（只存權杖的雜湊）＋ auth.signup_invite_group；7 天、一次性、可以作廢；
--    用的時候再檢查一次產生者還是進階管理者、群組的權限產生者都還有。
-- 4. 函式：申請（auth.signup_apply）、登入時查申請中（auth.signup_pending_hash）、後台列出／核准／拒絕、
--    邀請的產生／列出／作廢、查邀請（auth.invite_check）、用邀請建帳號（auth.invite_redeem）、清除（auth.signup_purge）。
--    後端（fgis_app）只能呼叫這些函式，不能直接讀寫兩張表。
--
-- 冒煙測試第 321～325 項；改壞開關 signup_closed_open、signup_cap_open、signup_name_dup、signup_approve_any、
-- invite_reuse、invite_expired_ok、invite_escalate、signup_setting_rebuilds、signup_tables_readable。

SET LOCAL fgis.source = 'seed:0124';
SET LOCAL fgis.reason = '0124 使用者自己申請帳號、邀請連結（決策紀錄第 45 條）';

-- ============================================================
-- 1. 系統參數
-- ============================================================
INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('auth.signup_open', 0, 0, 1, '開關', 'system',
   '公開申請帳號：1＝開放（瀏覽頁的登入對話窗出現「申請帳號」，管理者核准後才能登入）、0＝關閉；邀請連結不受影響'),
  ('auth.signup_pending_max', 20, 1, 200, '件', 'system',
   '待核准的申請最多幾件：滿了就暫停受理新的申請（防機器大量申請）')
ON CONFLICT (key) DO NOTHING;

-- 系統參數表的「全部重做圖磚」（0100 第 7 節）：只改 auth.* 的參數時不重做（和圖磚無關）。
-- 函式放 auth：deploy.sh 的圖磚指紋只比對 pub、tile、core，放這裡部署時不會為了這支函式全部重做一次
-- 以擁有者身分執行（同 tile.trg_dirty）：改參數的人不一定能呼叫 tile.invalidate_all
CREATE OR REPLACE FUNCTION auth.trg_setting_tile_dirty() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp SET jit = off AS $$
DECLARE other boolean;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT EXISTS (SELECT 1 FROM n WHERE n.key NOT LIKE 'auth.%') INTO other;
  ELSIF TG_OP = 'UPDATE' THEN
    SELECT EXISTS (SELECT 1 FROM n WHERE n.key NOT LIKE 'auth.%') OR EXISTS (SELECT 1 FROM o WHERE o.key NOT LIKE 'auth.%') INTO other;
  ELSE
    SELECT EXISTS (SELECT 1 FROM o WHERE o.key NOT LIKE 'auth.%') INTO other;
  END IF;
  IF other THEN   -- 改壞開關 signup_setting_rebuilds
    PERFORM tile.invalidate_all();
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION auth.trg_setting_tile_dirty() FROM PUBLIC;

DROP TRIGGER IF EXISTS t98_tile_dirty ON core.app_setting;
DROP TRIGGER IF EXISTS t98_tile_dirty_i ON core.app_setting;
DROP TRIGGER IF EXISTS t98_tile_dirty_u ON core.app_setting;
DROP TRIGGER IF EXISTS t98_tile_dirty_d ON core.app_setting;
DROP TRIGGER IF EXISTS t98_tile_dirty_t ON core.app_setting;
CREATE TRIGGER t98_tile_dirty_i AFTER INSERT ON core.app_setting REFERENCING NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION auth.trg_setting_tile_dirty();
CREATE TRIGGER t98_tile_dirty_u AFTER UPDATE ON core.app_setting REFERENCING OLD TABLE AS o NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION auth.trg_setting_tile_dirty();
CREATE TRIGGER t98_tile_dirty_d AFTER DELETE ON core.app_setting REFERENCING OLD TABLE AS o
  FOR EACH STATEMENT EXECUTE FUNCTION auth.trg_setting_tile_dirty();
CREATE TRIGGER t98_tile_dirty_t AFTER TRUNCATE ON core.app_setting
  FOR EACH STATEMENT EXECUTE FUNCTION tile.trg_dirty('all');

-- ============================================================
-- 2. 申請、邀請的表
-- ============================================================
CREATE TABLE IF NOT EXISTS auth.signup_application (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  username      text NOT NULL UNIQUE CHECK (username ~ '^[a-z0-9][a-z0-9._-]{2,31}$'),   -- 同 auth.app_user
  display_name  text NOT NULL CHECK (btrim(display_name) <> '' AND length(display_name) <= 50),
  note          text NOT NULL CHECK (btrim(note) <> '' AND length(note) <= 200),
  password_hash text NOT NULL,                     -- argon2id（後端算）；核准時搬進 auth.password_credential
  applied_at    timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE auth.signup_application IS
  '公開申請帳號（0124；決策紀錄第 45 條）：核准才建帳號；拒絕就刪、30 天沒處理由 auth.signup_purge 刪。不寫異動紀錄（個資不留）';
REVOKE ALL ON auth.signup_application FROM PUBLIC;

CREATE TABLE IF NOT EXISTS auth.signup_invite (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  token_hash  bytea NOT NULL UNIQUE CHECK (length(token_hash) = 32),   -- SHA-256；權杖本身只在產生的回應出現一次
  note        text CHECK (note IS NULL OR (btrim(note) <> '' AND length(note) <= 200)),   -- 給誰（管理者自己看）
  created_by  text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  expires_at  timestamptz NOT NULL,
  used_at     timestamptz,
  used_by     text,
  revoked_at  timestamptz,
  revoked_by  text,
  CONSTRAINT signup_invite_used CHECK ((used_at IS NULL) = (used_by IS NULL)),
  CONSTRAINT signup_invite_revoked CHECK ((revoked_at IS NULL) = (revoked_by IS NULL))
);
COMMENT ON TABLE auth.signup_invite IS
  '邀請連結（0124；決策紀錄第 45 條）：7 天、一次性、可以作廢；用過、作廢、過期滿 30 天由 auth.signup_purge 刪';
CREATE TABLE IF NOT EXISTS auth.signup_invite_group (
  invite_id bigint NOT NULL REFERENCES auth.signup_invite (id) ON DELETE CASCADE,
  group_id  bigint NOT NULL REFERENCES auth.user_group (id) ON DELETE CASCADE,
  PRIMARY KEY (invite_id, group_id)
);
REVOKE ALL ON auth.signup_invite, auth.signup_invite_group FROM PUBLIC;
-- 0015 對 auth 設了預設權限（新建的表自動給 fgis_app SELECT、INSERT、UPDATE），FROM PUBLIC 收不回那一份：
-- 不收的話後端能直接讀申請（含密碼雜湊）與邀請（2026-11-29 第一次試跑第 321、324 項抓到）
REVOKE ALL ON auth.signup_application, auth.signup_invite, auth.signup_invite_group FROM fgis_app;

DROP TRIGGER IF EXISTS t90_change_log ON auth.signup_invite;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON auth.signup_invite
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');

-- 帳號名稱在帳號表與申請表之間不能重複：後台建帳號（直接 INSERT auth.app_user）也要擋申請中的名稱
CREATE OR REPLACE FUNCTION auth.trg_username_not_applied() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('fgis.auth.username'));
  IF EXISTS (SELECT 1 FROM auth.signup_application a WHERE a.username = NEW.username) THEN   -- 改壞開關 signup_name_dup
    RAISE EXCEPTION '這個帳號名稱有人申請中：請先處理那件申請' USING ERRCODE = 'unique_violation';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION auth.trg_username_not_applied() FROM PUBLIC;
DROP TRIGGER IF EXISTS t04_username_not_applied ON auth.app_user;
CREATE TRIGGER t04_username_not_applied BEFORE INSERT OR UPDATE OF username ON auth.app_user
  FOR EACH ROW EXECUTE FUNCTION auth.trg_username_not_applied();

-- ============================================================
-- 3. 共用的檢查
-- ============================================================
-- 新帳號的帳號名稱、顯示名稱：格式、沒人用、沒人申請中（呼叫前先拿 advisory lock）
CREATE OR REPLACE FUNCTION auth.signup_name_check(p_username text, p_display text) RETURNS void
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF p_username IS NULL OR p_username !~ '^[a-z0-9][a-z0-9._-]{2,31}$' THEN
    RAISE EXCEPTION '帳號名稱要 3～32 個字元，只能用小寫英文、數字與 . _ -，開頭要是英文或數字' USING ERRCODE = 'check_violation';
  END IF;
  IF p_display IS NULL OR btrim(p_display) = '' OR length(p_display) > 50 THEN
    RAISE EXCEPTION '顯示名稱要填，最多 50 個字' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = p_username)
     OR EXISTS (SELECT 1 FROM auth.signup_application a WHERE a.username = p_username) THEN
    RAISE EXCEPTION '這個帳號名稱已有人使用' USING ERRCODE = 'unique_violation';
  END IF;
END $$;
REVOKE ALL ON FUNCTION auth.signup_name_check(text, text) FROM PUBLIC;

-- 建一個不用改密碼的帳號（核准、用邀請共用）：回傳帳號編號
CREATE OR REPLACE FUNCTION auth.signup_create_user(p_username text, p_display text, p_hash text, p_groups bigint[]) RETURNS bigint
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE uid bigint;
BEGIN
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES (p_username, btrim(p_display), false)
  RETURNING id INTO uid;
  INSERT INTO auth.password_credential (user_id, password_hash) VALUES (uid, p_hash);
  INSERT INTO auth.user_group_member (user_id, group_id) SELECT uid, g FROM unnest(p_groups) g ON CONFLICT DO NOTHING;
  RETURN uid;
END $$;
REVOKE ALL ON FUNCTION auth.signup_create_user(text, text, text, bigint[]) FROM PUBLIC;

-- ============================================================
-- 4. 公開申請
-- ============================================================
CREATE OR REPLACE FUNCTION auth.signup_apply(p_username text, p_display text, p_note text, p_hash text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE cap numeric;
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
  INSERT INTO auth.signup_application (username, display_name, note, password_hash)
  VALUES (p_username, btrim(p_display), btrim(p_note), p_hash);
END $$;
REVOKE ALL ON FUNCTION auth.signup_apply(text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.signup_apply(text, text, text, text) TO fgis_app;

-- 登入時找不到帳號：是不是還在申請中（回傳密碼雜湊，後端比對對了才說「尚待核准」）
CREATE OR REPLACE FUNCTION auth.signup_pending_hash(p_username text) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT password_hash FROM auth.signup_application WHERE username = p_username
$$;
REVOKE ALL ON FUNCTION auth.signup_pending_hash(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.signup_pending_hash(text) TO fgis_app;

-- 前端要不要顯示「申請帳號」
CREATE OR REPLACE FUNCTION auth.signup_is_open() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE((SELECT value FROM core.app_setting WHERE key = 'auth.signup_open'), 0) = 1
$$;
REVOKE ALL ON FUNCTION auth.signup_is_open() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.signup_is_open() TO fgis_app;

-- 後台：待核准的申請（進階管理者）
CREATE OR REPLACE FUNCTION admin.signup_list(p_actor text)
RETURNS TABLE (id bigint, username text, display_name text, note text, applied_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM auth.require_grantable(p_actor, '{}');
  RETURN QUERY SELECT a.id, a.username, a.display_name, a.note, a.applied_at FROM auth.signup_application a ORDER BY a.applied_at;
END $$;
REVOKE ALL ON FUNCTION admin.signup_list(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.signup_list(text) TO fgis_app;

-- 核准：建帳號（檢視者群組、不用改密碼）、刪掉申請；回傳帳號編號
CREATE OR REPLACE FUNCTION admin.signup_approve(p_actor text, p_id bigint) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE a auth.signup_application; gid bigint; uid bigint;
BEGIN
  SELECT id INTO gid FROM auth.user_group WHERE code = 'viewer';
  -- 核准的人要是進階管理者、而且有檢視者群組給的權限（同改別人帳號的規則）
  PERFORM auth.require_grantable(p_actor, ARRAY(SELECT gp.permission FROM auth.group_permission gp WHERE gp.group_id = gid));   -- 改壞開關 signup_approve_any
  PERFORM pg_advisory_xact_lock(hashtext('fgis.auth.username'));
  SELECT * INTO a FROM auth.signup_application WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION '找不到這件申請（可能已經處理過）' USING ERRCODE = 'no_data_found';
  END IF;
  DELETE FROM auth.signup_application WHERE id = p_id;   -- 先刪：建帳號的觸發器會擋申請中的名稱
  PERFORM set_config('fgis.reason', '核准帳號申請', true);
  uid := auth.signup_create_user(a.username, a.display_name, a.password_hash, ARRAY[gid]);
  RETURN uid;
END $$;
REVOKE ALL ON FUNCTION admin.signup_approve(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.signup_approve(text, bigint) TO fgis_app;

-- 拒絕：刪掉申請；異動紀錄只記誰在何時拒絕了哪個帳號名稱
CREATE OR REPLACE FUNCTION admin.signup_reject(p_actor text, p_id bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE n text;
BEGIN
  PERFORM auth.require_grantable(p_actor, '{}');
  DELETE FROM auth.signup_application WHERE id = p_id RETURNING username INTO n;
  IF n IS NULL THEN
    RAISE EXCEPTION '找不到這件申請（可能已經處理過）' USING ERRCODE = 'no_data_found';
  END IF;
  INSERT INTO core.change_log (table_name, row_key, op, changed_by, source, reason)
  VALUES ('auth.signup_application', jsonb_build_object('username', n), 'D', p_actor, core.current_src(), '拒絕帳號申請');
END $$;
REVOKE ALL ON FUNCTION admin.signup_reject(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.signup_reject(text, bigint) TO fgis_app;

-- ============================================================
-- 5. 邀請連結
-- ============================================================
CREATE OR REPLACE FUNCTION admin.invite_create(p_actor text, p_token_hash bytea, p_groups bigint[], p_note text)
RETURNS TABLE (id bigint, expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE iid bigint; exp timestamptz := now() + interval '7 days';
BEGIN
  IF COALESCE(cardinality(p_groups), 0) = 0 THEN
    RAISE EXCEPTION '邀請至少要選一個群組' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM unnest(p_groups) x WHERE x NOT IN (SELECT g.id FROM auth.user_group g)) THEN
    RAISE EXCEPTION '找不到這個群組' USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM auth.require_grantable(p_actor, ARRAY(SELECT gp.permission FROM auth.group_permission gp WHERE gp.group_id = ANY (p_groups)));
  INSERT INTO auth.signup_invite (token_hash, note, created_by, expires_at)
  VALUES (p_token_hash, NULLIF(btrim(p_note), ''), p_actor, exp) RETURNING signup_invite.id INTO iid;
  INSERT INTO auth.signup_invite_group (invite_id, group_id) SELECT iid, x FROM unnest(p_groups) x ON CONFLICT DO NOTHING;
  RETURN QUERY SELECT iid, exp;
END $$;
REVOKE ALL ON FUNCTION admin.invite_create(text, bytea, bigint[], text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.invite_create(text, bytea, bigint[], text) TO fgis_app;

CREATE OR REPLACE FUNCTION admin.invite_list(p_actor text)
RETURNS TABLE (id bigint, note text, group_ids bigint[], created_by text, created_at timestamptz, expires_at timestamptz,
               used_at timestamptz, used_by text, revoked_at timestamptz, revoked_by text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM auth.require_grantable(p_actor, '{}');
  RETURN QUERY
    SELECT i.id, i.note, ARRAY(SELECT ig.group_id FROM auth.signup_invite_group ig WHERE ig.invite_id = i.id ORDER BY ig.group_id),
           i.created_by, i.created_at, i.expires_at, i.used_at, i.used_by, i.revoked_at, i.revoked_by
    FROM auth.signup_invite i ORDER BY i.created_at DESC;
END $$;
REVOKE ALL ON FUNCTION admin.invite_list(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.invite_list(text) TO fgis_app;

CREATE OR REPLACE FUNCTION admin.invite_revoke(p_actor text, p_id bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM auth.require_grantable(p_actor, '{}');
  UPDATE auth.signup_invite SET revoked_at = now(), revoked_by = p_actor WHERE id = p_id AND used_at IS NULL AND revoked_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION '這個邀請已經用過或作廢了' USING ERRCODE = 'no_data_found';
  END IF;
END $$;
REVOKE ALL ON FUNCTION admin.invite_revoke(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.invite_revoke(text, bigint) TO fgis_app;

-- 還能用的邀請（沒過期、沒用過、沒作廢）；不能用就回 0 列
CREATE OR REPLACE FUNCTION auth.invite_usable(p_token_hash bytea) RETURNS auth.signup_invite
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT i.* FROM auth.signup_invite i
  WHERE i.token_hash = p_token_hash AND i.used_at IS NULL AND i.revoked_at IS NULL
    AND i.expires_at > now()   -- 改壞開關 invite_expired_ok
$$;
REVOKE ALL ON FUNCTION auth.invite_usable(bytea) FROM PUBLIC;

-- 打開邀請連結時：還能不能用、到期時間、會給的群組（名稱給畫面看）
CREATE OR REPLACE FUNCTION auth.invite_check(p_token_hash bytea)
RETURNS TABLE (expires_at timestamptz, groups jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT i.expires_at,
         COALESCE((SELECT jsonb_agg(jsonb_build_object('code', g.code, 'name', g.name_zh, 'nameEn', g.name_en) ORDER BY g.id)
                   FROM auth.signup_invite_group ig JOIN auth.user_group g ON g.id = ig.group_id WHERE ig.invite_id = i.id), '[]')
  FROM auth.invite_usable(p_token_hash) i WHERE i.id IS NOT NULL
$$;
REVOKE ALL ON FUNCTION auth.invite_check(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.invite_check(bytea) TO fgis_app;

-- 用邀請建帳號：回傳帳號編號
CREATE OR REPLACE FUNCTION auth.invite_redeem(p_token_hash bytea, p_username text, p_display text, p_hash text) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE i auth.signup_invite; grp bigint[]; uid bigint;
BEGIN
  SELECT * INTO i FROM auth.signup_invite x WHERE x.token_hash = p_token_hash FOR UPDATE;
  IF i.id IS NULL OR (SELECT u.id FROM auth.invite_usable(p_token_hash) u) IS NULL THEN   -- 改壞開關 invite_reuse
    RAISE EXCEPTION '這個邀請連結已經失效（過期、用過或作廢）' USING ERRCODE = 'check_violation';
  END IF;
  grp := ARRAY(SELECT ig.group_id FROM auth.signup_invite_group ig WHERE ig.invite_id = i.id);
  IF cardinality(grp) = 0 THEN
    RAISE EXCEPTION '這個邀請連結已經失效（過期、用過或作廢）' USING ERRCODE = 'check_violation';
  END IF;
  -- 產生者現在還要是進階管理者、群組的權限他都還有（產生之後被降級或停用，邀請跟著失效）
  BEGIN
    PERFORM auth.require_grantable(i.created_by, ARRAY(SELECT gp.permission FROM auth.group_permission gp WHERE gp.group_id = ANY (grp)));   -- 改壞開關 invite_escalate
  EXCEPTION WHEN check_violation THEN
    RAISE EXCEPTION '這個邀請連結已經失效（過期、用過或作廢）' USING ERRCODE = 'check_violation';
  END;
  PERFORM pg_advisory_xact_lock(hashtext('fgis.auth.username'));
  PERFORM auth.signup_name_check(p_username, p_display);
  PERFORM set_config('fgis.user', p_username, true);
  PERFORM set_config('fgis.reason', format('用 %s 的邀請建立帳號', i.created_by), true);
  uid := auth.signup_create_user(p_username, p_display, p_hash, grp);
  UPDATE auth.signup_invite SET used_at = now(), used_by = p_username WHERE id = i.id;
  RETURN uid;
END $$;
REVOKE ALL ON FUNCTION auth.invite_redeem(bytea, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.invite_redeem(bytea, text, text, text) TO fgis_app;

-- ============================================================
-- 6. 清除：30 天沒處理的申請；用過、作廢、過期滿 30 天的邀請（後端每小時呼叫）
-- ============================================================
CREATE OR REPLACE FUNCTION auth.signup_purge() RETURNS TABLE (applications integer, invites integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE na integer; ni integer;
BEGIN
  DELETE FROM auth.signup_application WHERE applied_at < now() - interval '30 days';
  GET DIAGNOSTICS na = ROW_COUNT;
  PERFORM set_config('fgis.reason', '清除用過、作廢或過期滿 30 天的邀請', true);
  DELETE FROM auth.signup_invite WHERE COALESCE(used_at, revoked_at, expires_at) < now() - interval '30 days';
  GET DIAGNOSTICS ni = ROW_COUNT;
  RETURN QUERY SELECT na, ni;
END $$;
REVOKE ALL ON FUNCTION auth.signup_purge() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.signup_purge() TO fgis_app;
