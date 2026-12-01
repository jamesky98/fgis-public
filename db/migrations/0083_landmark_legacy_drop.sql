-- 0083：全面整合 U6b（決策紀錄第 34 條「U6 開工前的決定」，使用者 2026-11-09、11-10）——編輯頁的地標、區塊改走通用編輯
-- （edit.feature、edit.shape、0076 的形狀操作；坐落於是 edit.feature 的 located_in，0082），拿掉地標與區塊的舊路徑。
--
-- 1. edit.options 的 layerTypes 每個分類多帶 roleLayers（角色 → 編輯圖層，core.shape_layer）：地標的主點畫在 landmark_point、
--    區塊與建物面畫在 landmark_area，同一筆的形狀在兩個圖層；編輯頁照這一份決定加形狀時畫在哪一層，不在前端另寫一份。
-- 2. 建物↔地標範圍的共端點連動預設打開（使用者 2026-11-09「預設打開」；U5 起暫停）：core.layer_link 補一列，管理者可以在後台關掉。
-- 3. 坐落於指到不是建物的圖徵時，訊息不再把它叫做「建物」（U6a 部署實測：「建物 724635 不存在」，724635 是地標）。
-- 4. 拿掉舊路徑：edit.landmark（含觸發器 edit.trg_landmark）、edit.site（含 edit.trg_site）、與建物的關係三選一 edit.set_link、
--    區塊的 edit.set_site、edit.set_site_shape，以及只有它們用的 edit.link_footprint、edit.check_has_geom、edit.set_anchor、
--    edit.set_classes（通用的是 edit.set_classes_main，同樣擋整理中的分類）、edit.check_face_free、edit.bump_face_sharers，
--    與 0080 拿掉 edit.building 後就沒人呼叫的 edit.check_building_free（通用的是 edit.check_no_occupants）。
--    「全部一起歇業」edit.close_with_parts、坐落於的確認 edit.confirm_link、結束坐落於 edit.end_located_in 留著（0082 起通用編輯用）。
-- 5. 地標的區塊開放合併面、併成多塊、拆開（使用者 2026-11-10「開放」）：0082 打開通用編輯時就允許了（edit.shape_pair_check 只比對主要分類），
--    這裡不用改。出入口先不開放（使用者 2026-11-10）：只在編輯頁不列「增加出入口」，資料庫照分類允許的角色。
--
-- 改壞開關（冒煙測試檔頭）：options_no_role_layers（第 240 項）、landmark_area_link_off（刪掉這一列；第 240 項）。

SET LOCAL fgis.source = 'seed:0083';
SET LOCAL fgis.reason = '0083 拿掉地標與區塊的舊編輯路徑（全面整合 U6b，決策紀錄第 34 條）';

-- ============================================================
-- 1. 選單：分類的每個角色畫在哪個編輯圖層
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
    -- 0077：改走通用編輯的主要分類（新增圖層、水系；0079 起建物、0082 起地標）底下的分類，帶編輯用的圖層（core.shape_layer）。
    -- 0083：roleLayers＝每個允許的角色畫在哪個編輯圖層（地標的主點、區塊在不同圖層）
    'layerTypes', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code, 'layer', x.layer,
                'roles', to_jsonb(COALESCE(core.type_allowed_roles(t.code), '{}')),
                'roleLayers', (SELECT jsonb_object_agg(r, core.shape_layer(t.code, r))   -- 改壞開關 options_no_role_layers
                               FROM unnest(COALESCE(core.type_allowed_roles(t.code), '{}')) r),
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

-- ============================================================
-- 2. 建物↔地標範圍的共端點連動預設打開
-- ============================================================
-- 已經勾著的照舊（ON CONFLICT）。後台分不出「勾掉」與「從來沒設」（勾掉＝刪那一列），所以 U5 期間勾掉的也會打開；
-- 這一對 0079 起就標明「U6 再打開」，後台表下也是這樣說明，打開後管理者要的話再勾掉
INSERT INTO core.layer_link (layer_a, layer_b, updated_by) VALUES ('building', 'landmark_area', 'seed:0083')
ON CONFLICT DO NOTHING;

