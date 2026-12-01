-- 0072 管理者在後台新增圖層（開發期程第 6 項 e1；決策紀錄第 33 條；使用者 2026-11-02 決定）
--
-- 1. core.map_layer：圖層登記表（代碼、名稱、套疊順序、預設開不開、內建、停用）。內建六列是目前的疊放（0032、0049，由下而上）：
--    水系（面、單線）→ 地標範圍與區塊 → 建物 → 交通 → 水系（中心線、名稱）→ 地標點。所有圖層一起重排（使用者選）。
--    core.map_layer_main：主要分類 → 圖層（一個主要分類只在一個圖層，一個圖層可以收好幾個；使用者選）。
--    只有最上層、不是地標／建物／交通／水系（內建圖層的固定收法）的主要分類能指定，也只能指給新增的圖層。
--    還收著主要分類的圖層不能停用（使用者選）。
-- 2. 新圖層共用一支圖磚函式 pub.tile_extra(z, x, y)：Martin 只在啟動時發布函式，後台新增圖層時不能替它建新函式。
--    一張圖磚裡每個新圖層一個 MVT 圖層（名稱＝圖層代碼）；前端每個新圖層一個 OpenLayers 圖層、共用這個來源。
--    GeoServer 同理只發布 pub.extra_feature（欄位 layer）。後台新增圖層後不用重啟服務、不用改程式。
--    - 形狀依分類的顯示設定（tile_layer＝'extra'；點、線、面用 anchor、centerline、surface 角色）出現；過濾照其他 pub view（可見、分類沒設不顯示）。
--    - 面的名稱另外送一個點（ST_PointOnSurface）：面跨好幾張圖磚時名稱不重複；名稱級早於形狀級時，形狀還沒出現就先標名稱
--      （使用者 2026-11-02：界線先出現名稱、之後才出現形狀，同之後的「地名」）。
-- 3. 界線、測量控制點、管線的允許形狀與預設顯示設定、樣式（村里界：名稱 z13、形狀 z15，只畫外框；使用者選）。
-- 4. 搜尋（api.search_features，0070 的本體）多一支 kind＝extra（GeoServer 圖層 extra_feature）。
-- 5. api.map_layers()（訪客可讀，與樣式一起給前端）、後台的圖層函式。
-- 6. 編輯後清快取：圖層登記與主要分類的指定也影響圖磚，加 t99_tiles_notify；後端的來源清單加 tile_extra。
--
-- 改壞開關（冒煙測試檔頭）：extra_no_hidden、extra_label_with_shape、layer_main_builtin_ok、layer_off_with_mains、search_no_extra（第 232 項）。

SET LOCAL fgis.source = 'seed:0072';
SET LOCAL fgis.reason = '0072 管理者在後台新增圖層（決策紀錄第 33 條）';

-- ============================================================
-- 1. 圖層登記
-- ============================================================
CREATE TABLE IF NOT EXISTS core.map_layer (
  code        text PRIMARY KEY CHECK (code ~ '^[a-z][a-z0-9_]{1,29}$'),
  name_zh     text NOT NULL CHECK (btrim(name_zh) <> ''),
  stack_order integer NOT NULL,                 -- 套疊順序：大者在上
  default_on  boolean NOT NULL DEFAULT true,    -- 瀏覽頁沒有設定時開不開
  builtin     boolean NOT NULL DEFAULT false,   -- 內建（地標、建物、交通、水系）：不能停用，收哪些主要分類固定
  active      boolean NOT NULL DEFAULT true,
  updated_at  timestamptz NOT NULL DEFAULT now(),
  updated_by  text,
  CONSTRAINT map_layer_order_uq UNIQUE (stack_order) DEFERRABLE INITIALLY DEFERRED
);
COMMENT ON TABLE core.map_layer IS '地圖圖層與套疊順序（0072，決策紀錄第 33 條）：內建六列是既有的圖層，其他由後台新增，共用圖磚函式 pub.tile_extra';
REVOKE ALL ON core.map_layer FROM PUBLIC;

INSERT INTO core.map_layer (code, name_zh, stack_order, builtin) VALUES
  ('water_area',     '水系（面）',      10, true),
  ('landmark_area',  '地標範圍與區塊',  20, true),
  ('building',       '建物',            30, true),
  ('transport',      '交通',            40, true),
  ('water_line',     '水系（線）',      50, true),
  ('landmark_point', '地標',            60, true)
ON CONFLICT (code) DO NOTHING;

CREATE TABLE IF NOT EXISTS core.map_layer_main (
  main_code  text PRIMARY KEY REFERENCES core.feature_type (code) ON UPDATE CASCADE,
  layer_code text NOT NULL REFERENCES core.map_layer (code) ON UPDATE CASCADE,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text
);
CREATE INDEX IF NOT EXISTS map_layer_main_layer_idx ON core.map_layer_main (layer_code);
COMMENT ON TABLE core.map_layer_main IS '主要分類畫在哪個新增的圖層（一個主要分類只在一個圖層；0072）';
REVOKE ALL ON core.map_layer_main FROM PUBLIC;

