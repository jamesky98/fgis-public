-- 0058 關係調整之一：Group、重複於、停用設施分區、拿掉舊的合併（決策紀錄第 26 條，使用者 2026-10-26～29 決定）
--
-- 1. Group（feature_relation 的 grouped_in：子圖徵 → 父圖徵）：可以有多個父圖徵、可多層、不能繞圈（觸發器擋）、不繼承分類或屬性。
--    同時有兩筆在改 Group 時排隊再檢查（A→B 與 B→A 各自檢查都沒繞圈，一起提交卻繞圈）。
--    父圖徵要歇業時底下還有使用中的子圖徵：照設施分區的規則擋下，可以一起歇業（使用者 2026-10-29 決定）。
--    選擇 Group 的畫面在 22-4（開發期程）；這段期間只有轉換來的資料。
-- 2. 顯示：Group 的子圖徵（有看得到的父圖徵）的點比分類的設定晚 map.group_child_delay 級出現（預設 2、0～6），名稱也一樣；
--    多層不累加（使用者 2026-10-29 決定）。逐筆指定的級別（主點、重要地標）照指定的。規則只寫在 pub.landmark_point。
-- 3. 既有資料（2026-10-29 NAS 查，tools/check/counts_5b.sql）：
--    設施分區 3 筆（中友百貨 A／B／C 棟，次要分類都是百貨公司）：主分類改回次要分類，part_of 改成 grouped_in；設施分區分類停用（不刪）。
--    地標的合併至 1 筆（審計新村 345939 → 346268）：意思是重複，改成「重複於」（duplicate_of）、狀態改成新的「重複」。
--    水系的合併至（0047 搬形狀，測試資料 1 筆）照新的 Merge 留著：形狀已經在保留的那筆，被合併的那筆結束，不能解除。
--    core.merge_record 留作歷史。
-- 4. 拿掉舊的合併與解除合併（第 26 條 2026-10-26 補充；原本排在 0060，因為合併的程式綁著設施分區，提前到這裡，改一次就好）：
--    edit.merge_landmarks、edit.unmerge_landmarks、edit.merges_of；設施分區的 edit.set_part_of。
--    edit.merge_water 留著：接合不同筆的水系線（0053）要先用它把後選的那筆併進來；單獨合併水系的 API 與按鈕拿掉。
--    解除合併拿掉後它就不能解除，與新的 Merge 一致；改成「形狀聯集成一個、不寫合併紀錄」在 0059（水系同角色一個 Multi）。
--    edit.landmark 拿掉 part_of_id 一欄（只有設施分區能設）。
-- 5. 「重複」只能經由「標為重複」設定、改回也要經由專門的功能（22-4 才有）：一般的修改擋下，狀態選單不列。
-- 6. core.feature_relation 加清圖磚快取的觸發器（Group 改了，子圖徵出現的級別跟著變）。
--
-- 本體複製自：edit.landmark、edit.trg_landmark（0046）；edit.check_no_active_parts、edit.active_parts_of、edit.close_with_parts（0017）；
-- edit.options（0054）；pub.landmark_point（0057）。只改註明 0058 的地方。
--
-- 改壞開關（冒煙測試檔頭）：group_delay_off、group_parent_any（第 80 項）、group_cycle（第 210 項）、dup_status_free（第 209 項）、
-- dup_status_menu（第 109 項）、parts_orphan（第 117 項）、parts_close_skip、parts_close_unchecked（第 119 項）。

SET LOCAL fgis.source = 'seed:0058';
SET LOCAL fgis.reason = '0058 關係調整：Group、重複於、停用設施分區（決策紀錄第 26 條）';

-- ============================================================
-- 1. 代碼
-- ============================================================
INSERT INTO ref.feature_status (code, name_zh, is_visible, sort_order) VALUES
  ('duplicate', '重複', false, 55)
ON CONFLICT (code) DO NOTHING;

INSERT INTO ref.relation_type (code, name_zh, note) VALUES
  ('grouped_in',   'Group（歸屬於）', '子圖徵 → 父圖徵：可以多個父圖徵、可多層、不能繞圈、不繼承（決策紀錄第 26 條；0058）'),
  ('duplicate_of', '重複於',          '多的那筆 → 保留的那筆：同一個東西有兩筆時，多的那筆結束並指向保留的（決策紀錄第 26 條；0058）')
