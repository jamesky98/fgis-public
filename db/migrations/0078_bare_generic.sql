-- 0078 沒有幾何的圖徵改走通用編輯（全面整合 U4b；決策紀錄第 34 條「U4b 開工前的決定」，使用者 2026-11-04）
--
-- 1. edit.generic_ready：沒有幾何的一律可以用通用編輯寫入（不論主要分類；它沒有形狀，不屬於任何圖層）。
-- 2. edit.trg_feature（0074 的本體）加上沒有幾何的規則（原 edit.create_bare、edit.trg_bare，0070、0071）：
--    - 新增：no_geom＝true 時不帶形狀、名稱必填、不能是建物；要同時以 Group 收一筆（關係的「新增沒有形狀的上級」）由後端在同一個交易呼叫 edit.set_group。
--    - 修改：名稱不能清空；主分類可以換到別的主要分類（使用者決定，同 0071），建物除外。
--    - 刪除：照通用規則——結束的狀態依主要分類（使用者決定：地標歇業、其他已消失；0071 原本一律已消失）、有使用中的 Group 子圖徵擋。
-- 3. 拿掉 edit.bare、edit.trg_bare、edit.create_bare。
--
-- 改壞開關（冒煙測試檔頭）：bare_not_generic、bare_new_name_empty_ok、bare_name_empty_ok、bare_building_ok、bare_class_one_kind、
--   bare_end_with_members、bare_delete_with_members（第 230、231 項）。

SET LOCAL fgis.source = 'seed:0078';
SET LOCAL fgis.reason = '0078 沒有幾何的圖徵改走通用編輯（全面整合 U4b，決策紀錄第 34 條）';

