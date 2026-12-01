-- 0043 分類屬性欄位（決策紀錄第 20 條「資料模型的方向」與 2026-10-18 補充；實作順序第 2 步的資料庫部分）
--
-- 1. 共用代碼表 core.code_list／code_list_item（使用者 2026-10-18 選共用）：代碼型欄位選用其中一個。
-- 2. 欄位定義 core.type_attr_def：屬於一個分類；同一條分類路徑上（上層、自己、下層）不能有同代碼或同名稱的欄位（第 20 條第 5 點）。
--    建立後不能改所屬分類、代碼、型別、代碼表（會改變既有值的意思）；要改就停用、另建。有值的欄位不刪，改停用。
-- 3. 屬性值 core.feature_class.attrs：一列＝圖徵的一條分類路徑（使用者 2026-10-16：每條分類路徑各一份），
--    鍵是欄位編號（不是欄位代碼：不同分支可以有同代碼的欄位，換分類時不會把甲分支的值當成乙分支的）。
--    觸發器 t05_attrs 檢查新寫的值：欄位存在、使用中、在這條路徑上、型別與範圍；null 或空字串＝清除。
-- 4. 換分類時保留但隱藏（使用者 2026-10-16）：分類列刪除時、或改成另一個分類時，不在新路徑上的值移到 core.feature_class_attr_kept；
--    之後同一圖徵再用回那個分類（新增或改回）時放回來。編輯、後台合併、移轉（admin._reclass）都經過同一個觸發器，不必逐一改。
-- 5. 必填先只標示、不擋（使用者 2026-10-18）：required 只給畫面與後台的「必填沒填」清單用。
-- 6. 讀：api.feature_attrs（檢視者以上，只限地圖上看得到的圖徵）、edit.feature_attrs（編輯者）、api.type_attr_defs（表單用）。
--    寫：edit.patch_class_attrs（一個 UPDATE 合併；每個要改的欄位附上編輯前看到的值，被別人改過就擋——不用整筆版本號，
--    兩人改不同欄位不互相擋，改同一欄位才擋）。
-- 7. 只改屬性不清圖磚快取：feature_class 的 t99_tiles_notify 改成只在分類本身變動時通知（屬性不在圖磚上）。

SET LOCAL fgis.source = 'seed:0043';
SET LOCAL fgis.reason = '0043 分類屬性欄位';

-- ============================================================
-- 1. 共用代碼表
-- ============================================================
CREATE TABLE IF NOT EXISTS core.code_list (
  code       text PRIMARY KEY CHECK (code ~ '^[a-z][a-z0-9_]{1,39}$'),
  name_zh    text NOT NULL CHECK (btrim(name_zh) <> '' AND length(name_zh) <= 50),
  note       text CHECK (note IS NULL OR length(note) <= 500),
  state      text NOT NULL DEFAULT 'active' CHECK (state IN ('active', 'retired')),
  version    integer NOT NULL DEFAULT 1,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text
);
COMMENT ON TABLE core.code_list IS '共用代碼表（代碼型屬性欄位的選項；0043）';

CREATE TABLE IF NOT EXISTS core.code_list_item (
  list_code  text NOT NULL REFERENCES core.code_list (code),
  code       text NOT NULL CHECK (code ~ '^[A-Za-z0-9_.-]{1,40}$'),
  name_zh    text NOT NULL CHECK (btrim(name_zh) <> '' AND length(name_zh) <= 50),
  sort_order integer NOT NULL DEFAULT 0,
  state      text NOT NULL DEFAULT 'active' CHECK (state IN ('active', 'retired')),
  version    integer NOT NULL DEFAULT 1,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text,
  PRIMARY KEY (list_code, code)
);
-- 同一個代碼表裡名稱不重複（下拉選單裡兩個同名的選項分不出來）
CREATE UNIQUE INDEX IF NOT EXISTS code_list_item_name_uq ON core.code_list_item (list_code, name_zh);
COMMENT ON TABLE core.code_list_item IS '代碼表的選項；有值在用的不刪，改停用（0043）';