ON CONFLICT (code) DO NOTHING;
UPDATE ref.relation_type SET note = '2026-10-29 停用（0058）：改用 Group（grouped_in）。原意：子設施 → 主體'
WHERE code = 'part_of';
UPDATE ref.relation_type SET note = '被合併的圖徵 → 保留的圖徵（Merge：幾何合併、不能解除）。重複的圖徵改用 duplicate_of（0058）'
WHERE code = 'merged_into';

INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('map.group_child_delay', 2, 0, 6, '級', 'system',
   'Group 的子圖徵（有看得到的父圖徵）的點比分類的顯示設定晚幾級出現，名稱也一樣；多層不累加（決策紀錄第 26 條）')
ON CONFLICT (key) DO NOTHING;

-- ============================================================
-- 2. Group 不能繞圈
-- ============================================================
CREATE OR REPLACE FUNCTION core.trg_group_no_cycle() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  -- 同時有兩筆在改 Group 時排隊：排到之後的查詢看得到先提交的那筆
  PERFORM pg_advisory_xact_lock(hashtext('core.feature_relation.grouped_in'));
  IF EXISTS (
    WITH RECURSIVE up(id, depth) AS (
      SELECT NEW.to_feature, 1
      UNION
      SELECT r.to_feature, u.depth + 1
      FROM up u JOIN core.feature_relation r
        ON r.from_feature = u.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL AND r.id IS DISTINCT FROM NEW.id
      WHERE u.depth < 100
    )
    SELECT 1 FROM up WHERE id = NEW.from_feature
  ) THEN
    RAISE EXCEPTION 'Group 不能繞圈：#% 已經是 #% 的上層（直接或間接）', NEW.from_feature, NEW.to_feature;
  END IF;
  RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION core.trg_group_no_cycle() FROM PUBLIC;

DROP TRIGGER IF EXISTS t20_group_no_cycle ON core.feature_relation;
CREATE TRIGGER t20_group_no_cycle BEFORE INSERT OR UPDATE OF from_feature, to_feature, rel_type, valid_to ON core.feature_relation
  FOR EACH ROW WHEN (NEW.rel_type = 'grouped_in' AND NEW.valid_to IS NULL)
  EXECUTE FUNCTION core.trg_group_no_cycle();

DROP TRIGGER IF EXISTS t99_tiles_notify ON core.feature_relation;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON core.feature_relation
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();

-- ============================================================
-- 3. 既有資料
-- ============================================================
DO $$
DECLARE bad text; n_cls int; n_grp int; n_dup int;
BEGIN
  -- 設施分區：都是主分類、沒有屬性值、恰好一個地標類的次要分類（2026-10-29 查：3 筆都是百貨公司）；不是的話停下來逐筆決定
  SELECT string_agg(format('#%s %s', p.feature_id, COALESCE(f.name, '')), '；') INTO bad
  FROM core.feature_class p JOIN core.feature f ON f.id = p.feature_id
  WHERE p.type_code = 'LMK.PART'
    AND (NOT p.is_primary OR p.attrs <> '{}'::jsonb
         OR (SELECT count(*) FROM core.feature_class s
             WHERE s.feature_id = p.feature_id AND NOT s.is_primary AND split_part(s.type_code, '.', 1) = 'LMK') <> 1);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0058：這些設施分區不能直接改回次要分類（不是主分類、有屬性值，或地標類的次要分類不是恰好一個）：%', left(bad, 2000);
  END IF;
  CREATE TEMP TABLE t0058_part ON COMMIT DROP AS
  SELECT feature_id FROM core.feature_class WHERE type_code = 'LMK.PART';
  DELETE FROM core.feature_class c USING t0058_part t WHERE c.feature_id = t.feature_id AND c.type_code = 'LMK.PART';
  UPDATE core.feature_class c SET is_primary = true
  FROM t0058_part t
  WHERE c.feature_id = t.feature_id AND NOT c.is_primary AND split_part(c.type_code, '.', 1) = 'LMK';
  GET DIAGNOSTICS n_cls = ROW_COUNT;
  UPDATE core.feature_type SET state = 'retired',
         note = '2026-10-29 停用（0058，決策紀錄第 26 條）：從屬改用 Group，子圖徵照自己的分類'
  WHERE code = 'LMK.PART';

  -- 屬於 → Group（含已結束的，同一件事換個名字；異動紀錄由觸發器寫）
  UPDATE core.feature_relation SET rel_type = 'grouped_in',
         evidence = evidence || jsonb_build_object('rule_0058', '屬於（設施分區）改成 Group')
  WHERE rel_type = 'part_of';
  GET DIAGNOSTICS n_grp = ROW_COUNT;

  -- 地標的合併至（重複的圖徵）→ 重複於，狀態改成「重複」
  CREATE TEMP TABLE t0058_dup ON COMMIT DROP AS
  SELECT r.id AS rel_id, r.from_feature AS fid
  FROM core.feature_relation r JOIN core.feature f ON f.id = r.from_feature
  WHERE r.rel_type = 'merged_into' AND r.valid_to IS NULL AND f.status = 'merged' AND core.is_landmark(r.from_feature);
  UPDATE core.feature_relation r SET rel_type = 'duplicate_of',
         evidence = r.evidence || jsonb_build_object('rule_0058', '地標的合併（處理重複）改成重複於')
  FROM t0058_dup t WHERE r.id = t.rel_id;
  UPDATE core.feature f SET status = 'duplicate' FROM t0058_dup t WHERE f.id = t.fid;
  GET DIAGNOSTICS n_dup = ROW_COUNT;
  RAISE NOTICE '0058：設施分區改回次要分類 % 筆、屬於改 Group % 筆、合併改重複於 % 筆', n_cls, n_grp, n_dup;
