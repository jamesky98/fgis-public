-- 0047 開放水系的編輯（使用者 2026-10-19；決策紀錄第 17 條補充「開放水系的編輯」）
--
-- 1. edit.water：水系的屬性（名稱、簡稱、分類、狀態）；新增時以 new_line／new_area 畫線或面（只寫）。刪除＝改為已消失
-- 2. edit.water_line、edit.water_area：以「形狀」為單位改（id＝core.geom 的 id），比對的是形狀自己的版本號
--    （一筆水系可能有好幾個形狀：線＋面、兩個面；合併後更多），改形狀只更新圖徵的最後修改者、不加圖徵的版本號（0045 的做法）
-- 3. edit.merge_water：沿用地標合併（使用者選），但另一筆的線、面搬到保留的那筆（合併紀錄 moved_geom_ids）；
--    解除合併（edit.unmerge_landmarks，地標、水系共用）照紀錄搬回
-- 4. edit.split_water：選要拆出去的段（線）或塊（面），它們變成新的一筆，名稱、分類複製原本的；
--    新的一筆以「拆自」關係連回原本的，原本的維持同一個編號、保留外部識別碼
-- 5. edit.options 加 waterTypes
-- 中心線與河道面各改各的，不檢查（使用者決定）。共端點連動不在資料庫：前端依圖層開關決定，後端逐筆比對版本號。
-- 部分函式本體由 tools/dev/mk_0047.py 從 0017、0046 複製後修改產生。

SET LOCAL fgis.source = 'seed:0047';
SET LOCAL fgis.reason = '0047 開放水系的編輯';

-- ============================================================
-- 1. 參考資料與合併紀錄
-- ============================================================
INSERT INTO ref.relation_type (code, name_zh, note) VALUES
  ('split_from', '拆自', '拆開後的新圖徵 → 原本的圖徵（水系，0047）')
ON CONFLICT (code) DO NOTHING;

ALTER TABLE core.merge_record ADD COLUMN IF NOT EXISTS moved_geom_ids bigint[] NOT NULL DEFAULT '{}';
COMMENT ON COLUMN core.merge_record.moved_geom_ids IS '0047：水系合併時搬給保留者的形狀（解除合併時搬回）；地標合併不搬形狀';

CREATE OR REPLACE FUNCTION core.is_water(p_id bigint) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = p_id AND is_primary AND (type_code = 'WTR' OR type_code LIKE 'WTR.%'))
$$;

-- ============================================================
-- 2. 共用函式
-- ============================================================

-- 分類（主分類一個、次要分類以逗號分隔）：edit.set_classes（0026，只給地標）的通用版，主要分類由呼叫端指定
CREATE OR REPLACE FUNCTION edit.set_classes_main(p_id bigint, p_main text, p_what text, p_primary text, p_extra text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  extra text[];
  bad   text;
BEGIN
  p_primary := NULLIF(btrim(p_primary), '');
  IF p_primary IS NULL THEN
    RAISE EXCEPTION '請選擇主分類';
  END IF;
  IF NOT (p_primary = p_main OR p_primary LIKE p_main || '.%') THEN
    RAISE EXCEPTION '%的主分類必須是%類（收到 %）', p_what, p_what, p_primary;
  END IF;
  extra := COALESCE(string_to_array(edit.norm_types(p_extra, p_primary), ','), '{}');
  SELECT string_agg(c, '、') INTO bad FROM unnest(extra || p_primary) c
  WHERE NOT EXISTS (SELECT 1 FROM core.feature_type t WHERE t.code = c);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '分類代碼不存在：%', bad;
  END IF;
  -- 整理中、已淘汰的分類不能新加給圖徵（這一筆原本就有的不算，照常存檔；0026）
  SELECT string_agg(t.name_zh, '、') INTO bad
  FROM unnest(extra || p_primary) c
  JOIN core.feature_type t ON t.code = c AND t.state <> 'active'
  WHERE NOT EXISTS (SELECT 1 FROM core.feature_class fc WHERE fc.feature_id = p_id AND fc.type_code = c);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '分類「%」正在整理或已淘汰，請改選其他分類', bad;
  END IF;
  DELETE FROM core.feature_class WHERE feature_id = p_id AND type_code <> p_primary AND NOT (type_code = ANY (extra));
  UPDATE core.feature_class SET is_primary = false WHERE feature_id = p_id AND is_primary AND type_code <> p_primary;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (p_id, p_primary, true)
  ON CONFLICT (feature_id, type_code) DO UPDATE SET is_primary = true WHERE NOT core.feature_class.is_primary;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary)
  SELECT p_id, c, false FROM unnest(extra) c
  ON CONFLICT (feature_id, type_code) DO NOTHING;
