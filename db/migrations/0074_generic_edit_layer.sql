-- 0074 編輯的通用層（全面整合 U1；決策紀錄第 34 條「全面整合的評估」，使用者 2026-11-03「照方案做」）
--
-- 1. 角色數量規則 core.type_role_rule：每個分類、每個角色最少、最多幾個形狀，沿分類樹往下繼承（最近的上層有設定就照它）。
--    取代兩個唯一索引：0059 的 feature_geom_one_shape_uq（同一筆、同一角色、同一單線標記只能一個；出入口除外）與
--    0046 的 feature_geom_one_site（一個地標只能一個區塊）。U1 的預設照現況：地標、建物、交通、水系的主點、建物面、區塊、中心線、面
--    最多 1 個（單線標記不同的分開算，同 0059；出入口沒有規則＝不限）；新增圖層的主要分類（界線、控制點、管線…）沒有規則＝不限。
--    各類搬到通用編輯時（U4～U6）再放寬到使用者定的值（地標主點最多 1、建物面至少 1、其他不限）。
--    檢查放在完整性檢查（提交時；0054 起連形狀連結被刪也會檢查），原本唯一索引是立即擋。
--    建物「恰好一個建物面」與「任何圖徵最多一個建物面」（pub.building 以圖徵 id 為鍵）照舊，U5 改。
-- 2. 結束時的狀態依主要分類 core.main_end_status（使用者決定第 1 點）：地標 → 歇業，沒設定的 → 已消失。
-- 3. 形狀畫在哪個圖層 core.shape_layer（內建的照 0072 的六列對照；新增圖層的主要分類照 core.map_layer_main）。
-- 4. 通用的可編輯 view：
--    - edit.feature：每筆圖徵一列（基本資料、分類、存在時間、換成面的級別、版本），新增時帶第一個形狀（new_role、new_geom，只寫）。
--      觸發器照 edit.trg_water／trg_bare（0064、0071）的規則；主分類只能在自己的主要分類內改（使用者決定第 5 點）；
--      結束時檢查使用中的 Group 子圖徵（edit.check_no_active_parts）與坐落在它的使用中圖徵（edit.check_no_occupants），
--      結束它自己的坐落於（edit.end_located_in）。
--    - edit.shape：每個（圖徵、形狀、角色）一列；新增＝給一筆加一個形狀（比對圖徵的版本號），修改＝改形狀或單線標記（比對形狀的版本號，
--      圖徵的版本號不動、只更新最後修改者，同水系 0047），拿掉一個形狀用 edit.remove_shape（要兩個版本號；最後一個形狀不能拿掉）。
--      共用的形狀（同一個形狀連在好幾筆底下）在這個 view 是好幾列：修改時要同時指定 id 與 feature_id。
--    - 內建的四類與沒有幾何的圖徵還走原本的 view，這兩個 view 只讀得到、寫入時擋（edit.generic_ready；U4～U6 逐類打開）。
--
-- 改壞開關（冒煙測試檔頭）：role_rule_off、role_min_off、generic_gate_open、shape_version_unchecked、remove_last_shape_ok、
-- end_status_fixed、main_change_ok、shape_role_unchecked、occupants_unchecked（第 234 項）；
-- one_shape_index_off、site_one_index_off、building_face_count_off 改成拿掉對應的規則（第 211、174、202 項）。

SET LOCAL fgis.source = 'seed:0074';
SET LOCAL fgis.reason = '0074 編輯的通用層（全面整合 U1，決策紀錄第 34 條）';

-- ============================================================
-- 1. 角色數量規則
-- ============================================================
CREATE TABLE IF NOT EXISTS core.type_role_rule (
  type_code  text NOT NULL REFERENCES core.feature_type (code) ON UPDATE CASCADE ON DELETE CASCADE,
  role       text NOT NULL REFERENCES ref.geom_role (code),
  min_n      integer NOT NULL DEFAULT 0 CHECK (min_n >= 0),
  max_n      integer CHECK (max_n IS NULL OR max_n >= GREATEST(min_n, 1)),   -- NULL＝不限
  note       text,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text,
  PRIMARY KEY (type_code, role)
);
COMMENT ON TABLE core.type_role_rule IS
  '每個分類、每個角色最少、最多幾個形狀（沿分類樹繼承，最近的上層有設定就照它；最多以「角色＋單線標記」分開算）。0074，決策紀錄第 34 條';
