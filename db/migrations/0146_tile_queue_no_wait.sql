-- 0146 存檔不再等背景做圖磚（決策紀錄第 49 條第 15 點「十二」、第 39 條）
--
-- P4 實測（2026-12-31）：核可或存檔後幾秒內，在附近再存檔偶爾等約 4 秒。tile.build_next 從挑到一格起就鎖著佇列那一列，
-- 直到 10 層都做完；存檔的 tile.mark 要更新同一列，只能等。
--   1. 草稿的存檔、讀取、重做最後都會退回：不標記圖磚。核可不受影響（它要提交，沒有 core.review_guard 的列）。
--   2. 補做時不鎖佇列的列：同一格不重複做改用交易層級的 advisory lock；做完才拿列鎖，這段時間又被標記過就不存、留在佇列重做。
--   3. 佇列 0 列、索引卻有 1.9 GB：重建索引（表幾乎是空的，瞬間完成）。

-- ============================================================
-- 1. 草稿不標記圖磚
-- ============================================================
DO $$
DECLARE def text := replace(pg_get_functiondef('tile.trg_dirty()'::regprocedure), E'\r', '');
        a text := E'BEGIN\n  -- PL/pgSQL 依觸發的表分開編譯'; 
BEGIN
  IF (length(def) - length(replace(def, a, ''))) / length(a) <> 1 THEN
    RAISE EXCEPTION '0146：tile.trg_dirty 的開頭和預期不同';
  END IF;
  EXECUTE replace(def, a, E'BEGIN\n'
    '  -- 0146：這個交易的修改一定會退回（草稿）→ 不排進佇列、也就不必等正在做同一格的人。\n'
    '  -- record＝正在記操作（edit.review_begin_op，做完就退回）；review_guard 有列＝套上或重做了草稿，這個交易提交不了（0144），別的交易看不到\n'
    '  IF current_setting(''fgis.replay_mode'', true) = ''record'' OR EXISTS (SELECT 1 FROM core.review_guard) THEN\n'
    '    RETURN NULL;\n'
    '  END IF;\n'
    '  -- PL/pgSQL 依觸發的表分開編譯');
END $$;

-- ============================================================
-- 2. 補做：計算時不鎖佇列的列
-- ============================================================
CREATE OR REPLACE FUNCTION tile.build_next() RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public SET jit = off AS $$
DECLARE c record; seen timestamptz; q geometry; empty boolean; s text; m bytea; n integer; srcs text[] := tile.sources(); res bytea[] := '{}';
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
  -- 挑一格：級數小的先做；剛排進來 5 秒內的往後（連續存檔時同一格一直被標記，做了也是白做，別擋住其他格）。
  -- 只拿 advisory lock（別的連線就不會做同一格），不鎖佇列的列：存檔要更新它時不必等這裡做完
  FOR c IN
    (SELECT 0 AS fresh, t.z, t.x, t.y, t.queued_at FROM tile.queue t WHERE t.queued_at <= clock_timestamp() - interval '5 seconds'
     ORDER BY t.z, t.queued_at LIMIT 20)
    UNION ALL
    (SELECT 1, t.z, t.x, t.y, t.queued_at FROM tile.queue t WHERE t.queued_at > clock_timestamp() - interval '5 seconds'
     ORDER BY t.z, t.queued_at LIMIT 20)
    ORDER BY 1, 2, 5
  LOOP
    CONTINUE WHEN NOT pg_try_advisory_xact_lock(hashtextextended(format('fgis.tile:%s/%s/%s', c.z, c.x, c.y), 0));
    -- 拿到鎖之後再看一次：剛才可能被別的連線做完了
    SELECT t.queued_at INTO seen FROM tile.queue t WHERE t.z = c.z AND t.x = c.x AND t.y = c.y;
    EXIT WHEN seen IS NOT NULL;
  END LOOP;
  IF seen IS NULL THEN
    RETURN NULL;
  END IF;
  q := pub.tile_query_box(c.z, c.x, c.y);
  -- 格裡沒有任何幾何：10 層都是空的，不必一支支算
  empty := q IS NULL OR NOT EXISTS (SELECT 1 FROM core.geom g WHERE g.geom && q);
  FOREACH s IN ARRAY srcs LOOP
    IF empty THEN
      m := NULL;
    ELSE
      EXECUTE format('SELECT tile.%I($1, $2, $3)', 'tile_' || s) INTO m USING c.z::integer, c.x, c.y;
    END IF;
    res := res || ARRAY[m];
  END LOOP;
  -- 算的時候又被標記過（還沒提交的會等它提交再看）：這份可能是舊的，不存，留在佇列重做
  DELETE FROM tile.queue t WHERE t.z = c.z AND t.x = c.x AND t.y = c.y AND t.queued_at = seen;
  IF NOT FOUND THEN
    RETURN format('%s/%s/%s 又被改過，留著重做', c.z, c.x, c.y);
  END IF;
  INSERT INTO tile.cache (source, z, x, y, mvt, built_at)
  SELECT u.src, c.z, c.x, c.y, u.mvt, clock_timestamp() FROM unnest(srcs, res) u(src, mvt)
  ON CONFLICT (z, x, y, source) DO UPDATE SET mvt = EXCLUDED.mvt, built_at = EXCLUDED.built_at;
  RETURN format('%s/%s/%s%s', c.z, c.x, c.y, CASE WHEN empty THEN ' 空' ELSE '' END);
END $$;
COMMENT ON FUNCTION tile.build_next() IS '做佇列裡最前面的一格（級數小的先做；0146：計算時不鎖佇列，做到一半又被改就留著重做）；後端呼叫（決策紀錄第 39 條）';

-- ============================================================
-- 3. 佇列的索引（0 列、1.9 GB）
-- ============================================================
REINDEX TABLE tile.queue;
