-- 0029 「不在地圖上顯示」存成分類表的欄位（0028 的再修正）
--
-- 0028 部署後量到（API 連續 5 次）：圖磚回到 0.020 s（0026 前 0.018），但搜尋沒有回來，部分還更慢：
--   「地標」1.08～1.14 s（0026 前 0.85）、「店」0.276 s（0.19）、「市場」0.174 s（0028 前 0.136）。
-- 原因：搜尋對每一筆比對到的圖徵各查一次 pub.landmark_point，每次都要算 core.v_type_hidden 的「上層有沒有設不顯示」
-- （對所有分類做前綴比對）。
-- 改為：core.feature_type.hidden_eff（自己或上層設了 map_hidden）由觸發器維護——分類表有新增、刪除，
-- 或 map_hidden、code、parent_code 改了，就整張重算（分類表只有幾十列）。pub view 照舊以 core.v_type_hidden 相等比對，
-- 那個 view 變成單純的「hidden_eff 為真」，查一個分類只要主鍵查詢。規則只寫在觸發器函式一處。
-- 不存在的分類代碼不算不顯示（0028 起就是這樣；圖徵的分類一定存在，冒煙測試第 137 項改用真的細類）。

SET LOCAL fgis.source = 'seed:0029';
SET LOCAL fgis.reason = '0029 不在地圖上顯示存成欄位（0028 的再修正）';

ALTER TABLE core.feature_type ADD COLUMN IF NOT EXISTS hidden_eff boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN core.feature_type.hidden_eff IS '自己或上層設了 map_hidden（觸發器 t80_hidden_refresh 維護，不要手動改；0029）';

CREATE OR REPLACE FUNCTION core.trg_type_hidden_refresh() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  UPDATE core.feature_type t SET hidden_eff = x.h
  FROM (
    SELECT c.code,
           EXISTS (SELECT 1 FROM core.feature_type h
                   WHERE h.map_hidden AND (c.code = h.code OR left(c.code, length(h.code) + 1) = h.code || '.')) AS h
    FROM core.feature_type c
  ) x
  WHERE x.code = t.code AND t.hidden_eff IS DISTINCT FROM x.h;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_type_hidden_refresh() FROM PUBLIC;

-- 只在會影響結果的欄位改變時重算；重算本身只改 hidden_eff，不會再觸發自己
DROP TRIGGER IF EXISTS t80_hidden_refresh ON core.feature_type;
CREATE TRIGGER t80_hidden_refresh AFTER INSERT OR DELETE OR UPDATE OF map_hidden, code, parent_code ON core.feature_type
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_type_hidden_refresh();

-- 第一次填值（觸發一次重算）
UPDATE core.feature_type SET map_hidden = map_hidden WHERE code = (SELECT min(code) FROM core.feature_type);

CREATE OR REPLACE VIEW core.v_type_hidden AS
SELECT t.code FROM core.feature_type t WHERE t.hidden_eff;
COMMENT ON VIEW core.v_type_hidden IS '不在地圖上顯示的分類（hidden_eff，由觸發器維護；0029）。pub view 以相等比對排除';