-- ============================================================
-- 2. 欄位定義
-- ============================================================
CREATE TABLE IF NOT EXISTS core.type_attr_def (
  id         integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  type_code  text NOT NULL REFERENCES core.feature_type (code),
  code       text NOT NULL CHECK (code ~ '^[a-z][a-z0-9_]{0,39}$'),
  name_zh    text NOT NULL CHECK (btrim(name_zh) <> '' AND length(name_zh) <= 30),
  data_type  text NOT NULL CHECK (data_type IN ('text', 'number', 'integer', 'date', 'bool', 'code')),
  code_list  text REFERENCES core.code_list (code),
  required   boolean NOT NULL DEFAULT false,
  unit       text CHECK (unit IS NULL OR (btrim(unit) <> '' AND length(unit) <= 10)),
  min_value  numeric,
  max_value  numeric,
  max_length integer,
  sort_order integer NOT NULL DEFAULT 0,
  note       text CHECK (note IS NULL OR length(note) <= 500),
  state      text NOT NULL DEFAULT 'active' CHECK (state IN ('active', 'retired')),
  version    integer NOT NULL DEFAULT 1,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text,
  UNIQUE (type_code, code),
  CHECK ((data_type = 'code') = (code_list IS NOT NULL)),
  CHECK ((min_value IS NULL AND max_value IS NULL AND unit IS NULL) OR data_type IN ('number', 'integer')),
  CHECK (min_value IS NULL OR max_value IS NULL OR min_value <= max_value),
  CHECK (max_length IS NULL OR (data_type = 'text' AND max_length BETWEEN 1 AND 2000))
);
CREATE INDEX IF NOT EXISTS type_attr_def_type_idx ON core.type_attr_def (type_code);
CREATE INDEX IF NOT EXISTS type_attr_def_list_idx ON core.type_attr_def (code_list) WHERE code_list IS NOT NULL;
COMMENT ON TABLE core.type_attr_def IS '分類的屬性欄位定義；值存在 feature_class.attrs，鍵是 id（0043）';

-- 定義的規則：不可改的欄位、所屬分類與代碼表要能用、同一條路徑上不同代碼也不同名稱
CREATE OR REPLACE FUNCTION core.trg_attr_def_rules() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE dup text;
BEGIN
  IF TG_OP = 'UPDATE' AND (NEW.type_code, NEW.code, NEW.data_type, NEW.code_list)
                          IS DISTINCT FROM (OLD.type_code, OLD.code, OLD.data_type, OLD.code_list) THEN
    RAISE EXCEPTION '欄位「%」建立後不能改所屬分類、代碼、型別或代碼表（會改變既有值的意思）；請停用後另建一個', OLD.name_zh
      USING ERRCODE = 'check_violation';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF (SELECT state FROM core.feature_type WHERE code = NEW.type_code) = 'retired' THEN
      RAISE EXCEPTION '分類「%」已淘汰，不能再加欄位', NEW.type_code USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.code_list IS NOT NULL AND (SELECT state FROM core.code_list WHERE code = NEW.code_list) <> 'active' THEN
      RAISE EXCEPTION '代碼表「%」已停用', NEW.code_list USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  IF NEW.state = 'active' THEN
    SELECT format('「%s」的「%s」（%s）', t.name_zh, d.name_zh, d.code) INTO dup
    FROM core.type_attr_def d JOIN core.feature_type t ON t.code = d.type_code
    WHERE d.id IS DISTINCT FROM NEW.id AND d.state = 'active'
      AND (d.code = NEW.code OR d.name_zh = btrim(NEW.name_zh))
      AND EXISTS (SELECT 1 FROM core.type_ancestor a
                  WHERE (a.type_code = NEW.type_code AND a.ancestor = d.type_code)
                     OR (a.type_code = d.type_code AND a.ancestor = NEW.type_code))
    LIMIT 1;
    IF dup IS NOT NULL THEN
      RAISE EXCEPTION '同一條分類路徑上已經有同代碼或同名稱的欄位：%（上層的欄位下層都會有，不能重複或覆寫）', dup
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  NEW.name_zh := btrim(NEW.name_zh);
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS t05_rules ON core.type_attr_def;
CREATE TRIGGER t05_rules BEFORE INSERT OR UPDATE ON core.type_attr_def FOR EACH ROW EXECUTE FUNCTION core.trg_attr_def_rules();

