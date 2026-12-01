-- 0037 解析後的顯示設定存成表（core.type_display_eff）、搜尋函式的 random_page_cost（2026-10-17 在 NAS 交易內 A/B，最後回復）
--
-- 搜尋「地標」比對到最上層分類，候選 12,337 筆，每筆查一次 pub.landmark_point（逐筆比整批連結快，整批連結慢 6 倍，踩過的坑第五節）。
-- 每筆最重的兩處之一是顯示設定：core.v_type_display_resolved（0005）每次查詢都以遞迴算出全部分類的顯示設定（約 500 列），
-- 每筆再逐列掃描。改成：
-- 1. core.type_display_eff 存解析好的結果（主鍵 type_code、role），分類表的上下層或顯示設定表一改就由觸發器整張重算
--    （做法同 0029 的 hidden_eff；兩張表都只有幾百列）。core.v_type_display_resolved 改為讀這張表，名稱、欄位不變，
--    所有引用它的 view 與函式不用改。規則（自己沒有設定就沿用最近的上層）只寫在觸發器函式一處，改用 0031 的 core.type_ancestor。
-- 2. 搜尋函式在函式層級設 random_page_cost = 1.1（資料目錄在 SSD，決策紀錄第 18 條）：搭配第 1 點，規劃器改用主鍵查詢。
--    只設在搜尋函式：全資料庫改 1.1 時搜尋反而變慢（地標 9.3 s），地標點 z14 圖磚也變慢（378 → 443 ms）。
-- 實測（ms，搜尋與圖磚結果的 md5 四組都相同）：
--                 現狀    只調 1.1   只改表   兩者（本次）
--   地標         1,664     9,313     1,299      811
--   設施         1,526     8,467     1,180      751
--   機構         1,437     7,884     1,113      710
--   店             304     1,085       252      203
--   便利商店       180       667       151      121
--   地標點 z16      32        34        30       （圖磚不設 1.1，同「只改表」）
--   地標點 z14     378       431       392
--   建物 z16       170       167       175

SET LOCAL fgis.source = 'seed:0037';
SET LOCAL fgis.reason = '0037 顯示設定存成表、搜尋函式的 random_page_cost';

-- ============================================================
-- 1. 解析後的顯示設定
-- ============================================================
CREATE TABLE IF NOT EXISTS core.type_display_eff AS SELECT * FROM core.v_type_display_resolved WITH NO DATA;
ALTER TABLE core.type_display_eff ADD CONSTRAINT type_display_eff_pkey PRIMARY KEY (type_code, role);
COMMENT ON TABLE core.type_display_eff IS
  '每個分類解析後的顯示設定（自己沒有就沿用最近的上層；defined_at＝設定所在的分類）。觸發器 t75_display_refresh 維護，不要手動改（0037）';
REVOKE ALL ON core.type_display_eff FROM PUBLIC;

CREATE OR REPLACE FUNCTION core.trg_type_display_refresh() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  -- 兩個交易同時改時排隊（整張刪掉重建）
  PERFORM pg_advisory_xact_lock(hashtext('core.type_display_eff'));
  DELETE FROM core.type_display_eff;
  INSERT INTO core.type_display_eff
    (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules, defined_at)
  SELECT DISTINCT ON (a.type_code, d.role)
         a.type_code, d.role, d.tile_layer, d.min_zoom, d.max_zoom, d.sort_key, d.z_order,
         d.label_min_zoom, d.label_field, d.style_key, d.rules, a.ancestor
  FROM core.type_ancestor a
  JOIN core.feature_type_display d ON d.type_code = a.ancestor
  ORDER BY a.type_code, d.role, a.depth;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_type_display_refresh() FROM PUBLIC;

-- 分類表：t70_ancestor_refresh（重算上下層）之後、t80_hidden_refresh 之前（同一時機的 AFTER 觸發器依名稱順序）
DROP TRIGGER IF EXISTS t75_display_refresh ON core.feature_type;
CREATE TRIGGER t75_display_refresh AFTER INSERT OR DELETE OR UPDATE OF code, parent_code ON core.feature_type
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_type_display_refresh();
DROP TRIGGER IF EXISTS t75_display_refresh ON core.feature_type_display;
CREATE TRIGGER t75_display_refresh AFTER INSERT OR DELETE OR UPDATE OR TRUNCATE ON core.feature_type_display
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_type_display_refresh();

-- 第一次填值（以陳述式觸發；WHERE false 不改任何一列）
UPDATE core.feature_type_display SET role = role WHERE false;

-- 驗收：與 0005 的遞迴定義（即時計算）完全相同，才換 view
DO $$
DECLARE n_diff bigint; n_all bigint;
BEGIN
  WITH RECURSIVE anc AS (
    SELECT code AS type_code, code AS ancestor, 0 AS depth FROM core.feature_type
    UNION ALL
    SELECT anc.type_code, t.parent_code, anc.depth + 1
    FROM anc JOIN core.feature_type t ON t.code = anc.ancestor
    WHERE t.parent_code IS NOT NULL
  ), live AS (
    SELECT DISTINCT ON (anc.type_code, d.role)
      anc.type_code, d.role, d.tile_layer, d.min_zoom, d.max_zoom, d.sort_key, d.z_order,
      d.label_min_zoom, d.label_field, d.style_key, d.rules, anc.ancestor AS defined_at
    FROM anc JOIN core.feature_type_display d ON d.type_code = anc.ancestor
    ORDER BY anc.type_code, d.role, anc.depth
  )
  SELECT count(*) INTO n_diff FROM (
    (SELECT * FROM live EXCEPT SELECT * FROM core.type_display_eff)
    UNION ALL
    (SELECT * FROM core.type_display_eff EXCEPT SELECT * FROM live)) x;
  SELECT count(*) INTO n_all FROM core.type_display_eff;
  IF n_diff <> 0 OR n_all = 0 THEN
    RAISE EXCEPTION '0037：解析後的顯示設定與即時計算不同（差 % 列、共 % 列）', n_diff, n_all;
  END IF;
END $$;

CREATE OR REPLACE VIEW core.v_type_display_resolved AS
SELECT type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules, defined_at
FROM core.type_display_eff;
COMMENT ON VIEW core.v_type_display_resolved IS '每個分類解析後的顯示設定（讀 core.type_display_eff，由觸發器維護；0037 前為每次遞迴計算）';

-- ============================================================
-- 2. 搜尋函式的 random_page_cost（jit = off 在 0036；ALTER FUNCTION SET 是加上去，不會蓋掉原有的設定）
-- ============================================================
ALTER FUNCTION api.search_features(text, double precision, double precision, integer) SET random_page_cost = 1.1;
