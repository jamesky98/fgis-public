-- 0144 審查流程：把草稿的結果存起來（P1 資料庫；決策紀錄第 49 條第 15 點）
--
-- 原本每次讀取、每次存檔都把整批操作重做一遍（一個操作約 24 ms，隨操作數直線增加）。改成存「變動後的資料列」，要用時在交易裡
-- 直接套上、用完退回。操作（core.review_op）仍是唯一依據：存的結果隨時可以丟掉由操作重建（刪 core.review_row 並把 cache_seq 清空，只刪列會變成「草稿沒有修改」）；核可照舊從操作完整重做，不用快取。
--
-- 後端的用法（P2）：
--   讀取：BEGIN → set_actor → edit.review_load → 讀 → ROLLBACK
--   存檔：BEGIN → set_actor → edit.review_lock（在 SAVEPOINT 之前拿，退回時才不會放開）→ SAVEPOINT → edit.review_load
--         → edit.review_begin_op → 執行 → core.t95_integrity 立刻查 → 讀回結果 → edit.review_end_op → ROLLBACK TO SAVEPOINT
--         → edit.review_save_op（整個 end_op 的結果）→ COMMIT（操作與快取一起成功或一起沒有）
--   不能用 SET CONSTRAINTS ALL IMMEDIATE：會先觸發「草稿不能提交」的防護（第 5 節）
--   review_load 回 how＝stale：ROLLBACK，另一個交易 edit.review_rebuild → COMMIT，再讀一次。
--
-- how：empty（沒有操作）、closed（已核可或放棄：沒有草稿，正式資料就是全部）、cache（套上了）、stale（要重建）、conflict（重做失敗：seq、error；沒有套上任何東西）、
--      replay（不能存快取的批次：匯入、寫到沒登記的表；呼叫的人改用 edit.review_replay_as_editor）
--
-- 新增圖徵相關的表時：登記到 core.review_tables()（要存）或 core.review_skip_tables()（不用存），並掛 zz_review_touch。
-- 忘了登記：edit.review_end_op 會看到有寫入卻沒登記的表，那一批不存快取、改走整批重做（變慢，不會顯示錯）。
-- 冒煙測試第 373～379 項；改壞開關 rcache_*。
SET LOCAL fgis.reason = '0144 審查流程的草稿快取（決策紀錄第 49 條第 15 點）';

-- ============================================================
-- 1. 要存的表（順序＝套用與上鎖的順序）與不用存的表
-- ============================================================
CREATE FUNCTION core.review_tables() RETURNS TABLE (tbl text, ord integer, keys text[])
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
  VALUES ('feature', 1, '{id}'::text[]),
         ('geom', 2, '{id}'),
         ('feature_class', 3, '{feature_id,type_code}'),
         ('feature_geom', 4, '{feature_id,geom_id,role}'),
         ('feature_geom_class', 5, '{feature_id,geom_id,type_code}'),
         ('feature_class_attr_kept', 6, '{feature_id,type_code}'),
         ('feature_name', 7, '{id}'),
         ('feature_relation', 8, '{id}'),
         ('external_id', 9, '{scheme,external_id,source_code}'),
         ('geom_dissolved', 10, '{id}'),
         ('merge_record', 11, '{id}'),
         ('featured_landmark', 12, '{feature_id}'),
         ('feature_shape_width', 13, '{feature_id}'),
         ('feature_sensitive', 14, '{feature_id}'),
         ('feature_zoom_auto', 15, '{feature_id}')
$$;
REVOKE ALL ON FUNCTION core.review_tables() FROM PUBLIC;

-- 編輯會寫、但草稿不需要的：異動紀錄（核可時才寫）、圖磚（只畫正式資料）、審查流程自己的表
CREATE FUNCTION core.review_skip_tables() RETURNS text[]
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT ARRAY['core.change_log', 'tile.cache', 'tile.queue', 'tile.state',
               'core.review_touch', 'core.review_guard', 'core.review_row', 'core.review_batch', 'core.review_op']
$$;
REVOKE ALL ON FUNCTION core.review_skip_tables() FROM PUBLIC;

-- ============================================================
-- 2. 表
-- ============================================================
CREATE TABLE core.review_row (
  batch_id bigint NOT NULL REFERENCES core.review_batch (id) ON DELETE CASCADE,
  tbl      text   NOT NULL,        -- core 的表名（core.review_tables）
  key      text[] NOT NULL,        -- 主鍵的值，順序照 core.review_tables 的 keys
  base     text,                   -- 正式資料那一列的 md5（NULL＝正式資料沒有這一列）
  val      text,                   -- 變動後的整列（PostgreSQL 的整列文字，幾何是 EWKB，不掉尾數；NULL＝刪掉了）
  PRIMARY KEY (batch_id, tbl, key)
);
REVOKE ALL ON core.review_row FROM PUBLIC;
COMMENT ON TABLE core.review_row IS '草稿的快取（0144）：變動後的資料列。只是快取，由 core.review_op 重建（要丟掉時連 core.review_batch.cache_seq 一起清空）';

-- 這個交易碰過的列（只在記操作或重建時寫，交易或子交易退回時一起消失）。不需要持久：UNLOGGED
CREATE UNLOGGED TABLE core.review_touch (
  xid  xid8   NOT NULL,
  tbl  text   NOT NULL,
  key  text[] NOT NULL,
  base text,                       -- 第一次碰到時那一列的 md5（NULL＝那時沒有）
  PRIMARY KEY (xid, tbl, key)
);
REVOKE ALL ON core.review_touch FROM PUBLIC;

-- 防護：草稿套上或重做之後，這個交易不能提交（下面的延後檢查一定失敗）
CREATE UNLOGGED TABLE core.review_guard (batch_id bigint NOT NULL);
REVOKE ALL ON core.review_guard FROM PUBLIC;

-- 影響編輯結果的設定改了幾次（只有一列）
CREATE TABLE core.review_epoch (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  n  bigint NOT NULL DEFAULT 1
);
INSERT INTO core.review_epoch DEFAULT VALUES;
REVOKE ALL ON core.review_epoch FROM PUBLIC;