END
$$;

-- 線的形狀檢查：轉成 3826、必須是線、長度大於 0；存成 MultiLineString（與匯入的一致）
CREATE OR REPLACE FUNCTION edit.check_line(p_geom geometry, p_what text) RETURNS geometry
LANGUAGE plpgsql AS $$
DECLARE ng geometry := edit.to_3826(p_geom);
BEGIN
  IF ng IS NULL OR GeometryType(ng) NOT IN ('LINESTRING', 'MULTILINESTRING') THEN
    RAISE EXCEPTION '%的形狀必須是線', p_what;
  END IF;
  IF ST_IsEmpty(ng) OR ST_Length(ng) = 0 THEN
    RAISE EXCEPTION '%的線至少要兩個不同的點', p_what;
  END IF;
  RETURN ST_Multi(ng);
END
$$;

-- 形狀的版本號（core.geom.version，t10_touch 維護）：上鎖後比對；訊息含「已被其他人修改」，後端轉成 409
CREATE OR REPLACE FUNCTION edit.check_geom_version(p_gid bigint, p_base integer) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v integer;
BEGIN
  IF p_base IS NULL THEN
    RAISE EXCEPTION '缺少 base_version（編輯前讀到的版本號）；請重新載入後再編輯';
  END IF;
  SELECT version INTO v FROM core.geom WHERE id = p_gid FOR NO KEY UPDATE;
  IF v IS DISTINCT FROM p_base THEN
    RAISE EXCEPTION '這個形狀已被其他人修改（目前版本 %，你編輯的是版本 %），請重新載入後再編輯', v, p_base;
  END IF;
END
$$;

-- 改形狀之後更新圖徵的最後修改者與時間，不加圖徵的版本號（0045 的 fgis.touch_feature；屬性與形狀各自比對版本號）
CREATE OR REPLACE FUNCTION edit.touch_feature(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('fgis.touch_feature', p_id::text, true);
  UPDATE core.feature SET updated_at = now() WHERE id = p_id;
  PERFORM set_config('fgis.touch_feature', '', true);
END
$$;

-- 新增水系的線、面（人工數化）
CREATE OR REPLACE FUNCTION edit.add_water_geom(p_id bigint, p_role text, p_geom geometry) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE gid bigint;
BEGIN
  INSERT INTO core.geom (geom, method_code)
  VALUES (CASE WHEN p_role = 'centerline' THEN edit.check_line(p_geom, '水系') ELSE ST_Multi(edit.check_area(p_geom, '水系')) END, 'manual_digitize')
  RETURNING id INTO gid;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (p_id, gid, p_role);
  RETURN gid;
END
$$;

-- ============================================================
-- 3. edit.water：水系的屬性；新增時畫線或面
-- ============================================================
CREATE OR REPLACE VIEW edit.water AS
SELECT
  f.id,
  f.name,
  sn.short_name,
  pc.type_code,
  sc.extra_types,
  f.status,
  ln.n_lines,                                     -- 有幾條線、幾個面（只讀；編輯頁顯示）
  ln.n_areas,
  f.version,
  NULL::integer  AS base_version,                 -- 更新時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  f.rep_point    AS geom,                         -- 代表點（範圍查詢用）
  NULL::geometry AS new_line,                     -- 新增時畫的線、面（只寫；之後改形狀用 edit.water_line、edit.water_area）
  NULL::geometry AS new_area
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'WTR' OR pc.type_code LIKE 'WTR.%')
LEFT JOIN LATERAL (
  SELECT string_agg(c.type_code, ',' ORDER BY c.type_code) AS extra_types
  FROM core.feature_class c WHERE c.feature_id = f.id AND NOT c.is_primary
) sc ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = f.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN LATERAL (
  SELECT count(*) FILTER (WHERE fg.role = 'centerline')::int AS n_lines, count(*) FILTER (WHERE fg.role = 'surface')::int AS n_areas
  FROM core.feature_geom fg WHERE fg.feature_id = f.id
) ln ON true
WHERE f.status <> 'merged';

