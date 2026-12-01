-- 0035 建物的分類（0033）的審查修正（db-migration-reviewer 2026-10-17）
--
-- 0033 寫在雲端、沒在資料庫跑過；審查後在本機修正，還沒提交就部署，NAS 以修正前的版本套用（踩過的坑第五節）。
-- 已套用的檔不能改，結構上的修正放這一號。資料：0033 原版拿掉 house_type 時範圍過大、會把 JSON null 轉存成
-- house_type_unmapped，但 NAS 套用前查過（2026-10-17）304,823 棟的 house_type 全部是字串 1～6、與 raw.B1B 相同，
-- 沒有 JSON null、也沒有非建物帶 house_type，結果與修正後的版本相同，不必補救資料。
--
-- 1. 房屋型態對照一對一（唯一索引）：後台合併兩個房屋細類時對照會改指向目的分類（0027 admin.merge_type），
--    目的分類就有兩個代碼，pub.building 同一個 id 出現兩列（GeoServer 主鍵、圖磚、編輯頁都重複，不報錯）。
-- 2. 對照表影響圖磚（pub.building 的 house_type 由它取得）：照 0018 加清快取的觸發器。
-- 3. 編輯頁不能選整理中、已淘汰的房屋細類（core.house_type_class 檢查分類狀態；0026 的規則）。
-- 4. pub.building 排除「不在地圖上顯示」的房屋細類（0031 起後台管整棵樹，可對細類設不顯示，原本地圖照畫）。
-- 5. 「另畫地標點用的次要分類」寫成一個 view（core.v_cross_secondary），pub.landmark_point、pub.building、admin.v_featured 共用：
--    原本三處各寫一份（pub.building 那份不排序、不看不顯示），而且是每一列各查一次的 LATERAL。
--    現在先算好再以 id 等號連結；符合條件的列很少（三種分類），可以雜湊連結。
--    行為的差別：最優先的那個次要分類設了不顯示時，改用下一個（原本整個不畫點）。

SET LOCAL fgis.source = 'seed:0035';
SET LOCAL fgis.reason = '0035 建物的分類（0033）的審查修正';

-- ============================================================
-- 1、2. 房屋型態對照
-- ============================================================
CREATE UNIQUE INDEX IF NOT EXISTS feature_type_mapping_b1b_type_uq
  ON core.feature_type_mapping (feature_type_code) WHERE scheme_code = 'TC_BLD_B1B';
CREATE UNIQUE INDEX IF NOT EXISTS feature_type_mapping_b1b_code_uq
  ON core.feature_type_mapping (external_code) WHERE scheme_code = 'TC_BLD_B1B';

-- 對照表開始影響圖磚（pub.building 的 house_type 由它取得，tile_building 輸出這個欄位）：照 0018 加清快取的觸發器
DROP TRIGGER IF EXISTS t99_tiles_notify ON core.feature_type_mapping;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON core.feature_type_mapping
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();

-- ============================================================
-- 3. 房屋型態碼 → 分類
-- ============================================================
CREATE OR REPLACE FUNCTION core.house_type_class(p_code text) RETURNS text
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE c text; st text;
BEGIN
  IF NULLIF(btrim(p_code), '') IS NULL THEN
    RETURN 'STR.BLD';
  END IF;
  SELECT m.feature_type_code, t.state INTO c, st
  FROM core.feature_type_mapping m JOIN core.feature_type t ON t.code = m.feature_type_code
  WHERE m.scheme_code = 'TC_BLD_B1B' AND m.external_code = btrim(p_code);
  IF c IS NULL THEN
    RAISE EXCEPTION '房屋型態不正確：%（請從選單選）', p_code USING ERRCODE = 'check_violation';
  END IF;
  IF st IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION '房屋型態「%」目前不能選（分類%）', p_code, CASE st WHEN 'sorting' THEN '整理中' ELSE '已淘汰' END
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN c;
END $$;
REVOKE ALL ON FUNCTION core.house_type_class(text) FROM PUBLIC;

-- ============================================================
-- 4、5. 對外的 view（本體從 0033 原樣複製，只改註明 0035 的地方；欄位不變）
-- ============================================================
CREATE OR REPLACE VIEW core.v_cross_secondary AS
SELECT DISTINCT ON (fc.feature_id) fc.feature_id, fc.type_code
FROM core.feature_class fc
JOIN core.feature_type t ON t.code = fc.type_code
WHERE NOT fc.is_primary AND t.cross_main_rank IS NOT NULL AND NOT t.hidden_eff
ORDER BY fc.feature_id, t.cross_main_rank, fc.type_code;