ALTER TABLE core.review_batch
  ADD COLUMN cache_seq       integer,   -- 快取做到第幾次操作（要等於操作數才能用）
  ADD COLUMN cache_stamp     text,      -- 建快取時的設定與結構版本（core.review_stamp）
  ADD COLUMN cache_unsaved   text[],    -- 寫到了沒登記的表：這一批不能存快取
  ADD COLUMN cache_error     text,      -- 重做失敗的原因（資料被別人改過等）
  ADD COLUMN cache_error_seq integer;   -- 第幾次操作失敗

-- ============================================================
-- 3. 版本：設定改了、部署了新的 migration，舊快取就不能用
-- ============================================================
CREATE FUNCTION core.review_stamp() RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT (SELECT n FROM core.review_epoch)::text || '/' || COALESCE((SELECT max(version) FROM public.schema_migrations), '')
$$;
REVOKE ALL ON FUNCTION core.review_stamp() FROM PUBLIC;

CREATE FUNCTION core.trg_review_epoch() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  UPDATE core.review_epoch SET n = n + 1;   -- 改壞開關 rcache_epoch_off
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_review_epoch() FROM PUBLIC;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['core.feature_type', 'core.feature_type_display', 'core.type_attr_def', 'core.code_list', 'core.code_list_item',
                           'core.map_layer', 'core.map_layer_main', 'core.type_role_rule', 'core.main_end_status', 'core.layer_link',
                           'core.app_setting', 'ref.village', 'ref.feature_status', 'ref.geom_role', 'ref.relation_type', 'ref.link_policy'] LOOP
    EXECUTE format('CREATE TRIGGER t97_review_epoch AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON %s FOR EACH STATEMENT EXECUTE FUNCTION core.trg_review_epoch()', t);
  END LOOP;
END $$;

-- ============================================================
-- 4. 收集：碰到哪些列
-- ============================================================
-- 整列轉文字要和環境設定無關（時區、日期格式、浮點位數）：用到整列文字的函式都固定這四個設定
-- 用 BEFORE（不是 AFTER）：一次改好幾列時，前一列的 AFTER 觸發器可能先改到後一列，AFTER 看到的 OLD 就不是原本的樣子。
-- 名稱排最後（zz_）：其他 BEFORE 觸發器（如 t00_replay_id 換編號）都做完才看鍵。新增也先查有沒有同鍵的（INSERT … ON CONFLICT DO UPDATE）
CREATE FUNCTION core.trg_review_touch() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
  SET "TimeZone" = 'UTC' SET "DateStyle" = 'ISO, YMD' SET "IntervalStyle" = 'postgres' SET extra_float_digits = 1 AS $$
DECLARE
  q  text;
  w  text;
  ko text[];
  kn text[];
  h  text;
BEGIN
  SELECT 'SELECT ARRAY[' || string_agg(format('($1).%I::text', a), ', ' ORDER BY o) || ']',
         string_agg(format('t.%1$I = ($1).%1$I', a), ' AND ' ORDER BY o) INTO q, w FROM unnest(TG_ARGV) WITH ORDINALITY x (a, o);
  IF TG_OP <> 'INSERT' THEN
    EXECUTE q INTO ko USING OLD;
    -- 第一次碰到時的樣子：這一批的快取裡沒有這一列時，就是正式資料的樣子
    INSERT INTO core.review_touch (xid, tbl, key, base) VALUES (pg_current_xact_id(), TG_TABLE_NAME, ko, md5(OLD::text)) ON CONFLICT DO NOTHING;
  END IF;
  IF TG_OP <> 'DELETE' THEN
    EXECUTE q INTO kn USING NEW;
    IF kn IS DISTINCT FROM ko THEN
      EXECUTE format('SELECT md5(t::text) FROM core.%I t WHERE %s', TG_TABLE_NAME, w) INTO h USING NEW;
      INSERT INTO core.review_touch (xid, tbl, key, base) VALUES (pg_current_xact_id(), TG_TABLE_NAME, kn, h) ON CONFLICT DO NOTHING;
    END IF;
    RETURN NEW;
  END IF;
  RETURN OLD;
END $$;
REVOKE ALL ON FUNCTION core.trg_review_touch() FROM PUBLIC;

DO $$
DECLARE r record; pk text[];
BEGIN
  FOR r IN SELECT * FROM core.review_tables() ORDER BY ord LOOP
    -- 登記的鍵要真的是主鍵（寫錯時建不起來，不會等到套用才發現）
    SELECT array_agg(a.attname::text ORDER BY a.attname::text) INTO pk
    FROM pg_index i JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY (i.indkey)
    WHERE i.indrelid = format('core.%I', r.tbl)::regclass AND i.indisprimary;
    IF pk IS DISTINCT FROM (SELECT array_agg(k ORDER BY k) FROM unnest(r.keys) k) THEN
      RAISE EXCEPTION 'core.review_tables：% 的主鍵是 %，登記的是 %', r.tbl, pk, r.keys;
    END IF;
    EXECUTE format('CREATE TRIGGER zz_review_touch BEFORE INSERT OR UPDATE OR DELETE ON core.%I FOR EACH ROW '
                   'WHEN (current_setting(''fgis.review_track'', true) = ''on'') EXECUTE FUNCTION core.trg_review_touch(%s)',
                   r.tbl, (SELECT string_agg(quote_literal(k), ', ' ORDER BY o) FROM unnest(r.keys) WITH ORDINALITY x (k, o)));
  END LOOP;
END $$;

-- 一張表組 SQL 要用的片段：以主鍵接（t＝表、x.key＝鍵）、可寫的欄位（產生欄位除外）、把時間欄位清空的物件（比對時不看存檔時間）
CREATE FUNCTION core.review_table_sql(p_tbl text, OUT on_sql text, OUT cols text, OUT vals text, OUT no_time jsonb)
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT (SELECT string_agg(format('t.%I = x.key[%s]::%s', k.a, k.o, format_type(a.atttypid, a.atttypmod)), ' AND ' ORDER BY k.o)
          FROM core.review_tables() r CROSS JOIN LATERAL unnest(r.keys) WITH ORDINALITY k (a, o)
          JOIN pg_attribute a ON a.attrelid = format('core.%I', p_tbl)::regclass AND a.attname = k.a WHERE r.tbl = p_tbl),
         string_agg(format('%I', a.attname), ', ' ORDER BY a.attnum) FILTER (WHERE a.attgenerated = ''),
         string_agg(format('(x.r).%I', a.attname), ', ' ORDER BY a.attnum) FILTER (WHERE a.attgenerated = ''),
         COALESCE(jsonb_object_agg(a.attname, NULL::text) FILTER (WHERE a.atttypid = 'timestamptz'::regtype), '{}')
  FROM pg_attribute a WHERE a.attrelid = format('core.%I', p_tbl)::regclass AND a.attnum > 0 AND NOT a.attisdropped
