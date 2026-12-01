-- 0077 水系改走通用編輯（全面整合 U4a；決策紀錄第 34 條「U4 開工前的決定」，使用者 2026-11-03）
--
-- 1. edit.generic_ready 打開水系（WTR）：edit.feature、edit.shape 與 0076 的形狀操作都能寫水系。
-- 2. 水系的編輯圖層合成一個 water（core.shape_layer）：線與面在同一個圖層，共端點才會連動（通用編輯只連同一個圖層的線、面，U2）。
--    圖磚的圖層照舊分 water_area、water_line（core.map_layer 的套疊順序不動）；edit.shape.layer 是編輯用的分組。
-- 3. 水系的角色數量規則拿掉（0074 預設每個角色最多 1）：同一角色可以有多個形狀（使用者決定第 2 點）。
--    既有的多塊面（0059 轉的二重溪、大坑溪）照舊是一個形狀；之後「併成多塊」、接合不同筆的線（Merge）會把形狀搬成獨立形狀（0076 的 role_room）。
-- 4. 單線的預設寫成通用規則（使用者決定）：分類的顯示設定有單線（role＝single）、這一筆還沒有面時，
--    新畫的中心線預設單線（原本 0049 edit.add_water_geom 只給水系）。edit.add_shape 的 p_as_shape 沒給（NULL）才套。
-- 5. edit.feature 加「換成面」的自動級別與面寬（只讀，同 edit.water；加在最後）。
-- 6. edit.options：waterTypes 拿掉；layerTypes 改成「改走通用編輯的主要分類」底下的分類（新增圖層＋水系），所屬圖層用 core.shape_layer。
-- 7. 拿掉水系的舊路徑：edit.water、edit.water_line、edit.water_area 與它們的觸發器函式、
--    add_water_geom、water_line_link、split_water、cut_water_line、join_water_lines、collect_water_lines、merge_water。
--    合併面、併成多塊（edit.merge_areas、edit.collect_areas）建物還在用，U5 再拿掉；水系改用 0076 的 edit.shape_*。
--
-- 改壞開關（冒煙測試檔頭）：water_not_generic、water_layer_split、single_default_off（第 176～183 項）。

SET LOCAL fgis.source = 'seed:0077';
SET LOCAL fgis.reason = '0077 水系改走通用編輯（全面整合 U4a，決策紀錄第 34 條）';

