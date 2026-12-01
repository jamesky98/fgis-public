-- 0032 交通與水系圖層（決策紀錄第 20 條補充：圖層依主要分類分、線狀名稱沿線標、路線、疊放順序）
--
-- 使用者決定（2026-10-16）：
--   - 使用者看到的圖層依主要分類分；技術上每個主要分類依幾何型別拆成圖磚來源：
--       交通：pub.tile_transport_line（道路中心線、鐵路、捷運）、pub.tile_transport_area（道路面、橋面等）
--       水系：pub.tile_water_line（河川、溝渠中心線）、pub.tile_water_area（河道面、湖泊、埤塘）
--     圖層內的樣式、比例尺、排擠仍由分類的顯示設定決定（feature_type_display，往上層沿用）。
--   - 線狀圖徵的名稱沿線標（圖磚帶 label，前端沿線排字）；面狀水域的名稱之後依「名稱只標在主點」由主點標（匯入時建主點）。
--   - 路線（公車、捷運）：自己不存幾何，以 core.route_member 依序連結路段（順序、方向；一個路段可屬於多條路線）。
--     形狀由 core.v_route_geom 依順序即時組成；地圖上選了才畫（不做圖磚）。這不是「從屬」。
--   - 疊放順序：水系面 → 地標範圍 → 建物 → 交通 → 水系線 → 地標點（前端圖層的 zIndex）。
--
-- 資料表的改變：
--   - core.geom 允許 LineString、MultiLineString（0003 只允許點與面）。
--   - 幾何角色新增 centerline（中心線）、surface（面：道路面、河道面、水域）。
--   - 交通（TRN）、水系（WTR）允許的幾何：centerline、surface、anchor（主點，之後給面狀水域標名稱）。
--   - feature_type_display.tile_layer 新增四個圖層。
-- 層級（地面、高架、地下）：之後由交通的屬性欄位表達（決策第 20 條：分類自帶屬性欄位），這裡先讀 attrs.level 當繪製順序。
-- 搜尋（api.search_features）還不含交通、水系：要等資料匯入後一起做（CLAUDE.md 第一節對照表「新增圖徵子類別」）。

SET LOCAL fgis.source = 'seed:0032';
SET LOCAL fgis.reason = '0032 交通與水系圖層（決策紀錄第 20 條補充）';

-- ============================================================
-- 1. 幾何型別與角色
-- ============================================================
DO $$
DECLARE c record;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
           WHERE conrelid = 'core.geom'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) LIKE '%st_geometrytype%'
  LOOP
    EXECUTE format('ALTER TABLE core.geom DROP CONSTRAINT %I', c.conname);
  END LOOP;
END $$;
ALTER TABLE core.geom ADD CONSTRAINT geom_type_check
  CHECK (ST_GeometryType(geom) IN ('ST_Point', 'ST_LineString', 'ST_MultiLineString', 'ST_Polygon', 'ST_MultiPolygon'));

INSERT INTO ref.geom_role (code, name_zh, allowed_types) VALUES
  ('centerline', '中心線（道路、鐵路、河川）', '{ST_LineString,ST_MultiLineString}'),
  ('surface',    '面（道路面、河道面、水域）', '{ST_Polygon,ST_MultiPolygon}')
ON CONFLICT (code) DO NOTHING;

UPDATE core.feature_type SET allowed_geom = '{centerline,surface,anchor}' WHERE code IN ('TRN', 'WTR');

-- 圖磚圖層：0003 的 CHECK 只有三個
DO $$
DECLARE c record;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
           WHERE conrelid = 'core.feature_type_display'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) LIKE '%tile_layer%'
  LOOP
    EXECUTE format('ALTER TABLE core.feature_type_display DROP CONSTRAINT %I', c.conname);
  END LOOP;
END $$;
ALTER TABLE core.feature_type_display ADD CONSTRAINT feature_type_display_tile_layer_check
  CHECK (tile_layer IN ('building', 'landmark_point', 'landmark_area',
                        'transport_line', 'transport_area', 'water_line', 'water_area'));

