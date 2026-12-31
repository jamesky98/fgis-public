-- 0139 審查流程 R4：整批匯入走審查、送審／核可／退回寄信的收件人（決策紀錄第 49 條第 8 節）
--
-- 使用者 2026-12-17 決定：
-- 1. 匯入自成一批送審：審查開關打開時，匯入的每一列先試寫再退回（給逐列結果），列的內容暫存在 core.import_stage；
--    收尾（edit.import_finish）時建一批「匯入」的待審批次（kind＝import）直接送審，裡面只有一個操作 edit.import_run(匯入批次)。
--    核可時以匯入者身分重做 → 真的寫入。不和編輯者自己的草稿混在一起：讀取不重播它，也不佔一位編輯者只能一批的名額。
--    撤銷（edit.import_undo）、處理差異（edit.import_resolve）在開關打開時由後端經 edit.review_queue_call 各自成一批送審。
-- 2. 寄信：送審寄給審查者（有 review；動到機敏的只寄有 review_r 的；不寄給編輯者自己），核可、退回寄給編輯者（自己審自己的不寄）。
--    收件人只寫在 edit.review_mail_to；寄信紀錄 auth.mail_log 加三種。
--
-- 匯入的操作新增圖徵時不能用回記下的編號（記操作時沒有真的執行過）：操作標 free_ids，重做時以 replay_mode＝import 執行，
-- 取號照序列（core.trg_replay_id 只處理 record、replay）。edit.require_actor 把 import 也當成「經過審查」。
-- 冒煙測試第 359～361 項；改壞開關 review_import_writes、review_import_noop、review_mail_self、review_mail_sens。

SET LOCAL fgis.reason = '0139 審查流程 R4（決策紀錄第 49 條第 8 節）';

-- ============================================================
-- 1. 表
-- ============================================================
ALTER TABLE core.review_batch
  ADD COLUMN kind text NOT NULL DEFAULT 'edit' CHECK (kind IN ('edit', 'import')),   -- edit＝編輯者的草稿；import＝匯入、撤銷匯入、處理差異
  ADD COLUMN import_batch bigint REFERENCES core.import_batch (id);
-- 一位編輯者同時只有一批還沒結束的草稿（匯入的批次不算）
DROP INDEX core.review_batch_open_uq;
CREATE UNIQUE INDEX review_batch_open_uq ON core.review_batch (editor)
  WHERE kind = 'edit' AND status IN ('draft', 'submitted', 'returned', 'approving');

ALTER TABLE core.review_op ADD COLUMN free_ids boolean NOT NULL DEFAULT false;   -- 重做時新編號照序列取（匯入）

-- staged＝審查開關打開時的匯入（列先暫存）；pending＝收尾了、等審查；rejected＝待審批次放棄了
ALTER TABLE core.import_batch DROP CONSTRAINT import_batch_status_check;
ALTER TABLE core.import_batch ADD CONSTRAINT import_batch_status_check
  CHECK (status IN ('running', 'done', 'undone', 'partly_undone', 'staged', 'pending', 'rejected'));

CREATE TABLE core.import_stage (
  batch_id bigint NOT NULL REFERENCES core.import_batch (id) ON DELETE CASCADE,
  row_no   integer NOT NULL CHECK (row_no >= 0),
  r        jsonb NOT NULL,                  -- 送來的那一列（格式同 edit.import_rows）
  PRIMARY KEY (batch_id, row_no)
);
REVOKE ALL ON core.import_stage FROM PUBLIC;
COMMENT ON TABLE core.import_stage IS '審查開關打開時匯入的列（0139）：核可時 edit.import_run 才真的寫入';

ALTER TABLE auth.mail_log DROP CONSTRAINT mail_log_kind_check;
ALTER TABLE auth.mail_log ADD CONSTRAINT mail_log_kind_check
  CHECK (kind IN ('email_verify', 'application_verify', 'application_new', 'application_approved',
                  'application_rejected', 'invite', 'password_reset', 'test',
                  'review_submitted', 'review_approved', 'review_returned'));

