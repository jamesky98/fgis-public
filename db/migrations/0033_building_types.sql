-- 0033 建物的分類與次要分類的規則（決策紀錄第 20 條補充，使用者 2026-10-16 決定）
--
-- 1. 房屋型態是分類，不是屬性：房屋（STR.BLD）底下六個細類，對照臺中市建物資料的房屋型態碼（TC_BLD_B1B）。
--    既有 30 萬棟依 attrs.house_type 分到細類，然後從屬性拿掉（只留分類一處；原值仍在 attrs.raw.B1B）。型態不明的留在「房屋」。
--    0031 照地形分類建的「永久性、建築中、臨時性」三個細類刪除：建築中是生命週期狀態（已有「興建中」），
--    永久性／臨時性是構造的性質（之後由分類的屬性欄位表達）。
--    對外的欄位不變：pub.building、edit.building 的 house_type 改由分類對照回代碼，編輯頁改型態就是改主分類。
-- 2. 次要分類的規則（寫在提交時的完整性檢查，所有寫入路徑都擋）：次要分類要和主分類同一個主要分類；
--    例外是標記可跨主要分類的地標分類（cross_main_rank）：古蹟及紀念性場所 10、觀光景點 20、地標性建物 90（退路，最後才用）。
--    這些分類描述它本身的性質（日月潭這座湖是景點、臺中州廳這棟房子是古蹟）；有經營者、會歇業搬家的機能分類要另建地標。
-- 3. 地圖：形狀依主分類畫；有可跨主要分類的次要分類時，另在地標點層畫一個點，依那個次要分類的樣式與比例尺
--    （原本只有建物＋地標性建物，推廣到任何主要分類）。同時有幾個時取 cross_main_rank 最小的。
--    使用者原本同意「依排擠順序」，但三個分類的預設排擠順序都是 30（0014），分不出先後，而且地標性建物是退路必須最後，
--    所以用分類表上的一個順序值，規則仍只在資料庫一處。
-- 4. 後台合併、移轉一次超過系統參數 admin.reclass_max（預設 5,000 筆）就擋下（一次搬 30 萬筆會鎖住大量資料、後台逾時）。
--
-- 套用時間：第 1 點要改 30 萬筆分類與屬性（各自觸發提交時的完整性檢查），預計數分鐘；正式環境選停機時段。
-- 異動紀錄在這兩段只記主鍵（fgis.change_log=keys，原本就為大量匯入設計，只限擁有者）。
-- 既有的地標性建物（49 棟）怎麼改（古蹟改次要分類「古蹟」、車站站體視是否已有車站地標而定）：資料專屬，不放 migration，
-- 先以 tools/check/landmark_buildings.sql 列出給使用者確認，再以 db/seed 套用。

SET LOCAL fgis.source = 'seed:0033';
SET LOCAL fgis.reason = '0033 建物的分類與次要分類的規則（決策紀錄第 20 條補充）';

-- ============================================================
-- 1. 可跨主要分類的次要分類
-- ============================================================
ALTER TABLE core.feature_type ADD COLUMN IF NOT EXISTS cross_main_rank smallint;
ALTER TABLE core.feature_type DROP CONSTRAINT IF EXISTS feature_type_cross_main_check;
ALTER TABLE core.feature_type ADD CONSTRAINT feature_type_cross_main_check
  CHECK (cross_main_rank IS NULL OR (cross_main_rank BETWEEN 1 AND 999 AND split_part(code, '.', 1) = 'LMK'));
COMMENT ON COLUMN core.feature_type.cross_main_rank IS
  '可當其他主要分類圖徵的次要分類（描述它本身性質的地標分類）；數字小的優先決定地標點的樣式。NULL＝不可（0033）';
UPDATE core.feature_type SET cross_main_rank = v.r FROM (VALUES
  ('LMK.PUB.HERITAGE', 10), ('LMK.PUB.ATTRACTION', 20), ('LMK.BLDG', 90)) v(c, r)
WHERE code = v.c;

