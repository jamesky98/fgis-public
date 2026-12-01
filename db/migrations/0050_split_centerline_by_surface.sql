-- 0050 中心線在自己的面的邊界切開：面外那段標為單線（決策紀錄第 23 條 2026-10-24 補充）
--
-- 0049 以「整筆圖徵沒有任何面」判斷單線：一條河（或同名相連的路）只有部分河段有面時，沒有面的那一段沒被標到，
-- 中心線預設關閉後就從地圖上消失（2026-10-24 NAS 實測：柳川有一段只剩名稱）。第 23 條原文是「沒有水域面的部分」。
-- 使用者決定（2026-10-24）：在面的邊界把中心線切開成兩個形狀，面外的標單線、面裡的不標。
-- （柳川的面在那一段中斷，是因為河道在地下、繪製者無法判斷形狀，之後人工修正；先這樣讓它畫得出來）
--
-- core.split_centerline_by_surface(圖徵, 最短長度)：規則只寫在這裡，migration 跑一次全部的交通、水系，
-- 重新匯入（tools/data/import_transport_water.py）也呼叫它。
--   - 只看還沒標單線的中心線；圖徵沒有面的不動（0049 已標）
--   - 面外的長度不到最短長度（預設 5 m：邊界上的毛邊）→ 不動
--   - 面裡的長度不到最短長度 → 整條標單線（不切）
--   - 兩邊都夠長 → 原本的形狀留下面裡那段（同一個形狀 id，版本 +1），面外那段另存一個新形狀、連到同一個圖徵、標單線；
--     來源、取得方式、比例尺照原本的
--   - 切的方法：用面的邊界切開線（ST_Split，段的方向照原本的線），每一段看中點在不在面裡。
--     不用 ST_Difference／ST_Intersection：NAS 的 GEOS 3.9 對「整條在面裡、沒碰到邊界」的線算反了（差集回整條、交集回空），
--     那條線會被當成全在面外而整條標單線（2026-10-24 試跑抓到；踩過的坑第三節）
--   - 接起相連的段之後，每一段的方向轉回原本的線（流向箭頭＝畫線方向，第 23 條；一般的 ST_LineMerge 可能接反）
-- 坐標都是 3826（公尺）。

SET LOCAL fgis.source = 'seed:0050';
SET LOCAL fgis.reason = '0050 中心線在自己的面的邊界切開，面外那段標單線（決策紀錄第 23 條 2026-10-24 補充）';

-- 把 g 的每一段轉成和 ref（原本的線）同方向：段的起點、終點投影到最近的原本那一段上，起點在後面就反轉
CREATE OR REPLACE FUNCTION core.orient_like(g geometry, ref geometry) RETURNS geometry
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT ST_Multi(ST_Collect(
    CASE WHEN ST_LineLocatePoint(r.part, ST_StartPoint(p.geom)) > ST_LineLocatePoint(r.part, ST_EndPoint(p.geom))
         THEN ST_Reverse(p.geom) ELSE p.geom END ORDER BY p.path))
  FROM ST_Dump(ST_Multi(g)) p
  CROSS JOIN LATERAL (
    SELECT q.geom AS part FROM ST_Dump(ST_Multi(ref)) q
    ORDER BY ST_Distance(q.geom, ST_LineInterpolatePoint(p.geom, 0.5)) LIMIT 1
  ) r
$$;

CREATE OR REPLACE FUNCTION core.split_centerline_by_surface(p_feature bigint, p_min_m numeric DEFAULT 5) RETURNS integer
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  surf geometry;
  r    record;
  ins  geometry;
  outs geometry;
  gid  bigint;
  n    integer := 0;
