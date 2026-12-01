-- 0004 觸發器與函式（資料表設計 2.6、2.8、第 3 節；決策紀錄第 4、5、6、9、11 條）
--
-- 工作階段設定（SET LOCAL 或 set_config(..., true)）：
--   fgis.user        操作者（GeoServer 以 Session startup SQL 傳入；未設定時用 current_user）
--   fgis.source      資料來源，格式「來源系列:版本」如 osm:2026-10-08；未設定＝manual（人工）
--   fgis.reason      異動原因或匯入批次代號
--   fgis.change_log  full（預設，記錄完整前後內容）｜keys（只記主鍵；僅限首次大量匯入使用）
--   fgis.defer_village  on＝暫不逐筆計算村里代碼（大量匯入後呼叫 core.refresh_village_codes()）
--   fgis.village_refresh 系統內部使用：只有村里代碼重算函式會設定，其餘修改 village_code 一律拒絕
--
-- 權限：pub 的 view 以擁有者權限讀表，但 view 中呼叫的函式以「查詢者」身分執行。
-- 會被 pub view 呼叫的函式（feature_rep_point）必須 SECURITY DEFINER，否則 martin_ro、geoserver_rw
-- 查詢時會 permission denied for schema core；用 fgis_owner（superuser）測試看不出來。

-- ============================================================
-- 共用小函式
-- ============================================================

CREATE OR REPLACE FUNCTION core.current_actor() RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(NULLIF(current_setting('fgis.user', true), ''), current_user::text)
$$;

CREATE OR REPLACE FUNCTION core.current_src() RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(NULLIF(current_setting('fgis.source', true), ''), 'manual')
$$;

