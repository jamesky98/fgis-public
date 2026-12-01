-- 0055 拿掉「範圍」：地標與建物只用「坐落於」（決策紀錄第 27 條，使用者 2026-10-28 決定）
--
-- 1. 既有資料（2026-10-28 NAS 查：705 個連結、703 個地標，都有主點、面都是建物的；tools/check/footprint_to_located_in.sql）：
--    地標的 footprint 連結（有效分類是地標、那個面是某棟建物的建物面）改成「地標坐落於那棟建物」，再拿掉連結。
--    地標都有主點，地圖上的點不動。坐落於的確認狀態：連結的來源是人工的記為已確認，其餘記為自動配對待確認。
--    建物名稱與坐落於它的營業中地標名稱相同（台／臺視為相同）的清空（使用者決定：同一處不標兩次）。
-- 2. 之後不能再連：地標類的分類不允許 footprint（allowed_geom 拿掉），預設連結方式 footprint 改成坐落於；
--    完整性檢查依幾何的有效分類擋（0054）。地標本身是一個構造時（湖心亭：面的分類是棚架）照舊可以。
--    編輯頁的「設成範圍」（edit.link_footprint）改成說明後擋下；edit.building 拿掉「以這棟為範圍的地標」（footprint_of）一欄。
-- 3. pub.building 不再排除「營業中地標的範圍面」（0054 的本體拿掉最後一個條件；欄位不變）。
--    pub.landmark_area 不用改：只剩地標自己畫的區塊（site）。
--
-- 函式與 view 的本體從 0054（pub.building、edit.building、edit.trg_building）、0017（edit.link_footprint 的簽名）複製，只改註明 0055 的地方。

SET LOCAL fgis.source = 'seed:0055';
SET LOCAL fgis.reason = '0055 拿掉範圍：地標與建物只用坐落於（決策紀錄第 27 條）';

-- ============================================================
-- 1. 既有資料
-- ============================================================
CREATE TEMP TABLE t0055 ON COMMIT DROP AS
SELECT fg.feature_id AS lid, fg.geom_id, fg.src,
       (SELECT bg.feature_id FROM core.feature_geom bg
        JOIN core.feature_class bp ON bp.feature_id = bg.feature_id AND bp.is_primary AND (bp.type_code = 'STR.BLD' OR bp.type_code LIKE 'STR.BLD.%')
        WHERE bg.geom_id = fg.geom_id AND bg.role = 'footprint' AND bg.feature_id <> fg.feature_id
        ORDER BY bg.feature_id LIMIT 1) AS bid,
       EXISTS (SELECT 1 FROM core.feature_geom a WHERE a.feature_id = fg.feature_id AND a.role = 'anchor') AS has_anchor
FROM core.feature_geom fg
JOIN core.feature_class lp ON lp.feature_id = fg.feature_id AND lp.is_primary
WHERE fg.role = 'footprint' AND split_part(COALESCE(fg.type_code, lp.type_code), '.', 1) = 'LMK';

DO $$
DECLARE bad text; n_rel int; n_del int; n_name int; t0 timestamptz := clock_timestamp();
BEGIN
  -- 面不是建物的、沒有主點的：2026-10-28 查過都沒有；有的話停下來（要先決定形狀怎麼辦，不默默丟掉位置）
  SELECT string_agg(format('#%s（面 %s%s）', lid, geom_id, CASE WHEN bid IS NULL THEN '不是建物的' ELSE '' END), '；') INTO bad
  FROM t0055 WHERE bid IS NULL OR NOT has_anchor;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0055：這些地標的範圍不能直接改成坐落於（面不是建物的，或地標沒有主點）：%', left(bad, 2000);
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, review_status, evidence, src)
  SELECT DISTINCT ON (t.lid, t.bid) t.lid, t.bid, 'located_in',
         CASE WHEN t.src LIKE 'manual%' THEN 'confirmed' ELSE 'auto' END,
         jsonb_build_object('rule', '0055：範圍改坐落於（決策紀錄第 27 條）', 'geom_id', t.geom_id),
         t.src
  FROM t0055 t
  WHERE NOT EXISTS (SELECT 1 FROM core.feature_relation r
                    WHERE r.from_feature = t.lid AND r.to_feature = t.bid AND r.rel_type = 'located_in' AND r.valid_to IS NULL)
  ORDER BY t.lid, t.bid, t.geom_id;
  GET DIAGNOSTICS n_rel = ROW_COUNT;
  DELETE FROM core.feature_geom fg USING t0055 t
  WHERE fg.feature_id = t.lid AND fg.geom_id = t.geom_id AND fg.role = 'footprint';
  GET DIAGNOSTICS n_del = ROW_COUNT;
  -- 同名：建物名稱與坐落於它的營業中地標相同就清空（名稱不同的保留）
  UPDATE core.feature b SET name = NULL
  FROM core.feature_class bp
  WHERE bp.feature_id = b.id AND bp.is_primary AND (bp.type_code = 'STR.BLD' OR bp.type_code LIKE 'STR.BLD.%')
    AND btrim(COALESCE(b.name, '')) <> ''
    AND EXISTS (SELECT 1 FROM core.feature_relation r JOIN core.v_visible_feature l ON l.id = r.from_feature
                WHERE r.to_feature = b.id AND r.rel_type = 'located_in' AND r.valid_to IS NULL
                  AND replace(btrim(COALESCE(l.name, '')), '台', '臺') = replace(btrim(b.name), '台', '臺'));
  GET DIAGNOSTICS n_name = ROW_COUNT;
  RAISE NOTICE '0055：建坐落於 % 筆、拿掉範圍連結 % 個（% 個地標）、清空同名的建物名稱 % 筆（%）',
    n_rel, n_del, (SELECT count(DISTINCT lid) FROM t0055), n_name, clock_timestamp() - t0;
