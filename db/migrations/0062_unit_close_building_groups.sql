-- 0062 單位歇業時，底下的建物不擋、它們的 Group 一起結束；結束的 Group 列進關係樹的歷史
--      （決策紀錄第 26 條 2026-10-29「多棟的單位」補充，使用者決定）
--
-- 起因：中友百貨、秀泰廣場改成「棟名填在建物上、地標以 Group 收建物」之後（2026-10-29），父圖徵歇業的檢查（0058）把建物也算成
-- 使用中的子圖徵：改成歇業被擋下、列出的是建物；「全部一起歇業」會把建物也改成歇業——百貨收了，建物還在。
-- 使用者推演「A、B 棟賣給另一家百貨」後決定：建物的 Group 在單位歇業時結束（否則 A 棟會同時歸屬於歇業的中友百貨與新百貨，
-- 過時的關係不手動解除就一直留著），結束的 Group 改在「歷史」看得到。沒選的：Group 保留（重新營業時自動回來）。
--
-- 1. edit.check_no_active_parts、edit.active_parts_of 不算建物子圖徵（主分類是 STR.BLD 或其下）；地標等其他子圖徵照舊擋下並列出。
-- 2. 圖徵的狀態改成歇業、已消失（edit.is_terminal，與結束坐落於同一個條件）時，以建物為子圖徵的 Group 一起結束
--    （結束日＝圖徵的結束日期，沒有就今天）。做成 core.feature 的觸發器 t50_end_building_groups：表單改狀態、刪除改歇業、
--    全部一起歇業（edit.close_with_parts）、匯入，每條路都會經過。建物的版本號不變（同 edit.set_group：另一筆不動）。
--    重新營業不自動恢復（要的話重新加 Group）。標為重複照舊：底下有任何子圖徵（含建物）都擋，先處理。
-- 3. edit.feature_relations 的歷史多列已結束的 Group（兩個方向），包括手動解除的。
--
-- 本體複製自：edit.check_no_active_parts、edit.active_parts_of（0058）、edit.feature_relations（0061），只改註明 0062 的地方。
-- 改壞開關（冒煙測試檔頭）：close_counts_buildings、parts_list_buildings、close_keeps_bldg_group、history_no_group（第 218 項）；
-- relations_no_history（第 213 項）的改壞字串跟著改。

SET LOCAL fgis.source = 'seed:0062';
SET LOCAL fgis.reason = '0062 單位歇業：建物子圖徵不擋、Group 結束、歷史列出（決策紀錄第 26 條）';

-- ============================================================
-- 1. 父圖徵歇業的檢查不算建物
-- ============================================================
CREATE OR REPLACE FUNCTION edit.check_no_active_parts(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE names text;
BEGIN
  PERFORM 1 FROM core.feature WHERE id = p_id FOR NO KEY UPDATE;   -- 與「歸到它底下」排隊
  SELECT string_agg(COALESCE(vf.name, '#' || vf.id), '、' ORDER BY vf.id) INTO names
  FROM core.feature_relation r JOIN core.v_visible_feature vf ON vf.id = r.from_feature
  WHERE r.to_feature = p_id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
    AND NOT (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%');   -- 0062：建物不擋（歇業時 Group 結束）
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
    AND NOT (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%')   -- 0062：建物不列（不跟著一起歇業）
  ORDER BY vf.id
$$;

-- ============================================================
-- 2. 歇業、已消失時，建物子圖徵的 Group 結束
-- ============================================================
CREATE OR REPLACE FUNCTION edit.trg_end_building_groups() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE d date := COALESCE(NEW.exist_to, core.today_tw());
BEGIN
  UPDATE core.feature_relation r SET valid_to = GREATEST(d, COALESCE(r.valid_from, d))
  WHERE r.to_feature = NEW.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
    AND EXISTS (SELECT 1 FROM core.feature_class bc
                WHERE bc.feature_id = r.from_feature AND bc.is_primary
                  AND (bc.type_code = 'STR.BLD' OR bc.type_code LIKE 'STR.BLD.%'));
  RETURN NULL;
END
$$;
REVOKE ALL ON FUNCTION edit.trg_end_building_groups() FROM PUBLIC;

DROP TRIGGER IF EXISTS t50_end_building_groups ON core.feature;
CREATE TRIGGER t50_end_building_groups AFTER UPDATE OF status ON core.feature
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status AND edit.is_terminal(NEW.status) AND NOT edit.is_terminal(OLD.status))
  EXECUTE FUNCTION edit.trg_end_building_groups();

-- ============================================================
-- 3. 關係樹的歷史列出已結束的 Group
-- ============================================================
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
    -- 0062：已結束的 Group 也列（兩個方向：曾歸屬於、曾在底下的；歇業時自動結束的與手動解除的都算）
    'history', COALESCE((SELECT jsonb_agg(j ORDER BY valid_from DESC NULLS LAST, id DESC) FROM it
                         WHERE rel_type IN ('successor_of', 'split_from', 'merged_into', 'duplicate_of')
                            OR (rel_type = 'grouped_in' AND valid_to IS NOT NULL)), '[]'))
  WHERE EXISTS (SELECT 1 FROM core.feature WHERE id = p_id)
$$;
