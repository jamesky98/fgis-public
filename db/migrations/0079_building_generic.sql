-- 0079 建物改走通用編輯：資料庫與後端（全面整合 U5a；決策紀錄第 34 條「U5 開工前的決定」，使用者 2026-11-05）
--
-- 1. edit.generic_ready 打開建物（STR）：edit.feature、edit.shape、0076 的形狀操作都能寫建物。編輯頁到 U5b 才改走這裡，
--    在那之前舊的 edit.building、合併面、併成多塊、拆開照舊可以用（U5b 拿掉）。
-- 2. 建物面「至少一個、可以好幾個」（使用者決定第 2 點）：完整性檢查改成至少一個；建物的角色數量規則拿掉（0074 預設每個角色最多 1）。
--    之後建物的「併成多塊」、接合不同筆的 Merge 會把建物面搬成獨立形狀（0076 的 role_room）。
-- 3. 地圖上每棟仍是一列（使用者 2026-11-05）：pub.building_part 是每個建物面一列（原 pub.building 的本體，多 geom_id）；
--    pub.building 改成每棟一列、幾個建物面合成 Multi（鍵照舊是圖徵 id，GeoServer、一致性驗收不用改）；
--    圖磚 pub.tile_building 改從 pub.building_part 以空間索引篩、再依建物合起來（不讓圖磚變慢）。
-- 4. 圖層之間的共端點連動（使用者 2026-11-05：後台「圖層」分頁勾選、存資料庫）：core.layer_link（兩個編輯圖層）、
--    edit.layer_links()（選單與後端用）、admin.layer_links()、admin.set_layer_link()。預設建物↔水系（U4a 以前就連動）；
--    建物↔區塊（地標範圍）暫停到 U6（使用者決定）。編輯頁到 U5b 才讀這一份。
-- 5. edit.options 多 layerLinks（0077 的本體）。
--
-- 改壞開關（冒煙測試檔頭）：building_not_generic、building_min_off、building_part_single、layer_link_any、options_no_layer_links（第 237 項）。

SET LOCAL fgis.source = 'seed:0079';
SET LOCAL fgis.reason = '0079 建物改走通用編輯（全面整合 U5a，決策紀錄第 34 條）';

-- ============================================================
-- 1. 建物改走通用編輯
-- ============================================================
CREATE OR REPLACE FUNCTION edit.generic_ready(p_main text, p_no_geom boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(p_no_geom, false)   -- 改壞開關 bare_not_generic
      OR p_main = 'STR'   -- 改壞開關 building_not_generic
      OR p_main = 'WTR' OR NOT core.builtin_main(p_main)   -- 改壞開關 water_not_generic、generic_gate_open
$$;
REVOKE ALL ON FUNCTION edit.generic_ready(text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.generic_ready(text, boolean) TO fgis_app;

-- ============================================================
-- 2. 建物面至少一個、可以好幾個
-- ============================================================
DELETE FROM core.type_role_rule WHERE type_code = 'STR';

-- 完整性檢查（0074 的本體，建物面那一段改成至少一個）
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
  -- 建物面（角色 footprint、有效分類是建物）：主分類是建物的圖徵至少一個（0079，使用者決定第 2 點；同一棟可以有好幾個，
  -- pub.building 每棟一列、把建物面合成 Multi，使用者 2026-11-05）。其他圖徵的建物面個數由角色數量規則管（地標 U6 前最多 1）
  SELECT count(*) INTO n FROM core.feature_geom fg
  WHERE fg.feature_id = p_id AND fg.role = 'footprint'
    AND (COALESCE(fg.type_code, pt) = 'STR.BLD' OR COALESCE(fg.type_code, pt) LIKE 'STR.BLD.%');
  IF (pt = 'STR.BLD' OR pt LIKE 'STR.BLD.%') AND n < 1 THEN   -- 改壞開關 building_min_off
    RAISE EXCEPTION '建物圖徵 % 至少要有一個建物面', p_id;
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

-- ============================================================
-- 3. 地圖上每棟一列：pub.building_part（每個建物面）→ pub.building（每棟）、圖磚
-- ============================================================
CREATE OR REPLACE VIEW pub.building_part AS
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
            AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden ah WHERE ah.code = COALESCE(a.type_code, vf.primary_type))) AS has_landmark_point,
  fg.geom_id                          -- 0079：哪一個建物面（同一棟可以有好幾個）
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
COMMENT ON VIEW pub.building_part IS '每個建物面一列（0079；原 pub.building 的本體）：圖磚以空間索引篩這一份，再依建物合起來';

CREATE OR REPLACE VIEW pub.building AS
SELECT
  p.id, p.name, p.type_code, p.house_type, p.structure, p.floors_above, p.county_code, p.town_code, p.village_code,
  p.min_zoom, p.max_zoom, p.z_order, p.style_key,
  COALESCE(m.geom, p.geom)::geometry(Geometry, 3826) AS geom,   -- 好幾個建物面時合成 Multi（改壞開關 building_part_single）
  p.short_name, p.label_min_zoom, p.label_field, p.has_landmark_point
FROM pub.building_part p
LEFT JOIN LATERAL (
  SELECT ST_Multi(ST_CollectionHomogenize(ST_Collect(q.geom ORDER BY q.geom_id))) AS geom
  FROM pub.building_part q WHERE q.id = p.id
  HAVING count(*) > 1
) m ON true
-- 屬性取第一個建物面（形狀自己指定分類時以它為準）
WHERE NOT EXISTS (SELECT 1 FROM pub.building_part q WHERE q.id = p.id AND q.geom_id < p.geom_id);
COMMENT ON VIEW pub.building IS '建物：每棟一列（0079），好幾個建物面合成 Multi；GeoServer 以圖徵 id 查';