$$;
REVOKE ALL ON FUNCTION core.review_table_sql(text) FROM PUBLIC;

-- 這個交易到目前為止寫過哪些表（含已退回的嘗試）
CREATE FUNCTION core.review_writes() RETURNS jsonb
LANGUAGE sql VOLATILE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_object_agg(schemaname || '.' || relname, n_tup_ins + n_tup_upd + n_tup_del), '{}')
  FROM pg_stat_xact_user_tables WHERE n_tup_ins + n_tup_upd + n_tup_del > 0 AND schemaname NOT LIKE 'pg\_%'
$$;
REVOKE ALL ON FUNCTION core.review_writes() FROM PUBLIC;

-- 開始收集：記下目前寫過哪些表，之後碰到的列由 zz_review_touch 記
CREATE FUNCTION core.review_track_on() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  DELETE FROM core.review_touch WHERE xid = pg_current_xact_id();
  PERFORM set_config('fgis.review_writes', core.review_writes()::text, true);
  PERFORM set_config('fgis.review_track', 'on', true);
END $$;
REVOKE ALL ON FUNCTION core.review_track_on() FROM PUBLIC;

-- 結束收集：碰到的列現在的樣子與有寫入卻沒登記的表。{rows: [{t, k, b, r}], unsaved: [表]}
CREATE FUNCTION core.review_track_off() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
  SET "TimeZone" = 'UTC' SET "DateStyle" = 'ISO, YMD' SET "IntervalStyle" = 'postgres' SET extra_float_digits = 1 AS $$
DECLARE
  before  jsonb := COALESCE(NULLIF(current_setting('fgis.review_writes', true), ''), '{}')::jsonb;
  me      xid8 := pg_current_xact_id();
  r       record;
  s       record;
  part    jsonb;
  acc     jsonb := '[]';
  unsaved text[];
BEGIN
  IF current_setting('fgis.review_track', true) IS DISTINCT FROM 'on' THEN
    RETURN jsonb_build_object('rows', '[]'::jsonb, 'unsaved', jsonb_build_array('（沒有開始收集）'));
  END IF;
  FOR r IN SELECT x.tbl FROM core.review_tables() x WHERE EXISTS (SELECT 1 FROM core.review_touch h WHERE h.xid = me AND h.tbl = x.tbl) ORDER BY x.ord LOOP
    SELECT * INTO s FROM core.review_table_sql(r.tbl);
    EXECUTE format('SELECT COALESCE(jsonb_agg(jsonb_build_object(''t'', %1$L, ''k'', to_jsonb(x.key), ''b'', x.base, ''r'', t::text)), ''[]'') '
                   'FROM (SELECT key, base FROM core.review_touch WHERE xid = $1 AND tbl = %1$L OFFSET 0) x LEFT JOIN core.%2$I t ON %3$s '
                   'WHERE x.base IS NOT NULL OR t.ctid IS NOT NULL', r.tbl, r.tbl, s.on_sql) INTO part USING me;
    acc := acc || part;
  END LOOP;
  SELECT array_agg(w.key ORDER BY w.key) INTO unsaved FROM jsonb_each_text(core.review_writes()) w
  WHERE w.value::bigint > COALESCE((before ->> w.key)::bigint, 0)
    AND NOT w.key = ANY (core.review_skip_tables())
    AND w.key NOT IN (SELECT 'core.' || x.tbl FROM core.review_tables() x);   -- 改壞開關 rcache_unsaved_silent
  PERFORM set_config('fgis.review_track', '', true);
  RETURN jsonb_build_object('rows', acc, 'unsaved', COALESCE(to_jsonb(unsaved), '[]'));
END $$;
REVOKE ALL ON FUNCTION core.review_track_off() FROM PUBLIC;

-- ============================================================
-- 5. 防護：套上草稿或重做過的交易不能提交
-- ============================================================
CREATE FUNCTION core.trg_review_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  RAISE EXCEPTION '草稿的內容不能直接寫進正式資料（第 % 批）', NEW.batch_id USING ERRCODE = 'P0144';
END $$;
REVOKE ALL ON FUNCTION core.trg_review_guard() FROM PUBLIC;
CREATE CONSTRAINT TRIGGER t95_no_commit AFTER INSERT ON core.review_guard
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.trg_review_guard();
ALTER TABLE core.review_guard ENABLE ALWAYS TRIGGER t95_no_commit;

-- 只有核可中的批次（edit.review_approve）不加防護
CREATE FUNCTION edit._review_guard(p_batch bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.review_batch b WHERE b.id = p_batch AND b.status = 'approving') THEN
    INSERT INTO core.review_guard (batch_id) VALUES (p_batch);   -- 改壞開關 rcache_no_guard
  END IF;