CREATE OR REPLACE VIEW pub.landmark_point AS
SELECT
  vf.id,
  vf.name,
  sn.short_name,
  pt.code                                AS type_code,
  COALESCE(vf.display_rank, d.sort_key)          AS sort_key,
  COALESCE(fl.min_zoom, an.min_zoom, d.min_zoom) AS min_zoom,
  COALESCE(an.max_zoom, d.max_zoom)              AS max_zoom,
  COALESCE(fl.label_min_zoom, d.label_min_zoom)  AS label_min_zoom,
  d.label_field,
  d.style_key,
  left(vf.village_code, 5)               AS county_code,
  left(vf.village_code, 8)               AS town_code,
  vf.village_code,
  (an.feature_id IS NULL)                AS is_derived,
  vf.rep_point                           AS geom,
  (fl.feature_id IS NOT NULL)            AS is_featured
FROM core.v_visible_feature vf
LEFT JOIN core.v_cross_secondary xs ON xs.feature_id = vf.id
LEFT JOIN LATERAL (SELECT CASE WHEN vf.is_landmark THEN vf.primary_type ELSE xs.type_code END AS code) pt ON true
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id
LEFT JOIN LATERAL (
  SELECT a.feature_id, a.min_zoom, a.max_zoom FROM core.feature_geom a
  WHERE a.feature_id = vf.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = pt.code
WHERE vf.rep_point IS NOT NULL
  AND pt.code IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th
                  WHERE th.code = pt.code);

CREATE OR REPLACE VIEW pub.building AS
SELECT
  vf.id,
  vf.name,
  vf.primary_type                     AS type_code,
  hm.external_code                    AS house_type,   -- 0033：由分類（房屋型態細類）對照回臺中市代碼
  vf.attrs ->> 'structure'            AS structure,
  CASE WHEN jsonb_typeof(vf.attrs -> 'floors_above') = 'number'
       THEN round((vf.attrs ->> 'floors_above')::numeric)::int END AS floors_above,
  left(vf.village_code, 5)            AS county_code,
  left(vf.village_code, 8)            AS town_code,
  vf.village_code,
  COALESCE(fg.min_zoom, d.min_zoom)   AS min_zoom,
  COALESCE(fg.max_zoom, d.max_zoom)   AS max_zoom,
  d.z_order,
  d.style_key,
  g.geom,
  sn.short_name,
  d.label_min_zoom,
  d.label_field,
  (bc.feature_id IS NOT NULL)         AS has_landmark_point   -- 名稱由 landmark_point 標，建物面不標
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'footprint'
JOIN core.geom g          ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = 'footprint'
LEFT JOIN core.feature_type_mapping hm ON hm.scheme_code = 'TC_BLD_B1B' AND hm.feature_type_code = vf.primary_type
LEFT JOIN core.v_cross_secondary bc ON bc.feature_id = vf.id
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
WHERE (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%')
  -- 0035：房屋細類可在後台設「不在地圖上顯示」（0031 起後台管整棵樹），建物自己的分類也要排除
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden bh WHERE bh.code = vf.primary_type)
  AND NOT EXISTS (SELECT 1 FROM core.v_landmark_face lf
                  WHERE lf.geom_id = g.id AND lf.role = 'footprint' AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = lf.primary_type));

CREATE OR REPLACE VIEW admin.v_featured AS
SELECT fl.feature_id, f.name, f.status, fc.type_code, t.name_zh AS type_name,
       left(f.village_code, 5) AS county_code, left(f.village_code, 8) AS town_code, f.village_code,
       fl.min_zoom, fl.label_min_zoom, fl.reason,
       -- 分類設定的級數（與 pub.landmark_point 的 COALESCE 去掉精選那一項相同）
       COALESCE(an.min_zoom, d.min_zoom) AS default_min_zoom,
       d.label_min_zoom                  AS default_label_min_zoom,
       f.rep_point,
       CASE
         WHEN NOT EXISTS (SELECT 1 FROM pub.landmark_point lp WHERE lp.id = fl.feature_id) THEN 'hidden'
         WHEN fl.min_zoom > COALESCE(an.min_zoom, d.min_zoom) OR fl.label_min_zoom > d.label_min_zoom THEN 'later'
         WHEN (fl.min_zoom IS NULL OR fl.min_zoom >= COALESCE(an.min_zoom, d.min_zoom))
          AND (fl.label_min_zoom IS NULL OR fl.label_min_zoom >= d.label_min_zoom) THEN 'no_effect'
       END AS issue
FROM core.featured_landmark fl
JOIN core.feature f ON f.id = fl.feature_id
LEFT JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
LEFT JOIN core.feature_type t ON t.code = fc.type_code
LEFT JOIN LATERAL (
  SELECT a.min_zoom FROM core.feature_geom a
  WHERE a.feature_id = f.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
-- 顯示用的分類與 pub.landmark_point 相同（0033）：主分類是地標類就用它，否則用 cross_main_rank 最小的可跨主要分類的次要分類
LEFT JOIN core.v_cross_secondary xs ON xs.feature_id = f.id
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = CASE WHEN split_part(fc.type_code, '.', 1) = 'LMK' THEN fc.type_code ELSE xs.type_code END;
