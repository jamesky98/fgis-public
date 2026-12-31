-- 0136 向量檔整批匯入：第二期，依外部識別碼重新匯入（決策紀錄第 48 條第 8 節；開發期程第 22 項）
-- 使用者 2026-12-09 決定：
-- 1. 逐欄位比對：同一種外部識別碼已經有的圖徵不新增，改成更新。每個欄位、形狀各自看「目前的值是誰設的」：
--    沒有來源或匯入設的（來源系列 import）就換成新版；人工或其他來源設的不動，新版的值寫進 core.import_conflict（差異）。
--    名稱、英文名稱、存在時間看 core.feature.provenance；形狀用既有的 core.apply_import_geom；
--    分類屬性沒有逐欄的來源，改看「上一次匯入的值」：目前的值是空的或等於上一次匯入的值才換。
-- 2. 差異在匯入對話窗逐筆決定：edit.import_conflicts 列出、edit.import_resolve 採用新值（記成匯入的來源，下次匯入照樣可以更新）或保留現值。
-- 3. 撤銷時改回更新前的值：core.import_item.before 記更新前的值；之後沒人再改過的才還原，改過的留下並寫原因。
-- 4. 分類不同時列為差異，不自動改（分類影響允許的形狀與圖層）；形狀種類不同（例如原本是面、新版是點）也列為差異，要在地圖上改。
-- 5. 新版裡已經沒有的舊圖徵不動，試算時列出來（edit.import_missing）。
-- 冒煙測試第 351～353 項；改壞開關 reimport_overwrite_manual、reimport_attr_overwrite、reimport_no_restore、reimport_resolve_noop。

SET LOCAL fgis.source = 'seed:0136';
SET LOCAL fgis.reason = '0136 依外部識別碼重新匯入';

-- ============================================================
-- 1. 表
-- ============================================================
ALTER TABLE core.import_item
  ADD COLUMN action      text NOT NULL DEFAULT 'new' CHECK (action IN ('new', 'update', 'same')),
  ADD COLUMN vals        jsonb,               -- 這一列匯入的值 {type, name, name_en, exist_from, exist_from_prec, attrs}：下一次匯入比對分類屬性用
  ADD COLUMN before      jsonb,               -- 更新前的值 {fields:{欄位: {…}}, attrs:{欄位編號: 值}, geom:{id, wkb}}：撤銷時還原
  ADD COLUMN n_conflicts integer NOT NULL DEFAULT 0;
COMMENT ON COLUMN core.import_item.action IS 'new＝新增；update＝更新既有的圖徵；same＝和既有的一樣，沒有寫入（0136）';

-- ============================================================
-- 2. 共用
-- ============================================================
-- 差異寫進 core.import_conflict（同一筆、同一欄、同一個來源系列只留一筆開著的）
CREATE FUNCTION edit.import_conflict_put(p_fid bigint, p_gid bigint, p_path text, p_cur jsonb, p_cur_src text, p_inc jsonb) RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  IF p_gid IS NULL THEN
    INSERT INTO core.import_conflict (feature_id, path, current_value, current_src, incoming_value, incoming_src)
    VALUES (p_fid, p_path, p_cur, p_cur_src, p_inc, core.current_src())
    ON CONFLICT (feature_id, path, (core.src_family(incoming_src))) WHERE status = 'open' AND feature_id IS NOT NULL
    DO UPDATE SET incoming_value = EXCLUDED.incoming_value, incoming_src = EXCLUDED.incoming_src,
                  current_value = EXCLUDED.current_value, current_src = EXCLUDED.current_src, detected_at = now();
  ELSE
    INSERT INTO core.import_conflict (geom_id, path, current_value, current_src, incoming_value, incoming_src)
    VALUES (p_gid, p_path, p_cur, p_cur_src, p_inc, core.current_src())
    ON CONFLICT (geom_id, path, (core.src_family(incoming_src))) WHERE status = 'open' AND geom_id IS NOT NULL
    DO UPDATE SET incoming_value = EXCLUDED.incoming_value, incoming_src = EXCLUDED.incoming_src,
                  current_value = EXCLUDED.current_value, current_src = EXCLUDED.current_src, detected_at = now();
  END IF;
