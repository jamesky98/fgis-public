-- 0137 審查流程 R1（開發期程第 13 項；決策紀錄第 49 條）：先審後上、記操作、核可時重播
--
-- 1. core.review_batch（一位編輯者一次送審的一批）、core.review_op（批次裡每一次存檔：執行過的語句、新編號、動到的圖徵）。
-- 2. 編號預留：新圖徵、新形狀等的編號第一次執行時取號並記下（ROLLBACK 不退序列），重播時由觸發器依序用回同一個號碼。
-- 3. 函式：記操作（begin_op／end_op／add_op）、重播（review_replay，以呼叫者身分執行）、送審、撤回、放棄、退回、核可。
-- 4. 開關 review.required（系統參數，預設 0＝關）：打開時編輯只能在記操作或重播時寫入（edit.require_actor 擋）。
-- 5. 異動紀錄加 reviewed_by、review_batch：核可時寫入的每一列記審查者與批次。
SET LOCAL fgis.reason = '0137 審查流程 R1（決策紀錄第 49 條）';

-- ============================================================
-- 1. 表
-- ============================================================
CREATE TABLE core.review_batch (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  editor        text NOT NULL,
  -- draft＝編輯中；submitted＝待審；returned＝退回（編輯者可以繼續改再送）；approving＝核可中（只在核可的交易裡）；approved；discarded＝放棄
  status        text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'returned', 'approving', 'approved', 'discarded')),
  note          text,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  submitted_at  timestamptz,
  reviewed_by   text,
  reviewed_at   timestamptz,
  return_reason text
);
-- 一位編輯者同時只有一批還沒結束的（編輯中、待審、退回）
CREATE UNIQUE INDEX review_batch_open_uq ON core.review_batch (editor) WHERE status IN ('draft', 'submitted', 'returned', 'approving');
CREATE INDEX review_batch_status_idx ON core.review_batch (status, submitted_at);

CREATE TABLE core.review_op (
  batch_id   bigint NOT NULL REFERENCES core.review_batch (id) ON DELETE CASCADE,
  seq        integer NOT NULL,
  label      text NOT NULL,                 -- 給人看的：做了什麼（後端給，例如「修改 #123 的名稱」）
  stmts      jsonb NOT NULL CHECK (jsonb_typeof(stmts) = 'array' AND jsonb_array_length(stmts) > 0),   -- [{sql, params:[text|null]}]
  ids        jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(ids) = 'array'),                            -- [[表名, 編號]]：依取號順序
  features   bigint[] NOT NULL DEFAULT '{}',   -- 動到的圖徵
  sensitive  boolean NOT NULL DEFAULT false,   -- 記操作時動到的圖徵有機敏的
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (batch_id, seq)
);
CREATE INDEX review_op_features_idx ON core.review_op USING gin (features);

REVOKE ALL ON core.review_batch, core.review_op FROM PUBLIC;

ALTER TABLE core.change_log ADD COLUMN IF NOT EXISTS reviewed_by text;
ALTER TABLE core.change_log ADD COLUMN IF NOT EXISTS review_batch bigint;

-- ============================================================
-- 2. 系統參數
-- ============================================================
INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('review.required', 0, 0, 1, '開關', 'system',
   '審查流程：1＝編輯要送審、核可後才生效（先審後上）；0＝存檔直接生效'),
  ('review.max_ops', 200, 10, 1000, '次', 'system',
   '一批待審最多幾次存檔：每次存檔都要重做整批，超過要先送審')
ON CONFLICT (key) DO NOTHING;