CREATE OR REPLACE FUNCTION edit.trg_water() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  fid     bigint;
  v0      integer;
  changed boolean := false;
  nm      text;
  et      date;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    IF NEW.new_line IS NULL AND NEW.new_area IS NULL THEN
      RAISE EXCEPTION '請在地圖上畫出水系的線或面';
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN core.today_tw() END;
    INSERT INTO core.feature (name, status, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'), et, CASE WHEN et IS NOT NULL THEN 'D' END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    PERFORM edit.set_classes_main(fid, 'WTR', '水系', NEW.type_code, NEW.extra_types);
    PERFORM edit.set_short_name(fid, NULL, NEW.short_name);
    IF NEW.new_line IS NOT NULL THEN
      PERFORM edit.add_water_geom(fid, 'centerline', NEW.new_line);
    END IF;
    IF NEW.new_area IS NOT NULL THEN
      PERFORM edit.add_water_geom(fid, 'surface', NEW.new_area);
    END IF;
    NEW.id := fid;
    NEW.version := (SELECT version FROM core.feature WHERE id = fid);
    RETURN NEW;
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改為已消失；已不顯示的不能再刪（同建物）
    PERFORM edit.check_status('demolished', OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    et := core.today_tw();
    UPDATE core.feature SET status = 'demolished', exist_to = COALESCE(exist_to, et),
                            exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
    WHERE id = fid;
    RETURN OLD;
  END IF;

  -- UPDATE
  PERFORM edit.check_version(fid, NEW.base_version);
  IF NEW.id IS DISTINCT FROM OLD.id THEN
    RAISE EXCEPTION 'id 不可修改';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM edit.check_status(NEW.status, OLD.status);
  END IF;
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  UPDATE core.feature
  SET name = nm,
      status = NEW.status,
      exist_to = CASE WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN COALESCE(exist_to, core.today_tw())
                      WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN NULL
                      ELSE exist_to END,
      exist_to_prec = CASE WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN COALESCE(exist_to_prec, 'D')
                           WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN NULL
                           ELSE exist_to_prec END
  WHERE id = fid;
  changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;
  IF btrim(NEW.type_code) IS DISTINCT FROM OLD.type_code
     OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN
    PERFORM edit.set_classes_main(fid, 'WTR', '水系', NEW.type_code, NEW.extra_types);
    changed := true;
  END IF;
  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
  -- 給沒有線（或沒有面）的水系加一條線、一個面（例如只有中心線的河補上河道面）
  IF NEW.new_line IS NOT NULL THEN
    PERFORM edit.add_water_geom(fid, 'centerline', NEW.new_line);
    changed := true;
  END IF;
  IF NEW.new_area IS NOT NULL THEN
    PERFORM edit.add_water_geom(fid, 'surface', NEW.new_area);
    changed := true;
  END IF;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.water;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.water
  FOR EACH ROW EXECUTE FUNCTION edit.trg_water();

-- ============================================================
-- 4. edit.water_line、edit.water_area：水系的形狀（id＝core.geom 的 id）。只改形狀，其他欄位只讀
--    從 core.feature_geom 出發：範圍查詢用得到 core.geom 的空間索引
-- ============================================================
CREATE OR REPLACE VIEW edit.water_line AS
SELECT g.id, fg.feature_id, f.name, pc.type_code, f.status,
       g.version, NULL::integer AS base_version, g.updated_at, g.updated_by, g.source_code, g.method_code, g.geom
FROM core.feature_geom fg
JOIN core.geom g ON g.id = fg.geom_id
JOIN core.feature f ON f.id = fg.feature_id
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'WTR' OR pc.type_code LIKE 'WTR.%')
WHERE fg.role = 'centerline' AND f.status <> 'merged';

CREATE OR REPLACE VIEW edit.water_area AS
SELECT g.id, fg.feature_id, f.name, pc.type_code, f.status,
       g.version, NULL::integer AS base_version, g.updated_at, g.updated_by, g.source_code, g.method_code, g.geom
FROM core.feature_geom fg
JOIN core.geom g ON g.id = fg.geom_id
JOIN core.feature f ON f.id = fg.feature_id
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'WTR' OR pc.type_code LIKE 'WTR.%')
WHERE fg.role = 'surface' AND f.status <> 'merged';