BEGIN
  SELECT ST_Union(g.geom) INTO surf
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.feature_id = p_feature AND fg.role = 'surface';
  IF surf IS NULL THEN
    RETURN 0;
  END IF;
  FOR r IN
    SELECT fg.geom_id, fg.min_zoom, fg.max_zoom, fg.src, g.geom, g.source_code, g.method_code
    FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
    WHERE fg.feature_id = p_feature AND fg.role = 'centerline' AND NOT fg.as_shape
    ORDER BY fg.geom_id
  LOOP
    -- 用面的邊界切開，每一段以中點判斷在面裡還是面外
    SELECT ST_Collect(p.geom) FILTER (WHERE ST_Covers(surf, ST_LineInterpolatePoint(p.geom, 0.5))),
           ST_Collect(p.geom) FILTER (WHERE NOT ST_Covers(surf, ST_LineInterpolatePoint(p.geom, 0.5)))
    INTO ins, outs
    FROM ST_Dump(ST_Split(r.geom, ST_Boundary(surf))) p
    WHERE ST_GeometryType(p.geom) = 'ST_LineString' AND ST_Length(p.geom) > 0;
    IF outs IS NULL OR ST_Length(outs) < p_min_m THEN
      CONTINUE;
    END IF;
    IF ins IS NULL OR ST_Length(ins) < p_min_m THEN
      UPDATE core.feature_geom SET as_shape = true WHERE feature_id = p_feature AND geom_id = r.geom_id AND role = 'centerline';
      n := n + 1;
      CONTINUE;
    END IF;
    -- 相連的段接起來，再把每一段轉回原本的方向。一般的 ST_LineMerge 可能把方向接反；保留方向的 ST_LineMerge(g, true)
    -- 要 GEOS 3.11，NAS 的 postgis/postgis:17-3.5 是對 GEOS 3.9 編譯的，不能用（2026-10-24 試跑；踩過的坑第三節）
    ins := core.orient_like(ST_LineMerge(ins), r.geom);
    outs := core.orient_like(ST_LineMerge(outs), r.geom);
    UPDATE core.geom SET geom = ins WHERE id = r.geom_id;
    INSERT INTO core.geom (geom, source_code, method_code) VALUES (outs, r.source_code, r.method_code) RETURNING id INTO gid;
    INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom, max_zoom, src, as_shape)
    VALUES (p_feature, gid, 'centerline', r.min_zoom, r.max_zoom, r.src, true);
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;
COMMENT ON FUNCTION core.split_centerline_by_surface(bigint, numeric) IS
  '中心線在自己的面的邊界切開，面外那段標單線；回傳處理了幾條（0050，決策紀錄第 23 條 2026-10-24 補充）';

-- 既有的交通、水系全部跑一次；各分類的條數寫在 NOTICE（部署紀錄看得到）
DO $$
DECLARE r record; n int; cnt jsonb := '{}'; k text; n_all int := 0; n_feat int := 0;
BEGIN
  FOR r IN
    SELECT f.id, pc.type_code
    FROM core.feature f
    JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND split_part(pc.type_code, '.', 1) IN ('TRN', 'WTR')
    WHERE EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = f.id AND s.role = 'surface')
      AND EXISTS (SELECT 1 FROM core.feature_geom c WHERE c.feature_id = f.id AND c.role = 'centerline' AND NOT c.as_shape)
    ORDER BY f.id
  LOOP
    n := core.split_centerline_by_surface(r.id);
    IF n > 0 THEN
      cnt := jsonb_set(cnt, ARRAY[r.type_code], to_jsonb(COALESCE((cnt ->> r.type_code)::int, 0) + n));
      n_all := n_all + n;
      n_feat := n_feat + 1;
    END IF;
  END LOOP;
  FOR k IN SELECT jsonb_object_keys(cnt) ORDER BY 1 LOOP
    RAISE NOTICE '0050 面外標單線：% %：% 條', k, (SELECT name_zh FROM core.feature_type WHERE code = k), cnt ->> k;
  END LOOP;
  RAISE NOTICE '0050 面外標單線：共 % 筆圖徵、% 條中心線', n_feat, n_all;
END $$;

REVOKE ALL ON FUNCTION core.orient_like(geometry, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.split_centerline_by_surface(bigint, numeric) FROM PUBLIC;
