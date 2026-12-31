-- 0143 編輯頁讀圖層：一次挑好每個圖層要畫的形狀（決策紀錄第 49 條第 15 點「六、P0 結果」，使用者 2026-12-30「先修讀圖層」）
--
-- 原本每個圖層各查一次 edit.shape（WHERE layer = …、ORDER BY id LIMIT 5000），NAS 實測（3 km）一個圖層 3.7～6.4 秒：
--   1. layer 是函式算的（core.shape_layer），範圍內每一列都要呼叫一次；五個圖層就重複五次。
--   2. 共用給誰（LATERAL）、機敏過濾對範圍內的每一列都算完才排序取前 5,000。
--   3. 超過 5,000 個就照編號丟掉後面的，畫面上零星缺建物、沒有任何提示（市區 1.5 km 就有一萬多棟）。
-- 這支只挑「要畫哪些」：便宜的欄位先算、圖層的對照每種（主要分類、角色）只算一次、超過上限時留靠近畫面中心的、
-- 回傳那個圖層總共有幾個。其他欄位由後端用編號接 edit.shape 讀（共用給誰、機敏的規則仍只寫在那個 view）。
--
-- 看不到的機敏圖徵在這裡就先排除（否則總數會透露、名額也會被佔掉）；條件寫法同 0120 的外殼。
-- random_page_cost：資料庫在 SSD，預設的 4 會讓規劃器為了幾千列去掃整張表；只在這支裡調，不改全域。
--
-- 冒煙測試第 371、372 項；改壞開關 view_shapes_by_id、view_shapes_sens_open、view_shapes_total_cut、
-- view_shapes_inactive、view_shapes_merged。

CREATE FUNCTION edit.shapes_in_view(
  p_layers text[], p_w double precision, p_s double precision, p_e double precision, p_n double precision,
  p_inactive boolean, p_limit integer DEFAULT 5000)
RETURNS TABLE (in_layer text, shape_id bigint, of_feature bigint, layer_total integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER ROWS 100   -- 少估列數：後端接 edit.shape 時逐筆以主鍵查，不掃整張表
SET search_path = pg_catalog, public, pg_temp
SET plan_cache_mode = 'force_custom_plan' SET jit = 'off' SET random_page_cost = 1.1 SET work_mem = '16MB'
AS $$
DECLARE
  box geometry := ST_MakeEnvelope(p_w, p_s, p_e, p_n, 4326);
  cx  double precision := (p_w + p_e) / 2;
  cy  double precision := (p_s + p_n) / 2;
  kx  double precision := cos(radians((p_s + p_n) / 2));   -- 經度 1 度比緯度 1 度短
BEGIN
  RETURN QUERY
  WITH c AS MATERIALIZED (
    SELECT g.id AS gid, fg.feature_id AS fid, fg.role, fg.drawn, split_part(COALESCE(fg.type_code, pc.type_code), '.', 1) AS main,
           -- 外框離畫面中心多遠（蓋到中心＝0）；左右、上下取大的，留下來的範圍是方的
           GREATEST((ST_XMin(g.geom) - cx) * kx, (cx - ST_XMax(g.geom)) * kx, ST_YMin(g.geom) - cy, cy - ST_YMax(g.geom), 0) AS d
    FROM core.geom g
    JOIN core.feature_geom fg ON fg.geom_id = g.id
    JOIN core.feature f ON f.id = fg.feature_id
    JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
    WHERE g.geom && box
      AND f.status <> 'merged'
      AND (p_inactive OR f.status = 'active')
      AND NOT EXISTS (SELECT 1 FROM core.feature_sensitive x WHERE x.feature_id = f.id AND core.sens_scope() <> 'all')
  ), m AS MATERIALIZED (
    -- core.shape_layer 只看主要分類（代碼的第一段）與角色
    SELECT k.main, k.role, core.shape_layer(k.main, k.role) AS lay FROM (SELECT DISTINCT c.main, c.role FROM c) k
  ), r AS (
    SELECT m.lay, c.gid, c.fid,
           -- 共用的形狀（同一個 gid）排在一起、畫它的那筆在前
           row_number() OVER (PARTITION BY m.lay ORDER BY c.d, c.gid, c.drawn DESC, c.fid) AS rn,
           count(*) OVER (PARTITION BY m.lay)::integer AS total
    FROM c JOIN m ON m.main = c.main AND m.role = c.role
    WHERE m.lay = ANY (p_layers)
  )
  SELECT r.lay, r.gid, r.fid, r.total FROM r WHERE r.rn <= p_limit;
END
$$;
COMMENT ON FUNCTION edit.shapes_in_view(text[], double precision, double precision, double precision, double precision, boolean, integer) IS
  '編輯頁：範圍內每個圖層要畫哪些形狀（編號）與總數；超過上限留靠近中心的（0143）。其他欄位接 edit.shape';
REVOKE ALL ON FUNCTION edit.shapes_in_view(text[], double precision, double precision, double precision, double precision, boolean, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.shapes_in_view(text[], double precision, double precision, double precision, double precision, boolean, integer) TO fgis_app;
