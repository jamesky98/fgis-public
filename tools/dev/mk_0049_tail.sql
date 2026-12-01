-- ============================================================
-- 10. 既有資料：交通、水系的圖徵沒有任何面時，它的中心線標為單線（使用者 2026-10-23：直接做，不先確認筆數）
--     有面的不標（水利署河川有河道面、道路由路寬推出了道路面）。各類筆數寫在 NOTICE，部署紀錄看得到
-- ============================================================
DO $$
DECLARE counts jsonb; r record; n_all int := 0;
BEGIN
  -- 改資料的 WITH 只能在最上層（不能放在 FOR … IN 的查詢裡）：先改、把各分類的筆數收進 jsonb，再逐一印出
  WITH u AS (
    UPDATE core.feature_geom fg SET as_shape = true
    FROM core.feature_class pc
    WHERE pc.feature_id = fg.feature_id AND pc.is_primary AND split_part(pc.type_code, '.', 1) IN ('TRN', 'WTR')
      AND fg.role = 'centerline' AND NOT fg.as_shape
      AND NOT EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = fg.feature_id AND s.role = 'surface')
    RETURNING pc.type_code
  )
  SELECT COALESCE(jsonb_object_agg(type_code, n), '{}') INTO counts
  FROM (SELECT type_code, count(*) AS n FROM u GROUP BY type_code) c;
  FOR r IN SELECT e.key AS code, t.name_zh, e.value::int AS n
           FROM jsonb_each(counts) e LEFT JOIN core.feature_type t ON t.code = e.key ORDER BY e.key LOOP
    RAISE NOTICE '0049 標為單線：% %：% 條', r.code, r.name_zh, r.n;
    n_all := n_all + r.n;
  END LOOP;
  RAISE NOTICE '0049 標為單線：共 % 條中心線', n_all;
END $$;

-- ============================================================
-- 11. 新函式收回 PUBLIC（CLAUDE.md 第一節「改權限」）
-- ============================================================
REVOKE ALL ON FUNCTION edit.line_ends_changed(geometry, geometry, numeric) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.add_water_geom(bigint, text, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.split_water(bigint, integer, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.split_water(bigint, integer, jsonb) TO fgis_app;