-- 內建圖層收的主要分類（寫在各自的 pub view 裡，這裡不能再指定）
CREATE OR REPLACE FUNCTION core.builtin_main(p_code text) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, pg_temp AS $$
  SELECT p_code IN ('LMK', 'STR', 'TRN', 'WTR')
$$;
REVOKE ALL ON FUNCTION core.builtin_main(text) FROM PUBLIC;

CREATE OR REPLACE FUNCTION core.trg_map_layer_main_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE l core.map_layer; t core.feature_type;
BEGIN
  SELECT * INTO t FROM core.feature_type WHERE code = NEW.main_code;
  IF t.parent_code IS NOT NULL THEN
    RAISE EXCEPTION '只有主要分類（最上層）能指定圖層：「%」不是', t.name_zh USING ERRCODE = 'check_violation';
  END IF;
  IF core.builtin_main(NEW.main_code) THEN   -- 改壞開關 layer_main_builtin_ok
    RAISE EXCEPTION '「%」由內建的圖層畫，不能改到別的圖層', t.name_zh USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO l FROM core.map_layer WHERE code = NEW.layer_code;
  IF l.builtin THEN
    RAISE EXCEPTION '內建的圖層「%」收哪些主要分類是固定的，只能指給新增的圖層', l.name_zh USING ERRCODE = 'check_violation';
  END IF;
  IF NOT l.active THEN
    RAISE EXCEPTION '圖層「%」已停用，先恢復再指定', l.name_zh USING ERRCODE = 'check_violation';
  END IF;
  NEW.updated_at := now();
  NEW.updated_by := NULLIF(current_setting('fgis.user', true), '');
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION core.trg_map_layer_main_check() FROM PUBLIC;
DROP TRIGGER IF EXISTS t10_check ON core.map_layer_main;
CREATE TRIGGER t10_check BEFORE INSERT OR UPDATE ON core.map_layer_main
  FOR EACH ROW EXECUTE FUNCTION core.trg_map_layer_main_check();

CREATE OR REPLACE FUNCTION core.trg_map_layer_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE mains text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.builtin THEN
      RAISE EXCEPTION '內建的圖層「%」不能刪除', OLD.name_zh USING ERRCODE = 'check_violation';
    END IF;
    RETURN OLD;
  END IF;
  IF TG_OP = 'UPDATE' THEN
    IF NEW.code <> OLD.code OR NEW.builtin <> OLD.builtin THEN
      RAISE EXCEPTION '圖層的代碼與「內建」不能修改' USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.builtin AND NOT NEW.active THEN
      RAISE EXCEPTION '內建的圖層「%」不能停用', NEW.name_zh USING ERRCODE = 'check_violation';
    END IF;
    -- 還收著主要分類就不能停用（使用者選：不會不小心讓一整類從地圖消失）
    IF OLD.active AND NOT NEW.active THEN   -- 改壞開關 layer_off_with_mains
      SELECT string_agg(t.name_zh, '、' ORDER BY t.sort_order, t.code) INTO mains
      FROM core.map_layer_main m JOIN core.feature_type t ON t.code = m.main_code WHERE m.layer_code = NEW.code;
      IF mains IS NOT NULL THEN
        RAISE EXCEPTION '圖層「%」還收著主要分類：%。先把它們移到別的圖層或取消指定，再停用', NEW.name_zh, mains USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  ELSIF NEW.builtin THEN
    RAISE EXCEPTION '內建的圖層由 migration 建立，後台不能新增' USING ERRCODE = 'check_violation';
  END IF;
  NEW.name_zh := btrim(NEW.name_zh);
  NEW.updated_at := now();
  NEW.updated_by := NULLIF(current_setting('fgis.user', true), '');
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION core.trg_map_layer_check() FROM PUBLIC;
DROP TRIGGER IF EXISTS t10_check ON core.map_layer;
CREATE TRIGGER t10_check BEFORE INSERT OR UPDATE OR DELETE ON core.map_layer
  FOR EACH ROW EXECUTE FUNCTION core.trg_map_layer_check();
-- 上面的檢查在 migration 自己插入內建列之後才建立；內建列由這支 migration 插入，之後後台不能再加

-- 編輯後清快取（0018）：指定、停用都會改變 pub.tile_extra 的內容
DROP TRIGGER IF EXISTS t99_tiles_notify ON core.map_layer;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON core.map_layer
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();
DROP TRIGGER IF EXISTS t99_tiles_notify ON core.map_layer_main;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON core.map_layer_main
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();