-- 修改時間、修改者、版本號（core.trg_touch_style 是通用的：updated_at／updated_by／version 三欄）
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['core.code_list', 'core.code_list_item', 'core.type_attr_def'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS t10_touch ON %s', t);
    EXECUTE format('CREATE TRIGGER t10_touch BEFORE INSERT OR UPDATE ON %s FOR EACH ROW EXECUTE FUNCTION core.trg_touch_style()', t);
  END LOOP;
END $$;

-- ============================================================
-- 3. 屬性值與保留的值
-- ============================================================
ALTER TABLE core.feature_class ADD COLUMN IF NOT EXISTS attrs jsonb NOT NULL DEFAULT '{}';
ALTER TABLE core.feature_class DROP CONSTRAINT IF EXISTS feature_class_attrs_object;
ALTER TABLE core.feature_class ADD CONSTRAINT feature_class_attrs_object CHECK (jsonb_typeof(attrs) = 'object');
COMMENT ON COLUMN core.feature_class.attrs IS '這條分類路徑上各欄位的值，鍵是 core.type_attr_def.id（0043）';

CREATE TABLE IF NOT EXISTS core.feature_class_attr_kept (
  feature_id bigint NOT NULL REFERENCES core.feature (id) ON DELETE CASCADE,
  type_code  text NOT NULL REFERENCES core.feature_type (code) ON DELETE CASCADE,
  attrs      jsonb NOT NULL CHECK (jsonb_typeof(attrs) = 'object' AND attrs <> '{}'),
  kept_at    timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (feature_id, type_code)
);
COMMENT ON TABLE core.feature_class_attr_kept IS '換掉的分類路徑上的屬性值（保留但隱藏；用回那個分類時放回）（0043）';

-- 值的檢查：回傳錯誤說明，沒問題回 NULL
CREATE OR REPLACE FUNCTION core.attr_value_error(d core.type_attr_def, v jsonb) RETURNS text
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE t text := jsonb_typeof(v); n numeric; s text := v #>> '{}';
BEGIN
  IF d.data_type = 'text' THEN
    IF t <> 'string' THEN RETURN '要是文字'; END IF;
    IF length(s) > COALESCE(d.max_length, 500) THEN RETURN format('最多 %s 個字', COALESCE(d.max_length, 500)); END IF;
  ELSIF d.data_type IN ('number', 'integer') THEN
    IF t <> 'number' THEN RETURN '要是數字'; END IF;
    n := s::numeric;
    IF d.data_type = 'integer' AND n <> trunc(n) THEN RETURN '要是整數'; END IF;
    IF d.min_value IS NOT NULL AND n < d.min_value THEN RETURN format('不能小於 %s', d.min_value); END IF;
    IF d.max_value IS NOT NULL AND n > d.max_value THEN RETURN format('不能大於 %s', d.max_value); END IF;
  ELSIF d.data_type = 'date' THEN
    IF t <> 'string' OR s !~ '^\d{4}-\d{2}-\d{2}$' OR NOT pg_input_is_valid(s, 'date') THEN RETURN '要是日期（YYYY-MM-DD）'; END IF;
  ELSIF d.data_type = 'bool' THEN
    IF t <> 'boolean' THEN RETURN '要是「是」或「否」'; END IF;
  ELSIF d.data_type = 'code' THEN
    IF t <> 'string' THEN RETURN '要是代碼'; END IF;
    IF NOT EXISTS (SELECT 1 FROM core.code_list_item i WHERE i.list_code = d.code_list AND i.code = s AND i.state = 'active') THEN
      RETURN format('「%s」不是代碼表「%s」裡使用中的選項', s, d.code_list);
    END IF;
  END IF;
  RETURN NULL;
END $$;

-- 欄位在不在這個分類的路徑上（所屬分類是它自己或它的上層）
CREATE OR REPLACE FUNCTION core.attr_on_path(p_def integer, p_type text) RETURNS boolean
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM core.type_attr_def d JOIN core.type_ancestor a ON a.ancestor = d.type_code
                 WHERE d.id = p_def AND a.type_code = p_type)
$$;

-- 寫入、換分類：檢查新寫的值；不在新路徑上的移去保留；用回曾經的分類時放回來
CREATE OR REPLACE FUNCTION core.trg_class_attrs() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  o jsonb := CASE WHEN TG_OP = 'UPDATE' THEN OLD.attrs ELSE '{}'::jsonb END;
  cleaned jsonb := '{}';
  away jsonb := '{}';
  kept jsonb;
  k text; v jsonb; d core.type_attr_def; err text;
  moved boolean := TG_OP = 'INSERT' OR NEW.type_code IS DISTINCT FROM OLD.type_code OR NEW.feature_id IS DISTINCT FROM OLD.feature_id;