REVOKE ALL ON core.type_role_rule FROM PUBLIC;

INSERT INTO core.type_role_rule (type_code, role, max_n, note)
SELECT m.code, r.code, 1, '0074：照 0059、0046 的唯一索引（U4～U6 各類搬到通用編輯時放寬）'
FROM (VALUES ('LMK'), ('STR'), ('TRN'), ('WTR')) m (code)
CROSS JOIN (VALUES ('anchor'), ('footprint'), ('site'), ('centerline'), ('surface')) r (code)
WHERE EXISTS (SELECT 1 FROM core.feature_type t WHERE t.code = m.code)
ON CONFLICT (type_code, role) DO NOTHING;

-- 一個分類實際適用的規則（每個角色取最近的上層那一列；depth 0 是自己）
CREATE OR REPLACE FUNCTION core.type_role_rules(p_code text) RETURNS TABLE (role text, min_n integer, max_n integer)
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT DISTINCT ON (r.role) r.role, r.min_n, r.max_n
  FROM core.type_ancestor a
  JOIN core.type_role_rule r ON r.type_code = a.ancestor
  WHERE a.type_code = p_code
  ORDER BY r.role, a.depth
$$;
REVOKE ALL ON FUNCTION core.type_role_rules(text) FROM PUBLIC;

-- 完整性檢查：0070 的本體，最後加角色數量規則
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
  -- 建物面（角色 footprint、有效分類是建物）：主分類是建物的圖徵恰好一個；任何圖徵最多一個（pub.building 以圖徵 id 為主鍵）
  SELECT count(*) INTO n FROM core.feature_geom fg
  WHERE fg.feature_id = p_id AND fg.role = 'footprint'
    AND (COALESCE(fg.type_code, pt) = 'STR.BLD' OR COALESCE(fg.type_code, pt) LIKE 'STR.BLD.%');
  IF (pt = 'STR.BLD' OR pt LIKE 'STR.BLD.%') AND n <> 1 THEN
    RAISE EXCEPTION '建物圖徵 % 必須恰好有一個建物面（目前 % 個）', p_id, n;
  ELSIF n > 1 THEN
    RAISE EXCEPTION '圖徵 % 最多只能有一個建物面（目前 % 個）：好幾棟建物請各自建圖徵，再以 Group 歸到這一筆（決策紀錄第 26 條）', p_id, n;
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

-- 規則與完整性檢查都在了，才拿掉兩個唯一索引
DROP INDEX IF EXISTS core.feature_geom_one_shape_uq;
DROP INDEX IF EXISTS core.feature_geom_one_site;

-- ============================================================
-- 2. 結束時的狀態（依主要分類）
-- ============================================================
CREATE TABLE IF NOT EXISTS core.main_end_status (
  main_code  text PRIMARY KEY REFERENCES core.feature_type (code) ON UPDATE CASCADE ON DELETE CASCADE,
  status     text NOT NULL REFERENCES ref.feature_status (code) CHECK (status IN ('inactive', 'demolished')),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text
);
COMMENT ON TABLE core.main_end_status IS '刪除（結束）時改成的狀態，依主要分類；沒有設定的是已消失（0074，決策紀錄第 34 條）';
REVOKE ALL ON core.main_end_status FROM PUBLIC;
INSERT INTO core.main_end_status (main_code, status)
SELECT 'LMK', 'inactive' WHERE EXISTS (SELECT 1 FROM core.feature_type WHERE code = 'LMK')
ON CONFLICT (main_code) DO NOTHING;

CREATE OR REPLACE FUNCTION edit.end_status(p_main text) RETURNS text
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE((SELECT s.status FROM core.main_end_status s WHERE s.main_code = p_main), 'demolished')   -- 改壞開關 end_status_fixed
$$;
REVOKE ALL ON FUNCTION edit.end_status(text) FROM PUBLIC;

