-- 0075 通用編輯的選單與刪除（全面整合 U2；決策紀錄第 34 條）
--
-- 1. edit.options 多一個 layerTypes：新增圖層的主要分類（core.map_layer_main 指到使用中的圖層）底下的分類，帶允許的形狀與所屬圖層。
--    編輯頁通用編輯「先選分類再畫」（使用者 2026-11-03 決定）的選單；地標、水系、建物照舊用 types、waterTypes、houseTypes。本體複製自 0063。
-- 2. edit.feature 多一欄 end_status（edit.end_status，0074）：刪除改成這個狀態，後端以修改狀態送出、比對版本號（同 edit.ts 的 remove）。
--    欄位加在最後（CREATE OR REPLACE VIEW 只能在最後加欄位）；觸發器與權限照舊。view 裡呼叫的函式以查詢者身分執行，
--    edit.end_status 要授權給後端（同 0074 的 edit.generic_ready；踩過的坑第四節）。
--
-- 改壞開關（冒煙測試檔頭）：options_no_layer_types、feature_end_status_fixed（第 235 項）。

SET LOCAL fgis.source = 'seed:0075';
SET LOCAL fgis.reason = '0075 通用編輯的選單與刪除（全面整合 U2，決策紀錄第 34 條）';

-- ============================================================
-- 1. 選單（0063 的本體，加 layerTypes）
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
    -- 0047：水系的分類（編輯頁新增、修改水系時的選單；與地標的 types 同一個形狀）
    'waterTypes', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'roles', to_jsonb(COALESCE(core.type_allowed_roles(t.code), '{}')),                 -- 0063
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'WTR' OR t.code LIKE 'WTR.%')),
    -- 建物的分類（0054：房屋型態與棚架；編輯頁的選單，送 typeCode）。code 是臺中市建物資料的房屋型態碼（TC_BLD_B1B），棚架沒有
    'houseTypes', (SELECT jsonb_agg(jsonb_build_object('code', m.external_code, 'name', t.name_zh, 'typeCode', t.code,
                                                      'roles', to_jsonb(COALESCE(core.type_allowed_roles(t.code), '{}')))   -- 0063
                                   ORDER BY t.sort_order, t.code)
                   FROM core.feature_type t
                   LEFT JOIN core.feature_type_mapping m ON m.scheme_code = 'TC_BLD_B1B' AND m.feature_type_code = t.code
                   WHERE t.code LIKE 'STR.BLD.%' AND t.state = 'active'),
    -- 0075：新增圖層的主要分類底下的分類（通用編輯「先選分類再畫」的選單；只列指到使用中圖層的主要分類），帶所屬的圖層
    'layerTypes', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code, 'layer', mm.layer_code,
                'roles', to_jsonb(COALESCE(core.type_allowed_roles(t.code), '{}')),
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t
              JOIN core.map_layer_main mm ON mm.main_code = split_part(t.code, '.', 1)   -- 改壞開關 options_no_layer_types
              JOIN core.map_layer ml ON ml.code = mm.layer_code AND ml.active
              WHERE t.state IN ('active', 'sorting')),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code NOT IN ('merged', 'duplicate')),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;

-- ============================================================
-- 2. edit.feature 加 end_status（0074 的本體，加在最後一欄）
-- ============================================================
-- edit.end_status 在 view 裡呼叫：以擁有者身分執行（讀 core.main_end_status）、授權給後端
CREATE OR REPLACE FUNCTION edit.end_status(p_main text) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE((SELECT s.status FROM core.main_end_status s WHERE s.main_code = p_main), 'demolished')   -- 改壞開關 end_status_fixed
$$;
REVOKE ALL ON FUNCTION edit.end_status(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.end_status(text) TO fgis_app;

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
  -- 0075：刪除（結束）時改成的狀態（只讀；後端以修改狀態送出、比對版本號，同其他種類）
  edit.end_status(split_part(pc.type_code, '.', 1)) AS end_status   -- 改壞開關 feature_end_status_fixed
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