-- 兩個 view 共用：TG_ARGV[0] 是角色（centerline／surface）
CREATE OR REPLACE FUNCTION edit.trg_water_geom() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  role text := TG_ARGV[0];
  ng   geometry;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    RAISE EXCEPTION '要加線或面，請在水系的屬性那邊畫（或在線上「加一段」、在面上「加一塊」）';
  END IF;
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION '要拿掉一段或一塊，請用「刪一段」「刪一塊」；整筆不要了請把水系改為已消失';
  END IF;
  PERFORM edit.check_geom_version(OLD.id, NEW.base_version);
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.feature_id IS DISTINCT FROM OLD.feature_id THEN
    RAISE EXCEPTION 'id 不可修改';
  END IF;
  -- 只改形狀；名稱、分類、狀態在 edit.water 改（這裡的其他欄位不理會）
  ng := CASE WHEN role = 'centerline' THEN edit.check_line(NEW.geom, '水系') ELSE ST_Multi(edit.check_area(NEW.geom, '水系')) END;
  IF NOT edit.geom_moved(OLD.geom, ng) THEN
    RETURN NEW;
  END IF;
  UPDATE core.geom SET geom = ng, method_code = 'manual_digitize' WHERE id = OLD.id;
  PERFORM edit.touch_feature(OLD.feature_id);
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.water_line;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.water_line
  FOR EACH ROW EXECUTE FUNCTION edit.trg_water_geom('centerline');
DROP TRIGGER IF EXISTS t10_edit ON edit.water_area;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.water_area
  FOR EACH ROW EXECUTE FUNCTION edit.trg_water_geom('surface');