-- 既有資料先檢查：有違反新規則的就列出來並中止（不會默默留著）
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(format('#%s %s（主 %s、次 %s）', s.feature_id, COALESCE(f.name, ''), p.type_code, s.type_code), '；') INTO bad
  FROM core.feature_class s
  JOIN core.feature_class p ON p.feature_id = s.feature_id AND p.is_primary
  JOIN core.feature_type st ON st.code = s.type_code
  JOIN core.feature f ON f.id = s.feature_id
  WHERE NOT s.is_primary AND split_part(s.type_code, '.', 1) <> split_part(p.type_code, '.', 1) AND st.cross_main_rank IS NULL;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0033：這些圖徵的次要分類和主分類不屬於同一個主要分類，請先處理（另建地標）：%', left(bad, 2000);
  END IF;
END $$;

CREATE OR REPLACE FUNCTION core.check_feature_integrity(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  n   integer;
  bad text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature WHERE id = p_id) THEN
    RETURN;
  END IF;
  SELECT count(*) INTO n FROM core.feature_class WHERE feature_id = p_id AND is_primary;
  IF n <> 1 THEN
    RAISE EXCEPTION '圖徵 % 必須恰好有一個主分類（目前 % 個）', p_id, n;
  END IF;
  -- 幾何角色由主分類決定（0010）
  SELECT fg.role INTO bad
  FROM core.feature_geom fg
  WHERE fg.feature_id = p_id
    AND NOT EXISTS (
      SELECT 1 FROM core.feature_class fc
      WHERE fc.feature_id = p_id AND fc.is_primary AND fg.role = ANY (COALESCE(core.type_allowed_roles(fc.type_code), '{}'))
    )
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的主分類不允許幾何角色 %', p_id, bad;
  END IF;
  -- 次要分類（0033，決策紀錄第 20 條補充）：與主分類同一個主要分類；例外是標記可跨主要分類的地標分類
  -- （地標性建物、觀光景點、古蹟及紀念性場所：描述它本身的性質）。有經營者、會歇業搬家的機能分類要另建地標
  SELECT s.type_code INTO bad
  FROM core.feature_class s
  JOIN core.feature_class p ON p.feature_id = s.feature_id AND p.is_primary
  JOIN core.feature_type st ON st.code = s.type_code
  WHERE s.feature_id = p_id AND NOT s.is_primary
    AND split_part(s.type_code, '.', 1) <> split_part(p.type_code, '.', 1)
    AND st.cross_main_rank IS NULL
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的次要分類 % 和主分類不屬於同一個主要分類：這是在它裡面或上面運作的另一個單位，請另建地標，以範圍（共用同一個面）或坐落於連結（決策紀錄第 20 條補充）', p_id, bad;
  END IF;
  -- 建物恰好一個範圍面（pub.building 以 id 為主鍵）
  IF EXISTS (SELECT 1 FROM core.feature_class fc
             WHERE fc.feature_id = p_id AND fc.is_primary
               AND (fc.type_code = 'STR.BLD' OR fc.type_code LIKE 'STR.BLD.%')) THEN
    SELECT count(*) INTO n FROM core.feature_geom WHERE feature_id = p_id AND role = 'footprint';
    IF n <> 1 THEN
      RAISE EXCEPTION '建物圖徵 % 必須恰好有一個範圍面（目前 % 個）', p_id, n;
    END IF;
  END IF;
END
$$;

-- ============================================================
-- 2. 房屋型態細類
-- ============================================================
INSERT INTO core.classification_scheme (code, name, version, url, note) VALUES
  ('TC_BLD_B1B', '臺中市建物 GIS 圖資：房屋型態碼（B1B）', '114', 'https://data.gov.tw/dataset/158889', '資料來源紀錄 D01；決策紀錄第 7 條')
ON CONFLICT (code) DO NOTHING;