-- ============================================================
-- 2. 顯示設定：新圖層的圖磚（tile_layer＝'extra'）
-- ============================================================
ALTER TABLE core.feature_type_display DROP CONSTRAINT IF EXISTS feature_type_display_tile_layer_check;
ALTER TABLE core.feature_type_display ADD CONSTRAINT feature_type_display_tile_layer_check
  CHECK (tile_layer IN ('building', 'landmark_point', 'landmark_area',
                        'transport_line', 'transport_area', 'water_line', 'water_area',
                        'transport_single', 'water_single', 'extra'));

-- 允許的形狀（空陣列＝沿用上層；0031 建的這三個主要分類都還是空的）
UPDATE core.feature_type SET allowed_geom = '{surface,centerline,anchor}' WHERE code = 'BND' AND cardinality(allowed_geom) = 0;
UPDATE core.feature_type SET allowed_geom = '{anchor}'                    WHERE code = 'CTL' AND cardinality(allowed_geom) = 0;
UPDATE core.feature_type SET allowed_geom = '{centerline,anchor,surface}' WHERE code = 'UTL' AND cardinality(allowed_geom) = 0;

-- 樣式（後台可改）：界線紫色一長一短、面不填色；控制點紅色星號；管線橘色虛線
INSERT INTO core.map_style (style_key, kind, style) VALUES
  ('bnd.area',  'fill',   '{"fill":"#7048a8","fillOpacity":0,"stroke":"#7048a8","strokeWidth":1.2,"dash":"dashdot"}'),
  ('bnd.line',  'line',   '{"stroke":"#7048a8","strokeWidth":1.2,"dash":"dashdot"}'),
  ('bnd.point', 'symbol', '{"icon":"dot","color":"#7048a8","size":8,"text":{"color":"#4b2c7a","halo":"#ffffff","size":12}}'),
  ('ctl.point', 'symbol', '{"icon":"star","color":"#c2255c","size":12,"text":{"color":"#862e4f","halo":"#ffffff","size":11}}'),
  ('utl.line',  'line',   '{"stroke":"#e8590c","strokeWidth":1,"dash":"dash"}'),
  ('utl.area',  'fill',   '{"fill":"#e8590c","fillOpacity":0.15,"stroke":"#e8590c","strokeWidth":0.8}'),
  ('utl.point', 'symbol', '{"icon":"dot","color":"#e8590c","size":8}')
ON CONFLICT (style_key) DO NOTHING;

-- 預設顯示設定放在主要分類（細類沿用，後台可逐類改）。界線的面：名稱 z13、形狀 z15（使用者選，村里界）
INSERT INTO core.feature_type_display
  (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key) VALUES
  ('BND', 'surface',    'extra', 15, 24, 100, 0, 13,   'name', 'bnd.area'),
  ('BND', 'centerline', 'extra', 15, 24, 100, 1, NULL, 'name', 'bnd.line'),
  ('BND', 'anchor',     'extra', 15, 24, 100, 2, 16,   'name', 'bnd.point'),
  ('CTL', 'anchor',     'extra', 16, 24, 100, 2, 17,   'name', 'ctl.point'),
  ('UTL', 'surface',    'extra', 16, 24, 100, 0, NULL, 'name', 'utl.area'),
  ('UTL', 'centerline', 'extra', 16, 24, 100, 1, NULL, 'name', 'utl.line'),
  ('UTL', 'anchor',     'extra', 17, 24, 100, 2, NULL, 'name', 'utl.point')
ON CONFLICT (type_code, role) DO NOTHING;

-- ============================================================
-- 3. 新圖層的 view 與圖磚
-- ============================================================
-- 共同基底：指給新圖層的主要分類的點、線、面
CREATE OR REPLACE VIEW core.v_extra AS
SELECT vf.id, g.id AS geom_id, mm.layer_code AS layer, vf.name, sn.short_name,
       COALESCE(fg.type_code, vf.primary_type) AS type_code, fg.role,
       COALESCE(fg.min_zoom, d.min_zoom) AS min_zoom, COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       d.label_min_zoom, d.label_field, d.z_order, d.sort_key, d.style_key, vf.village_code, g.geom
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role IN ('anchor', 'centerline', 'surface')
JOIN core.geom g ON g.id = fg.geom_id
JOIN core.map_layer_main mm ON mm.main_code = split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1)
JOIN core.map_layer ml ON ml.code = mm.layer_code AND ml.active
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = fg.role
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL ORDER BY n.id LIMIT 1
) sn ON true
-- 分類設成不在地圖上顯示的排除（同其他 pub view）
WHERE NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type));   -- 改壞開關 extra_no_hidden
COMMENT ON VIEW core.v_extra IS '新增的圖層（core.map_layer_main 指定的主要分類）的點、線、面：pub.extra_feature 與 pub.tile_extra 的共同基底（0072）';
REVOKE ALL ON core.v_extra FROM PUBLIC;