-- ============================================================
-- 1. 沒有幾何的一律可以用通用編輯寫入
-- ============================================================
CREATE OR REPLACE FUNCTION edit.generic_ready(p_main text, p_no_geom boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(p_no_geom, false)   -- 改壞開關 bare_not_generic
      OR p_main = 'WTR' OR NOT core.builtin_main(p_main)   -- 改壞開關 water_not_generic、generic_gate_open
$$;
REVOKE ALL ON FUNCTION edit.generic_ready(text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.generic_ready(text, boolean) TO fgis_app;

-- ============================================================
-- 2. edit.feature 的觸發器（0074 的本體，加沒有幾何的規則）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.trg_feature() RETURNS trigger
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
  tc      text;
  mc      text;
  et      date;
  etp     char(1);
  st      text;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    tc := NULLIF(btrim(NEW.type_code), '');
    IF tc IS NULL THEN
      RAISE EXCEPTION '請選擇主分類';
    END IF;
    mc := split_part(tc, '.', 1);
    IF NOT edit.generic_ready(mc, COALESCE(NEW.no_geom, false)) THEN
      RAISE EXCEPTION '「%」還沒改走通用編輯，請用原本的新增（決策紀錄第 34 條）', COALESCE((SELECT name_zh FROM core.feature_type WHERE code = mc), mc);
    END IF;
    IF COALESCE(NEW.no_geom, false) THEN
      -- 0078：沒有幾何的圖徵（原 edit.create_bare，0070）：名稱必填（地圖上看不到，靠名稱找）、不能是建物、不帶形狀
      IF NULLIF(btrim(NEW.name), '') IS NULL THEN   -- 改壞開關 bare_new_name_empty_ok
        RAISE EXCEPTION '請填名稱：沒有幾何的圖徵在地圖上看不到，靠名稱找';
      END IF;
      IF tc = 'STR.BLD' OR tc LIKE 'STR.BLD.%' THEN
        RAISE EXCEPTION '建物一定要有建物面，不能新增沒有幾何的建物';
      END IF;
      IF NEW.new_geom IS NOT NULL OR NEW.new_role IS NOT NULL THEN
        RAISE EXCEPTION '沒有幾何的圖徵不能帶形狀';
      END IF;
    ELSIF NEW.new_geom IS NULL OR NEW.new_role IS NULL THEN
      RAISE EXCEPTION '請在地圖上畫出形狀';
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN COALESCE(NEW.exist_to, core.today_tw()) ELSE NEW.exist_to END;
    INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec, no_geom)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            NEW.exist_from, CASE WHEN NEW.exist_from IS NOT NULL THEN COALESCE(NEW.exist_from_prec, 'D') END,
            et,             CASE WHEN et IS NOT NULL THEN COALESCE(NEW.exist_to_prec, 'D') END,
            COALESCE(NEW.no_geom, false))
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    PERFORM edit.set_classes_main(fid, mc, COALESCE((SELECT name_zh FROM core.feature_type WHERE code = mc), mc), tc, NEW.extra_types);
    PERFORM edit.set_short_name(fid, NULL, NEW.short_name);
    IF NOT COALESCE(NEW.no_geom, false) THEN
      PERFORM edit.add_shape(fid, NEW.new_role, NEW.new_geom);
    END IF;
    NEW.id := fid;
    NEW.version := (SELECT version FROM core.feature WHERE id = fid);
    RETURN NEW;
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  PERFORM edit.require_generic(fid);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改成這個主要分類結束時的狀態（地標歇業、其他已消失）；已不顯示的不能再刪
    st := edit.end_status(OLD.main_code);
    PERFORM edit.check_status(st, OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    PERFORM edit.check_no_active_parts(fid);
    PERFORM edit.check_no_occupants(fid);
    et := core.today_tw();
    UPDATE core.feature SET status = st, exist_to = COALESCE(exist_to, et),
                            exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
    WHERE id = fid;
    PERFORM edit.end_located_in(fid, et);
    RETURN OLD;
  END IF;

  -- UPDATE
  PERFORM edit.check_version(fid, NEW.base_version);
  IF NEW.id IS DISTINCT FROM OLD.id THEN
    RAISE EXCEPTION 'id 不可修改';
  END IF;
  IF NEW.no_geom IS DISTINCT FROM OLD.no_geom THEN
    RAISE EXCEPTION '有沒有幾何不能在這裡改';
  END IF;
  IF NEW.new_geom IS NOT NULL THEN
    RAISE EXCEPTION '要加形狀請新增到 edit.shape';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM edit.check_status(NEW.status, OLD.status);
    IF edit.is_visible(OLD.status) AND NOT edit.is_visible(NEW.status) THEN
      PERFORM edit.check_no_active_parts(fid);
      PERFORM edit.check_no_occupants(fid);
    END IF;
  END IF;
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  IF OLD.no_geom AND nm IS NULL THEN   -- 0078（原 edit.trg_bare，0071）；改壞開關 bare_name_empty_ok
    RAISE EXCEPTION '請填名稱：沒有幾何的圖徵在地圖上看不到，靠名稱找';
  END IF;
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
      exist_from = NEW.exist_from,
      exist_from_prec = CASE WHEN NEW.exist_from IS NULL THEN NULL
                             ELSE COALESCE(NEW.exist_from_prec, CASE WHEN NEW.exist_from IS NOT DISTINCT FROM OLD.exist_from THEN OLD.exist_from_prec END, 'D') END,
      exist_to = et,
      exist_to_prec = etp
  WHERE id = fid;
  changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    PERFORM edit.end_located_in(fid, et);
  END IF;
  tc := NULLIF(btrim(NEW.type_code), '');
  IF tc IS DISTINCT FROM OLD.type_code
     OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN
    IF OLD.no_geom THEN
      -- 0078（使用者 2026-11-04，同 0071）：沒有幾何的可以換到別的主要分類（沒有形狀，不會和圖層衝突）；建物除外
      IF tc = 'STR.BLD' OR tc LIKE 'STR.BLD.%' THEN   -- 改壞開關 bare_building_ok
        RAISE EXCEPTION '建物一定要有建物面，沒有幾何的圖徵不能把主分類改成建物';
      END IF;
      PERFORM edit.set_classes_main(fid, split_part(COALESCE(tc, ''), '.', 1), '圖徵', tc, NEW.extra_types);
    ELSE
      -- 主分類只能在自己的主要分類內改（使用者決定第 5 點）：要換主要分類就另建一筆、再標為重複
      IF split_part(COALESCE(tc, ''), '.', 1) IS DISTINCT FROM OLD.main_code THEN   -- 改壞開關 main_change_ok
        RAISE EXCEPTION '主分類只能在「%」底下改：要換到別的主要分類，請另建一筆再把這筆標為重複',
          COALESCE((SELECT name_zh FROM core.feature_type WHERE code = OLD.main_code), OLD.main_code);
      END IF;
      PERFORM edit.set_classes_main(fid, OLD.main_code, COALESCE((SELECT name_zh FROM core.feature_type WHERE code = OLD.main_code), OLD.main_code),
                                    tc, NEW.extra_types);
    END IF;
    changed := true;
  END IF;
  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
  -- 換成面的級別（0052；同水系）
  IF NEW.shape_zoom IS DISTINCT FROM OLD.shape_zoom THEN
    IF NEW.shape_zoom IS NOT NULL AND NEW.shape_zoom NOT BETWEEN 10 AND 22 THEN
      RAISE EXCEPTION '換成面的級別要在 z10～z22 之間（空白＝依寬度自動算）';
    END IF;
    UPDATE core.feature SET shape_zoom = NEW.shape_zoom WHERE id = fid;
    changed := true;
  END IF;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.feature;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.feature
  FOR EACH ROW EXECUTE FUNCTION edit.trg_feature();

-- ============================================================
-- 3. 拿掉沒有幾何的舊路徑
-- ============================================================
DROP VIEW edit.bare;
DROP FUNCTION edit.trg_bare();
DROP FUNCTION edit.create_bare(text, text, bigint, integer);