-- ============================================================
-- 2. 審查開關打開時的寫入：記操作、重做（record、replay）與匯入的重做（import）
-- ============================================================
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
  -- 0137：審查流程打開時，帳號的編輯要經過記操作（存檔後退回、記進待審）或重播（核可、讀草稿）；0139：匯入的重做與試寫（import）
  IF core.review_on() AND EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = actor)
     AND COALESCE(current_setting('fgis.replay_mode', true), '') NOT IN ('record', 'replay', 'import') THEN   -- 改壞開關 review_direct_write
    RAISE EXCEPTION '審查流程已開啟：修改要送審，核可後才生效' USING ERRCODE = 'check_violation';
  END IF;
END
$$;
REVOKE ALL ON FUNCTION edit.require_actor() FROM PUBLIC;

-- 批次的操作（給重播用）：本人、或有 review 的人；機敏的要 review_r（0137 加上 free_ids）
DROP FUNCTION edit.review_ops(bigint);
CREATE FUNCTION edit.review_ops(p_batch bigint) RETURNS TABLE (seq integer, stmts jsonb, ids jsonb, free_ids boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), ''); b core.review_batch;
BEGIN
  SELECT * INTO b FROM core.review_batch WHERE id = p_batch;
  IF b.id IS NULL OR (b.editor IS DISTINCT FROM actor AND NOT edit.review_can_review(p_batch)) THEN
    RAISE EXCEPTION '沒有這個待審批次' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN QUERY SELECT o.seq, o.stmts, o.ids, o.free_ids FROM core.review_op o WHERE o.batch_id = p_batch ORDER BY o.seq;
END $$;
REVOKE ALL ON FUNCTION edit.review_ops(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_ops(bigint) TO fgis_app;

CREATE OR REPLACE FUNCTION edit.review_replay(p_batch bigint, p_upto integer DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE o record; s jsonb; n integer := 0;
BEGIN
  FOR o IN SELECT * FROM edit.review_ops(p_batch) x WHERE p_upto IS NULL OR x.seq <= p_upto ORDER BY x.seq LOOP
    -- 0139：匯入的操作新編號照序列取（記操作時沒有真的執行過，沒有記下的編號）
    PERFORM set_config('fgis.replay_mode', CASE WHEN o.free_ids THEN 'import' ELSE 'replay' END, true);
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
-- 3. 批次：只看草稿（kind＝edit）；匯入的批次另外列
-- ============================================================
CREATE OR REPLACE FUNCTION edit.review_batch_json(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object('id', b.id, 'editor', b.editor, 'status', b.status, 'note', b.note,
    'createdAt', b.created_at, 'updatedAt', b.updated_at, 'submittedAt', b.submitted_at,
    'reviewedBy', b.reviewed_by, 'reviewedAt', b.reviewed_at, 'returnReason', b.return_reason,
    'kind', b.kind, 'importBatch', b.import_batch,
    'nOps', (SELECT count(*) FROM core.review_op o WHERE o.batch_id = b.id),
    'sensitive', EXISTS (SELECT 1 FROM core.review_op o WHERE o.batch_id = b.id
                         AND (o.sensitive OR EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = ANY (o.features)))))
  FROM core.review_batch b WHERE b.id = p_id
$$;
REVOKE ALL ON FUNCTION edit.review_batch_json(bigint) FROM PUBLIC;

CREATE OR REPLACE FUNCTION edit.review_mine() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT edit.review_batch_json(b.id) FROM core.review_batch b
  WHERE b.editor = current_setting('fgis.user', true) AND b.kind = 'edit' AND b.status IN ('draft', 'submitted', 'returned')
$$;
REVOKE ALL ON FUNCTION edit.review_mine() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_mine() TO fgis_app;

-- 自己還沒結束的匯入批次（待審、退回）
CREATE FUNCTION edit.review_mine_imports() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(edit.review_batch_json(b.id) ORDER BY b.id), '[]') FROM core.review_batch b
  WHERE b.editor = current_setting('fgis.user', true) AND b.kind = 'import' AND b.status IN ('submitted', 'returned')
$$;
REVOKE ALL ON FUNCTION edit.review_mine_imports() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_mine_imports() TO fgis_app;

CREATE OR REPLACE FUNCTION edit.review_add_op(p_label text, p_stmts jsonb, p_ids jsonb, p_features bigint[], p_sensitive boolean) RETURNS jsonb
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
  SELECT * INTO b FROM core.review_batch WHERE editor = actor AND kind = 'edit' AND status IN ('draft', 'submitted', 'returned') FOR UPDATE;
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

-- 匯入相關的操作自成一批、直接送審（內部用：匯入收尾、撤銷、處理差異）。只收這三種語句。
-- p_label 是代碼（import_run:<列數>、import_undo、import_resolve_take:<筆數>、import_resolve_keep:<筆數>），前端依語言顯示；說明（note）是檔名
CREATE FUNCTION edit._review_import_batch(p_import bigint, p_label text, p_sql text, p_params jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), ''); bid bigint;
BEGIN
  IF p_sql NOT IN ('SELECT edit.import_run($1)', 'SELECT edit.import_undo($1)', 'SELECT edit.import_resolve($1, $2::bigint[], $3)') THEN
    RAISE EXCEPTION '不能送審的操作';
  END IF;
  INSERT INTO core.review_batch (editor, kind, import_batch, status, note, submitted_at)
  SELECT actor, 'import', p_import, 'submitted',
         left(ib.file_name || CASE WHEN ib.layer_name <> '' THEN ' › ' || ib.layer_name ELSE '' END, 500), now()
  FROM core.import_batch ib WHERE ib.id = p_import RETURNING id INTO bid;
  INSERT INTO core.review_op (batch_id, seq, label, stmts, free_ids)
  VALUES (bid, 1, left(p_label, 200), jsonb_build_array(jsonb_build_object('sql', p_sql, 'params', p_params)), true);
  RETURN edit.review_batch_json(bid);
