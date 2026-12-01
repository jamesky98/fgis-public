-- 0063 22-4a 第二步（a2）：屬性頁籤第 2 區「分類與形狀」的樹要讀的資料（決策紀錄第 26 條 2026-10-29「a2 的範圍」，使用者決定）
--
-- 1. edit.feature_shapes(id)：一筆圖徵的每個形狀——形狀編號、角色（與中文名稱）、單線標記、有效分類（COALESCE(幾何的分類, 圖徵的主分類)，0054）、
--    是不是自己設了分類、點／線／面、有幾塊、大小（面積 m²、長度 m，在 3826 上量）、外接範圍（經緯度，「顯示對象」用）。
--    樹把形狀列在它的有效分類底下。只給後端（fgis_app）。
-- 2. edit.options 的 types、waterTypes、houseTypes 多一欄 roles（分類允許的形狀角色，core.type_allowed_roles）：
--    主分類在表單上改了還沒存時，樹照新分類列出允許的形狀種類。allowsFootprint、allowsSite 照舊保留（編輯頁其他地方還在用）。
--
-- 本體複製自：edit.options（0058），只改註明 0063 的地方。
-- 改壞開關（冒煙測試檔頭）：shapes_no_effective_type、shapes_area_from_3857（第 219 項）、options_no_roles（第 220 項）。

SET LOCAL fgis.source = 'seed:0063';
SET LOCAL fgis.reason = '0063 分類與形狀的樹：讀形狀、分類允許的角色（決策紀錄第 26 條）';

-- ============================================================
-- 1. 一筆圖徵的形狀
-- ============================================================
CREATE OR REPLACE FUNCTION edit.feature_shapes(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  -- 圖徵不存在時回 NULL（後端回 404）；存在但沒有形狀時回 []
  SELECT (SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'geomId', fg.geom_id, 'role', fg.role, 'roleName', r.name_zh, 'asShape', fg.as_shape,
           'typeCode', COALESCE(fg.type_code, pc.type_code), 'ownType', fg.type_code IS NOT NULL,
           'kind', x.kind, 'parts', ST_NumGeometries(g.geom),
           -- 面積、長度直接在 3826 上量（公尺；CLAUDE.md：不要先轉 4326／3857）
           'size', CASE x.kind WHEN 'ar' THEN round(ST_Area(g.geom)::numeric) WHEN 'ln' THEN round(ST_Length(g.geom)::numeric) END,
           'bbox', jsonb_build_array(round(ST_XMin(b.e)::numeric, 7), round(ST_YMin(b.e)::numeric, 7),
                                     round(ST_XMax(b.e)::numeric, 7), round(ST_YMax(b.e)::numeric, 7)))
         ORDER BY array_position(ARRAY['anchor', 'entrance', 'centerline', 'surface', 'site', 'footprint'], fg.role), fg.as_shape, fg.geom_id), '[]')
  FROM core.feature_geom fg
  JOIN core.geom g ON g.id = fg.geom_id
  JOIN ref.geom_role r ON r.code = fg.role
  LEFT JOIN core.feature_class pc ON pc.feature_id = fg.feature_id AND pc.is_primary
  CROSS JOIN LATERAL (SELECT CASE WHEN ST_Dimension(g.geom) = 0 THEN 'pt' WHEN ST_Dimension(g.geom) = 1 THEN 'ln' ELSE 'ar' END AS kind) x
  CROSS JOIN LATERAL (SELECT ST_Transform(ST_Envelope(g.geom), 4326) AS e) b
  WHERE fg.feature_id = p_id)
  WHERE EXISTS (SELECT 1 FROM core.feature WHERE id = p_id)
$$;
REVOKE ALL ON FUNCTION edit.feature_shapes(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.feature_shapes(bigint) TO fgis_app;

-- ============================================================
-- 2. 分類允許的形狀角色（選項）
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
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code NOT IN ('merged', 'duplicate')),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;