CREATE OR REPLACE FUNCTION pub.tile_building(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'building'))
  SELECT ST_AsMVT(t, 'building', 4096, 'geom', 'id') FROM (
    -- 0079：每個建物面以空間索引篩，再依建物（與它的分類、樣式）合成一個圖磚圖徵
    SELECT b.id, b.type_code, b.house_type, b.structure, b.floors_above, b.z_order, b.style_key,
           CASE WHEN NOT b.has_landmark_point AND z >= COALESCE(b.label_min_zoom, 0)
                THEN CASE WHEN b.label_field = 'short' THEN COALESCE(b.short_name, b.name) ELSE b.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(ST_CollectionHomogenize(ST_Collect(b.geom)), 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.building_part b, bb
    WHERE bb.q IS NOT NULL AND b.geom && bb.q AND z BETWEEN b.min_zoom AND b.max_zoom
    GROUP BY b.id, b.type_code, b.house_type, b.structure, b.floors_above, b.z_order, b.style_key,
             b.has_landmark_point, b.label_min_zoom, b.label_field, b.short_name, b.name, bb.env
  ) t
  WHERE t.geom IS NOT NULL
$$;

-- ============================================================
-- 4. 圖層之間的共端點連動
-- ============================================================
CREATE TABLE IF NOT EXISTS core.layer_link (
  layer_a    text NOT NULL,
  layer_b    text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text,
  PRIMARY KEY (layer_a, layer_b),
  CHECK (layer_a < layer_b)
);
COMMENT ON TABLE core.layer_link IS '哪兩個編輯圖層之間共端點連動（0079，使用者 2026-11-05；同一個圖層內一律連動，不用列）。代碼是 core.shape_layer 的編輯圖層';
REVOKE ALL ON core.layer_link FROM PUBLIC;
-- U4a 以前建物與水系就連動；建物↔區塊（landmark_area）U6 再打開（使用者決定）
INSERT INTO core.layer_link (layer_a, layer_b, updated_by) VALUES ('building', 'water', 'seed:0079') ON CONFLICT DO NOTHING;

-- 可以設定連動的編輯圖層：建物、水系、地標範圍、交通，加上使用中的新增圖層（點的圖層不連動）
CREATE OR REPLACE FUNCTION core.link_layers() RETURNS TABLE (code text, name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT x.code, x.name FROM (VALUES ('building', '建物', 1), ('water', '水系', 2), ('landmark_area', '地標範圍與區塊', 3), ('transport', '交通', 4)) x (code, name, n)
  UNION ALL
  SELECT l.code, l.name_zh FROM core.map_layer l WHERE NOT l.builtin AND l.active
$$;
REVOKE ALL ON FUNCTION core.link_layers() FROM PUBLIC;

-- 選單與後端用：[[a, b], …]
CREATE OR REPLACE FUNCTION edit.layer_links() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_array(k.layer_a, k.layer_b) ORDER BY k.layer_a, k.layer_b), '[]'::jsonb) FROM core.layer_link k
$$;
REVOKE ALL ON FUNCTION edit.layer_links() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.layer_links() TO fgis_app;

-- 後台：可以設定的圖層與目前的連動
CREATE OR REPLACE FUNCTION admin.layer_links() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object(
    'layers', COALESCE((SELECT jsonb_agg(jsonb_build_object('code', c.code, 'name', c.name)) FROM core.link_layers() c), '[]'::jsonb),
    'links', COALESCE((SELECT jsonb_agg(jsonb_build_object('a', k.layer_a, 'b', k.layer_b, 'updatedAt', k.updated_at, 'updatedBy', k.updated_by)
                                        ORDER BY k.layer_a, k.layer_b) FROM core.layer_link k), '[]'::jsonb))
$$;

-- 打開或關掉一對圖層的連動（順序不拘；同一個圖層不用設定）
CREATE OR REPLACE FUNCTION admin.set_layer_link(p_a text, p_b text, p_on boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE a text := LEAST(p_a, p_b); b text := GREATEST(p_a, p_b);
BEGIN
  IF p_a IS NULL OR p_b IS NULL OR p_a = p_b THEN
    RAISE EXCEPTION '請選兩個不同的圖層（同一個圖層內一律連動，不用設定）' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.link_layers() c WHERE c.code = p_a)   -- 改壞開關 layer_link_any
     OR NOT EXISTS (SELECT 1 FROM core.link_layers() c WHERE c.code = p_b) THEN
    RAISE EXCEPTION '只有建物、水系、地標範圍、交通與使用中的新增圖層可以設定連動（%、%）', p_a, p_b USING ERRCODE = 'check_violation';
  END IF;
  IF COALESCE(p_on, false) THEN
    INSERT INTO core.layer_link (layer_a, layer_b, updated_by) VALUES (a, b, NULLIF(current_setting('fgis.user', true), ''))
    ON CONFLICT DO NOTHING;
  ELSE
    DELETE FROM core.layer_link WHERE layer_a = a AND layer_b = b;
  END IF;
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['admin.layer_links()', 'admin.set_layer_link(text, text, boolean)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO fgis_app', f);
  END LOOP;
END $$;

-- ============================================================
-- 5. 選單（0077 的本體，加 layerLinks）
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
    -- 0079：哪些圖層之間共端點連動（後台「圖層」分頁設定；同一個圖層內一律連動）
    'layerLinks', edit.layer_links(),   -- 改壞開關 options_no_layer_links
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code NOT IN ('merged', 'duplicate')),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;