BEGIN
  FOR k, v IN SELECT * FROM jsonb_each(COALESCE(NEW.attrs, '{}')) LOOP
    -- null 與空字串＝清除；文字去掉頭尾空白
    IF jsonb_typeof(v) = 'null' OR (jsonb_typeof(v) = 'string' AND btrim(v #>> '{}') = '') THEN CONTINUE; END IF;
    IF jsonb_typeof(v) = 'string' THEN v := to_jsonb(btrim(v #>> '{}')); END IF;
    -- 新寫的值才檢查；原本就有的不再檢查（換分類後隱藏的、欄位後來停用或改了範圍的都照舊保留）
    IF o -> k IS DISTINCT FROM v THEN
      IF k !~ '^[1-9][0-9]{0,8}$' THEN
        RAISE EXCEPTION '屬性的鍵要是欄位編號（收到「%」）', k USING ERRCODE = 'check_violation';
      END IF;
      SELECT * INTO d FROM core.type_attr_def WHERE id = k::integer;
      IF NOT FOUND THEN
        RAISE EXCEPTION '沒有編號 % 的屬性欄位', k USING ERRCODE = 'check_violation';
      END IF;
      IF d.state <> 'active' THEN
        RAISE EXCEPTION '欄位「%」已停用，不能再填', d.name_zh USING ERRCODE = 'check_violation';
      END IF;
      IF NOT core.attr_on_path(d.id, NEW.type_code) THEN
        RAISE EXCEPTION '欄位「%」屬於分類「%」，不在「%」的路徑上', d.name_zh, d.type_code, NEW.type_code USING ERRCODE = 'check_violation';
      END IF;
      err := core.attr_value_error(d, v);
      IF err IS NOT NULL THEN
        RAISE EXCEPTION '「%」%（收到 %）', d.name_zh, err, v USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    -- 換了分類：不在新路徑上的值移去保留（記在舊的分類底下）
    IF TG_OP = 'UPDATE' AND moved AND NOT core.attr_on_path(k::integer, NEW.type_code) THEN
      away := away || jsonb_build_object(k, v);
    ELSE
      cleaned := cleaned || jsonb_build_object(k, v);
    END IF;
  END LOOP;
  IF away <> '{}' THEN
    INSERT INTO core.feature_class_attr_kept AS x (feature_id, type_code, attrs) VALUES (OLD.feature_id, OLD.type_code, away)
    ON CONFLICT (feature_id, type_code) DO UPDATE SET attrs = x.attrs || EXCLUDED.attrs, kept_at = now();
  END IF;
  IF moved THEN
    DELETE FROM core.feature_class_attr_kept WHERE feature_id = NEW.feature_id AND type_code = NEW.type_code RETURNING attrs INTO kept;
    IF kept IS NOT NULL THEN
      cleaned := kept || cleaned;   -- 這次寫的值優先
    END IF;
  END IF;
  NEW.attrs := cleaned;
  RETURN NEW;
END $$;

-- 分類列刪除（換分類、合併時兩個都有的那一列）：值移去保留。圖徵本身被刪（重新匯入）時不保留
CREATE OR REPLACE FUNCTION core.trg_class_attrs_keep() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF OLD.attrs <> '{}' AND EXISTS (SELECT 1 FROM core.feature WHERE id = OLD.feature_id) THEN
    INSERT INTO core.feature_class_attr_kept AS x (feature_id, type_code, attrs) VALUES (OLD.feature_id, OLD.type_code, OLD.attrs)
    ON CONFLICT (feature_id, type_code) DO UPDATE SET attrs = x.attrs || EXCLUDED.attrs, kept_at = now();
  END IF;
  RETURN OLD;
END $$;

-- t05：在 t10_src（判斷是否有實質變動）之前，讓它看到整理後的值
DROP TRIGGER IF EXISTS t05_attrs ON core.feature_class;
CREATE TRIGGER t05_attrs BEFORE INSERT OR UPDATE OF attrs, type_code, feature_id ON core.feature_class
  FOR EACH ROW EXECUTE FUNCTION core.trg_class_attrs();
DROP TRIGGER IF EXISTS t05_attrs_keep ON core.feature_class;
CREATE TRIGGER t05_attrs_keep BEFORE DELETE ON core.feature_class FOR EACH ROW EXECUTE FUNCTION core.trg_class_attrs_keep();

-- 屬性不在圖磚上：只改屬性時不清 Martin 的快取（0018 原本是任何 UPDATE 都通知）
DROP TRIGGER IF EXISTS t99_tiles_notify ON core.feature_class;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR DELETE OR TRUNCATE OR UPDATE OF feature_id, type_code, is_primary ON core.feature_class
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();

-- 異動紀錄（feature_class 本來就有，attrs 隨整列記下）
DO $$
DECLARE t text; k text;
BEGIN
  FOR t, k IN VALUES ('core.code_list', $k$'code'$k$), ('core.code_list_item', $k$'list_code', 'code'$k$),
                     ('core.type_attr_def', $k$'id'$k$), ('core.feature_class_attr_kept', $k$'feature_id', 'type_code'$k$)
  LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS t90_change_log ON %s', t);
    EXECUTE format('CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON %s FOR EACH ROW EXECUTE FUNCTION core.trg_change_log(%s)', t, k);
  END LOOP;
END $$;

-- ============================================================
-- 4. 讀：某分類路徑上的欄位、某圖徵各分類的欄位與值
-- ============================================================
-- 分類路徑上使用中的欄位（最上層的在前），代碼型附上使用中的選項
CREATE OR REPLACE FUNCTION core.path_attr_defs(p_type text) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'id', d.id, 'ownerCode', d.type_code, 'ownerName', ot.name_zh, 'code', d.code, 'name', d.name_zh,
           'dataType', d.data_type, 'codeList', d.code_list, 'required', d.required, 'unit', d.unit,
           'minValue', d.min_value, 'maxValue', d.max_value, 'maxLength', d.max_length, 'note', d.note,
           'items', CASE WHEN d.data_type = 'code' THEN
             (SELECT COALESCE(jsonb_agg(jsonb_build_object('code', i.code, 'name', i.name_zh) ORDER BY i.sort_order, i.code), '[]')
              FROM core.code_list_item i WHERE i.list_code = d.code_list AND i.state = 'active') END)
         ORDER BY a.depth DESC, d.sort_order, d.id), '[]')
  FROM core.type_ancestor a
  JOIN core.type_attr_def d ON d.type_code = a.ancestor AND d.state = 'active'
  JOIN core.feature_type ot ON ot.code = d.type_code
  WHERE a.type_code = p_type
$$;

-- 某圖徵每一條分類路徑（主分類在前）：路徑名稱、使用中的欄位與值（代碼型附名稱）。換分類後隱藏的值不在這裡
CREATE OR REPLACE FUNCTION core.feature_attrs(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'typeCode', fc.type_code, 'typeName', t.name_zh, 'isPrimary', fc.is_primary,
           'path', (SELECT jsonb_agg(at.name_zh ORDER BY a.depth DESC) FROM core.type_ancestor a
                    JOIN core.feature_type at ON at.code = a.ancestor WHERE a.type_code = fc.type_code),
           'fields', (SELECT COALESCE(jsonb_agg(f || jsonb_build_object(
                        'value', fc.attrs -> (f ->> 'id'),
                        'label', CASE WHEN f ->> 'dataType' = 'code' THEN
                          (SELECT i.name_zh FROM core.code_list_item i WHERE i.list_code = f ->> 'codeList' AND i.code = fc.attrs ->> (f ->> 'id')) END)
                        ORDER BY ord), '[]')
                      FROM jsonb_array_elements(core.path_attr_defs(fc.type_code)) WITH ORDINALITY AS x (f, ord)))
         ORDER BY fc.is_primary DESC, t.name_zh), '[]')
  FROM core.feature_class fc
  JOIN core.feature_type t ON t.code = fc.type_code
  WHERE fc.feature_id = p_id