-- ============================================================
-- 1. 水系改走通用編輯
-- ============================================================
CREATE OR REPLACE FUNCTION edit.generic_ready(p_main text, p_no_geom boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT (p_main = 'WTR' OR NOT core.builtin_main(p_main))   -- 改壞開關 water_not_generic
     AND NOT COALESCE(p_no_geom, false)                      -- 改壞開關 generic_gate_open
$$;
REVOKE ALL ON FUNCTION edit.generic_ready(text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.generic_ready(text, boolean) TO fgis_app;

-- ============================================================
-- 2. 水系的編輯圖層合成一個
-- ============================================================
CREATE OR REPLACE FUNCTION core.shape_layer(p_type text, p_role text) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT CASE split_part(p_type, '.', 1)
           WHEN 'LMK' THEN CASE WHEN p_role IN ('site', 'footprint') THEN 'landmark_area' ELSE 'landmark_point' END
           WHEN 'STR' THEN 'building'
           WHEN 'TRN' THEN 'transport'
           WHEN 'WTR' THEN 'water'   -- 改壞開關 water_layer_split
           ELSE (SELECT mm.layer_code FROM core.map_layer_main mm JOIN core.map_layer ml ON ml.code = mm.layer_code AND ml.active
                 WHERE mm.main_code = split_part(p_type, '.', 1))
         END
$$;
REVOKE ALL ON FUNCTION core.shape_layer(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.shape_layer(text, text) TO fgis_app;

-- ============================================================
-- 3. 水系同一角色可以有多個形狀
-- ============================================================
DELETE FROM core.type_role_rule WHERE type_code = 'WTR';

-- ============================================================
-- 4. 單線的預設（通用規則）
-- ============================================================
-- 新畫的中心線要不要預設單線：分類（形狀自己的或主分類）的顯示設定有單線、這一筆還沒有面
CREATE OR REPLACE FUNCTION edit.default_single(p_id bigint, p_role text, p_type text) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT p_role = 'centerline'
     AND NOT EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = p_id AND s.role = 'surface')
     AND EXISTS (SELECT 1 FROM core.v_type_display_resolved d
                 WHERE d.role = 'single'
                   AND d.type_code = COALESCE(NULLIF(btrim(p_type), ''),
                                              (SELECT type_code FROM core.feature_class WHERE feature_id = p_id AND is_primary)))
$$;
REVOKE ALL ON FUNCTION edit.default_single(bigint, text, text) FROM PUBLIC;

-- p_as_shape 的預設改成 NULL（＝套上面的規則）：edit.feature 新增時不給、edit.shape 新增時沒帶單線標記也是 NULL
CREATE OR REPLACE FUNCTION edit.add_shape(p_id bigint, p_role text, p_geom geometry, p_type text DEFAULT NULL, p_as_shape boolean DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  et  text;
  gid bigint;
  sh  boolean;
BEGIN
  et := COALESCE(NULLIF(btrim(p_type), ''), (SELECT type_code FROM core.feature_class WHERE feature_id = p_id AND is_primary));
  IF p_role IS NULL OR NOT (p_role = ANY (COALESCE(core.type_allowed_roles(et), '{}'))) THEN   -- 改壞開關 shape_role_unchecked
    RAISE EXCEPTION '「%」不能有%', (SELECT name_zh FROM core.feature_type WHERE code = et),
      COALESCE((SELECT name_zh FROM ref.geom_role WHERE code = p_role), '這種形狀（' || COALESCE(p_role, '未指定') || '）');
  END IF;
  IF COALESCE(p_as_shape, false) AND p_role <> 'centerline' THEN
    RAISE EXCEPTION '只有中心線可以標成單線';
  END IF;
  sh := COALESCE(p_as_shape, edit.default_single(p_id, p_role, p_type));   -- 改壞開關 single_default_off
  INSERT INTO core.geom (geom, method_code) VALUES (edit.check_shape(p_geom, p_role), 'manual_digitize') RETURNING id INTO gid;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, as_shape, type_code)
  VALUES (p_id, gid, p_role, sh, NULLIF(btrim(p_type), ''));
  RETURN gid;
END
$$;
REVOKE ALL ON FUNCTION edit.add_shape(bigint, text, geometry, text, boolean) FROM PUBLIC;

-- ============================================================
-- 5. edit.feature：換成面的自動級別與面寬（同 edit.water，0052）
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
  NULL::geometry AS new_geom,
  edit.end_status(split_part(pc.type_code, '.', 1)) AS end_status,   -- 0075；改壞開關 feature_end_status_fixed
  -- 0077：依寬度算的換成面級別、面寬（只讀；沒有中心線或沒有面時 NULL）
  sz.auto_zoom                                     AS shape_zoom_auto,
  round(sz.width_m::numeric, 1)::double precision  AS shape_width_m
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
WHERE f.status <> 'merged';
COMMENT ON VIEW edit.feature IS '通用編輯：每筆圖徵一列（0074）。地標、建物與沒有幾何的圖徵在 U4b～U6 搬過來之前只能讀（generic＝false）';

-- ============================================================
-- 6. 選單（0075 的本體：waterTypes 拿掉，layerTypes 改成改走通用編輯的主要分類）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),
                'allowsSite', 'site' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),   -- 0046
                'roles', to_jsonb(COALESCE(core.type_allowed_roles(t.code), '{}')),                 -- 0063：允許的形狀角色（第 2 區的樹）
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')),
    -- 建物的分類（0054：房屋型態與棚架；編輯頁的選單，送 typeCode）。code 是臺中市建物資料的房屋型態碼（TC_BLD_B1B），棚架沒有
    'houseTypes', (SELECT jsonb_agg(jsonb_build_object('code', m.external_code, 'name', t.name_zh, 'typeCode', t.code,
                                                      'roles', to_jsonb(COALESCE(core.type_allowed_roles(t.code), '{}')))   -- 0063
                                   ORDER BY t.sort_order, t.code)
                   FROM core.feature_type t
                   LEFT JOIN core.feature_type_mapping m ON m.scheme_code = 'TC_BLD_B1B' AND m.feature_type_code = t.code
                   WHERE t.code LIKE 'STR.BLD.%' AND t.state = 'active'),
    -- 0077：改走通用編輯的主要分類（新增圖層＋水系）底下的分類（「先選分類再畫」與修改的選單），帶編輯用的圖層（core.shape_layer）
    'layerTypes', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code, 'layer', x.layer,
                'roles', to_jsonb(COALESCE(core.type_allowed_roles(t.code), '{}')),
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t
              CROSS JOIN LATERAL (SELECT core.shape_layer(t.code, NULL) AS layer) x
              WHERE t.state IN ('active', 'sorting')
                AND edit.generic_ready(split_part(t.code, '.', 1), false)
                AND x.layer IS NOT NULL),   -- 改壞開關 options_no_layer_types
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code NOT IN ('merged', 'duplicate')),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;

-- ============================================================
-- 7. 拿掉水系的舊路徑
-- ============================================================
DROP VIEW edit.water_line;
DROP VIEW edit.water_area;
DROP VIEW edit.water;
DROP FUNCTION edit.trg_water();
DROP FUNCTION edit.trg_water_geom();
DROP FUNCTION edit.add_water_geom(bigint, text, geometry);
DROP FUNCTION edit.split_water(bigint, integer, jsonb);
DROP FUNCTION edit.cut_water_line(bigint, integer, geometry, geometry);
DROP FUNCTION edit.join_water_lines(bigint, integer, bigint, integer, geometry, integer, integer);
DROP FUNCTION IF EXISTS edit.join_water_lines(bigint, integer, bigint, integer, geometry);
DROP FUNCTION edit.collect_water_lines(bigint, integer, bigint, integer, integer, integer);
DROP FUNCTION IF EXISTS edit.merge_water(bigint, bigint, integer, integer);
DROP FUNCTION edit.water_line_link(bigint, text);
