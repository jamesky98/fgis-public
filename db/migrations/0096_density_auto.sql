-- 0096 依密度決定出現級 D3：自動重算（決策紀錄第 38 條「實作設計」第 4、6 點、「D3 的決定」；開發期程第 11 項）
--
-- 1. 輸入快照 core.density_input_snap：上次算到時每個地標的輸入（core.density_inputs 的全部欄位：位置、名稱字數字寬、固定的級數、
--    分類範圍、排序）。整批重算完成時整份重建（觸發器 t50_snapshot），局部重算更新它算到的範圍。
--    「哪一筆變了」＝現在的輸入和快照比（不一一在各表寫觸發器：進入 pub.landmark_point 的路很多——圖徵、名稱、分類、幾何、
--    主點、重要地標、Group、顯示設定——比對輸入不會漏）。新增、刪除（歇業、不在地圖上）、改了任何一項都算。
-- 2. 局部重算 core.density_recompute_near：變了的地標的新、舊位置所在的 z11 格子是「範圍」（格子配額用 map.density_grid_px 在 z11 的格子，
--    排擠距離用 z11 圖磚）；連同周邊一圈格子一起算（周邊的當障礙物、名稱框也算進來），只寫範圍內的結果。
--    格子配額的格子逐級套疊，範圍內與整批重算相同（名稱框跨 z11 格子邊界的除外）；排擠距離的殘留差異由每週排程補正。
-- 3. 自動重算 core.density_tick（後端每分鐘呼叫 admin.density_tick）：
--    - 算法關閉：不做事。
--    - 排程：上次排程（或整批重算）之後滿 map.density_period_days 天時，有「需要整批重算」、有存檔後的局部重算、或輸入和快照不同
--      就整批重算（source schedule，用目前的設定）；都沒有就跳過，記一筆「沒有異動，跳過」（使用者決定第 3 點）。
--    - 存檔：異動紀錄（core.change_log）有比上次處理過的新，而且最後一筆之後安靜 map.density_quiet_min 分鐘 → 局部重算（source save）。
--      「需要整批重算」時先不做（使用者決定第 2 點：等管理者套用或排程；不推進「處理到哪一筆」，畫面提示有存檔等著）。
--    - 失敗時記在 core.density_state.last_error（「出現級」分頁顯示；背景作業的失敗只寫 log 等於沒講）。
--    p_now 給冒煙測試模擬時間；後端呼叫的 admin.density_tick() 用現在時間。
-- 4. 「需要整批重算」的判斷抽成 core.density_stale_reasons（後台狀態與自動重算共用；改壞開關 density_stale_* 改到這支）。
-- 5. 重算紀錄加 note（排程跳過）；admin.density_runs 回傳 note（回傳欄位改變：DROP 後重建）；admin.density_status 加自動重算的狀態。
--
-- 部署時快照是空的：第一次存檔後的局部重算等於全部重算一次（也補上 D1 之後重要地標等變動），之後才是真的「附近」。
-- 已知限制：異動紀錄的編號依開始寫入的順序給，晚提交的交易可能拿到比「已處理到」小的編號而漏看；每週排程用輸入比對補正。
--
-- 改壞開關（冒煙測試檔頭）：density_near_all、density_near_no_snapshot（第 257 項）；density_tick_ignores_pending、
-- density_tick_no_quiet、density_schedule_never_skips（第 258 項）；density_stale_params_blind、density_stale_ranges_blind 改到 core.density_stale_reasons。

SET LOCAL fgis.source = 'seed:0096';
SET LOCAL fgis.reason = '0096 依密度決定出現級 D3：自動重算（決策紀錄第 38 條）';

-- ============================================================
-- 1. 輸入快照、自動重算的狀態、重算紀錄的備註
-- ============================================================
CREATE TABLE IF NOT EXISTS core.density_input_snap (
  id          bigint PRIMARY KEY,
  x           double precision NOT NULL,
  y           double precision NOT NULL,
  label       text,
  chars       integer,
  width       double precision,
  fixed_icon  smallint,
  fixed_label smallint,
  early       smallint,
  late        smallint,
  label_late  smallint,
  sort_key    integer
);
COMMENT ON TABLE core.density_input_snap IS
  '上次算到時每個地標的輸入（core.density_inputs）；和現在的比，找出哪些地標變了（0096，局部重算用）。由重算函式維護，不要手動改';
