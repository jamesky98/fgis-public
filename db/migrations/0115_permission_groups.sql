-- 0115 權限與群組（開發期程第 7 項 P1；決策紀錄第 44 條，使用者 2026-11-25 決定）
--
-- 1. auth.permission：八種權限（view、view_r、edit、edit_r、review、review_r、admin、admin_r；_r＝可處理機敏或受限的）。
-- 2. auth.user_group、auth.group_permission、auth.user_group_member：權限給群組、帳號加入群組（可以好幾個）；有效權限＝所屬群組的聯集。
-- 3. auth.expand_permissions：隱含關係只寫這裡（使用者決定「只含兩條」）：
--    ① 進階包含同一種的一般（edit_r → edit）；② 編輯、審查、管理包含同一級的檢視（edit → view、edit_r → view_r）。
--    管理不含編輯、審查不含編輯。auth.user_permissions(帳號 id)：一個帳號的有效權限（nginx、後端、前端都問它）。
-- 4. 內建四個群組（不能刪、權限不能改）：檢視者（view）、編輯者（edit）、管理者（edit、admin，同原本的管理者角色）、
--    系統管理者（全部八種）。現有帳號照原本的角色放進去：viewer → 檢視者、editor → 編輯者、admin → 系統管理者
--    （帳號與群組只有進階管理者能管，原本的管理者要能繼續管帳號）。之後 auth.app_user.role 拿掉，權限只看群組。
-- 5. 保護規則：不能停用自己；至少要留一個使用中、有進階管理權限的帳號（交易結束時檢查，帳號、群組成員、群組權限改動都算）。
-- 6. admin.groups、admin.save_group、admin.delete_group、admin.set_user_groups：只有進階管理者能用；
--    不能給出比自己多的權限（群組的權限、放進或拿出的群組都要是自己全部擁有的）；不能拿掉自己的進階管理權限。
--    後端（fgis_app）對這三張表只能讀，寫入一律經由這些函式。admin.check_manage_user：改別人的帳號（停用、重設密碼）前，對方的權限要是自己都有的。
--
-- 冒煙測試第 296～300 項；改壞開關 perm_no_expand、perm_escalation_open、perm_keep_admin_off、perm_app_write、perm_manage_over。

SET LOCAL fgis.source = 'seed:0115';
SET LOCAL fgis.reason = '0115 權限與群組（決策紀錄第 44 條 P1）';

-- ============================================================
-- 1. 權限
-- ============================================================
CREATE TABLE IF NOT EXISTS auth.permission (
  code       text PRIMARY KEY CHECK (code IN ('view', 'view_r', 'edit', 'edit_r', 'review', 'review_r', 'admin', 'admin_r')),
  name_zh    text NOT NULL,
  name_en    text NOT NULL,
  sort_order integer NOT NULL
);
COMMENT ON TABLE auth.permission IS '八種權限（0115；決策紀錄第 44 條）：_r＝可處理機敏或受限的；隱含關係在 auth.expand_permissions';
INSERT INTO auth.permission (code, name_zh, name_en, sort_order) VALUES
  ('view',     '一般檢視者', 'Viewer',            10),
  ('view_r',   '進階檢視者', 'Advanced viewer',   20),
  ('edit',     '一般編輯者', 'Editor',            30),
  ('edit_r',   '進階編輯者', 'Advanced editor',   40),
  ('review',   '一般審查者', 'Reviewer',          50),
  ('review_r', '進階審查者', 'Advanced reviewer', 60),
  ('admin',    '一般管理者', 'Administrator',     70),
  ('admin_r',  '進階管理者', 'Advanced administrator', 80)
ON CONFLICT (code) DO UPDATE SET name_zh = EXCLUDED.name_zh, name_en = EXCLUDED.name_en, sort_order = EXCLUDED.sort_order;

-- ============================================================
-- 2. 群組
-- ============================================================
CREATE TABLE IF NOT EXISTS auth.user_group (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code       text NOT NULL UNIQUE CHECK (code ~ '^[a-z][a-z0-9_]{1,29}$'),
  name_zh    text NOT NULL CHECK (btrim(name_zh) <> '' AND length(name_zh) <= 30),
  name_en    text CHECK (name_en IS NULL OR (btrim(name_en) <> '' AND length(name_en) <= 60)),
  note       text CHECK (note IS NULL OR length(note) <= 200),
  builtin    boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  created_by text,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text
);
COMMENT ON TABLE auth.user_group IS '群組（0115）：權限給群組、帳號加入群組；內建四個（builtin）不能刪、權限不能改';

