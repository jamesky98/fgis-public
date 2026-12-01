-- 0082 地標、區塊改走通用編輯：資料庫與後端（全面整合 U6a；決策紀錄第 34 條「U6 開工前的決定」，使用者 2026-11-09）
--
-- 1. edit.generic_ready 打開地標（LMK）：edit.feature、edit.shape、0076 的形狀操作都能寫地標。主點、出入口畫在 landmark_point，
--    區塊畫在 landmark_area（core.shape_layer，0077）。編輯頁到 U6b 才改走這裡，在那之前舊的 edit.landmark、edit.site 照舊可以用（U6b 拿掉）。
-- 2. 角色數量規則（使用者決定第 2 點，2026-11-03）：地標主點最多 1 照舊；區塊與其他角色不限（拿掉 0074 的預設）。出入口本來就不限。
-- 3. 坐落於只走關係（使用者決定第 3 點）：edit.feature 多 located_in（坐落於哪一棟建物的圖徵 id；NULL＝沒有）、located_review（確認狀態，只讀）。
--    新增時帶 located_in 就一起建立（使用者 2026-11-09「新增時一起存」）；修改時改 located_in＝換一棟、NULL＝解除（結束關係）。
--    規則同 edit.set_link（0046）的坐落於那一段：只能坐落於使用中的建物；之前否決過的同一對重選＝確認。建物自己不能坐落於建物。
--    存檔即確認自動配對的坐落於（edit.confirm_link，同 edit.trg_landmark）。
-- 4. 坐落於與區塊只能擇一（使用者 2026-11-09「照舊只能擇一」）：設坐落於時有區塊就擋（edit.set_located_in）；
--    加區塊時有坐落於就擋（提交時的完整性檢查 core.check_feature_integrity）。
-- 5. 全部一起歇業（edit.close_with_parts）改經由 edit.feature：每一筆都改成它主要分類結束時的狀態（地標歇業），不再限地標。
-- 6. 建物↔地標範圍的共端點連動預設打開（使用者 2026-11-09）放在 U6b：編輯頁兩邊都改走通用之後才一起生效
--    （U6a 時區塊仍走舊路徑 edit.site，打開的話只有改建物會帶動區塊、改區塊不會帶動建物）。
--
-- 過渡期間（U6a 部署後到 U6b）：只有通用編輯的 API 能替一個地標加第二個區塊；如果有人用 API 加了，舊的 edit.site（一個地標一列）會出現重複列。
--
-- 改壞開關（冒煙測試檔頭）：landmark_not_generic、located_in_ignored、located_any_target、located_with_site_ok、site_with_located_ok、
--   save_no_confirm（第 239 項）。

SET LOCAL fgis.source = 'seed:0082';
SET LOCAL fgis.reason = '0082 地標改走通用編輯（全面整合 U6a，決策紀錄第 34 條）';

-- 現有資料：有區塊又坐落於建物的地標（舊路徑三選一，應該沒有）
DO $$
DECLARE n integer;
BEGIN
  SELECT count(DISTINCT fg.feature_id) INTO n
  FROM core.feature_geom fg
  JOIN core.feature_relation r ON r.from_feature = fg.feature_id AND r.rel_type = 'located_in' AND r.valid_to IS NULL AND r.review_status <> 'rejected'
  WHERE fg.role = 'site';
  IF n > 0 THEN
    RAISE EXCEPTION '0082：有 % 筆圖徵同時有區塊與坐落於，請先決定保留哪一個再套用', n;
  END IF;
END $$;

