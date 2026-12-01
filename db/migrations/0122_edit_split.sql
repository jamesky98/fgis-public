-- 0122 一般編輯拆成四種（決策紀錄第 44 條第 17 節；使用者 2026-11-28 決定）
--
-- 1. 權限：一般編輯（edit）拆成 temp_edit（編輯臨時圖層）、temp_export（匯出臨時圖層）、feat_edit（編輯系統圖徵）、feat_export（匯出系統圖徵）。
--    edit 不再授權：群組原本有 edit 的換成四種（內建的編輯者、管理者也是；現有帳號能做的事不變），edit 從權限表拿掉。
-- 2. 隱含關係（auth.expand_permissions，只寫這裡）：四種任一 → edit（算出來的「能進編輯頁」，nginx 與後端讀取照舊問它）；
--    四種都含 view；edit_r → feat_edit（使用者決定：進階編輯者一定能編輯系統圖徵）。四種之間互不包含。
-- 3. 系統圖徵的寫入：edit.require_actor（所有編輯寫入的入口都呼叫）加一道——操作者是帳號、沒有 feat_edit 就擋；系統工作（操作者不是帳號）不擋。
-- 4. 系統圖徵匯出：api.export_begin(操作者)——沒有 feat_export 就擋；機敏圖徵與受限欄位要 edit_r 才匯得出（使用者決定 B 案：只有 view_r 照公開範圍）。
--    後端的匯出交易先呼叫它，範圍由這裡設（fgis.sens_scope），不另外依 view_r 設。
--
-- 冒煙測試第 316～318 項；改壞開關 split_no_edit_page、split_r_no_feat_edit、split_feat_edit_open、split_export_open、split_export_scope_view。

SET LOCAL fgis.source = 'seed:0122';
SET LOCAL fgis.reason = '0122 一般編輯拆成四種（決策紀錄第 44 條第 17 節）';

-- ============================================================
-- 1. 權限
-- ============================================================
ALTER TABLE auth.permission DROP CONSTRAINT IF EXISTS permission_code_check;
INSERT INTO auth.permission (code, name_zh, name_en, sort_order) VALUES
  ('temp_edit',   '編輯臨時圖層', 'Edit temporary layers',   31),
  ('temp_export', '匯出臨時圖層', 'Export temporary layers', 32),
  ('feat_edit',   '編輯系統圖徵', 'Edit system features',    33),
  ('feat_export', '匯出系統圖徵', 'Export system features',  34)
ON CONFLICT (code) DO UPDATE SET name_zh = EXCLUDED.name_zh, name_en = EXCLUDED.name_en, sort_order = EXCLUDED.sort_order;

-- 原本有 edit 的群組換成四種（內建的也是：內建群組的「權限不能改」是 admin.save_group 擋的，這裡直接改表）
INSERT INTO auth.group_permission (group_id, permission)
SELECT gp.group_id, p FROM auth.group_permission gp
CROSS JOIN unnest(ARRAY['temp_edit', 'temp_export', 'feat_edit', 'feat_export']) p
WHERE gp.permission = 'edit'
ON CONFLICT DO NOTHING;
DELETE FROM auth.group_permission WHERE permission = 'edit';
DELETE FROM auth.permission WHERE code = 'edit';

ALTER TABLE auth.permission ADD CONSTRAINT permission_code_check
  CHECK (code IN ('view', 'view_r', 'temp_edit', 'temp_export', 'feat_edit', 'feat_export', 'edit_r',
                  'review', 'review_r', 'admin', 'admin_r', 'gis', 'gis_r'));
COMMENT ON TABLE auth.permission IS
  '權限（0115、0116；0122 一般編輯拆成四種，edit 改成算出來的「能進編輯頁」）：_r＝可處理機敏或受限的；隱含關係在 auth.expand_permissions';
UPDATE auth.permission SET name_zh = '進階編輯者', name_en = 'Advanced editor' WHERE code = 'edit_r';