$$;

-- 檢視者以上（瀏覽頁的查詢面板）：只限地圖上看得到的圖徵（狀態可顯示）；看不到的回 NULL
CREATE OR REPLACE FUNCTION api.feature_attrs(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT core.feature_attrs(p_id) WHERE EXISTS (SELECT 1 FROM core.v_visible_feature v WHERE v.id = p_id)
$$;

-- 表單用：分類路徑上使用中的欄位（換分類時畫面先拿新分類的欄位）
CREATE OR REPLACE FUNCTION api.type_attr_defs(p_type text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT core.path_attr_defs(p_type)
$$;

-- 編輯者：任何狀態的圖徵
CREATE OR REPLACE FUNCTION edit.feature_attrs(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT core.feature_attrs(p_id) WHERE EXISTS (SELECT 1 FROM core.feature f WHERE f.id = p_id)
$$;

-- ============================================================
-- 5. 寫：某圖徵某分類路徑的屬性（部分更新）
-- ============================================================
-- p_patch：{欄位編號: 新值}，null 或空字串＝清除。p_expected：{欄位編號: 編輯前看到的值}（沒值就給 null 或不給）。
-- 有任何一個欄位的現值與 p_expected 不同，代表別人改過，整批不寫。合併在一個 UPDATE 裡做（不讀出再整份寫回）
CREATE OR REPLACE FUNCTION edit.patch_class_attrs(p_id bigint, p_type text, p_patch jsonb, p_expected jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE cur jsonb; k text; nm text;
BEGIN
  PERFORM edit.require_actor();
  IF p_patch IS NULL OR jsonb_typeof(p_patch) <> 'object' OR p_patch = '{}' THEN
    RAISE EXCEPTION '沒有要改的屬性' USING ERRCODE = 'check_violation';
  END IF;
  IF p_expected IS NOT NULL AND jsonb_typeof(p_expected) <> 'object' THEN
    RAISE EXCEPTION 'p_expected 要是物件' USING ERRCODE = 'check_violation';
  END IF;
  SELECT attrs INTO cur FROM core.feature_class WHERE feature_id = p_id AND type_code = p_type FOR NO KEY UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION '圖徵 % 沒有分類「%」', p_id, p_type USING ERRCODE = 'no_data_found';
  END IF;
  FOR k IN SELECT jsonb_object_keys(p_patch) LOOP
    IF NULLIF(cur -> k, 'null') IS DISTINCT FROM NULLIF(COALESCE(p_expected, '{}') -> k, 'null') THEN
      SELECT name_zh INTO nm FROM core.type_attr_def WHERE id::text = k;
      -- P0001 且訊息含「已被其他人修改」：後端轉成 409 並原樣轉出訊息（toEditError），編輯者看得到是哪一個欄位
      RAISE EXCEPTION '「%」已被其他人修改，請重新載入後再改', COALESCE(nm, k);
    END IF;
  END LOOP;
  UPDATE core.feature_class SET attrs = attrs || p_patch WHERE feature_id = p_id AND type_code = p_type RETURNING attrs INTO cur;
  RETURN cur;
END $$;

-- ============================================================
-- 6. 後台：欄位定義、代碼表、必填沒填的清單
-- ============================================================
CREATE OR REPLACE FUNCTION admin._attr_def(p_id integer) RETURNS core.type_attr_def
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE d core.type_attr_def;
BEGIN
  SELECT * INTO d FROM core.type_attr_def WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION '找不到編號 % 的欄位', p_id USING ERRCODE = 'no_data_found'; END IF;
  RETURN d;
END $$;

-- 有沒有任何值（含換分類後保留的）
CREATE OR REPLACE FUNCTION admin._attr_in_use(p_id integer) RETURNS boolean
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM core.feature_class WHERE attrs ? p_id::text)
      OR EXISTS (SELECT 1 FROM core.feature_class_attr_kept WHERE attrs ? p_id::text)
$$;

-- 某分類路徑上的全部欄位（含停用的），標出是上層的還是自己的，與目前有值的筆數
CREATE OR REPLACE FUNCTION admin.attr_defs(p_type text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'id', d.id, 'ownerCode', d.type_code, 'ownerName', ot.name_zh, 'inherited', d.type_code <> p_type,
           'code', d.code, 'name', d.name_zh, 'dataType', d.data_type, 'codeList', d.code_list, 'codeListName', cl.name_zh,
           'required', d.required, 'unit', d.unit, 'minValue', d.min_value, 'maxValue', d.max_value, 'maxLength', d.max_length,
           'sortOrder', d.sort_order, 'note', d.note, 'state', d.state, 'version', d.version,
           'updatedAt', d.updated_at, 'updatedBy', d.updated_by,
           'nValues', (SELECT count(*) FROM core.feature_class fc WHERE fc.attrs ? d.id::text),
           'nKept', (SELECT count(*) FROM core.feature_class_attr_kept k WHERE k.attrs ? d.id::text))
         ORDER BY a.depth DESC, d.state, d.sort_order, d.id), '[]')
  FROM core.type_ancestor a
  JOIN core.type_attr_def d ON d.type_code = a.ancestor
  JOIN core.feature_type ot ON ot.code = d.type_code
  LEFT JOIN core.code_list cl ON cl.code = d.code_list
  WHERE a.type_code = p_type
$$;

CREATE OR REPLACE FUNCTION admin.add_attr_def(
  p_type text, p_code text, p_name text, p_data_type text, p_code_list text, p_required boolean,
  p_unit text, p_min numeric, p_max numeric, p_max_length integer, p_note text
) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE nid integer;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature_type WHERE code = p_type) THEN
    RAISE EXCEPTION '找不到分類「%」', p_type USING ERRCODE = 'no_data_found';
  END IF;
  INSERT INTO core.type_attr_def (type_code, code, name_zh, data_type, code_list, required, unit, min_value, max_value, max_length, note, sort_order)
  VALUES (p_type, p_code, p_name, p_data_type, NULLIF(p_code_list, ''), COALESCE(p_required, false), NULLIF(btrim(p_unit), ''),
          p_min, p_max, p_max_length, NULLIF(btrim(p_note), ''),
          COALESCE((SELECT max(sort_order) FROM core.type_attr_def WHERE type_code = p_type), 0) + 10)
  RETURNING id INTO nid;
  RETURN nid;