END $$;

-- ============================================================
-- 4. 拿掉舊的合併、設施分區的所屬主體
-- ============================================================
DROP FUNCTION IF EXISTS edit.merge_landmarks(bigint, bigint, text[], integer, integer);
DROP FUNCTION IF EXISTS edit.unmerge_landmarks(bigint, integer);
DROP FUNCTION IF EXISTS edit.merges_of(bigint);

-- edit.landmark 拿掉 part_of_id（欄位不能以 CREATE OR REPLACE 拿掉；沒有別的 view 依賴它）
DROP VIEW edit.landmark;
CREATE VIEW edit.landmark AS
SELECT
  f.id,
  f.name,
  sn.short_name,
  pc.type_code,
  sc.extra_types,
  f.status,
  f.exist_from,
  f.exist_from_prec,
  f.exist_to,
  f.exist_to_prec,
  lk.link_mode,
  lk.building_id,
  lk.link_review,                                 -- 坐落於的確認狀態：auto／pending＝自動配對待確認（只讀）
  f.version,
  NULL::integer AS base_version,                  -- 更新時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  f.rep_point   AS geom,                          -- 代表點＝有主點時就是主點（core.feature_rep_point 的優先序）；用得到空間索引
  NULL::geometry AS site_geom                    -- 0046：與建物的關係改成區塊時，新畫的區塊形狀（只寫；改既有區塊的形狀用 edit.site）
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'LMK' OR pc.type_code LIKE 'LMK.%')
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
  SELECT CASE WHEN fp.geom_id IS NOT NULL THEN 'footprint'
              WHEN li.to_feature IS NOT NULL THEN 'located_in'
              WHEN EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = f.id AND s.role = 'site') THEN 'site'
              ELSE 'none' END AS link_mode,
         CASE WHEN fp.geom_id IS NOT NULL THEN fp.building_id ELSE li.to_feature END AS building_id,
         CASE WHEN fp.geom_id IS NULL THEN li.review_status END AS link_review
  FROM (SELECT 1) one
  LEFT JOIN LATERAL (
    SELECT fg.geom_id,
           (SELECT b.feature_id FROM core.feature_geom b
            JOIN core.feature_class bc ON bc.feature_id = b.feature_id AND bc.is_primary
                                       AND (bc.type_code = 'STR.BLD' OR bc.type_code LIKE 'STR.BLD.%')
            WHERE b.geom_id = fg.geom_id AND b.role = 'footprint' AND b.feature_id <> f.id
            ORDER BY b.feature_id LIMIT 1) AS building_id
    FROM core.feature_geom fg WHERE fg.feature_id = f.id AND fg.role = 'footprint'
    ORDER BY fg.geom_id LIMIT 1
  ) fp ON true
  LEFT JOIN LATERAL (
    SELECT r.to_feature, r.review_status FROM core.feature_relation r
    WHERE r.from_feature = f.id AND r.rel_type = 'located_in' AND r.valid_to IS NULL AND r.review_status <> 'rejected'
    ORDER BY r.id LIMIT 1
  ) li ON true
) lk ON true
WHERE f.status <> 'merged';