-- ============================================================
-- 2. 路線（公車、捷運）：路線是一個圖徵，依序連結路段
-- ============================================================
INSERT INTO core.feature_type (code, parent_code, name_zh, name_en, default_link, allowed_geom, sort_order, note) VALUES
  ('TRN.ROUTE',     'TRN',       '路線',     'Route',         'none', '{}', 95, '本系統自訂：路線自己不存幾何，以 core.route_member 依序連結路段'),
  ('TRN.ROUTE.BUS', 'TRN.ROUTE', '公車路線', 'Bus route',     'none', '{}', 1,  NULL),
  ('TRN.ROUTE.MRT', 'TRN.ROUTE', '捷運路線', 'Transit route', 'none', '{}', 2,  NULL)
ON CONFLICT (code) DO NOTHING;

CREATE TABLE IF NOT EXISTS core.route_member (
  route_id   bigint  NOT NULL REFERENCES core.feature (id) ON DELETE CASCADE,
  seq        integer NOT NULL CHECK (seq > 0),
  member_id  bigint  NOT NULL REFERENCES core.feature (id),
  -- 沿路段的方向：forward 順著路段的畫線方向、backward 逆向、both 雙向
  direction  text    NOT NULL DEFAULT 'forward' CHECK (direction IN ('forward', 'backward', 'both')),
  -- 去程、返程等不同走法分開記（同一條路線可有多個 variant）
  variant    text    NOT NULL DEFAULT 'main' CHECK (variant ~ '^[a-z0-9_]{1,20}$'),
  valid_from date,
  valid_to   date,
  src        text    NOT NULL DEFAULT 'manual',
  PRIMARY KEY (route_id, variant, seq),
  CHECK (route_id <> member_id),
  CHECK (valid_to IS NULL OR valid_from IS NULL OR valid_to >= valid_from)
);
CREATE INDEX IF NOT EXISTS route_member_member_idx ON core.route_member (member_id);
COMMENT ON TABLE core.route_member IS '路線成員：路線（交通 > 路線）依序連結路段（交通的中心線圖徵）；0032，決策紀錄第 20 條補充';
REVOKE ALL ON core.route_member FROM PUBLIC;

-- 路線的主分類要在「路線」底下；成員要是有中心線的交通圖徵（不是路線本身）
CREATE OR REPLACE FUNCTION core.trg_route_member_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature_class fc JOIN core.type_ancestor a ON a.type_code = fc.type_code
                 WHERE fc.feature_id = NEW.route_id AND fc.is_primary AND a.ancestor = 'TRN.ROUTE') THEN
    RAISE EXCEPTION '圖徵 % 不是路線（主分類要在「交通 > 路線」底下）', NEW.route_id USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = NEW.member_id AND role = 'centerline') THEN
    RAISE EXCEPTION '路線成員 % 沒有中心線', NEW.member_id USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM core.feature_class fc JOIN core.type_ancestor a ON a.type_code = fc.type_code
             WHERE fc.feature_id = NEW.member_id AND fc.is_primary AND a.ancestor = 'TRN.ROUTE') THEN
    RAISE EXCEPTION '路線成員 % 本身是路線（路線不能套路線）', NEW.member_id USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION core.trg_route_member_check() FROM PUBLIC;
DROP TRIGGER IF EXISTS t05_route_member_check ON core.route_member;
CREATE TRIGGER t05_route_member_check BEFORE INSERT OR UPDATE ON core.route_member
  FOR EACH ROW EXECUTE FUNCTION core.trg_route_member_check();
DROP TRIGGER IF EXISTS t10_src ON core.route_member;
CREATE TRIGGER t10_src BEFORE INSERT OR UPDATE ON core.route_member
  FOR EACH ROW EXECUTE FUNCTION core.trg_src();
DROP TRIGGER IF EXISTS t90_change_log ON core.route_member;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.route_member
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('route_id', 'variant', 'seq');