-- ============================================================
-- 5. 合併兩筆水系（使用者選「沿用地標的合併」）：被合併的改為已合併、名稱存成別名、外部識別碼搬過去，
--    與地標不同的是線、面也搬到保留的那筆（記在合併紀錄，解除合併時搬回）。兩筆都比對版本號
-- ============================================================
CREATE OR REPLACE FUNCTION edit.merge_water(p_keep bigint, p_drop bigint, p_keep_base integer, p_drop_base integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  today  date := core.today_tw();
  kname  text;
  d      core.feature%ROWTYPE;
  a_name bigint[];
  m_ext  jsonb;
  m_geom bigint[];
  e1     bigint[];
  mi     bigint;
BEGIN
  PERFORM edit.require_actor();
  IF p_keep IS NULL OR p_drop IS NULL OR p_keep = p_drop THEN
    RAISE EXCEPTION '請選兩筆不同的水系合併';
  END IF;
  IF NOT core.is_water(p_keep) OR NOT core.is_water(p_drop) THEN
    RAISE EXCEPTION '只有水系能和水系合併';
  END IF;
  -- 依 id 順序上鎖（同地標合併）
  PERFORM edit.check_version(LEAST(p_keep, p_drop), CASE WHEN p_keep < p_drop THEN p_keep_base ELSE p_drop_base END);
  PERFORM edit.check_version(GREATEST(p_keep, p_drop), CASE WHEN p_keep < p_drop THEN p_drop_base ELSE p_keep_base END);
  IF EXISTS (SELECT 1 FROM core.feature WHERE id IN (p_keep, p_drop) AND status = 'merged') THEN
    RAISE EXCEPTION '其中一筆已經被合併過';
  END IF;
  SELECT * INTO d FROM core.feature WHERE id = p_drop;

  -- 1. 名稱：被合併者的名稱存成保留者的別名，其他名稱也搬過去（同地標合併）
  SELECT name INTO kname FROM core.feature WHERE id = p_keep;
  WITH ins AS (
    INSERT INTO core.feature_name (feature_id, name, name_type, lang, valid_from, valid_to)
    SELECT DISTINCT p_keep, nm.name, nm.name_type, nm.lang, nm.valid_from, nm.valid_to
    FROM (
      SELECT f.name, 'alias'::text AS name_type, NULL::text AS lang, NULL::date AS valid_from, NULL::date AS valid_to
      FROM core.feature f WHERE f.id = p_drop AND f.name IS NOT NULL
      UNION ALL
      SELECT n.name, CASE WHEN n.name_type = 'short' THEN 'alias' ELSE n.name_type END, n.lang, n.valid_from, n.valid_to
      FROM core.feature_name n WHERE n.feature_id = p_drop
    ) nm
    WHERE nm.name IS DISTINCT FROM kname
      AND NOT EXISTS (SELECT 1 FROM core.feature_name k WHERE k.feature_id = p_keep AND k.name = nm.name AND k.name_type = nm.name_type)
    RETURNING id
  ) SELECT COALESCE(array_agg(id), '{}') INTO a_name FROM ins;

  -- 2. 外部識別碼：重新匯入時兩個來源都對得回保留者
  WITH u AS (
    UPDATE core.external_id SET feature_id = p_keep WHERE feature_id = p_drop
    RETURNING scheme, external_id, source_code
  ) SELECT COALESCE(jsonb_agg(jsonb_build_array(scheme, external_id, source_code)), '[]') INTO m_ext FROM u;

  -- 3. 線、面搬到保留者（形狀本身不動，只換連結）
  WITH u AS (
    UPDATE core.feature_geom SET feature_id = p_keep
    WHERE feature_id = p_drop AND role IN ('centerline', 'surface')
    RETURNING geom_id
  ) SELECT COALESCE(array_agg(geom_id ORDER BY geom_id), '{}') INTO m_geom FROM u;

  -- 4. 關聯：被合併者自己的關係結束；建立「合併至」
  WITH u AS (
    UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
    WHERE (from_feature = p_drop OR (from_feature = p_keep AND to_feature = p_drop)) AND rel_type <> 'merged_into' AND valid_to IS NULL
    RETURNING id
  ) SELECT COALESCE(array_agg(id), '{}') INTO e1 FROM u;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (p_drop, p_keep, 'merged_into', today, 'confirmed')
  RETURNING id INTO mi;

  -- 5. 被合併者：已合併，填結束日期
  UPDATE core.feature SET status = 'merged', exist_to = COALESCE(exist_to, today),
                          exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
  WHERE id = p_drop;
  PERFORM edit.bump_version(p_keep);

  -- 6. 合併紀錄（解除合併用）
  INSERT INTO core.merge_record (keep_id, drop_id, merged_by, drop_status, drop_exist_to, drop_exist_to_prec,
                                 added_classes, added_name_ids, moved_external, moved_parts, ended_relation_ids, merged_into_id, moved_geom_ids)
  VALUES (p_keep, p_drop, core.current_actor(), d.status, d.exist_to, d.exist_to_prec,
          '{}', a_name, m_ext, '{}', e1, mi, m_geom);
END
$$;

-- ============================================================
-- 6. 拆開一筆水系（使用者選「選要拆出去的段或塊，其餘不動」）。
--    p_take：[{"geomId": 形狀 id, "version": 編輯前讀到的形狀版本號, "parts": [第幾段／第幾塊（1 起算）],
--              "geometry": 先在頂點切斷過的整個形狀（GeoJSON，經緯度；沒切就不給）}]
--    同一個形狀的段全部拿走：連結整個搬給新的一筆；只拿一部分：原本的形狀留下其餘，拿走的另存一個新形狀
--    （來源沿用原本的，建置方式記為人工數化）。原本的一筆至少要留一個形狀。回傳新的一筆的 id
-- ============================================================
CREATE OR REPLACE FUNCTION edit.split_water(p_id bigint, p_base integer, p_take jsonb)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  f      core.feature%ROWTYPE;
  nid    bigint;
  item   jsonb;
  gid    bigint;
  grole  text;
  g      core.geom%ROWTYPE;
  cur    geometry;
  n      integer;
  parts  integer[];
  take   geometry;
  rest   geometry;
  ngid   bigint;
  moved  integer := 0;
BEGIN
  PERFORM edit.require_actor();
  IF NOT core.is_water(p_id) THEN
    RAISE EXCEPTION '只有水系能用「拆開」';
  END IF;
  PERFORM edit.check_version(p_id, p_base);
  SELECT * INTO f FROM core.feature WHERE id = p_id;
  IF f.status = 'merged' THEN
    RAISE EXCEPTION '這一筆已經被合併，不能拆開';
  END IF;
  IF p_take IS NULL OR jsonb_typeof(p_take) <> 'array' OR jsonb_array_length(p_take) = 0 THEN
    RAISE EXCEPTION '請在地圖上點要拆出去的線段或面塊';
  END IF;

  -- 新的一筆：名稱、分類、狀態、存在時間複製原本的（使用者決定：先複製再改）
  INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec)
  VALUES (f.name, f.status, f.exist_from, f.exist_from_prec, f.exist_to, f.exist_to_prec)
  RETURNING id INTO nid;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary)
  SELECT nid, type_code, is_primary FROM core.feature_class WHERE feature_id = p_id;

  FOR item IN SELECT * FROM jsonb_array_elements(p_take) LOOP
    gid := (item ->> 'geomId')::bigint;
    SELECT fg.role INTO grole FROM core.feature_geom fg
    WHERE fg.feature_id = p_id AND fg.geom_id = gid AND fg.role IN ('centerline', 'surface');
    IF grole IS NULL THEN
      RAISE EXCEPTION '形狀 % 不是這筆水系的線或面', gid;
    END IF;
    PERFORM edit.check_geom_version(gid, (item ->> 'version')::integer);
    SELECT * INTO g FROM core.geom WHERE id = gid;
    cur := g.geom;
    IF item ? 'geometry' AND item -> 'geometry' <> 'null'::jsonb THEN
      cur := ST_Transform(ST_SetSRID(ST_Force2D(ST_GeomFromGeoJSON(item ->> 'geometry')), 4326), 3826);
      cur := CASE WHEN grole = 'centerline' THEN edit.check_line(cur, '水系') ELSE ST_Multi(edit.check_area(cur, '水系')) END;
    END IF;
    cur := ST_Multi(cur);
    n := ST_NumGeometries(cur);
    SELECT array_agg(DISTINCT x ORDER BY x) INTO parts
    FROM jsonb_array_elements_text(COALESCE(item -> 'parts', '[]')) j(v), LATERAL (SELECT j.v::integer AS x) c;
    IF parts IS NULL OR parts[1] < 1 OR parts[array_upper(parts, 1)] > n THEN
      RAISE EXCEPTION '形狀 % 的段（塊）編號不對（共 % 段）', gid, n;
    END IF;
    IF cardinality(parts) = n THEN
      -- 全部拿走：連結整個搬過去（有切斷時先存切斷後的形狀）
      IF edit.geom_moved(g.geom, cur) THEN
        UPDATE core.geom SET geom = cur, method_code = 'manual_digitize' WHERE id = gid;
      END IF;
      UPDATE core.feature_geom SET feature_id = nid WHERE feature_id = p_id AND geom_id = gid;
    ELSE
      SELECT ST_Multi(ST_Collect(ST_GeometryN(cur, i) ORDER BY i)) INTO take FROM unnest(parts) i;
      SELECT ST_Multi(ST_Collect(ST_GeometryN(cur, i) ORDER BY i)) INTO rest
      FROM generate_series(1, n) i WHERE NOT (i = ANY (parts));
      UPDATE core.geom SET geom = rest, method_code = 'manual_digitize' WHERE id = gid;
      INSERT INTO core.geom (geom, source_code, method_code) VALUES (take, g.source_code, 'manual_digitize') RETURNING id INTO ngid;
      INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (nid, ngid, grole);
    END IF;
    moved := moved + 1;
  END LOOP;

  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND role IN ('centerline', 'surface')) THEN
    RAISE EXCEPTION '全部都拆出去了，原本那一筆會沒有形狀：要改名稱或分類，直接改原本那一筆';
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (nid, p_id, 'split_from', core.today_tw(), 'confirmed');
  PERFORM edit.bump_version(p_id);
  RETURN nid;
