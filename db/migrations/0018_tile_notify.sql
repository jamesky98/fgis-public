-- 0018 編輯後清除圖磚快取：資料變動時發通知（決策紀錄第 17 條）
--
-- Martin 把圖磚快取在記憶體、沒有到期時間：改了資料，地圖可能一直顯示舊的。
-- 影響圖磚內容的表加上「每個指令一次」的觸發器，發 pg_notify('fgis_tiles', 表名)。
-- 通知在交易提交後才送出（回滾的不送），同一交易內同樣的內容只送一次；所以所有寫入路徑都涵蓋：
-- 後端的編輯（edit 的 view）與合併、匯入程式、手動跑 db/seed。
-- 後端 LISTEN fgis_tiles，收到後合併成一次，呼叫 Martin 的 DELETE /cache/{來源} 清掉三個圖磚來源的快取。
--
-- 要列在這裡的表：pub.tile_* 讀到的 view（landmark_point、building、landmark_area、tile_layer_zoom）用到的表。
-- 新增會影響圖磚的表時要加進來（CLAUDE.md 第一節對照表「資料更新」一列）。

SET LOCAL fgis.source = 'seed:0018';
SET LOCAL fgis.reason = '0018 編輯後清除圖磚快取（決策紀錄第 17 條）';

CREATE OR REPLACE FUNCTION core.trg_tiles_notify() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_notify('fgis_tiles', TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME);
  RETURN NULL;
END
$$;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'core.feature', 'core.geom', 'core.feature_geom', 'core.feature_class', 'core.feature_name',
    'core.featured_landmark', 'core.feature_type', 'core.feature_type_display', 'ref.feature_status'
  ] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS t99_tiles_notify ON %s', t);
    EXECUTE format('CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON %s '
                   'FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify()', t);
  END LOOP;
END $$;