END $$;
REVOKE ALL ON FUNCTION edit._review_import_batch(bigint, text, text, jsonb) FROM PUBLIC;

-- 後端在開關打開時呼叫：撤銷匯入、處理差異各自成一批送審（直接呼叫 import_undo／import_resolve 會被 require_actor 擋）
CREATE FUNCTION edit.review_queue_call(p_import bigint, p_what text, p_ids bigint[] DEFAULT NULL, p_take boolean DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM set_config('fgis.replay_mode', 'record', true);
  PERFORM edit.require_actor();
  PERFORM set_config('fgis.replay_mode', '', true);
  IF NOT edit.import_can_manage(p_import) THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  IF p_what = 'undo' THEN
    RETURN edit._review_import_batch(p_import, 'import_undo', 'SELECT edit.import_undo($1)', jsonb_build_array(p_import::text));
  ELSIF p_what = 'resolve' AND p_ids IS NOT NULL AND p_take IS NOT NULL THEN
    RETURN edit._review_import_batch(p_import, CASE WHEN p_take THEN 'import_resolve_take:' ELSE 'import_resolve_keep:' END || cardinality(p_ids),
      'SELECT edit.import_resolve($1, $2::bigint[], $3)', jsonb_build_array(p_import::text, p_ids::text, p_take::text));
  END IF;
  RAISE EXCEPTION '不能送審的操作';
END $$;
REVOKE ALL ON FUNCTION edit.review_queue_call(bigint, text, bigint[], boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_queue_call(bigint, text, bigint[], boolean) TO fgis_app;

-- 前後對照用：批次動到的圖徵（記操作時記下的；匯入另外看匯入批次的每一列，重做之後呼叫才有新增的）
CREATE FUNCTION edit.review_batch_features(p_batch bigint) RETURNS bigint[]
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), ''); b core.review_batch;
BEGIN
  SELECT * INTO b FROM core.review_batch WHERE id = p_batch;
  IF b.id IS NULL OR (b.editor IS DISTINCT FROM actor AND NOT edit.review_can_review(p_batch)) THEN
    RAISE EXCEPTION '沒有這個待審批次' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN (SELECT COALESCE(array_agg(DISTINCT x ORDER BY x), '{}') FROM (
    SELECT unnest(o.features) x FROM core.review_op o WHERE o.batch_id = p_batch
    UNION SELECT i.feature_id FROM core.import_item i WHERE i.batch_id = b.import_batch AND i.feature_id IS NOT NULL
  ) t WHERE x IS NOT NULL);
