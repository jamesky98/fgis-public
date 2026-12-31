-- 0135 向量檔整批匯入成系統圖徵：第一期（決策紀錄第 48 條第 4、5 節；開發期程第 22 項）
-- 1. core.import_batch（每次匯入一批）、core.import_item（批次裡每一列的結果、匯入後的版本號）；資料來源 core.data_source 一批一列（import:<編號>）。
-- 2. 每一列照舊經由 edit.feature 新增（分類、允許的形狀、狀態、機敏、村里、圖磚的規則都在既有的觸發器，不另寫一份），
--    分類屬性經 edit.patch_class_attrs，外部識別碼寫 core.external_id。每一列各自一個子交易：錯的那列記原因，其他列照寫。
-- 3. 來源記 import:<編號>，不是 manual，第二期才分得出哪些是人工改過的。edit.trg_feature 照舊把 fgis.source 固定成 manual
--    （呼叫端自己設 fgis.source 假冒來源也記人工，決策第 11 條、冒煙測試第 92 項）；匯入函式改在 core.import_active
--    登記「這個交易的來源」（只有擁有者能寫），core.current_src() 先看它。
-- 4. 試算 edit.import_check：同一支寫入程式跑完再丟掉（子交易退回），被擋的原因和真的匯入一樣；另外找疑似重複（只提示）。
-- 5. 撤銷 edit.import_undo：整批真的刪除（「不刪資料」的例外，只用在匯入批次；使用者 2026-12-04）。
--    匯入後改過（版本號、最後修改時間、形狀）、形狀被別的圖徵共用、有關係、合併過、有別的來源的外部識別碼的不刪，列出來。
--    匯入者本人或有 gis 權限的人可以撤銷。
-- 冒煙測試第 347～352 項；改壞開關 import_src_manual、import_row_no_savepoint、import_check_writes、import_undo_changed_ok、
-- import_undo_anyone、import_role_any、import_dup_off、import_srid_any。

SET LOCAL fgis.source = 'seed:0135';
SET LOCAL fgis.reason = '0135 向量檔整批匯入';

-- ============================================================
-- 1. 表
-- ============================================================
CREATE TABLE core.import_batch (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  created_by  text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  file_name   text NOT NULL CHECK (length(file_name) BETWEEN 1 AND 300),
  layer_name  text NOT NULL DEFAULT '' CHECK (length(layer_name) <= 300),
  sha256      text CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  srid        integer NOT NULL CHECK (srid = 4326 OR core.plane_crs_ok(srid)),
  scheme      text CHECK (scheme IS NULL OR length(scheme) BETWEEN 1 AND 60),   -- 外部識別碼的種類（沒有外部識別碼＝NULL）
  mapping     jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(mapping) = 'object'),   -- 對應設定（前端存的原樣，下次套用）
  n_rows      integer NOT NULL CHECK (n_rows BETWEEN 1 AND 50000),
  status      text NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'done', 'undone', 'partly_undone')),
  finished_at timestamptz,
  undone_at   timestamptz,
  undone_by   text,
  source_code text NOT NULL UNIQUE REFERENCES core.data_source (code)
);
CREATE INDEX import_batch_by_idx ON core.import_batch (created_by, created_at DESC);
COMMENT ON TABLE core.import_batch IS '向量檔整批匯入的批次（0135；決策紀錄第 48 條）';

CREATE TABLE core.import_item (
  batch_id   bigint NOT NULL REFERENCES core.import_batch (id),
  row_no     integer NOT NULL CHECK (row_no >= 0),
  status     text NOT NULL CHECK (status IN ('ok', 'failed', 'undone', 'kept')),
  feature_id bigint,                -- 不設外鍵：撤銷後圖徵就不在了，這裡留著編號
  error      text,
  f_version  integer,               -- 匯入後的版本號、最後修改時間、形狀 [[幾何編號, 版本號], …]：撤銷時比對有沒有人改過
  f_updated  timestamptz,
  geoms      jsonb,
  PRIMARY KEY (batch_id, row_no),
  CHECK ((status = 'failed') = (feature_id IS NULL))
);
CREATE INDEX import_item_feature_idx ON core.import_item (feature_id) WHERE feature_id IS NOT NULL;
COMMENT ON TABLE core.import_item IS '匯入批次裡每一列的結果（0135）';

