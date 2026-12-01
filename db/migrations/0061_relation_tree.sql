-- 0061 22-4a 第一步（a1）：屬性頁籤「關係」樹的資料與操作（決策紀錄第 26 條 2026-10-29「22-4 的分期與屬性頁籤的『關係』樹」，使用者決定）
--
-- 1. edit.feature_relations(id)：一筆圖徵的關係樹（JSON）——坐落於（地標 → 建物）、坐落在這棟的（建物 ← 地標）、
--    歸屬於（Group 的父圖徵）、底下的（Group 的子圖徵）、歷史（接續、拆自、合併至、重複於，兩個方向、已結束的也列）。
--    每個對象帶編號、名稱、狀態、版本號、分類、種類（landmark／building／water／transport／other），畫面「顯示對象」「解除」用。
-- 2. edit.set_group(子, 父, 加入／解除, 面板上這一筆, 它的版本號)：Group 的加入與解除。只比對、增加面板上這一筆的版本號
--    （從父圖徵那邊加子圖徵時，子圖徵的屬性不受影響，不讓別人正在改的那一筆 409）。繞圈由 0058 的觸發器擋。
-- 3. edit.mark_duplicate(多的那筆, 版本號, 保留的那筆)：改為「重複」、填結束日期、記「重複於」；它自己的坐落於、歸屬於結束（使用者選）。
--    它底下還有 Group 子圖徵、還有地標坐落於它（它是建物）時擋下。保留的那筆不動。
--    edit.unmark_duplicate(那筆, 版本號)：改回使用中、清掉結束日期、「重複於」結束；結束的關係不還原（使用者選）。
-- 4. edit.reject_occupant(建物, 地標, 地標的版本號)：從建物這邊解除「坐落於」＝把那一列記成否決（review_status＝rejected，
--    0017 的做法：列還在，編輯頁不把它當成坐落於，地標那邊重新選同一棟時改回確認）；那一筆地標的版本號 +1。
--    後端在建物存檔的同一個交易裡呼叫（使用者選：按儲存時一起存）。
--
-- 改壞開關（冒煙測試檔頭）：relations_no_history（第 213 項）、group_self_unchecked、group_off_silent（第 214 項）、
-- dup_keeps_relations、dup_children_ok、dup_unmark_keeps_end（第 215 項）、reject_ends_relation、reject_no_version（第 216 項）。

SET LOCAL fgis.source = 'seed:0061';
SET LOCAL fgis.reason = '0061 關係樹：Group、重複、從建物解除坐落於（決策紀錄第 26 條）';

-- ============================================================
-- 1. 關係樹
-- ============================================================
CREATE OR REPLACE FUNCTION edit.relation_item(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'id', f.id, 'name', f.name, 'status', f.status, 'statusName', s.name_zh, 'version', f.version,
    'typeCode', pc.type_code, 'typeName', t.name_zh,
    'kind', CASE split_part(pc.type_code, '.', 1) WHEN 'LMK' THEN 'landmark' WHEN 'WTR' THEN 'water' WHEN 'TRN' THEN 'transport'
                 ELSE CASE WHEN pc.type_code = 'STR.BLD' OR pc.type_code LIKE 'STR.BLD.%' THEN 'building' ELSE 'other' END END)
  FROM core.feature f
  LEFT JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
  LEFT JOIN core.feature_type t ON t.code = pc.type_code
  LEFT JOIN ref.feature_status s ON s.code = f.status
  WHERE f.id = p_id
$$;

