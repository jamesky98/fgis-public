-- 0100 預先做好的向量圖磚（決策紀錄第 39 條，2026-11-20 使用者定案）
--
-- 問題：Martin 只有記憶體快取，部署重啟就清空、第一次看的地方也要現算；沒快取時開圖約 5.6～6.4 s（0099 之後）。
-- 做法：
--   1. z11～z17 預先做好存在 tile.cache（一格一個來源一列；空的格存 NULL，不必再算）；z18～z20 照舊即時算。
--      全部約 1.8 萬格 × 10 層（2026-11-20 量：單執行緒約 46 分、34 MB；跳過沒有資料的格約 15 分）。
--   2. 原本的 10 支 pub.tile_* 搬到 tile schema（定義、SET jit = off、權限、註解都跟著走）；pub.tile_* 改成先查 tile.cache，沒有才呼叫 tile.tile_*。
--      Martin 照舊發布 pub 的函式（auto_publish 會把 pub 裡 (z,x,y)→bytea 的函式都發布，所以計算用的不能留在 pub）。
--   3. 影響圖磚的表加上「記下要重做的格」的觸發器（t98_tile_dirty_*，每個指令一次、用轉換表看改了哪幾列）：
--      - 圖徵層級的表：變動的圖徵（改前、改後）＋有關係的圖徵（core.feature_relation 兩個方向，含 Group、坐落於）的全部幾何，
--        連同直接改到的幾何（改前、改後），用圖磚挑資料的同一個 pub.tile_query_box 算出 z11～z17 蓋到的格；
--        **先排進 tile.queue、再刪掉 tile.cache 的那幾格（10 層全部）**——刪掉後即時算，不會看到舊圖。
--        不分是哪一層：圖層之間有相依（建物名稱看地標點、小比例尺的地標點圖層畫建物代表點、Group 子圖徵晚幾級出現），逐層判斷容易漏。
--      - 全面性的設定（分類、顯示設定、狀態、對照、層級、系統參數、圖層）與 TRUNCATE：全部重做（tile.invalidate_all）。
--      - 一個指令改到 5,000 筆以上的圖徵或幾何（匯入、整批重算）：也全部重做。
--   4. 後端用 3 條連線呼叫 tile.build_next() 一格一格補做（佇列 FOR UPDATE SKIP LOCKED）；部署腳本在套用了 migration 時呼叫 tile.invalidate_all()。
-- 同時做與編輯：做到一半有人改了同一格，編輯的觸發器要更新那一列佇列，會等這一格做完（列鎖），接著刪掉剛做好的（舊的）再排一次；
-- 編輯還沒提交時佇列那一列被鎖住，補做會跳過，提交後才做（讀到新的資料）。
-- 冒煙測試第 264～268 項；改壞開關 tile_cache_ignored、tile_dirty_off、tile_dirty_no_relation、tile_all_off、tile_build_empty、tile_cache_public。

-- ============================================================
-- 1. schema、預先做的級數與來源（只寫在這裡）
-- ============================================================
CREATE SCHEMA IF NOT EXISTS tile;
REVOKE ALL ON SCHEMA tile FROM PUBLIC;
GRANT USAGE ON SCHEMA tile TO martin_ro;

CREATE OR REPLACE FUNCTION tile.prebuilt_zooms() RETURNS int4range
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$ SELECT int4range(11, 17, '[]') $$;
COMMENT ON FUNCTION tile.prebuilt_zooms() IS '預先做好存在 tile.cache 的級數（z11～z17；z18 以上即時算，決策紀錄第 39 條）';

CREATE OR REPLACE FUNCTION tile.sources() RETURNS text[]
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT ARRAY['building', 'landmark_point', 'landmark_area', 'transport_line', 'transport_area', 'transport_single',
               'water_line', 'water_area', 'water_single', 'extra']
$$;
COMMENT ON FUNCTION tile.sources() IS '預先做的圖磚來源（pub.tile_<來源>；新增圖磚函式時加在這裡，0100 的檢查會擋漏掉的）';

-- ============================================================
-- 2. 計算用的函式搬到 tile（定義、SET jit = off、權限、註解都跟著走）
-- ============================================================
DO $$
DECLARE s text;
BEGIN
  FOREACH s IN ARRAY tile.sources() LOOP
    EXECUTE format('ALTER FUNCTION pub.%I(integer, integer, integer) SET SCHEMA tile', 'tile_' || s);
  END LOOP;
