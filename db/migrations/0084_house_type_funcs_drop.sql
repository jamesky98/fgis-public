-- 0084：全面整合 U7 收尾（決策紀錄第 34 條，使用者 2026-11-10「做 0084」）——拿掉房屋型態留下、沒人呼叫的兩個函式。
--
-- 1. core.house_type_class（0033、0035：房屋型態代碼 → 分類）與 core.building_type_class（0054：編輯頁送來的分類代碼只能是建物底下的）
--    原本只有 edit.trg_building 呼叫；0080 拿掉 edit.building、房屋型態（使用者決定第 4 點「編輯只用分類樹」）之後就沒人呼叫了。
--    建物「只能選建物底下的分類」0080 起由 edit.trg_feature 的「主分類只能在自己的主要分類內改」擋（冒煙測試第 203 項）。
--    拿掉前在本機掃過所有 migration 的最新函式、view 本體與觸發器，以及後端、工具、seed：只剩註解與產生 0044 的舊腳本 tools/dev/mk_0044.py 提到它們。
-- 2. pub.building 的 house_type 欄位照舊：由分類對照表（外部代碼）取得，不經過這兩個函式。
--
-- 改壞開關（冒煙測試檔頭）：building_type_any 拿掉（改壞的函式不在了，同 0083 的 edit_demolish_unchecked；
-- 第 203 項改由 main_change_ok 驗）；第 241 項驗兩個函式都不在。

SET LOCAL fgis.source = 'seed:0084';
SET LOCAL fgis.reason = '0084 拿掉房屋型態留下的函式（全面整合 U7，決策紀錄第 34 條）';

DROP FUNCTION core.house_type_class(text);
DROP FUNCTION core.building_type_class(text);