END $$;
REVOKE ALL ON FUNCTION edit.review_batch_features(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_batch_features(bigint) TO fgis_app;

-- 狀態轉換只寫在這裡（0137 的定義：匯入的批次不能撤回成草稿；放棄時匯入批次改成 rejected、暫存的列刪掉）
CREATE OR REPLACE FUNCTION edit._review_set(p_batch bigint, p_to text, p_text text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), ''); b core.review_batch; ok boolean;
BEGIN
  SELECT * INTO b FROM core.review_batch WHERE id = p_batch FOR UPDATE;
  IF b.id IS NULL THEN RAISE EXCEPTION '沒有這個待審批次' USING ERRCODE = 'no_data_found'; END IF;
  ok := CASE p_to
    WHEN 'submitted' THEN b.editor = actor AND b.status IN ('draft', 'returned')
    WHEN 'draft'     THEN b.editor = actor AND b.status = 'submitted' AND b.kind = 'edit'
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
  -- 放棄匯入：還沒寫入的匯入批次改成 rejected（暫存的列刪掉）；撤銷、差異的批次放棄就是不做
  IF p_to = 'discarded' AND b.kind = 'import' THEN
    UPDATE core.import_batch SET status = 'rejected' WHERE id = b.import_batch AND status = 'pending';
    DELETE FROM core.import_stage s USING core.import_batch ib
    WHERE s.batch_id = b.import_batch AND ib.id = s.batch_id AND ib.status = 'rejected';
  END IF;
  PERFORM set_config('fgis.review_batch', CASE WHEN p_to = 'approving' THEN p_batch::text ELSE '' END, true);
  RETURN edit.review_batch_json(p_batch);
END $$;
REVOKE ALL ON FUNCTION edit._review_set(bigint, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit._review_set(bigint, text, text) TO fgis_app;

-- ============================================================
-- 4. 匯入：開關打開時暫存、收尾送審、核可時寫入
-- ============================================================
CREATE OR REPLACE FUNCTION edit.import_begin(p_file text, p_layer text, p_sha256 text, p_srid integer, p_scheme text, p_mapping jsonb, p_n integer)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  bid bigint;
  who text := current_setting('fgis.user', true);
BEGIN
  -- 0139：審查開關打開時帳號的匯入先暫存（批次本身照樣建，之後的列不寫入）
  PERFORM set_config('fgis.replay_mode', CASE WHEN core.review_on() THEN 'import' ELSE '' END, true);
  PERFORM edit.require_actor();
  PERFORM set_config('fgis.replay_mode', '', true);
  bid := nextval(pg_get_serial_sequence('core.import_batch', 'id'));
  INSERT INTO core.data_source (code, title, acquired_at, sha256, note)
  VALUES ('import:' || bid, left(btrim(p_file) || CASE WHEN COALESCE(btrim(p_layer), '') <> '' THEN ' › ' || btrim(p_layer) ELSE '' END, 300),
          now(), NULLIF(p_sha256, ''), '編輯頁匯入（' || who || '）');
  INSERT INTO core.import_batch (id, created_by, file_name, layer_name, sha256, srid, scheme, mapping, n_rows, source_code, status)
  OVERRIDING SYSTEM VALUE
  VALUES (bid, who, btrim(p_file), COALESCE(btrim(p_layer), ''), NULLIF(p_sha256, ''), p_srid, NULLIF(btrim(p_scheme), ''),
          COALESCE(p_mapping, '{}'), p_n, 'import:' || bid,
          CASE WHEN core.review_on() AND EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = who) THEN 'staged' ELSE 'running' END);
  RETURN bid;
END $$;