END $$;

-- ============================================================
-- 3. 快取與佇列
-- ============================================================
CREATE TABLE IF NOT EXISTS tile.cache (
  source   text NOT NULL,
  z        smallint NOT NULL,
  x        integer NOT NULL,
  y        integer NOT NULL,
  mvt      bytea,                                   -- NULL＝這一格這一層沒有東西（照樣算命中，不必再算）
  built_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (z, x, y, source)
);
COMMENT ON TABLE tile.cache IS '預先做好的圖磚（z11～z17；決策紀錄第 39 條）。有變動時觸發器刪掉相關的格、排進 tile.queue，後端補做';

CREATE TABLE IF NOT EXISTS tile.queue (
  z         smallint NOT NULL,
  x         integer NOT NULL,
  y         integer NOT NULL,
  queued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (z, x, y)
);
CREATE INDEX IF NOT EXISTS queue_order_idx ON tile.queue (z, queued_at);
COMMENT ON TABLE tile.queue IS '要（重新）做的格；一格做 10 層。後端以 tile.build_next() 一格一格做';

-- 全部重做的要求（一列）：觸發器只記時間、清快取（便宜），排進佇列由補做的第一次呼叫做（要算整個範圍的格，約數秒）
CREATE TABLE IF NOT EXISTS tile.state (
  id               boolean PRIMARY KEY DEFAULT true CHECK (id),
  all_requested_at timestamptz
);
INSERT INTO tile.state (id) VALUES (true) ON CONFLICT DO NOTHING;
COMMENT ON TABLE tile.state IS '全部重做的要求：all_requested_at 不是 NULL 時，tile.build_next() 先把資料範圍的格全部排進佇列';

REVOKE ALL ON tile.cache, tile.queue, tile.state FROM PUBLIC;
GRANT SELECT ON tile.cache TO martin_ro;

