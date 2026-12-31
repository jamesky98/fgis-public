-- 0133 服務範圍開放到全世界（開發期程第 23 項 F1；決策紀錄第 1 條「F 階段」）
--
-- 1. 全部重做圖磚只排「有資料的格」。原本排的是全部資料的外框：臺灣之外加一筆，外框就跨到那裡
--    （東京一筆：約 7 萬格變成約 4,569 萬格，實際上幾乎全是空的）。沒排到的格照舊即時算，空的格很快。
-- 2. 特大的形狀（外框超過 1 平方度，約 100 km 見方）：不因為它排格（一個洲大的面在 z17 是幾億格），它蓋到的格即時算；
--    存檔時不展開它蓋到的格，改成全部重做。
-- 3. 搜尋「離畫面近的排前面」不限臺灣。
-- 4. 圖磚來源的說明（TileJSON 的 bounds）改成全世界。
-- 資料庫其他地方沒有範圍限制；寫入的坐標由後端檢查（經度 ±180、緯度 ±85：網頁地圖畫得到的範圍）。

-- ============================================================
-- 1. 特大的形狀
-- ============================================================
CREATE FUNCTION tile.huge(g geometry) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET jit = off AS $$
  SELECT (ST_XMax(g) - ST_XMin(g)) * (ST_YMax(g) - ST_YMin(g)) > 1
$$;
COMMENT ON FUNCTION tile.huge(geometry) IS '外框超過 1 平方度的特大形狀：不預先做它蓋到的格，改了就全部重做（0133）';
REVOKE ALL ON FUNCTION tile.huge(geometry) FROM PUBLIC;

-- ============================================================
-- 2. 全部排進佇列：由 z0 逐級往下四分，子格裡沒有資料就不再往下（子格含緩衝的範圍一定在上一級的範圍內，不會漏）。
--    判斷「格裡有沒有資料」和 tile.cells_for 相同：格的查詢範圍碰到形狀的外框
-- ============================================================
CREATE OR REPLACE FUNCTION tile.enqueue_all() RETURNS integer
LANGUAGE plpgsql SET jit = off SET enable_seqscan = off AS $$
DECLARE n integer := 0; zmin integer := lower(tile.prebuilt_zooms()); zmax integer := upper(tile.prebuilt_zooms()) - 1;
BEGIN
  WITH RECURSIVE t(z, x, y) AS (
    SELECT 0, 0, 0
    UNION ALL
    SELECT c.z, c.x, c.y
    FROM t, LATERAL (SELECT t.z + 1, 2 * t.x + dx, 2 * t.y + dy FROM generate_series(0, 1) dx, generate_series(0, 1) dy) c(z, x, y)
    WHERE t.z < zmax
      AND EXISTS (SELECT 1 FROM core.geom g WHERE g.geom && pub.tile_query_box(c.z, c.x, c.y) AND NOT tile.huge(g.geom))
  )
  INSERT INTO tile.queue (z, x, y)
  SELECT t.z, t.x, t.y FROM t WHERE t.z >= zmin
  ON CONFLICT (z, x, y) DO UPDATE SET queued_at = clock_timestamp();
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;
COMMENT ON FUNCTION tile.enqueue_all() IS '有資料的 z11～z17 的格全部排進佇列（0133：只看有資料的格，不是全部資料的外框；特大的形狀不算）';

-- ============================================================
-- 3. 照生效中的定義代換；每一處都要恰好出現一次，否則整支退回
-- ============================================================
CREATE FUNCTION pg_temp.sub1(fn text, a text, b text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE def text := replace(pg_get_functiondef(fn::regprocedure), E'\r', '');
BEGIN
  IF (length(def) - length(replace(def, a, ''))) / length(a) <> 1 THEN
    RAISE EXCEPTION '0133：% 裡「%」不是恰好出現 1 次', fn, a;
  END IF;
  EXECUTE replace(def, a, b);
END $f$;

DO $$
BEGIN
  -- 特大的形狀不展開它蓋到的格，改成全部重做（有關係的圖徵的形狀也算）
  PERFORM pg_temp.sub1('tile.mark(bigint[], geometry[])', 'cells tile.cell[]; n integer;', 'cells tile.cell[]; n integer; big boolean;');
  PERFORM pg_temp.sub1('tile.mark(bigint[], geometry[])',
    'SELECT array_agg(DISTINCT c) INTO cells FROM g, tile.cells_for(g.geom) c;',
    E'SELECT array_agg(DISTINCT c) FILTER (WHERE c IS NOT NULL), bool_or(tile.huge(g.geom)) INTO cells, big\n'
    '  FROM g LEFT JOIN LATERAL tile.cells_for(CASE WHEN NOT tile.huge(g.geom) THEN g.geom END) c ON true;\n'
    '  IF big THEN\n    RETURN tile.invalidate_all();\n  END IF;');
  -- 緯度超過 ±85.05 的不能轉 3857（匯入的資料可能有）
  PERFORM pg_temp.sub1('tile.cells_for(geometry)',
    'ST_Transform(ST_Envelope(g), 3857)',
    'ST_Transform(ST_MakeEnvelope(GREATEST(-180, ST_XMin(g)), LEAST(85.06, GREATEST(-85.06, ST_YMin(g))), '
    'LEAST(180, ST_XMax(g)), LEAST(85.06, GREATEST(-85.06, ST_YMax(g))), 4326), 3857)');
  PERFORM pg_temp.sub1('api.search_features(text, double precision, double precision, integer)',
    'near_lon BETWEEN 118 AND 124 AND near_lat BETWEEN 21 AND 27', 'near_lon BETWEEN -180 AND 180 AND near_lat BETWEEN -90 AND 90');
END $$;

-- ============================================================
-- 4. 圖磚來源的說明
-- ============================================================
DO $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN SELECT p.oid::regprocedure::text AS fn, d.description AS c
           FROM pg_proc p JOIN pg_namespace s ON s.oid = p.pronamespace AND s.nspname = 'pub'
           JOIN pg_description d ON d.objoid = p.oid AND d.classoid = 'pg_proc'::regclass
           WHERE d.description ~ '\[118, *21, *124, *27\]' LOOP
    EXECUTE format('COMMENT ON FUNCTION %s IS %L', r.fn, regexp_replace(r.c, '\[118, *21, *124, *27\]', '[-180,-85.0511,180,85.0511]'));
    n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE EXCEPTION '0133：沒有找到圖磚來源的範圍說明'; END IF;
END $$;