-- review.* 跟圖磚無關：不要讓改開關重做全部圖磚（0129 的定義加上 review.%）
CREATE OR REPLACE FUNCTION auth.trg_setting_tile_dirty() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp SET jit = off AS $$
DECLARE other boolean; keys text[] := '{}';
BEGIN
  -- 變動的鍵（新增、修改看新值；修改、刪除看舊值）。auth.*（申請、寄信）、view.*（起始位置）、review.*（審查流程）跟圖磚無關；其他參數照舊全部重做。
  -- 條件只寫一處（冒煙測試的改壞開關要找到恰好一處）
  IF TG_OP <> 'DELETE' THEN SELECT keys || COALESCE(array_agg(n.key), '{}') INTO keys FROM n; END IF;
  IF TG_OP <> 'INSERT' THEN SELECT keys || COALESCE(array_agg(o.key), '{}') INTO keys FROM o; END IF;
  SELECT EXISTS (SELECT 1 FROM unnest(keys) k WHERE k NOT LIKE 'auth.%' AND k NOT LIKE 'view.%' AND k NOT LIKE 'review.%') INTO other;
  IF other THEN   -- 改壞開關 signup_setting_rebuilds、home_setting_rebuilds
    PERFORM tile.invalidate_all();
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION auth.trg_setting_tile_dirty() FROM PUBLIC;

CREATE FUNCTION core.review_on() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE((SELECT value = 1 FROM core.app_setting WHERE key = 'review.required'), false)
$$;
REVOKE ALL ON FUNCTION core.review_on() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.review_on() TO fgis_app;

-- ============================================================
-- 3. 編號預留：record＝記下取到的號碼；replay＝依序用回記下的號碼
-- ============================================================
CREATE FUNCTION core.trg_replay_id() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  mode text := COALESCE(current_setting('fgis.replay_mode', true), '');
  q    jsonb;
  i    integer;
BEGIN
  IF mode = 'record' THEN
    PERFORM set_config('fgis.replay_rec',
      (COALESCE(NULLIF(current_setting('fgis.replay_rec', true), ''), '[]')::jsonb || jsonb_build_array(jsonb_build_array(TG_TABLE_NAME, NEW.id)))::text, true);
  ELSIF mode = 'replay' THEN
    q := COALESCE(NULLIF(current_setting('fgis.replay_ids', true), ''), '[]')::jsonb;
    SELECT min(o - 1) INTO i FROM jsonb_array_elements(q) WITH ORDINALITY e(x, o) WHERE x ->> 0 = TG_TABLE_NAME;
    IF i IS NULL THEN
      RAISE EXCEPTION '重做時多出一筆新的 %（資料和記下操作時不一樣了）', TG_TABLE_NAME USING ERRCODE = 'P0137';
    END IF;
    NEW.id := (q -> i ->> 1)::bigint;   -- 改壞開關 review_replay_new_id（不用回記下的編號）
    PERFORM set_config('fgis.replay_ids', (q - i)::text, true);
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION core.trg_replay_id() FROM PUBLIC;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['feature', 'geom', 'feature_name', 'feature_relation', 'geom_dissolved', 'merge_record'] LOOP
    EXECUTE format('CREATE TRIGGER t00_replay_id BEFORE INSERT ON core.%I FOR EACH ROW EXECUTE FUNCTION core.trg_replay_id()', t);
  END LOOP;
END $$;

-- 開關打開時：帳號的編輯只能在記操作或重播時寫入（0122 的定義加上第三段）
CREATE OR REPLACE FUNCTION edit.require_actor() RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), '');
BEGIN
  IF NULLIF(current_setting('fgis.user', true), '') IS NULL THEN
    RAISE EXCEPTION '缺少操作者（fgis.user）：編輯必須以登入的編輯者身分送出';
  END IF;
  -- 操作者是帳號（後端的編輯）：要能編輯系統圖徵（停用的帳號 actor_permissions 是空的，也擋）。匯入、背景重算、命令列不是帳號，不擋
  IF EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = actor)
     AND NOT 'feat_edit' = ANY (auth.actor_permissions(actor)) THEN   -- 改壞開關 split_feat_edit_open
    RAISE EXCEPTION '只有能編輯系統圖徵的帳號能改' USING ERRCODE = 'check_violation';
  END IF;
  -- 0137：審查流程打開時，帳號的編輯要經過記操作（存檔後退回、記進待審）或重播（核可、讀草稿）
  IF core.review_on() AND EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = actor)
     AND COALESCE(current_setting('fgis.replay_mode', true), '') NOT IN ('record', 'replay') THEN   -- 改壞開關 review_direct_write
    RAISE EXCEPTION '審查流程已開啟：修改要送審，核可後才生效' USING ERRCODE = 'check_violation';
  END IF;