END $$;
REVOKE ALL ON FUNCTION edit._review_guard(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit._review_guard(bigint) TO fgis_app;

-- ============================================================
-- 6. 重做：一次操作抽成一支（重做整批與重建快取共用）
-- ============================================================
CREATE FUNCTION edit._review_run_op(p_seq integer, p_stmts jsonb, p_ids jsonb, p_free_ids boolean) RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE s jsonb;
BEGIN
  -- 0139：匯入的操作新編號照序列取（記操作時沒有真的執行過，沒有記下的編號）
  PERFORM set_config('fgis.replay_mode', CASE WHEN p_free_ids THEN 'import' ELSE 'replay' END, true);
  PERFORM set_config('fgis.replay_ids', p_ids::text, true);
  FOR s IN SELECT * FROM jsonb_array_elements(p_stmts) LOOP
    EXECUTE core.review_inline(s ->> 'sql', s -> 'params');
  END LOOP;
  IF COALESCE(NULLIF(current_setting('fgis.replay_ids', true), ''), '[]')::jsonb <> '[]' THEN
    RAISE EXCEPTION '重做第 % 次存檔時少了新增的資料（資料和記下操作時不一樣了）', p_seq USING ERRCODE = 'P0137';
  END IF;
  PERFORM set_config('fgis.replay_mode', '', true);
  PERFORM set_config('fgis.replay_ids', '', true);
END $$;
REVOKE ALL ON FUNCTION edit._review_run_op(integer, jsonb, jsonb, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit._review_run_op(integer, jsonb, jsonb, boolean) TO fgis_app;   -- 以呼叫者身分執行，權限和原本存檔時一樣

-- 0139 的定義：加防護（不是核可中就不能提交）、每次操作改呼叫上面那一支
CREATE OR REPLACE FUNCTION edit.review_replay(p_batch bigint, p_upto integer DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE o record; n integer := 0;
BEGIN
  PERFORM edit._review_guard(p_batch);
  FOR o IN SELECT * FROM edit.review_ops(p_batch) x WHERE p_upto IS NULL OR x.seq <= p_upto ORDER BY x.seq LOOP
    PERFORM edit._review_run_op(o.seq, o.stmts, o.ids, o.free_ids);
    n := n + 1;
  END LOOP;
  PERFORM set_config('fgis.replay_mode', '', true);
  PERFORM set_config('fgis.replay_ids', '', true);
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION edit.review_replay(bigint, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_replay(bigint, integer) TO fgis_app;

-- ============================================================
-- 7. 套用快取
-- ============================================================
-- 先刪後插。觸發器停著（函式層級設定，出函式就恢復）：不重算、不排圖磚、不寫異動紀錄。只給 core.review_apply 用
CREATE FUNCTION core._review_swap(p_batch bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
  SET "TimeZone" = 'UTC' SET "DateStyle" = 'ISO, YMD' SET "IntervalStyle" = 'postgres' SET extra_float_digits = 1
  SET session_replication_role = replica AS $$
DECLARE r record; s record;
BEGIN
  FOR r IN SELECT x.tbl FROM core.review_tables() x WHERE EXISTS (SELECT 1 FROM core.review_row c WHERE c.batch_id = p_batch AND c.tbl = x.tbl) ORDER BY x.ord LOOP
    SELECT * INTO s FROM core.review_table_sql(r.tbl);
    EXECUTE format('DELETE FROM core.%1$I t USING (SELECT key FROM core.review_row WHERE batch_id = $1 AND tbl = %1$L OFFSET 0) x WHERE %2$s', r.tbl, s.on_sql) USING p_batch;
    EXECUTE format('INSERT INTO core.%1$I (%2$s) OVERRIDING SYSTEM VALUE SELECT %3$s '
                   'FROM (SELECT val::core.%1$I AS r FROM core.review_row WHERE batch_id = $1 AND tbl = %1$L AND val IS NOT NULL OFFSET 0) x', r.tbl, s.cols, s.vals) USING p_batch;
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION core._review_swap(bigint) FROM PUBLIC;

-- 正式資料和建快取時不一樣的列數（同時照固定順序鎖住那些列：比對之後到套用之前不會被改）
CREATE FUNCTION core._review_changed(p_batch bigint) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
  SET "TimeZone" = 'UTC' SET "DateStyle" = 'ISO, YMD' SET "IntervalStyle" = 'postgres' SET extra_float_digits = 1 AS $$
DECLARE r record; s record; diff integer; found_n integer; bad integer := 0;
BEGIN
  FOR r IN SELECT x.tbl, c.n FROM core.review_tables() x
           JOIN (SELECT tbl, count(*) FILTER (WHERE base IS NOT NULL) AS n FROM core.review_row WHERE batch_id = p_batch GROUP BY tbl) c ON c.tbl = x.tbl ORDER BY x.ord LOOP
    SELECT * INTO s FROM core.review_table_sql(r.tbl);
    EXECUTE format('SELECT count(*) FILTER (WHERE md5(y.now_row) IS DISTINCT FROM y.base), count(*) FILTER (WHERE y.base IS NOT NULL) FROM ('
                   'SELECT x.base, t::text AS now_row FROM (SELECT key, base FROM core.review_row WHERE batch_id = $1 AND tbl = %1$L OFFSET 0) x '
                   'JOIN core.%1$I t ON %2$s ORDER BY x.key FOR UPDATE OF t) y', r.tbl, s.on_sql) INTO diff, found_n USING p_batch;
    bad := bad + diff + (r.n - found_n);   -- 內容不同（或多出來）的＋不見了的；改壞開關 rcache_ignore_change
  END LOOP;
  RETURN bad;
END $$;
REVOKE ALL ON FUNCTION core._review_changed(bigint) FROM PUBLIC;

-- 套上這一批的快取；回正式資料不一樣的列數（大於 0＝沒有套，-1＝和別人新增的資料衝突）
CREATE FUNCTION core.review_apply(p_batch bigint) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE bad integer := core._review_changed(p_batch);
BEGIN
  IF bad > 0 THEN RETURN bad; END IF;
  INSERT INTO core.review_guard (batch_id) VALUES (p_batch);   -- 改壞開關 rcache_apply_no_guard
  BEGIN
    PERFORM core._review_swap(p_batch);
  EXCEPTION WHEN unique_violation OR exclusion_violation THEN
    RETURN -1;
  END;
  RETURN 0;
END $$;
REVOKE ALL ON FUNCTION core.review_apply(bigint) FROM PUBLIC;

-- ============================================================
-- 8. 讀：鎖住這位編輯者的草稿 → 能用快取就套上
-- ============================================================
-- 同一位編輯者的草稿一次只有一個交易在用（兩個分頁同時存檔時，後一個等前一個存完，建立在它上面）。交易結束才放開
CREATE FUNCTION edit._review_lock(p_editor text) RETURNS void
LANGUAGE sql VOLATILE SET search_path = pg_catalog, pg_temp AS $$
  SELECT pg_advisory_xact_lock(hashtextextended('fgis.review:' || p_editor, 0))
$$;
REVOKE ALL ON FUNCTION edit._review_lock(text) FROM PUBLIC;

-- 鎖住自己的草稿，回目前的批次（同 edit.review_mine；沒有回 NULL）
CREATE FUNCTION edit.review_lock() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), '');
BEGIN
  IF actor IS NULL THEN RAISE EXCEPTION '缺少操作者（fgis.user）'; END IF;
  PERFORM edit._review_lock(actor);
  RETURN edit.review_mine();
END $$;
REVOKE ALL ON FUNCTION edit.review_lock() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_lock() TO fgis_app;

CREATE FUNCTION edit.review_load(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE b core.review_batch; ed text := edit.review_editor(p_batch); n integer; st text; bad integer;   -- review_editor：不是本人也不能審的人在這裡就擋下
BEGIN
  SELECT * INTO b FROM core.review_batch WHERE id = p_batch;
  IF b.kind = 'edit' THEN   -- 匯入的批次不上鎖：重做很久，審查者看對照時不能擋住那位編輯者（改壞開關 rcache_lock_import）
    PERFORM edit._review_lock(ed);
    SELECT * INTO b FROM core.review_batch WHERE id = p_batch;   -- 等鎖的時候可能剛核可或放棄
  END IF;
  IF b.status IN ('approved', 'discarded') THEN RETURN jsonb_build_object('how', 'closed'); END IF;   -- 改壞開關 rcache_closed_load
  SELECT count(*) INTO n FROM core.review_op WHERE batch_id = p_batch;
  st := core.review_stamp();
  -- 這次存檔的底：做到第幾次、哪一版設定（end_op 帶回、save_op 核對）；沒有版本＝不是建立在快取上，存檔後不更新快取
  PERFORM set_config('fgis.review_base', n || '|', true);
  IF b.kind <> 'edit' THEN RETURN jsonb_build_object('how', 'replay'); END IF;
  IF n = 0 THEN
    PERFORM set_config('fgis.review_base', '0|' || st, true);
    RETURN jsonb_build_object('how', 'empty');
  END IF;
  IF b.cache_seq IS DISTINCT FROM n OR b.cache_stamp IS DISTINCT FROM st THEN   -- 改壞開關 rcache_stamp_ignored
    RETURN jsonb_build_object('how', 'stale');
  END IF;
  IF b.cache_error IS NOT NULL THEN
    RETURN jsonb_build_object('how', 'conflict', 'seq', b.cache_error_seq, 'error', b.cache_error);
  END IF;
  IF b.cache_unsaved IS NOT NULL THEN
    RETURN jsonb_build_object('how', 'replay', 'unsaved', to_jsonb(b.cache_unsaved));
  END IF;
  bad := core.review_apply(p_batch);
  IF bad <> 0 THEN RETURN jsonb_build_object('how', 'stale', 'changed', bad); END IF;
  PERFORM set_config('fgis.review_base', n || '|' || st, true);
  RETURN jsonb_build_object('how', 'cache');
END $$;
REVOKE ALL ON FUNCTION edit.review_load(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_load(bigint) TO fgis_app;

-- ============================================================
-- 9. 記操作：收集變動的列；存檔時和操作一起存
-- ============================================================
CREATE OR REPLACE FUNCTION edit.review_begin_op() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM set_config('fgis.replay_mode', 'record', true);
  PERFORM set_config('fgis.replay_rec', '[]', true);
  PERFORM set_config('fgis.review_mark', COALESCE((SELECT max(id) FROM core.change_log), 0)::text, true);
  -- 0144：沒有批次時不會呼叫 review_load，底是空的（第 0 次、目前的設定版本）
  IF COALESCE(current_setting('fgis.review_base', true), '') = '' THEN
    PERFORM set_config('fgis.review_base', '0|' || core.review_stamp(), true);
  END IF;
  PERFORM core.review_track_on();
END $$;
REVOKE ALL ON FUNCTION edit.review_begin_op() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_begin_op() TO fgis_app;

-- 一次存檔結束（呼叫的人接著 ROLLBACK）：回 {ids, features, sensitive}；0144 加 rows、unsaved、base（整個交給 edit.review_save_op）
CREATE OR REPLACE FUNCTION edit.review_end_op() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  mark bigint := COALESCE(NULLIF(current_setting('fgis.review_mark', true), ''), '0')::bigint;
  ids  jsonb := COALESCE(NULLIF(current_setting('fgis.replay_rec', true), ''), '[]')::jsonb;
  fs   bigint[];
BEGIN
  IF current_setting('fgis.replay_mode', true) IS DISTINCT FROM 'record' THEN
    RAISE EXCEPTION '沒有開始記操作（edit.review_begin_op）';
  END IF;
  -- 這個交易寫的異動紀錄（編號在開始之後、時間是這個交易的 now()、操作者是自己）→ 動到的圖徵
  WITH l AS (
    SELECT c.table_name, c.row_key, c.old_row, c.new_row FROM core.change_log c
    WHERE c.id > mark AND c.changed_at = now() AND c.changed_by = current_setting('fgis.user', true)
  )
  SELECT COALESCE(array_agg(DISTINCT x ORDER BY x), '{}') INTO fs FROM (
    SELECT (l.row_key ->> 'id')::bigint x FROM l WHERE l.table_name = 'core.feature'
    UNION SELECT (COALESCE(l.new_row, l.old_row, l.row_key) ->> 'feature_id')::bigint FROM l
      WHERE l.table_name <> 'core.feature' AND COALESCE(l.new_row, l.old_row, l.row_key) ? 'feature_id'
    UNION SELECT fg.feature_id FROM l JOIN core.feature_geom fg ON fg.geom_id = (l.row_key ->> 'id')::bigint WHERE l.table_name = 'core.geom'
  ) t WHERE x IS NOT NULL;
  PERFORM set_config('fgis.replay_mode', '', true);
  RETURN jsonb_build_object('ids', ids, 'features', to_jsonb(fs),
    'sensitive', EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = ANY (fs)),
    'base', COALESCE(current_setting('fgis.review_base', true), '')) || core.review_track_off();
END $$;
REVOKE ALL ON FUNCTION edit.review_end_op() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_end_op() TO fgis_app;

-- 變動的列併進快取。同一列之前碰過：只換內容，base 留第一次的（正式資料的樣子）
CREATE FUNCTION core._review_rows_put(p_batch bigint, p_rows jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) e WHERE e ->> 't' NOT IN (SELECT x.tbl FROM core.review_tables() x)) THEN
    RAISE EXCEPTION '草稿的快取有不認得的表';
  END IF;
  INSERT INTO core.review_row (batch_id, tbl, key, base, val)
  SELECT p_batch, e.t, e.k, e.b, e.r FROM jsonb_to_recordset(p_rows) e (t text, k text[], b text, r text)
  ON CONFLICT (batch_id, tbl, key) DO UPDATE SET val = EXCLUDED.val;   -- 改壞開關 rcache_rebase
END $$;
REVOKE ALL ON FUNCTION core._review_rows_put(bigint, jsonb) FROM PUBLIC;

-- 存檔（已退回到套上草稿之前）：操作與快取一起記下。p_end＝edit.review_end_op 的結果。回 {batch, seq}
CREATE FUNCTION edit.review_save_op(p_label text, p_stmts jsonb, p_end jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  actor  text := NULLIF(current_setting('fgis.user', true), '');
  b      core.review_batch;
  n      integer := 0;
  st     text := core.review_stamp();
  base_n integer;
  base_s text;
  res    jsonb;
  bid    bigint;
  un     text[] := ARRAY(SELECT jsonb_array_elements_text(COALESCE(p_end -> 'unsaved', '["（沒有收集）"]')));
BEGIN
  PERFORM edit._review_lock(actor);
  SELECT * INTO b FROM core.review_batch WHERE editor = actor AND kind = 'edit' AND status IN ('draft', 'submitted', 'returned');
  IF b.id IS NOT NULL THEN SELECT count(*) INTO n FROM core.review_op WHERE batch_id = b.id; END IF;
  base_n := NULLIF(split_part(p_end ->> 'base', '|', 1), '')::integer;
  base_s := split_part(p_end ->> 'base', '|', 2);
  IF base_n IS DISTINCT FROM n THEN   -- 改壞開關 rcache_two_tabs
    RAISE EXCEPTION '你的草稿在別的分頁改過了：請重新讀取再存' USING ERRCODE = 'check_violation';
  END IF;
  res := edit.review_add_op(p_label, p_stmts, p_end -> 'ids', ARRAY(SELECT jsonb_array_elements_text(COALESCE(p_end -> 'features', '[]'))::bigint),
                            (p_end ->> 'sensitive')::boolean);
  bid := (res ->> 'batch')::bigint;
  IF b.cache_unsaved IS NOT NULL AND b.cache_seq = n AND b.cache_stamp = st THEN
    UPDATE core.review_batch SET cache_seq = n + 1 WHERE id = bid;   -- 這一批本來就不能存快取
  ELSIF base_s = st AND (n = 0 OR (b.cache_seq = n AND b.cache_stamp = st AND b.cache_error IS NULL AND b.cache_unsaved IS NULL)) THEN
    IF n = 0 THEN DELETE FROM core.review_row WHERE batch_id = bid; END IF;
    IF cardinality(un) > 0 THEN
      DELETE FROM core.review_row WHERE batch_id = bid;
    ELSE
      PERFORM core._review_rows_put(bid, p_end -> 'rows');
    END IF;
    UPDATE core.review_batch SET cache_seq = n + 1, cache_stamp = st, cache_unsaved = NULLIF(un, '{}'), cache_error = NULL, cache_error_seq = NULL WHERE id = bid;
  END IF;   -- 其他情形：cache_seq 沒跟上，下次讀取時重建
  RETURN res;
END $$;
REVOKE ALL ON FUNCTION edit.review_save_op(text, jsonb, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_save_op(text, jsonb, jsonb) TO fgis_app;

-- ============================================================
-- 10. 重建：以編輯者身分整批重做、收集、退回，再存快取（呼叫的人 COMMIT）
-- ============================================================
CREATE FUNCTION edit._review_track(p_on boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF p_on THEN PERFORM core.review_track_on(); RETURN NULL; END IF;
  RETURN core.review_track_off();
END $$;
REVOKE ALL ON FUNCTION edit._review_track(boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit._review_track(boolean) TO fgis_app;

-- 重建開始：檢查身分、上鎖；回 {kind, editor, n, stamp}（版本在重做之前取：重做途中設定改了，存下的快取就對不上，下次再重建）
CREATE FUNCTION edit._review_rebuild_info(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE ed text := edit.review_editor(p_batch);
BEGIN
  IF (SELECT b.kind = 'edit' FROM core.review_batch b WHERE b.id = p_batch) THEN PERFORM edit._review_lock(ed); END IF;
  RETURN (SELECT jsonb_build_object('kind', b.kind, 'closed', b.status IN ('approved', 'discarded'), 'editor', ed, 'stamp', core.review_stamp(),
                                    'n', (SELECT count(*) FROM core.review_op o WHERE o.batch_id = b.id)) FROM core.review_batch b WHERE b.id = p_batch);
END $$;
REVOKE ALL ON FUNCTION edit._review_rebuild_info(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit._review_rebuild_info(bigint) TO fgis_app;

-- 重做的結果換掉快取。回 {how, seq?, error?, differs?}
-- differs：原本的快取有效時，和這次重做不一樣的列數（時間不比：時間欄位、欄位來源 provenance 裡每一欄的 at）。應該是 0；不是 0＝快取漏了什麼（以重做的為準，後端寫進紀錄）
CREATE FUNCTION edit._review_cache_put(p_batch bigint, p_info jsonb, p_out jsonb, p_error text, p_error_seq integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
  SET "TimeZone" = 'UTC' SET "DateStyle" = 'ISO, YMD' SET "IntervalStyle" = 'postgres' SET extra_float_digits = 1 AS $$
DECLARE
  b   core.review_batch;
  un  text[] := ARRAY(SELECT jsonb_array_elements_text(COALESCE(p_out -> 'unsaved', '[]')));
  r   record;
  s   record;
  m   integer;
  d   integer;
  -- 整列文字裡的「""at"": ""時間""」（core.trg_provenance 蓋的修改時間）：每次重做都不同
  at_re text := '""at"": ""\d{4}-\d\d-\d\d[T ][0-9:.+-]+""';
BEGIN
  PERFORM edit.review_editor(p_batch);
  SELECT * INTO b FROM core.review_batch WHERE id = p_batch FOR UPDATE;
  IF p_error IS NULL AND cardinality(un) = 0 AND b.cache_seq = (p_info ->> 'n')::integer AND b.cache_stamp = p_info ->> 'stamp'
     AND b.cache_error IS NULL AND b.cache_unsaved IS NULL THEN
    -- 正式資料被改過（base 不同）時內容本來就會不同，不算
    IF NOT EXISTS (SELECT 1 FROM core.review_row o JOIN jsonb_to_recordset(p_out -> 'rows') w (t text, k text[], b text) ON w.t = o.tbl AND w.k = o.key
                   WHERE o.batch_id = p_batch AND w.b IS DISTINCT FROM o.base) THEN
      d := 0;
      FOR r IN SELECT x.tbl FROM core.review_tables() x
               WHERE EXISTS (SELECT 1 FROM core.review_row c WHERE c.batch_id = p_batch AND c.tbl = x.tbl)
                  OR EXISTS (SELECT 1 FROM jsonb_to_recordset(p_out -> 'rows') w (t text) WHERE w.t = x.tbl) ORDER BY x.ord LOOP
        SELECT * INTO s FROM core.review_table_sql(r.tbl);
        EXECUTE format('SELECT count(*) FROM (SELECT key, val::core.%1$I AS r, val IS NULL AS gone FROM core.review_row WHERE batch_id = $1 AND tbl = %1$L AND NOT (base IS NULL AND val IS NULL)) o '
                       'FULL JOIN (SELECT z.k AS key, z.r::core.%1$I AS r, z.r IS NULL AS gone FROM jsonb_to_recordset($3) z (t text, k text[], r text) WHERE z.t = %1$L) w ON w.key = o.key '
                       'WHERE o.key IS NULL OR w.key IS NULL OR o.gone <> w.gone '
                       'OR (NOT o.gone AND regexp_replace(jsonb_populate_record(o.r, $2)::text, $4, '''', ''g'') '
                       'IS DISTINCT FROM regexp_replace(jsonb_populate_record(w.r, $2)::text, $4, '''', ''g''))', r.tbl)
          INTO m USING p_batch, s.no_time, p_out -> 'rows', at_re;
        d := d + m;
      END LOOP;
    END IF;
  END IF;
  DELETE FROM core.review_row WHERE batch_id = p_batch;
  IF p_error IS NULL AND cardinality(un) = 0 THEN
    PERFORM core._review_rows_put(p_batch, p_out -> 'rows');
  END IF;
  UPDATE core.review_batch SET cache_seq = (p_info ->> 'n')::integer, cache_stamp = p_info ->> 'stamp', cache_unsaved = NULLIF(un, '{}'),
    cache_error = p_error, cache_error_seq = p_error_seq WHERE id = p_batch;
  RETURN jsonb_strip_nulls(jsonb_build_object('how', CASE WHEN p_error IS NOT NULL THEN 'conflict' WHEN cardinality(un) > 0 THEN 'replay' ELSE 'cache' END,
    'seq', p_error_seq, 'error', p_error, 'unsaved', NULLIF(to_jsonb(un), '[]'), 'differs', d));
END $$;
REVOKE ALL ON FUNCTION edit._review_cache_put(bigint, jsonb, jsonb, text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit._review_cache_put(bigint, jsonb, jsonb, text, integer) TO fgis_app;

-- 以呼叫者身分執行（重做的語句不能以擁有者身分跑）
CREATE FUNCTION edit.review_rebuild(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  me   text := NULLIF(current_setting('fgis.user', true), '');
  info jsonb := edit._review_rebuild_info(p_batch);
  o    record;
  sq   integer;
  res  jsonb;
  err  text;
BEGIN
  IF (info ->> 'closed')::boolean THEN RETURN jsonb_build_object('how', 'closed'); END IF;   -- 已結束的不重做（重做一定失敗，會記成衝突）
  IF info ->> 'kind' <> 'edit' THEN RETURN jsonb_build_object('how', 'replay'); END IF;
  IF (info ->> 'n')::integer = 0 THEN RETURN jsonb_build_object('how', 'empty'); END IF;
  BEGIN
    PERFORM core.set_actor(info ->> 'editor');
    PERFORM edit._review_track(true);
    FOR o IN SELECT * FROM edit.review_ops(p_batch) x ORDER BY x.seq LOOP
      sq := o.seq;
      PERFORM edit._review_run_op(o.seq, o.stmts, o.ids, o.free_ids);
      SET CONSTRAINTS core.t95_integrity IMMEDIATE;   -- 每一次操作都查：知道是第幾次出錯
      SET CONSTRAINTS core.t95_integrity DEFERRED;
    END LOOP;
    res := edit._review_track(false);
    RAISE EXCEPTION USING ERRCODE = 'P0145';   -- 重做的全部退回，只留收集到的列
  EXCEPTION
    WHEN SQLSTATE 'P0145' THEN NULL;
    WHEN deadlock_detected OR lock_not_available OR serialization_failure OR insufficient_resources THEN RAISE;   -- 不是草稿的問題，不要記成衝突
    WHEN OTHERS THEN err := SQLERRM;
  END;
  PERFORM core.set_actor(me);
  RETURN edit._review_cache_put(p_batch, info, COALESCE(res, '{"rows": []}'), err, CASE WHEN err IS NOT NULL THEN sq END);
END $$;
REVOKE ALL ON FUNCTION edit.review_rebuild(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_rebuild(bigint) TO fgis_app;

-- ============================================================
-- 11. 衝突的處理、送審前完整重做、結束時清掉快取
-- ============================================================
-- 移除第 N 次起的修改（只有本人、還沒送審時）
CREATE FUNCTION edit.review_drop_from(p_batch bigint, p_seq integer) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), ''); b core.review_batch; k integer;
BEGIN
  PERFORM edit._review_lock(COALESCE(actor, ''));
  SELECT * INTO b FROM core.review_batch WHERE id = p_batch FOR UPDATE;
  IF b.id IS NULL OR b.editor IS DISTINCT FROM actor OR b.kind <> 'edit' THEN
    RAISE EXCEPTION '沒有這個待審批次' USING ERRCODE = 'no_data_found';
  END IF;
  IF b.status NOT IN ('draft', 'returned') THEN
    RAISE EXCEPTION '這一批現在不能這樣處理（狀態 %）', b.status USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.review_op WHERE batch_id = p_batch AND seq >= p_seq;
  GET DIAGNOSTICS k = ROW_COUNT;
  IF p_seq < 1 OR k = 0 THEN
    RAISE EXCEPTION '沒有第 % 次修改', p_seq USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.review_row WHERE batch_id = p_batch;
  UPDATE core.review_batch SET cache_seq = NULL, cache_stamp = NULL, cache_unsaved = NULL, cache_error = NULL, cache_error_seq = NULL, updated_at = now() WHERE id = p_batch;
  RETURN edit.review_batch_json(p_batch);
END $$;
REVOKE ALL ON FUNCTION edit.review_drop_from(bigint, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_drop_from(bigint, integer) TO fgis_app;

-- 送審：先完整重做一次。做不出來就不讓送審（不用等到核可才知道）；和快取不一樣時以重做的為準，cacheDiffers 給後端寫紀錄
CREATE OR REPLACE FUNCTION edit.review_submit(p_batch bigint, p_note text) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE r jsonb := edit.review_rebuild(p_batch);
BEGIN
  IF r ->> 'how' = 'conflict' THEN   -- 改壞開關 rcache_submit_conflict
    RAISE EXCEPTION '第 % 次修改和目前的資料衝突，不能送審：%', r ->> 'seq', r ->> 'error' USING ERRCODE = 'check_violation';
  END IF;
  RETURN edit._review_set(p_batch, 'submitted', p_note) || jsonb_build_object('cacheDiffers', COALESCE((r ->> 'differs')::integer, 0));
END $$;
REVOKE ALL ON FUNCTION edit.review_submit(bigint, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_submit(bigint, text) TO fgis_app;

-- 核可：照舊從操作完整重做（0137 的定義），多了先拿草稿的鎖。編輯者一直在讀地圖（套快取：依表、依主鍵的順序鎖資料列），
-- 核可依操作的順序鎖，兩邊順序不同會互鎖；而且要在鎖住批次那一列（_review_set）之前拿，順序和存檔、重建一致
CREATE FUNCTION edit._review_lock_batch(p_batch bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM edit._review_lock(b.editor) FROM core.review_batch b WHERE b.id = p_batch AND b.kind = 'edit';
END $$;
REVOKE ALL ON FUNCTION edit._review_lock_batch(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit._review_lock_batch(bigint) TO fgis_app;

CREATE OR REPLACE FUNCTION edit.review_approve(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  reviewer text := NULLIF(current_setting('fgis.user', true), '');
  b        jsonb;
  err      text;
BEGIN
  PERFORM edit._review_lock_batch(p_batch);   -- 改壞開關 rcache_approve_no_lock
  b := edit._review_set(p_batch, 'approving');
  BEGIN
    PERFORM core.set_actor(b ->> 'editor');
    PERFORM set_config('fgis.reason', '核可待審批次 ' || p_batch, true);
    PERFORM edit.review_replay(p_batch);   -- 改壞開關 review_approve_noop（拿掉這一行）
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
    PERFORM core.set_actor(reviewer);
    PERFORM set_config('fgis.reason', '', true);
    RETURN jsonb_build_object('ok', true, 'batch', edit._review_set(p_batch, 'approved'));
  EXCEPTION WHEN OTHERS THEN
    err := SQLERRM;
  END;
  PERFORM core.set_actor(reviewer);
  PERFORM set_config('fgis.reason', '', true);
  RETURN jsonb_build_object('ok', false, 'error', err,
    'batch', edit._review_set(p_batch, 'returned', '核可時重做失敗（資料可能已被別人改過）：' || err));
END $$;
REVOKE ALL ON FUNCTION edit.review_approve(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_approve(bigint) TO fgis_app;

-- 核可、放棄後快取沒有用了
CREATE FUNCTION core.trg_review_cache_drop() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  DELETE FROM core.review_row WHERE batch_id = NEW.id;
  UPDATE core.review_batch SET cache_seq = NULL, cache_stamp = NULL WHERE id = NEW.id;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_review_cache_drop() FROM PUBLIC;
CREATE TRIGGER t60_cache_drop AFTER UPDATE OF status ON core.review_batch FOR EACH ROW
  WHEN (NEW.status IN ('approved', 'discarded')) EXECUTE FUNCTION core.trg_review_cache_drop();

-- 批次的內容加上衝突（第幾次、原因）；0139 的定義
CREATE OR REPLACE FUNCTION edit.review_batch_json(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object('id', b.id, 'editor', b.editor, 'status', b.status, 'note', b.note,
    'createdAt', b.created_at, 'updatedAt', b.updated_at, 'submittedAt', b.submitted_at,
    'reviewedBy', b.reviewed_by, 'reviewedAt', b.reviewed_at, 'returnReason', b.return_reason,
    'kind', b.kind, 'importBatch', b.import_batch,
    'nOps', c.n,
    'conflict', CASE WHEN b.cache_error IS NOT NULL AND b.cache_seq = c.n THEN jsonb_build_object('seq', b.cache_error_seq, 'error', b.cache_error) END,
    'sensitive', EXISTS (SELECT 1 FROM core.review_op o WHERE o.batch_id = b.id
                         AND (o.sensitive OR EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = ANY (o.features)))))
  FROM core.review_batch b CROSS JOIN LATERAL (SELECT count(*) AS n FROM core.review_op o WHERE o.batch_id = b.id) c WHERE b.id = p_id
$$;
REVOKE ALL ON FUNCTION edit.review_batch_json(bigint) FROM PUBLIC;