CREATE TABLE IF NOT EXISTS auth.group_permission (
  group_id   bigint NOT NULL REFERENCES auth.user_group (id) ON DELETE CASCADE,
  permission text NOT NULL REFERENCES auth.permission (code),
  PRIMARY KEY (group_id, permission)
);
CREATE TABLE IF NOT EXISTS auth.user_group_member (
  user_id  bigint NOT NULL REFERENCES auth.app_user (id) ON DELETE CASCADE,
  group_id bigint NOT NULL REFERENCES auth.user_group (id) ON DELETE CASCADE,
  PRIMARY KEY (user_id, group_id)
);
CREATE INDEX IF NOT EXISTS user_group_member_group_idx ON auth.user_group_member (group_id);

DROP TRIGGER IF EXISTS t10_touch ON auth.user_group;
CREATE TRIGGER t10_touch BEFORE INSERT OR UPDATE ON auth.user_group
  FOR EACH ROW EXECUTE FUNCTION auth.trg_touch_user();
DROP TRIGGER IF EXISTS t90_change_log ON auth.user_group;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON auth.user_group
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');
DROP TRIGGER IF EXISTS t90_change_log ON auth.group_permission;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON auth.group_permission
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('group_id', 'permission');
DROP TRIGGER IF EXISTS t90_change_log ON auth.user_group_member;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON auth.user_group_member
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('user_id', 'group_id');

-- ============================================================
-- 3. 有效權限（隱含關係只寫這裡）
-- ============================================================
CREATE OR REPLACE FUNCTION auth.expand_permissions(p text[]) RETURNS text[]
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
  -- ① 進階含同一種的一般：x_r → x；② 編輯、審查、管理含同一級的檢視：edit|review|admin → view、edit_r|review_r|admin_r → view_r
  WITH s AS (SELECT DISTINCT x FROM unnest(COALESCE(p, '{}')) x),
  e AS (
    SELECT x FROM s
    UNION SELECT left(x, length(x) - 2) FROM s WHERE x LIKE '%\_r'   -- 改壞開關 perm_no_expand
    UNION SELECT 'view' FROM s WHERE x IN ('edit', 'review', 'admin', 'edit_r', 'review_r', 'admin_r')
    UNION SELECT 'view_r' FROM s WHERE x IN ('edit_r', 'review_r', 'admin_r')
  )
  SELECT COALESCE(array_agg(x ORDER BY x), '{}') FROM e