END
$$;
REVOKE ALL ON FUNCTION edit.require_actor() FROM PUBLIC;

-- 異動紀錄：核可的交易裡記審查者與批次（0021 的定義加上兩欄；批次要真的在核可中才記）
CREATE OR REPLACE FUNCTION core.trg_change_log() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  mode   text  := COALESCE(NULLIF(current_setting('fgis.change_log', true), ''), 'full');
  caller text  := core.caller_role();
  o      jsonb := CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END;
  n      jsonb := CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END;
  r      jsonb := COALESCE(n, o);
  key    jsonb := '{}';
  c      text;
  rb     bigint := NULLIF(current_setting('fgis.review_batch', true), '')::bigint;
  rv     text;
BEGIN
  IF mode NOT IN ('full', 'keys') THEN
    RAISE EXCEPTION 'fgis.change_log 只能是 full 或 keys（收到 %）；異動紀錄不可關閉', mode;
  END IF;
  -- 以呼叫者判斷（不是 current_user：這個函式以擁有者身分執行，current_user 永遠是擁有者）
  IF mode = 'keys' AND NOT COALESCE((SELECT rolsuper FROM pg_roles WHERE rolname = caller), false) THEN
    RAISE EXCEPTION 'fgis.change_log=keys 只限資料庫擁有者在首次大量匯入時使用';
  END IF;
  -- 只有系統欄位或衍生欄位變動時不記
  IF TG_OP = 'UPDATE' AND core.row_payload(o) IS NOT DISTINCT FROM core.row_payload(n) THEN
    RETURN NULL;
  END IF;
  FOREACH c IN ARRAY TG_ARGV LOOP
    key := key || jsonb_build_object(c, r -> c);
  END LOOP;
  IF rb IS NOT NULL THEN
    SELECT b.reviewed_by INTO rv FROM core.review_batch b WHERE b.id = rb AND b.status = 'approving';
    IF rv IS NULL THEN rb := NULL; END IF;
  END IF;
  INSERT INTO core.change_log (table_name, row_key, op, old_row, new_row, changed_by, source, reason, reviewed_by, review_batch)
  VALUES (TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, key, left(TG_OP, 1),
          CASE WHEN mode = 'full' THEN o END,
          CASE WHEN mode = 'full' THEN n END,
          COALESCE(NULLIF(current_setting('fgis.user', true), ''), caller),
          core.current_src(), NULLIF(current_setting('fgis.reason', true), ''), rv, rb);
  RETURN NULL;
END
$$;

-- ============================================================
-- 4. 記操作
-- ============================================================
-- 語句的參數換成字面值（$10 先換再換 $1）；參數是文字或 NULL
CREATE FUNCTION core.review_inline(p_sql text, p_params jsonb) RETURNS text
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
-- 由左往右一次掃過：換進去的值不再被掃（參數值裡有「$1」這類字時不會被換第二次；改壞開關 review_inline_rescan）
DECLARE rest text := p_sql; out text := ''; m text[];
BEGIN
  LOOP
    m := regexp_match(rest, '^([^$]*)\$([0-9]+)(.*)$', 's');
    EXIT WHEN m IS NULL;
    out := out || m[1] || quote_nullable(p_params ->> (m[2]::integer - 1));
    rest := m[3];
  END LOOP;
  RETURN out || rest;
END $$;
REVOKE ALL ON FUNCTION core.review_inline(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.review_inline(text, jsonb) TO fgis_app;

-- 一次存檔開始：記下異動紀錄目前到哪，之後取號都記下來
CREATE FUNCTION edit.review_begin_op() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM set_config('fgis.replay_mode', 'record', true);
  PERFORM set_config('fgis.replay_rec', '[]', true);
  PERFORM set_config('fgis.review_mark', COALESCE((SELECT max(id) FROM core.change_log), 0)::text, true);
END $$;
REVOKE ALL ON FUNCTION edit.review_begin_op() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_begin_op() TO fgis_app;

-- 一次存檔結束（呼叫的人接著 ROLLBACK）：回 {ids, features, sensitive}
CREATE FUNCTION edit.review_end_op() RETURNS jsonb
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
    'sensitive', EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = ANY (fs)));