END
$$;

-- ============================================================
-- 7. 解除合併（地標、水系共用）：水系合併時搬過去的線、面搬回
-- ============================================================
CREATE OR REPLACE FUNCTION edit.unmerge_landmarks(p_merge_id bigint, p_keep_base integer)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  r     core.merge_record%ROWTYPE;
  today date := core.today_tw();
  x     bigint;
  g     bigint;
  rel   core.feature_relation%ROWTYPE;
BEGIN
  PERFORM edit.require_actor();
  SELECT * INTO r FROM core.merge_record WHERE id = p_merge_id FOR NO KEY UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION '找不到這次合併（%）', p_merge_id;
  END IF;
  IF r.undone_at IS NOT NULL THEN
    RAISE EXCEPTION '這次合併已經解除過了';
  END IF;
  PERFORM edit.check_version(r.keep_id, p_keep_base);
  IF (SELECT status FROM core.feature WHERE id = r.drop_id FOR NO KEY UPDATE) IS DISTINCT FROM 'merged' THEN
    RAISE EXCEPTION '被合併的那一筆已經不是「已合併」，無法自動解除';
  END IF;

  -- 1. 被合併者恢復原本的狀態；恢復顯示時，它的範圍面不能已被別的地標使用
  UPDATE core.feature SET status = r.drop_status, exist_to = r.drop_exist_to, exist_to_prec = r.drop_exist_to_prec
  WHERE id = r.drop_id;
  IF edit.is_visible(r.drop_status) THEN
    FOR g IN SELECT geom_id FROM core.feature_geom WHERE feature_id = r.drop_id AND role = 'footprint' ORDER BY 1 LOOP
      PERFORM edit.check_face_free(r.drop_id, g);
    END LOOP;
  END IF;
  UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
  WHERE id = r.merged_into_id AND valid_to IS NULL;

  -- 2. 這次加給保留者的分類、名稱拿掉（保留者後來把它改成主分類的不動）
  DELETE FROM core.feature_class WHERE feature_id = r.keep_id AND type_code = ANY (r.added_classes) AND NOT is_primary;
  DELETE FROM core.feature_name WHERE feature_id = r.keep_id AND id = ANY (r.added_name_ids);

  -- 3. 外部識別碼搬回（還在保留者身上的才搬）
  UPDATE core.external_id e SET feature_id = r.drop_id
  FROM jsonb_array_elements(r.moved_external) m
  WHERE e.feature_id = r.keep_id AND e.scheme = m ->> 0 AND e.external_id = m ->> 1 AND e.source_code = m ->> 2;

  -- 3b. 0047：水系合併時搬給保留者的線、面搬回（還在保留者身上的才搬；地標合併不搬形狀，這一步沒有東西）
  UPDATE core.feature_geom SET feature_id = r.drop_id
  WHERE feature_id = r.keep_id AND geom_id = ANY (r.moved_geom_ids);

  -- 4. 設施分區改回屬於被合併者（還屬於保留者的才改）
  FOREACH x IN ARRAY r.moved_parts LOOP
    UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
    WHERE from_feature = x AND to_feature = r.keep_id AND rel_type = 'part_of' AND valid_to IS NULL;
    IF FOUND THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
      VALUES (x, r.drop_id, 'part_of', today, 'confirmed');
      PERFORM edit.bump_version(x);
    END IF;
  END LOOP;

  -- 5. 合併時結束的關係重新建立（對象仍在使用中、目前沒有同樣的有效關係才建）
  FOR rel IN SELECT * FROM core.feature_relation WHERE id = ANY (r.ended_relation_ids) ORDER BY id LOOP
    IF edit.is_visible((SELECT status FROM core.feature WHERE id = rel.to_feature))
       AND NOT EXISTS (SELECT 1 FROM core.feature_relation
                       WHERE from_feature = rel.from_feature AND to_feature = rel.to_feature AND rel_type = rel.rel_type AND valid_to IS NULL) THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status, evidence)
      VALUES (rel.from_feature, rel.to_feature, rel.rel_type, today, rel.review_status, rel.evidence);
    END IF;
  END LOOP;

  UPDATE core.merge_record SET undone_at = now(), undone_by = core.current_actor() WHERE id = p_merge_id;
  PERFORM edit.bump_face_sharers(r.drop_id);   -- 被合併者的範圍面回到地標（H-1）
  PERFORM edit.bump_version(r.keep_id);
  PERFORM edit.bump_version(r.drop_id);
  RETURN r.drop_id;
