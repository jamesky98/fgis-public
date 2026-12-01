-- 0015 帳號與登入（決策紀錄第 15 條，第 1 階段：認證核心）
--
-- 角色：viewer（檢視者：查詢屬性）、editor（編輯者：另可編輯圖徵）、admin（管理者：另可管帳號與後台設定）。訪客不登入。
-- 試作用系統自己的帳號密碼；auth.external_identity 預留外部帳號（Google／Microsoft 等 OIDC），試作只建表不使用。
--
-- 資料表分開的理由：
--   - password_credential 與 app_user 分開：外部帳號登入的人可以沒有密碼；密碼雜湊不進異動紀錄。
--   - login_state 與 app_user 分開：失敗次數、最後登入時間每次登入都會變，放在 app_user 會讓帳號的異動紀錄被登入淹沒。
--   - session 只存權杖的雜湊（SHA-256），資料庫外洩也拿不到可用的 cookie。
--
-- 後端以專用角色 fgis_app 連線：只能讀寫 auth，並能寫入 core.change_log（觸發器以呼叫者身分執行，app_user 的異動紀錄要寫得進去）。
-- fgis_app 的密碼不在這裡設：部署時由 deploy.sh 依 .env 的 FGIS_APP_DB_PASSWORD 設定（每次部署都設，改 .env 會同步）。
--
-- 審查（2026-10-09）後的規則：
--   - 帳號不刪除，只能停用（使用者決定）：fgis_app 對 app_user 等表沒有 DELETE；只有 session 可以刪（登出、清理過期）。
--     帳號名稱寫在 core.*.updated_by、change_log.changed_by，刪了再建同名帳號，舊紀錄會指到另一個人。
--   - 改密碼要留下「誰、何時」（使用者決定）：password_credential 的觸發器只記 user_id 與時間，不記雜湊。
--   - 已知風險（使用者決定第 2 階段再收緊）：fgis_app 有 core.change_log 的 INSERT，後端被入侵時可以偽造任何表的異動紀錄
--     （不能改、不能刪既有紀錄）。不能直接把 core.trg_change_log 改成 SECURITY DEFINER——keys 模式的 superuser 判斷會失效。

SET LOCAL fgis.source = 'seed:0015';
SET LOCAL fgis.reason = '0015 帳號與登入（決策紀錄第 15 條）';

-- ============================================================
-- 1. 後端用的資料庫角色
-- ============================================================
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'fgis_app') THEN
    CREATE ROLE fgis_app LOGIN;   -- 沒有密碼前無法登入
  END IF;
END $$;
-- 角色若事先存在（例如測試時手動建過），屬性一律修正成最小權限
ALTER ROLE fgis_app NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS LOGIN;

CREATE SCHEMA IF NOT EXISTS auth;

-- ============================================================
-- 2. 資料表
-- ============================================================
CREATE TABLE IF NOT EXISTS auth.app_user (
  id                   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  username             text NOT NULL UNIQUE CHECK (username ~ '^[a-z0-9][a-z0-9._-]{2,31}$'),  -- 一律小寫
  display_name         text NOT NULL CHECK (btrim(display_name) <> ''),
  role                 text NOT NULL CHECK (role IN ('viewer', 'editor', 'admin')),
  status               text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'disabled')),
  must_change_password boolean NOT NULL DEFAULT true,   -- 管理者建立或重設密碼後為 true；改密碼前除了改密碼什麼都不能做
  created_at           timestamptz NOT NULL DEFAULT now(),
  created_by           text,
  updated_at           timestamptz NOT NULL DEFAULT now(),
  updated_by           text
);

CREATE TABLE IF NOT EXISTS auth.password_credential (
  user_id       bigint PRIMARY KEY REFERENCES auth.app_user (id) ON DELETE CASCADE,
  password_hash text NOT NULL,                     -- argon2id（PHC 字串）
  changed_at    timestamptz NOT NULL DEFAULT now()
);

-- 預留：外部帳號（OIDC）。試作不使用
CREATE TABLE IF NOT EXISTS auth.external_identity (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id    bigint NOT NULL REFERENCES auth.app_user (id) ON DELETE CASCADE,
  provider   text NOT NULL,                        -- 例如 google、microsoft
  subject    text NOT NULL,                        -- 對方的使用者識別碼（OIDC 的 sub）
  email      text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (provider, subject)
);
CREATE INDEX IF NOT EXISTS external_identity_user_idx ON auth.external_identity (user_id);