END $$;
REVOKE ALL ON FUNCTION edit.review_end_op() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_end_op() TO fgis_app;

CREATE FUNCTION edit.review_batch_json(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object('id', b.id, 'editor', b.editor, 'status', b.status, 'note', b.note,
    'createdAt', b.created_at, 'updatedAt', b.updated_at, 'submittedAt', b.submitted_at,
    'reviewedBy', b.reviewed_by, 'reviewedAt', b.reviewed_at, 'returnReason', b.return_reason,
    'nOps', (SELECT count(*) FROM core.review_op o WHERE o.batch_id = b.id),
    'sensitive', EXISTS (SELECT 1 FROM core.review_op o WHERE o.batch_id = b.id
                         AND (o.sensitive OR EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = ANY (o.features)))))
  FROM core.review_batch b WHERE b.id = p_id
$$;
REVOKE ALL ON FUNCTION edit.review_batch_json(bigint) FROM PUBLIC;

-- 目前操作者還沒結束的那一批（沒有回 NULL）
CREATE FUNCTION edit.review_mine() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT edit.review_batch_json(b.id) FROM core.review_batch b
  WHERE b.editor = current_setting('fgis.user', true) AND b.status IN ('draft', 'submitted', 'returned')
$$;
REVOKE ALL ON FUNCTION edit.review_mine() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_mine() TO fgis_app;

