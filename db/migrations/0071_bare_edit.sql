-- 0071 沒有幾何的圖徵的編輯（22-4c 第二步 c2；決策紀錄第 32 條；使用者 2026-11-01 決定）
--
-- 1. edit.bare：沒有幾何的圖徵（core.feature.no_geom，0070）的可編輯 view。基本資料、分類跟其他種類一樣（0064 的欄位），沒有形狀；
--    多一欄 n_members（使用中的 Group 子圖徵幾筆，只讀）。geom 永遠是 NULL（後端的通用讀取照樣用）。
--    新增不走 view（INSERT 擋下）：一律用 edit.create_bare（0070；編輯頁的兩個入口都是）。
-- 2. 觸發器 edit.trg_bare：照 edit.trg_water（0064）的更新規則（版本號、狀態、改名留舊名、存在時間、簡稱、分類），去掉形狀與換成面級別。
--    - 主分類可以在任何大類底下（地標、水系、交通…），建物不行（建物一定要有建物面；完整性檢查也擋，這裡先講原因）。
--    - 名稱不能清空（地圖上看不到，靠名稱找；同 edit.create_bare）。
--    - 結束（刪除、改成歇業或已消失）時底下還有使用中的成員就擋，同地標（edit.check_no_active_parts，0062；建物子圖徵不擋）：
--      成員不會跟著結束，要先逐一解除或處理（台灣大道結束了，各路段不一定跟著消失）。刪除改為已消失。
--
-- 改壞開關（冒煙測試檔頭）：bare_insert_ok、bare_building_ok、bare_name_empty_ok、bare_class_one_kind、bare_end_with_members、bare_delete_with_members（第 231 項）。

SET LOCAL fgis.source = 'seed:0071';
SET LOCAL fgis.reason = '0071 沒有幾何的圖徵的編輯（22-4c c2）';

-- ============================================================
-- 1. 可編輯 view
-- ============================================================
CREATE OR REPLACE VIEW edit.bare AS
SELECT
  f.id,
  f.name,
  sn.short_name,
  pc.type_code,
  sc.extra_types,
  f.status,
  mb.n_members,                                   -- 使用中的 Group 子圖徵（只讀；編輯頁顯示）
  f.version,
  NULL::integer  AS base_version,                 -- 更新時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  NULL::geometry AS geom,                         -- 沒有幾何（後端的通用讀取用同一個欄位名稱）
  f.exist_from,
  f.exist_from_prec,
  f.exist_to,
  f.exist_to_prec
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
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
  SELECT count(*)::int AS n_members
  FROM core.feature_relation r JOIN core.v_visible_feature m ON m.id = r.from_feature
  WHERE r.to_feature = f.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
) mb ON true
WHERE f.no_geom AND f.status <> 'merged';

CREATE OR REPLACE FUNCTION edit.trg_bare() RETURNS trigger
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
  et      date;
  etp     char(1);
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    RAISE EXCEPTION '新增沒有幾何的圖徵請用 edit.create_bare（編輯頁的「新增沒有形狀的圖徵」或關係的「新增沒有形狀的上級」）';
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改為已消失；已不顯示的不能再刪（同水系）。底下還有使用中的成員時擋（同地標）
    PERFORM edit.check_status('demolished', OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    PERFORM edit.check_no_active_parts(fid);   -- 刪除時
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
    IF edit.is_visible(OLD.status) AND NOT edit.is_visible(NEW.status) THEN
      PERFORM edit.check_no_active_parts(fid);   -- 改成不顯示的狀態時
    END IF;
  END IF;
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  IF nm IS NULL THEN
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
  tc := NULLIF(btrim(NEW.type_code), '');
  IF tc IS DISTINCT FROM OLD.type_code
     OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN
    IF tc = 'STR.BLD' OR tc LIKE 'STR.BLD.%' THEN
      RAISE EXCEPTION '建物一定要有建物面，沒有幾何的圖徵不能把主分類改成建物';
    END IF;
    -- 主分類在哪一個大類底下都可以：以它自己的大類檢查（分類代碼存在、不是整理中）
    PERFORM edit.set_classes_main(fid, split_part(COALESCE(tc, ''), '.', 1), '圖徵', tc, NEW.extra_types);
    changed := true;
  END IF;
  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.bare
  FOR EACH ROW EXECUTE FUNCTION edit.trg_bare();

REVOKE ALL ON FUNCTION edit.trg_bare() FROM PUBLIC;
GRANT SELECT, UPDATE, DELETE ON edit.bare TO fgis_app;
