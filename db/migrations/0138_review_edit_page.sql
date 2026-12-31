-- 0138 審查流程 R3：審查者能進編輯頁（決策紀錄第 49 條第 7 節）
--
-- 使用者 2026-12-17 決定待審清單、核可、退回放在編輯頁（要在地圖上看前後的形狀）。原本 edit（能進編輯頁）只由四種編輯權限算出來，
-- 只有 review 的帳號進不了編輯頁。這裡讓 review、review_r 也算出 edit：進得了編輯頁、讀得到編輯頁的資料；
-- 存檔照舊要 feat_edit（edit.require_actor），所以只有審查權限的人在編輯頁是唯讀的。
-- 只改 auth.expand_permissions 的一行（其他規則照 0122 原文）；冒煙測試第 296 項（review_r 的展開）、第 358 項。


CREATE OR REPLACE FUNCTION auth.expand_permissions(p text[]) RETURNS text[]
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
  -- ① 進階含同一種的一般：x_r → x（edit_r → edit 也是這一條）；edit_r 另外含 feat_edit（0122）
  -- ② 編輯（四種）、審查、管理、GIS 運算含同一級的檢視
  -- ③ 編輯的四種任一 → edit（能進編輯頁；0122）；審查也算（0138：待審清單在編輯頁）
  WITH s AS (SELECT DISTINCT x FROM unnest(COALESCE(p, '{}')) x),
  e AS (
    SELECT x FROM s
    UNION SELECT left(x, length(x) - 2) FROM s WHERE x LIKE '%\_r'   -- 改壞開關 perm_no_expand
    UNION SELECT 'feat_edit' FROM s WHERE x = 'edit_r'   -- 改壞開關 split_r_no_feat_edit
    UNION SELECT 'edit' FROM s WHERE x IN ('temp_edit', 'temp_export', 'feat_edit', 'feat_export')   -- 改壞開關 split_no_edit_page
    UNION SELECT 'edit' FROM s WHERE x IN ('review', 'review_r')   -- 改壞開關 review_no_edit_page（0138）
    UNION SELECT 'view' FROM s WHERE x IN ('temp_edit', 'temp_export', 'feat_edit', 'feat_export', 'review', 'admin', 'gis', 'edit_r', 'review_r', 'admin_r', 'gis_r')   -- 改壞開關 perm_gis_no_view
    UNION SELECT 'view_r' FROM s WHERE x IN ('edit_r', 'review_r', 'admin_r', 'gis_r')
  )
  SELECT COALESCE(array_agg(x ORDER BY x), '{}') FROM e
$$;
REVOKE ALL ON FUNCTION auth.expand_permissions(text[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.expand_permissions(text[]) TO fgis_app;