CREATE OR REPLACE FUNCTION edit.trg_landmark() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
-- 呼叫端不能藉工作階段設定改變這些規則（審查 M1）：完整異動紀錄、計算代表點、來源記為人工
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  fid      bigint;
  v0       integer;
  changed  boolean := false;
  nm       text;
  et       date;
  etp      char(1);
  ptype    text;
  g        bigint;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    IF NEW.geom IS NULL THEN
      RAISE EXCEPTION '請在地圖上點選位置';
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    -- id 一律由資料庫給（不接受客戶端指定，否則序號之後會撞號；審查 M6）
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN COALESCE(NEW.exist_to, core.today_tw()) ELSE NEW.exist_to END;
    INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            NEW.exist_from, CASE WHEN NEW.exist_from IS NOT NULL THEN COALESCE(NEW.exist_from_prec, 'D') END,
            et,             CASE WHEN et IS NOT NULL THEN COALESCE(NEW.exist_to_prec, 'D') END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    PERFORM edit.set_classes(fid, NEW.type_code, NEW.extra_types);
    PERFORM edit.set_short_name(fid, NULL, NEW.short_name);
    PERFORM edit.set_anchor(fid, NEW.geom);
    PERFORM edit.set_site(fid, 'none', NEW.link_mode, NEW.site_geom);   -- 0046
    PERFORM edit.set_link(fid, 'none', NEW.link_mode, NULL, NEW.building_id);
    IF edit.is_terminal(COALESCE(NEW.status, 'active')) THEN
      PERFORM edit.end_located_in(fid, et);
    END IF;
    NEW.id := fid;
    NEW.version := (SELECT version FROM core.feature WHERE id = fid);
    RETURN NEW;
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改為歇業。已不顯示的（歇業、規劃中…）不能再刪：要改狀態請用修改（審查 M-3）。
    -- 後端的刪除是以狀態更新送出、比對版本號；這條路給其他直接寫 view 的用途
    PERFORM edit.check_status('inactive', OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    PERFORM edit.check_no_active_parts(fid);
    et := core.today_tw();
    UPDATE core.feature SET status = 'inactive', exist_to = COALESCE(exist_to, et),
                            exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
    WHERE id = fid;
    PERFORM edit.end_located_in(fid, et);
    PERFORM edit.bump_face_sharers(fid);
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
      PERFORM edit.check_no_active_parts(fid);
    END IF;
  END IF;
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  -- 名稱只在真的改了才寫（舊名有前後空白時，原樣送回不算改名；審查 M3）
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  et := NEW.exist_to;
  etp := CASE WHEN NEW.exist_to IS NULL THEN NULL
              ELSE COALESCE(NEW.exist_to_prec, CASE WHEN NEW.exist_to IS NOT DISTINCT FROM OLD.exist_to THEN OLD.exist_to_prec END, 'D') END;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    et := COALESCE(et, core.today_tw());           -- 歇業、已消失：補結束日期（情境 4）
    etp := COALESCE(etp, 'D');
  ELSIF NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN
    et := NULL;                                     -- 重新營業：清掉結束日期
    etp := NULL;
  END IF;
  -- 圖徵本身的欄位一條 UPDATE 寫完（版本號只 +1）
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
  IF btrim(NEW.type_code) IS DISTINCT FROM OLD.type_code
     OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN
    PERFORM edit.set_classes(fid, NEW.type_code, NEW.extra_types);
    changed := true;
  END IF;
  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
  -- 先移動點再改關係：只有範圍面的地標改成坐落於時，要先有點才不會「沒有任何位置」
  IF edit.geom_moved(OLD.geom, NEW.geom) THEN
    PERFORM edit.set_anchor(fid, NEW.geom);
    changed := true;
  END IF;
  -- 0046：區塊先（拿掉區塊時要先有主點，set_link 最後檢查圖徵還有沒有位置）
  changed := edit.set_site(fid, OLD.link_mode, NEW.link_mode, NEW.site_geom) OR changed;
  changed := edit.set_link(fid, OLD.link_mode, NEW.link_mode, OLD.building_id, NEW.building_id) OR changed;
  -- 重新營業：它的範圍面可能已被別的地標使用
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN
    FOR g IN SELECT geom_id FROM core.feature_geom WHERE feature_id = fid AND role = 'footprint' LOOP
      PERFORM edit.check_face_free(fid, g);
    END LOOP;
  END IF;
  IF edit.is_visible(NEW.status) IS DISTINCT FROM edit.is_visible(OLD.status) THEN
    PERFORM edit.bump_face_sharers(fid);
  END IF;
  -- 儲存即確認自動配對的坐落於（使用者決定）
  changed := edit.confirm_link(fid) OR changed;
  -- 主分類不允許範圍面卻還連著建物：立即給看得懂的訊息，不等提交時的完整性檢查
  SELECT type_code INTO ptype FROM core.feature_class WHERE feature_id = fid AND is_primary;
  IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = fid AND role = 'footprint')
     AND NOT ('footprint' = ANY (COALESCE(core.type_allowed_roles(ptype), '{}'))) THEN
    RAISE EXCEPTION '「%」不能以建物為範圍：請先把與建物的關係改成「無」或「坐落於」',
      (SELECT name_zh FROM core.feature_type WHERE code = ptype);
  END IF;
  -- 0046：同上，區塊
  IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = fid AND role = 'site')
     AND NOT ('site' = ANY (COALESCE(core.type_allowed_roles(ptype), '{}'))) THEN
    RAISE EXCEPTION '「%」不能以區塊為範圍：請先把與建物的關係改成「無」或「坐落於」',
      (SELECT name_zh FROM core.feature_type WHERE code = ptype);
  END IF;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.landmark;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.landmark
  FOR EACH ROW EXECUTE FUNCTION edit.trg_landmark();