-- ============================================================
-- 1. 地標改走通用編輯
-- ============================================================
CREATE OR REPLACE FUNCTION edit.generic_ready(p_main text, p_no_geom boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(p_no_geom, false)   -- 改壞開關 bare_not_generic
      OR p_main = 'LMK'   -- 改壞開關 landmark_not_generic
      OR p_main = 'STR'   -- 改壞開關 building_not_generic
      OR p_main = 'WTR' OR NOT core.builtin_main(p_main)   -- 改壞開關 water_not_generic、generic_gate_open
$$;
REVOKE ALL ON FUNCTION edit.generic_ready(text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.generic_ready(text, boolean) TO fgis_app;

-- ============================================================
-- 2. 地標的角色數量：主點最多 1，其他不限
-- ============================================================
DELETE FROM core.type_role_rule WHERE type_code = 'LMK' AND role <> 'anchor';

-- ============================================================
-- 3. 坐落於
-- ============================================================
-- 這一筆坐落於哪一棟（p_bid＝建物的圖徵 id；NULL＝不坐落於任何建物）：回傳有沒有改。呼叫端已比對版本號
CREATE OR REPLACE FUNCTION edit.set_located_in(p_id bigint, p_bid bigint) RETURNS boolean
LANGUAGE plpgsql AS $$
DECLARE changed boolean := false;
BEGIN
  IF p_bid IS NOT NULL THEN
    IF core.is_building(p_id) THEN
      RAISE EXCEPTION '建物不能坐落於建物';
    END IF;
    -- 只能連到使用中的建物；鎖住建物列：同時有人把這棟標成已消失時兩邊排隊（同 edit.set_link，審查 L-3）
    IF NOT core.is_building(p_bid)   -- 改壞開關 located_any_target
       OR NOT edit.is_visible((SELECT status FROM core.feature WHERE id = p_bid FOR NO KEY UPDATE)) THEN
      RAISE EXCEPTION '請指定使用中的建物（建物 % 不存在或已不使用）', p_bid;
    END IF;
    -- 坐落於與區塊只能擇一（使用者 2026-11-09）
    IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND role = 'site') THEN   -- 改壞開關 located_with_site_ok
      RAISE EXCEPTION '這一筆以區塊為範圍，不能再坐落於建物（坐落於與區塊只能擇一）：要坐落於建物，請先拿掉區塊';
    END IF;
  END IF;
  -- 結束不再成立的坐落於（換一棟、或解除）
  UPDATE core.feature_relation SET valid_to = GREATEST(core.today_tw(), COALESCE(valid_from, core.today_tw()))
  WHERE from_feature = p_id AND rel_type = 'located_in' AND valid_to IS NULL
    AND (p_bid IS NULL OR to_feature <> p_bid);
  changed := FOUND;
  IF p_bid IS NOT NULL THEN
    -- 之前被否決（或自動配對待確認）的同一對：編輯者選了它，就是確認（有效中的同一對只能有一筆）
    UPDATE core.feature_relation SET review_status = 'confirmed'
    WHERE from_feature = p_id AND to_feature = p_bid AND rel_type = 'located_in' AND valid_to IS NULL
      AND review_status <> 'confirmed';
    changed := FOUND OR changed;
    IF NOT EXISTS (
         SELECT 1 FROM core.feature_relation
         WHERE from_feature = p_id AND to_feature = p_bid AND rel_type = 'located_in' AND valid_to IS NULL) THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
      VALUES (p_id, p_bid, 'located_in', core.today_tw(), 'confirmed');
      changed := true;
    END IF;
  END IF;
  RETURN changed;
END
$$;
REVOKE ALL ON FUNCTION edit.set_located_in(bigint, bigint) FROM PUBLIC;

-- edit.feature（0077 的本體）最後加坐落於
CREATE OR REPLACE VIEW edit.feature AS
SELECT
  f.id,
  f.name,
  sn.short_name,
  pc.type_code,
  sc.extra_types,
  split_part(pc.type_code, '.', 1)                AS main_code,
  f.status,
  f.no_geom,
  f.exist_from,
  f.exist_from_prec,
  f.exist_to,
  f.exist_to_prec,
  f.shape_zoom,                                    -- 換成面的級別（手動；NULL＝依寬度自動算，0052）
  edit.generic_ready(split_part(pc.type_code, '.', 1), f.no_geom) AS generic,   -- 這一筆可以用通用編輯寫入嗎（只讀）
  ns.n_shapes,                                     -- 形狀幾個（只讀）
  mb.n_members,                                    -- 使用中的 Group 子圖徵幾筆（只讀）
  f.version,
  NULL::integer  AS base_version,                  -- 修改時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  NULL::text     AS new_role,                      -- 新增時的第一個形狀（只寫）
  NULL::geometry AS new_geom,
  edit.end_status(split_part(pc.type_code, '.', 1)) AS end_status,   -- 0075；改壞開關 feature_end_status_fixed
  -- 0077：依寬度算的換成面級別、面寬（只讀；沒有中心線或沒有面時 NULL）
  sz.auto_zoom                                     AS shape_zoom_auto,
  round(sz.width_m::numeric, 1)::double precision  AS shape_width_m,
  -- 0082：坐落於哪一棟建物（圖徵 id；新增、修改時可寫，NULL＝沒有）與確認狀態（auto／pending＝自動配對待確認；只讀）
  li.to_feature                                    AS located_in,
  li.review_status                                 AS located_review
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
LEFT JOIN LATERAL (SELECT count(*)::int AS n_shapes FROM core.feature_geom g WHERE g.feature_id = f.id) ns ON true
LEFT JOIN LATERAL (
  SELECT count(*)::int AS n_members
  FROM core.feature_relation r JOIN core.v_visible_feature m ON m.id = r.from_feature
  WHERE r.to_feature = f.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
) mb ON true
LEFT JOIN core.v_shape_zoom sz ON sz.feature_id = f.id
LEFT JOIN LATERAL (   -- 同 edit.landmark（0058）：有效、沒有被否決的第一筆
  SELECT r.to_feature, r.review_status FROM core.feature_relation r
  WHERE r.from_feature = f.id AND r.rel_type = 'located_in' AND r.valid_to IS NULL AND r.review_status <> 'rejected'
  ORDER BY r.id LIMIT 1
) li ON true
WHERE f.status <> 'merged';
COMMENT ON VIEW edit.feature IS '通用編輯：每筆圖徵一列（0074）。交通在 U7 之前只能讀（generic＝false）；located_in 是坐落於（0082）';

-- edit.feature 的觸發器（0078 的本體，加坐落於；註明 0082 的地方）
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
    -- 0082：新增時一起建立坐落於（使用者 2026-11-09）；新增成歇業等結束的狀態時照舊結束
    IF NEW.located_in IS NOT NULL THEN
      PERFORM edit.set_located_in(fid, NEW.located_in);
      IF edit.is_terminal(COALESCE(NEW.status, 'active')) THEN
        PERFORM edit.end_located_in(fid, et);
      END IF;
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
  -- 0082：坐落於換一棟或解除（先於下面的結束：同一次存檔又改成歇業時，新的那筆也一起結束）
  IF NEW.located_in IS DISTINCT FROM OLD.located_in THEN
    changed := edit.set_located_in(fid, NEW.located_in) OR changed;   -- 改壞開關 located_in_ignored
  END IF;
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
  -- 0082：儲存即確認自動配對的坐落於（同 edit.trg_landmark，使用者決定）
  changed := edit.confirm_link(fid) OR changed;   -- 改壞開關 save_no_confirm
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.feature;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.feature
  FOR EACH ROW EXECUTE FUNCTION edit.trg_feature();
GRANT SELECT, INSERT, UPDATE, DELETE ON edit.feature TO fgis_app;

-- ============================================================
-- 4. 坐落於與區塊只能擇一：完整性檢查（0079 的本體，加 0082 那一段）
-- ============================================================
CREATE OR REPLACE FUNCTION core.check_feature_integrity(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  n   integer;
  bad text;
  pt  text;
  rr  record;   -- 0074
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature WHERE id = p_id) THEN
    RETURN;
  END IF;
  SELECT count(*), min(type_code) INTO n, pt FROM core.feature_class WHERE feature_id = p_id AND is_primary;
  IF n <> 1 THEN
    RAISE EXCEPTION '圖徵 % 必須恰好有一個主分類（目前 % 個）', p_id, n;
  END IF;
  -- 0070：設定成沒有幾何的（決策紀錄第 22 條第 4 點）：不能有形狀、主分類不能是建物；其餘形狀相關的檢查不適用
  IF (SELECT no_geom FROM core.feature WHERE id = p_id) THEN
    IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN
      RAISE EXCEPTION '圖徵 % 設定成沒有幾何，不能有形狀：要畫形狀先把「沒有幾何」取消', p_id;
    END IF;
    IF pt = 'STR.BLD' OR pt LIKE 'STR.BLD.%' THEN
      RAISE EXCEPTION '圖徵 % 的主分類是建物，建物一定要有建物面，不能設成沒有幾何', p_id;
    END IF;
    RETURN;
  END IF;
  -- 0068：已合併（Merge 掉、不留形狀，決策紀錄第 26 條）而且已經沒有任何形狀的，下面形狀相關的檢查都不適用
  IF EXISTS (SELECT 1 FROM core.feature WHERE id = p_id AND status = 'merged')
     AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN
    RETURN;
  END IF;
  -- 幾何角色由幾何的有效分類決定（0054；0010 起原本是圖徵的主分類）
  SELECT fg.role INTO bad
  FROM core.feature_geom fg
  WHERE fg.feature_id = p_id
    AND NOT EXISTS (
      SELECT 1 FROM core.feature_class fc
      WHERE fc.feature_id = p_id AND fc.type_code = COALESCE(fg.type_code, pt) AND fg.role = ANY (COALESCE(core.type_allowed_roles(fc.type_code), '{}'))
    )
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的幾何分類不允許幾何角色 %', p_id, bad;
  END IF;
  -- 規則 A（0054，決策紀錄第 22 條 2026-10-27 補充）：和主分類不同主要分類的分類，要掛在它自己的某個幾何上
  -- （湖心亭：面是棚架、點是亭）；沒有幾何代表它的，多半是在它裡面或上面運作的另一個單位
  SELECT s.type_code INTO bad
  FROM core.feature_class s
  WHERE s.feature_id = p_id AND NOT s.is_primary
    AND split_part(s.type_code, '.', 1) <> split_part(pt, '.', 1)
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom g WHERE g.feature_id = p_id AND g.type_code = s.type_code)
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom_class gc WHERE gc.feature_id = p_id AND gc.type_code = s.type_code)
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的分類 % 和主分類不屬於同一個主要分類，又沒有用在它的任何一個面或點上：如果是在它裡面或上面運作的另一個單位，請另建地標，以範圍（共用同一個面）或坐落於連結；如果是它本身的性質，請設成它某個面或點的分類（決策紀錄第 22 條）', p_id, bad;
  END IF;
  -- 建物面（角色 footprint、有效分類是建物）：主分類是建物的圖徵至少一個（0079，使用者決定第 2 點；同一棟可以有好幾個，
  -- pub.building 每棟一列、把建物面合成 Multi，使用者 2026-11-05）。其他圖徵的建物面個數由角色數量規則管（地標 U6 前最多 1）
  SELECT count(*) INTO n FROM core.feature_geom fg
  WHERE fg.feature_id = p_id AND fg.role = 'footprint'
    AND (COALESCE(fg.type_code, pt) = 'STR.BLD' OR COALESCE(fg.type_code, pt) LIKE 'STR.BLD.%');
  IF (pt = 'STR.BLD' OR pt LIKE 'STR.BLD.%') AND n < 1 THEN   -- 改壞開關 building_min_off
    RAISE EXCEPTION '建物圖徵 % 至少要有一個建物面', p_id;
  END IF;
  -- 0082：坐落於與區塊只能擇一（使用者 2026-11-09）。坐落於那一端由 edit.set_located_in 先擋；這裡擋「已經坐落於，又加了區塊」
  IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND role = 'site')
     AND EXISTS (SELECT 1 FROM core.feature_relation r   -- 改壞開關 site_with_located_ok
                 WHERE r.from_feature = p_id AND r.rel_type = 'located_in' AND r.valid_to IS NULL AND r.review_status <> 'rejected') THEN
    RAISE EXCEPTION '圖徵 % 坐落於建物，不能再以區塊為範圍（坐落於與區塊只能擇一）：要以區塊為範圍，請先解除坐落於', p_id;
  END IF;
  -- 0074：角色數量規則（core.type_role_rule，依主分類）。最多：同一角色、同一單線標記分開算（同 0059 的唯一索引）；最少：同一角色合計
  FOR rr IN
    SELECT r.role, r.max_n, x.n, x.as_shape
    FROM core.type_role_rules(pt) r
    JOIN (SELECT fg.role, fg.as_shape, count(*)::int AS n FROM core.feature_geom fg WHERE fg.feature_id = p_id GROUP BY fg.role, fg.as_shape) x
      ON x.role = r.role
    WHERE r.max_n IS NOT NULL AND x.n > r.max_n   -- 改壞開關 role_rule_off
    LIMIT 1
  LOOP
    RAISE EXCEPTION '圖徵 % 的%最多只能有 % 個（目前 % 個）：「%」的規則；多塊請收在同一個形狀裡',
      p_id, (SELECT name_zh FROM ref.geom_role WHERE code = rr.role) || CASE WHEN rr.as_shape THEN '（單線）' ELSE '' END,
      rr.max_n, rr.n, (SELECT name_zh FROM core.feature_type WHERE code = pt);
  END LOOP;
  FOR rr IN
    SELECT r.role, r.min_n, (SELECT count(*)::int FROM core.feature_geom fg WHERE fg.feature_id = p_id AND fg.role = r.role) AS n
    FROM core.type_role_rules(pt) r
    WHERE r.min_n > 0
  LOOP
    IF rr.n < rr.min_n THEN   -- 改壞開關 role_min_off
      RAISE EXCEPTION '圖徵 % 的%至少要有 % 個（目前 % 個）：「%」的規則',
        p_id, (SELECT name_zh FROM ref.geom_role WHERE code = rr.role), rr.min_n, rr.n, (SELECT name_zh FROM core.feature_type WHERE code = pt);
    END IF;
  END LOOP;