REVOKE ALL ON core.density_input_snap FROM PUBLIC;

CREATE TABLE IF NOT EXISTS core.density_state (
  id              boolean PRIMARY KEY DEFAULT true CHECK (id),
  last_change_id  bigint NOT NULL DEFAULT 0,      -- 異動紀錄處理到哪一筆（之後的才算「有存檔等著重算」）
  last_tick_at    timestamptz,
  last_schedule_at timestamptz,                   -- 上次排程（重算或跳過）
  last_error      text,
  last_error_at   timestamptz
);
COMMENT ON TABLE core.density_state IS '依密度自動重算的狀態（一列；0096）';
REVOKE ALL ON core.density_state FROM PUBLIC;
INSERT INTO core.density_state (id, last_change_id)
VALUES (true, COALESCE((SELECT max(id) FROM core.change_log), 0))
ON CONFLICT (id) DO NOTHING;

ALTER TABLE core.density_run ADD COLUMN IF NOT EXISTS note text;
COMMENT ON COLUMN core.density_run.note IS '備註（排程跳過：沒有異動；0096）';

-- 現在的輸入和快照不同的地標：新位置（新增、改了）與舊位置（改了、刪除）各一列
CREATE OR REPLACE FUNCTION core.density_input_changes()
RETURNS TABLE (id bigint, x double precision, y double precision)
LANGUAGE sql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
  WITH n AS MATERIALIZED (SELECT * FROM core.density_inputs(NULL))
  SELECT n.id, n.x, n.y FROM n
  WHERE NOT EXISTS (SELECT 1 FROM core.density_input_snap s
                    WHERE s.id = n.id
                      AND (s.x, s.y, s.label, s.chars, s.width, s.fixed_icon, s.fixed_label, s.early, s.late, s.label_late, s.sort_key)
                          IS NOT DISTINCT FROM
                          (n.x, n.y, n.label, n.chars, n.width, n.fixed_icon, n.fixed_label, n.early, n.late, n.label_late, n.sort_key))
  UNION ALL
  SELECT s.id, s.x, s.y FROM core.density_input_snap s
  WHERE NOT EXISTS (SELECT 1 FROM n
                    WHERE n.id = s.id
                      AND (s.x, s.y, s.label, s.chars, s.width, s.fixed_icon, s.fixed_label, s.early, s.late, s.label_late, s.sort_key)
                          IS NOT DISTINCT FROM
                          (n.x, n.y, n.label, n.chars, n.width, n.fixed_icon, n.fixed_label, n.early, n.late, n.label_late, n.sort_key))
$$;
REVOKE ALL ON FUNCTION core.density_input_changes() FROM PUBLIC;

-- 整批重算完成：快照整份重建、異動紀錄算處理到現在
CREATE OR REPLACE FUNCTION core.trg_density_run_snapshot() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  DELETE FROM core.density_input_snap;
  INSERT INTO core.density_input_snap (id, x, y, label, chars, width, fixed_icon, fixed_label, early, late, label_late, sort_key)
  SELECT i.id, i.x, i.y, i.label, i.chars, i.width, i.fixed_icon, i.fixed_label, i.early, i.late, i.label_late, i.sort_key
  FROM core.density_inputs(NULL) i;
  UPDATE core.density_state SET last_change_id = GREATEST(last_change_id, COALESCE((SELECT max(c.id) FROM core.change_log c), 0));
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_density_run_snapshot() FROM PUBLIC;
DROP TRIGGER IF EXISTS t50_snapshot ON core.density_run;
CREATE TRIGGER t50_snapshot AFTER UPDATE OF finished_at ON core.density_run
  FOR EACH ROW WHEN (OLD.finished_at IS NULL AND NEW.finished_at IS NOT NULL AND NEW.scope_ids IS NULL)
  EXECUTE FUNCTION core.trg_density_run_snapshot();

-- ============================================================
-- 2. 需要整批重算的原因（0095 admin.density_status 裡的判斷搬過來，兩邊共用）
-- ============================================================
CREATE OR REPLACE FUNCTION core.density_stale_reasons() RETURNS text[]
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_algo   integer := COALESCE((SELECT value FROM core.app_setting WHERE key = 'map.density_algo')::integer, 0);
  v_params jsonb := core.density_params();
  v_md5    text := core.density_ranges_md5();
  lf       core.density_run;
  reasons  text[] := '{}';