INSERT INTO core.feature_type (code, parent_code, name_zh, name_en, default_link, allowed_geom, sort_order) VALUES
  ('STR.BLD.SINGLE',   'STR.BLD', '獨戶',             'Detached house',       'none', '{}', 1),
  ('STR.BLD.DUPLEX',   'STR.BLD', '雙併',             'Semi-detached house',  'none', '{}', 2),
  ('STR.BLD.ROWHOUSE', 'STR.BLD', '連棟式透天厝',     'Row house',            'none', '{}', 3),
  ('STR.BLD.ROWAPT',   'STR.BLD', '連棟式公寓',       'Row apartment',        'none', '{}', 4),
  ('STR.BLD.APT',      'STR.BLD', '獨棟式公寓',       'Apartment building',   'none', '{}', 5),
  ('STR.BLD.HIGHRISE', 'STR.BLD', '大廈（六樓以上）', 'High-rise (6F and up)', 'none', '{}', 6)
ON CONFLICT (code) DO NOTHING;

INSERT INTO core.feature_type_mapping (scheme_code, external_code, feature_type_code, external_label, match_kind) VALUES
  ('TC_BLD_B1B', '1', 'STR.BLD.SINGLE',   '獨戶',             'exact'),
  ('TC_BLD_B1B', '2', 'STR.BLD.DUPLEX',   '雙併',             'exact'),
  ('TC_BLD_B1B', '3', 'STR.BLD.ROWHOUSE', '連棟式透天厝',     'exact'),
  ('TC_BLD_B1B', '4', 'STR.BLD.ROWAPT',   '連棟式公寓',       'exact'),
  ('TC_BLD_B1B', '5', 'STR.BLD.APT',      '獨棟式公寓',       'exact'),
  ('TC_BLD_B1B', '6', 'STR.BLD.HIGHRISE', '大廈（六樓以上）', 'exact')
ON CONFLICT DO NOTHING;

-- 對外的 house_type 由分類對照回代碼：一個分類只能對到一個代碼
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM core.feature_type_mapping WHERE scheme_code = 'TC_BLD_B1B' GROUP BY feature_type_code HAVING count(*) > 1) THEN
    RAISE EXCEPTION 'TC_BLD_B1B：一個分類對到多個房屋型態碼';
  END IF;
END $$;

-- 房屋型態碼 → 分類（規則只在對照表一處）；沒填的留在「房屋」，代碼表外的擋下
CREATE OR REPLACE FUNCTION core.house_type_class(p_code text) RETURNS text
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE c text;
BEGIN
  IF NULLIF(btrim(p_code), '') IS NULL THEN
    RETURN 'STR.BLD';
  END IF;
  SELECT feature_type_code INTO c FROM core.feature_type_mapping WHERE scheme_code = 'TC_BLD_B1B' AND external_code = btrim(p_code);
  IF c IS NULL THEN
    RAISE EXCEPTION '房屋型態不正確：%（請從選單選）', p_code USING ERRCODE = 'check_violation';
  END IF;
  RETURN c;
END $$;
REVOKE ALL ON FUNCTION core.house_type_class(text) FROM PUBLIC;

-- 0031 的三個細類：沒有圖徵在用（0031 剛建）；刪除連同地形 7 碼對照
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM core.feature_class WHERE type_code IN ('STR.BLD.9310100', 'STR.BLD.9310200', 'STR.BLD.9310300')) THEN
    RAISE EXCEPTION '0033：0031 建的房屋細類已有圖徵在用，不能刪（請先移轉）';
  END IF;
  DELETE FROM core.feature_type_mapping WHERE feature_type_code IN ('STR.BLD.9310100', 'STR.BLD.9310200', 'STR.BLD.9310300');
  DELETE FROM core.feature_type_display WHERE type_code IN ('STR.BLD.9310100', 'STR.BLD.9310200', 'STR.BLD.9310300');
  DELETE FROM core.feature_type WHERE code IN ('STR.BLD.9310100', 'STR.BLD.9310200', 'STR.BLD.9310300');
END $$;

-- 既有建物分到細類，再把屬性拿掉（大量：異動紀錄只記主鍵）
SET LOCAL fgis.change_log = 'keys';
UPDATE core.feature_class fc
SET type_code = m.feature_type_code
FROM core.feature f, core.feature_type_mapping m
WHERE fc.feature_id = f.id AND fc.is_primary AND fc.type_code = 'STR.BLD'
  AND m.scheme_code = 'TC_BLD_B1B' AND m.external_code = f.attrs ->> 'house_type';