END
$$;

-- ============================================================
-- 5. 全部一起歇業改經由 edit.feature（0058 的本體）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.close_with_parts(p_id bigint, p_base integer, p_parts bigint[])
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  cur bigint[];
  x   bigint;
BEGIN
  PERFORM edit.require_actor();
  PERFORM edit.check_version(p_id, p_base);   -- 鎖住父圖徵：期間沒有人能把新的子圖徵歸到它底下
  IF (SELECT status FROM core.feature WHERE id = p_id) IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION '這一筆已經不是使用中';
  END IF;
  SELECT COALESCE(array_agg(a.id ORDER BY a.id), '{}') INTO cur FROM edit.active_parts_of(p_id) a;
  IF cur IS DISTINCT FROM (SELECT COALESCE(array_agg(DISTINCT v ORDER BY v), '{}') FROM unnest(COALESCE(p_parts, '{}')) v) THEN
    RAISE EXCEPTION '底下的子圖徵剛有變動，請重新確認要一起歇業的清單';
  END IF;
  -- 0082：經由 edit.feature 改成各自主要分類結束時的狀態（地標歇業）：與編輯者一筆一筆結束的規則完全相同（填結束日期、結束坐落於、異動紀錄）
  FOREACH x IN ARRAY cur LOOP
    UPDATE edit.feature SET status = end_status, base_version = version WHERE id = x;
    IF NOT FOUND THEN
      RAISE EXCEPTION '子圖徵 #% 找不到（可能已被合併），請重新確認', x;
    END IF;
  END LOOP;
  UPDATE edit.feature SET status = end_status, base_version = version WHERE id = p_id;
END
$$;