END $$;
REVOKE ALL ON FUNCTION edit.import_conflict_put(bigint, bigint, text, jsonb, text, jsonb) FROM PUBLIC;

-- 圖徵的欄位一次寫好（p_vals 的鍵＝欄位；存在時間與精度一起寫，避免一半一半）
CREATE FUNCTION edit.import_set_fields(p_fid bigint, p_vals jsonb) RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE sets text;
BEGIN
  SELECT string_agg(format('%1$I = x.%1$I', k), ', ') INTO sets FROM jsonb_object_keys(p_vals) k;
  IF sets IS NULL THEN RETURN; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(p_vals) k WHERE k NOT IN ('name', 'name_en', 'exist_from', 'exist_from_prec')) THEN
    RAISE EXCEPTION '不支援的匯入欄位：%', p_vals;
  END IF;
  EXECUTE format('UPDATE core.feature f SET %s FROM jsonb_populate_record(NULL::core.feature, $1) x WHERE f.id = $2', sets) USING p_vals, p_fid;
END $$;
REVOKE ALL ON FUNCTION edit.import_set_fields(bigint, jsonb) FROM PUBLIC;

-- 一組欄位（p_cols 的第一個是差異的名稱）：回 {r: unchanged|updated|conflict, before?}
CREATE FUNCTION edit.import_field(p_fid bigint, p_cols text[], p_vals jsonb) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  row_j jsonb;
  cur   jsonb;
  want  jsonb;
  csrc  text;
  inc   text := core.current_src();
BEGIN
  SELECT to_jsonb(f) INTO row_j FROM core.feature f WHERE f.id = p_fid FOR UPDATE;
  SELECT jsonb_object_agg(c, COALESCE(row_j -> c, 'null')), jsonb_object_agg(c, COALESCE(p_vals -> c, 'null'))
  INTO cur, want FROM unnest(p_cols) c;
  IF cur = want THEN
    UPDATE core.import_conflict SET status = 'obsolete', resolved_at = now(), resolved_by = core.current_actor()
    WHERE status = 'open' AND feature_id = p_fid AND path = p_cols[1] AND core.src_family(incoming_src) = core.src_family(inc);
    RETURN '{"r":"unchanged"}';
  END IF;
  csrc := row_j -> 'provenance' -> p_cols[1] ->> 'src';
  IF csrc IS NULL OR core.src_family(csrc) = core.src_family(inc) THEN   -- 改壞開關 reimport_overwrite_manual（OR true）
    PERFORM edit.import_set_fields(p_fid, want);
    RETURN jsonb_build_object('r', 'updated', 'before', cur);
  END IF;
  PERFORM edit.import_conflict_put(p_fid, NULL, p_cols[1], cur, csrc, want);
  RETURN '{"r":"conflict"}';
END $$;
REVOKE ALL ON FUNCTION edit.import_field(bigint, text[], jsonb) FROM PUBLIC;

-- 一個分類屬性：目前的值是空的或等於上一次匯入的值才換；回 {r, before?}
CREATE FUNCTION edit.import_attr(p_fid bigint, p_type text, p_key text, p_val jsonb, p_last jsonb) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  cur jsonb;
  inc text := core.current_src();
BEGIN
  SELECT COALESCE(attrs -> p_key, 'null') INTO cur FROM core.feature_class WHERE feature_id = p_fid AND type_code = p_type;
  cur := COALESCE(cur, 'null');
  p_val := COALESCE(p_val, 'null');
  IF cur = p_val THEN
    UPDATE core.import_conflict SET status = 'obsolete', resolved_at = now(), resolved_by = core.current_actor()
    WHERE status = 'open' AND feature_id = p_fid AND path = 'attrs.' || p_key AND core.src_family(incoming_src) = core.src_family(inc);
    RETURN '{"r":"unchanged"}';
  END IF;
  IF cur = 'null' OR cur = COALESCE(p_last, 'null') THEN   -- 改壞開關 reimport_attr_overwrite（OR true）
    PERFORM edit.patch_class_attrs(p_fid, p_type, jsonb_build_object(p_key, p_val), jsonb_build_object(p_key, cur));
    RETURN jsonb_build_object('r', 'updated', 'before', cur);
  END IF;
  PERFORM edit.import_conflict_put(p_fid, NULL, 'attrs.' || p_key, cur, NULL, p_val);
  RETURN '{"r":"conflict"}';