-- 只經由下面的函式（SECURITY DEFINER）讀寫
REVOKE ALL ON core.import_batch, core.import_item FROM PUBLIC;

-- ============================================================
-- 2. 來源：匯入函式登記這個交易的來源（呼叫端偽造不了；fgis.source 會被 edit.trg_feature 蓋成 manual）
-- ============================================================
CREATE TABLE core.import_active (
  xid    xid8 PRIMARY KEY,
  source text NOT NULL
);
REVOKE ALL ON core.import_active FROM PUBLIC;
COMMENT ON TABLE core.import_active IS '正在匯入的交易與它的來源（0135；匯入函式結束前刪掉）';

CREATE OR REPLACE FUNCTION core.current_src() RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT COALESCE((SELECT source FROM core.import_active WHERE xid = pg_current_xact_id()),   -- 改壞開關 import_src_manual
                  NULLIF(current_setting('fgis.source', true), ''), 'manual')
$$;

CREATE FUNCTION edit.import_src(p_src text) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  DELETE FROM core.import_active WHERE xid = pg_current_xact_id();
  INSERT INTO core.import_active (xid, source) SELECT pg_current_xact_id(), p_src WHERE p_src IS NOT NULL;
$$;
REVOKE ALL ON FUNCTION edit.import_src(text) FROM PUBLIC;

-- ============================================================
-- 3. 共用：幾何換成經緯度、依形狀選角色、找疑似重複
-- ============================================================
-- 檔案的平面坐標 → 經緯度：超過 500 m 的邊先加點再轉（同 tools/data/store4326.py、決策紀錄第 1 條）；只有一個點的 MultiPoint 拆開
CREATE FUNCTION edit.import_geom(p_geojson jsonb, p_srid integer) RETURNS geometry
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE g geometry;
BEGIN
  IF p_geojson IS NULL OR jsonb_typeof(p_geojson) <> 'object' THEN
    RAISE EXCEPTION '這一筆沒有形狀';
  END IF;
  IF NOT (p_srid = 4326 OR core.plane_crs_ok(p_srid)) THEN   -- 改壞開關 import_srid_any
    RAISE EXCEPTION '不能用的坐標系統：EPSG:%', p_srid;
  END IF;
  g := ST_Force2D(ST_SetSRID(ST_GeomFromGeoJSON(p_geojson::text), p_srid));
  IF ST_IsEmpty(g) THEN
    RAISE EXCEPTION '這一筆沒有形狀';
  END IF;
  IF GeometryType(g) = 'MULTIPOINT' AND ST_NumGeometries(g) = 1 THEN
    g := ST_GeometryN(g, 1);
  END IF;
  IF GeometryType(g) NOT IN ('POINT', 'LINESTRING', 'MULTILINESTRING', 'POLYGON', 'MULTIPOLYGON') THEN
    RAISE EXCEPTION '不能匯入的形狀：%（點、線、面才可以；多個點要拆成各自一筆）', GeometryType(g);
  END IF;
  IF p_srid <> 4326 THEN
    g := ST_Transform(ST_Segmentize(g, 500), 4326);
  END IF;
  RETURN g;
END $$;
REVOKE ALL ON FUNCTION edit.import_geom(jsonb, integer) FROM PUBLIC;

-- 形狀 → 分類允許的角色：點＝主點、線＝中心線、面依序找範圍（建物面）、面（道路面、水域）、區塊範圍
CREATE FUNCTION edit.import_role(p_type text, g geometry) RETURNS text
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  ok   text[] := COALESCE(core.type_allowed_roles(p_type), '{}');
  cand text[] := CASE GeometryType(g) WHEN 'POINT' THEN '{anchor}'
                                      WHEN 'LINESTRING' THEN '{centerline}' WHEN 'MULTILINESTRING' THEN '{centerline}'
                                      ELSE '{footprint,surface,site}' END;
  r    text;