-- 路線的形狀：依順序把成員的中心線接起來（逆向的反轉）；有效中的成員才算。規則只在這裡
CREATE OR REPLACE VIEW core.v_route_geom AS
SELECT rm.route_id, rm.variant,
       -- 成員可能是 LineString 與 MultiLineString 混合：ST_Collect 會成為 GeometryCollection，先取出線再合併
       ST_LineMerge(ST_CollectionExtract(
         ST_Collect(CASE WHEN rm.direction = 'backward' THEN ST_Reverse(g.geom) ELSE g.geom END ORDER BY rm.seq, g.id), 2)) AS geom,
       count(*) AS segments
FROM core.route_member rm
JOIN core.feature_geom fg ON fg.feature_id = rm.member_id AND fg.role = 'centerline'
JOIN core.geom g ON g.id = fg.geom_id
WHERE rm.valid_to IS NULL
GROUP BY rm.route_id, rm.variant;
COMMENT ON VIEW core.v_route_geom IS '路線形狀（依 route_member 順序即時組成；0032）';
REVOKE ALL ON core.v_route_geom FROM PUBLIC;

-- ============================================================
-- 3. 樣式與顯示設定（後台「樣式」「分類」分頁都改得到）
-- ============================================================
INSERT INTO core.map_style (style_key, kind, style) VALUES
  ('trn.road',  'line', '{"stroke":"#e0a43a","strokeWidth":2}'),
  ('trn.rail',  'line', '{"stroke":"#4a4a4a","strokeWidth":2.5}'),
  ('trn.mrt',   'line', '{"stroke":"#2e8b57","strokeWidth":3}'),
  ('trn.area',  'fill', '{"fill":"#f5ead3","stroke":"#d8b98a","strokeWidth":0.5}'),
  ('wtr.river', 'line', '{"stroke":"#3a7fc1","strokeWidth":2}'),
  ('wtr.area',  'fill', '{"fill":"#aed0ee","stroke":"#7fb0db","strokeWidth":0.5}')
ON CONFLICT (style_key) DO NOTHING;

-- 試作的預設值：道路中心線 z13 起、名稱 z15 起；鐵路與捷運 z11 起；道路面 z16 起；河川中心線 z11 起、名稱 z13；水域面 z13 起。
-- 匯入後依實際密度調整（後台「分類」分頁）。z_order：同一圖層內大者在上（之後由層級屬性細分）
INSERT INTO core.feature_type_display
  (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key) VALUES
  ('TRN',         'centerline', 'transport_line', 13, 24, 100, 20, 15, 'name', 'trn.road'),
  ('TRN',         'surface',    'transport_area', 16, 24, 100, 10, NULL, 'name', 'trn.area'),
  ('TRN.9410000', 'centerline', 'transport_line', 11, 24,  50, 30, 14, 'name', 'trn.rail'),
  ('TRN.9430000', 'centerline', 'transport_line', 11, 24,  40, 40, 13, 'name', 'trn.mrt'),
  ('WTR',         'centerline', 'water_line',     11, 24, 100, 10, 13, 'name', 'wtr.river'),
  ('WTR',         'surface',    'water_area',     13, 24, 100, 10, NULL, 'name', 'wtr.area')
ON CONFLICT (type_code, role) DO NOTHING;

-- ============================================================
-- 4. 對服務公開的 view（GeoServer 查詢；Martin 圖磚函式也讀這裡）
--    主鍵 (id, geom_id)：一個圖徵可以有多段中心線、多塊面（與 landmark_area 相同）
-- ============================================================
CREATE OR REPLACE VIEW core.v_line_area AS
SELECT vf.id, g.id AS geom_id, vf.name, vf.primary_type AS type_code, fg.role, split_part(vf.primary_type, '.', 1) AS main_code,
       COALESCE(fg.min_zoom, d.min_zoom) AS min_zoom, COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       d.z_order, d.sort_key, d.style_key, d.label_min_zoom, d.label_field,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role IN ('centerline', 'surface')
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = fg.role
WHERE split_part(vf.primary_type, '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = vf.primary_type);
COMMENT ON VIEW core.v_line_area IS '交通、水系的中心線與面（四個 pub view 的共同基底；0032）';
REVOKE ALL ON core.v_line_area FROM PUBLIC;

CREATE OR REPLACE VIEW pub.transport_line AS
SELECT x.id, x.geom_id, x.name, sn.short_name, x.type_code, x.min_zoom, x.max_zoom, x.z_order, x.sort_key, x.style_key,
       x.label_min_zoom, x.label_field, x.level,
       left(x.village_code, 5) AS county_code, left(x.village_code, 8) AS town_code, x.village_code, x.geom
FROM core.v_line_area x
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = x.id AND n.name_type = 'short' AND n.valid_to IS NULL ORDER BY n.id LIMIT 1
) sn ON true
WHERE x.main_code = 'TRN' AND x.role = 'centerline';

