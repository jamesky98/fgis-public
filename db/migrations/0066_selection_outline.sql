-- 0066 選到的圖徵畫形狀外框（使用者 2026-11-01 決定；開發期程第 12 項「重疊選取」之後滑過清單時也用同一套）
--
-- 原本搜尋選到時只在代表點上畫一個圈。改成：
-- 1. 兩個系統樣式（後台「樣式」分頁可以改，使用者選）：sys.select（選到的那一筆）、sys.select_group（它的 Group 子圖徵，另一種外框）。
--    種類是 line：線、面畫 stroke／strokeWidth／dash，casing 是下層的白色襯底；點（主點）照舊畫圈，用同一組顏色與粗細。
--    這兩個是系統用的，不能刪（admin.delete_style 擋 sys. 開頭的代碼）；分類的顯示設定也不該選它們（只是約定，不擋）。
-- 2. api.feature_outline(id)：一筆圖徵的形狀外框（經緯度 GeoJSON），瀏覽頁地圖點選、搜尋選到時畫。訪客也用得到：
--    只回地圖上看得到的——圖徵本身要在 core.v_visible_feature、分類沒設成不顯示；每個形狀的有效分類（幾何的分類，沒有時是主分類，0054）
--    也不能是不顯示的分類。角色：主點、區塊、建物面、面、中心線（出入口不畫）。
--    Group 的子圖徵（使用中、地圖上看得到的）一起回，標 part＝child（使用者 2026-11-01：子圖徵也顯示另一種外框）。
--    形狀在 3826 上先簡化 0.5 m（畫外框用，看不出差別；長的河川、道路才不會一次傳幾 MB），再轉經緯度、留 7 位小數。
--    圖徵不存在或地圖上看不到時回 NULL（後端回 404）。
--
-- 改壞開關（冒煙測試檔頭）：outline_any_status、outline_no_children（第 224 項）、select_style_deletable（第 225 項）。

SET LOCAL fgis.source = 'seed:0066';
SET LOCAL fgis.reason = '0066 選到的圖徵畫形狀外框（使用者 2026-11-01 決定）';

-- ============================================================
-- 1. 選取外框的樣式
-- ============================================================
-- 顏色沿用原本圓圈的橘紅色＋白色襯底；子圖徵用藍色虛線
INSERT INTO core.map_style (style_key, kind, style) VALUES
  ('sys.select', 'line', '{"stroke": "#d9480f", "strokeWidth": 3, "casing": {"color": "#ffffff", "width": 6}}'),
  ('sys.select_group', 'line', '{"stroke": "#1971c2", "strokeWidth": 2, "dash": "dash", "casing": {"color": "#ffffff", "width": 5}}')
ON CONFLICT (style_key) DO NOTHING;

-- 本體複製自 0030，只加 0066 那一段
CREATE OR REPLACE FUNCTION admin.delete_style(p_key text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE users text;
BEGIN
  -- 0066：系統用的樣式（選取外框）不能刪，只能改
  IF p_key LIKE 'sys.%' THEN
    RAISE EXCEPTION '樣式 % 是系統用的（地圖上選到的圖徵外框），只能修改、不能刪', p_key USING ERRCODE = 'check_violation';
  END IF;
  SELECT string_agg(DISTINCT t.name_zh, '、') INTO users
  FROM core.feature_type_display d JOIN core.feature_type t ON t.code = d.type_code WHERE d.style_key = p_key;
  IF users IS NOT NULL THEN
    RAISE EXCEPTION '樣式 % 還有分類在用（%），不能刪', p_key, users USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.map_style WHERE style_key = p_key;
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個樣式：%', p_key USING ERRCODE = 'no_data_found';
  END IF;
END $$;

-- ============================================================
-- 2. 一筆圖徵的形狀外框（地圖上看得到的）
-- ============================================================
CREATE OR REPLACE FUNCTION api.feature_outline(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH me AS (
    SELECT vf.id FROM core.v_visible_feature vf WHERE vf.id = p_id AND NOT pub.type_hidden(vf.primary_type)
  ),
  who AS (
    SELECT 'self'::text AS part, me.id FROM me
    UNION
    -- Group 的子圖徵：使用中的關係、子圖徵本身地圖上看得到
    SELECT 'child', r.from_feature
    FROM me
    JOIN core.feature_relation r ON r.to_feature = me.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
    JOIN core.v_visible_feature vf ON vf.id = r.from_feature AND NOT pub.type_hidden(vf.primary_type)
  ),
  sh AS (
    SELECT w.part, fg.feature_id, fg.role, fg.geom_id, g.geom
    FROM who w
    JOIN core.feature_geom fg ON fg.feature_id = w.id
    JOIN core.geom g ON g.id = fg.geom_id
    LEFT JOIN core.feature_class pc ON pc.feature_id = fg.feature_id AND pc.is_primary
    WHERE fg.role IN ('anchor', 'site', 'footprint', 'surface', 'centerline')
      AND NOT pub.type_hidden(COALESCE(fg.type_code, pc.type_code))
  )
  SELECT jsonb_build_object('id', p_id, 'shapes', COALESCE(
    (SELECT jsonb_agg(jsonb_build_object('part', sh.part, 'id', sh.feature_id, 'role', sh.role,
              'geom', ST_AsGeoJSON(ST_Transform(ST_SimplifyPreserveTopology(sh.geom, 0.5), 4326), 7)::jsonb)
            ORDER BY sh.part = 'self', sh.feature_id, sh.geom_id)
     FROM sh), '[]'::jsonb))
  WHERE EXISTS (SELECT 1 FROM me)
$$;
REVOKE ALL ON FUNCTION api.feature_outline(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.feature_outline(bigint) TO fgis_app;