END $$;

-- 可改的：名稱、必填、單位、上下限、字數上限、說明（範圍改小時，原本超出的值照舊保留，之後修改才檢查）
CREATE OR REPLACE FUNCTION admin.set_attr_def(
  p_id integer, p_name text, p_required boolean, p_unit text, p_min numeric, p_max numeric, p_max_length integer, p_note text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM admin._attr_def(p_id);
  UPDATE core.type_attr_def SET name_zh = p_name, required = COALESCE(p_required, false), unit = NULLIF(btrim(p_unit), ''),
         min_value = p_min, max_value = p_max, max_length = p_max_length, note = NULLIF(btrim(p_note), '')
  WHERE id = p_id;
END $$;

-- 自己的欄位依給的順序排（上層的欄位在上層排）
CREATE OR REPLACE FUNCTION admin.set_attr_def_order(p_type text, p_ids integer[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE bad integer;
BEGIN
  SELECT x INTO bad FROM unnest(p_ids) x WHERE NOT EXISTS (SELECT 1 FROM core.type_attr_def d WHERE d.id = x AND d.type_code = p_type) LIMIT 1;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '欄位 % 不是分類「%」自己的欄位', bad, p_type USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.type_attr_def d SET sort_order = o.n * 10
  FROM unnest(p_ids) WITH ORDINALITY AS o (id, n) WHERE d.id = o.id;
END $$;

-- 停用：畫面不再顯示、不能再填，既有的值保留；恢復時重新檢查路徑上不重複
CREATE OR REPLACE FUNCTION admin.set_attr_def_state(p_id integer, p_state text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE d core.type_attr_def := admin._attr_def(p_id);
BEGIN
  IF p_state NOT IN ('active', 'retired') THEN
    RAISE EXCEPTION '狀態只能是 active 或 retired' USING ERRCODE = 'check_violation';
  END IF;
  IF p_state = 'active' AND d.code_list IS NOT NULL AND (SELECT state FROM core.code_list WHERE code = d.code_list) <> 'active' THEN
    RAISE EXCEPTION '代碼表「%」已停用，先恢復代碼表', d.code_list USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.type_attr_def SET state = p_state WHERE id = p_id;
END $$;

-- 刪除建錯的欄位：任何圖徵有值（含保留的）就不能刪，請停用
CREATE OR REPLACE FUNCTION admin.delete_attr_def(p_id integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE d core.type_attr_def := admin._attr_def(p_id);
BEGIN
  IF admin._attr_in_use(p_id) THEN
    RAISE EXCEPTION '欄位「%」已有圖徵填了值，不能刪除；請改成停用（值會保留）', d.name_zh USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.type_attr_def WHERE id = p_id;
END $$;

-- 代碼表：全部（含停用的）、選項、哪些欄位在用
CREATE OR REPLACE FUNCTION admin.code_lists() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'code', l.code, 'name', l.name_zh, 'note', l.note, 'state', l.state, 'version', l.version,
           'updatedAt', l.updated_at, 'updatedBy', l.updated_by,
           'items', (SELECT COALESCE(jsonb_agg(jsonb_build_object('code', i.code, 'name', i.name_zh, 'sortOrder', i.sort_order,
                                                                  'state', i.state) ORDER BY i.sort_order, i.code), '[]')
                     FROM core.code_list_item i WHERE i.list_code = l.code),
           'usedBy', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', d.id, 'typeCode', d.type_code, 'typeName', t.name_zh,
                                                                   'name', d.name_zh, 'state', d.state) ORDER BY t.name_zh, d.name_zh), '[]')
                      FROM core.type_attr_def d JOIN core.feature_type t ON t.code = d.type_code WHERE d.code_list = l.code))
         ORDER BY l.state, l.name_zh), '[]')
  FROM core.code_list l