END $$;

-- ============================================================
-- 2. 地標類不允許 footprint；預設連結方式改坐落於
-- ============================================================
UPDATE core.feature_type SET allowed_geom = array_remove(allowed_geom, 'footprint')
WHERE (code = 'LMK' OR code LIKE 'LMK.%') AND 'footprint' = ANY (allowed_geom);
UPDATE core.feature_type SET default_link = 'located_in'
WHERE (code = 'LMK' OR code LIKE 'LMK.%') AND default_link = 'footprint';

-- 編輯頁的「設成範圍」（edit.set_link 與 0054 之前的建物編輯都經過這裡）：說明後擋下
CREATE OR REPLACE FUNCTION edit.link_footprint(p_landmark bigint, p_geom bigint) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION '「範圍（使用整棟）」已取消（決策紀錄第 27 條）：地標與建物的關係請選「坐落於」'
    USING ERRCODE = 'check_violation';
END
$$;

-- ============================================================
-- 3. 建物圖層：不再排除地標的範圍面
-- ============================================================
CREATE OR REPLACE VIEW pub.building AS
SELECT
  vf.id,
  vf.name,
  COALESCE(fg.type_code, vf.primary_type) AS type_code,
  hm.external_code                    AS house_type,   -- 0033：由分類（房屋型態細類）對照回臺中市代碼；棚架沒有代碼
  COALESCE(ba.attrs, vf.primary_attrs) ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure') AS structure,
  (COALESCE(ba.attrs, vf.primary_attrs) ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'))::int AS floors_above,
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
  -- 名稱由 landmark_point 標，建物面不標：有分類是地標類的主點（0054；例如主點是古蹟。原本是 core.v_cross_secondary 的地標性建物）
  EXISTS (SELECT 1 FROM core.feature_geom a
          WHERE a.feature_id = vf.id AND a.role = 'anchor' AND split_part(COALESCE(a.type_code, vf.primary_type), '.', 1) = 'LMK'
            AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden ah WHERE ah.code = COALESCE(a.type_code, vf.primary_type))) AS has_landmark_point
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'footprint'
JOIN core.geom g          ON g.id = fg.geom_id
LEFT JOIN core.feature_class ba ON ba.feature_id = vf.id AND ba.type_code = fg.type_code   -- 幾何自己指定分類時
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = 'footprint'
LEFT JOIN core.feature_type_mapping hm ON hm.scheme_code = 'TC_BLD_B1B' AND hm.feature_type_code = COALESCE(fg.type_code, vf.primary_type)
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
WHERE (COALESCE(fg.type_code, vf.primary_type) = 'STR.BLD' OR COALESCE(fg.type_code, vf.primary_type) LIKE 'STR.BLD.%')
  -- 0035：房屋細類可在後台設「不在地圖上顯示」（0031 起後台管整棵樹），建物自己的分類也要排除
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden bh WHERE bh.code = COALESCE(fg.type_code, vf.primary_type));
  -- 0055：不再排除「營業中地標的範圍面」——地標不再連結建物的面（決策紀錄第 27 條）

-- ============================================================
-- 4. 編輯頁：建物拿掉「以這棟為範圍的地標」（0054 第 7 段的本體，拿掉 footprint_of）
-- ============================================================
-- 少一欄，CREATE OR REPLACE 做不到：DROP 再建，觸發器與權限在本段最後重建
DROP VIEW IF EXISTS edit.building;
CREATE VIEW edit.building AS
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
  pc.type_code                                   -- 0054：建物的分類（可改；棚架從這裡選）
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
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN core.today_tw() END;
    INSERT INTO core.feature (name, status, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'), et, CASE WHEN et IS NOT NULL THEN 'D' END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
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

DROP TRIGGER IF EXISTS t10_edit ON edit.building;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.building
  FOR EACH ROW EXECUTE FUNCTION edit.trg_building();
GRANT SELECT, INSERT, UPDATE, DELETE ON edit.building TO fgis_app;

-- ============================================================
-- 5. 驗收
-- ============================================================
DO $$
DECLARE n_fp int; n_lost int; n_rel int;
BEGIN
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT count(*) INTO n_fp FROM core.feature_geom fg JOIN core.feature_class lp ON lp.feature_id = fg.feature_id AND lp.is_primary
  WHERE fg.role = 'footprint' AND split_part(COALESCE(fg.type_code, lp.type_code), '.', 1) = 'LMK';
  -- 轉換的地標都還在地標點（位置由主點決定，不變）
  SELECT count(DISTINCT t.lid) INTO n_lost FROM t0055 t
  WHERE NOT EXISTS (SELECT 1 FROM pub.landmark_point p WHERE p.id = t.lid);
  SELECT count(*) INTO n_rel FROM (SELECT DISTINCT lid, bid FROM t0055) t
  WHERE NOT EXISTS (SELECT 1 FROM core.feature_relation r WHERE r.from_feature = t.lid AND r.to_feature = t.bid AND r.rel_type = 'located_in' AND r.valid_to IS NULL);
  IF n_fp > 0 OR n_lost > 0 OR n_rel > 0 THEN
    RAISE EXCEPTION '0055 驗收失敗：還有地標的範圍連結 % 個、不在地標點的 % 個、沒建坐落於的 % 對', n_fp, n_lost, n_rel;
  END IF;
  RAISE NOTICE '0055 驗收：% 個地標都改成坐落於、都還在地標點', (SELECT count(DISTINCT lid) FROM t0055);
END $$;

ANALYZE core.feature_geom;
ANALYZE core.feature_relation;