-- GeoServer（點選查詢）：一個圖層收全部新圖層，以 layer 欄位區分；幾何型別不固定（點、線、面都有）
CREATE OR REPLACE VIEW pub.extra_feature AS
SELECT x.id, x.geom_id, x.layer, x.name, x.short_name, x.type_code, x.role, x.min_zoom, x.max_zoom, x.label_min_zoom,
       x.label_field, x.z_order, x.sort_key, x.style_key,
       left(x.village_code, 5) AS county_code, left(x.village_code, 8) AS town_code, x.village_code,
       x.geom::geometry(Geometry, 3826) AS geom
FROM core.v_extra x;
COMMENT ON VIEW pub.extra_feature IS '後台新增的圖層（界線、控制點、管線…）的圖徵，layer＝圖層代碼（0072）';

-- 有收主要分類、使用中的新圖層（圖磚函式以 martin_ro 身分執行，只讀 pub 的 view）
CREATE OR REPLACE VIEW pub.extra_layer AS
SELECT DISTINCT mm.layer_code AS layer
FROM core.map_layer_main mm JOIN core.map_layer ml ON ml.code = mm.layer_code AND ml.active;
COMMENT ON VIEW pub.extra_layer IS '有收主要分類、使用中的新圖層（pub.tile_extra 依它決定圖磚裡有哪些 MVT 圖層；0072）';

INSERT INTO pub.gt_pk_metadata (table_schema, table_name, pk_column, pk_column_idx, pk_policy, pk_sequence) VALUES
  ('pub', 'extra_feature', 'id', 1, 'assigned', NULL), ('pub', 'extra_feature', 'geom_id', 2, 'assigned', NULL)
ON CONFLICT DO NOTHING;

-- 圖磚：每個使用中的新圖層一個 MVT 圖層。面在下、線、點、名稱在上。
-- 以查詢者（martin_ro）身分執行，同其他圖磚函式只讀 pub 的 view（0032 第 5 段）
CREATE OR REPLACE FUNCTION pub.tile_extra(z integer, x integer, y integer) RETURNS bytea
LANGUAGE plpgsql STABLE PARALLEL SAFE AS $f$
DECLARE env geometry; q geometry; part bytea; mvt bytea := ''::bytea; l text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pub.extra_layer) THEN
    RETURN NULL;
  END IF;
  env := ST_TileEnvelope(z, x, y);
  q := pub.tile_query_box(z, x, y);
  IF q IS NULL THEN
    RETURN NULL;
  END IF;
  FOR l IN SELECT el.layer FROM pub.extra_layer el ORDER BY 1 LOOP
    SELECT ST_AsMVT(t, l, 4096, 'geom') INTO part FROM (
      SELECT c.id, c.geom_id, c.type_code, c.style_key, c.z_order, c.sort_key, c.label, c.label_only, c.geom
      FROM (
        -- 形狀：線、點的名稱跟著形狀（線沿線排）；面的名稱另外送點（下一段）
        SELECT s.id, s.geom_id, s.type_code, s.style_key, s.z_order, s.sort_key,
               CASE WHEN s.role <> 'surface' AND z >= COALESCE(s.label_min_zoom, 99)
                    THEN CASE WHEN s.label_field = 'short' THEN COALESCE(s.short_name, s.name) ELSE s.name END END AS label,
               false AS label_only,
               CASE s.role WHEN 'surface' THEN 0 WHEN 'centerline' THEN 1 ELSE 2 END AS ord,
               ST_AsMVTGeom(ST_Transform(s.geom, 3857), env, 4096, 64, true) AS geom
        FROM pub.extra_feature s
        WHERE s.layer = l AND s.geom && q AND z BETWEEN s.min_zoom AND s.max_zoom
        UNION ALL
        -- 面的名稱：一個點，名稱級到最大級之間都送（名稱級早於形狀級時，形狀還沒出現就先標名稱；決策紀錄第 33 條）
        SELECT s.id, s.geom_id, s.type_code, s.style_key, s.z_order, s.sort_key,
               CASE WHEN s.label_field = 'short' THEN COALESCE(s.short_name, s.name) ELSE s.name END,
               true, 3,
               ST_AsMVTGeom(ST_Transform(ST_PointOnSurface(s.geom), 3857), env, 4096, 64, true)
        FROM pub.extra_feature s
        WHERE s.layer = l AND s.role = 'surface' AND s.name IS NOT NULL AND s.geom && q
          AND z >= s.label_min_zoom AND z <= s.max_zoom   -- 改壞開關 extra_label_with_shape
      ) c
      WHERE c.geom IS NOT NULL
      ORDER BY c.ord, c.z_order, c.id
    ) t;
    mvt := mvt || COALESCE(part, ''::bytea);
  END LOOP;
  RETURN NULLIF(mvt, ''::bytea);