-- 存檔成功（已 ROLLBACK）後記進自己的批次；回 {batch, seq}
CREATE FUNCTION edit.review_add_op(p_label text, p_stmts jsonb, p_ids jsonb, p_features bigint[], p_sensitive boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  actor text := NULLIF(current_setting('fgis.user', true), '');
  b     core.review_batch;
  n     integer;
BEGIN
  PERFORM set_config('fgis.replay_mode', 'record', true);   -- require_actor 在開關打開時只看這個；這裡不寫圖徵
  PERFORM edit.require_actor();
  PERFORM set_config('fgis.replay_mode', '', true);
  IF jsonb_typeof(p_stmts) IS DISTINCT FROM 'array' OR jsonb_array_length(p_stmts) = 0 THEN
    RAISE EXCEPTION '沒有要記的語句';
  END IF;
  SELECT * INTO b FROM core.review_batch WHERE editor = actor AND status IN ('draft', 'submitted', 'returned') FOR UPDATE;
  IF b.status = 'submitted' THEN   -- 改壞開關 review_edit_submitted
    RAISE EXCEPTION '這一批已經送審：要繼續改，先撤回送審' USING ERRCODE = 'check_violation';
  END IF;
  IF b.id IS NULL THEN
    INSERT INTO core.review_batch (editor) VALUES (actor) RETURNING * INTO b;
  END IF;
  SELECT count(*) INTO n FROM core.review_op WHERE batch_id = b.id;
  IF n >= (SELECT value FROM core.app_setting WHERE key = 'review.max_ops') THEN
    RAISE EXCEPTION '這一批已經有 % 次存檔（上限）：請先送審', n USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO core.review_op (batch_id, seq, label, stmts, ids, features, sensitive)
  VALUES (b.id, n + 1, left(COALESCE(NULLIF(btrim(p_label), ''), '修改'), 200), p_stmts, COALESCE(p_ids, '[]'), COALESCE(p_features, '{}'), COALESCE(p_sensitive, false));
  UPDATE core.review_batch SET updated_at = now() WHERE id = b.id;
  RETURN jsonb_build_object('batch', b.id, 'seq', n + 1);
END $$;
REVOKE ALL ON FUNCTION edit.review_add_op(text, jsonb, jsonb, bigint[], boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_add_op(text, jsonb, jsonb, bigint[], boolean) TO fgis_app;

-- 批次的操作（給重播用）：本人、或有 review 的人；機敏的要 review_r
CREATE FUNCTION edit.review_ops(p_batch bigint) RETURNS TABLE (seq integer, stmts jsonb, ids jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), ''); b core.review_batch;
BEGIN
  SELECT * INTO b FROM core.review_batch WHERE id = p_batch;
  IF b.id IS NULL OR (b.editor IS DISTINCT FROM actor AND NOT edit.review_can_review(p_batch)) THEN
    RAISE EXCEPTION '沒有這個待審批次' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN QUERY SELECT o.seq, o.stmts, o.ids FROM core.review_op o WHERE o.batch_id = p_batch ORDER BY o.seq;
END $$;
REVOKE ALL ON FUNCTION edit.review_ops(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_ops(bigint) TO fgis_app;   -- 重播以呼叫者身分讀操作；函式自己檢查是不是本人或審查者

-- 能不能審這一批：有 review；動到機敏的要 review_r
CREATE FUNCTION edit.review_can_review(p_batch bigint) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT 'review' = ANY (auth.actor_permissions(current_setting('fgis.user', true)))
     AND (NOT COALESCE((edit.review_batch_json(p_batch) ->> 'sensitive')::boolean, false)
          OR 'review_r' = ANY (auth.actor_permissions(current_setting('fgis.user', true))))
$$;
REVOKE ALL ON FUNCTION edit.review_can_review(bigint) FROM PUBLIC;

-- 依序重做這一批（以呼叫者身分執行：語句的權限和原本存檔時一樣）。p_upto：只做到第幾次；回做了幾次
CREATE FUNCTION edit.review_replay(p_batch bigint, p_upto integer DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE o record; s jsonb; n integer := 0;
BEGIN
  FOR o IN SELECT * FROM edit.review_ops(p_batch) x WHERE p_upto IS NULL OR x.seq <= p_upto ORDER BY x.seq LOOP
    PERFORM set_config('fgis.replay_mode', 'replay', true);
    PERFORM set_config('fgis.replay_ids', o.ids::text, true);
    FOR s IN SELECT * FROM jsonb_array_elements(o.stmts) LOOP
      EXECUTE core.review_inline(s ->> 'sql', s -> 'params');
    END LOOP;
    IF COALESCE(NULLIF(current_setting('fgis.replay_ids', true), ''), '[]')::jsonb <> '[]' THEN
      RAISE EXCEPTION '重做第 % 次存檔時少了新增的資料（資料和記下操作時不一樣了）', o.seq USING ERRCODE = 'P0137';
    END IF;
    n := n + 1;
  END LOOP;
  PERFORM set_config('fgis.replay_mode', '', true);
  PERFORM set_config('fgis.replay_ids', '', true);
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION edit.review_replay(bigint, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_replay(bigint, integer) TO fgis_app;

-- ============================================================
-- 5. 送審、撤回、放棄、退回、核可
-- ============================================================
-- 狀態轉換只寫在這裡（本人：submit、withdraw、discard；審查者：return、approve 的開始與結束）
CREATE FUNCTION edit._review_set(p_batch bigint, p_to text, p_text text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), ''); b core.review_batch; ok boolean;
BEGIN
  SELECT * INTO b FROM core.review_batch WHERE id = p_batch FOR UPDATE;
  IF b.id IS NULL THEN RAISE EXCEPTION '沒有這個待審批次' USING ERRCODE = 'no_data_found'; END IF;
  ok := CASE p_to
    WHEN 'submitted' THEN b.editor = actor AND b.status IN ('draft', 'returned')
    WHEN 'draft'     THEN b.editor = actor AND b.status = 'submitted'
    WHEN 'discarded' THEN b.editor = actor AND b.status IN ('draft', 'returned', 'submitted')
    WHEN 'returned'  THEN b.status IN ('submitted', 'approving') AND edit.review_can_review(p_batch)
    WHEN 'approving' THEN b.status = 'submitted' AND edit.review_can_review(p_batch)
    WHEN 'approved'  THEN b.status = 'approving' AND b.reviewed_by = actor
    ELSE false END;
  IF NOT ok THEN
    RAISE EXCEPTION '這一批現在不能這樣處理（狀態 %）', b.status USING ERRCODE = 'check_violation';
  END IF;
  IF p_to = 'submitted' AND NOT EXISTS (SELECT 1 FROM core.review_op WHERE batch_id = p_batch) THEN
    RAISE EXCEPTION '這一批還沒有修改' USING ERRCODE = 'check_violation';
  END IF;
  IF p_to = 'returned' AND NULLIF(btrim(p_text), '') IS NULL THEN
    RAISE EXCEPTION '退回要寫原因' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.review_batch SET status = p_to, updated_at = now(),
    note          = CASE WHEN p_to = 'submitted' THEN COALESCE(NULLIF(btrim(p_text), ''), note) ELSE note END,
    submitted_at  = CASE WHEN p_to = 'submitted' THEN now() WHEN p_to = 'draft' THEN NULL ELSE submitted_at END,
    reviewed_by   = CASE WHEN p_to IN ('approving', 'returned') THEN actor ELSE reviewed_by END,
    reviewed_at   = CASE WHEN p_to IN ('approved', 'returned') THEN now() ELSE reviewed_at END,
    return_reason = CASE WHEN p_to = 'returned' THEN btrim(p_text) WHEN p_to = 'submitted' THEN NULL ELSE return_reason END
  WHERE id = p_batch;
  PERFORM set_config('fgis.review_batch', CASE WHEN p_to = 'approving' THEN p_batch::text ELSE '' END, true);
  RETURN edit.review_batch_json(p_batch);
END $$;
REVOKE ALL ON FUNCTION edit._review_set(bigint, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit._review_set(bigint, text, text) TO fgis_app;

CREATE FUNCTION edit.review_submit(p_batch bigint, p_note text) RETURNS jsonb
LANGUAGE sql SET search_path = pg_catalog, pg_temp AS $$ SELECT edit._review_set(p_batch, 'submitted', p_note) $$;
CREATE FUNCTION edit.review_withdraw(p_batch bigint) RETURNS jsonb
LANGUAGE sql SET search_path = pg_catalog, pg_temp AS $$ SELECT edit._review_set(p_batch, 'draft') $$;
CREATE FUNCTION edit.review_discard(p_batch bigint) RETURNS jsonb
LANGUAGE sql SET search_path = pg_catalog, pg_temp AS $$ SELECT edit._review_set(p_batch, 'discarded') $$;
CREATE FUNCTION edit.review_return(p_batch bigint, p_reason text) RETURNS jsonb
LANGUAGE sql SET search_path = pg_catalog, pg_temp AS $$ SELECT edit._review_set(p_batch, 'returned', p_reason) $$;
REVOKE ALL ON FUNCTION edit.review_submit(bigint, text), edit.review_withdraw(bigint), edit.review_discard(bigint), edit.review_return(bigint, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_submit(bigint, text), edit.review_withdraw(bigint), edit.review_discard(bigint), edit.review_return(bigint, text) TO fgis_app;

-- 核可：以編輯者身分整批重做，全部成功才寫入；有一個失敗就整批不寫、退回給編輯者並寫原因。回 {ok, error?, batch}
-- 以呼叫者身分執行（重做的語句不能以擁有者身分跑）
CREATE FUNCTION edit.review_approve(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  reviewer text := NULLIF(current_setting('fgis.user', true), '');
  b        jsonb;
  err      text;
BEGIN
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

-- 待審清單（審查者看得到的）與每一次存檔的內容（不含語句）
CREATE FUNCTION edit.review_queue() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(edit.review_batch_json(b.id) ORDER BY b.submitted_at), '[]')
  FROM core.review_batch b WHERE b.status = 'submitted' AND edit.review_can_review(b.id)
$$;
CREATE FUNCTION edit.review_op_list(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), ''); ed text;
BEGIN
  SELECT editor INTO ed FROM core.review_batch WHERE id = p_batch;
  IF ed IS NULL OR (ed IS DISTINCT FROM actor AND NOT edit.review_can_review(p_batch)) THEN
    RAISE EXCEPTION '沒有這個待審批次' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN (SELECT COALESCE(jsonb_agg(jsonb_build_object('seq', o.seq, 'label', o.label, 'features', to_jsonb(o.features),
                                                       'sensitive', o.sensitive, 'createdAt', o.created_at) ORDER BY o.seq), '[]')
          FROM core.review_op o WHERE o.batch_id = p_batch);
END $$;
REVOKE ALL ON FUNCTION edit.review_queue(), edit.review_op_list(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_queue(), edit.review_op_list(bigint) TO fgis_app;