CREATE OR REPLACE VIEW pub.transport_area AS
SELECT x.id, x.geom_id, x.name, x.type_code, x.min_zoom, x.max_zoom, x.z_order, x.style_key, x.level,
       left(x.village_code, 5) AS county_code, left(x.village_code, 8) AS town_code, x.village_code, x.geom
FROM core.v_line_area x
WHERE x.main_code = 'TRN' AND x.role = 'surface';

CREATE OR REPLACE VIEW pub.water_line AS
SELECT x.id, x.geom_id, x.name, sn.short_name, x.type_code, x.min_zoom, x.max_zoom, x.z_order, x.sort_key, x.style_key,
       x.label_min_zoom, x.label_field,
       left(x.village_code, 5) AS county_code, left(x.village_code, 8) AS town_code, x.village_code, x.geom
FROM core.v_line_area x
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = x.id AND n.name_type = 'short' AND n.valid_to IS NULL ORDER BY n.id LIMIT 1
) sn ON true
WHERE x.main_code = 'WTR' AND x.role = 'centerline';

CREATE OR REPLACE VIEW pub.water_area AS
SELECT x.id, x.geom_id, x.name, x.type_code, x.min_zoom, x.max_zoom, x.z_order, x.style_key,
       left(x.village_code, 5) AS county_code, left(x.village_code, 8) AS town_code, x.village_code, x.geom
FROM core.v_line_area x
WHERE x.main_code = 'WTR' AND x.role = 'surface';

INSERT INTO pub.gt_pk_metadata (table_schema, table_name, pk_column, pk_column_idx, pk_policy, pk_sequence) VALUES
  ('pub', 'transport_line', 'id', 1, 'assigned', NULL), ('pub', 'transport_line', 'geom_id', 2, 'assigned', NULL),
  ('pub', 'transport_area', 'id', 1, 'assigned', NULL), ('pub', 'transport_area', 'geom_id', 2, 'assigned', NULL),
  ('pub', 'water_line',     'id', 1, 'assigned', NULL), ('pub', 'water_line',     'geom_id', 2, 'assigned', NULL),
  ('pub', 'water_area',     'id', 1, 'assigned', NULL), ('pub', 'water_area',     'geom_id', 2, 'assigned', NULL)
ON CONFLICT DO NOTHING;

-- ============================================================
-- 5. Martin 圖磚函式（與 0007 的 tile_landmark_area 同一個寫法）
-- ============================================================
-- 各圖層最小的出現比例尺：0011 的本體，角色對照加上四個圖層
CREATE OR REPLACE VIEW pub.tile_layer_zoom AS
SELECT x.tile_layer,
       min(x.min_zoom) AS min_zoom,
       min(x.min_zoom) FILTER (WHERE NOT x.featured) AS base_min_zoom
FROM (
  SELECT d.tile_layer, d.min_zoom, false AS featured FROM core.feature_type_display d
  UNION ALL
  SELECT l.tile_layer, fg.min_zoom, false
  FROM core.feature_geom fg
  JOIN (VALUES ('anchor', 'landmark_point'), ('footprint', 'building'),
               ('footprint', 'landmark_area'), ('site', 'landmark_area'),
               ('centerline', 'transport_line'), ('centerline', 'water_line'),
               ('surface', 'transport_area'), ('surface', 'water_area')) l (role, tile_layer) ON l.role = fg.role
  WHERE fg.min_zoom IS NOT NULL
  UNION ALL
  SELECT 'landmark_point', fl.min_zoom, true FROM core.featured_landmark fl WHERE fl.min_zoom IS NOT NULL
) x
GROUP BY x.tile_layer;

