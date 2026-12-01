-- 0121 機敏清單的統計保持正確（2026-11-28；踩過的坑第五節「很少變動的小表從來沒有統計」）
--
-- 症狀：core.feature_sensitive 只有 0～1 筆、從來沒有 ANALYZE；pg_class 記 0 頁、檔案已有 1 頁時，規劃器依欄寬推算一頁 226 列，
-- 搜尋「地標」的分類比對換成讀 99 萬列的做法：1.65～1.75 s，ANALYZE 後 1.22～1.39 s。
-- 自動分析的門檻是 50 列＋10%，這張表平常到不了；表空了以後 VACUUM 又把頁數寫回 0。
-- 1. 這張表任何變動都觸發自動分析（門檻 0、比例 0），VACUUM 不把表縮成 0 頁（vacuum_truncate = false：
--    清空後頁數仍是 1、列數 0，下一次加進來的列在自動分析之前也估成 1 列，不會從欄寬推算）
-- 2. 先 ANALYZE 一次
-- 3. 從來沒統計過（reltuples < 0）的表一次補做 ANALYZE（小於 10 頁的會被規劃器假設成 10 頁）；列在 NOTICE
--
-- 冒煙測試第 315 項；改壞開關 sens_stats_opts_off。

SET LOCAL fgis.source = 'seed:0121';
SET LOCAL fgis.reason = '0121 機敏清單的統計保持正確';

ALTER TABLE core.feature_sensitive SET (
  autovacuum_analyze_threshold = 0,
  autovacuum_analyze_scale_factor = 0,
  vacuum_truncate = false
);
ANALYZE core.feature_sensitive;

DO $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN
    SELECT c.oid::regclass AS rel, pg_relation_size(c.oid) AS bytes
    FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace
    WHERE c.relkind IN ('r', 'p', 'm') AND c.reltuples < 0
      AND ns.nspname IN ('core', 'ref', 'pub', 'edit', 'auth', 'tile', 'api', 'admin')
      AND pg_has_role(c.relowner, 'USAGE')
    ORDER BY 1
  LOOP
    EXECUTE format('ANALYZE %s', r.rel);
    RAISE NOTICE '0121：補做 ANALYZE %（% bytes）', r.rel, r.bytes;
    n := n + 1;
  END LOOP;
  RAISE NOTICE '0121：從來沒統計過的表 % 張', n;
END $$;
