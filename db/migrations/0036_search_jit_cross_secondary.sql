-- 0036 0031～0035 部署後的效能修正（2026-10-17 在 NAS 以交易內 A/B 實測，最後回復；試作分析紀錄、踩過的坑第五節）
--
-- 1. 搜尋關閉 JIT：0031 改寫的搜尋，「分類相符」那一段估計會有 445,200 列（type_ancestor × 全部 feature_class），
--    總成本 182,785 超過 jit_above_cost（預設 100,000），每次搜尋都先 JIT 編譯 297 個函式約 260 ms，實際查詢只要 1～20 ms。
--    實測（psql 計時，同一交易內）：中山路 283 → 16.5 ms、臺中車站 281 → 24 ms、店 563 → 301 ms、地標 1,929 → 1,646 ms。
--    只關這一支函式（函式層級的設定立即生效，後端連線池不必重連）。
--    注意：CREATE OR REPLACE FUNCTION 會整組取代 SET 子句——之後改寫 api.search_features 要帶 SET jit = off（冒煙測試第 151 項）。
-- 2. core.v_cross_secondary（0035）以分類代碼陣列篩 feature_class：0035 的寫法讓規劃器對 31 萬列 feature_class 平行全表掃描，
--    每次 45 ms，每張圖磚都付一次。改成先取出可跨主要分類的代碼（3 個）再以 type_code 索引取，0.8 ms。
--    實測（ms）：               0035      每列 LATERAL（0033 原版）   本次
--      地標點 z16              48～103        19～21                19～20
--      地標點 z11                42            10                    12
--      地標點 z14               226           297                  194～198
--      整個 pub.landmark_point 1,659         2,796                 1,529
--    仍是一個 view 給三處共用（規則只寫一處），欄位與語意不變。

SET LOCAL fgis.source = 'seed:0036';
SET LOCAL fgis.reason = '0036 搜尋關閉 JIT、v_cross_secondary 用得到索引';

ALTER FUNCTION api.search_features(text, double precision, double precision, integer) SET jit = off;

CREATE OR REPLACE VIEW core.v_cross_secondary AS
SELECT DISTINCT ON (fc.feature_id) fc.feature_id, fc.type_code
FROM core.feature_class fc
JOIN core.feature_type t ON t.code = fc.type_code
-- 先取出可跨主要分類、不是不顯示的代碼（只有幾個），再以 feature_class 的 type_code 索引取；
-- 直接寫成 t.cross_main_rank IS NOT NULL 時規劃器會掃全表（0035，每次 45 ms）
WHERE fc.type_code = ANY (ARRAY(SELECT x.code FROM core.feature_type x WHERE x.cross_main_rank IS NOT NULL AND NOT x.hidden_eff))
  AND NOT fc.is_primary
ORDER BY fc.feature_id, t.cross_main_rank, fc.type_code;