BEGIN
  FOREACH r IN ARRAY cand LOOP
    IF r = ANY (ok) THEN RETURN r; END IF;   -- 改壞開關 import_role_any（直接回 cand[1]）
  END LOOP;
  RAISE EXCEPTION '「%」不能有%', COALESCE((SELECT name_zh FROM core.feature_type WHERE code = p_type), p_type),
    CASE GeometryType(g) WHEN 'POINT' THEN '點' WHEN 'LINESTRING' THEN '線' WHEN 'MULTILINESTRING' THEN '線' ELSE '面' END;
END $$;
REVOKE ALL ON FUNCTION edit.import_role(text, geometry) FROM PUBLIC;

-- 疑似重複（只提示、不擋）：同一個主要分類、還顯示中的圖徵，點與線 2 m 內，面重疊超過較小那塊的一半；或同一種外部識別碼已經有
CREATE FUNCTION edit.import_dups(p_main text, g geometry, p_scheme text, p_ext text) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name, 'why', d.why) ORDER BY d.id), '[]')
  FROM ((
    SELECT DISTINCT ON (f.id) f.id, f.name, 'shape'::text AS why
    FROM core.geom x
    JOIN core.feature_geom fg ON fg.geom_id = x.id
    JOIN core.feature f ON f.id = fg.feature_id
    JOIN core.feature_class c ON c.feature_id = f.id AND c.is_primary
    WHERE x.geom && core.expand_m(g, 2)
      AND split_part(c.type_code, '.', 1) = p_main
      AND edit.is_visible(f.status)
      AND NOT edit.hidden(f.id)
      AND CASE WHEN ST_Dimension(g) < 2 THEN ST_Dimension(x.geom) = ST_Dimension(g) AND core.dwithin_m(g, x.geom, 2)
                    AND (ST_Dimension(g) = 0 OR core.hausdorff_m(g, x.geom) < 2)
               ELSE ST_Dimension(x.geom) = 2 AND ST_Intersects(g, x.geom)
                    AND core.area_m(ST_Intersection(g, x.geom)) >= 0.5 * LEAST(core.area_m(g), core.area_m(x.geom)) END
    ORDER BY f.id
    ) UNION (
    SELECT f.id, f.name, 'ext'
    FROM core.external_id e JOIN core.feature f ON f.id = e.feature_id
    WHERE p_scheme IS NOT NULL AND NULLIF(p_ext, '') IS NOT NULL AND e.scheme = p_scheme AND e.external_id = p_ext
      AND NOT edit.hidden(f.id)
    ) LIMIT 5
  ) d   -- 改壞開關 import_dup_off（WHERE false）
$$;
REVOKE ALL ON FUNCTION edit.import_dups(text, geometry, text, text) FROM PUBLIC;

-- 寫入一列（呼叫的人負責子交易）。r：{name, name_en, type, exist_from, exist_from_prec, status, attrs:{欄位編號: 值}, ext, g}
-- 回傳 {id, f_version, f_updated, geoms}
CREATE FUNCTION edit.import_one(p_src text, p_srid integer, p_scheme text, r jsonb) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  tc  text := NULLIF(btrim(r ->> 'type'), '');
  g   geometry;
  fid bigint;
  ext text := NULLIF(btrim(r ->> 'ext'), '');
  out jsonb;