-- 對照不到代碼的（編輯頁以前是自由輸入）不丟掉：改存 house_type_unmapped，之後人工處理
UPDATE core.feature f
SET attrs = (f.attrs - 'house_type')
            || CASE WHEN EXISTS (SELECT 1 FROM core.feature_type_mapping m
                                 WHERE m.scheme_code = 'TC_BLD_B1B' AND m.external_code = f.attrs ->> 'house_type')
                    THEN '{}'::jsonb
                    ELSE jsonb_build_object('house_type_unmapped', f.attrs -> 'house_type') END
WHERE f.attrs ? 'house_type';
SET LOCAL fgis.change_log = 'full';

-- ============================================================
-- 3. 對外的 view（本體從 0028、0024、0017 原樣複製，只改註明 0033 的地方；欄位不變）
-- ============================================================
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
LEFT JOIN LATERAL (
  SELECT fc.type_code FROM core.feature_class fc JOIN core.feature_type t ON t.code = fc.type_code
  WHERE fc.feature_id = vf.id AND NOT fc.is_primary AND t.cross_main_rank IS NOT NULL AND NOT vf.is_landmark
  ORDER BY t.cross_main_rank, fc.type_code LIMIT 1
) xs ON true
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
LEFT JOIN LATERAL (
  SELECT fc.feature_id FROM core.feature_class fc JOIN core.feature_type t ON t.code = fc.type_code
  WHERE fc.feature_id = vf.id AND NOT fc.is_primary AND t.cross_main_rank IS NOT NULL LIMIT 1
) bc ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
WHERE (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%')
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
LEFT JOIN LATERAL (
  SELECT x.type_code FROM core.feature_class x JOIN core.feature_type xt ON xt.code = x.type_code
  WHERE x.feature_id = f.id AND NOT x.is_primary AND xt.cross_main_rank IS NOT NULL
  ORDER BY xt.cross_main_rank, x.type_code LIMIT 1
) xs ON true
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = CASE WHEN split_part(fc.type_code, '.', 1) = 'LMK' THEN fc.type_code ELSE xs.type_code END;

CREATE OR REPLACE VIEW edit.building AS
SELECT
  f.id,
  f.name,
  hm.external_code                               AS house_type,   -- 0033：房屋型態是分類
  f.attrs ->> 'structure'                        AS structure,
  CASE WHEN jsonb_typeof(f.attrs -> 'floors_above') = 'number'
       THEN round((f.attrs ->> 'floors_above')::numeric)::int END AS floors_above,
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
  rm      text[] := '{}';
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
    INSERT INTO core.feature (name, status, attrs, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            jsonb_strip_nulls(jsonb_build_object('structure', NULLIF(btrim(NEW.structure), ''),
                                                 'floors_above', NEW.floors_above)),
            et, CASE WHEN et IS NOT NULL THEN 'D' END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    -- 房屋型態是分類（0033）：沒填的留在「房屋」
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fid, core.house_type_class(NEW.house_type), true);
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
  IF NEW.structure IS DISTINCT FROM OLD.structure THEN
    IF NULLIF(btrim(NEW.structure), '') IS NULL THEN rm := rm || 'structure'::text;
    ELSE patch := patch || jsonb_build_object('structure', btrim(NEW.structure)); END IF;
  END IF;
  IF NEW.floors_above IS DISTINCT FROM OLD.floors_above THEN
    IF NEW.floors_above IS NULL THEN rm := rm || 'floors_above'::text;
    ELSE patch := patch || jsonb_build_object('floors_above', NEW.floors_above); END IF;
  END IF;
  UPDATE core.feature
  SET name = nm,
      status = NEW.status,
      attrs = (attrs - rm) || patch,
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

CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')),
    -- 房屋型態（0033：是分類；編輯頁的選單）。代碼是臺中市建物資料的房屋型態碼，對照在 TC_BLD_B1B
    'houseTypes', (SELECT jsonb_agg(jsonb_build_object('code', m.external_code, 'name', t.name_zh, 'typeCode', t.code) ORDER BY m.external_code)
                   FROM core.feature_type_mapping m JOIN core.feature_type t ON t.code = m.feature_type_code
                   WHERE m.scheme_code = 'TC_BLD_B1B' AND t.state = 'active'),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code <> 'merged'),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;