-- 線：名稱沿線標（z ≥ label_min_zoom 才帶 label）；主鍵 (id, geom_id) 不唯一於 MVT feature id，id、geom_id 放屬性
CREATE OR REPLACE FUNCTION pub.tile_transport_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'transport_line'))
  SELECT ST_AsMVT(t, 'transport_line', 4096, 'geom') FROM (
    SELECT l.id, l.geom_id, l.type_code, l.z_order, l.sort_key, l.style_key, l.level,
           CASE WHEN z >= COALESCE(l.label_min_zoom, 99)
                THEN CASE WHEN l.label_field = 'short' THEN COALESCE(l.short_name, l.name) ELSE l.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(l.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.transport_line l, bb
    WHERE bb.q IS NOT NULL AND l.geom && bb.q AND z BETWEEN l.min_zoom AND l.max_zoom
    ORDER BY l.z_order, l.sort_key, l.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION pub.tile_transport_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'transport_area'))
  SELECT ST_AsMVT(t, 'transport_area', 4096, 'geom') FROM (
    SELECT a.id, a.geom_id, a.type_code, a.z_order, a.style_key, a.level,
           ST_AsMVTGeom(ST_Transform(a.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.transport_area a, bb
    WHERE bb.q IS NOT NULL AND a.geom && bb.q AND z BETWEEN a.min_zoom AND a.max_zoom
    ORDER BY a.z_order, a.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION pub.tile_water_line(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'water_line'))
  SELECT ST_AsMVT(t, 'water_line', 4096, 'geom') FROM (
    SELECT l.id, l.geom_id, l.type_code, l.z_order, l.sort_key, l.style_key,
           CASE WHEN z >= COALESCE(l.label_min_zoom, 99)
                THEN CASE WHEN l.label_field = 'short' THEN COALESCE(l.short_name, l.name) ELSE l.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(l.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.water_line l, bb
    WHERE bb.q IS NOT NULL AND l.geom && bb.q AND z BETWEEN l.min_zoom AND l.max_zoom
    ORDER BY l.z_order, l.sort_key, l.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

CREATE OR REPLACE FUNCTION pub.tile_water_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'water_area'))
  SELECT ST_AsMVT(t, 'water_area', 4096, 'geom') FROM (
    SELECT a.id, a.geom_id, a.type_code, a.z_order, a.style_key,
           ST_AsMVTGeom(ST_Transform(a.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.water_area a, bb
    WHERE bb.q IS NOT NULL AND a.geom && bb.q AND z BETWEEN a.min_zoom AND a.max_zoom
    ORDER BY a.z_order, a.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

COMMENT ON FUNCTION pub.tile_transport_line(integer, integer, integer) IS
  '{"description":"交通的中心線（道路、鐵路、捷運；名稱沿線標）","bounds":[118,21,124,27]}';
COMMENT ON FUNCTION pub.tile_transport_area(integer, integer, integer) IS
  '{"description":"交通的面（道路面等）","bounds":[118,21,124,27]}';
COMMENT ON FUNCTION pub.tile_water_line(integer, integer, integer) IS
  '{"description":"水系的中心線（河川、溝渠；名稱沿線標）","bounds":[118,21,124,27]}';
COMMENT ON FUNCTION pub.tile_water_area(integer, integer, integer) IS
  '{"description":"水系的面（河道面、湖泊、埤塘）","bounds":[118,21,124,27]}';

-- 圖磚函式以查詢者身分執行；pub 的預設權限給 martin_ro、geoserver_rw 讀 view（0001）。函式逐一收回 PUBLIC 再給服務帳號
-- （schema 的預設權限收不回 PUBLIC，踩過的坑第四節）
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['pub.tile_transport_line(integer, integer, integer)', 'pub.tile_transport_area(integer, integer, integer)',
                           'pub.tile_water_line(integer, integer, integer)', 'pub.tile_water_area(integer, integer, integer)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO martin_ro', f);
  END LOOP;
END $$;

-- ============================================================
-- 6. 編輯後清快取：路線成員不影響圖磚（路線選了才畫），不加 t99_tiles_notify
-- ============================================================
