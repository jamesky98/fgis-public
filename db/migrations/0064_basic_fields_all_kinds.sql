-- 0064 22-4a 第三步（a3）：基本資料所有種類都一樣（決策紀錄第 26 條 2026-10-29「a3 的做法」，使用者決定）
--
-- 編輯頁四種面板合成一個，第 1 區「基本資料」都是名稱、簡稱、狀態、存在時間。原本：
-- 1. edit.building 沒有簡稱與存在時間 → 加 short_name、exist_from、exist_from_prec、exist_to、exist_to_prec（加在最後；CREATE OR REPLACE VIEW 只能往後加）。
-- 2. edit.water 沒有存在時間 → 加 exist_from…exist_to_prec。
-- 3. edit.trg_building、edit.trg_water：新增與修改時寫存在時間，規則照 edit.trg_landmark（0058）——開始照表單；
--    歇業、已消失時結束日期沒填就補今天，重新使用時清掉；精確度沒給時沿用原本的（日期沒改）或「日」。建物另外寫簡稱（edit.set_short_name）。
--    後端沒送這幾欄時，view 的 UPDATE 帶的是原值，等於沒改（部署順序前後都安全）。
--
-- 本體複製自：edit.building、edit.trg_building（0055）、edit.water、edit.trg_water（0052），只改註明 0064 的地方。
-- 改壞開關（冒煙測試檔頭）：building_short_ignored、building_from_ignored、water_from_ignored、building_close_no_date（第 221 項）。

SET LOCAL fgis.source = 'seed:0064';
SET LOCAL fgis.reason = '0064 基本資料一致：建物的簡稱與存在時間、水系的存在時間（決策紀錄第 26 條）';

-- ============================================================
-- 1. 建物
-- ============================================================
CREATE OR REPLACE VIEW edit.building AS
SELECT
  f.id,
  f.name,
  hm.external_code                               AS house_type,   -- 0033：房屋型態是分類（臺中市代碼；棚架沒有）
  pc.attrs ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure') AS structure,
  (pc.attrs ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'))::int AS floors_above,
  f.status,
  sh.shared_by,                                   -- 共用這個形狀的其他圖徵（只讀；改形狀前提示）
  f.version,
  NULL::integer                                  AS base_version,   -- 更新時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  g.geom,
  pc.type_code,                                  -- 0054：建物的分類（可改；棚架從這裡選）
  sn.short_name,
  -- 0064：基本資料所有種類都一樣（決策紀錄第 26 條「a3 的做法」）：存在時間（加在最後，欄位順序不能動）
  f.exist_from,
  f.exist_from_prec,
  f.exist_to,
  f.exist_to_prec
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'STR.BLD' OR pc.type_code LIKE 'STR.BLD.%')
-- 0054：建物面＝有效分類是建物的 footprint（主分類是建物的圖徵恰好一個）
JOIN core.feature_geom fg ON fg.feature_id = f.id AND fg.role = 'footprint'
                         AND (COALESCE(fg.type_code, pc.type_code) = 'STR.BLD' OR COALESCE(fg.type_code, pc.type_code) LIKE 'STR.BLD.%')
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.feature_type_mapping hm ON hm.scheme_code = 'TC_BLD_B1B' AND hm.feature_type_code = pc.type_code
LEFT JOIN LATERAL (
  SELECT string_agg(COALESCE(x.name, '#' || x.id), '、' ORDER BY x.id) AS shared_by
  FROM core.feature_geom o JOIN core.feature x ON x.id = o.feature_id
  WHERE o.geom_id = g.id AND o.feature_id <> f.id
) sh ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = f.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
WHERE f.status <> 'merged';