CREATE OR REPLACE FUNCTION edit.feature_relations(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH r AS (
    SELECT x.id, x.rel_type, x.valid_from, x.valid_to, x.review_status,
           CASE WHEN x.from_feature = p_id THEN 'out' ELSE 'in' END AS dir,
           CASE WHEN x.from_feature = p_id THEN x.to_feature ELSE x.from_feature END AS other
    FROM core.feature_relation x
    WHERE x.from_feature = p_id OR x.to_feature = p_id
  ),
  it AS (
    SELECT r.*, edit.relation_item(r.other) || jsonb_build_object('relId', r.id, 'relType', r.rel_type, 'dir', r.dir,
             'validFrom', r.valid_from, 'validTo', r.valid_to, 'review', r.review_status) AS j
    FROM r
  )
  SELECT jsonb_build_object(
    'self', edit.relation_item(p_id),
    'locatedIn', COALESCE((SELECT jsonb_agg(j ORDER BY id) FROM it
                           WHERE rel_type = 'located_in' AND dir = 'out' AND valid_to IS NULL AND review_status <> 'rejected'), '[]'),
    'occupants', COALESCE((SELECT jsonb_agg(j ORDER BY j ->> 'name', id) FROM it
                           WHERE rel_type = 'located_in' AND dir = 'in' AND valid_to IS NULL AND review_status <> 'rejected'), '[]'),
    'parents', COALESCE((SELECT jsonb_agg(j ORDER BY j ->> 'name', id) FROM it
                         WHERE rel_type = 'grouped_in' AND dir = 'out' AND valid_to IS NULL), '[]'),
    'children', COALESCE((SELECT jsonb_agg(j ORDER BY j ->> 'name', id) FROM it
                          WHERE rel_type = 'grouped_in' AND dir = 'in' AND valid_to IS NULL), '[]'),
    'history', COALESCE((SELECT jsonb_agg(j ORDER BY valid_from DESC NULLS LAST, id DESC) FROM it
                         WHERE rel_type IN ('successor_of', 'split_from', 'merged_into', 'duplicate_of')), '[]'))
  WHERE EXISTS (SELECT 1 FROM core.feature WHERE id = p_id)
$$;

-- ============================================================
-- 2. Group 的加入與解除
-- ============================================================
CREATE OR REPLACE FUNCTION edit.set_group(p_child bigint, p_parent bigint, p_on boolean, p_self bigint, p_self_base integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE today date := core.today_tw();
BEGIN
  PERFORM edit.require_actor();
  IF p_child IS NULL OR p_parent IS NULL OR p_child = p_parent THEN
    RAISE EXCEPTION '請選另一筆圖徵當 Group 的%', CASE WHEN p_self = p_child THEN '父圖徵' ELSE '子圖徵' END;
  END IF;
  IF p_self IS DISTINCT FROM p_child AND p_self IS DISTINCT FROM p_parent THEN
    RAISE EXCEPTION '只能在 Group 的其中一筆上改它的 Group';
  END IF;
  PERFORM edit.check_version(p_self, p_self_base);
  IF p_on THEN
    IF EXISTS (SELECT 1 FROM core.feature WHERE id IN (p_child, p_parent) AND status IN ('merged', 'duplicate'))
       OR (SELECT count(*) FROM core.feature WHERE id IN (p_child, p_parent)) <> 2 THEN
      RAISE EXCEPTION '已合併、標為重複或不存在的圖徵不能加進 Group';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM core.feature_relation
                   WHERE from_feature = p_child AND to_feature = p_parent AND rel_type = 'grouped_in' AND valid_to IS NULL) THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
      VALUES (p_child, p_parent, 'grouped_in', today, 'confirmed');
    END IF;
  ELSE
    UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
    WHERE from_feature = p_child AND to_feature = p_parent AND rel_type = 'grouped_in' AND valid_to IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION '這兩筆之間沒有 Group 關係（可能已被別人解除），請重新載入';
    END IF;
  END IF;
  PERFORM edit.bump_version(p_self);
END
$$;

-- ============================================================
-- 3. 標為重複、取消重複（「重複」只能經由這兩支設定與取消：0058 的 edit.check_status 擋一般的修改）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.mark_duplicate(p_dup bigint, p_dup_base integer, p_keep bigint)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  today date := core.today_tw();
  n     integer;
BEGIN
  PERFORM edit.require_actor();
  IF p_dup IS NULL OR p_keep IS NULL OR p_dup = p_keep THEN
    RAISE EXCEPTION '請選保留的那一筆（不能是自己）';
  END IF;
  PERFORM edit.check_version(p_dup, p_dup_base);
  IF (SELECT status FROM core.feature WHERE id = p_dup) IN ('merged', 'duplicate') THEN
    RAISE EXCEPTION '這一筆已經合併或標為重複了';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.feature WHERE id = p_keep AND status NOT IN ('merged', 'duplicate')) THEN
    RAISE EXCEPTION '保留的那一筆不存在，或它自己已經合併、標為重複';
  END IF;
  SELECT count(*) INTO n FROM core.feature_relation WHERE to_feature = p_dup AND rel_type = 'grouped_in' AND valid_to IS NULL;
  IF n > 0 THEN
    RAISE EXCEPTION '這一筆底下還有 % 筆 Group 的子圖徵：先把它們歸到別的父圖徵（例如保留的那一筆），再標為重複', n;
  END IF;
  SELECT count(*) INTO n FROM core.feature_relation
  WHERE to_feature = p_dup AND rel_type = 'located_in' AND valid_to IS NULL AND review_status <> 'rejected';
  IF n > 0 THEN
    RAISE EXCEPTION '還有 % 筆地標坐落於這棟：先把它們改到保留的那一棟，再標為重複', n;
  END IF;
  -- 它自己的坐落於、歸屬於結束（使用者選）；歷史關係（接續、拆自…）照舊
  UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
  WHERE from_feature = p_dup AND rel_type IN ('located_in', 'grouped_in') AND valid_to IS NULL;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (p_dup, p_keep, 'duplicate_of', today, 'confirmed');
  UPDATE core.feature SET status = 'duplicate', exist_to = COALESCE(exist_to, today),
                          exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
  WHERE id = p_dup;
  PERFORM edit.bump_version(p_dup);