BEGIN
  IF v_algo = 0 THEN
    RETURN reasons;
  END IF;
  SELECT * INTO lf FROM core.density_run
  WHERE algo = v_algo AND scope_ids IS NULL AND finished_at IS NOT NULL AND source <> 'test'
  ORDER BY id DESC LIMIT 1;
  IF lf.id IS NULL THEN
    reasons := reasons || '這個算法還沒有整批算過'::text;
  ELSE
    IF lf.params IS DISTINCT FROM v_params THEN reasons := reasons || '參數改過'::text; END IF;
    IF lf.ranges_md5 IS DISTINCT FROM v_md5 THEN reasons := reasons || '分類的範圍改過'::text; END IF;
  END IF;
  RETURN reasons;
END $$;
REVOKE ALL ON FUNCTION core.density_stale_reasons() FROM PUBLIC;

-- ============================================================
-- 3. 局部重算
-- ============================================================
CREATE OR REPLACE FUNCTION core.density_recompute_near(p_source text DEFAULT 'save', p_algo integer DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  w_       constant double precision := 20037508.342789244;
  v_algo   integer := COALESCE(p_algo, (SELECT value FROM core.app_setting WHERE key = 'map.density_algo')::integer, 0);
  v_params jsonb := core.density_params();
  cs       double precision;
  v_run    bigint;
  n_chg    integer;
  n_reg    integer;
  n_ctx    integer;
  v_del    integer;
  v_up     integer;
  t0       timestamptz := clock_timestamp();
BEGIN
  IF v_algo NOT IN (1, 2) THEN
    RAISE EXCEPTION '出現級的算法是關閉（map.density_algo＝0）：要指定 p_algo 1（格子配額）或 2（排擠距離）';
  END IF;
  -- 和整批重算同一把鎖（同時只跑一個）
  PERFORM pg_advisory_xact_lock(hashtext('core.density_recompute'));

  DROP TABLE IF EXISTS pg_temp.dz_chg;
  CREATE TEMP TABLE dz_chg ON COMMIT DROP AS SELECT * FROM core.density_input_changes();
  SELECT count(DISTINCT c.id) INTO n_chg FROM pg_temp.dz_chg c;
  IF n_chg = 0 THEN
    RETURN jsonb_build_object('algo', v_algo, 'changedInputs', 0);
  END IF;

  -- z11 的格子：格子配額用它的格子大小，排擠距離用 z11 圖磚（256 px）
  cs := CASE WHEN v_algo = 1 THEN (v_params ->> 'grid_px')::double precision ELSE 256 END * (2 * w_) / (256 * power(2, 11));
  DROP TABLE IF EXISTS pg_temp.dz_now;
  CREATE TEMP TABLE dz_now ON COMMIT DROP AS
  SELECT i.*, floor((i.x + w_) / cs) AS cx, floor((w_ - i.y) / cs) AS cy FROM core.density_inputs(NULL) i;
  DROP TABLE IF EXISTS pg_temp.dz_region;
  CREATE TEMP TABLE dz_region ON COMMIT DROP AS
  SELECT DISTINCT floor((c.x + w_) / cs) AS cx, floor((w_ - c.y) / cs) AS cy FROM pg_temp.dz_chg c;
  -- 範圍內的地標（寫結果）、範圍＋周邊一圈的地標（一起算）
  DROP TABLE IF EXISTS pg_temp.dz_ids;
  CREATE TEMP TABLE dz_ids ON COMMIT DROP AS
  SELECT n.id,
         EXISTS (SELECT 1 FROM pg_temp.dz_region r WHERE r.cx = n.cx AND r.cy = n.cy) AS in_region
  FROM pg_temp.dz_now n
  WHERE EXISTS (SELECT 1 FROM pg_temp.dz_region r WHERE abs(r.cx - n.cx) <= 1 AND abs(r.cy - n.cy) <= 1);
  SELECT count(*) FILTER (WHERE in_region), count(*) INTO n_reg, n_ctx FROM pg_temp.dz_ids;

  INSERT INTO core.density_run (algo, params, source, scope_ids)
  VALUES (v_algo, v_params, p_source, n_reg) RETURNING id INTO v_run;

  DROP TABLE IF EXISTS pg_temp.dz_near;
  CREATE TEMP TABLE dz_near ON COMMIT DROP AS
  SELECT r.* FROM core.density_compute(v_algo, v_params, (SELECT array_agg(d.id) FROM pg_temp.dz_ids d)) r
  WHERE r.feature_id IN (SELECT d.id FROM pg_temp.dz_ids d WHERE d.in_region);

  -- 範圍內與變了的地標：已經不在計算裡的刪掉結果（歇業、改成重要地標、不在地圖上）
  DELETE FROM core.feature_zoom_auto za
  WHERE (za.feature_id IN (SELECT d.id FROM pg_temp.dz_ids d WHERE d.in_region) OR za.feature_id IN (SELECT c.id FROM pg_temp.dz_chg c))
    AND NOT EXISTS (SELECT 1 FROM pg_temp.dz_near r WHERE r.feature_id = za.feature_id);
  GET DIAGNOSTICS v_del = ROW_COUNT;
  -- 範圍內新增或有變的
  INSERT INTO core.feature_zoom_auto AS za (feature_id, min_zoom, label_min_zoom, algo, x, y, run_id)
  SELECT r.feature_id, r.min_zoom, r.label_min_zoom, v_algo, r.x, r.y, v_run FROM pg_temp.dz_near r
  ON CONFLICT (feature_id) DO UPDATE
    SET min_zoom = excluded.min_zoom, label_min_zoom = excluded.label_min_zoom, algo = excluded.algo,
        x = excluded.x, y = excluded.y, run_id = excluded.run_id
    WHERE (za.min_zoom, za.label_min_zoom, za.algo, za.x, za.y) IS DISTINCT FROM
          (excluded.min_zoom, excluded.label_min_zoom, excluded.algo, excluded.x, excluded.y);
  GET DIAGNOSTICS v_up = ROW_COUNT;

  -- 快照：範圍內與變了的換成現在的輸入（刪除的就不再有）
  DELETE FROM core.density_input_snap s
  WHERE s.id IN (SELECT d.id FROM pg_temp.dz_ids d WHERE d.in_region) OR s.id IN (SELECT c.id FROM pg_temp.dz_chg c);
  INSERT INTO core.density_input_snap (id, x, y, label, chars, width, fixed_icon, fixed_label, early, late, label_late, sort_key)
  SELECT n.id, n.x, n.y, n.label, n.chars, n.width, n.fixed_icon, n.fixed_label, n.early, n.late, n.label_late, n.sort_key
  FROM pg_temp.dz_now n WHERE n.id IN (SELECT d.id FROM pg_temp.dz_ids d WHERE d.in_region);

  UPDATE core.density_run SET finished_at = clock_timestamp(), n_items = n_ctx, n_changed = v_del + v_up WHERE id = v_run;
  RETURN jsonb_build_object('run', v_run, 'algo', v_algo, 'changedInputs', n_chg, 'cells', (SELECT count(*) FROM pg_temp.dz_region),
                            'region', n_reg, 'computed', n_ctx, 'changed', v_del + v_up, 'deleted', v_del,
                            'seconds', round(extract(epoch FROM clock_timestamp() - t0)::numeric, 2));
END $$;
REVOKE ALL ON FUNCTION core.density_recompute_near(text, integer) FROM PUBLIC;

-- ============================================================
-- 4. 自動重算（後端每分鐘呼叫）
-- ============================================================
CREATE OR REPLACE FUNCTION core.density_tick(p_now timestamptz DEFAULT now()) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  st       core.density_state;
  v_algo   integer := COALESCE((SELECT value FROM core.app_setting WHERE key = 'map.density_algo')::integer, 0);
  quiet    interval := make_interval(mins => COALESCE(core.setting_value('map.density_quiet_min'), 5)::integer);
  period   interval := make_interval(days => COALESCE(core.setting_value('map.density_period_days'), 7)::integer);
  reasons  text[];
  last_full timestamptz;
  need     boolean;
  max_id   bigint;
  max_at   timestamptz;
  r        jsonb;
BEGIN
  -- 上一次還在跑就不疊上去
  IF NOT pg_try_advisory_xact_lock(hashtext('core.density_tick')) THEN
    RETURN jsonb_build_object('action', 'busy');
  END IF;
  UPDATE core.density_state SET last_tick_at = p_now RETURNING * INTO st;
  IF v_algo NOT IN (1, 2) THEN
    RETURN jsonb_build_object('action', 'off');
  END IF;
  reasons := core.density_stale_reasons();

  -- 1. 每週排程：有需要才整批重算，沒有就記一筆跳過
  SELECT max(finished_at) INTO last_full FROM core.density_run
  WHERE scope_ids IS NULL AND finished_at IS NOT NULL AND source <> 'test';
  IF p_now >= COALESCE(GREATEST(st.last_schedule_at, last_full), '-infinity'::timestamptz) + period THEN
    need := cardinality(reasons) > 0
            OR EXISTS (SELECT 1 FROM core.density_run WHERE source = 'save' AND finished_at > COALESCE(last_full, '-infinity'::timestamptz))
            OR EXISTS (SELECT 1 FROM core.density_input_changes());
    UPDATE core.density_state SET last_schedule_at = p_now;
    IF need THEN
      r := core.density_recompute('schedule', NULL, v_algo);
      RETURN jsonb_build_object('action', 'schedule', 'reasons', to_jsonb(reasons)) || r;
    END IF;
    INSERT INTO core.density_run (algo, params, source, scope_ids, finished_at, n_changed, note)
    VALUES (v_algo, core.density_params(), 'schedule', 0, clock_timestamp(), 0, '沒有異動，跳過');
    RETURN jsonb_build_object('action', 'skipped');
  END IF;

  -- 2. 存檔後：最後一筆異動之後安靜夠久才重算附近
  SELECT max(c.id), max(c.changed_at) INTO max_id, max_at FROM core.change_log c WHERE c.id > st.last_change_id;
  IF max_id IS NULL THEN
    RETURN jsonb_build_object('action', 'idle');
  END IF;
  IF p_now - max_at < quiet THEN
    RETURN jsonb_build_object('action', 'waiting', 'until', max_at + quiet);
  END IF;
  -- 參數或分類範圍還沒套用：先不重算（使用者決定），也不推進處理到哪一筆
  IF cardinality(reasons) > 0 THEN
    RETURN jsonb_build_object('action', 'pending', 'reasons', to_jsonb(reasons));
  END IF;
  r := core.density_recompute_near('save', v_algo);
  UPDATE core.density_state SET last_change_id = GREATEST(last_change_id, max_id);
  RETURN jsonb_build_object('action', 'save') || r;
EXCEPTION WHEN OTHERS THEN
  UPDATE core.density_state SET last_error = SQLERRM, last_error_at = p_now;
  RETURN jsonb_build_object('action', 'error', 'message', SQLERRM);
END $$;
REVOKE ALL ON FUNCTION core.density_tick(timestamptz) FROM PUBLIC;

-- 後端呼叫的入口（只用現在時間）；成功做了事就清掉上次的錯誤
CREATE OR REPLACE FUNCTION admin.density_tick() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE r jsonb := core.density_tick(now());
BEGIN
  IF r ->> 'action' IN ('save', 'schedule', 'skipped') THEN
    UPDATE core.density_state SET last_error = NULL, last_error_at = NULL;
  END IF;
  RETURN r;
END $$;

-- ============================================================
-- 5. 後台：狀態加自動重算、重算紀錄加備註
-- ============================================================
CREATE OR REPLACE FUNCTION admin.density_status() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_algo   integer := COALESCE((SELECT value FROM core.app_setting WHERE key = 'map.density_algo')::integer, 0);
  reasons  text[] := core.density_stale_reasons();
  lf       core.density_run;
  ls       core.density_run;
  st       core.density_state;
  last_full timestamptz;
  pend_at  timestamptz;
  quiet    interval := make_interval(mins => COALESCE(core.setting_value('map.density_quiet_min'), 5)::integer);
  period   interval := make_interval(days => COALESCE(core.setting_value('map.density_period_days'), 7)::integer);
BEGIN
  SELECT * INTO lf FROM core.density_run
  WHERE algo = v_algo AND scope_ids IS NULL AND finished_at IS NOT NULL AND source <> 'test'
  ORDER BY id DESC LIMIT 1;
  SELECT * INTO ls FROM core.density_run WHERE source = 'save' AND finished_at IS NOT NULL ORDER BY id DESC LIMIT 1;
  SELECT * INTO st FROM core.density_state;
  SELECT max(finished_at) INTO last_full FROM core.density_run WHERE scope_ids IS NULL AND finished_at IS NOT NULL AND source <> 'test';
  SELECT min(c.changed_at) INTO pend_at FROM core.change_log c WHERE c.id > st.last_change_id;
  RETURN jsonb_build_object(
    'algo', v_algo,
    'params', core.density_params(),
    'settings', (SELECT jsonb_agg(jsonb_build_object('key', s.key, 'value', s.value, 'minValue', s.min_value, 'maxValue', s.max_value,
                                                     'unit', s.unit, 'description', s.description,
                                                     'updatedAt', s.updated_at, 'updatedBy', s.updated_by) ORDER BY s.key)
                 FROM core.app_setting s WHERE s.key LIKE 'map.density\_%'),
    'needsRecompute', cardinality(reasons) > 0,
    'reasons', to_jsonb(reasons),
    'lastFull', CASE WHEN lf.id IS NOT NULL THEN jsonb_build_object('id', lf.id, 'algo', lf.algo, 'source', lf.source,
                     'startedAt', lf.started_at, 'finishedAt', lf.finished_at, 'nItems', lf.n_items, 'nChanged', lf.n_changed, 'actor', lf.actor) END,
    'results', (SELECT count(*) FROM core.feature_zoom_auto za WHERE za.algo = v_algo),
    'zoom', (WITH lp AS MATERIALIZED (
               SELECT GREATEST(x.min_zoom, 11) AS zi, GREATEST(x.label_min_zoom, x.min_zoom, 11) AS zl FROM pub.landmark_point x)
             SELECT jsonb_agg(jsonb_build_object('z', s.z, 'icons', s.icons, 'labels', s.labels) ORDER BY s.z)
             FROM (SELECT z.z, count(*) FILTER (WHERE lp.zi = z.z) AS icons, count(*) FILTER (WHERE lp.zl = z.z) AS labels
                   FROM generate_series(11, 17) z(z) CROSS JOIN lp GROUP BY z.z) s),
    -- 0096 自動重算
    'auto', jsonb_build_object(
      'quietMin', core.setting_value('map.density_quiet_min'),
      'periodDays', core.setting_value('map.density_period_days'),
      'pendingSince', pend_at,
      'dueAt', CASE WHEN pend_at IS NOT NULL THEN (SELECT max(c.changed_at) FROM core.change_log c WHERE c.id > st.last_change_id) + quiet END,
      'waitingForApply', pend_at IS NOT NULL AND v_algo <> 0 AND cardinality(reasons) > 0,
      'lastSave', CASE WHEN ls.id IS NOT NULL THEN jsonb_build_object('id', ls.id, 'finishedAt', ls.finished_at, 'region', ls.scope_ids,
                       'nChanged', ls.n_changed) END,
      'lastTickAt', st.last_tick_at,
      'lastScheduleAt', st.last_schedule_at,
      'nextScheduleAt', CASE WHEN v_algo <> 0 THEN COALESCE(GREATEST(st.last_schedule_at, last_full), now()) + period END,
      'lastError', st.last_error,
      'lastErrorAt', st.last_error_at)
  );
END $$;

DROP FUNCTION IF EXISTS admin.density_runs(integer);
CREATE FUNCTION admin.density_runs(p_limit integer DEFAULT 20)
RETURNS TABLE (id bigint, algo smallint, params jsonb, source text, scope_ids integer, started_at timestamptz, finished_at timestamptz,
               n_items integer, n_changed integer, actor text, note text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT r.id, r.algo, r.params, r.source, r.scope_ids, r.started_at, r.finished_at, r.n_items, r.n_changed, r.actor, r.note
  FROM core.density_run r
  WHERE r.source <> 'test'
  ORDER BY r.id DESC
  LIMIT least(greatest(COALESCE(p_limit, 20), 1), 200)
$$;

REVOKE ALL ON FUNCTION admin.density_tick() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.density_status() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.density_runs(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.density_tick() TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.density_status() TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.density_runs(integer) TO fgis_app;
