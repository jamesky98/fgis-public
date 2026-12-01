-- 0116 GIS 運算權限（決策紀錄第 44 條第 12 節；使用者 2026-11-25 決定）
--
-- 之後要開發的 GIS 運算工具，只有取得權限的帳號能執行：
-- 1. 新增兩種權限：gis（一般 GIS 運算：只能拿公開資料來算）、gis_r（進階：可以拿機敏或受限的資料來算）。
-- 2. 隱含關係照原本兩條：進階含一般（gis_r → gis）；GIS 運算含同一級的檢視（gis → view、gis_r → view_r）。
-- 3. 內建群組只有系統管理者含這兩種（它是全部權限，也要有才能授權給別人：不能給出比自己多的權限）；
--    檢視者、編輯者、管理者都不含。其他人要用，由進階管理者另建群組授權（使用者決定：需要單獨授權）。
--
-- 冒煙測試第 301 項；改壞開關 perm_gis_no_view。

SET LOCAL fgis.source = 'seed:0116';
SET LOCAL fgis.reason = '0116 GIS 運算權限（決策紀錄第 44 條第 12 節）';

-- 1. 權限：CHECK 加上兩種（欄位上的 CHECK 預設名稱 permission_code_check）
ALTER TABLE auth.permission DROP CONSTRAINT IF EXISTS permission_code_check;
ALTER TABLE auth.permission ADD CONSTRAINT permission_code_check
  CHECK (code IN ('view', 'view_r', 'edit', 'edit_r', 'review', 'review_r', 'admin', 'admin_r', 'gis', 'gis_r'));
INSERT INTO auth.permission (code, name_zh, name_en, sort_order) VALUES
  ('gis',   '一般 GIS 運算者', 'GIS analyst',          90),
  ('gis_r', '進階 GIS 運算者', 'Advanced GIS analyst', 100)
ON CONFLICT (code) DO UPDATE SET name_zh = EXCLUDED.name_zh, name_en = EXCLUDED.name_en, sort_order = EXCLUDED.sort_order;
COMMENT ON TABLE auth.permission IS '權限（0115 八種、0116 加 GIS 運算兩種；決策紀錄第 44 條）：_r＝可處理機敏或受限的；隱含關係在 auth.expand_permissions';

-- 2. 隱含關係（只寫這裡）：GIS 運算加進「含同一級的檢視」
CREATE OR REPLACE FUNCTION auth.expand_permissions(p text[]) RETURNS text[]
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
  -- ① 進階含同一種的一般：x_r → x；
  -- ② 編輯、審查、管理、GIS 運算含同一級的檢視：edit|review|admin|gis → view、edit_r|review_r|admin_r|gis_r → view_r
  WITH s AS (SELECT DISTINCT x FROM unnest(COALESCE(p, '{}')) x),
  e AS (
    SELECT x FROM s
    UNION SELECT left(x, length(x) - 2) FROM s WHERE x LIKE '%\_r'   -- 改壞開關 perm_no_expand
    UNION SELECT 'view' FROM s WHERE x IN ('edit', 'review', 'admin', 'gis', 'edit_r', 'review_r', 'admin_r', 'gis_r')   -- 改壞開關 perm_gis_no_view
    UNION SELECT 'view_r' FROM s WHERE x IN ('edit_r', 'review_r', 'admin_r', 'gis_r')
  )
  SELECT COALESCE(array_agg(x ORDER BY x), '{}') FROM e
$$;
REVOKE ALL ON FUNCTION auth.expand_permissions(text[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.expand_permissions(text[]) TO fgis_app;

-- 3. 內建群組：只有系統管理者
INSERT INTO auth.group_permission (group_id, permission)
SELECT g.id, p FROM auth.user_group g CROSS JOIN unnest(ARRAY['gis', 'gis_r']) p
WHERE g.code = 'sysadmin'
ON CONFLICT DO NOTHING;
UPDATE auth.user_group SET note = '全部權限（能管帳號與群組，也才能把每一種權限授權給別人）'
WHERE code = 'sysadmin' AND note = '全部八種權限';