-- ============================================================
-- 3. 形狀畫在哪個圖層
-- ============================================================
-- 內建：0072 的六列（地標的點與範圍、建物、交通、水系的面與線）；新增圖層的主要分類：core.map_layer_main（停用的圖層不算）
-- view 裡呼叫的函式以查詢者（後端 fgis_app）的身分執行、也要查詢者有執行權（從 view 改、刪時會讀 view；踩過的坑第四節）：
-- 以擁有者身分執行（讀得到 core.map_layer_main），只授權給後端
CREATE OR REPLACE FUNCTION core.shape_layer(p_type text, p_role text) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT CASE split_part(p_type, '.', 1)
           WHEN 'LMK' THEN CASE WHEN p_role IN ('site', 'footprint') THEN 'landmark_area' ELSE 'landmark_point' END
           WHEN 'STR' THEN 'building'
           WHEN 'TRN' THEN 'transport'
           WHEN 'WTR' THEN CASE WHEN p_role = 'surface' THEN 'water_area' ELSE 'water_line' END
           ELSE (SELECT mm.layer_code FROM core.map_layer_main mm JOIN core.map_layer ml ON ml.code = mm.layer_code AND ml.active
                 WHERE mm.main_code = split_part(p_type, '.', 1))
         END
$$;
REVOKE ALL ON FUNCTION core.shape_layer(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.shape_layer(text, text) TO fgis_app;

-- ============================================================
-- 4. 通用編輯的共用函式
-- ============================================================
-- 這一類改走通用編輯了嗎（U1：新增圖層的主要分類；U4 水系與沒有幾何、U5 建物、U6 地標逐步打開）
-- edit.feature 的欄位也用它：同 core.shape_layer，以擁有者身分執行（裡面的 core.builtin_main 不給 PUBLIC）、只授權給後端
CREATE OR REPLACE FUNCTION edit.generic_ready(p_main text, p_no_geom boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT NOT core.builtin_main(p_main) AND NOT COALESCE(p_no_geom, false)   -- 改壞開關 generic_gate_open
$$;
REVOKE ALL ON FUNCTION edit.generic_ready(text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.generic_ready(text, boolean) TO fgis_app;

CREATE OR REPLACE FUNCTION edit.require_generic(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE f record;
BEGIN
  SELECT x.id, x.name, x.no_geom, c.type_code, t.name_zh AS main_name INTO f
  FROM core.feature x
  JOIN core.feature_class c ON c.feature_id = x.id AND c.is_primary
  LEFT JOIN core.feature_type t ON t.code = split_part(c.type_code, '.', 1)
  WHERE x.id = p_id;
  IF f.id IS NULL THEN
    RAISE EXCEPTION '圖徵 % 不存在', p_id;
  END IF;
  IF NOT edit.generic_ready(split_part(f.type_code, '.', 1), f.no_geom) THEN
    RAISE EXCEPTION '「%」（%）還沒改走通用編輯，請用原本的編輯（決策紀錄第 34 條：各類在 U4～U6 搬過來）',
      COALESCE(f.name, '#' || f.id), CASE WHEN f.no_geom THEN '沒有幾何' ELSE COALESCE(f.main_name, f.type_code) END;
  END IF;
END
$$;
REVOKE ALL ON FUNCTION edit.require_generic(bigint) FROM PUBLIC;

-- 坐落在這一筆的使用中圖徵（edit.check_building_free 的通用版，只看坐落於；建物面的共用在 U5、U6 處理）
CREATE OR REPLACE FUNCTION edit.check_no_occupants(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE names text;
BEGIN
  PERFORM 1 FROM core.feature WHERE id = p_id FOR NO KEY UPDATE;   -- 與「坐落到這一筆」排隊
  SELECT string_agg(DISTINCT COALESCE(vf.name, '#' || vf.id), '、') INTO names
  FROM core.feature_relation r JOIN core.v_visible_feature vf ON vf.id = r.from_feature
  WHERE r.to_feature = p_id AND r.rel_type = 'located_in' AND r.valid_to IS NULL AND r.review_status <> 'rejected';
  IF names IS NOT NULL THEN   -- 改壞開關 occupants_unchecked
    RAISE EXCEPTION '還有使用中的圖徵坐落在這一筆，請先處理（結束或改到別處）：%', names;
  END IF;
END
$$;
REVOKE ALL ON FUNCTION edit.check_no_occupants(bigint) FROM PUBLIC;

-- 檢查形狀符合角色（點、線、面），轉成 3826；線、面存成 Multi（同水系 0047）
CREATE OR REPLACE FUNCTION edit.check_shape(p_geom geometry, p_role text) RETURNS geometry
LANGUAGE plpgsql AS $$
DECLARE
  ts  text[];
  ng  geometry;
  rn  text;
BEGIN
  SELECT allowed_types, name_zh INTO ts, rn FROM ref.geom_role WHERE code = p_role;
  IF ts IS NULL THEN
    RAISE EXCEPTION '形狀的角色不存在：%', p_role;
  END IF;
  IF 'ST_Point' = ANY (ts) THEN
    ng := edit.to_3826(p_geom);
    IF ng IS NULL OR GeometryType(ng) <> 'POINT' THEN
      RAISE EXCEPTION '%的形狀必須是點', rn;
    END IF;
    RETURN ng;
  ELSIF 'ST_LineString' = ANY (ts) THEN
    RETURN edit.check_line(p_geom, rn);
  END IF;
  RETURN ST_Multi(edit.check_area(p_geom, rn));
END
$$;
REVOKE ALL ON FUNCTION edit.check_shape(geometry, text) FROM PUBLIC;

-- 給一筆加一個形狀（呼叫端已比對版本號）：角色要是有效分類允許的；p_type＝這個形狀自己的分類（NULL＝跟著主分類）
CREATE OR REPLACE FUNCTION edit.add_shape(p_id bigint, p_role text, p_geom geometry, p_type text DEFAULT NULL, p_as_shape boolean DEFAULT false)
RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  et  text;
  gid bigint;
BEGIN
  et := COALESCE(NULLIF(btrim(p_type), ''), (SELECT type_code FROM core.feature_class WHERE feature_id = p_id AND is_primary));
  IF p_role IS NULL OR NOT (p_role = ANY (COALESCE(core.type_allowed_roles(et), '{}'))) THEN   -- 改壞開關 shape_role_unchecked
    RAISE EXCEPTION '「%」不能有%', (SELECT name_zh FROM core.feature_type WHERE code = et),
      COALESCE((SELECT name_zh FROM ref.geom_role WHERE code = p_role), '這種形狀（' || COALESCE(p_role, '未指定') || '）');
  END IF;
  IF COALESCE(p_as_shape, false) AND p_role <> 'centerline' THEN
    RAISE EXCEPTION '只有中心線可以標成單線';
  END IF;
  INSERT INTO core.geom (geom, method_code) VALUES (edit.check_shape(p_geom, p_role), 'manual_digitize') RETURNING id INTO gid;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, as_shape, type_code)
  VALUES (p_id, gid, p_role, COALESCE(p_as_shape, false), NULLIF(btrim(p_type), ''));
  RETURN gid;
END
$$;
REVOKE ALL ON FUNCTION edit.add_shape(bigint, text, geometry, text, boolean) FROM PUBLIC;

-- ============================================================
-- 5. edit.feature：每筆圖徵一列
-- ============================================================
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
  NULL::geometry AS new_geom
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
WHERE f.status <> 'merged';
COMMENT ON VIEW edit.feature IS '通用編輯：每筆圖徵一列（0074）。內建四類與沒有幾何的圖徵在 U4～U6 搬過來之前只能讀（generic＝false）';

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
    IF NOT edit.generic_ready(mc, false) THEN
      RAISE EXCEPTION '「%」還沒改走通用編輯，請用原本的新增（決策紀錄第 34 條）', COALESCE((SELECT name_zh FROM core.feature_type WHERE code = mc), mc);
    END IF;
    IF NEW.new_geom IS NULL OR NEW.new_role IS NULL THEN
      RAISE EXCEPTION '請在地圖上畫出形狀';
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN COALESCE(NEW.exist_to, core.today_tw()) ELSE NEW.exist_to END;
    INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            NEW.exist_from, CASE WHEN NEW.exist_from IS NOT NULL THEN COALESCE(NEW.exist_from_prec, 'D') END,
            et,             CASE WHEN et IS NOT NULL THEN COALESCE(NEW.exist_to_prec, 'D') END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    PERFORM edit.set_classes_main(fid, mc, COALESCE((SELECT name_zh FROM core.feature_type WHERE code = mc), mc), tc, NEW.extra_types);
    PERFORM edit.set_short_name(fid, NULL, NEW.short_name);
    PERFORM edit.add_shape(fid, NEW.new_role, NEW.new_geom);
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
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    PERFORM edit.end_located_in(fid, et);
  END IF;
  tc := NULLIF(btrim(NEW.type_code), '');
  IF tc IS DISTINCT FROM OLD.type_code
     OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN
    -- 主分類只能在自己的主要分類內改（使用者決定第 5 點）：要換主要分類就另建一筆、再標為重複
    IF split_part(COALESCE(tc, ''), '.', 1) IS DISTINCT FROM OLD.main_code THEN   -- 改壞開關 main_change_ok
      RAISE EXCEPTION '主分類只能在「%」底下改：要換到別的主要分類，請另建一筆再把這筆標為重複',
        COALESCE((SELECT name_zh FROM core.feature_type WHERE code = OLD.main_code), OLD.main_code);
    END IF;
    PERFORM edit.set_classes_main(fid, OLD.main_code, COALESCE((SELECT name_zh FROM core.feature_type WHERE code = OLD.main_code), OLD.main_code),
                                  tc, NEW.extra_types);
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
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.feature;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.feature
  FOR EACH ROW EXECUTE FUNCTION edit.trg_feature();

-- ============================================================
-- 6. edit.shape：每個（圖徵、形狀、角色）一列
-- ============================================================
CREATE OR REPLACE VIEW edit.shape AS
SELECT
  g.id,                                            -- 形狀的 id（共用的形狀在好幾筆底下各一列：修改時同時指定 feature_id）
  fg.feature_id,
  fg.role,
  fg.as_shape,
  fg.type_code                                     AS own_type,   -- 這個形狀自己的分類（NULL＝跟著主分類，0054）
  COALESCE(fg.type_code, pc.type_code)             AS type_code,
  core.shape_layer(COALESCE(fg.type_code, pc.type_code), fg.role) AS layer,
  CASE ST_Dimension(g.geom) WHEN 0 THEN 'point' WHEN 1 THEN 'line' ELSE 'area' END AS dim,
  ST_NumGeometries(g.geom)                         AS parts,
  f.name,
  f.status,
  sh.shared_by,                                    -- 共用這個形狀的其他圖徵（只讀；改形狀前提示）
  g.source_code,
  g.method_code,
  g.version,
  NULL::integer  AS base_version,                  -- 改形狀時必填：編輯前讀到的形狀版本號
  f.version      AS feature_version,
  NULL::integer  AS feature_base_version,          -- 新增形狀時必填：編輯前讀到的圖徵版本號
  g.updated_at,
  g.updated_by,
  g.geom
FROM core.feature_geom fg
JOIN core.geom g ON g.id = fg.geom_id
JOIN core.feature f ON f.id = fg.feature_id
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
LEFT JOIN LATERAL (
  SELECT string_agg(COALESCE(x.name, '#' || x.id), '、' ORDER BY x.id) AS shared_by
  FROM core.feature_geom o JOIN core.feature x ON x.id = o.feature_id
  WHERE o.geom_id = g.id AND o.feature_id <> f.id
) sh ON true
WHERE f.status <> 'merged';
COMMENT ON VIEW edit.shape IS '通用編輯：每個（圖徵、形狀、角色）一列（0074）。拿掉一個形狀用 edit.remove_shape';

CREATE OR REPLACE FUNCTION edit.trg_shape() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  gid bigint;
  ng  geometry;
  x   bigint;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION '要拿掉一個形狀請用 edit.remove_shape（要比對圖徵與形狀的版本號）';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.feature_id IS NULL THEN
      RAISE EXCEPTION '請指定要加形狀的圖徵';
    END IF;
    PERFORM set_config('fgis.edit_self', NEW.feature_id::text, true);
    PERFORM edit.require_generic(NEW.feature_id);
    PERFORM edit.check_version(NEW.feature_id, NEW.feature_base_version);
    IF (SELECT status FROM core.feature WHERE id = NEW.feature_id) = 'merged' THEN
      RAISE EXCEPTION '已合併的圖徵不能再修改';
    END IF;
    gid := edit.add_shape(NEW.feature_id, NEW.role, NEW.geom, NEW.own_type, NEW.as_shape);
    PERFORM edit.bump_version(NEW.feature_id, true);
    NEW.id := gid;
    NEW.version := (SELECT version FROM core.geom WHERE id = gid);
    NEW.feature_version := (SELECT version FROM core.feature WHERE id = NEW.feature_id);
    RETURN NEW;
  END IF;

  -- UPDATE：改形狀、單線標記（比對形狀的版本號；圖徵的版本號不動，只更新最後修改者，同水系 0047）
  PERFORM set_config('fgis.edit_self', OLD.feature_id::text, true);
  PERFORM edit.require_generic(OLD.feature_id);
  PERFORM edit.check_geom_version(OLD.id, NEW.base_version);   -- 改壞開關 shape_version_unchecked
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.feature_id IS DISTINCT FROM OLD.feature_id OR NEW.role IS DISTINCT FROM OLD.role THEN
    RAISE EXCEPTION '形狀的 id、所屬圖徵、角色不可修改';
  END IF;
  IF NEW.own_type IS DISTINCT FROM OLD.own_type THEN
    RAISE EXCEPTION '形狀自己的分類不能在這裡改';
  END IF;
  IF NEW.as_shape IS DISTINCT FROM OLD.as_shape THEN
    IF OLD.role <> 'centerline' THEN
      RAISE EXCEPTION '只有中心線可以標成單線';
    END IF;
    UPDATE core.feature_geom SET as_shape = NEW.as_shape WHERE feature_id = OLD.feature_id AND geom_id = OLD.id AND role = OLD.role;
    PERFORM edit.touch_feature(OLD.feature_id);
  END IF;
  ng := edit.check_shape(NEW.geom, OLD.role);
  IF edit.geom_moved(OLD.geom, ng) THEN
    UPDATE core.geom SET geom = ng, method_code = 'manual_digitize' WHERE id = OLD.id;
    -- 共用這個形狀的每一筆都更新最後修改者（形狀的版本號已經加一）
    FOR x IN SELECT DISTINCT feature_id FROM core.feature_geom WHERE geom_id = OLD.id ORDER BY 1 LOOP
      PERFORM edit.touch_feature(x);
    END LOOP;
  END IF;
  NEW.version := (SELECT version FROM core.geom WHERE id = OLD.id);
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.shape;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.shape
  FOR EACH ROW EXECUTE FUNCTION edit.trg_shape();

-- 拿掉一筆的一個形狀（連結拿掉，形狀本身保留為歷史，同 0059 的合成）：圖徵、形狀的版本號都比對；最後一個形狀不能拿掉
CREATE OR REPLACE FUNCTION edit.remove_shape(p_id bigint, p_base integer, p_gid bigint, p_gbase integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
BEGIN
  PERFORM edit.require_actor();
  PERFORM set_config('fgis.edit_self', p_id::text, true);
  PERFORM edit.require_generic(p_id);
  PERFORM edit.check_version(p_id, p_base);
  PERFORM edit.check_geom_version(p_gid, p_gbase);
  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND geom_id = p_gid) THEN
    RAISE EXCEPTION '形狀 % 不屬於圖徵 %', p_gid, p_id;
  END IF;
  DELETE FROM core.feature_geom WHERE feature_id = p_id AND geom_id = p_gid;
  -- 最後一個形狀：地圖上會看不到（整筆不要了請刪除，改成歇業或已消失）
  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN   -- 改壞開關 remove_last_shape_ok
    RAISE EXCEPTION '這是「%」的最後一個形狀，拿掉之後地圖上會看不到：整筆不要了請刪除',
      (SELECT COALESCE(name, '#' || id) FROM core.feature WHERE id = p_id);
  END IF;
  PERFORM edit.bump_version(p_id, true);
END
$$;

-- ============================================================
-- 7. 權限：view 只給後端；函式一律收回 PUBLIC（schema 的預設權限收不回，踩過的坑第四節）
-- ============================================================
REVOKE ALL ON edit.feature, edit.shape FROM PUBLIC;
GRANT SELECT, INSERT, UPDATE, DELETE ON edit.feature TO fgis_app;
GRANT SELECT, INSERT, UPDATE ON edit.shape TO fgis_app;
REVOKE ALL ON FUNCTION edit.trg_feature() FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.trg_shape() FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.remove_shape(bigint, integer, bigint, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.remove_shape(bigint, integer, bigint, integer) TO fgis_app;