END
$$;

CREATE OR REPLACE FUNCTION edit.unmark_duplicate(p_dup bigint, p_base integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE today date := core.today_tw();
BEGIN
  PERFORM edit.require_actor();
  PERFORM edit.check_version(p_dup, p_base);
  IF (SELECT status FROM core.feature WHERE id = p_dup) IS DISTINCT FROM 'duplicate' THEN
    RAISE EXCEPTION '這一筆不是「重複」，不用取消';
  END IF;
  UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
  WHERE from_feature = p_dup AND rel_type = 'duplicate_of' AND valid_to IS NULL;
  -- 改回使用中、清掉結束日期；標為重複時結束的坐落於、歸屬於不還原（使用者選：要的話再重選）
  UPDATE core.feature SET status = 'active', exist_to = NULL, exist_to_prec = NULL WHERE id = p_dup;
  PERFORM edit.bump_version(p_dup);
END
$$;

-- ============================================================
-- 4. 從建物這邊解除坐落於：記成否決（0017 的做法），那一筆地標的版本號 +1
-- ============================================================
CREATE OR REPLACE FUNCTION edit.reject_occupant(p_building bigint, p_landmark bigint, p_landmark_base integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
BEGIN
  PERFORM edit.require_actor();
  PERFORM edit.check_version(p_landmark, p_landmark_base);
  UPDATE core.feature_relation SET review_status = 'rejected'
  WHERE from_feature = p_landmark AND to_feature = p_building AND rel_type = 'located_in'
    AND valid_to IS NULL AND review_status <> 'rejected';
  IF NOT FOUND THEN
    RAISE EXCEPTION '「%」已經不坐落於這棟（可能已被別人改了），請重新載入',
      COALESCE((SELECT name FROM core.feature WHERE id = p_landmark), '#' || p_landmark);
  END IF;
  PERFORM edit.bump_version(p_landmark);
END
$$;

-- ============================================================
-- 5. 權限：只給後端；內部用的不給任何角色（踩過的坑第四節）
-- ============================================================
REVOKE ALL ON FUNCTION edit.relation_item(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.feature_relations(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.set_group(bigint, bigint, boolean, bigint, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.mark_duplicate(bigint, integer, bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.unmark_duplicate(bigint, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.reject_occupant(bigint, bigint, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.feature_relations(bigint) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.set_group(bigint, bigint, boolean, bigint, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.mark_duplicate(bigint, integer, bigint) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.unmark_duplicate(bigint, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.reject_occupant(bigint, bigint, integer) TO fgis_app;
