-- 0127 搜尋的「重要優先」擴充到道路、水系、路口（決策紀錄第 12 條 2026-10-28 補充「後果」第 1 點；使用者 2026-11-30 決定）
--
-- 0056 起後台的重要地標可以是建物、道路、水系，但 api.search_features 的道路、水系、路口這幾支「是否重要」固定是 false，
-- 搜尋結果裡只有地標點會因重要而排前面。改成查 core.featured_landmark（同 pub.landmark_point.is_featured 的算法：有一列就算）。
-- 排序規則不變：級數 → 路口排後 → 距離 → 級數 → 重要 → sort_key → 名稱長度 → 編號；只是線也會帶重要。
--
-- 建物那一支不改：地圖上看得到的重要建物在 pub.landmark_point 裡（0056 第三段的代表點；主點是地標分類的在第二段），
-- 搜尋從地標點那一支找到它，排序第一層的級數是重要地標提前的出現級，同一筆只回一次。2026-11-30 NAS 試跑：建物那一支也改成查重要地標時，
-- 重要建物回傳的是 landmark/landmark_point，把建物那一支改回 false 第 332 項照樣通過——改了看不出效果，所以不改。
--
-- 改法：以資料庫裡生效中的定義為底稿（0118 用文字代換重建過全部 api 函式，0107 的原文不是生效中的版本；踩過的坑第五節），
-- 逐一代換這幾支的 false，每一處都要剛好代換一次，否則中止（定義和預期不同時不要靜靜跳過）。
-- 冒煙測試第 332 項（道路；建物是回歸檢查）；改壞開關 search_line_featured_off。

SET LOCAL fgis.source = 'seed:0127';
SET LOCAL fgis.reason = '0127 搜尋的重要優先擴充到建物與線';

DO $mig$
DECLARE
  fn regprocedure := 'api.search_features(text, double precision, double precision, integer)'::regprocedure;
  def text := pg_get_functiondef('api.search_features(text, double precision, double precision, integer)'::regprocedure);
  pair text[];
  -- {要找的片段, 換成}
  reps text[][] := ARRAY[
    ARRAY['tl.label_min_zoom, false, tl.sort_key,',
          'tl.label_min_zoom, EXISTS (SELECT 1 FROM core.featured_landmark fl WHERE fl.feature_id = tl.id), tl.sort_key,'],
    ARRAY['wl.label_min_zoom, false, wl.sort_key,',
          'wl.label_min_zoom, EXISTS (SELECT 1 FROM core.featured_landmark fl WHERE fl.feature_id = wl.id), wl.sort_key,'],
    ARRAY['wa.min_zoom, NULL::smallint, false, NULL::smallint,',
          'wa.min_zoom, NULL::smallint, EXISTS (SELECT 1 FROM core.featured_landmark fl WHERE fl.feature_id = wa.id), NULL::smallint,'],
    ARRAY['ta.min_zoom, NULL::smallint, false, NULL::smallint,',
          'ta.min_zoom, NULL::smallint, EXISTS (SELECT 1 FROM core.featured_landmark fl WHERE fl.feature_id = ta.id), NULL::smallint,']
  ];
  n int;
BEGIN
  FOREACH pair SLICE 1 IN ARRAY reps LOOP
    n := (length(def) - length(replace(def, pair[1], ''))) / length(pair[1]);
    IF n <> 1 THEN
      RAISE EXCEPTION '0127：api.search_features 裡「%」出現 % 次（應為 1）', pair[1], n;
    END IF;
    def := replace(def, pair[1], pair[2]);
  END LOOP;
  EXECUTE def;
  RAISE NOTICE '0127：% 的道路、水系、路口改查重要地標', fn;
END $mig$;