-- ============================================================
-- 2. 隱含關係（只寫這裡）
-- ============================================================
CREATE OR REPLACE FUNCTION auth.expand_permissions(p text[]) RETURNS text[]
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
  -- ① 進階含同一種的一般：x_r → x（edit_r → edit 也是這一條）；edit_r 另外含 feat_edit（0122）
  -- ② 編輯（四種）、審查、管理、GIS 運算含同一級的檢視
  -- ③ 編輯的四種任一 → edit（能進編輯頁；0122）
  WITH s AS (SELECT DISTINCT x FROM unnest(COALESCE(p, '{}')) x),
  e AS (
    SELECT x FROM s
    UNION SELECT left(x, length(x) - 2) FROM s WHERE x LIKE '%\_r'   -- 改壞開關 perm_no_expand
    UNION SELECT 'feat_edit' FROM s WHERE x = 'edit_r'   -- 改壞開關 split_r_no_feat_edit
    UNION SELECT 'edit' FROM s WHERE x IN ('temp_edit', 'temp_export', 'feat_edit', 'feat_export')   -- 改壞開關 split_no_edit_page
    UNION SELECT 'view' FROM s WHERE x IN ('temp_edit', 'temp_export', 'feat_edit', 'feat_export', 'review', 'admin', 'gis', 'edit_r', 'review_r', 'admin_r', 'gis_r')   -- 改壞開關 perm_gis_no_view
    UNION SELECT 'view_r' FROM s WHERE x IN ('edit_r', 'review_r', 'admin_r', 'gis_r')
  )
  SELECT COALESCE(array_agg(x ORDER BY x), '{}') FROM e
$$;
REVOKE ALL ON FUNCTION auth.expand_permissions(text[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.expand_permissions(text[]) TO fgis_app;

UPDATE auth.user_group SET note = '原本的編輯者角色（0122 起：臨時圖層與系統圖徵的編輯、匯出四種）'
WHERE code = 'editor' AND note = '原本的編輯者角色';

-- ============================================================
-- 3. 系統圖徵的寫入：操作者是帳號就要有 feat_edit
-- ============================================================
-- 所有編輯寫入的入口（edit.* 的 INSTEAD OF 觸發器與形狀、關係操作的函式）都先呼叫這一支（0017 起）。
-- 以擁有者身分執行：呼叫它的都是 SECURITY DEFINER 的函式，這裡也要能讀 auth.app_user
CREATE OR REPLACE FUNCTION edit.require_actor() RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), '');
BEGIN
  IF NULLIF(current_setting('fgis.user', true), '') IS NULL THEN
    RAISE EXCEPTION '缺少操作者（fgis.user）：編輯必須以登入的編輯者身分送出';
  END IF;
  -- 操作者是帳號（後端的編輯）：要能編輯系統圖徵（停用的帳號 actor_permissions 是空的，也擋）。匯入、背景重算、命令列不是帳號，不擋
  IF EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = actor)
     AND NOT 'feat_edit' = ANY (auth.actor_permissions(actor)) THEN   -- 改壞開關 split_feat_edit_open
    RAISE EXCEPTION '只有能編輯系統圖徵的帳號能改' USING ERRCODE = 'check_violation';
  END IF;
END
$$;
REVOKE ALL ON FUNCTION edit.require_actor() FROM PUBLIC;

-- ============================================================
-- 4. 系統圖徵匯出：權限與機敏範圍
-- ============================================================
-- 後端的匯出交易先呼叫它：沒有 feat_export 就擋；有 edit_r 才匯得出機敏圖徵與受限欄位（只有 view_r 時照公開範圍）。
-- 回傳設好的範圍（all＝含機敏；空字串＝只有公開的）
CREATE OR REPLACE FUNCTION api.export_begin(p_actor text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE scope text;
BEGIN
  IF NOT 'feat_export' = ANY (auth.actor_permissions(p_actor)) THEN   -- 改壞開關 split_export_open
    RAISE EXCEPTION '只有能匯出系統圖徵的帳號能匯出' USING ERRCODE = 'check_violation';
  END IF;
  scope := CASE WHEN 'edit_r' = ANY (auth.actor_permissions(p_actor)) THEN 'all' ELSE '' END;   -- 改壞開關 split_export_scope_view
  PERFORM set_config('fgis.user', p_actor, true);
  PERFORM set_config('fgis.sens_scope', scope, true);
  RETURN scope;
END $$;
REVOKE ALL ON FUNCTION api.export_begin(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.export_begin(text) TO fgis_app;
COMMENT ON FUNCTION api.export_begin(text) IS
  '系統圖徵匯出的交易先呼叫（0122）：要 feat_export；有 edit_r 才含機敏圖徵與受限欄位（使用者 2026-11-28 決定）';