END $f$;
COMMENT ON FUNCTION pub.tile_extra(integer, integer, integer) IS
  '{"description":"後台新增的圖層（界線、控制點、管線…）：每個圖層一個 MVT 圖層","bounds":[118,21,124,27]}';
REVOKE ALL ON FUNCTION pub.tile_extra(integer, integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION pub.tile_extra(integer, integer, integer) TO martin_ro;

-- ============================================================
-- 4. 給前端與後台
-- ============================================================
-- 圖層清單（訪客可讀，與 /api/map-style 一起回傳）：使用中的、依套疊順序由下而上
CREATE OR REPLACE FUNCTION api.map_layers() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'code', l.code, 'name', l.name_zh, 'order', l.stack_order, 'defaultOn', l.default_on, 'builtin', l.builtin,
           'mains', COALESCE((SELECT jsonb_agg(m.main_code ORDER BY m.main_code) FROM core.map_layer_main m WHERE m.layer_code = l.code), '[]'::jsonb))
         ORDER BY l.stack_order), '[]'::jsonb)
  FROM core.map_layer l
  WHERE l.active
$$;
REVOKE ALL ON FUNCTION api.map_layers() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.map_layers() TO fgis_app;

-- 後台：全部圖層（含停用）與全部主要分類（指到哪個圖層、圖徵筆數）
CREATE OR REPLACE FUNCTION admin.map_layers() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object(
    'layers', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'code', l.code, 'name', l.name_zh, 'order', l.stack_order, 'defaultOn', l.default_on, 'builtin', l.builtin, 'active', l.active,
        'updatedAt', l.updated_at, 'updatedBy', l.updated_by) ORDER BY l.stack_order) FROM core.map_layer l), '[]'::jsonb),
    'mains', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'code', t.code, 'name', t.name_zh, 'builtin', core.builtin_main(t.code), 'layer', m.layer_code,
        'nFeatures', (SELECT count(*) FROM core.feature_class fc WHERE fc.is_primary AND split_part(fc.type_code, '.', 1) = t.code))
        ORDER BY t.sort_order, t.code)
      FROM core.feature_type t LEFT JOIN core.map_layer_main m ON m.main_code = t.code
      WHERE t.parent_code IS NULL), '[]'::jsonb))
$$;

-- 新增（代碼不存在）或修改名稱、預設開關；新增的放在最上面，之後再排
CREATE OR REPLACE FUNCTION admin.save_map_layer(p_code text, p_name text, p_default_on boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF p_code IS NULL OR p_code !~ '^[a-z][a-z0-9_]{1,29}$' THEN
    RAISE EXCEPTION '圖層代碼：小寫英文開頭，小寫英數字與底線，2～30 字（例如 boundary）' USING ERRCODE = 'check_violation';
  END IF;
  IF p_name IS NULL OR btrim(p_name) = '' THEN
    RAISE EXCEPTION '請填圖層名稱' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM core.map_layer WHERE code <> p_code AND name_zh = btrim(p_name)) THEN
    RAISE EXCEPTION '已經有叫「%」的圖層', btrim(p_name) USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO core.map_layer (code, name_zh, stack_order, default_on)
  VALUES (p_code, p_name, COALESCE((SELECT max(stack_order) FROM core.map_layer), 0) + 10, COALESCE(p_default_on, true))
  ON CONFLICT (code) DO UPDATE SET name_zh = EXCLUDED.name_zh, default_on = EXCLUDED.default_on;
END $$;

