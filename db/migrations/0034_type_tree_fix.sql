-- 0034 分類樹（0031）的審查修正（db-migration-reviewer 2026-10-17）
--
-- 0031 寫在雲端、沒在資料庫跑過；審查前就因部署腳本只部署已提交的版本而套用到 NAS（踩過的坑第五節），
-- 所以修正放在這一號，不改已套用的 0031。
--
-- 1. 上層展開的遞迴沒有深度上限：t05_tree_check 被繞過（冒煙測試的改壞開關 tree_check_off 關掉它、
--    或兩個交易各改一半的上層）而形成循環時會無限遞迴——冒煙測試卡住、暫存檔一直寫進 SSD。
--    加上限後，循環會讓同一對 (type_code, ancestor) 出現兩次、撞主鍵報錯。
--    兩個交易同時改分類表時整張刪掉重建會撞主鍵：開頭排隊。
-- 2. 地形 7 碼 9910200、9910300、9910500 各對到兩個分類：0031 自動依新分類代碼產生 exact 對照
--    （LMK.9910200 等），又明列了較早寫的 narrower 對照到 LMK.GOV.OFFICE；之後依地形碼匯入時分類不確定。
--    拿掉明列的那三列（新分類是 0031 為這三個碼建的，以它為準）。

SET LOCAL fgis.source = 'seed:0034';
SET LOCAL fgis.reason = '0034 分類樹（0031）的審查修正';

CREATE OR REPLACE FUNCTION core.trg_type_ancestor_refresh() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  -- 兩個交易同時改分類表時排隊（整張刪掉重建，同時做會撞主鍵）
  PERFORM pg_advisory_xact_lock(hashtext('core.type_ancestor'));
  DELETE FROM core.type_ancestor;
  INSERT INTO core.type_ancestor (type_code, ancestor, depth)
  WITH RECURSIVE a AS (
    SELECT code AS type_code, code AS ancestor, parent_code, 0 AS depth FROM core.feature_type
    UNION ALL
    SELECT a.type_code, t.code, t.parent_code, a.depth + 1
    FROM a JOIN core.feature_type t ON t.code = a.parent_code
    -- 深度上限：形成循環時不會無限遞迴，而是同一對 (type_code, ancestor) 出現兩次、撞主鍵報錯
    WHERE a.depth < 32
  )
  SELECT type_code, ancestor, depth FROM a;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_type_ancestor_refresh() FROM PUBLIC;

DELETE FROM core.feature_type_mapping
WHERE scheme_code = 'TOPO7' AND external_code IN ('9910200', '9910300', '9910500') AND feature_type_code = 'LMK.GOV.OFFICE';

-- 驗收：每個地形 7 碼最多對到一個分類
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(external_code, '、') INTO bad FROM (
    SELECT external_code FROM core.feature_type_mapping WHERE scheme_code = 'TOPO7' GROUP BY external_code HAVING count(*) > 1) x;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0034：地形 7 碼對到不只一個分類：%', bad;
  END IF;
END $$;