GRANT SELECT, INSERT, UPDATE, DELETE ON edit.landmark TO fgis_app;

DROP FUNCTION IF EXISTS edit.set_part_of(bigint, bigint, bigint);

-- ============================================================
-- 5. 父圖徵歇業：設施分區的規則改用 Group
-- ============================================================
-- 地標要變成不顯示（歇業等）時，底下還有使用中的 Group 子圖徵：擋下並列出，由編輯者逐筆處理或一起歇業
-- （0058：設施分區改 Group，規則照舊，使用者 2026-10-29 決定）
CREATE OR REPLACE FUNCTION edit.check_no_active_parts(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE names text;
BEGIN
  PERFORM 1 FROM core.feature WHERE id = p_id FOR NO KEY UPDATE;   -- 與「歸到它底下」排隊
  SELECT string_agg(COALESCE(vf.name, '#' || vf.id), '、' ORDER BY vf.id) INTO names
  FROM core.feature_relation r JOIN core.v_visible_feature vf ON vf.id = r.from_feature
  WHERE r.to_feature = p_id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL;
  IF names IS NOT NULL THEN
    RAISE EXCEPTION '底下還有使用中的子圖徵，請先處理（逐一歇業，或選「全部一起歇業」）：%', names;
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION edit.active_parts_of(p_id bigint)
RETURNS TABLE (id bigint, name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT vf.id, vf.name
  FROM core.feature_relation r JOIN core.v_visible_feature vf ON vf.id = r.from_feature
  WHERE r.to_feature = p_id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
  ORDER BY vf.id
$$;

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
  -- 經由 view 改狀態：與編輯者一筆一筆歇業的規則完全相同（填結束日期、結束坐落於、異動紀錄）
  FOREACH x IN ARRAY cur LOOP
    UPDATE edit.landmark SET status = 'inactive', base_version = (SELECT version FROM core.feature WHERE id = x) WHERE id = x;
    IF NOT FOUND THEN   -- 0058：Group 的子圖徵可以是任何圖徵；不是地標的不默默略過
      RAISE EXCEPTION '子圖徵 #% 不是地標，不能一起歇業，請逐一處理', x;
    END IF;
  END LOOP;
  UPDATE edit.landmark SET status = 'inactive', base_version = (SELECT version FROM core.feature WHERE id = p_id) WHERE id = p_id;
END
$$;

-- ============================================================
-- 6. 「重複」只能經由專門的功能設定與改回
-- ============================================================
CREATE OR REPLACE FUNCTION edit.check_status(p_new text, p_old text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_old = 'merged' THEN
    RAISE EXCEPTION '已合併的圖徵不能再修改';
  END IF;
  IF p_new = 'merged' THEN
    RAISE EXCEPTION '「已合併」只能經由合併功能設定';
  END IF;
  -- 0058：設成重複要指定重複於哪一筆，改回要結束重複於，都由專門的功能做
  IF p_new = 'duplicate' AND p_old IS DISTINCT FROM 'duplicate' THEN
    RAISE EXCEPTION '「重複」只能經由「標為重複」設定（要指定重複於哪一筆）';
  END IF;
  IF p_old = 'duplicate' AND p_new IS DISTINCT FROM 'duplicate' THEN
    RAISE EXCEPTION '標為重複的圖徵要經由「取消重複」改回';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM ref.feature_status WHERE code = p_new) THEN
    RAISE EXCEPTION '狀態不存在：%', p_new;
  END IF;
END
$$;


-- 0054 的本體，只改 statuses：「重複」與「已合併」一樣只能經由專門的功能設定，不列在選單（0058）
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
    -- 建物的分類（0054：房屋型態與棚架；編輯頁的選單，送 typeCode）。code 是臺中市建物資料的房屋型態碼（TC_BLD_B1B），棚架沒有
    'houseTypes', (SELECT jsonb_agg(jsonb_build_object('code', m.external_code, 'name', t.name_zh, 'typeCode', t.code) ORDER BY t.sort_order, t.code)
                   FROM core.feature_type t
                   LEFT JOIN core.feature_type_mapping m ON m.scheme_code = 'TC_BLD_B1B' AND m.feature_type_code = t.code
                   WHERE t.code LIKE 'STR.BLD.%' AND t.state = 'active'),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code NOT IN ('merged', 'duplicate')),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;

-- ============================================================
-- 7. 顯示：Group 的子圖徵晚幾級出現
-- ============================================================
CREATE OR REPLACE VIEW pub.landmark_point AS
SELECT
  vf.id,
  vf.name,
  sn.short_name,
  pt.code                                AS type_code,
  COALESCE(vf.display_rank, d.sort_key)          AS sort_key,
  COALESCE(fl.min_zoom, an.min_zoom, LEAST((d.min_zoom + gc.delay)::smallint, COALESCE(an.max_zoom, d.max_zoom))) AS min_zoom,
  COALESCE(an.max_zoom, d.max_zoom)              AS max_zoom,
  COALESCE(fl.label_min_zoom, LEAST((d.label_min_zoom + gc.delay)::smallint, 24::smallint)) AS label_min_zoom,
  d.label_field,
  d.style_key,
  left(vf.village_code, 5)               AS county_code,
  left(vf.village_code, 8)               AS town_code,
  vf.village_code,
  (an.feature_id IS NULL)                AS is_derived,
  vf.rep_point                           AS geom,
  (fl.feature_id IS NOT NULL)            AS is_featured
-- 候選先分兩段（結果不變，pt 的判斷照舊）：主分類是地標的（與 0054 之前同一條路），以及主分類不是地標、但有指定分類主點的（極少數，
-- 由部分索引 feature_geom_typed_idx 出發）。2026-10-28 NAS 試跑：不先篩時圖磚範圍內每一棟建物都要先查主點，z14 由 0.21 s 變 0.30 s；
-- 寫成一個 OR 條件時規劃器改成整張 feature_class 循序掃描，z16 由 0.026 s 變 0.13 s（踩過的坑第二節）
FROM (
  SELECT * FROM core.v_visible_feature WHERE is_landmark
  UNION ALL
  -- 從這一小撮出發、逐筆以主鍵查（OFFSET 0 不讓規劃器攤平）：攤平時它會先把圖磚範圍內的圖徵全掃一遍（空間索引的筆數估得太低）
  SELECT x.* FROM (SELECT DISTINCT g.feature_id FROM core.feature_geom g WHERE g.role = 'anchor' AND g.type_code IS NOT NULL) tg
  CROSS JOIN LATERAL (SELECT * FROM core.v_visible_feature v WHERE v.id = tg.feature_id OFFSET 0) x
  WHERE x.is_landmark IS NOT TRUE
) vf
LEFT JOIN LATERAL (
  SELECT a.feature_id, a.min_zoom, a.max_zoom, COALESCE(a.type_code, vf.primary_type) AS type_code FROM core.feature_geom a
  WHERE a.feature_id = vf.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
LEFT JOIN LATERAL (
  SELECT CASE WHEN an.feature_id IS NOT NULL THEN CASE WHEN split_part(an.type_code, '.', 1) = 'LMK' THEN an.type_code END
              WHEN vf.is_landmark THEN vf.primary_type END AS code
) pt ON true
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = pt.code
-- 0058：Group 的子圖徵（有看得到的父圖徵）比分類的設定晚幾級出現，名稱也一樣；多層不累加。
-- 逐筆指定的級別（主點、重要地標）照指定的，不再延後
LEFT JOIN LATERAL (
  SELECT COALESCE(max(s.value), 0)::smallint AS delay FROM core.app_setting s
  WHERE s.key = 'map.group_child_delay'
    AND EXISTS (SELECT 1 FROM core.feature_relation ra
                JOIN core.feature pa ON pa.id = ra.to_feature
                JOIN ref.feature_status pas ON pas.code = pa.status AND pas.is_visible
                WHERE ra.from_feature = vf.id AND ra.rel_type = 'grouped_in' AND ra.valid_to IS NULL)
) gc ON true
WHERE vf.rep_point IS NOT NULL
  AND pt.code IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th
                  WHERE th.code = pt.code)
UNION ALL
-- 第三段（0056）：重要的建物，畫到建物面開始標名稱的前一級。從重要地標清單（幾十筆）出發逐筆查，不掃建物。
-- id 要取自 fb（0057）：取自 OFFSET 0 的 vb 時，外面的 id 條件推不進來，每查一筆都要把整份清單算一遍
SELECT
  fb.feature_id,
  vb.name,
  sb.short_name,
  vb.primary_type,
  COALESCE(vb.display_rank, db.sort_key),
  COALESCE(fb.min_zoom, LEAST((db.min_zoom + gb.delay)::smallint, db.max_zoom)),
  LEAST(db.max_zoom, (COALESCE(bf.label_min_zoom, 25) - 1)::smallint),
  COALESCE(fb.label_min_zoom, LEAST((db.label_min_zoom + gb.delay)::smallint, 24::smallint)),
  db.label_field,
  db.style_key,
  left(vb.village_code, 5),
  left(vb.village_code, 8),
  vb.village_code,
  true,
  vb.rep_point,
  true
FROM core.featured_landmark fb
CROSS JOIN LATERAL (SELECT * FROM core.v_visible_feature v WHERE v.id = fb.feature_id OFFSET 0) vb
-- 在建物圖層（看得到、分類沒有設成不顯示）、而且名稱不是由地標類的主點標的
JOIN LATERAL (SELECT b.label_min_zoom FROM pub.building b WHERE b.id = vb.id AND NOT b.has_landmark_point LIMIT 1) bf ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vb.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sb ON true
JOIN core.v_type_display_resolved db ON db.role = 'anchor' AND db.type_code = vb.primary_type
-- 0058：同第一段
LEFT JOIN LATERAL (
  SELECT COALESCE(max(sb.value), 0)::smallint AS delay FROM core.app_setting sb
  WHERE sb.key = 'map.group_child_delay'
    AND EXISTS (SELECT 1 FROM core.feature_relation rb
                JOIN core.feature pb ON pb.id = rb.to_feature
                JOIN ref.feature_status pbs ON pbs.code = pb.status AND pbs.is_visible
                WHERE rb.from_feature = fb.feature_id AND rb.rel_type = 'grouped_in' AND rb.valid_to IS NULL)
) gb ON true
WHERE vb.is_landmark IS NOT TRUE
  AND vb.rep_point IS NOT NULL;

-- ============================================================
-- 8. 驗收
-- ============================================================
DO $$
DECLARE n_part int; n_old int; n_grp int; n_dup int; n_merged int;
BEGIN
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT count(*) INTO n_part FROM core.feature_class WHERE type_code = 'LMK.PART';
  SELECT count(*) INTO n_old FROM core.feature_relation WHERE rel_type = 'part_of';
  SELECT count(*) INTO n_grp FROM core.feature_relation WHERE rel_type = 'grouped_in' AND valid_to IS NULL;
  SELECT count(*) INTO n_dup FROM core.feature WHERE status = 'duplicate';
  SELECT count(*) INTO n_merged FROM core.feature f WHERE f.status = 'merged' AND core.is_landmark(f.id);
  IF n_part > 0 OR n_old > 0 OR n_merged > 0 THEN
    RAISE EXCEPTION '0058：轉換後還有設施分區 % 筆、屬於 % 筆、已合併的地標 % 筆', n_part, n_old, n_merged;
  END IF;
  RAISE NOTICE '0058：Group（有效中）% 筆、重複 % 筆', n_grp, n_dup;
END $$;
