-- 0044 建物的結構、地上樓層搬成「房屋」分類的屬性欄位（決策紀錄第 20 條 2026-10-18 補充第 4 點；使用者決定這一輪一起搬）
--
-- 1. 代碼表「房屋結構」（臺中市建物資料 B1C：1 木造、2 磚造、3 鐵架搭建、4 R.C.（及鋼骨）、5 其他；決策紀錄第 7 條）。
-- 2. 「房屋」（STR.BLD）的欄位：結構（代碼表）、地上樓層（整數 0～200 層）。房屋型態本來就是分類（0033），不是欄位。
-- 3. 既有的值從 feature.attrs 搬到主分類那一列的 attrs（鍵是欄位編號），搬完從 feature.attrs 拿掉（只留一份）。
-- 4. pub.building、edit.building 的 structure、floors_above 欄位名稱與型別不變，改讀新的位置：GeoServer、圖磚、
--    一致性驗收、編輯 API 不用改。edit.trg_building 改寫新的位置。core.v_visible_feature 最後加 primary_attrs 一欄。
-- 本體由 tools/dev/mk_0044.py 從 0007、0033、0035 複製後替換產生（不要手改這個檔：改產生程式再重新產生）。

SET LOCAL fgis.source = 'seed:0044';
SET LOCAL fgis.reason = '0044 建物屬性搬成分類屬性欄位';

-- ============================================================
-- 1. 代碼表與欄位
-- ============================================================
INSERT INTO core.code_list (code, name_zh, note) VALUES
  ('building_structure', '房屋結構', '臺中市建物資料 B1C 房屋結構碼（決策紀錄第 7 條）')
ON CONFLICT (code) DO NOTHING;
INSERT INTO core.code_list_item (list_code, code, name_zh, sort_order) VALUES
  ('building_structure', '1', '木造', 10), ('building_structure', '2', '磚造', 20), ('building_structure', '3', '鐵架搭建', 30),
  ('building_structure', '4', 'R.C.（及鋼骨）', 40), ('building_structure', '5', '其他', 50)
ON CONFLICT (list_code, code) DO NOTHING;
INSERT INTO core.type_attr_def (type_code, code, name_zh, data_type, code_list, sort_order, note) VALUES
  ('STR.BLD', 'structure', '結構', 'code', 'building_structure', 10, '臺中市建物資料 B1C')
ON CONFLICT (type_code, code) DO NOTHING;
INSERT INTO core.type_attr_def (type_code, code, name_zh, data_type, unit, min_value, max_value, sort_order, note) VALUES
  ('STR.BLD', 'floors_above', '地上樓層', 'integer', '層', 0, 200, 20, '臺中市建物資料 B1D（0 存成沒填）')
ON CONFLICT (type_code, code) DO NOTHING;

-- ============================================================
-- 2. 搬資料：feature.attrs → 主分類那一列（只有主分類是房屋或它的細類的）
-- ============================================================
DO $$
DECLARE ks text; kf text; n_class bigint; n_feat bigint; t0 timestamptz := clock_timestamp();
BEGIN
  SELECT id::text INTO ks FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'structure';
  SELECT id::text INTO kf FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'floors_above';
  CREATE TEMP TABLE t0044 ON COMMIT DROP AS
  SELECT f.id, jsonb_strip_nulls(jsonb_build_object(
           ks, f.attrs -> 'structure',
           kf, CASE WHEN jsonb_typeof(f.attrs -> 'floors_above') = 'number' THEN to_jsonb(round((f.attrs ->> 'floors_above')::numeric)::int) END)) AS a
  FROM core.feature f
  JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary AND (fc.type_code = 'STR.BLD' OR fc.type_code LIKE 'STR.BLD.%')
  WHERE f.attrs ?| ARRAY['structure', 'floors_above'];
  UPDATE core.feature_class fc SET attrs = fc.attrs || t.a
  FROM t0044 t WHERE fc.feature_id = t.id AND fc.is_primary AND t.a <> '{}';
  GET DIAGNOSTICS n_class = ROW_COUNT;
  UPDATE core.feature f SET attrs = f.attrs - 'structure' - 'floors_above' FROM t0044 t WHERE f.id = t.id;
  GET DIAGNOSTICS n_feat = ROW_COUNT;
  RAISE NOTICE '0044：% 筆建物的屬性搬到分類，% 筆圖徵拿掉舊鍵（%）', n_class, n_feat, clock_timestamp() - t0;