-- ============================================================
-- 4. 後台合併、移轉的筆數上限
-- ============================================================
INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('admin.reclass_max', 5000, 100, 1000000, '筆', 'system',
   '後台合併、移轉一次最多移動的圖徵筆數；超過要分批，或由開發以 migration 處理（一次搬太多會鎖住資料、後台逾時）')
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION admin._reclass(p_from text, p_to text, p_ids bigint[]) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE n integer; bad text; promote bigint[]; roles text[] := COALESCE(core.type_allowed_roles(p_to), '{}');
BEGIN
  -- 目的分類當主分類時，允許的幾何角色要涵蓋這些圖徵現有的幾何
  SELECT string_agg(format('%s（%s）', COALESCE(f.name, '#' || f.id), fg.role), '、' ORDER BY f.id) INTO bad
  FROM core.feature_class fc
  JOIN core.feature f ON f.id = fc.feature_id
  JOIN core.feature_geom fg ON fg.feature_id = fc.feature_id
  WHERE fc.type_code = p_from AND fc.is_primary AND (p_ids IS NULL OR fc.feature_id = ANY (p_ids))
    AND NOT (fg.role = ANY (roles));
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '目的分類不允許這些圖徵現有的形狀，請先處理：%', left(bad, 500) USING ERRCODE = 'check_violation';
  END IF;
  SELECT count(DISTINCT fc.feature_id) INTO n FROM core.feature_class fc
  WHERE fc.type_code = p_from AND (p_ids IS NULL OR fc.feature_id = ANY (p_ids));
  -- 一次搬太多會鎖住大量資料、寫大量異動紀錄、後台請求逾時（0033，決策紀錄第 20 條補充）
  IF n > core.setting_value('admin.reclass_max') THEN
    RAISE EXCEPTION '一次要移動 % 筆，超過上限 % 筆：請分批移轉，或由開發以 migration 處理', n, core.setting_value('admin.reclass_max')
      USING ERRCODE = 'check_violation';
  END IF;
  -- 兩個分類都有的：先刪掉來源那一列，再把目的升成主分類（來源原本是主分類的）。
  -- 分兩個指令：一筆只能有一個主分類的限制是立即檢查的，同一個指令裡刪與改的先後沒有保證
  WITH d AS (
    DELETE FROM core.feature_class fc
    WHERE fc.type_code = p_from AND (p_ids IS NULL OR fc.feature_id = ANY (p_ids))
      AND EXISTS (SELECT 1 FROM core.feature_class t WHERE t.feature_id = fc.feature_id AND t.type_code = p_to)
    RETURNING fc.feature_id, fc.is_primary
  )
  SELECT array_agg(d.feature_id) FILTER (WHERE d.is_primary) INTO promote FROM d;
  UPDATE core.feature_class SET is_primary = true WHERE type_code = p_to AND feature_id = ANY (COALESCE(promote, '{}'));
  -- 其餘的直接換代碼（主、次不變）
  UPDATE core.feature_class SET type_code = p_to
  WHERE type_code = p_from AND (p_ids IS NULL OR feature_id = ANY (p_ids));
  RETURN n;
END $$;

-- ============================================================
-- 5. 驗收：建物都在「房屋」或它的細類；有房屋型態碼的都分到細類；屬性裡沒有 house_type 了
-- ============================================================
DO $$
DECLARE n_left bigint; n_attr bigint;
BEGIN
  SELECT count(*) INTO n_left
  FROM core.feature f JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary AND fc.type_code = 'STR.BLD'
  WHERE (f.attrs #>> '{raw,B1B}') IN ('1', '2', '3', '4', '5', '6');
  SELECT count(*) INTO n_attr FROM core.feature WHERE attrs ? 'house_type';
  IF n_left > 0 OR n_attr > 0 THEN
    RAISE EXCEPTION '0033 驗收失敗：有房屋型態碼卻留在「房屋」% 筆、屬性仍有 house_type % 筆', n_left, n_attr;
  END IF;
END $$;
