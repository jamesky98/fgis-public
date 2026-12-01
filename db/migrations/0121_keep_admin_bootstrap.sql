-- 0121 補丁：空資料庫（一個帳號都還沒有）不檢查「至少留一個進階管理者」（2026-11-28，0122 部署後審查發現）
--
-- 症狀：全新的空資料庫依序套用 migration，到 0122 在提交時被擋（「至少要留一個使用中、有進階管理權限的帳號」），整份回復，
--       0122 之後全部不會套用（新環境、正式機重建、還原到空資料庫都會遇到；測試站已有系統管理者帳號，測不出來）。
-- 原因：0122 刪掉群組的 edit（DELETE auth.group_permission）觸發 0115 的 t95_keep_admin（延到交易結束才檢查）；
--       第一個管理者要等 migration 全部跑完、後端起來之後才用命令列建（create-user），套 migration 時一個帳號都沒有。
-- 做法：auth.trg_keep_admin 在 auth.app_user 一筆都沒有時不檢查（還沒有人能被鎖在外面）；有帳號時照舊。
--
-- 編號：0122 已套用不能改，補在 0123 也來不及（0122 先失敗），所以用 0121 這個號碼、檔名排在 0122 之前
-- （migrate.sh 依檔名排序；已套用過 0122 的資料庫會把這支當待套用補跑：只有 CREATE OR REPLACE，可以重複執行）。
-- 驗證：NAS 上建一個空的暫用資料庫從 0001 套到最新（拿掉這支時 0122 失敗、有這支時全部套用），見開發期程第 7 項。

SET LOCAL fgis.source = 'seed:0121b';
SET LOCAL fgis.reason = '0121 補丁：空資料庫不檢查至少留一個進階管理者';

CREATE OR REPLACE FUNCTION auth.trg_keep_admin() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  -- 一個帳號都沒有（空資料庫套 migration 的時候）：沒有人會被鎖在外面，不檢查
  IF NOT EXISTS (SELECT 1 FROM auth.app_user) THEN
    RETURN NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.app_user u WHERE u.status = 'active' AND 'admin_r' = ANY (auth.user_permissions(u.id))) THEN
    RAISE EXCEPTION '至少要留一個使用中、有進階管理權限的帳號' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION auth.trg_keep_admin() FROM PUBLIC;