END $$;

-- ============================================================
-- 3. view 與觸發器改讀寫新的位置
-- ============================================================
CREATE OR REPLACE VIEW core.v_visible_feature AS
SELECT f.id, f.name, f.status, f.exist_from, f.exist_from_prec, f.exist_to, f.exist_to_prec, f.village_code,
       f.attrs, f.display_rank, f.provenance, f.version, f.created_at, f.created_by, f.updated_at, f.updated_by,
       fc.type_code AS primary_type,
       f.rep_point,
       (fc.type_code = 'LMK' OR fc.type_code LIKE 'LMK.%') AS is_landmark,
       fc.attrs AS primary_attrs   -- 0044：主分類那一條路徑的屬性（鍵是欄位編號）
FROM core.feature f
JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
JOIN ref.feature_status s  ON s.code = f.status AND s.is_visible;


CREATE OR REPLACE VIEW pub.building AS
SELECT
  vf.id,
  vf.name,
  vf.primary_type                     AS type_code,
  hm.external_code                    AS house_type,   -- 0033：由分類（房屋型態細類）對照回臺中市代碼
  vf.primary_attrs ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure') AS structure,
  (vf.primary_attrs ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'))::int AS floors_above,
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


CREATE OR REPLACE VIEW edit.building AS
SELECT
  f.id,
  f.name,
  hm.external_code                               AS house_type,   -- 0033：房屋型態是分類
  pc.attrs ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure') AS structure,
  (pc.attrs ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'))::int AS floors_above,
  (lb.feature_id IS NOT NULL)                    AS is_landmark_building,
  f.status,
  fo.footprint_of,                                -- 以這棟建物為範圍的營業中地標（可修改：連上／拿掉）
  sh.shared_by,                                   -- 共用這個形狀的其他圖徵（只讀；改形狀前提示）
  f.version,
  NULL::integer                                  AS base_version,   -- 更新時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  g.geom
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'STR.BLD' OR pc.type_code LIKE 'STR.BLD.%')
JOIN core.feature_geom fg ON fg.feature_id = f.id AND fg.role = 'footprint'
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.feature_type_mapping hm ON hm.scheme_code = 'TC_BLD_B1B' AND hm.feature_type_code = pc.type_code
LEFT JOIN core.feature_class lb ON lb.feature_id = f.id AND lb.type_code = 'LMK.BLDG' AND NOT lb.is_primary
LEFT JOIN LATERAL (
  SELECT lf.feature_id AS footprint_of FROM core.v_landmark_face lf
  WHERE lf.geom_id = g.id AND lf.role = 'footprint' AND lf.feature_id <> f.id
  ORDER BY lf.feature_id LIMIT 1
) fo ON true
LEFT JOIN LATERAL (
  SELECT string_agg(COALESCE(x.name, '#' || x.id), '、' ORDER BY x.id) AS shared_by
  FROM core.feature_geom o JOIN core.feature x ON x.id = o.feature_id
  WHERE o.geom_id = g.id AND o.feature_id <> f.id
) sh ON true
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
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN core.today_tw() END;
    INSERT INTO core.feature (name, status, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'), et, CASE WHEN et IS NOT NULL THEN 'D' END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    -- 房屋型態是分類（0033）：沒填的留在「房屋」
    -- 0044：結構、地上樓層是「房屋」的屬性欄位，值存在主分類那一列（觸發器 t05_attrs 檢查代碼表與範圍）
    INSERT INTO core.feature_class (feature_id, type_code, is_primary, attrs)
    VALUES (fid, core.house_type_class(NEW.house_type), true,
            jsonb_strip_nulls(jsonb_build_object((SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure'), NULLIF(btrim(NEW.structure), ''), (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'), NEW.floors_above)));
    IF NEW.is_landmark_building THEN
      INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fid, 'LMK.BLDG', false);
    END IF;
    INSERT INTO core.geom (geom, method_code) VALUES (ng, 'manual_digitize') RETURNING id INTO gid;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fid, gid, 'footprint');
    IF NEW.footprint_of IS NOT NULL THEN
      IF NOT core.is_landmark(NEW.footprint_of) THEN
        RAISE EXCEPTION '以這棟建物為範圍的必須是地標（收到 %）', NEW.footprint_of;
      END IF;
      PERFORM edit.link_footprint(NEW.footprint_of, gid);
      PERFORM edit.bump_version(NEW.footprint_of);   -- 地標的「與建物的關係」變了（H-1）
    END IF;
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
  -- 房屋型態是分類（0033）：改主分類，不寫屬性
  IF NEW.house_type IS DISTINCT FROM OLD.house_type THEN
    UPDATE core.feature_class SET type_code = core.house_type_class(NEW.house_type)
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
  -- 地標性建物（決策第 10 條）
  IF NEW.is_landmark_building IS DISTINCT FROM OLD.is_landmark_building THEN
    IF NEW.is_landmark_building THEN
      INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fid, 'LMK.BLDG', false)
      ON CONFLICT (feature_id, type_code) DO NOTHING;
    ELSE
      DELETE FROM core.feature_class WHERE feature_id = fid AND type_code = 'LMK.BLDG' AND NOT is_primary;
    END IF;
    changed := true;
  END IF;
  -- 以這棟建物為範圍的地標（情境 5、7：多棟建物的主體逐棟連上）
  IF NEW.footprint_of IS DISTINCT FROM OLD.footprint_of THEN
    IF OLD.footprint_of IS NOT NULL THEN
      DELETE FROM core.feature_geom WHERE feature_id = OLD.footprint_of AND geom_id = gid AND role = 'footprint';
      PERFORM edit.check_has_geom(OLD.footprint_of);
      PERFORM edit.bump_version(OLD.footprint_of);
    END IF;
    IF NEW.footprint_of IS NOT NULL THEN
      IF NOT core.is_landmark(NEW.footprint_of) THEN
        RAISE EXCEPTION '以這棟建物為範圍的必須是地標（收到 %）', NEW.footprint_of;
      END IF;
      PERFORM edit.link_footprint(NEW.footprint_of, gid);
      -- 改為範圍後，原本「坐落於」這棟的關係結束
      UPDATE core.feature_relation SET valid_to = GREATEST(core.today_tw(), COALESCE(valid_from, core.today_tw()))
      WHERE from_feature = NEW.footprint_of AND to_feature = fid AND rel_type = 'located_in' AND valid_to IS NULL;
      PERFORM edit.bump_version(NEW.footprint_of);
    END IF;
    changed := true;
  END IF;
  -- 形狀：共用的形狀只存一份，建物與專用整棟的地標同時看到新形狀（情境 2）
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
-- 4. 驗收：建物的 feature.attrs 沒有舊鍵；不是建物卻有這兩個鍵的列出來（不搬、不擋）
-- ============================================================
DO $$
DECLARE n_left bigint; n_other bigint;
BEGIN
  SELECT count(*) INTO n_left FROM core.feature f
  JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary AND (fc.type_code = 'STR.BLD' OR fc.type_code LIKE 'STR.BLD.%')
  WHERE f.attrs ?| ARRAY['structure', 'floors_above'];
  IF n_left > 0 THEN
    RAISE EXCEPTION '0044：還有 % 筆建物的 feature.attrs 有 structure／floors_above', n_left;
  END IF;
  SELECT count(*) INTO n_other FROM core.feature f WHERE f.attrs ?| ARRAY['structure', 'floors_above'];
  IF n_other > 0 THEN
    RAISE NOTICE '0044：% 筆不是建物的圖徵 feature.attrs 有 structure／floors_above，沒有搬（請查）', n_other;
  END IF;
END $$;