BEGIN
  IF tc IS NULL THEN
    RAISE EXCEPTION '請選擇主分類';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.feature_type WHERE code = tc) THEN
    RAISE EXCEPTION '沒有這個分類：%', tc;
  END IF;
  g := edit.import_geom(r -> 'g', p_srid);
  INSERT INTO edit.feature (name, name_en, type_code, status, exist_from, exist_from_prec, new_role, new_geom)
  VALUES (r ->> 'name', r ->> 'name_en', tc, NULLIF(r ->> 'status', ''),
          NULLIF(r ->> 'exist_from', '')::date, NULLIF(r ->> 'exist_from_prec', ''),
          edit.import_role(tc, g), g)
  RETURNING id INTO fid;
  IF jsonb_typeof(r -> 'attrs') = 'object' AND r -> 'attrs' <> '{}' THEN
    PERFORM edit.patch_class_attrs(fid, tc, r -> 'attrs', NULL);
  END IF;
  IF ext IS NOT NULL THEN
    IF p_scheme IS NULL THEN
      RAISE EXCEPTION '有外部識別碼時要指定種類';
    END IF;
    IF length(ext) > 200 THEN
      RAISE EXCEPTION '外部識別碼太長（最多 200 字）';
    END IF;
    BEGIN
      INSERT INTO core.external_id (scheme, external_id, source_code, feature_id) VALUES (p_scheme, ext, p_src, fid);
    EXCEPTION WHEN unique_violation THEN
      RAISE EXCEPTION '外部識別碼「%」在這個檔裡重複', ext;
    END;
  END IF;
  -- 形狀記資料來源（這一批）
  UPDATE core.geom SET source_code = p_src WHERE id IN (SELECT geom_id FROM core.feature_geom WHERE feature_id = fid);
  -- 延後檢查的完整性現在做，錯了算在這一列（同 0054 的做法）
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT jsonb_build_object('id', f.id, 'f_version', f.version, 'f_updated', f.updated_at,
           'geoms', (SELECT COALESCE(jsonb_agg(jsonb_build_array(x.id, x.version) ORDER BY x.id), '[]')
                     FROM core.feature_geom fg JOIN core.geom x ON x.id = fg.geom_id WHERE fg.feature_id = f.id))
  INTO out FROM core.feature f WHERE f.id = fid;
  RETURN out;
END $$;
REVOKE ALL ON FUNCTION edit.import_one(text, integer, text, jsonb) FROM PUBLIC;

-- 錯誤訊息（給使用者看的那一行）
CREATE FUNCTION edit.import_err(p_msg text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT left(p_msg, 500) $$;
REVOKE ALL ON FUNCTION edit.import_err(text) FROM PUBLIC;

-- ============================================================
-- 4. 對外的函式（後端以 fgis_app 呼叫；操作者由 core.set_actor 設定）
-- ============================================================

-- 試算：p_rows＝[{row, …同 import_one}]，不寫入。回 [{row, ok, error?, role?, dups}]
CREATE FUNCTION edit.import_check(p_srid integer, p_scheme text, p_rows jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  r    jsonb;
  res  jsonb := '[]';
  msg  text;
  g    geometry;
  tc   text;
  dups jsonb;
  src  text := 'import:check';
BEGIN
  PERFORM edit.require_actor();
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) > 1000 THEN
    RAISE EXCEPTION '一次最多試算 1000 筆' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM edit.import_src(src);
  -- 外部識別碼的來源要先存在（子交易退回時一起拿掉）
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    msg := NULL;
    dups := '[]';
    BEGIN
      INSERT INTO core.data_source (code, title) VALUES (src, '試算') ON CONFLICT DO NOTHING;
      PERFORM edit.import_one(src, p_srid, NULLIF(btrim(p_scheme), ''), r);
      RAISE EXCEPTION USING ERRCODE = 'P0135', MESSAGE = 'ok';   -- 改壞開關 import_check_writes（拿掉這行）
    EXCEPTION
      WHEN SQLSTATE 'P0135' THEN NULL;
      WHEN OTHERS THEN msg := edit.import_err(SQLERRM);
    END;
    BEGIN
      g := edit.import_geom(r -> 'g', p_srid);
      tc := NULLIF(btrim(r ->> 'type'), '');
      dups := edit.import_dups(split_part(COALESCE(tc, ''), '.', 1), g, NULLIF(btrim(p_scheme), ''), NULLIF(btrim(r ->> 'ext'), ''));
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    res := res || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('row', r -> 'row', 'ok', msg IS NULL, 'error', msg))
                                    || jsonb_build_object('dups', dups));
  END LOOP;
  PERFORM edit.import_src(NULL);
  RETURN res;
END $$;

-- 開始一批：回批次編號
CREATE FUNCTION edit.import_begin(p_file text, p_layer text, p_sha256 text, p_srid integer, p_scheme text, p_mapping jsonb, p_n integer)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  bid bigint;
  who text := current_setting('fgis.user', true);