-- ============================================================
-- 4. pub.tile_*：先查快取，沒有才即時算
-- ============================================================
DO $do$  -- 外層不能用 $$：裡面的 $f$$w$ 含有 $$，會提早結束（2026-11-20 試跑）
DECLARE s text; cmt text;
BEGIN
  FOREACH s IN ARRAY tile.sources() LOOP
    EXECUTE format($w$
CREATE OR REPLACE FUNCTION pub.%1$I(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE SET jit = off AS $f$
DECLARE m bytea;
BEGIN
  -- 0100：z11～z17 先查預先做好的（tile.cache；決策紀錄第 39 條），沒有才即時算
  IF z <@ tile.prebuilt_zooms() THEN
    SELECT c.mvt INTO m FROM tile.cache c WHERE c.z = $1 AND c.x = $2 AND c.y = $3 AND c.source = %2$L;
    IF FOUND THEN
      RETURN m;
    END IF;
  END IF;
  RETURN tile.%1$I(z, x, y);
END $f$$w$, 'tile_' || s, s);
    -- Martin 讀函式註解當 TileJSON 的設定（範圍等，0007）：照搬
    SELECT obj_description(format('tile.%I(integer, integer, integer)', 'tile_' || s)::regprocedure, 'pg_proc') INTO cmt;
    EXECUTE format('COMMENT ON FUNCTION pub.%I(integer, integer, integer) IS %L', 'tile_' || s, cmt);
    EXECUTE format('REVOKE ALL ON FUNCTION pub.%I(integer, integer, integer) FROM PUBLIC', 'tile_' || s);
    EXECUTE format('GRANT EXECUTE ON FUNCTION pub.%I(integer, integer, integer) TO martin_ro', 'tile_' || s);
  END LOOP;
END $do$;

-- ============================================================
-- 5. 一個幾何蓋到的預先做的格：與圖磚挑資料同一個 pub.tile_query_box（幾何的外框 && 格的查詢框）
-- ============================================================
DO $$ BEGIN
  IF to_regtype('tile.cell') IS NULL THEN
    CREATE TYPE tile.cell AS (z smallint, x integer, y integer);
  END IF;
END $$;

-- jit = off（第 9 節的檢查）：三個 generate_series 各估 1,000 列，估計成本到 7 億、遠超過 jit_above_cost，
-- 每次呼叫先 JIT 編譯約 0.5 s，實際只要 2 ms（2026-11-20 試跑：一次小編輯 490～690 ms，關掉觸發器 0.4～2.5 ms）。
-- 加了 SET 就不會被內嵌，tile.mark 對每個幾何呼叫一次，不影響
CREATE OR REPLACE FUNCTION tile.cells_for(g geometry) RETURNS SETOF tile.cell
LANGUAGE sql STABLE PARALLEL SAFE SET jit = off ROWS 30 AS $$
  -- 先在 3857 由外框估出候選的格（前後各多半格，涵蓋 64/4096 的緩衝與坐標轉換的偏差），再用 tile_query_box 精確挑
  WITH e AS (SELECT ST_Transform(ST_Envelope(g), 3857) AS b WHERE g IS NOT NULL AND NOT ST_IsEmpty(g)),
  r AS (SELECT z, 40075016.685578488 / (2 ^ z) AS sz, e.b
        FROM e, generate_series(lower(tile.prebuilt_zooms()), upper(tile.prebuilt_zooms()) - 1) z)
  SELECT r.z::smallint, cx, cy
  FROM r,
       generate_series(GREATEST(0, floor((ST_XMin(r.b) + 20037508.342789244) / r.sz - 0.5)::int),
                       LEAST((2 ^ r.z)::int - 1, floor((ST_XMax(r.b) + 20037508.342789244) / r.sz + 0.5)::int)) cx,
       generate_series(GREATEST(0, floor((20037508.342789244 - ST_YMax(r.b)) / r.sz - 0.5)::int),
                       LEAST((2 ^ r.z)::int - 1, floor((20037508.342789244 - ST_YMin(r.b)) / r.sz + 0.5)::int)) cy
  WHERE pub.tile_query_box(r.z, cx, cy) && g
$$;

-- ============================================================
-- 6. 全部重做、標記要重做的格
-- ============================================================
CREATE OR REPLACE FUNCTION tile.invalidate_all() RETURNS integer
LANGUAGE plpgsql SET jit = off AS $$
BEGIN
  -- 等做到一半的格做完（補做時對佇列有 ROW EXCLUSIVE），之後開始的補做要等這個交易提交：不會把舊的寫回快取
  LOCK TABLE tile.queue IN SHARE ROW EXCLUSIVE MODE;
  UPDATE tile.state SET all_requested_at = clock_timestamp();
  DELETE FROM tile.cache;
  PERFORM pg_notify('fgis_tile_queue', 'all');
  RETURN 0;
END $$;
COMMENT ON FUNCTION tile.invalidate_all() IS '全部重做：清掉快取、記下要求（補做的第一次呼叫把資料範圍的 z11～z17 全部排進佇列）；部署套用了 migration 時、全面性的設定改了時';

CREATE OR REPLACE FUNCTION tile.enqueue_all() RETURNS integer
LANGUAGE plpgsql SET jit = off AS $$
DECLARE e box2d; n integer := 0;
BEGIN
  SELECT ST_Extent(g.geom) INTO e FROM core.geom g;
  IF e IS NOT NULL THEN
    INSERT INTO tile.queue (z, x, y)
    SELECT DISTINCT c.z, c.x, c.y FROM tile.cells_for(ST_SetSRID(e::geometry, 3826)) c
    ON CONFLICT (z, x, y) DO UPDATE SET queued_at = clock_timestamp();
    GET DIAGNOSTICS n = ROW_COUNT;
  END IF;
  RETURN n;
END $$;
COMMENT ON FUNCTION tile.enqueue_all() IS '資料範圍（core.geom 的外框）蓋到的 z11～z17 全部排進佇列';

CREATE OR REPLACE FUNCTION tile.mark(fids bigint[], geoms geometry[]) RETURNS integer
LANGUAGE plpgsql SET jit = off AS $$
DECLARE cells tile.cell[]; n integer;
BEGIN
  fids := ARRAY(SELECT DISTINCT f FROM unnest(fids) f WHERE f IS NOT NULL);
  geoms := ARRAY(SELECT g FROM unnest(geoms) g WHERE g IS NOT NULL);
  IF cardinality(fids) + cardinality(geoms) = 0 THEN
    RETURN 0;
  END IF;
  IF cardinality(fids) > 5000 OR cardinality(geoms) > 5000 THEN
    RETURN tile.invalidate_all();
  END IF;
  WITH f AS (SELECT unnest(fids) AS id),
  -- 有關係的圖徵（Group 的父子、坐落於等，兩個方向；結束的關係也算：結束本身就是變動）
  rel AS (SELECT id FROM f
          UNION SELECT r.to_feature FROM core.feature_relation r JOIN f ON r.from_feature = f.id
          UNION SELECT r.from_feature FROM core.feature_relation r JOIN f ON r.to_feature = f.id),
  g AS (SELECT gg.geom FROM rel JOIN core.feature_geom fg ON fg.feature_id = rel.id JOIN core.geom gg ON gg.id = fg.geom_id
        UNION ALL SELECT unnest(geoms))
  SELECT array_agg(DISTINCT c) INTO cells FROM g, tile.cells_for(g.geom) c;
  IF cells IS NULL THEN
    RETURN 0;
  END IF;
  -- 先排進佇列（做到一半的格會等它做完），再刪快取
  INSERT INTO tile.queue (z, x, y) SELECT c.z, c.x, c.y FROM unnest(cells) c
  ON CONFLICT (z, x, y) DO UPDATE SET queued_at = clock_timestamp();
  GET DIAGNOSTICS n = ROW_COUNT;
  DELETE FROM tile.cache t USING unnest(cells) c WHERE t.z = c.z AND t.x = c.x AND t.y = c.y;
  PERFORM pg_notify('fgis_tile_queue', '');
  RETURN n;
END $$;
COMMENT ON FUNCTION tile.mark(bigint[], geometry[]) IS '這些圖徵（連同有關係的圖徵）與幾何蓋到的格：排進佇列、刪掉快取（10 層全部）';

-- ============================================================
-- 7. 觸發器：每個指令一次，用轉換表看改了哪幾列（TG_ARGV[0] 是這張表的種類）
-- ============================================================
CREATE OR REPLACE FUNCTION tile.trg_dirty() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public SET jit = off AS $$
DECLARE fids bigint[] := '{}'; geoms geometry[] := '{}';
BEGIN
  -- PL/pgSQL 依觸發的表分開編譯，各分支的轉換表欄位只在那張表用到
  CASE TG_ARGV[0]
    WHEN 'all' THEN
      PERFORM tile.invalidate_all();
      RETURN NULL;
    WHEN 'feature' THEN
      IF TG_OP <> 'INSERT' THEN fids := fids || ARRAY(SELECT o.id FROM o); END IF;
      IF TG_OP <> 'DELETE' THEN fids := fids || ARRAY(SELECT n.id FROM n); END IF;
    WHEN 'feature_id' THEN
      IF TG_OP <> 'INSERT' THEN fids := fids || ARRAY(SELECT o.feature_id FROM o); END IF;
      IF TG_OP <> 'DELETE' THEN fids := fids || ARRAY(SELECT n.feature_id FROM n); END IF;
    WHEN 'feature_geom' THEN
      -- 拿掉的連結：那個幾何（如果還在）也要算
      IF TG_OP <> 'INSERT' THEN
        fids := fids || ARRAY(SELECT o.feature_id FROM o);
        geoms := geoms || ARRAY(SELECT g.geom FROM core.geom g JOIN o ON o.geom_id = g.id);
      END IF;
      IF TG_OP <> 'DELETE' THEN fids := fids || ARRAY(SELECT n.feature_id FROM n); END IF;
    WHEN 'geom' THEN
      -- 改前、改後的形狀，連同用到這個幾何的圖徵
      IF TG_OP <> 'INSERT' THEN
        geoms := geoms || ARRAY(SELECT o.geom FROM o);
        fids := fids || ARRAY(SELECT fg.feature_id FROM core.feature_geom fg JOIN o ON o.id = fg.geom_id);
      END IF;
      IF TG_OP <> 'DELETE' THEN
        geoms := geoms || ARRAY(SELECT n.geom FROM n);
        fids := fids || ARRAY(SELECT fg.feature_id FROM core.feature_geom fg JOIN n ON n.id = fg.geom_id);
      END IF;
    WHEN 'relation' THEN
      IF TG_OP <> 'INSERT' THEN fids := fids || ARRAY(SELECT o.from_feature FROM o) || ARRAY(SELECT o.to_feature FROM o); END IF;
      IF TG_OP <> 'DELETE' THEN fids := fids || ARRAY(SELECT n.from_feature FROM n) || ARRAY(SELECT n.to_feature FROM n); END IF;
    ELSE
      RAISE EXCEPTION 'tile.trg_dirty：不認得的種類 %', TG_ARGV[0];
  END CASE;
  PERFORM tile.mark(fids, geoms);
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION tile.trg_dirty() FROM PUBLIC;

DO $$
DECLARE t text; kind text;
BEGIN
  -- 圖徵層級：只重做相關的格
  FOR t, kind IN VALUES
    ('core.feature', 'feature'), ('core.geom', 'geom'), ('core.feature_geom', 'feature_geom'),
    ('core.feature_class', 'feature_id'), ('core.feature_name', 'feature_id'), ('core.featured_landmark', 'feature_id'),
    ('core.feature_geom_class', 'feature_id'), ('core.feature_zoom_auto', 'feature_id'), ('core.feature_relation', 'relation')
  LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS t98_tile_dirty_i ON %s', t);
    EXECUTE format('DROP TRIGGER IF EXISTS t98_tile_dirty_u ON %s', t);
    EXECUTE format('DROP TRIGGER IF EXISTS t98_tile_dirty_d ON %s', t);
    EXECUTE format('DROP TRIGGER IF EXISTS t98_tile_dirty_t ON %s', t);
    EXECUTE format('CREATE TRIGGER t98_tile_dirty_i AFTER INSERT ON %s REFERENCING NEW TABLE AS n '
                   'FOR EACH STATEMENT EXECUTE FUNCTION tile.trg_dirty(%L)', t, kind);
    EXECUTE format('CREATE TRIGGER t98_tile_dirty_u AFTER UPDATE ON %s REFERENCING OLD TABLE AS o NEW TABLE AS n '
                   'FOR EACH STATEMENT EXECUTE FUNCTION tile.trg_dirty(%L)', t, kind);
    EXECUTE format('CREATE TRIGGER t98_tile_dirty_d AFTER DELETE ON %s REFERENCING OLD TABLE AS o '
                   'FOR EACH STATEMENT EXECUTE FUNCTION tile.trg_dirty(%L)', t, kind);
    EXECUTE format('CREATE TRIGGER t98_tile_dirty_t AFTER TRUNCATE ON %s '
                   'FOR EACH STATEMENT EXECUTE FUNCTION tile.trg_dirty(%L)', t, 'all');
  END LOOP;
  -- 全面性的設定：全部重做
  FOREACH t IN ARRAY ARRAY['core.feature_type', 'core.feature_type_display', 'ref.feature_status', 'core.feature_type_mapping',
                           'ref.feature_level', 'core.app_setting', 'core.map_layer', 'core.map_layer_main'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS t98_tile_dirty ON %s', t);
    EXECUTE format('CREATE TRIGGER t98_tile_dirty AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON %s '
                   'FOR EACH STATEMENT EXECUTE FUNCTION tile.trg_dirty(%L)', t, 'all');
  END LOOP;
END $$;

-- ============================================================
-- 8. 補做：一次一格（10 層），後端 3 條連線輪流呼叫；回傳做了哪一格，沒有要做的回 NULL
-- ============================================================
CREATE OR REPLACE FUNCTION tile.build_next() RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public SET jit = off AS $$
DECLARE c record; q geometry; empty boolean; s text; m bytea; n integer;
BEGIN
  -- 和「全部重做」互斥：它要等這裡做完（不然它清快取之後，這裡才把舊的寫回去），這裡也要等它提交
  LOCK TABLE tile.queue IN ROW EXCLUSIVE MODE;
  -- 有全部重做的要求：先把範圍的格全部排進佇列（只有一條連線做，其他的跳過這一步）
  PERFORM 1 FROM tile.state WHERE all_requested_at IS NOT NULL FOR UPDATE SKIP LOCKED;
  IF FOUND THEN
    n := tile.enqueue_all();
    UPDATE tile.state SET all_requested_at = NULL;
    RETURN format('全部排進佇列 %s 格', n);
  END IF;
  SELECT t.z, t.x, t.y INTO c FROM tile.queue t ORDER BY t.z, t.queued_at FOR UPDATE SKIP LOCKED LIMIT 1;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  q := pub.tile_query_box(c.z, c.x, c.y);
  -- 格裡沒有任何幾何：10 層都是空的，不必一支支算
  empty := q IS NULL OR NOT EXISTS (SELECT 1 FROM core.geom g WHERE g.geom && q);
  FOREACH s IN ARRAY tile.sources() LOOP
    IF empty THEN
      m := NULL;
    ELSE
      EXECUTE format('SELECT tile.%I($1, $2, $3)', 'tile_' || s) INTO m USING c.z::integer, c.x, c.y;
    END IF;
    INSERT INTO tile.cache (source, z, x, y, mvt, built_at) VALUES (s, c.z, c.x, c.y, m, clock_timestamp())
    ON CONFLICT (z, x, y, source) DO UPDATE SET mvt = EXCLUDED.mvt, built_at = EXCLUDED.built_at;
  END LOOP;
  DELETE FROM tile.queue t WHERE t.z = c.z AND t.x = c.x AND t.y = c.y;
  RETURN format('%s/%s/%s%s', c.z, c.x, c.y, CASE WHEN empty THEN ' 空' ELSE '' END);
END $$;
COMMENT ON FUNCTION tile.build_next() IS '做佇列裡最前面的一格（級數小的先做）；後端呼叫（決策紀錄第 39 條）';

CREATE OR REPLACE FUNCTION tile.status() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog SET jit = off AS $$
  SELECT jsonb_build_object(
    'queued', (SELECT count(*) FROM tile.queue),
    'allRequestedAt', (SELECT all_requested_at FROM tile.state),
    'oldestQueuedAt', (SELECT min(queued_at) FROM tile.queue),
    'cachedCells', (SELECT count(*) FROM tile.cache WHERE source = 'building'),
    'lastBuiltAt', (SELECT max(built_at) FROM tile.cache))
$$;
COMMENT ON FUNCTION tile.status() IS '預先做圖磚的進度（/api/health）';

REVOKE ALL ON FUNCTION tile.build_next(), tile.status(), tile.invalidate_all(), tile.enqueue_all(), tile.mark(bigint[], geometry[]),
                       tile.cells_for(geometry), tile.prebuilt_zooms(), tile.sources() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tile.build_next(), tile.status() TO fgis_app;
-- pub.tile_* 以 martin_ro 的身分執行，要讀得到這兩支
GRANT EXECUTE ON FUNCTION tile.prebuilt_zooms() TO martin_ro;

-- ============================================================
-- 9. 檢查：每個來源都有 pub 與 tile 兩支、都關 JIT、pub 的有查快取；第一次全部排進佇列
-- ============================================================
DO $$
DECLARE missing text;
BEGIN
  SELECT string_agg(s, '、') INTO missing
  FROM unnest(tile.sources()) s
  WHERE to_regprocedure(format('pub.tile_%s(integer, integer, integer)', s)) IS NULL
     OR to_regprocedure(format('tile.tile_%s(integer, integer, integer)', s)) IS NULL;
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION '0100：這些來源少了 pub 或 tile 的圖磚函式：%', missing;
  END IF;
  SELECT string_agg(p.oid::regprocedure::text, '、') INTO missing
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname IN ('pub', 'tile') AND p.proname LIKE 'tile\_%' AND p.prorettype = 'bytea'::regtype
    AND (NOT COALESCE('jit=off' = ANY (p.proconfig), false) OR (n.nspname = 'pub' AND p.prosrc NOT LIKE '%tile.cache%'));
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION '0100：這些圖磚函式沒有關 JIT 或沒有查快取：%', missing;
  END IF;
  -- tile 裡的函式都關 JIT（估計成本常超過 jit_above_cost，每次先編譯 0.5 s；常數函式 prebuilt_zooms、sources 要被內嵌，不加）
  SELECT string_agg(p.proname, '、') INTO missing
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'tile' AND p.proname NOT IN ('prebuilt_zooms', 'sources')
    AND NOT COALESCE('jit=off' = ANY (p.proconfig), false);
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION '0100：tile 裡這些函式沒有關 JIT：%', missing;
  END IF;
  -- pub 裡不能再有不查快取的 (z,x,y)→bytea（Martin 會發布）
  SELECT string_agg(p.proname, '、') INTO missing
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'pub' AND p.prorettype = 'bytea'::regtype AND p.proname LIKE 'tile\_%'
    AND NOT replace(p.proname, 'tile_', '') = ANY (tile.sources());
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION '0100：pub 有不在 tile.sources() 的圖磚函式：%', missing;
  END IF;
END $$;

SELECT tile.invalidate_all();