END $$;
REVOKE ALL ON FUNCTION edit.import_attr(bigint, text, text, jsonb, jsonb) FROM PUBLIC;

-- 匯入後的狀態（撤銷時比對有沒有人改過）
CREATE FUNCTION edit.import_after(p_fid bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object('id', f.id, 'f_version', f.version, 'f_updated', f.updated_at,
           'geoms', (SELECT COALESCE(jsonb_agg(jsonb_build_array(x.id, x.version) ORDER BY x.id), '[]')
                     FROM core.feature_geom fg JOIN core.geom x ON x.id = fg.geom_id WHERE fg.feature_id = f.id))
  FROM core.feature f WHERE f.id = p_fid
$$;
REVOKE ALL ON FUNCTION edit.import_after(bigint) FROM PUBLIC;

-- 更新既有的一筆（呼叫的人負責子交易）。回 {id, action, conflicts, before, f_version, f_updated, geoms}
CREATE FUNCTION edit.import_update(p_fid bigint, p_srid integer, r jsonb) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  tc     text := NULLIF(btrim(r ->> 'type'), '');
  cur_tc text;
  g      geometry;
  rl     text;
  gid    bigint;
  o      jsonb;
  k      text;
  last   jsonb;
  nconf  integer := 0;
  nupd   integer := 0;
  bf     jsonb := '{}';
  ba     jsonb := '{}';
  bg     jsonb;
  res    text;
  cur_g  geometry;
BEGIN
  IF edit.hidden(p_fid) THEN
    RAISE EXCEPTION '外部識別碼對到的圖徵 % 你沒有權限修改', p_fid;
  END IF;
  SELECT type_code INTO cur_tc FROM core.feature_class WHERE feature_id = p_fid AND is_primary;
  g := edit.import_geom(r -> 'g', p_srid);
  -- 分類：不同就列為差異，不改（使用者 2026-12-09）
  IF tc IS NOT NULL AND tc IS DISTINCT FROM cur_tc THEN
    IF NOT EXISTS (SELECT 1 FROM core.feature_type WHERE code = tc) THEN
      RAISE EXCEPTION '沒有這個分類：%', tc;
    END IF;
    PERFORM edit.import_conflict_put(p_fid, NULL, 'type', to_jsonb(cur_tc), NULL, to_jsonb(tc));
    nconf := nconf + 1;
  ELSE
    UPDATE core.import_conflict SET status = 'obsolete', resolved_at = now(), resolved_by = core.current_actor()
    WHERE status = 'open' AND feature_id = p_fid AND path = 'type' AND core.src_family(incoming_src) = core.src_family(core.current_src());
  END IF;
  -- 欄位（檔案有對應的才比；沒對應的鍵不在 r 裡＝不動）
  FOR o IN
    SELECT edit.import_field(p_fid, c.cols, r)
    FROM (VALUES (ARRAY['name']), (ARRAY['name_en']), (ARRAY['exist_from', 'exist_from_prec'])) c(cols)
    WHERE r ? c.cols[1]
  LOOP
    IF o ->> 'r' = 'updated' THEN
      nupd := nupd + 1;
      bf := bf || jsonb_build_object((SELECT min(x) FROM jsonb_object_keys(o -> 'before') x WHERE x <> 'exist_from_prec'), o -> 'before');
    ELSIF o ->> 'r' = 'conflict' THEN
      nconf := nconf + 1;
    END IF;
  END LOOP;
  -- 分類屬性（分類一樣時）：上一次匯入的值在 core.import_item.vals
  IF tc IS NOT DISTINCT FROM cur_tc AND jsonb_typeof(r -> 'attrs') = 'object' THEN
    FOR k IN SELECT jsonb_object_keys(r -> 'attrs') LOOP
      SELECT i.vals -> 'attrs' -> k INTO last FROM core.import_item i
      WHERE i.feature_id = p_fid AND i.status IN ('ok', 'kept') ORDER BY i.batch_id DESC LIMIT 1;
      o := edit.import_attr(p_fid, cur_tc, k, r -> 'attrs' -> k, last);
      IF o ->> 'r' = 'updated' THEN
        nupd := nupd + 1;
        ba := ba || jsonb_build_object(k, o -> 'before');
      ELSIF o ->> 'r' = 'conflict' THEN
        nconf := nconf + 1;
      END IF;
    END LOOP;
  END IF;
  -- 形狀：同一個角色的形狀，沒人改過才換（core.apply_import_geom 看形狀的來源）
  BEGIN
    rl := edit.import_role(COALESCE(cur_tc, tc), g);
  EXCEPTION WHEN OTHERS THEN
    rl := NULL;
  END;
  SELECT fg.geom_id INTO gid FROM core.feature_geom fg WHERE fg.feature_id = p_fid AND fg.role = rl ORDER BY fg.geom_id LIMIT 1;
  IF gid IS NULL THEN
    -- 形狀的種類不同：列為差異，要在地圖上改
    PERFORM edit.import_conflict_put(p_fid, NULL, 'geom', NULL, NULL, ST_AsGeoJSON(g, 9)::jsonb);
    nconf := nconf + 1;
  ELSIF EXISTS (SELECT 1 FROM core.feature_geom fg WHERE fg.geom_id = gid AND fg.feature_id <> p_fid) THEN
    SELECT geom INTO cur_g FROM core.geom WHERE id = gid;
    IF NOT (ST_OrderingEquals(cur_g, g) OR (ST_Dimension(cur_g) = ST_Dimension(g) AND core.hausdorff_m(cur_g, g) < 0.001)) THEN
      PERFORM edit.import_conflict_put(p_fid, NULL, 'geom', '"shared"', NULL, ST_AsGeoJSON(g, 9)::jsonb);
      nconf := nconf + 1;
    END IF;
  ELSE
    SELECT geom, jsonb_build_object('id', gid, 'wkb', encode(ST_AsEWKB(geom), 'hex')) INTO cur_g, bg FROM core.geom WHERE id = gid;
    -- 形狀沒變（1 mm 內；存的是 Multi、檔案是單一的也算一樣，所以比維度不比型別）就不算更新：apply_import_geom 只看來源，相同的也會回 updated（NAS 試跑時「沒有變動」被記成更新）
    IF ST_OrderingEquals(cur_g, g) OR (ST_Dimension(cur_g) = ST_Dimension(g) AND core.hausdorff_m(cur_g, g) < 0.001) THEN
      res := 'unchanged';
    ELSE
      res := core.apply_import_geom(gid, g);
    END IF;
    IF res = 'updated' THEN
      nupd := nupd + 1;
    ELSE
      bg := NULL;
      IF res = 'conflict' THEN nconf := nconf + 1; END IF;
    END IF;
  END IF;
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  RETURN edit.import_after(p_fid) || jsonb_build_object(
    'action', CASE WHEN nupd > 0 THEN 'update' ELSE 'same' END, 'conflicts', nconf,
    'before', jsonb_strip_nulls(jsonb_build_object('fields', NULLIF(bf, '{}'), 'attrs', NULLIF(ba, '{}'), 'geom', bg)));
END $$;
REVOKE ALL ON FUNCTION edit.import_update(bigint, integer, jsonb) FROM PUBLIC;

-- 一列：外部識別碼對到既有的圖徵就更新，否則新增（0135 的 edit.import_one）。回 {id, action, conflicts, before?, vals, …}
CREATE FUNCTION edit.import_apply(p_src text, p_srid integer, p_scheme text, r jsonb) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  ext  text := NULLIF(btrim(r ->> 'ext'), '');
  fid  bigint;
  o    jsonb;
  vals jsonb := jsonb_strip_nulls(jsonb_build_object('type', r -> 'type', 'attrs', r -> 'attrs'))
                || (SELECT COALESCE(jsonb_object_agg(k, r -> k), '{}') FROM unnest(ARRAY['name', 'name_en', 'exist_from', 'exist_from_prec']) k WHERE r ? k);
BEGIN
  IF ext IS NOT NULL AND p_scheme IS NOT NULL THEN
    SELECT e.feature_id INTO fid FROM core.external_id e JOIN core.feature f ON f.id = e.feature_id
    WHERE e.scheme = p_scheme AND e.external_id = ext;
  END IF;
  IF fid IS NULL THEN
    o := edit.import_one(p_src, p_srid, p_scheme, r) || '{"action":"new","conflicts":0}';
  ELSE
    o := edit.import_update(fid, p_srid, r);
  END IF;
  RETURN o || jsonb_build_object('vals', vals);
END $$;
REVOKE ALL ON FUNCTION edit.import_apply(text, integer, text, jsonb) FROM PUBLIC;

-- ============================================================
-- 3. 對外的函式：試算、寫入改走 edit.import_apply
-- ============================================================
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
  RETURN res;
END $$;

CREATE OR REPLACE FUNCTION edit.import_rows(p_batch bigint, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  b   core.import_batch;
  r   jsonb;
  rn  integer;
  o   jsonb;
  msg text;
  res jsonb := '[]';
BEGIN
  PERFORM edit.require_actor();
  SELECT * INTO b FROM core.import_batch WHERE id = p_batch FOR UPDATE;
  IF NOT FOUND OR b.created_by IS DISTINCT FROM current_setting('fgis.user', true) THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  IF b.status <> 'running' THEN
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
    CONTINUE WHEN EXISTS (SELECT 1 FROM core.import_item WHERE batch_id = b.id AND row_no = rn);
    msg := NULL;
    BEGIN   -- 改壞開關 import_row_no_savepoint（拿掉子交易：一列錯整段退回）
      o := edit.import_apply(b.source_code, b.srid, b.scheme, r);
    EXCEPTION WHEN OTHERS THEN
      msg := edit.import_err(SQLERRM);
    END;
    IF msg IS NULL THEN
      INSERT INTO core.import_item (batch_id, row_no, status, feature_id, f_version, f_updated, geoms, action, vals, before, n_conflicts)
      VALUES (b.id, rn, 'ok', (o ->> 'id')::bigint, (o ->> 'f_version')::integer, (o ->> 'f_updated')::timestamptz, o -> 'geoms',
              o ->> 'action', o -> 'vals', NULLIF(o -> 'before', '{}'), COALESCE((o ->> 'conflicts')::integer, 0));
      res := res || jsonb_build_array(jsonb_build_object('row', rn, 'ok', true, 'id', (o ->> 'id')::bigint, 'action', o ->> 'action',
                                                         'conflicts', COALESCE((o ->> 'conflicts')::integer, 0)));
    ELSE
      INSERT INTO core.import_item (batch_id, row_no, status, error) VALUES (b.id, rn, 'failed', msg);
      res := res || jsonb_build_array(jsonb_build_object('row', rn, 'ok', false, 'error', msg));
    END IF;
  END LOOP;
  PERFORM edit.import_src(NULL);
  RETURN res;
END $$;

-- 新版裡已經沒有的（同一種外部識別碼、還在的圖徵）：不動，列出來。p_exts＝這次檔案裡全部的外部識別碼
CREATE FUNCTION edit.import_missing(p_scheme text, p_exts jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM edit.require_actor();
  IF jsonb_typeof(p_exts) <> 'array' OR jsonb_array_length(p_exts) > 50000 THEN
    RAISE EXCEPTION '一批最多 % 筆', 50000 USING ERRCODE = 'check_violation';
  END IF;
  RETURN (
    WITH x AS MATERIALIZED (SELECT DISTINCT v FROM jsonb_array_elements_text(p_exts) v),
    m AS (
      SELECT e.feature_id AS id, f.name, e.external_id AS ext
      FROM core.external_id e JOIN core.feature f ON f.id = e.feature_id
      WHERE e.scheme = btrim(p_scheme)
        AND NOT EXISTS (SELECT 1 FROM x WHERE x.v = e.external_id)
        AND NOT edit.hidden(f.id))
    SELECT jsonb_build_object('n', (SELECT count(*) FROM m),
             'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'ext', ext) ORDER BY ext)
                                FROM (SELECT * FROM m ORDER BY ext LIMIT 100) s), '[]')));
END $$;

-- 一批的摘要：加上新增、更新、沒有變動、還開著的差異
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
           'nConflicts', (SELECT count(*) FROM core.import_conflict c WHERE c.incoming_src = b.source_code AND c.status = 'open'))
  FROM core.import_batch b LEFT JOIN core.import_item i ON i.batch_id = b.id
  WHERE b.id = p_batch
  GROUP BY b.id