$$;

CREATE OR REPLACE FUNCTION admin.add_code_list(p_code text, p_name text, p_note text) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  INSERT INTO core.code_list (code, name_zh, note) VALUES (p_code, btrim(p_name), NULLIF(btrim(p_note), ''))
$$;

CREATE OR REPLACE FUNCTION admin.set_code_list(p_code text, p_name text, p_note text, p_state text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE users text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.code_list WHERE code = p_code) THEN
    RAISE EXCEPTION '找不到代碼表「%」', p_code USING ERRCODE = 'no_data_found';
  END IF;
  IF p_state = 'retired' THEN
    SELECT string_agg(format('「%s」的「%s」', t.name_zh, d.name_zh), '、') INTO users
    FROM core.type_attr_def d JOIN core.feature_type t ON t.code = d.type_code WHERE d.code_list = p_code AND d.state = 'active';
    IF users IS NOT NULL THEN
      RAISE EXCEPTION '還有使用中的欄位用這個代碼表：%；先停用那些欄位', users USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  UPDATE core.code_list SET name_zh = btrim(p_name), note = NULLIF(btrim(p_note), ''), state = COALESCE(p_state, state) WHERE code = p_code;
END $$;

-- 新增或修改一個選項（代碼不變；名稱、排序、停用可改）
CREATE OR REPLACE FUNCTION admin.set_code_item(p_list text, p_code text, p_name text, p_sort integer, p_state text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.code_list WHERE code = p_list) THEN
    RAISE EXCEPTION '找不到代碼表「%」', p_list USING ERRCODE = 'no_data_found';
  END IF;
  INSERT INTO core.code_list_item AS x (list_code, code, name_zh, sort_order, state)
  VALUES (p_list, p_code, btrim(p_name), COALESCE(p_sort, (SELECT COALESCE(max(sort_order), 0) + 10 FROM core.code_list_item WHERE list_code = p_list)),
          COALESCE(p_state, 'active'))
  ON CONFLICT (list_code, code) DO UPDATE
    SET name_zh = EXCLUDED.name_zh, sort_order = COALESCE(p_sort, x.sort_order), state = COALESCE(p_state, x.state);
