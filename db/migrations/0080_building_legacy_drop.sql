-- 0080：全面整合 U5b（決策紀錄第 34 條）——編輯頁的建物改走通用編輯（edit.feature、edit.shape、0076 的形狀操作），
-- 拿掉建物專用的舊路徑：edit.building（含觸發器 edit.trg_building）、合併面 edit.merge_areas、併成多塊 edit.collect_areas、
-- 建物的拆開 edit.split_building，與只有它們用的 edit.area_pair_role。
-- 房屋型態代碼拿掉（使用者決定第 4 點「編輯只用分類樹」）：edit.options 的 houseTypes 拿掉，建物的分類 0079 起在 layerTypes（圖層 building）。
-- pub.building 的 house_type 照舊（由分類對照回臺中市代碼，只讀，GeoServer 與圖磚用）。
-- 從建物解除坐落於（edit.reject_occupant，0061）留著：0080 起由通用的改基本資料（後端 PUT /api/edit/features/:id）一起送。
-- 建物↔區塊的共端點連動暫停到 U6（使用者 2026-11-05）：後端 edit.ts 的區塊連動規則只剩區塊之間。

-- 1. 編輯頁的選單：拿掉房屋型態（houseTypes）；其餘同 0079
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
    -- 0077：改走通用編輯的主要分類（新增圖層、水系；0079 起建物）底下的分類（「先選分類再畫」與修改的選單），帶編輯用的圖層（core.shape_layer）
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
    -- 0079：哪些圖層之間共端點連動（後台「圖層」分頁設定；同一個圖層內一律連動）
    'layerLinks', edit.layer_links(),   -- 改壞開關 options_no_layer_links
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code NOT IN ('merged', 'duplicate')),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;

-- 2. 建物專用的舊路徑（U5a 起建物已能用通用編輯；編輯頁 U5b 改走通用之後沒有人用）
DROP VIEW edit.building;
DROP FUNCTION edit.trg_building();
DROP FUNCTION edit.merge_areas(bigint, integer, bigint, integer);
DROP FUNCTION edit.collect_areas(bigint, integer, bigint, integer);
DROP FUNCTION edit.split_building(bigint, integer, integer[]);
DROP FUNCTION edit.area_pair_role(bigint, integer, bigint, integer, text);