CREATE OR REPLACE FUNCTION edit.trg_building() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  fid     bigint;
  gid     bigint;
  v0      integer;
  changed boolean := false;
  nm      text;
  ng      geometry;
  patch   jsonb := '{}';
  et      date;
  etp     char(1);                               -- 0064
  nt      text;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    ng := edit.to_3826(NEW.geom);
    IF ng IS NULL OR GeometryType(ng) NOT IN ('POLYGON', 'MULTIPOLYGON') THEN
      RAISE EXCEPTION '請在地圖上畫出建物的形狀（面）';
    END IF;
    IF NOT ST_IsValid(ng) THEN
      RAISE EXCEPTION '形狀無效：%（請修正後再存）', ST_IsValidReason(ng);
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    -- 0064：存在時間照表單（歇業、已消失沒填結束日期就補今天，同 edit.trg_landmark）
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN COALESCE(NEW.exist_to, core.today_tw()) ELSE NEW.exist_to END;
    INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            NEW.exist_from, CASE WHEN NEW.exist_from IS NOT NULL THEN COALESCE(NEW.exist_from_prec, 'D') END,
            et,             CASE WHEN et IS NOT NULL THEN COALESCE(NEW.exist_to_prec, 'D') END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    PERFORM edit.set_short_name(fid, NULL, NEW.short_name);   -- 0064
    -- 建物的分類（0054：type_code；沒給就照臺中市的房屋型態碼，0033）：沒填的留在「建物」
    -- 0044：結構、地上樓層是「建物」的屬性欄位，值存在主分類那一列（觸發器 t05_attrs 檢查代碼表與範圍）
    nt := CASE WHEN NULLIF(btrim(NEW.type_code), '') IS NOT NULL THEN core.building_type_class(NEW.type_code)
               ELSE core.house_type_class(NEW.house_type) END;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary, attrs)
    VALUES (fid, nt, true,
            jsonb_strip_nulls(jsonb_build_object((SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure'), NULLIF(btrim(NEW.structure), ''), (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'), NEW.floors_above)));
    INSERT INTO core.geom (geom, method_code) VALUES (ng, 'manual_digitize') RETURNING id INTO gid;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fid, gid, 'footprint');
    NEW.id := fid;
    NEW.version := (SELECT version FROM core.feature WHERE id = fid);
    RETURN NEW;
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改為已消失；還有營業中的地標在裡面就擋下；已不顯示的不能再刪（審查 M-3）
    PERFORM edit.check_status('demolished', OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    PERFORM edit.check_building_free(fid);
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
  gid := core.building_footprint(fid);
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    PERFORM edit.check_building_free(fid);
  END IF;
  -- 屬性：只動改了的鍵，與名稱、狀態在同一條 UPDATE 內合併（版本號只 +1；不讀出整份再寫回，CLAUDE.md 第二節）
  -- 建物的分類（0054：type_code；只改 house_type 時照臺中市代碼對照，0033）：改主分類，不寫屬性
  IF NEW.type_code IS DISTINCT FROM OLD.type_code THEN
    IF NEW.house_type IS DISTINCT FROM OLD.house_type
       AND core.house_type_class(NEW.house_type) IS DISTINCT FROM core.building_type_class(NEW.type_code) THEN
      RAISE EXCEPTION '建物的分類與房屋型態不一致（%、%）：請只改其中一個', NEW.type_code, NEW.house_type;
    END IF;
    nt := core.building_type_class(NEW.type_code);
  ELSIF NEW.house_type IS DISTINCT FROM OLD.house_type THEN
    nt := core.house_type_class(NEW.house_type);
  END IF;
  IF nt IS NOT NULL AND nt IS DISTINCT FROM OLD.type_code THEN
    UPDATE core.feature_class SET type_code = nt
    WHERE feature_id = fid AND is_primary;
    changed := true;
  END IF;
  -- 0044：結構、地上樓層改寫主分類那一列的屬性（null＝清除）；只動改了的鍵，在一條 UPDATE 內合併
  IF NEW.structure IS DISTINCT FROM OLD.structure THEN
    patch := patch || jsonb_build_object((SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure'), NULLIF(btrim(NEW.structure), ''));
  END IF;
  IF NEW.floors_above IS DISTINCT FROM OLD.floors_above THEN
    patch := patch || jsonb_build_object((SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'), NEW.floors_above);
  END IF;
  IF patch <> '{}' THEN
    UPDATE core.feature_class SET attrs = attrs || patch WHERE feature_id = fid AND is_primary;
    changed := true;
  END IF;
  -- 0064：結束日期（同 edit.trg_landmark）
  et := NEW.exist_to;
  etp := CASE WHEN NEW.exist_to IS NULL THEN NULL
              ELSE COALESCE(NEW.exist_to_prec, CASE WHEN NEW.exist_to IS NOT DISTINCT FROM OLD.exist_to THEN OLD.exist_to_prec END, 'D') END;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    et := COALESCE(et, core.today_tw());
    etp := COALESCE(etp, 'D');
  ELSIF NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN
    et := NULL;
    etp := NULL;
  END IF;
  UPDATE core.feature
  SET name = nm,
      status = NEW.status,
      -- 0064：存在時間照地標的規則（0058 edit.trg_landmark）：開始照表單；結束日期歇業、已消失時沒填就補今天，重新使用時清掉
      exist_from = NEW.exist_from,
      exist_from_prec = CASE WHEN NEW.exist_from IS NULL THEN NULL
                             ELSE COALESCE(NEW.exist_from_prec, CASE WHEN NEW.exist_from IS NOT DISTINCT FROM OLD.exist_from THEN OLD.exist_from_prec END, 'D') END,
      exist_to = et,
      exist_to_prec = etp
  WHERE id = fid;
  changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;
  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;   -- 0064
  -- 形狀（0055 起建物面不再與地標共用；以形狀為單位的其他共用照舊）
  IF edit.geom_moved(OLD.geom, NEW.geom) THEN
    ng := edit.to_3826(NEW.geom);
    IF GeometryType(ng) NOT IN ('POLYGON', 'MULTIPOLYGON') THEN
      RAISE EXCEPTION '建物的形狀必須是面';
    END IF;
    IF NOT ST_IsValid(ng) THEN
      RAISE EXCEPTION '形狀無效：%（請修正後再存）', ST_IsValidReason(ng);
    END IF;
    UPDATE core.geom SET geom = ng, method_code = 'manual_digitize' WHERE id = gid;
    PERFORM edit.bump_sharers(gid, fid);   -- 只有範圍面的地標，代表點跟著動（H-1）
    changed := true;
  END IF;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

-- ============================================================
-- 2. 水系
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
  NULL::geometry AS new_area,
  f.shape_zoom,                                   -- 0052：手動指定的換成面級別（NULL＝自動）
  sz.auto_zoom   AS shape_zoom_auto,              -- 依寬度算的（只讀；沒有中心線或沒有面時 NULL）
  round(sz.width_m::numeric, 1)::double precision AS shape_width_m,
  -- 0064：基本資料所有種類都一樣（決策紀錄第 26 條「a3 的做法」）：存在時間（加在最後，欄位順序不能動）
  f.exist_from,
  f.exist_from_prec,
  f.exist_to,
  f.exist_to_prec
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
LEFT JOIN core.v_shape_zoom sz ON sz.feature_id = f.id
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
  etp     char(1);                               -- 0064
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    IF NEW.new_line IS NULL AND NEW.new_area IS NULL THEN
      RAISE EXCEPTION '請在地圖上畫出水系的線或面';
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    -- 0064：存在時間照表單（歇業、已消失沒填結束日期就補今天，同 edit.trg_landmark）
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN COALESCE(NEW.exist_to, core.today_tw()) ELSE NEW.exist_to END;
    INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            NEW.exist_from, CASE WHEN NEW.exist_from IS NOT NULL THEN COALESCE(NEW.exist_from_prec, 'D') END,
            et,             CASE WHEN et IS NOT NULL THEN COALESCE(NEW.exist_to_prec, 'D') END)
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
  -- 0064：結束日期（同 edit.trg_landmark）
  et := NEW.exist_to;
  etp := CASE WHEN NEW.exist_to IS NULL THEN NULL
              ELSE COALESCE(NEW.exist_to_prec, CASE WHEN NEW.exist_to IS NOT DISTINCT FROM OLD.exist_to THEN OLD.exist_to_prec END, 'D') END;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    et := COALESCE(et, core.today_tw());
    etp := COALESCE(etp, 'D');
  ELSIF NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN
    et := NULL;
    etp := NULL;
  END IF;
  UPDATE core.feature
  SET name = nm,
      status = NEW.status,
      -- 0064：存在時間照地標的規則（0058 edit.trg_landmark）：開始照表單；結束日期歇業、已消失時沒填就補今天，重新使用時清掉
      exist_from = NEW.exist_from,
      exist_from_prec = CASE WHEN NEW.exist_from IS NULL THEN NULL
                             ELSE COALESCE(NEW.exist_from_prec, CASE WHEN NEW.exist_from IS NOT DISTINCT FROM OLD.exist_from THEN OLD.exist_from_prec END, 'D') END,
      exist_to = et,
      exist_to_prec = etp
  WHERE id = fid;
  changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;
  IF btrim(NEW.type_code) IS DISTINCT FROM OLD.type_code
     OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN
    PERFORM edit.set_classes_main(fid, 'WTR', '水系', NEW.type_code, NEW.extra_types);
    changed := true;
  END IF;
  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
  -- 0052：換成面的級別（手動；NULL＝自動）。面的形狀改了也保留（使用者 2026-10-24）
  IF NEW.shape_zoom IS DISTINCT FROM OLD.shape_zoom THEN
    IF NEW.shape_zoom IS NOT NULL AND NEW.shape_zoom NOT BETWEEN 10 AND 22 THEN
      RAISE EXCEPTION '換成面的級別要在 z10～z22 之間（空白＝依寬度自動算）';
    END IF;
    UPDATE core.feature SET shape_zoom = NEW.shape_zoom WHERE id = fid;
    changed := true;
  END IF;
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