END
$$;


-- ============================================================
-- 8. 選單：水系的分類
-- ============================================================
CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),
                'allowsSite', 'site' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),   -- 0046
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')),
    -- 0047：水系的分類（編輯頁新增、修改水系時的選單；與地標的 types 同一個形狀）
    'waterTypes', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'WTR' OR t.code LIKE 'WTR.%')),
    -- 房屋型態（0033：是分類；編輯頁的選單）。代碼是臺中市建物資料的房屋型態碼，對照在 TC_BLD_B1B
    'houseTypes', (SELECT jsonb_agg(jsonb_build_object('code', m.external_code, 'name', t.name_zh, 'typeCode', t.code) ORDER BY m.external_code)
                   FROM core.feature_type_mapping m JOIN core.feature_type t ON t.code = m.feature_type_code
                   WHERE m.scheme_code = 'TC_BLD_B1B' AND t.state = 'active'),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code <> 'merged'),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;



-- ============================================================
-- 9. 權限：同其他 edit view 給後端四種權限，不能做的由觸發器擋並說明；新函式不給 PUBLIC（踩過的坑第四節）
-- ============================================================
GRANT SELECT, INSERT, UPDATE, DELETE ON edit.water, edit.water_line, edit.water_area TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.merge_water(bigint, bigint, integer, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.split_water(bigint, integer, jsonb) TO fgis_app;
REVOKE ALL ON FUNCTION core.is_water(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.set_classes_main(bigint, text, text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.check_line(geometry, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.check_geom_version(bigint, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.touch_feature(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.add_water_geom(bigint, text, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.trg_water() FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.trg_water_geom() FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.merge_water(bigint, bigint, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.split_water(bigint, integer, jsonb) FROM PUBLIC;