CREATE TABLE IF NOT EXISTS auth.login_state (
  user_id       bigint PRIMARY KEY REFERENCES auth.app_user (id) ON DELETE CASCADE,
  failed_count  integer NOT NULL DEFAULT 0,
  locked_until  timestamptz,                       -- 連續失敗達上限後鎖定到這個時間
  last_login_at timestamptz
);

CREATE TABLE IF NOT EXISTS auth.session (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  token_hash   bytea NOT NULL UNIQUE,              -- SHA-256(cookie 裡的權杖)
  user_id      bigint NOT NULL REFERENCES auth.app_user (id) ON DELETE CASCADE,
  created_at   timestamptz NOT NULL DEFAULT now(),
  expires_at   timestamptz NOT NULL,
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  user_agent   text,
  ip           inet
);
CREATE INDEX IF NOT EXISTS session_user_idx ON auth.session (user_id);
CREATE INDEX IF NOT EXISTS session_expires_idx ON auth.session (expires_at);

-- ============================================================
-- 3. 觸發器：帳號的建立者／修改者、異動紀錄（沿用 0004 的通用函式）
--    password_credential 只記 user_id 與時間（不記雜湊）；login_state、session 不寫（每次登入都變的狀態）
-- ============================================================
CREATE OR REPLACE FUNCTION auth.trg_touch_user() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.created_at := now();
    NEW.created_by := core.current_actor();
  ELSE
    NEW.created_at := OLD.created_at;
    NEW.created_by := OLD.created_by;
  END IF;
  NEW.updated_at := now();
  NEW.updated_by := core.current_actor();
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_touch ON auth.app_user;
CREATE TRIGGER t10_touch BEFORE INSERT OR UPDATE ON auth.app_user
  FOR EACH ROW EXECUTE FUNCTION auth.trg_touch_user();
DROP TRIGGER IF EXISTS t90_change_log ON auth.app_user;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON auth.app_user
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');

-- 外部帳號的綁定（提供者、識別碼、email；沒有機密）
DROP TRIGGER IF EXISTS t90_change_log ON auth.external_identity;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON auth.external_identity
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');

-- 改密碼：記「誰、何時、哪個帳號」，不記雜湊（通用的 trg_change_log 會記整列，不能用）
CREATE OR REPLACE FUNCTION auth.trg_password_log() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO core.change_log (table_name, row_key, op, old_row, new_row, changed_by, source, reason)
  VALUES ('auth.password_credential', jsonb_build_object('user_id', NEW.user_id), left(TG_OP, 1),
          CASE WHEN TG_OP = 'UPDATE' THEN jsonb_build_object('changed_at', OLD.changed_at) END,
          jsonb_build_object('changed_at', NEW.changed_at),
          core.current_actor(), core.current_src(), NULLIF(current_setting('fgis.reason', true), ''));
  RETURN NULL;
END
$$;
DROP TRIGGER IF EXISTS t90_password_log ON auth.password_credential;
CREATE TRIGGER t90_password_log AFTER INSERT OR UPDATE ON auth.password_credential
  FOR EACH ROW EXECUTE FUNCTION auth.trg_password_log();

-- ============================================================
-- 4. 權限
-- ============================================================
GRANT USAGE ON SCHEMA auth TO fgis_app;
-- 帳號不刪除、只停用：只有 session 有 DELETE（登出、清理過期）
GRANT SELECT, INSERT, UPDATE ON auth.app_user, auth.password_credential, auth.external_identity, auth.login_state TO fgis_app;
REVOKE DELETE ON auth.app_user, auth.password_credential, auth.external_identity, auth.login_state FROM fgis_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON auth.session TO fgis_app;
-- 之後在 auth 新增的表：預設不含 DELETE，需要時逐表授權。
-- 預設權限只對「執行 migration 的角色」（migrate.sh 一律用 POSTGRES_USER）建立的物件生效
ALTER DEFAULT PRIVILEGES IN SCHEMA auth GRANT SELECT, INSERT, UPDATE ON TABLES TO fgis_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA auth REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
-- identity 欄位取號不檢查序號權限，所以不授權序號（避免 fgis_app 能直接 nextval 消耗號碼）
-- 異動紀錄（觸發器以呼叫者身分寫入；identity 取號同上，不需序號權限）
GRANT USAGE ON SCHEMA core TO fgis_app;
GRANT INSERT ON core.change_log TO fgis_app;
-- 服務帳號不需要、也不該讀到帳號資料（新建的 schema 本來就不給 PUBLIC，這行是明示）
REVOKE ALL ON SCHEMA auth FROM PUBLIC;