$$;

-- ============================================================
-- 4. 差異：列出、逐筆決定
-- ============================================================
CREATE FUNCTION edit.import_conflicts(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE b core.import_batch;
BEGIN
  PERFORM edit.require_actor();
  IF NOT edit.import_can_manage(p_batch) THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  SELECT * INTO b FROM core.import_batch WHERE id = p_batch;
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', c.id, 'featureId', fid, 'name', f.name, 'path', c.path, 'status', c.status,
             'attrName', (SELECT d.name_zh FROM core.type_attr_def d WHERE c.path = 'attrs.' || d.id),
             -- 形狀不送坐標（太大），只說有沒有不同
             'current', CASE WHEN c.path = 'geom' THEN NULL ELSE c.current_value END,
             'incoming', CASE WHEN c.path = 'geom' THEN NULL ELSE c.incoming_value END,
             'shared', CASE WHEN c.current_value = '"shared"' THEN true END,
             'kindDiffers', CASE WHEN c.path = 'geom' AND c.geom_id IS NULL AND c.current_value IS NULL THEN true END)) ORDER BY c.id)
    FROM (SELECT c.*, COALESCE(c.feature_id, (SELECT min(fg.feature_id) FROM core.feature_geom fg WHERE fg.geom_id = c.geom_id)) AS fid
          FROM core.import_conflict c WHERE c.incoming_src = b.source_code ORDER BY c.id LIMIT 2000) c
    LEFT JOIN core.feature f ON f.id = c.fid), '[]');
