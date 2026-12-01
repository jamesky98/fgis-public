-- 0067 選到的地標點改畫「放大的圖示＋凸顯色的外框」，不畫圓圈（使用者 2026-11-01 決定）
--
-- 0066 的主點在前端畫成圓圈；使用者改成：照那個點在地圖上的圖示畫，但放大，圖示的外框（下層，樣式的 outline）加寬、換成凸顯色。
-- 前端要知道那個點用哪個樣式，所以 api.feature_outline 的點改從 pub.landmark_point 取（地圖上畫的就是它，規則只寫在那一份）：
-- 1. 每一筆（自己與 Group 子圖徵）在 pub.landmark_point 有一列時，回一個點：geom＝那一列的位置，styleKey、featured＝樣式代碼、是不是重要地標。
--    role：有主點的是 anchor，由面推導的（is_derived，例如只有區塊的地標）是 derived。
--    重要的建物在小比例尺也有一個點（0056 第三段），一樣回。
-- 2. 那一筆在 pub.landmark_point 有列時，主點不再另外回（同一個位置畫兩次）；沒有列的主點（例如主點的分類不是地標）照舊回，前端畫圈。
-- 其他（權限、只回地圖上看得到的、Group 子圖徵、簡化）同 0066。本體複製自 0066，只改 0067 那幾段：CREATE OR REPLACE（保留權限）。
-- 3. 點的凸顯色另設系統樣式 sys.select_point（使用者 2026-11-01 選）：線樣式，stroke＝圖示外框（下層）的顏色、strokeWidth＝它的寬度。
--    預設亮黃色：沿用 sys.select 的橘紅色時，重要地標的紅色星形（#c0392b）外面那一圈幾乎看不出來（瀏覽器實測）。
--    線、面外框照舊 sys.select；Group 子圖徵的點照舊 sys.select_group（藍色）。系統樣式不能刪（0066 的 admin.delete_style 擋 sys. 開頭）。
--
-- 改壞開關（冒煙測試檔頭）：outline_no_point_style、outline_point_twice（第 226 項）。

SET LOCAL fgis.source = 'seed:0067';
SET LOCAL fgis.reason = '0067 選到的地標點畫放大的圖示（使用者 2026-11-01 決定）';

INSERT INTO core.map_style (style_key, kind, style) VALUES
  ('sys.select_point', 'line', '{"stroke": "#ffd43b", "strokeWidth": 4}')
ON CONFLICT (style_key) DO NOTHING;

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
  -- 0067：地圖上畫的點（逐筆以 id 查，OFFSET 0 不讓規劃器把 view 攤平到外面）
  pt AS (
    SELECT w.part, lp.id AS feature_id, CASE WHEN lp.is_derived THEN 'derived' ELSE 'anchor' END AS role, 0::bigint AS geom_id,
           lp.geom, lp.style_key, lp.is_featured
    FROM who w
    CROSS JOIN LATERAL (SELECT * FROM pub.landmark_point l WHERE l.id = w.id OFFSET 0 LIMIT 1) lp
  ),
  sh AS (
    SELECT w.part, fg.feature_id, fg.role, fg.geom_id, g.geom, NULL::text AS style_key, NULL::boolean AS is_featured
    FROM who w
    JOIN core.feature_geom fg ON fg.feature_id = w.id
    JOIN core.geom g ON g.id = fg.geom_id
    LEFT JOIN core.feature_class pc ON pc.feature_id = fg.feature_id AND pc.is_primary
    WHERE fg.role IN ('anchor', 'site', 'footprint', 'surface', 'centerline')
      AND NOT pub.type_hidden(COALESCE(fg.type_code, pc.type_code))
      -- 0067：地圖上有點的，主點由 pt 回
      AND NOT (fg.role = 'anchor' AND EXISTS (SELECT 1 FROM pt WHERE pt.feature_id = fg.feature_id))
    UNION ALL
    SELECT * FROM pt
  )
  SELECT jsonb_build_object('id', p_id, 'shapes', COALESCE(
    (SELECT jsonb_agg(jsonb_build_object('part', sh.part, 'id', sh.feature_id, 'role', sh.role,
              'geom', ST_AsGeoJSON(ST_Transform(ST_SimplifyPreserveTopology(sh.geom, 0.5), 4326), 7)::jsonb)
              || CASE WHEN sh.style_key IS NOT NULL THEN jsonb_build_object('styleKey', sh.style_key, 'featured', sh.is_featured) ELSE '{}'::jsonb END
            ORDER BY sh.part = 'self', sh.feature_id, sh.geom_id)
     FROM sh), '[]'::jsonb))
  WHERE EXISTS (SELECT 1 FROM me)
$$;
REVOKE ALL ON FUNCTION api.feature_outline(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.feature_outline(bigint) TO fgis_app;