BEGIN
  PERFORM edit.require_actor();
  bid := nextval(pg_get_serial_sequence('core.import_batch', 'id'));
  INSERT INTO core.data_source (code, title, acquired_at, sha256, note)
  VALUES ('import:' || bid, left(btrim(p_file) || CASE WHEN COALESCE(btrim(p_layer), '') <> '' THEN ' › ' || btrim(p_layer) ELSE '' END, 300),
          now(), NULLIF(p_sha256, ''), '編輯頁匯入（' || who || '）');
  INSERT INTO core.import_batch (id, created_by, file_name, layer_name, sha256, srid, scheme, mapping, n_rows, source_code)
  OVERRIDING SYSTEM VALUE
  VALUES (bid, who, btrim(p_file), COALESCE(btrim(p_layer), ''), NULLIF(p_sha256, ''), p_srid, NULLIF(btrim(p_scheme), ''),
          COALESCE(p_mapping, '{}'), p_n, 'import:' || bid);
  RETURN bid;
END $$;

-- 寫入一段：p_rows 同試算。每一列各自一個子交易；已經寫過的列號略過（中斷後接著送）。回 [{row, ok, id?, error?}]
CREATE FUNCTION edit.import_rows(p_batch bigint, p_rows jsonb) RETURNS jsonb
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
      o := edit.import_one(b.source_code, b.srid, b.scheme, r);
    EXCEPTION WHEN OTHERS THEN
      msg := edit.import_err(SQLERRM);
    END;
    IF msg IS NULL THEN
      INSERT INTO core.import_item (batch_id, row_no, status, feature_id, f_version, f_updated, geoms)
      VALUES (b.id, rn, 'ok', (o ->> 'id')::bigint, (o ->> 'f_version')::integer, (o ->> 'f_updated')::timestamptz, o -> 'geoms');
      res := res || jsonb_build_array(jsonb_build_object('row', rn, 'ok', true, 'id', (o ->> 'id')::bigint));
    ELSE
      INSERT INTO core.import_item (batch_id, row_no, status, error) VALUES (b.id, rn, 'failed', msg);
      res := res || jsonb_build_array(jsonb_build_object('row', rn, 'ok', false, 'error', msg));
    END IF;
  END LOOP;
  PERFORM edit.import_src(NULL);
  RETURN res;
END $$;

-- 結束一批（之後不能再寫入；沒送到的列不算）
CREATE FUNCTION edit.import_finish(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM edit.require_actor();
  UPDATE core.import_batch SET status = 'done', finished_at = now()
  WHERE id = p_batch AND created_by = current_setting('fgis.user', true) AND status = 'running';
  IF NOT FOUND AND NOT EXISTS (SELECT 1 FROM core.import_batch WHERE id = p_batch AND created_by = current_setting('fgis.user', true)) THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN edit.import_batch_json(p_batch);
END $$;

-- 一批的摘要
CREATE FUNCTION edit.import_batch_json(p_batch bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object('id', b.id, 'createdBy', b.created_by, 'createdAt', b.created_at, 'fileName', b.file_name,
           'layerName', b.layer_name, 'srid', b.srid, 'scheme', b.scheme, 'mapping', b.mapping, 'nRows', b.n_rows, 'status', b.status,
           'finishedAt', b.finished_at, 'undoneAt', b.undone_at, 'undoneBy', b.undone_by,
           'nOk', count(*) FILTER (WHERE i.status = 'ok'), 'nFailed', count(*) FILTER (WHERE i.status = 'failed'),
           'nUndone', count(*) FILTER (WHERE i.status = 'undone'), 'nKept', count(*) FILTER (WHERE i.status = 'kept'))
  FROM core.import_batch b LEFT JOIN core.import_item i ON i.batch_id = b.id
  WHERE b.id = p_batch
  GROUP BY b.id
$$;

-- 能看哪些批次：自己的；有 gis 權限的看全部
CREATE FUNCTION edit.import_can_manage(p_batch bigint) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM core.import_batch b WHERE b.id = p_batch
                 AND (b.created_by = current_setting('fgis.user', true)
                      OR 'gis' = ANY (auth.actor_permissions(current_setting('fgis.user', true)))))   -- 改壞開關 import_undo_anyone（OR true）
$$;

CREATE FUNCTION edit.import_batches(p_limit integer DEFAULT 50) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM edit.require_actor();
  RETURN COALESCE((SELECT jsonb_agg(edit.import_batch_json(b.id) ORDER BY b.id DESC)
                   FROM (SELECT id FROM core.import_batch x WHERE edit.import_can_manage(x.id)
                         ORDER BY id DESC LIMIT LEAST(GREATEST(p_limit, 1), 200)) b), '[]');
END $$;

-- 一批裡沒寫進去、撤銷時留下的列（看原因）
CREATE FUNCTION edit.import_problems(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM edit.require_actor();
  IF NOT edit.import_can_manage(p_batch) THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('row', row_no, 'status', status, 'id', feature_id, 'error', error)) ORDER BY row_no)
                   FROM (SELECT * FROM core.import_item WHERE batch_id = p_batch AND status IN ('failed', 'kept') ORDER BY row_no LIMIT 2000) i), '[]');
