-- 0126 申請、邀請建出來的帳號記下介面語言（決策紀錄第 46 條第 8 點「信件語言照收件人帳號的介面語言」的補強）
--
-- 症狀（2026-11-29 實機測試）：用英文介面申請的 mail-a，確認信、核准通知是英文（照申請時的語言），
-- 核准後寄給它的重設密碼信卻是繁中——帳號的 auth.app_user.locale 是 NULL（只有登入後自己在選單換語言才會寫），寄信退回繁中。
--
-- 1. 建帳號的共用函式 auth.signup_create_user 多一個參數：介面語言（不合 core.ui_locale_ok 的當沒給）。
-- 2. 核准（admin.signup_approve）帶申請時的語言（auth.signup_application.locale，0125 起有）。
-- 3. 用邀請建帳號（auth.invite_redeem）多一個參數：當時的介面語言（後端從前端送來的 locale 帶進來）；舊的 4 個參數拿掉。
-- 已經建好的帳號不補（申請已刪，查不到當時的語言）；登入後在選單換一次語言就會記下。
--
-- 冒煙測試第 322、323 項加「帳號的語言」；改壞開關 account_locale_dropped（兩項都應 FAIL）。

SET LOCAL fgis.source = 'seed:0126';
SET LOCAL fgis.reason = '0126 申請、邀請建的帳號記下介面語言';

-- 1. 建帳號（申請核准、邀請共用）
CREATE OR REPLACE FUNCTION auth.signup_create_user(p_username text, p_display text, p_hash text, p_groups bigint[], p_locale text) RETURNS bigint
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE uid bigint;
BEGIN
  INSERT INTO auth.app_user (username, display_name, must_change_password, locale)
  VALUES (p_username, btrim(p_display), false, CASE WHEN core.ui_locale_ok(p_locale) THEN p_locale END)   -- 改壞開關 account_locale_dropped
  RETURNING id INTO uid;
  INSERT INTO auth.password_credential (user_id, password_hash) VALUES (uid, p_hash);
  INSERT INTO auth.user_group_member (user_id, group_id) SELECT uid, g FROM unnest(p_groups) g ON CONFLICT DO NOTHING;
  RETURN uid;
END $$;
REVOKE ALL ON FUNCTION auth.signup_create_user(text, text, text, bigint[], text) FROM PUBLIC;
DROP FUNCTION IF EXISTS auth.signup_create_user(text, text, text, bigint[]);

-- 2. 核准（0125 的定義，只改建帳號那一行）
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
  uid := auth.signup_create_user(a.username, a.display_name, a.password_hash, ARRAY[gid], a.locale);
  BEGIN
    UPDATE auth.app_user u SET email = a.email WHERE u.id = uid;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION '這個 email 已有其他帳號使用：請拒絕這件申請' USING ERRCODE = 'unique_violation';
  END;
  RETURN QUERY SELECT uid, a.username, a.display_name, a.email, a.locale;
END $$;

-- 3. 用邀請建帳號（0124 的定義，加介面語言）
DROP FUNCTION IF EXISTS auth.invite_redeem(bytea, text, text, text);
CREATE OR REPLACE FUNCTION auth.invite_redeem(p_token_hash bytea, p_username text, p_display text, p_hash text, p_locale text) RETURNS bigint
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
  uid := auth.signup_create_user(p_username, p_display, p_hash, grp, p_locale);
  UPDATE auth.signup_invite SET used_at = now(), used_by = p_username WHERE id = i.id;
  RETURN uid;
END $$;
REVOKE ALL ON FUNCTION auth.invite_redeem(bytea, text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.invite_redeem(bytea, text, text, text, text) TO fgis_app;