$$;
REVOKE ALL ON FUNCTION auth.expand_permissions(text[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.expand_permissions(text[]) TO fgis_app;

CREATE OR REPLACE FUNCTION auth.user_permissions(p_user bigint) RETURNS text[]
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT auth.expand_permissions(ARRAY(
    SELECT gp.permission FROM auth.user_group_member m JOIN auth.group_permission gp ON gp.group_id = m.group_id
    WHERE m.user_id = p_user))
$$;
REVOKE ALL ON FUNCTION auth.user_permissions(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.user_permissions(bigint) TO fgis_app;

-- ============================================================
-- 4. 內建群組與現有帳號的搬移
-- ============================================================
INSERT INTO auth.user_group (code, name_zh, name_en, builtin, note) VALUES
  ('viewer',   '檢視者',     'Viewers',               true, '原本的檢視者角色'),
  ('editor',   '編輯者',     'Editors',               true, '原本的編輯者角色'),
  ('admin',    '管理者',     'Administrators',        true, '原本的管理者角色（不含帳號與群組管理）'),
  ('sysadmin', '系統管理者', 'System administrators', true, '全部八種權限')
ON CONFLICT (code) DO NOTHING;
INSERT INTO auth.group_permission (group_id, permission)
SELECT g.id, p FROM auth.user_group g
CROSS JOIN LATERAL unnest(CASE g.code
  WHEN 'viewer' THEN ARRAY['view']
  WHEN 'editor' THEN ARRAY['edit']
  WHEN 'admin' THEN ARRAY['edit', 'admin']
  WHEN 'sysadmin' THEN ARRAY['view', 'view_r', 'edit', 'edit_r', 'review', 'review_r', 'admin', 'admin_r'] END) p
WHERE g.builtin
ON CONFLICT DO NOTHING;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'auth' AND table_name = 'app_user' AND column_name = 'role') THEN
    INSERT INTO auth.user_group_member (user_id, group_id)
    SELECT u.id, g.id FROM auth.app_user u
    JOIN auth.user_group g ON g.code = CASE u.role WHEN 'viewer' THEN 'viewer' WHEN 'editor' THEN 'editor' ELSE 'sysadmin' END
    ON CONFLICT DO NOTHING;
  END IF;
END $$;

-- ============================================================
-- 5. 保護規則
-- ============================================================
-- 不能停用自己（原本 0023 的 t05_admin_guard 看 role 欄位，role 拿掉後改成這一支）
CREATE OR REPLACE FUNCTION auth.trg_admin_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF OLD.status = 'active' AND NEW.status <> 'active' AND current_setting('fgis.user', true) = OLD.username THEN
    RAISE EXCEPTION '不能停用自己的帳號' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION auth.trg_admin_guard() FROM PUBLIC;

-- 至少留一個使用中、有進階管理權限的帳號：交易結束時檢查（帳號停用、群組成員、群組權限的改動都可能讓它變成零）
CREATE OR REPLACE FUNCTION auth.trg_keep_admin() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.app_user u WHERE u.status = 'active' AND 'admin_r' = ANY (auth.user_permissions(u.id))) THEN
    RAISE EXCEPTION '至少要留一個使用中、有進階管理權限的帳號' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION auth.trg_keep_admin() FROM PUBLIC;

DROP TRIGGER IF EXISTS t95_keep_admin ON auth.app_user;
CREATE CONSTRAINT TRIGGER t95_keep_admin AFTER UPDATE OF status ON auth.app_user
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION auth.trg_keep_admin();   -- 改壞開關 perm_keep_admin_off
DROP TRIGGER IF EXISTS t95_keep_admin ON auth.user_group_member;
CREATE CONSTRAINT TRIGGER t95_keep_admin AFTER DELETE OR UPDATE ON auth.user_group_member
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION auth.trg_keep_admin();
DROP TRIGGER IF EXISTS t95_keep_admin ON auth.group_permission;
CREATE CONSTRAINT TRIGGER t95_keep_admin AFTER DELETE OR UPDATE ON auth.group_permission
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION auth.trg_keep_admin();

-- 權限只看群組：role 欄位拿掉（之前的資料已經搬進群組）
ALTER TABLE auth.app_user DROP COLUMN IF EXISTS role;

-- ============================================================
-- 6. 後台的群組管理（只有進階管理者；不能給出比自己多的權限）
-- ============================================================
-- 呼叫者的有效權限；不是使用中的帳號回空陣列
CREATE OR REPLACE FUNCTION auth.actor_permissions(p_actor text) RETURNS text[]
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE((SELECT auth.user_permissions(u.id) FROM auth.app_user u WHERE u.username = p_actor AND u.status = 'active'), '{}')
$$;
REVOKE ALL ON FUNCTION auth.actor_permissions(text) FROM PUBLIC;

-- 進階管理者才能用；p_need 的權限（展開後）都要是自己有的
CREATE OR REPLACE FUNCTION auth.require_grantable(p_actor text, p_need text[]) RETURNS void
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE mine text[] := auth.actor_permissions(p_actor);
BEGIN
  IF NOT 'admin_r' = ANY (mine) THEN
    RAISE EXCEPTION '帳號與群組只有進階管理者能管理' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT auth.expand_permissions(p_need) <@ mine THEN   -- 改壞開關 perm_escalation_open
    RAISE EXCEPTION '不能給出比自己多的權限' USING ERRCODE = 'check_violation';
  END IF;
END $$;
REVOKE ALL ON FUNCTION auth.require_grantable(text, text[]) FROM PUBLIC;

-- 群組清單：權限（直接給的）、成員數
CREATE OR REPLACE FUNCTION admin.groups()
RETURNS TABLE (id bigint, code text, name_zh text, name_en text, note text, builtin boolean, permissions text[], members bigint,
               updated_at timestamptz, updated_by text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT g.id, g.code, g.name_zh, g.name_en, g.note, g.builtin,
         COALESCE((SELECT array_agg(gp.permission ORDER BY p.sort_order) FROM auth.group_permission gp JOIN auth.permission p ON p.code = gp.permission
                   WHERE gp.group_id = g.id), '{}'),
         (SELECT count(*) FROM auth.user_group_member m WHERE m.group_id = g.id),
         g.updated_at, g.updated_by
  FROM auth.user_group g
  ORDER BY g.builtin DESC, g.id
$$;
REVOKE ALL ON FUNCTION admin.groups() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.groups() TO fgis_app;

-- 新增（p_id NULL）或修改群組；內建群組不能改。回群組 id
CREATE OR REPLACE FUNCTION admin.save_group(p_actor text, p_id bigint, p_code text, p_name_zh text, p_name_en text, p_note text, p_perms text[])
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE gid bigint := p_id; old_perms text[];
BEGIN
  IF EXISTS (SELECT 1 FROM unnest(COALESCE(p_perms, '{}')) x WHERE x NOT IN (SELECT code FROM auth.permission)) THEN
    RAISE EXCEPTION '沒有這種權限' USING ERRCODE = 'check_violation';
  END IF;
  IF gid IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM auth.user_group WHERE id = gid) THEN
      RAISE EXCEPTION '找不到這個群組' USING ERRCODE = 'no_data_found';
    END IF;
    IF (SELECT builtin FROM auth.user_group WHERE id = gid) THEN
      RAISE EXCEPTION '內建的群組不能修改' USING ERRCODE = 'check_violation';
    END IF;
    old_perms := ARRAY(SELECT permission FROM auth.group_permission WHERE group_id = gid);
  END IF;
  -- 新的與原本的權限都要是自己有的（拿掉自己沒有的權限也算越權）
  PERFORM auth.require_grantable(p_actor, COALESCE(p_perms, '{}') || COALESCE(old_perms, '{}'));
  IF gid IS NULL THEN
    INSERT INTO auth.user_group (code, name_zh, name_en, note) VALUES (p_code, btrim(p_name_zh), NULLIF(btrim(p_name_en), ''), NULLIF(btrim(p_note), ''))
    RETURNING id INTO gid;
  ELSE
    UPDATE auth.user_group SET name_zh = btrim(p_name_zh), name_en = NULLIF(btrim(p_name_en), ''), note = NULLIF(btrim(p_note), '') WHERE id = gid;
    DELETE FROM auth.group_permission WHERE group_id = gid AND NOT permission = ANY (COALESCE(p_perms, '{}'));
  END IF;
  INSERT INTO auth.group_permission (group_id, permission) SELECT gid, x FROM unnest(COALESCE(p_perms, '{}')) x ON CONFLICT DO NOTHING;
  IF NOT 'admin_r' = ANY (auth.actor_permissions(p_actor)) THEN
    RAISE EXCEPTION '不能拿掉自己的進階管理權限' USING ERRCODE = 'check_violation';
  END IF;
  RETURN gid;
END $$;
REVOKE ALL ON FUNCTION admin.save_group(text, bigint, text, text, text, text, text[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.save_group(text, bigint, text, text, text, text, text[]) TO fgis_app;

-- 刪群組（內建的不能刪）；成員一起拿掉
CREATE OR REPLACE FUNCTION admin.delete_group(p_actor text, p_id bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.user_group WHERE id = p_id) THEN
    RAISE EXCEPTION '找不到這個群組' USING ERRCODE = 'no_data_found';
  END IF;
  IF (SELECT builtin FROM auth.user_group WHERE id = p_id) THEN
    RAISE EXCEPTION '內建的群組不能刪除' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM auth.require_grantable(p_actor, ARRAY(SELECT permission FROM auth.group_permission WHERE group_id = p_id));
  DELETE FROM auth.user_group WHERE id = p_id;
  IF NOT 'admin_r' = ANY (auth.actor_permissions(p_actor)) THEN
    RAISE EXCEPTION '不能拿掉自己的進階管理權限' USING ERRCODE = 'check_violation';
  END IF;
END $$;
REVOKE ALL ON FUNCTION admin.delete_group(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.delete_group(text, bigint) TO fgis_app;

-- 帳號的群組整組換掉；放進與拿出的群組，權限都要是自己有的
CREATE OR REPLACE FUNCTION admin.set_user_groups(p_actor text, p_user bigint, p_groups bigint[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE changed bigint[];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.app_user WHERE id = p_user) THEN
    RAISE EXCEPTION '找不到這個帳號' USING ERRCODE = 'no_data_found';
  END IF;
  IF EXISTS (SELECT 1 FROM unnest(COALESCE(p_groups, '{}')) x WHERE x NOT IN (SELECT id FROM auth.user_group)) THEN
    RAISE EXCEPTION '找不到這個群組' USING ERRCODE = 'no_data_found';
  END IF;
  -- 有變動的群組（新加的、拿掉的）
  changed := ARRAY(
    (SELECT x FROM unnest(COALESCE(p_groups, '{}')) x EXCEPT SELECT group_id FROM auth.user_group_member WHERE user_id = p_user)
    UNION
    (SELECT group_id FROM auth.user_group_member WHERE user_id = p_user EXCEPT SELECT x FROM unnest(COALESCE(p_groups, '{}')) x));
  PERFORM auth.require_grantable(p_actor, ARRAY(SELECT gp.permission FROM auth.group_permission gp WHERE gp.group_id = ANY (changed)));
  DELETE FROM auth.user_group_member WHERE user_id = p_user AND NOT group_id = ANY (COALESCE(p_groups, '{}'));
  INSERT INTO auth.user_group_member (user_id, group_id) SELECT p_user, x FROM unnest(COALESCE(p_groups, '{}')) x ON CONFLICT DO NOTHING;
  IF NOT 'admin_r' = ANY (auth.actor_permissions(p_actor)) THEN
    RAISE EXCEPTION '不能拿掉自己的進階管理權限' USING ERRCODE = 'check_violation';
  END IF;
END $$;
REVOKE ALL ON FUNCTION admin.set_user_groups(text, bigint, bigint[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.set_user_groups(text, bigint, bigint[]) TO fgis_app;

-- 改別人的帳號（名稱、停用、重設密碼）之前：對方的權限都要是自己有的。
-- 重設密碼時臨時密碼是給操作的人看的，替權限比自己多的帳號重設，等於拿到那些權限（後端在同一個交易裡先呼叫這支）
CREATE OR REPLACE FUNCTION admin.check_manage_user(p_actor text, p_user bigint) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.app_user WHERE id = p_user) THEN
    RAISE EXCEPTION '找不到這個帳號' USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM auth.require_grantable(p_actor, auth.user_permissions(p_user));   -- 改壞開關 perm_manage_over
END $$;
REVOKE ALL ON FUNCTION admin.check_manage_user(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.check_manage_user(text, bigint) TO fgis_app;

-- 建帳號的命令列工具（backend/src/cli/create-user.ts；第一個管理者、後台進不去時用）：它以 fgis_app 連線，
-- 沒有登入者可以當 admin.set_user_groups 的呼叫者。只能替「還沒有任何群組」的帳號（剛建好的）指定一個群組。
-- 不另外防後端：fgis_app 本來就能寫 auth.session（後端被入侵就能冒用任何帳號），資料庫這層的檢查是防程式寫錯
CREATE OR REPLACE FUNCTION auth.cli_set_group(p_username text, p_group_code text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE uid bigint; gid bigint;
BEGIN
  SELECT id INTO uid FROM auth.app_user WHERE username = p_username;
  SELECT id INTO gid FROM auth.user_group WHERE code = p_group_code;
  IF uid IS NULL OR gid IS NULL THEN
    RAISE EXCEPTION '找不到帳號或群組' USING ERRCODE = 'no_data_found';
  END IF;
  IF EXISTS (SELECT 1 FROM auth.user_group_member WHERE user_id = uid) THEN
    RAISE EXCEPTION '這個帳號已經有群組：請在後台改' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (uid, gid);
END $$;
REVOKE ALL ON FUNCTION auth.cli_set_group(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.cli_set_group(text, text) TO fgis_app;

-- ============================================================
-- 7. 後端的權限：三張表只能讀（auth 的預設權限會給 INSERT、UPDATE，這裡收回），寫入經由上面的函式
-- ============================================================
GRANT SELECT ON auth.permission, auth.user_group, auth.group_permission, auth.user_group_member TO fgis_app;
REVOKE INSERT, UPDATE, DELETE ON auth.permission, auth.user_group, auth.group_permission, auth.user_group_member FROM fgis_app;   -- 改壞開關 perm_app_write