END $$;

-- 採用新值（記成匯入的來源：下一次匯入照樣可以更新）或保留現值。回 [{id, ok, error?}]
CREATE FUNCTION edit.import_resolve(p_batch bigint, p_ids bigint[], p_take boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  b   core.import_batch;
  c   core.import_conflict;
  fid bigint;
  tc  text;
  cur jsonb;
  k   text;
  msg text;
  res jsonb := '[]';
BEGIN
  PERFORM edit.require_actor();
  IF NOT edit.import_can_manage(p_batch) THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  SELECT * INTO b FROM core.import_batch WHERE id = p_batch;
  IF cardinality(p_ids) > 2000 THEN
    RAISE EXCEPTION '一次最多 2000 筆' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM set_config('fgis.reason', '匯入批次 ' || b.id || ' 的差異：' || CASE WHEN p_take THEN '採用新值' ELSE '保留現值' END, true);
  FOR c IN SELECT * FROM core.import_conflict WHERE id = ANY (p_ids) AND incoming_src = b.source_code AND status = 'open' ORDER BY id FOR UPDATE LOOP
    msg := NULL;
    fid := COALESCE(c.feature_id, (SELECT min(fg.feature_id) FROM core.feature_geom fg WHERE fg.geom_id = c.geom_id));
    IF p_take THEN
      BEGIN
        IF edit.hidden(fid) THEN
          RAISE EXCEPTION '沒有權限修改圖徵 %', fid;
        END IF;
        PERFORM edit.import_src(c.incoming_src);
        IF c.path IN ('name', 'name_en', 'exist_from') THEN
          PERFORM edit.import_set_fields(fid, c.incoming_value);
        ELSIF c.path = 'type' THEN
          UPDATE edit.feature SET type_code = c.incoming_value #>> '{}', base_version = (SELECT version FROM core.feature WHERE id = fid) WHERE id = fid;
        ELSIF c.path LIKE 'attrs.%' THEN
          k := substr(c.path, 7);
          SELECT type_code, COALESCE(attrs -> k, 'null') INTO tc, cur FROM core.feature_class WHERE feature_id = fid AND is_primary;
          PERFORM edit.patch_class_attrs(fid, tc, jsonb_build_object(k, c.incoming_value), jsonb_build_object(k, cur));
        ELSIF c.path = 'geom' AND c.geom_id IS NOT NULL THEN
          UPDATE core.geom SET geom = ST_SetSRID(ST_GeomFromGeoJSON(c.incoming_value::text), 4326) WHERE id = c.geom_id;
        ELSE
          RAISE EXCEPTION '形狀的種類不同或和別的圖徵共用，請在地圖上改';
        END IF;
        SET CONSTRAINTS core.t95_integrity IMMEDIATE;
        SET CONSTRAINTS core.t95_integrity DEFERRED;
        UPDATE core.import_conflict SET status = 'take_incoming', resolved_by = core.current_actor(), resolved_at = now()
        WHERE id = c.id;   -- 改壞開關 reimport_resolve_noop（只改狀態、不寫值：把上面的寫入整段拿掉）
      EXCEPTION WHEN OTHERS THEN
        msg := edit.import_err(SQLERRM);
      END;
      PERFORM edit.import_src(NULL);
    ELSE
      UPDATE core.import_conflict SET status = 'keep_current', resolved_by = core.current_actor(), resolved_at = now() WHERE id = c.id;
    END IF;
    res := res || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('id', c.id, 'ok', msg IS NULL, 'error', msg)));
  END LOOP;
  RETURN res;
