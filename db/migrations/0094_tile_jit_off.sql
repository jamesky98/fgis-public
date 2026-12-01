-- 0094 圖磚函式一律關 JIT（0093 部署後地標點圖磚 z16 0.02 → 0.8 s，關閉算法時也一樣）
--
-- 症狀（2026-11-17，部署 0093 後）：pub.tile_landmark_point 每張都多約 0.7 s，跟級數、密度、算法開關無關
-- （z16 臺中車站 0.021 → 0.74 s、z11～z13 約 0.5 → 1.18 s）。NAS 試跑（交易內、ANALYZE 前）量不到。
-- 原因：auto_explain 顯示總成本 119,739，超過 jit_above_cost（預設 100,000）；
--   z16 實際查詢約 85 ms（含 log_analyze 的計時負擔），計畫最後是 JIT: Functions: 835 … Emission 635 ms, Total 712 ms。
--   0093 加的低比例尺提前名單（fp 第二段）與 pub.landmark_point 的密度結果連結讓估計成本過了門檻；
--   搜尋在 0036 是同一個坑（踩過的坑「搜尋每次多 0.27 秒」）。
-- 做法：全部回傳 bytea 的 pub.tile_* 一律 jit = off（函式層級：立即生效，Martin 的連線池不必重連）。
--   其他圖磚函式現在沒過門檻，一起關是預防：資料或 view 一改估計成本就可能過門檻，而且壞掉時不報錯。
--   pub.tile_query_box 回傳幾何、要被內嵌（inline）進圖磚函式的查詢，不能加 SET（加了就不能內嵌，空間索引用不到）。
-- 注意：CREATE OR REPLACE FUNCTION 會整組取代 SET 子句——之後改寫圖磚函式要在定義裡帶 SET jit = off（冒煙測試第 254 項）。
-- 改壞開關：tile_jit_on（第 254 項）。

ALTER FUNCTION pub.tile_landmark_point(integer, integer, integer) SET jit = off;
ALTER FUNCTION pub.tile_landmark_area(integer, integer, integer) SET jit = off;
ALTER FUNCTION pub.tile_building(integer, integer, integer) SET jit = off;
ALTER FUNCTION pub.tile_transport_line(integer, integer, integer) SET jit = off;
ALTER FUNCTION pub.tile_transport_area(integer, integer, integer) SET jit = off;
ALTER FUNCTION pub.tile_transport_single(integer, integer, integer) SET jit = off;
ALTER FUNCTION pub.tile_water_line(integer, integer, integer) SET jit = off;
ALTER FUNCTION pub.tile_water_area(integer, integer, integer) SET jit = off;
ALTER FUNCTION pub.tile_water_single(integer, integer, integer) SET jit = off;
ALTER FUNCTION pub.tile_extra(integer, integer, integer) SET jit = off;

-- 漏了哪一支就擋下（新增圖磚函式時一起列進上面）
DO $$
DECLARE missing text;
BEGIN
  SELECT string_agg(p.oid::regprocedure::text, '、') INTO missing
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'pub' AND p.proname LIKE 'tile\_%' AND p.prorettype = 'bytea'::regtype
    AND NOT COALESCE('jit=off' = ANY (p.proconfig), false);
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION '0094：這些圖磚函式沒有關 JIT：%', missing;
  END IF;
END $$;