-- 「osm:2026-10-08」→「osm」；同一系列的新版可以更新舊版設定的值
CREATE OR REPLACE FUNCTION core.src_family(p_src text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT split_part(p_src, ':', 1)
$$;

-- 同一欄位、同一來源系列的待處理衝突只留一筆（決策第 11 條：衝突不重複堆積）
CREATE UNIQUE INDEX IF NOT EXISTS import_conflict_open_feature_uq
  ON core.import_conflict (feature_id, path, (core.src_family(incoming_src)))
  WHERE status = 'open' AND feature_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS import_conflict_open_geom_uq
  ON core.import_conflict (geom_id, path, (core.src_family(incoming_src)))
  WHERE status = 'open' AND geom_id IS NOT NULL;

-- 比較兩列是否「實質」相同：忽略系統維護欄位與衍生欄位
CREATE OR REPLACE FUNCTION core.row_payload(p_row jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT p_row - 'updated_at' - 'updated_by' - 'version' - 'village_code' - 'provenance' - 'src'
$$;

-- ============================================================
-- 紀錄時間、操作者、版本號（feature、geom）
-- ============================================================

CREATE OR REPLACE FUNCTION core.trg_touch() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  -- village_code 由系統依幾何計算（決策第 5 條）：只有重算函式（設 fgis.village_refresh=on）能改
  IF TG_TABLE_NAME = 'feature' AND COALESCE(current_setting('fgis.village_refresh', true), '') <> 'on' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.village_code := NULL;
    ELSIF NEW.village_code IS DISTINCT FROM OLD.village_code THEN
      RAISE EXCEPTION 'village_code 由系統依幾何計算，不可手動修改（圖徵 %）', NEW.id;
    END IF;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.created_at := now();
    NEW.created_by := core.current_actor();
    NEW.updated_at := NEW.created_at;
    NEW.updated_by := NEW.created_by;
    NEW.version    := 1;
  ELSE
    NEW.created_at := OLD.created_at;   -- 建立資訊不可改
    NEW.created_by := OLD.created_by;
    IF core.row_payload(to_jsonb(NEW)) IS DISTINCT FROM core.row_payload(to_jsonb(OLD)) THEN
      NEW.updated_at := now();
      NEW.updated_by := core.current_actor();
      NEW.version    := OLD.version + 1;
    ELSE
      -- 只有衍生欄位（如 village_code）變動：不算使用者修改，不動版本號，避免編輯者被誤判並發衝突
      NEW.updated_at := OLD.updated_at;
      NEW.updated_by := OLD.updated_by;
      NEW.version    := OLD.version;
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE OR REPLACE FUNCTION core.trg_touch_style() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW IS NOT DISTINCT FROM OLD THEN
    RETURN NEW;
  END IF;
  NEW.updated_at := now();
  NEW.updated_by := core.current_actor();
  NEW.version    := CASE WHEN TG_OP = 'INSERT' THEN 1 ELSE OLD.version + 1 END;
  RETURN NEW;
END
$$;

-- ============================================================
-- 欄位來源（決策第 11 條）
-- ============================================================

-- feature、geom：TG_ARGV 列出要追蹤的欄位；名為 attrs 的欄位逐鍵追蹤（鍵名 attrs.<鍵>）
-- 只對「真的改變」的欄位蓋上 {src, at, by}；用戶端送來的 provenance 一律忽略
CREATE OR REPLACE FUNCTION core.trg_provenance() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  stamp jsonb := jsonb_build_object('src', core.current_src(), 'at', now(), 'by', core.current_actor());
  n     jsonb := to_jsonb(NEW);
  o     jsonb := CASE WHEN TG_OP = 'UPDATE' THEN to_jsonb(OLD) ELSE '{}'::jsonb END;
  prov  jsonb := COALESCE(o -> 'provenance', '{}'::jsonb);
  col   text;
  k     text;
BEGIN
  FOREACH col IN ARRAY TG_ARGV LOOP
    IF col = 'attrs' THEN
      FOR k IN
        SELECT jsonb_object_keys(COALESCE(n -> 'attrs', '{}'))
        UNION
        SELECT jsonb_object_keys(COALESCE(o -> 'attrs', '{}'))
      LOOP
        IF (n -> 'attrs' -> k) IS DISTINCT FROM (o -> 'attrs' -> k) THEN
          prov := prov || jsonb_build_object('attrs.' || k, stamp);
        END IF;
      END LOOP;
    ELSIF (n -> col) IS DISTINCT FROM (o -> col)
          AND NOT (TG_OP = 'INSERT' AND (n -> col) = 'null'::jsonb) THEN
      prov := prov || jsonb_build_object(col, stamp);
    END IF;
  END LOOP;
  NEW.provenance := prov;
  RETURN NEW;
END
$$;

-- 一列即一筆事實的表：src 記這一列由誰建立或最後修改
CREATE OR REPLACE FUNCTION core.trg_src() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'INSERT' OR core.row_payload(to_jsonb(NEW)) IS DISTINCT FROM core.row_payload(to_jsonb(OLD)) THEN
    NEW.src := core.current_src();
  ELSE
    NEW.src := OLD.src;
  END IF;
  RETURN NEW;
END
$$;

-- ============================================================
-- 異動紀錄（決策第 4 條）：TG_ARGV 為主鍵欄位
-- ============================================================

CREATE OR REPLACE FUNCTION core.trg_change_log() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  mode text  := COALESCE(NULLIF(current_setting('fgis.change_log', true), ''), 'full');
  o    jsonb := CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END;
  n    jsonb := CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END;
  r    jsonb := COALESCE(n, o);
  key  jsonb := '{}';
  c    text;
BEGIN
  IF mode NOT IN ('full', 'keys') THEN
    RAISE EXCEPTION 'fgis.change_log 只能是 full 或 keys（收到 %）；異動紀錄不可關閉', mode;
  END IF;
  IF mode = 'keys' AND NOT (SELECT rolsuper FROM pg_roles WHERE rolname = current_user) THEN
    RAISE EXCEPTION 'fgis.change_log=keys 只限資料庫擁有者在首次大量匯入時使用';
  END IF;
  -- 只有系統欄位或衍生欄位變動時不記
  IF TG_OP = 'UPDATE' AND core.row_payload(o) IS NOT DISTINCT FROM core.row_payload(n) THEN
    RETURN NULL;
  END IF;
  FOREACH c IN ARRAY TG_ARGV LOOP
    key := key || jsonb_build_object(c, r -> c);
  END LOOP;
  INSERT INTO core.change_log (table_name, row_key, op, old_row, new_row, changed_by, source, reason)
  VALUES (TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, key, left(TG_OP, 1),
          CASE WHEN mode = 'full' THEN o END,
          CASE WHEN mode = 'full' THEN n END,
          core.current_actor(), core.current_src(), NULLIF(current_setting('fgis.reason', true), ''));
  RETURN NULL;
END
$$;

-- ============================================================
-- 分類與幾何角色
-- ============================================================

-- 分類允許的幾何角色：自己沒設定（空陣列）就沿用最近的上層
CREATE OR REPLACE FUNCTION core.type_allowed_roles(p_code text) RETURNS text[]
LANGUAGE sql STABLE AS $$
  WITH RECURSIVE up AS (
    SELECT code, parent_code, allowed_geom, 0 AS depth FROM core.feature_type WHERE code = p_code
    UNION ALL
    SELECT t.code, t.parent_code, t.allowed_geom, up.depth + 1
    FROM core.feature_type t JOIN up ON t.code = up.parent_code
  )
  SELECT allowed_geom FROM up WHERE cardinality(allowed_geom) > 0 ORDER BY depth LIMIT 1
$$;

-- 角色與幾何型別相符（立即檢查）
CREATE OR REPLACE FUNCTION core.trg_geom_role_check() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  t text;
BEGIN
  SELECT ST_GeometryType(g.geom) INTO t FROM core.geom g WHERE g.id = NEW.geom_id;
  IF NOT EXISTS (SELECT 1 FROM ref.geom_role r WHERE r.code = NEW.role AND t = ANY (r.allowed_types)) THEN
    RAISE EXCEPTION '幾何 % 的型別 % 不能當作角色 %', NEW.geom_id, t, NEW.role;
  END IF;
  RETURN NEW;
END
$$;

-- 幾何形狀被改成別的型別時，重新檢查所有連結它的角色
CREATE OR REPLACE FUNCTION core.trg_geom_type_recheck() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  bad text;
BEGIN
  IF ST_GeometryType(NEW.geom) = ST_GeometryType(OLD.geom) THEN
    RETURN NULL;
  END IF;
  SELECT fg.role INTO bad
  FROM core.feature_geom fg JOIN ref.geom_role r ON r.code = fg.role
  WHERE fg.geom_id = NEW.id AND NOT (ST_GeometryType(NEW.geom) = ANY (r.allowed_types))
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '幾何 % 改為 % 後，不能再當作角色 %', NEW.id, ST_GeometryType(NEW.geom), bad;
  END IF;
  RETURN NULL;
END
$$;

-- 圖徵完整性（交易結束時檢查）：恰好一個主分類；每個幾何角色至少被一個分類允許
CREATE OR REPLACE FUNCTION core.check_feature_integrity(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  n   integer;
  bad text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature WHERE id = p_id) THEN
    RETURN;
  END IF;
  SELECT count(*) INTO n FROM core.feature_class WHERE feature_id = p_id AND is_primary;
  IF n <> 1 THEN
    RAISE EXCEPTION '圖徵 % 必須恰好有一個主分類（目前 % 個）', p_id, n;
  END IF;
  SELECT fg.role INTO bad
  FROM core.feature_geom fg
  WHERE fg.feature_id = p_id
    AND NOT EXISTS (
      SELECT 1 FROM core.feature_class fc
      WHERE fc.feature_id = p_id AND fg.role = ANY (COALESCE(core.type_allowed_roles(fc.type_code), '{}'))
    )
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的分類不允許幾何角色 %', p_id, bad;
  END IF;
  -- 建物恰好一個範圍面（pub.building 以 id 為主鍵）
  IF EXISTS (SELECT 1 FROM core.feature_class fc
             WHERE fc.feature_id = p_id AND fc.is_primary
               AND (fc.type_code = 'STR.BLD' OR fc.type_code LIKE 'STR.BLD.%')) THEN
    SELECT count(*) INTO n FROM core.feature_geom WHERE feature_id = p_id AND role = 'footprint';
    IF n <> 1 THEN
      RAISE EXCEPTION '建物圖徵 % 必須恰好有一個範圍面（目前 % 個）', p_id, n;
    END IF;
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION core.trg_feature_integrity() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_TABLE_NAME = 'feature' THEN
    PERFORM core.check_feature_integrity(NEW.id);
  ELSE
    IF TG_OP <> 'DELETE' THEN PERFORM core.check_feature_integrity(NEW.feature_id); END IF;
    IF TG_OP <> 'INSERT' THEN PERFORM core.check_feature_integrity(OLD.feature_id); END IF;
  END IF;
  RETURN NULL;
END
$$;

-- ============================================================
-- 代表點與村里代碼（決策第 5、6 條）
-- ============================================================

-- 代表點：主點 > 範圍面的 ST_PointOnSurface > 區塊面的 ST_PointOnSurface（不用 ST_Centroid）
CREATE OR REPLACE FUNCTION core.feature_rep_point(p_id bigint) RETURNS geometry
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT CASE WHEN fg.role IN ('anchor', 'entrance') THEN g.geom ELSE ST_PointOnSurface(g.geom) END
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.feature_id = p_id
  ORDER BY CASE fg.role WHEN 'anchor' THEN 1 WHEN 'footprint' THEN 2 WHEN 'site' THEN 3 ELSE 4 END, fg.geom_id
  LIMIT 1
$$;

CREATE OR REPLACE FUNCTION core.refresh_feature_village(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  pt geometry := core.feature_rep_point(p_id);
  vc char(11);
BEGIN
  IF pt IS NOT NULL THEN
    SELECT v.village_code INTO vc FROM ref.village v WHERE ST_Intersects(v.geom, pt) ORDER BY v.village_code LIMIT 1;
  END IF;
  PERFORM set_config('fgis.village_refresh', 'on', true);
  UPDATE core.feature SET village_code = vc WHERE id = p_id AND village_code IS DISTINCT FROM vc;
  PERFORM set_config('fgis.village_refresh', 'off', true);
END
$$;

CREATE OR REPLACE FUNCTION core.trg_village() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  fid bigint;
BEGIN
  IF current_setting('fgis.defer_village', true) = 'on' THEN
    RETURN NULL;
  END IF;
  IF TG_TABLE_NAME = 'geom' THEN
    FOR fid IN SELECT feature_id FROM core.feature_geom WHERE geom_id = NEW.id LOOP
      PERFORM core.refresh_feature_village(fid);
    END LOOP;
  ELSE
    IF TG_OP <> 'DELETE' THEN PERFORM core.refresh_feature_village(NEW.feature_id); END IF;
    IF TG_OP <> 'INSERT' AND OLD.feature_id IS DISTINCT FROM NEW.feature_id THEN
      PERFORM core.refresh_feature_village(OLD.feature_id);
    END IF;
  END IF;
  RETURN NULL;
END
$$;

-- 全部重算（村里界更新後、或大量匯入時暫停逐筆計算之後）；回傳變動筆數
CREATE OR REPLACE FUNCTION core.refresh_village_codes() RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  n bigint;
BEGIN
  PERFORM set_config('fgis.village_refresh', 'on', true);
  WITH rp AS (
    SELECT f.id, core.feature_rep_point(f.id) AS pt FROM core.feature f
  ), m AS (
    SELECT rp.id,
           (SELECT v.village_code FROM ref.village v WHERE ST_Intersects(v.geom, rp.pt)
            ORDER BY v.village_code LIMIT 1) AS vc
    FROM rp
  )
  UPDATE core.feature f SET village_code = m.vc
  FROM m WHERE f.id = m.id AND f.village_code IS DISTINCT FROM m.vc;
  GET DIAGNOSTICS n = ROW_COUNT;
  PERFORM set_config('fgis.village_refresh', 'off', true);
  RETURN n;   -- 全部重算後建議 VACUUM ANALYZE core.feature（每列產生新版本）
END
$$;

-- ============================================================
-- 匯入（決策第 11 條）：重新匯入不覆蓋人工修正
-- ============================================================

-- 共用匯入規則（決策第 11 條）。p_table：feature 或 geom；p_path：欄位名，或 feature 的 attrs.<鍵>
--   p_value 為 SQL NULL：來源沒有這個值 → 不動，回傳 skipped（CLAUDE.md 第二節：匯回時沒有的欄位不可寫成 null）
--   p_value 為 JSON null：清空
--   比較時「鍵不存在」與 JSON null 視為相同
-- 回傳 skipped｜unchanged｜updated｜conflict
CREATE OR REPLACE FUNCTION core.apply_import_field(p_table text, p_id bigint, p_path text, p_value jsonb) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
  incoming text := core.current_src();
  fam      text := core.src_family(core.current_src());
  allowed  text[];
  r        jsonb;
  cur_val  jsonb;
  cur_src  text;
  attr_key text;
BEGIN
  IF fam IN ('manual', '') THEN
    RAISE EXCEPTION '匯入前要先設定 fgis.source（例如 osm:2026-10-08）；來源系列不可為 manual（收到 %）', incoming;
  END IF;
  allowed := CASE p_table
    WHEN 'feature' THEN ARRAY['name', 'status', 'exist_from', 'exist_from_prec', 'exist_to', 'exist_to_prec', 'display_rank']
    WHEN 'geom'    THEN ARRAY['source_code', 'method_code', 'position_def', 'survey_date', 'survey_prec']
  END;
  IF allowed IS NULL THEN
    RAISE EXCEPTION '不支援的匯入資料表：%', p_table;
  END IF;
  IF p_value IS NULL THEN
    RETURN 'skipped';
  END IF;

  EXECUTE format('SELECT to_jsonb(t) FROM core.%I t WHERE id = $1 FOR UPDATE', p_table) INTO r USING p_id;
  IF r IS NULL THEN
    RAISE EXCEPTION '% % 不存在', p_table, p_id;
  END IF;
  IF p_table = 'feature' AND p_path LIKE 'attrs.%' THEN
    attr_key := substr(p_path, 7);
    cur_val := r -> 'attrs' -> attr_key;
  ELSIF p_path = ANY (allowed) THEN
    cur_val := r -> p_path;
  ELSE
    RAISE EXCEPTION '不支援的匯入欄位：%.%', p_table, p_path;
  END IF;
  cur_val := COALESCE(cur_val, 'null'::jsonb);
  cur_src := r -> 'provenance' -> p_path ->> 'src';

  IF cur_val = p_value THEN
    -- 值已一致：同系列的舊衝突自然消失
    UPDATE core.import_conflict
       SET status = 'obsolete', resolved_at = now(), resolved_by = core.current_actor()
     WHERE status = 'open' AND path = p_path AND core.src_family(incoming_src) = fam
       AND ((p_table = 'feature' AND feature_id = p_id) OR (p_table = 'geom' AND geom_id = p_id));
    RETURN 'unchanged';
  END IF;

  IF cur_src IS NULL OR core.src_family(cur_src) = fam THEN
    IF attr_key IS NOT NULL THEN
      UPDATE core.feature SET attrs = jsonb_set(attrs, ARRAY[attr_key], p_value, true) WHERE id = p_id;
    ELSE
      EXECUTE format(
        'UPDATE core.%1$I SET %2$I = (jsonb_populate_record(NULL::core.%1$I, jsonb_build_object(%3$L, $1))).%2$I WHERE id = $2',
        p_table, p_path, p_path) USING p_value, p_id;
    END IF;
    RETURN 'updated';
  END IF;

  -- 目前的值是人工或其他來源設定的：不覆蓋，進衝突清單
  IF p_table = 'feature' THEN
    INSERT INTO core.import_conflict (feature_id, path, current_value, current_src, incoming_value, incoming_src)
    VALUES (p_id, p_path, cur_val, cur_src, p_value, incoming)
    ON CONFLICT (feature_id, path, (core.src_family(incoming_src))) WHERE status = 'open' AND feature_id IS NOT NULL
    DO UPDATE SET incoming_value = EXCLUDED.incoming_value, incoming_src = EXCLUDED.incoming_src,
                  current_value = EXCLUDED.current_value, current_src = EXCLUDED.current_src, detected_at = now();
  ELSE
    INSERT INTO core.import_conflict (geom_id, path, current_value, current_src, incoming_value, incoming_src)
    VALUES (p_id, p_path, cur_val, cur_src, p_value, incoming)
    ON CONFLICT (geom_id, path, (core.src_family(incoming_src))) WHERE status = 'open' AND geom_id IS NOT NULL
    DO UPDATE SET incoming_value = EXCLUDED.incoming_value, incoming_src = EXCLUDED.incoming_src,
                  current_value = EXCLUDED.current_value, current_src = EXCLUDED.current_src, detected_at = now();
  END IF;
  RETURN 'conflict';
END
$$;

CREATE OR REPLACE FUNCTION core.apply_import_value(p_feature bigint, p_path text, p_value jsonb) RETURNS text
LANGUAGE sql AS $$ SELECT core.apply_import_field('feature', p_feature, p_path, p_value) $$;

CREATE OR REPLACE FUNCTION core.apply_import_geom_attr(p_geom bigint, p_path text, p_value jsonb) RETURNS text
LANGUAGE sql AS $$ SELECT core.apply_import_field('geom', p_geom, p_path, p_value) $$;

-- 幾何形狀的匯入：被人工改過就不覆蓋。比較用 1 mm 容許誤差（CLAUDE.md 第三節：坐標走一趟浮點數會掉尾數）
-- 呼叫前 p_value 須已是 2D、有效、SRID 3826（臺中市建物為 POLYGONZ，要先 ST_Force2D）
CREATE OR REPLACE FUNCTION core.apply_import_geom(p_geom bigint, p_value geometry) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
  incoming text := core.current_src();
  fam      text := core.src_family(core.current_src());
  g        geometry;
  prov     jsonb;
  cur_src  text;
BEGIN
  IF fam IN ('manual', '') THEN
    RAISE EXCEPTION '匯入前要先設定 fgis.source；來源系列不可為 manual（收到 %）', incoming;
  END IF;
  IF p_value IS NULL THEN
    RETURN 'skipped';
  END IF;
  SELECT t.geom, t.provenance INTO g, prov FROM core.geom t WHERE t.id = p_geom FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION '幾何 % 不存在', p_geom;
  END IF;
  IF ST_OrderingEquals(g, p_value)
     OR (ST_GeometryType(g) = ST_GeometryType(p_value) AND ST_HausdorffDistance(g, p_value) < 0.001) THEN
    UPDATE core.import_conflict
       SET status = 'obsolete', resolved_at = now(), resolved_by = core.current_actor()
     WHERE status = 'open' AND geom_id = p_geom AND path = 'geom' AND core.src_family(incoming_src) = fam;
    RETURN 'unchanged';
  END IF;
  cur_src := prov -> 'geom' ->> 'src';
  IF cur_src IS NULL OR core.src_family(cur_src) = fam THEN
    UPDATE core.geom SET geom = p_value WHERE id = p_geom;
    RETURN 'updated';
  END IF;
  INSERT INTO core.import_conflict (geom_id, path, current_value, current_src, incoming_value, incoming_src)
  VALUES (p_geom, 'geom', to_jsonb(g), cur_src, to_jsonb(p_value), incoming)
  ON CONFLICT (geom_id, path, (core.src_family(incoming_src))) WHERE status = 'open' AND geom_id IS NOT NULL
  DO UPDATE SET incoming_value = EXCLUDED.incoming_value, incoming_src = EXCLUDED.incoming_src,
                current_value = EXCLUDED.current_value, current_src = EXCLUDED.current_src, detected_at = now();
  RETURN 'conflict';
END
$$;

-- ============================================================
-- 掛上觸發器（名稱前綴數字控制同一時機的執行順序）
-- ============================================================

-- core.feature
DROP TRIGGER IF EXISTS t10_touch ON core.feature;
CREATE TRIGGER t10_touch BEFORE INSERT OR UPDATE ON core.feature
  FOR EACH ROW EXECUTE FUNCTION core.trg_touch();
DROP TRIGGER IF EXISTS t20_provenance ON core.feature;
CREATE TRIGGER t20_provenance BEFORE INSERT OR UPDATE ON core.feature
  FOR EACH ROW EXECUTE FUNCTION core.trg_provenance(
    'name', 'status', 'exist_from', 'exist_from_prec', 'exist_to', 'exist_to_prec', 'display_rank', 'attrs');
DROP TRIGGER IF EXISTS t90_change_log ON core.feature;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.feature
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');
DROP TRIGGER IF EXISTS t95_integrity ON core.feature;
CREATE CONSTRAINT TRIGGER t95_integrity AFTER INSERT ON core.feature
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.trg_feature_integrity();

-- core.geom
DROP TRIGGER IF EXISTS t10_touch ON core.geom;
CREATE TRIGGER t10_touch BEFORE INSERT OR UPDATE ON core.geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_touch();
DROP TRIGGER IF EXISTS t20_provenance ON core.geom;
CREATE TRIGGER t20_provenance BEFORE INSERT OR UPDATE ON core.geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_provenance(
    'geom', 'source_code', 'method_code', 'position_def', 'survey_date', 'survey_prec');
DROP TRIGGER IF EXISTS t50_type_recheck ON core.geom;
CREATE TRIGGER t50_type_recheck AFTER UPDATE OF geom ON core.geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_geom_type_recheck();
DROP TRIGGER IF EXISTS t60_village ON core.geom;
CREATE TRIGGER t60_village AFTER UPDATE OF geom ON core.geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_village();
DROP TRIGGER IF EXISTS t90_change_log ON core.geom;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');

-- core.feature_geom
DROP TRIGGER IF EXISTS t10_src ON core.feature_geom;
CREATE TRIGGER t10_src BEFORE INSERT OR UPDATE ON core.feature_geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_src();
DROP TRIGGER IF EXISTS t20_role_check ON core.feature_geom;
CREATE TRIGGER t20_role_check BEFORE INSERT OR UPDATE ON core.feature_geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_geom_role_check();
DROP TRIGGER IF EXISTS t60_village ON core.feature_geom;
CREATE TRIGGER t60_village AFTER INSERT OR DELETE OR UPDATE OF feature_id, geom_id, role ON core.feature_geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_village();
DROP TRIGGER IF EXISTS t90_change_log ON core.feature_geom;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.feature_geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('feature_id', 'geom_id', 'role');
DROP TRIGGER IF EXISTS t95_integrity ON core.feature_geom;
CREATE CONSTRAINT TRIGGER t95_integrity AFTER INSERT OR UPDATE ON core.feature_geom
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.trg_feature_integrity();

-- core.feature_class
DROP TRIGGER IF EXISTS t10_src ON core.feature_class;
CREATE TRIGGER t10_src BEFORE INSERT OR UPDATE ON core.feature_class
  FOR EACH ROW EXECUTE FUNCTION core.trg_src();
DROP TRIGGER IF EXISTS t90_change_log ON core.feature_class;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.feature_class
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('feature_id', 'type_code');
DROP TRIGGER IF EXISTS t95_integrity ON core.feature_class;
CREATE CONSTRAINT TRIGGER t95_integrity AFTER INSERT OR UPDATE OR DELETE ON core.feature_class
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.trg_feature_integrity();

-- core.feature_name、external_id、feature_relation
DROP TRIGGER IF EXISTS t10_src ON core.feature_name;
CREATE TRIGGER t10_src BEFORE INSERT OR UPDATE ON core.feature_name
  FOR EACH ROW EXECUTE FUNCTION core.trg_src();
DROP TRIGGER IF EXISTS t90_change_log ON core.feature_name;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.feature_name
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');

DROP TRIGGER IF EXISTS t10_src ON core.external_id;
CREATE TRIGGER t10_src BEFORE INSERT OR UPDATE ON core.external_id
  FOR EACH ROW EXECUTE FUNCTION core.trg_src();
DROP TRIGGER IF EXISTS t90_change_log ON core.external_id;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.external_id
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('scheme', 'external_id', 'source_code');

DROP TRIGGER IF EXISTS t10_src ON core.feature_relation;
CREATE TRIGGER t10_src BEFORE INSERT OR UPDATE ON core.feature_relation
  FOR EACH ROW EXECUTE FUNCTION core.trg_src();
DROP TRIGGER IF EXISTS t90_change_log ON core.feature_relation;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.feature_relation
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');

-- 設定類（後台會編輯）：分類、顯示設定、樣式
DROP TRIGGER IF EXISTS t90_change_log ON core.feature_type;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.feature_type
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('code');
DROP TRIGGER IF EXISTS t90_change_log ON core.feature_type_display;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.feature_type_display
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('type_code', 'role');
DROP TRIGGER IF EXISTS t10_touch ON core.map_style;
CREATE TRIGGER t10_touch BEFORE INSERT OR UPDATE ON core.map_style
  FOR EACH ROW EXECUTE FUNCTION core.trg_touch_style();
DROP TRIGGER IF EXISTS t90_change_log ON core.map_style;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.map_style
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('style_key');
