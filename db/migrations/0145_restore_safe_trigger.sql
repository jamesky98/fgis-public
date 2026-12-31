-- 0145 還原備份時不會漏東西：觸發器 t76_shape_width 與 view core.v_rep_point_mismatch 不再直接比幾何（踩過的坑第五節，2026-12-31）
--
-- 兩處都寫 geom IS DISTINCT FROM geom。pg_restore 還原時 search_path 是空的，而 IS DISTINCT FROM 不能像一般運算子那樣寫成
-- OPERATOR(public.=)，匯出檔裡沒有註明是哪個 schema 的「=」，還原時就可能找不到 public 的幾何「=」：
--   operator is not unique: public.geometry = public.geometry
-- pg_restore 略過它繼續做。少了觸發器，改形狀時面的寬度不重算，道路、水系換成面的級別不跟著變，不報錯。
-- 什麼時候會漏、什麼時候剛好沒事，見踩過的坑。
--
-- 改成比 ST_AsEWKB（bytea）：bytea 的「=」在 pg_catalog，任何 search_path 都找得到；函式名稱匯出時會帶 schema。
-- 幾何的「=」本來就是比坐標與頂點順序都相同，所以判斷的結果不變：形狀沒變就不重算（冒煙測試第 381 項），view 照舊由第 75 項驗。
-- 觸發器函式與存好的寬度都不變，不用回填。
--
-- 之後新寫的觸發器 WHEN、view、CHECK、索引條件都不要對幾何用 IS DISTINCT FROM、NULLIF、CASE x WHEN（都不會帶 schema；
-- 函式內容不受影響）。冒煙測試第 380 項以空的 search_path 重建一遍來檢查。
-- 改壞開關 trigger_when_geom、view_geom_distinct、check_geom_distinct、index_geom_distinct、restore_trigger_missing、shape_width_always。

DROP TRIGGER IF EXISTS t76_shape_width ON core.geom;
CREATE TRIGGER t76_shape_width AFTER UPDATE OF geom ON core.geom
  FOR EACH ROW WHEN (public.ST_AsEWKB(OLD.geom) IS DISTINCT FROM public.ST_AsEWKB(NEW.geom))
  EXECUTE FUNCTION core.trg_shape_width_geom();

CREATE OR REPLACE VIEW core.v_rep_point_mismatch AS
SELECT f.id
FROM core.feature f
WHERE public.ST_AsEWKB(f.rep_point) IS DISTINCT FROM public.ST_AsEWKB(core.feature_rep_point(f.id));