END $$;

-- 刪除建錯的選項：有圖徵用了（含保留的值）就不能刪，請停用
CREATE OR REPLACE FUNCTION admin.delete_code_item(p_list text, p_code text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM core.type_attr_def d JOIN core.feature_class fc ON fc.attrs ->> d.id::text = p_code WHERE d.code_list = p_list)
     OR EXISTS (SELECT 1 FROM core.type_attr_def d JOIN core.feature_class_attr_kept k ON k.attrs ->> d.id::text = p_code WHERE d.code_list = p_list) THEN
    RAISE EXCEPTION '選項「%」已有圖徵在用，不能刪除；請改成停用', p_code USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.code_list_item WHERE list_code = p_list AND code = p_code;
  IF NOT FOUND THEN
    RAISE EXCEPTION '代碼表「%」沒有選項「%」', p_list, p_code USING ERRCODE = 'no_data_found';
  END IF;
END $$;

-- 刪除建錯的代碼表：有欄位用它就不能刪（選項一併刪）
CREATE OR REPLACE FUNCTION admin.delete_code_list(p_code text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM core.type_attr_def WHERE code_list = p_code) THEN
    RAISE EXCEPTION '代碼表「%」還有欄位在用（含停用的欄位），不能刪除；請改成停用', p_code USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.code_list_item WHERE list_code = p_code;
  DELETE FROM core.code_list WHERE code = p_code;
  IF NOT FOUND THEN
    RAISE EXCEPTION '找不到代碼表「%」', p_code USING ERRCODE = 'no_data_found';
  END IF;
END $$;

-- 必填沒填：主分類或次要分類的路徑上有這個欄位、地圖上看得到的圖徵（必填先只標示不擋，後台用這份清單補）
CREATE OR REPLACE FUNCTION admin.attr_missing(p_id integer, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
RETURNS TABLE (feature_id bigint, name text, type_code text, type_name text, town_name text, total bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT f.id, f.name, fc.type_code, t.name_zh,
         (SELECT tw.town_name FROM admin.v_town tw WHERE tw.town_code = left(f.village_code, 8)),
         count(*) OVER ()
  FROM core.type_attr_def d
  JOIN core.type_ancestor a ON a.ancestor = d.type_code
  JOIN core.feature_class fc ON fc.type_code = a.type_code
  JOIN core.v_visible_feature f ON f.id = fc.feature_id
  JOIN core.feature_type t ON t.code = fc.type_code
  WHERE d.id = p_id AND NOT (fc.attrs ? d.id::text)
  ORDER BY f.name NULLS LAST, f.id
  LIMIT least(greatest(COALESCE(p_limit, 50), 1), 200) OFFSET greatest(COALESCE(p_offset, 0), 0)
$$;

-- ============================================================
-- 7. 權限：新表不給任何服務帳號（只經函式）；函式收回 PUBLIC，對外的給後端
-- ============================================================
REVOKE ALL ON core.code_list, core.code_list_item, core.type_attr_def, core.feature_class_attr_kept FROM PUBLIC;
DO $$
DECLARE f regprocedure; nsp text; nm text;
BEGIN
  FOR f, nsp, nm IN SELECT p.oid::regprocedure, n.nspname, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE (n.nspname, p.proname) IN (
             ('core', 'trg_attr_def_rules'), ('core', 'attr_value_error'), ('core', 'attr_on_path'), ('core', 'trg_class_attrs'),
             ('core', 'trg_class_attrs_keep'), ('core', 'path_attr_defs'), ('core', 'feature_attrs'),
             ('api', 'feature_attrs'), ('api', 'type_attr_defs'), ('edit', 'feature_attrs'), ('edit', 'patch_class_attrs'),
             ('admin', '_attr_def'), ('admin', '_attr_in_use'), ('admin', 'attr_defs'), ('admin', 'add_attr_def'),
             ('admin', 'set_attr_def'), ('admin', 'set_attr_def_order'), ('admin', 'set_attr_def_state'), ('admin', 'delete_attr_def'),
             ('admin', 'code_lists'), ('admin', 'add_code_list'), ('admin', 'set_code_list'), ('admin', 'set_code_item'),
             ('admin', 'delete_code_item'), ('admin', 'delete_code_list'), ('admin', 'attr_missing'))
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    IF nsp IN ('api', 'edit', 'admin') AND left(nm, 1) <> '_' THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO fgis_app', f);
    END IF;
  END LOOP;
END $$;