-- 一列的寫入（0136 import_rows 的迴圈本體）：錯的那列記原因；回這一列的結果
CREATE FUNCTION edit._import_row(b core.import_batch, r jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE rn integer := (r ->> 'row')::integer; o jsonb; msg text;
BEGIN
  BEGIN   -- 改壞開關 import_row_no_savepoint（拿掉子交易：一列錯整段退回）
    o := edit.import_apply(b.source_code, b.srid, b.scheme, r);
  EXCEPTION WHEN OTHERS THEN
    msg := edit.import_err(SQLERRM);
  END;
  IF msg IS NULL THEN
    INSERT INTO core.import_item (batch_id, row_no, status, feature_id, f_version, f_updated, geoms, action, vals, before, n_conflicts)
    VALUES (b.id, rn, 'ok', (o ->> 'id')::bigint, (o ->> 'f_version')::integer, (o ->> 'f_updated')::timestamptz, o -> 'geoms',
            o ->> 'action', o -> 'vals', NULLIF(o -> 'before', '{}'), COALESCE((o ->> 'conflicts')::integer, 0));
    RETURN jsonb_build_object('row', rn, 'ok', true, 'id', (o ->> 'id')::bigint, 'action', o ->> 'action',
                              'conflicts', COALESCE((o ->> 'conflicts')::integer, 0));
  END IF;
  INSERT INTO core.import_item (batch_id, row_no, status, error) VALUES (b.id, rn, 'failed', msg);
  RETURN jsonb_build_object('row', rn, 'ok', false, 'error', msg);
END $$;
REVOKE ALL ON FUNCTION edit._import_row(core.import_batch, jsonb) FROM PUBLIC;

-- 寫入一段（0136 的定義；0139：暫存的批次只試寫、退回並把列存起來，回的結果加 staged）
CREATE OR REPLACE FUNCTION edit.import_rows(p_batch bigint, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  b   core.import_batch;
  r   jsonb;
  rn  integer;
  o   jsonb;
  res jsonb := '[]';
BEGIN
  SELECT * INTO b FROM core.import_batch WHERE id = p_batch FOR UPDATE;
  PERFORM set_config('fgis.replay_mode', CASE WHEN b.status = 'staged' THEN 'import' ELSE '' END, true);
  PERFORM edit.require_actor();
  IF b.id IS NULL OR b.created_by IS DISTINCT FROM current_setting('fgis.user', true) THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  IF b.status NOT IN ('running', 'staged') THEN
    RAISE EXCEPTION '這一批已經結束，不能再寫入' USING ERRCODE = 'check_violation';
  END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 1000 THEN
    RAISE EXCEPTION '一次最多寫入 1000 筆' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edit.import_src(b.source_code);
  PERFORM set_config('fgis.reason', '匯入批次 ' || b.id || '（' || b.file_name || '）', true);
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    rn := (r ->> 'row')::integer;
    IF rn IS NULL OR rn < 0 OR rn >= b.n_rows THEN
      RAISE EXCEPTION '列號不對：%', r -> 'row' USING ERRCODE = 'check_violation';
    END IF;
    IF b.status = 'staged' THEN
      CONTINUE WHEN EXISTS (SELECT 1 FROM core.import_stage WHERE batch_id = b.id AND row_no = rn);
      BEGIN
        o := edit._import_row(b, r);
        RAISE EXCEPTION USING ERRCODE = 'P0139', MESSAGE = 'staged';   -- 改壞開關 review_import_writes（拿掉這行）
      EXCEPTION WHEN SQLSTATE 'P0139' THEN NULL;
      END;
      INSERT INTO core.import_stage (batch_id, row_no, r) VALUES (b.id, rn, r);
      res := res || jsonb_build_array(o - 'id' || jsonb_build_object('staged', true));
    ELSE
      CONTINUE WHEN EXISTS (SELECT 1 FROM core.import_item WHERE batch_id = b.id AND row_no = rn);
      res := res || jsonb_build_array(edit._import_row(b, r));
    END IF;
  END LOOP;
  PERFORM edit.import_src(NULL);
  PERFORM set_config('fgis.replay_mode', '', true);
  RETURN res;
END $$;

-- 結束一批（之後不能再寫入；沒送到的列不算）。0139：暫存的批次改成 pending，建一批匯入的待審批次並送審
CREATE OR REPLACE FUNCTION edit.import_finish(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE b core.import_batch; rv jsonb;
BEGIN
  SELECT * INTO b FROM core.import_batch WHERE id = p_batch AND created_by = current_setting('fgis.user', true) FOR UPDATE;
  PERFORM set_config('fgis.replay_mode', CASE WHEN b.status = 'staged' THEN 'import' ELSE '' END, true);
  PERFORM edit.require_actor();
  PERFORM set_config('fgis.replay_mode', '', true);
  IF b.id IS NULL THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  IF b.status = 'running' THEN
    UPDATE core.import_batch SET status = 'done', finished_at = now() WHERE id = p_batch;
  ELSIF b.status = 'staged' THEN
    IF NOT EXISTS (SELECT 1 FROM core.import_stage WHERE batch_id = p_batch) THEN
      UPDATE core.import_batch SET status = 'rejected', finished_at = now() WHERE id = p_batch;
    ELSE
      UPDATE core.import_batch SET status = 'pending', finished_at = now() WHERE id = p_batch;
      rv := edit._review_import_batch(p_batch, 'import_run:' || (SELECT count(*) FROM core.import_stage WHERE batch_id = p_batch),
        'SELECT edit.import_run($1)', jsonb_build_array(p_batch::text));
    END IF;
  END IF;
  RETURN edit.import_batch_json(p_batch) || CASE WHEN rv IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('review', rv) END;
END $$;

-- 核可時（重做）真的寫入暫存的列：只能在重做裡執行
CREATE FUNCTION edit.import_run(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE b core.import_batch; s core.import_stage; n integer := 0;
BEGIN
  IF current_setting('fgis.replay_mode', true) IS DISTINCT FROM 'import' THEN
    RAISE EXCEPTION '匯入要經過審查核可' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edit.require_actor();
  SELECT * INTO b FROM core.import_batch WHERE id = p_batch FOR UPDATE;
  IF b.id IS NULL OR b.status <> 'pending' THEN
    RAISE EXCEPTION '匯入批次 % 不是等待審查的狀態（%）', p_batch, b.status USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edit.import_src(b.source_code);
  PERFORM set_config('fgis.reason', '匯入批次 ' || b.id || '（' || b.file_name || '）', true);
  FOR s IN SELECT * FROM core.import_stage WHERE batch_id = b.id ORDER BY row_no LOOP
    PERFORM edit._import_row(b, s.r);   -- 改壞開關 review_import_noop（拿掉這一行）
    n := n + 1;
  END LOOP;
  PERFORM edit.import_src(NULL);
  UPDATE core.import_batch SET status = 'done', finished_at = now() WHERE id = b.id;
  DELETE FROM core.import_stage WHERE batch_id = b.id;
  RETURN jsonb_build_object('rows', n);
END $$;
REVOKE ALL ON FUNCTION edit.import_run(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.import_run(bigint) TO fgis_app;

-- 試算（0136 的定義；0139：開關打開時照樣能試算——每一列都退回，不會寫入）
CREATE OR REPLACE FUNCTION edit.import_check(p_srid integer, p_scheme text, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  r    jsonb;
  res  jsonb := '[]';
  msg  text;
  g    geometry;
  tc   text;
  dups jsonb;
  o    jsonb;
  src  text := 'import:check';
BEGIN
  PERFORM set_config('fgis.replay_mode', CASE WHEN core.review_on() THEN 'import' ELSE '' END, true);
  PERFORM edit.require_actor();
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 1000 THEN
    RAISE EXCEPTION '一次最多試算 1000 筆' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edit.import_src(src);
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    msg := NULL;
    o := NULL;
    dups := '[]';
    BEGIN
      INSERT INTO core.data_source (code, title) VALUES (src, '試算') ON CONFLICT DO NOTHING;
      o := edit.import_apply(src, p_srid, NULLIF(btrim(p_scheme), ''), r);
      RAISE EXCEPTION USING ERRCODE = 'P0135', MESSAGE = 'ok';   -- 改壞開關 import_check_writes（拿掉這行）
    EXCEPTION
      WHEN SQLSTATE 'P0135' THEN NULL;
      WHEN OTHERS THEN msg := edit.import_err(SQLERRM);
    END;
    IF msg IS NULL AND o ->> 'action' = 'new' THEN
      BEGIN
        g := edit.import_geom(r -> 'g', p_srid);
        tc := NULLIF(btrim(r ->> 'type'), '');
        dups := edit.import_dups(split_part(COALESCE(tc, ''), '.', 1), g, NULLIF(btrim(p_scheme), ''), NULLIF(btrim(r ->> 'ext'), ''));
      EXCEPTION WHEN OTHERS THEN NULL;
      END;
    END IF;
    res := res || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('row', r -> 'row', 'ok', msg IS NULL, 'error', msg,
                                      'action', o ->> 'action', 'conflicts', (o ->> 'conflicts')::integer,
                                      'id', CASE WHEN o ->> 'action' <> 'new' THEN (o ->> 'id')::bigint END))
                                    || jsonb_build_object('dups', dups));
  END LOOP;
  PERFORM edit.import_src(NULL);
  PERFORM set_config('fgis.replay_mode', '', true);
  RETURN res;
END $$;

-- 一批的摘要（0136 的定義加上暫存的列數與待審批次）
CREATE OR REPLACE FUNCTION edit.import_batch_json(p_batch bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object('id', b.id, 'createdBy', b.created_by, 'createdAt', b.created_at, 'fileName', b.file_name,
           'layerName', b.layer_name, 'srid', b.srid, 'scheme', b.scheme, 'mapping', b.mapping, 'nRows', b.n_rows, 'status', b.status,
           'finishedAt', b.finished_at, 'undoneAt', b.undone_at, 'undoneBy', b.undone_by,
           'nOk', count(*) FILTER (WHERE i.status = 'ok'), 'nFailed', count(*) FILTER (WHERE i.status = 'failed'),
           'nUndone', count(*) FILTER (WHERE i.status = 'undone'), 'nKept', count(*) FILTER (WHERE i.status = 'kept'),
           'nNew', count(*) FILTER (WHERE i.status <> 'failed' AND i.action = 'new'),
           'nUpdated', count(*) FILTER (WHERE i.status <> 'failed' AND i.action = 'update'),
           'nSame', count(*) FILTER (WHERE i.status <> 'failed' AND i.action = 'same'),
           'nConflicts', (SELECT count(*) FROM core.import_conflict c WHERE c.incoming_src = b.source_code AND c.status = 'open'),
           'nStaged', (SELECT count(*) FROM core.import_stage s WHERE s.batch_id = b.id),
           'reviewBatch', (SELECT max(rb.id) FROM core.review_batch rb WHERE rb.import_batch = b.id AND rb.status IN ('submitted', 'returned')))
  FROM core.import_batch b LEFT JOIN core.import_item i ON i.batch_id = b.id
  WHERE b.id = p_batch
  GROUP BY b.id
$$;

-- ============================================================
-- 5. 寄信的收件人
-- ============================================================
-- p_event：submitted＝寄給能審這一批的人（不含編輯者自己）；approved、returned＝寄給編輯者（審查者就是編輯者時不寄）
CREATE FUNCTION edit.review_mail_to(p_batch bigint, p_event text)
RETURNS TABLE (username text, display_name text, email text, locale text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  WITH b AS (SELECT rb.*, (edit.review_batch_json(rb.id) ->> 'sensitive')::boolean AS sens FROM core.review_batch rb WHERE rb.id = p_batch)
  SELECT u.username, u.display_name, u.email, u.locale
  FROM auth.app_user u, b
  WHERE u.status = 'active' AND u.email IS NOT NULL
    AND CASE p_event
      WHEN 'submitted' THEN u.username <> b.editor   -- 改壞開關 review_mail_self（拿掉這個條件）
                            AND 'review' = ANY (auth.user_permissions(u.id))
                            AND (NOT b.sens OR 'review_r' = ANY (auth.user_permissions(u.id)))   -- 改壞開關 review_mail_sens
      WHEN 'approved' THEN u.username = b.editor AND b.reviewed_by IS DISTINCT FROM b.editor
      WHEN 'returned' THEN u.username = b.editor AND b.reviewed_by IS DISTINCT FROM b.editor
      ELSE false END
  ORDER BY u.id
$$;
REVOKE ALL ON FUNCTION edit.review_mail_to(bigint, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_mail_to(bigint, text) TO fgis_app;

-- ============================================================
-- 6. 前後對照的重做以編輯者身分執行（R3 的修正：只有 review 的帳號重做時會被 require_actor 擋）
-- ============================================================
-- 這一批的編輯者（本人或能審的人才看得到）
CREATE FUNCTION edit.review_editor(p_batch bigint) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), ''); b core.review_batch;
BEGIN
  SELECT * INTO b FROM core.review_batch WHERE id = p_batch;
  IF b.id IS NULL OR (b.editor IS DISTINCT FROM actor AND NOT edit.review_can_review(p_batch)) THEN
    RAISE EXCEPTION '沒有這個待審批次' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN b.editor;
END $$;
REVOKE ALL ON FUNCTION edit.review_editor(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_editor(bigint) TO fgis_app;

-- 以編輯者身分重做（語句的權限和他存檔時一樣），做完換回呼叫者；呼叫的人接著讀、最後 ROLLBACK
CREATE FUNCTION edit.review_replay_as_editor(p_batch bigint) RETURNS integer
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE me text := NULLIF(current_setting('fgis.user', true), ''); n integer;
BEGIN
  PERFORM core.set_actor(edit.review_editor(p_batch));   -- 改壞開關 review_diff_as_caller（拿掉這一行）
  n := edit.review_replay(p_batch);
  PERFORM core.set_actor(me);
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION edit.review_replay_as_editor(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.review_replay_as_editor(bigint) TO fgis_app;