END $$;

-- ============================================================
-- 5. 撤銷：新增的刪掉、更新的改回更新前的值（之後沒人再改過的才做）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.import_undo(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  b    core.import_batch;
  it   core.import_item;
  why  text;
  gids bigint[];
  nd   integer := 0;
  nr   integer := 0;
  kept jsonb := '[]';
  k    text;
  v    jsonb;
BEGIN
  PERFORM edit.require_actor();
  IF NOT edit.import_can_manage(p_batch) THEN
    RAISE EXCEPTION '沒有這個匯入批次，或只有匯入的人與能管理圖徵資料的人可以撤銷' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO b FROM core.import_batch WHERE id = p_batch FOR UPDATE;
  IF b.status = 'undone' THEN
    RAISE EXCEPTION '這一批已經撤銷過了' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM set_config('fgis.reason', '撤銷匯入批次 ' || b.id || '（' || b.file_name || '）', true);
  -- 還原的值記成這一批的來源（匯入系列）：下一次匯入照樣可以更新
  PERFORM edit.import_src(b.source_code);
  FOR it IN SELECT * FROM core.import_item WHERE batch_id = b.id AND status IN ('ok', 'kept') ORDER BY row_no FOR UPDATE LOOP
    why := NULL;
    SELECT array_agg(fg.geom_id) INTO gids FROM core.feature_geom fg WHERE fg.feature_id = it.feature_id;
    IF NOT EXISTS (SELECT 1 FROM core.feature WHERE id = it.feature_id) THEN
      why := NULL;   -- 已經不在了：當作撤銷了
    ELSIF EXISTS (SELECT 1 FROM core.feature f WHERE f.id = it.feature_id
                  AND (f.version <> it.f_version OR f.updated_at IS DISTINCT FROM it.f_updated)) THEN   -- 改壞開關 import_undo_changed_ok
      why := '匯入後被修改過';
    ELSIF (SELECT COALESCE(jsonb_agg(jsonb_build_array(x.id, x.version) ORDER BY x.id), '[]')
           FROM core.feature_geom fg JOIN core.geom x ON x.id = fg.geom_id WHERE fg.feature_id = it.feature_id) IS DISTINCT FROM it.geoms THEN
      why := '匯入後形狀被修改過';
    ELSIF it.action = 'same' THEN
      NULL;   -- 沒寫過什麼：當作撤銷了（匯入後又改過的，例如在差異裡採用了新值，上面已經留下並寫原因）
    ELSIF it.action = 'update' THEN
      BEGIN   -- 改回更新前的值
        IF it.before ? 'fields' THEN   -- 改壞開關 reimport_no_restore（IF false）
          FOR k, v IN SELECT * FROM jsonb_each(it.before -> 'fields') LOOP
            PERFORM edit.import_set_fields(it.feature_id, v);
          END LOOP;
        END IF;
        IF it.before ? 'attrs' THEN
          FOR k, v IN SELECT * FROM jsonb_each(it.before -> 'attrs') LOOP
            UPDATE core.feature_class SET attrs = CASE WHEN v = 'null' THEN attrs - k ELSE jsonb_set(attrs, ARRAY[k], v) END
            WHERE feature_id = it.feature_id AND is_primary;
          END LOOP;
        END IF;
        IF it.before ? 'geom' THEN
          UPDATE core.geom SET geom = ST_GeomFromEWKB(decode(it.before -> 'geom' ->> 'wkb', 'hex')) WHERE id = (it.before -> 'geom' ->> 'id')::bigint;
        END IF;
        SET CONSTRAINTS core.t95_integrity IMMEDIATE;
        SET CONSTRAINTS core.t95_integrity DEFERRED;
        nr := nr + 1;
      EXCEPTION WHEN OTHERS THEN
        why := edit.import_err(SQLERRM);
      END;
    ELSIF EXISTS (SELECT 1 FROM core.feature_geom fg WHERE fg.geom_id = ANY (gids) AND fg.feature_id <> it.feature_id) THEN
      why := '形狀和別的圖徵共用';
    ELSIF EXISTS (SELECT 1 FROM core.feature_relation r WHERE r.from_feature = it.feature_id OR r.to_feature = it.feature_id) THEN
      why := '和別的圖徵有關係（坐落於、Group 等）';
    ELSIF EXISTS (SELECT 1 FROM core.merge_record m WHERE m.keep_id = it.feature_id OR m.drop_id = it.feature_id) THEN
      why := '合併過';
    ELSIF EXISTS (SELECT 1 FROM core.external_id e WHERE e.feature_id = it.feature_id AND e.source_code <> b.source_code) THEN
      why := '有別的來源的外部識別碼';
    ELSE
      BEGIN
        DELETE FROM core.feature WHERE id = it.feature_id;
        DELETE FROM core.geom x WHERE x.id = ANY (gids) AND NOT EXISTS (SELECT 1 FROM core.feature_geom fg WHERE fg.geom_id = x.id);
        SET CONSTRAINTS core.t95_integrity IMMEDIATE;
        SET CONSTRAINTS core.t95_integrity DEFERRED;
        nd := nd + 1;
      EXCEPTION WHEN OTHERS THEN
        why := edit.import_err(SQLERRM);
      END;
    END IF;
    IF why IS NULL THEN
      UPDATE core.import_item SET status = 'undone', error = NULL WHERE batch_id = b.id AND row_no = it.row_no;
    ELSE
      UPDATE core.import_item SET status = 'kept', error = why WHERE batch_id = b.id AND row_no = it.row_no;
      kept := kept || jsonb_build_array(jsonb_build_object('row', it.row_no, 'id', it.feature_id, 'error', why));
    END IF;
  END LOOP;
  PERFORM edit.import_src(NULL);
  -- 這一批還開著的差異不用再處理
  UPDATE core.import_conflict SET status = 'obsolete', resolved_at = now(), resolved_by = core.current_actor()
  WHERE incoming_src = b.source_code AND status = 'open';
  UPDATE core.import_batch
  SET status = CASE WHEN jsonb_array_length(kept) = 0 THEN 'undone' ELSE 'partly_undone' END,
      undone_at = now(), undone_by = current_setting('fgis.user', true), finished_at = COALESCE(finished_at, now())
  WHERE id = b.id;
  RETURN edit.import_batch_json(b.id) || jsonb_build_object('deleted', nd, 'restored', nr, 'kept', kept);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['edit.import_missing(text, jsonb)', 'edit.import_conflicts(bigint)', 'edit.import_resolve(bigint, bigint[], boolean)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO fgis_app', f);
  END LOOP;
END $$;