-- 套疊順序：依傳進來的順序（由下而上）重排；要列出全部圖層（含停用），不多不少
CREATE OR REPLACE FUNCTION admin.set_map_layer_order(p_codes text[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF p_codes IS NULL OR cardinality(p_codes) <> (SELECT count(*) FROM core.map_layer)
     OR (SELECT count(DISTINCT c) FROM unnest(p_codes) c) <> cardinality(p_codes)
     OR EXISTS (SELECT 1 FROM unnest(p_codes) c WHERE NOT EXISTS (SELECT 1 FROM core.map_layer l WHERE l.code = c)) THEN
    RAISE EXCEPTION '套疊順序要列出全部圖層、每個一次（請重新整理後再排）' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.map_layer l SET stack_order = o.n * 10
  FROM unnest(p_codes) WITH ORDINALITY o (code, n)
  WHERE l.code = o.code AND l.stack_order IS DISTINCT FROM o.n * 10;
END $$;

-- 主要分類指到哪個圖層；p_layer 為 NULL＝取消指定（地圖上看不到）
CREATE OR REPLACE FUNCTION admin.set_main_layer(p_main text, p_layer text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature_type WHERE code = p_main) THEN
    RAISE EXCEPTION '沒有這個分類：%', p_main USING ERRCODE = 'no_data_found';
  END IF;
  IF p_layer IS NULL THEN
    DELETE FROM core.map_layer_main WHERE main_code = p_main;
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.map_layer WHERE code = p_layer) THEN
    RAISE EXCEPTION '沒有這個圖層：%', p_layer USING ERRCODE = 'no_data_found';
  END IF;
  INSERT INTO core.map_layer_main (main_code, layer_code) VALUES (p_main, p_layer)
  ON CONFLICT (main_code) DO UPDATE SET layer_code = EXCLUDED.layer_code;
END $$;

CREATE OR REPLACE FUNCTION admin.set_map_layer_active(p_code text, p_active boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  UPDATE core.map_layer SET active = p_active WHERE code = p_code;
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個圖層：%', p_code USING ERRCODE = 'no_data_found';
  END IF;
END $$;

DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['admin.map_layers()', 'admin.save_map_layer(text, text, boolean)', 'admin.set_map_layer_order(text[])',
                           'admin.set_main_layer(text, text)', 'admin.set_map_layer_active(text, boolean)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO fgis_app', f);
  END LOOP;
END $$;

-- ============================================================
-- 5. 搜尋：新圖層的圖徵（0070 的本體，多一支 kind＝extra）
-- ============================================================
CREATE OR REPLACE FUNCTION api.search_features(
  q        text,
  near_lon double precision DEFAULT NULL,
  near_lat double precision DEFAULT NULL,
  lim      integer DEFAULT 10
) RETURNS TABLE (
  kind           text,      -- landmark（GeoServer 圖層 landmark_point）、building、transport、water；0070 起多一個 group（沒有幾何的圖徵）；
                             -- 0072 起多一個 extra（後台新增的圖層，GeoServer 圖層 extra_feature）
  id             bigint,
  name           text,
  matched_name   text,      -- 不是主名稱比對到時：比對到的其他名稱或分類名稱
  match          text,      -- name、short、alias、historical、brand、en、class；0065 起多一個 id（以「#編號」找到）
  type_code      text,
  type_name      text,
  town_name      text,
  village_name   text,
  lon            double precision,
  lat            double precision,
  min_zoom       smallint,
  label_min_zoom smallint,
  -- 0041：點選與查詢用的圖層與 feature；線、面的外接範圍（縮放用；點為 NULL）。0060 起不回傳路線（kind 不會是 route）
  layer          text,      -- landmark_point、building、transport_line、water_line、water_area
  query_id       bigint,
  geom_id        bigint,    -- 主鍵 (id, geom_id) 的圖層才有
  min_lon        double precision,
  min_lat        double precision,
  max_lon        double precision,
  max_lat        double precision
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp SET jit = off SET random_page_cost = 1.1 AS $$
  WITH p AS (
    SELECT n.nq,
           replace(replace(replace(n.nq, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') AS pat,
           CASE WHEN near_lon BETWEEN 118 AND 124 AND near_lat BETWEEN 21 AND 27
                THEN ST_Transform(ST_SetSRID(ST_MakePoint(near_lon, near_lat), 4326), 3826) END AS near
    FROM (SELECT core.search_norm(q) AS nq) n
    WHERE n.nq <> ''
  ),
  hit AS (
    -- 0065：「#編號」直接找那一筆，排在最前面（第 0 級）。只認 # 或全形＃接數字；純數字照舊比對名稱（門牌、名稱裡的數字）。
    --       找到了能不能回傳，照樣由下方的 pub view 決定：地圖上看不到的（歇業、重複、不顯示的分類）瀏覽頁找不到
    SELECT f.id AS fid, 0 AS tier, NULL::text AS matched_name, 'id'::text AS match
    FROM core.feature f
    WHERE f.id = substring(q FROM '^\s*[#＃]\s*([0-9]{1,18})\s*$')::bigint
    UNION ALL
    SELECT f.id AS fid,
           CASE WHEN core.search_norm(f.name) = p.nq THEN 1
                WHEN core.search_norm(f.name) LIKE p.pat || '%' THEN 2 ELSE 5 END AS tier,
           NULL::text AS matched_name, 'name'::text AS match
    FROM core.feature f, p
    WHERE f.name IS NOT NULL AND core.search_norm(f.name) LIKE '%' || p.pat || '%'
    UNION ALL
    -- 其他名稱：已失效的也搜（改名後搜舊名仍找得到，編輯情境 1）
    SELECT fn.feature_id,
           CASE WHEN core.search_norm(fn.name) = p.nq THEN 3
                WHEN core.search_norm(fn.name) LIKE p.pat || '%' THEN 4 ELSE 6 END,
           fn.name, fn.name_type
    FROM core.feature_name fn, p
    WHERE core.search_norm(fn.name) LIKE '%' || p.pat || '%'
    UNION ALL
    -- 分類：先找出名稱相符的分類並展開下層（feature_type 只有幾十列），再以等號連 feature_class（用得到索引）。
    -- 主分類與次要分類都算。只比對地標分類（LMK 之下，含地標性建物 LMK.BLDG；與 core.v_visible_feature.is_landmark 同一個定義），
    -- 否則搜「建物」會先撈出 30 萬棟再丟掉；最後是否算地標仍以 pub.landmark_point 為準（見下方）
    -- 0026：整理中的分類也比對（拆分還沒移完的圖徵仍在它底下）；合併留下的舊名稱（core.feature_type_alias）也算，回傳比對到的名稱
    SELECT fc.feature_id, 7, s.name_zh, 'class'
    FROM (
      SELECT sub.type_code AS code, m.name_zh
      FROM core.feature_type t
      CROSS JOIN p
      CROSS JOIN LATERAL (
        SELECT t.name_zh WHERE core.search_norm(t.name_zh) LIKE '%' || p.pat || '%'
        UNION ALL
        SELECT al.name FROM core.feature_type_alias al
        WHERE al.type_code = t.code AND core.search_norm(al.name) LIKE '%' || p.pat || '%'
        LIMIT 1
      ) m
      -- 0031：下層依分類樹（parent_code）展開，不再看代碼前綴
      JOIN core.type_ancestor sub ON sub.ancestor = t.code
      WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')
    ) s
    JOIN core.feature_class fc ON fc.type_code = s.code
  ),
  best AS (
    SELECT DISTINCT ON (h.fid) h.fid, h.tier, h.matched_name, h.match
    FROM hit h
    ORDER BY h.fid, h.tier, h.matched_name
  ),
  ranked AS (
    SELECT k.kind, b.fid, vf.name, b.matched_name, b.match, k.type_code, k.min_zoom, k.label_min_zoom,
           COALESCE(vf.rep_point, k.rep_point) AS rep_point, vf.village_code, k.layer, k.query_id, k.geom_id, k.geom AS shape,
           -- 第 5～7 級（包含、別名包含、分類相符）併成一組、組內依距離（0022）；沒有 near 時距離都是 NULL，等於照舊依級數
           row_number() OVER (ORDER BY CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END,
                                       CASE WHEN p.near IS NOT NULL THEN COALESCE(vf.rep_point, k.rep_point) <-> p.near END NULLS LAST,
                                       b.tier, k.is_featured DESC, k.sort_key NULLS LAST, length(vf.name), b.fid) AS ord
    FROM best b
    CROSS JOIN p
    JOIN core.v_visible_feature vf ON vf.id = b.fid
    -- 種類與顯示設定一律取自 pub 的 view（地圖上有什麼，搜尋就只回什麼）；同時在兩者時算地標（地標性建物）。
    -- 分類比對到的只回地標
    CROSS JOIN LATERAL (
      SELECT x.kind, x.type_code, x.min_zoom, x.label_min_zoom, x.is_featured, x.sort_key, x.layer, x.query_id, x.geom_id, x.geom, x.rep_point
      FROM (
        SELECT 1 AS ord, 'landmark'::text AS kind, lp.type_code, lp.min_zoom, lp.label_min_zoom, lp.is_featured, lp.sort_key,
               'landmark_point'::text AS layer, lp.id AS query_id, NULL::bigint AS geom_id, NULL::geometry AS geom, NULL::geometry AS rep_point
        FROM pub.landmark_point lp WHERE lp.id = b.fid
        UNION ALL
        SELECT 2, 'building', bd.type_code, bd.min_zoom, bd.label_min_zoom, false, NULL::smallint,
               'building', bd.id, NULL::bigint, NULL::geometry, NULL::geometry
        FROM pub.building bd WHERE bd.id = b.fid AND b.match <> 'class'
        UNION ALL
        -- 0041：交通、水系（分類比對不回傳：使用者 2026-10-18 決定只比對名稱）。一個圖徵可有多個幾何：取中心線（geom_id 小的）
        -- 0060：路線停用，路線成員的路段照一般的路段回傳（原本由路線代表、不單獨回傳）
        -- 0042：新加的支先依候選圖徵的主要分類擋（只引用外層 vf，每個候選一次性判斷）；不擋時每個候選都把交通、水系的 view 整個算一遍
        SELECT 3, 'transport', tl.type_code, tl.min_zoom, tl.label_min_zoom, false, tl.sort_key,
               'transport_line', tl.id, tl.geom_id, tl.geom, NULL::geometry
        FROM pub.transport_line tl WHERE split_part(vf.primary_type, '.', 1) = 'TRN' AND tl.id = b.fid AND b.match <> 'class'
        UNION ALL
        SELECT 4, 'water', wl.type_code, wl.min_zoom, wl.label_min_zoom, false, wl.sort_key,
               'water_line', wl.id, wl.geom_id, wl.geom, NULL::geometry
        FROM pub.water_line wl WHERE split_part(vf.primary_type, '.', 1) = 'WTR' AND wl.id = b.fid AND b.match <> 'class'
        UNION ALL
        SELECT 5, 'water', wa.type_code, wa.min_zoom, NULL::smallint, false, NULL::smallint,
               'water_area', wa.id, wa.geom_id, wa.geom, NULL::geometry
        FROM pub.water_area wa WHERE split_part(vf.primary_type, '.', 1) = 'WTR' AND wa.id = b.fid AND b.match <> 'class'
        UNION ALL
        -- 0072：後台新增的圖層（界線、控制點、管線…；決策紀錄第 33 條）。先依候選圖徵的主要分類擋（同 0042），分類比對不回（同交通、水系）。
        --       出現級取形狀與名稱較早的那一個（界線先出現名稱）
        SELECT 6, 'extra', ex.type_code, LEAST(ex.min_zoom, COALESCE(ex.label_min_zoom, ex.min_zoom)), ex.label_min_zoom, false, ex.sort_key,
               'extra_feature', ex.id, ex.geom_id, ex.geom, NULL::geometry
        FROM pub.extra_feature ex
        WHERE EXISTS (SELECT 1 FROM core.map_layer_main mm WHERE mm.main_code = split_part(vf.primary_type, '.', 1))
          AND ex.id = b.fid AND b.match <> 'class'   -- 改壞開關 search_no_extra
        UNION ALL
        -- 0070：沒有幾何的圖徵（使用者 2026-11-01：兩頁都找得到）。成員＝使用中的 Group 子圖徵、地圖上看得到的；成員有形狀才回。
        --       外接範圍＝成員的形狀合起來、代表點＝它的中心；沒有圖層（查詢用 api.feature_members）。分類比對不回（同交通、水系）
        SELECT 7, 'group', vf.primary_type, NULL::smallint, NULL::smallint, false, NULL::smallint,
               NULL::text, b.fid, NULL::bigint, m.geom, ST_Centroid(ST_Envelope(m.geom))
        FROM (SELECT ST_Collect(g.geom) AS geom
              FROM core.feature f0
              JOIN core.feature_relation r ON r.to_feature = f0.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
              JOIN core.v_visible_feature cv ON cv.id = r.from_feature AND NOT pub.type_hidden(cv.primary_type)
              JOIN core.feature_geom fg ON fg.feature_id = cv.id AND fg.role IN ('anchor', 'site', 'footprint', 'surface', 'centerline')
              JOIN core.geom g ON g.id = fg.geom_id
              WHERE f0.id = b.fid AND f0.no_geom) m
        WHERE m.geom IS NOT NULL AND b.match <> 'class' AND NOT pub.type_hidden(vf.primary_type)
      ) x
      ORDER BY x.ord, x.geom_id LIMIT 1
    ) k
    WHERE COALESCE(vf.rep_point, k.rep_point) IS NOT NULL
    ORDER BY ord
    LIMIT least(greatest(COALESCE(lim, 10), 1), 50)
  )
  -- 坐標轉換、外接範圍、村里名稱只對取出的這幾筆做。線、面跨好幾個區時列出經過的區（0041），村里不列
  SELECT r.kind, r.fid, r.name, r.matched_name, r.match, r.type_code, t.name_zh,
         COALESCE(tw.towns, v.town_name), CASE WHEN tw.towns IS NULL THEN v.village_name END,
         ST_X(ll.g), ST_Y(ll.g), r.min_zoom, r.label_min_zoom,
         r.layer, r.query_id, r.geom_id, ST_XMin(bx.e), ST_YMin(bx.e), ST_XMax(bx.e), ST_YMax(bx.e)
  FROM ranked r
  CROSS JOIN LATERAL (SELECT ST_Transform(r.rep_point, 4326) AS g) ll
  LEFT JOIN LATERAL (SELECT ST_Transform(ST_Envelope(r.shape), 4326) AS e WHERE r.shape IS NOT NULL) bx ON true
  LEFT JOIN LATERAL (
    SELECT string_agg(z.town_name, '、' ORDER BY z.town_name) AS towns
    FROM (SELECT DISTINCT vt.town_name FROM ref.village vt
          WHERE r.shape IS NOT NULL AND vt.geom && r.shape AND ST_Intersects(vt.geom, r.shape)) z
    -- 0070：沒有幾何的圖徵沒有村里代碼（使用者選留空），只在一個區時也列成員所在的區
    HAVING count(*) > 1 OR (r.kind = 'group' AND count(*) > 0)
  ) tw ON true
  LEFT JOIN core.feature_type t ON t.code = r.type_code
  LEFT JOIN ref.village v ON v.village_code = r.village_code
  ORDER BY r.ord
$$;