-- ============================================================
-- 3. 坐落於的訊息（其餘同 0082）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.set_located_in(p_id bigint, p_bid bigint) RETURNS boolean
LANGUAGE plpgsql AS $$
DECLARE changed boolean := false;
BEGIN
  IF p_bid IS NOT NULL THEN
    IF core.is_building(p_id) THEN
      RAISE EXCEPTION '建物不能坐落於建物';
    END IF;
    -- 只能連到使用中的建物；鎖住建物列：同時有人把這棟標成已消失時兩邊排隊（同 0046 的 edit.set_link，審查 L-3）
    IF NOT core.is_building(p_bid)   -- 改壞開關 located_any_target
       OR NOT edit.is_visible((SELECT status FROM core.feature WHERE id = p_bid FOR NO KEY UPDATE)) THEN
      RAISE EXCEPTION '請指定使用中的建物（#% 不是建物，或已不使用）', p_bid;
    END IF;
    -- 坐落於與區塊只能擇一（使用者 2026-11-09）
    IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND role = 'site') THEN   -- 改壞開關 located_with_site_ok
      RAISE EXCEPTION '這一筆以區塊為範圍，不能再坐落於建物（坐落於與區塊只能擇一）：要坐落於建物，請先拿掉區塊';
    END IF;
  END IF;
  -- 結束不再成立的坐落於（換一棟、或解除）
  UPDATE core.feature_relation SET valid_to = GREATEST(core.today_tw(), COALESCE(valid_from, core.today_tw()))
  WHERE from_feature = p_id AND rel_type = 'located_in' AND valid_to IS NULL
    AND (p_bid IS NULL OR to_feature <> p_bid);
  changed := FOUND;
  IF p_bid IS NOT NULL THEN
    -- 之前被否決（或自動配對待確認）的同一對：編輯者選了它，就是確認（有效中的同一對只能有一筆）
    UPDATE core.feature_relation SET review_status = 'confirmed'
    WHERE from_feature = p_id AND to_feature = p_bid AND rel_type = 'located_in' AND valid_to IS NULL
      AND review_status <> 'confirmed';
    changed := FOUND OR changed;
    IF NOT EXISTS (
         SELECT 1 FROM core.feature_relation
         WHERE from_feature = p_id AND to_feature = p_bid AND rel_type = 'located_in' AND valid_to IS NULL) THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
      VALUES (p_id, p_bid, 'located_in', core.today_tw(), 'confirmed');
      changed := true;
    END IF;
  END IF;
  RETURN changed;
END
$$;
REVOKE ALL ON FUNCTION edit.set_located_in(bigint, bigint) FROM PUBLIC;

-- ============================================================
-- 4. 地標與區塊的舊路徑（U6a 起地標已能用通用編輯；編輯頁 U6b 改走通用之後沒有人用）
-- ============================================================
DROP VIEW edit.landmark;
DROP FUNCTION edit.trg_landmark();
DROP VIEW edit.site;
DROP FUNCTION edit.trg_site();
DROP FUNCTION edit.set_link(bigint, text, text, bigint, bigint);
DROP FUNCTION edit.set_site(bigint, text, text, geometry);
DROP FUNCTION edit.set_site_shape(bigint, geometry);
DROP FUNCTION edit.link_footprint(bigint, bigint);
DROP FUNCTION edit.check_has_geom(bigint);
DROP FUNCTION edit.set_anchor(bigint, geometry);
DROP FUNCTION edit.set_classes(bigint, text, text);
DROP FUNCTION edit.check_face_free(bigint, bigint);
DROP FUNCTION edit.bump_face_sharers(bigint);
DROP FUNCTION edit.check_building_free(bigint);