END $$;

-- 撤銷：沒人動過的整筆刪掉；其他的留下並記原因。回批次摘要＋{deleted, kept:[{row, id, error}]}
CREATE FUNCTION edit.import_undo(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  b    core.import_batch;
  it   core.import_item;
  why  text;
  gids bigint[];
  nd   integer := 0;
  kept jsonb := '[]';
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
    ELSIF EXISTS (SELECT 1 FROM core.feature_geom fg WHERE fg.geom_id = ANY (gids) AND fg.feature_id <> it.feature_id) THEN
      why := '形狀和別的圖徵共用';
    ELSIF EXISTS (SELECT 1 FROM core.feature_relation r WHERE r.from_feature = it.feature_id OR r.to_feature = it.feature_id) THEN
      why := '和別的圖徵有關係（坐落於、Group 等）';
    ELSIF EXISTS (SELECT 1 FROM core.merge_record m WHERE m.keep_id = it.feature_id OR m.drop_id = it.feature_id) THEN
      why := '合併過';
    ELSIF EXISTS (SELECT 1 FROM core.external_id e WHERE e.feature_id = it.feature_id AND e.source_code <> b.source_code) THEN
      why := '有別的來源的外部識別碼';
    END IF;
    IF why IS NULL AND EXISTS (SELECT 1 FROM core.feature WHERE id = it.feature_id) THEN
      BEGIN
        DELETE FROM core.feature WHERE id = it.feature_id;
        DELETE FROM core.geom x WHERE x.id = ANY (gids) AND NOT EXISTS (SELECT 1 FROM core.feature_geom fg WHERE fg.geom_id = x.id);
        SET CONSTRAINTS core.t95_integrity IMMEDIATE;
        SET CONSTRAINTS core.t95_integrity DEFERRED;
      EXCEPTION WHEN OTHERS THEN
        why := edit.import_err(SQLERRM);
      END;
    END IF;
    IF why IS NULL THEN
      UPDATE core.import_item SET status = 'undone', error = NULL WHERE batch_id = b.id AND row_no = it.row_no;
      nd := nd + 1;
    ELSE
      UPDATE core.import_item SET status = 'kept', error = why WHERE batch_id = b.id AND row_no = it.row_no;
      kept := kept || jsonb_build_array(jsonb_build_object('row', it.row_no, 'id', it.feature_id, 'error', why));
    END IF;
  END LOOP;
  UPDATE core.import_batch
  SET status = CASE WHEN jsonb_array_length(kept) = 0 THEN 'undone' ELSE 'partly_undone' END,
      undone_at = now(), undone_by = current_setting('fgis.user', true), finished_at = COALESCE(finished_at, now())
  WHERE id = b.id;
  RETURN edit.import_batch_json(b.id) || jsonb_build_object('deleted', nd, 'kept', kept);
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'edit.import_check(integer, text, jsonb)', 'edit.import_begin(text, text, text, integer, text, jsonb, integer)',
    'edit.import_rows(bigint, jsonb)', 'edit.import_finish(bigint)', 'edit.import_batches(integer)',
    'edit.import_problems(bigint)', 'edit.import_undo(bigint)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO fgis_app', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['edit.import_batch_json(bigint)', 'edit.import_can_manage(bigint)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
  END LOOP;
END $$;
