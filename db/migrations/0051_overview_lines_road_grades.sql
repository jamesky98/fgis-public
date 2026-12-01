-- 0051 縮小時以中心線呈現道路與水系；面要夠寬才換成面；市區道路依 R2K 分四級（決策紀錄第 24 條，2026-10-24 定案）
--
-- 問題（0049 部署後 NAS 實測）：中心線預設關閉後，道路面 z16、水域面 z13 才出現，中間幾級只剩名稱。
-- 做法（第 24 條「做法」）：
--   1. 縮小時中心線當單線畫：面還不夠寬的級別，中心線放進單線的 view 與圖磚（「形狀」的開關、單線的樣式）；夠寬的級別改畫面。
--      pub.transport_single／water_single 加 overview 欄（true＝縮小時的中心線，false＝標為單線的）
--   2. 換成面的級別依每筆圖徵的寬度算：面要畫到 map.surface_min_px 像素寬（系統參數，預設 4）才換成面。
--      寬度＝2 × 面積 ÷ 周長（同一筆圖徵的面合計；細長的面約等於寬度），存在 core.feature_shape_width，由觸發器維護；
--      級別＝ceil(log2(143,010 × N ÷ 寬度))，143,010 m＝緯度 24° 時 z0 每像素的公尺數（156,543.03 × cos 24°；臺灣 22～25° 差 2% 以內）。
--      只用在有中心線（沒標單線）的圖徵：池塘、湖泊這種只有面的沒有線可以替代，照分類的出現級。
--      面的出現級取「分類的出現級」與「依寬度算的級別」較大者（分類的出現級變成下限，道路的下限從 z16 改 z13）
--   3. 市區道路依 R2K 分「一級道路」～「四級道路」4 個細類（TRN.9420600.LV1～LV4），匯入的資料照 attrs.road_level 重新歸類；
--      出現級、名稱級、樣式改由分類的顯示設定決定，拿掉每筆中心線各自存的出現級（原本比後台設定優先，後台改了沒有作用）。
--      R2K 的代碼意義資料說明沒有寫，名稱用中性的「一級～四級」（使用者 2026-10-24 選）；推論的意義寫在分類的 note
--   4. 系統參數改了要清圖磚快取：core.app_setting 加 t99_tiles_notify（0018）

SET LOCAL fgis.source = 'seed:0051';
SET LOCAL fgis.reason = '0051 縮小時以中心線呈現道路與水系、面夠寬才換成面、市區道路分四級（決策紀錄第 24 條）';

-- ============================================================
-- 1. 系統參數：面要多寬才換成面
-- ============================================================
INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('map.surface_min_px', 4, 1, 20, 'px', 'system',
   '道路面、水域面要畫到幾像素寬才從中心線換成面（依每筆的寬度算換成面的級別；只用在有中心線的圖徵，決策紀錄第 24 條）')
ON CONFLICT (key) DO NOTHING;

DROP TRIGGER IF EXISTS t99_tiles_notify ON core.app_setting;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON core.app_setting
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();

-- ============================================================
-- 2. 每筆圖徵的面的寬度（2 × 面積 ÷ 周長），觸發器維護
-- ============================================================
CREATE TABLE IF NOT EXISTS core.feature_shape_width (
  feature_id bigint PRIMARY KEY,
  width_m    double precision NOT NULL CHECK (width_m > 0)
);
COMMENT ON TABLE core.feature_shape_width IS
  '每筆圖徵的面（角色 surface）合計的寬度：2 × 面積 ÷ 周長。觸發器 t76_shape_width 維護，不要手動改（0051，決策紀錄第 24 條）';
REVOKE ALL ON core.feature_shape_width FROM PUBLIC;

CREATE OR REPLACE FUNCTION core.refresh_shape_width(p_feature bigint) RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE w double precision;
BEGIN
  SELECT 2 * sum(ST_Area(g.geom)) / NULLIF(sum(ST_Perimeter(g.geom)), 0) INTO w
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.feature_id = p_feature AND fg.role = 'surface';
  IF w IS NULL OR w <= 0 THEN
    DELETE FROM core.feature_shape_width WHERE feature_id = p_feature;
  ELSE
    INSERT INTO core.feature_shape_width (feature_id, width_m) VALUES (p_feature, w)
    ON CONFLICT (feature_id) DO UPDATE SET width_m = EXCLUDED.width_m
    WHERE core.feature_shape_width.width_m IS DISTINCT FROM EXCLUDED.width_m;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION core.trg_shape_width_fg() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') AND OLD.role = 'surface' THEN
    PERFORM core.refresh_shape_width(OLD.feature_id);
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') AND NEW.role = 'surface'
     AND (TG_OP = 'INSERT' OR OLD.role <> 'surface' OR OLD.feature_id <> NEW.feature_id OR OLD.geom_id <> NEW.geom_id) THEN
    PERFORM core.refresh_shape_width(NEW.feature_id);
  END IF;
  RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION core.trg_shape_width_geom() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE f bigint;
BEGIN
  FOR f IN SELECT DISTINCT fg.feature_id FROM core.feature_geom fg WHERE fg.geom_id = NEW.id AND fg.role = 'surface' LOOP
    PERFORM core.refresh_shape_width(f);
  END LOOP;
  RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS t76_shape_width ON core.feature_geom;
CREATE TRIGGER t76_shape_width AFTER INSERT OR UPDATE OR DELETE ON core.feature_geom
  FOR EACH ROW EXECUTE FUNCTION core.trg_shape_width_fg();
DROP TRIGGER IF EXISTS t76_shape_width ON core.geom;
CREATE TRIGGER t76_shape_width AFTER UPDATE OF geom ON core.geom
  FOR EACH ROW WHEN (OLD.geom IS DISTINCT FROM NEW.geom) EXECUTE FUNCTION core.trg_shape_width_geom();

REVOKE ALL ON FUNCTION core.refresh_shape_width(bigint) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.trg_shape_width_fg() FROM PUBLIC;
REVOKE ALL ON FUNCTION core.trg_shape_width_geom() FROM PUBLIC;

-- 既有資料
INSERT INTO core.feature_shape_width (feature_id, width_m)
SELECT fg.feature_id, 2 * sum(ST_Area(g.geom)) / sum(ST_Perimeter(g.geom))
FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
WHERE fg.role = 'surface'
GROUP BY fg.feature_id
HAVING sum(ST_Perimeter(g.geom)) > 0 AND sum(ST_Area(g.geom)) > 0
ON CONFLICT (feature_id) DO UPDATE SET width_m = EXCLUDED.width_m;

-- 換成面的級別：只算有中心線（沒標單線）的圖徵；分類的面出現級是下限。規則只寫在這裡（pub view 不能呼叫函式，踩過的坑第四、五節）
CREATE OR REPLACE VIEW core.v_shape_zoom AS
SELECT w.feature_id, w.width_m,
       GREATEST(ds.min_zoom,
                LEAST(24, GREATEST(0, ceil(ln(143010 * s.value / w.width_m) / ln(2)))))::smallint AS zoom
FROM core.feature_shape_width w
CROSS JOIN (SELECT value FROM core.app_setting WHERE key = 'map.surface_min_px') s
JOIN core.feature_class pc ON pc.feature_id = w.feature_id AND pc.is_primary
LEFT JOIN core.type_display_eff ds ON ds.type_code = pc.type_code AND ds.role = 'surface'
WHERE EXISTS (SELECT 1 FROM core.feature_geom c WHERE c.feature_id = w.feature_id AND c.role = 'centerline' AND NOT c.as_shape);
COMMENT ON VIEW core.v_shape_zoom IS
  '有中心線的交通、水系：面從哪一級開始畫（面要畫到 map.surface_min_px 像素寬；分類的面出現級是下限）。中心線縮小時畫到這一級的前一級（0051）';
REVOKE ALL ON core.v_shape_zoom FROM PUBLIC;

-- ============================================================
-- 3. 面的出現級＝分類的出現級與依寬度算的級別較大者（0038 的本體，只改 min_zoom）
-- ============================================================
CREATE OR REPLACE VIEW core.v_line_area AS
SELECT vf.id, g.id AS geom_id, vf.name, vf.primary_type AS type_code, fg.role, split_part(vf.primary_type, '.', 1) AS main_code,
       CASE WHEN fg.role = 'surface'
            THEN GREATEST(COALESCE(fg.min_zoom, d.min_zoom), (SELECT sz.zoom FROM core.v_shape_zoom sz WHERE sz.feature_id = vf.id))
            ELSE COALESCE(fg.min_zoom, d.min_zoom) END::smallint AS min_zoom,
       COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint AS z_order, d.sort_key, d.style_key, d.label_min_zoom, d.label_field,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role IN ('centerline', 'surface')
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = fg.role
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
WHERE split_part(vf.primary_type, '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = vf.primary_type);

-- ============================================================
-- 4. 單線的 view 加上縮小時的中心線（0049 的本體＋第二段）
-- ============================================================
-- 縮小時的中心線：出現級照分類的單線設定，畫到換成面的前一級；樣式也是單線的（與單線、面看起來是同一套）
CREATE OR REPLACE VIEW core.v_line_single AS
SELECT vf.id, g.id AS geom_id, vf.name, vf.primary_type AS type_code, split_part(vf.primary_type, '.', 1) AS main_code,
       COALESCE(fg.min_zoom, d.min_zoom) AS min_zoom, COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint AS z_order, d.sort_key, d.style_key,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom, false AS overview
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'centerline' AND fg.as_shape
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = 'single'
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
WHERE split_part(vf.primary_type, '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = vf.primary_type)
UNION ALL
SELECT vf.id, g.id, vf.name, vf.primary_type, split_part(vf.primary_type, '.', 1),
       COALESCE(fg.min_zoom, d.min_zoom), LEAST(COALESCE(fg.max_zoom, d.max_zoom), sz.zoom - 1)::smallint,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint, d.sort_key, d.style_key,
       vf.attrs ->> 'level', vf.village_code, g.geom, true
FROM core.v_visible_feature vf
JOIN core.v_shape_zoom sz ON sz.feature_id = vf.id
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'centerline' AND NOT fg.as_shape
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = 'single'
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
WHERE split_part(vf.primary_type, '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = vf.primary_type);
COMMENT ON VIEW core.v_line_single IS
  '交通、水系的單線：標為形狀的中心線（overview＝false），與縮小時代替面的中心線（overview＝true，畫到換成面的前一級；0049、0051）';
REVOKE ALL ON core.v_line_single FROM PUBLIC;

CREATE OR REPLACE VIEW pub.transport_single AS
SELECT x.id, x.geom_id, x.name, x.type_code, x.min_zoom, x.max_zoom, x.z_order, x.style_key, x.level,
       left(x.village_code, 5) AS county_code, left(x.village_code, 8) AS town_code, x.village_code, x.geom, x.overview
FROM core.v_line_single x
WHERE x.main_code = 'TRN';

CREATE OR REPLACE VIEW pub.water_single AS
SELECT x.id, x.geom_id, x.name, x.type_code, x.min_zoom, x.max_zoom, x.z_order, x.style_key,
       left(x.village_code, 5) AS county_code, left(x.village_code, 8) AS town_code, x.village_code, x.geom, x.overview
FROM core.v_line_single x
WHERE x.main_code = 'WTR';

-- ============================================================
-- 5. 市區道路分四級（R2K；推論的意義見決策紀錄第 24 條）
-- ============================================================
INSERT INTO core.feature_type (code, parent_code, name_zh, name_en, default_link, allowed_geom, sort_order, note) VALUES
  ('TRN.9420600.LV1', 'TRN.9420600', '一級道路', 'Road grade 1', 'none', '{}', 1,
   '臺中市道路圖 R2K＝1（代碼意義資料說明沒有寫；8 區統計：快速道路與主要幹道，如台74、國1、環中路、臺灣大道，路寬中位 30 m）'),
  ('TRN.9420600.LV2', 'TRN.9420600', '二級道路', 'Road grade 2', 'none', '{}', 2,
   '臺中市道路圖 R2K＝2（推論：次要幹道，如忠明南路、文心路、黎明路，路寬中位 20 m）'),
  ('TRN.9420600.LV3', 'TRN.9420600', '三級道路', 'Road grade 3', 'none', '{}', 3,
   '臺中市道路圖 R2K＝3（推論：集散道路，如民權路、美村路、英才路，路寬中位 20 m）'),
  ('TRN.9420600.LV4', 'TRN.9420600', '四級道路', 'Road grade 4', 'none', '{}', 4,
   '臺中市道路圖 R2K＝4（推論：一般街道與巷弄，路寬中位 8 m）')
ON CONFLICT (code) DO NOTHING;

INSERT INTO core.feature_type_mapping (scheme_code, external_code, feature_type_code, external_label, match_kind) VALUES
  ('TC_ROAD_CLASS', 'urban1', 'TRN.9420600.LV1', '市區道路 R2K＝1', 'exact'),
  ('TC_ROAD_CLASS', 'urban2', 'TRN.9420600.LV2', '市區道路 R2K＝2', 'exact'),
  ('TC_ROAD_CLASS', 'urban3', 'TRN.9420600.LV3', '市區道路 R2K＝3', 'exact'),
  ('TC_ROAD_CLASS', 'urban4', 'TRN.9420600.LV4', '市區道路 R2K＝4', 'exact')
ON CONFLICT DO NOTHING;

-- 既有的市區道路照匯入時存的 road_level 歸類（沒有 road_level 的留在市區道路）
UPDATE core.feature_class c SET type_code = 'TRN.9420600.LV' || (f.attrs ->> 'road_level')
FROM core.feature f
WHERE f.id = c.feature_id AND c.is_primary AND c.type_code = 'TRN.9420600'
  AND f.attrs ->> 'road_level' IN ('1', '2', '3', '4');

-- 中心線各自存的出現級拿掉（改由分類的顯示設定決定；匯入腳本同時不再寫）
UPDATE core.feature_geom fg SET min_zoom = NULL
FROM core.feature_class c
WHERE c.feature_id = fg.feature_id AND c.is_primary AND c.type_code LIKE 'TRN.942%'
  AND fg.role = 'centerline' AND fg.min_zoom IS NOT NULL;

-- ============================================================
-- 6. 樣式與顯示設定（第 24 條的等級表；之後都在後台調）
-- ============================================================
INSERT INTO core.map_style (style_key, kind, style) VALUES
  ('trn.road.hw', 'line', '{"stroke":"#e8862e","strokeWidth":4,"casing":{"color":"#a65a1a","width":6}}'),
  ('trn.road.1',  'line', '{"stroke":"#e0a43a","strokeWidth":3}'),
  ('trn.road.2',  'line', '{"stroke":"#e0a43a","strokeWidth":2.5}'),
  ('trn.road.3',  'line', '{"stroke":"#e6b35c","strokeWidth":2}'),
  ('trn.road.4',  'line', '{"stroke":"#d9c08f","strokeWidth":1.5}')
ON CONFLICT (style_key) DO NOTHING;

-- 中心線（名稱級在這裡）與單線（縮小時的線也用這一列）：從「交通」解析後的設定複製，改出現級、名稱級、排擠順序、繪製順序、樣式
INSERT INTO core.feature_type_display
  (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules)
SELECT v.code, e.role, e.tile_layer, v.min_zoom, e.max_zoom, v.sort_key,
       CASE WHEN e.role = 'single' THEN v.z_order ELSE e.z_order END,
       CASE WHEN e.role = 'centerline' THEN v.label_min_zoom END, e.label_field,
       CASE WHEN e.role = 'single' THEN v.style_key ELSE e.style_key END, e.rules
FROM (VALUES
  ('TRN.9420100',     11, 12, 60,  25, 'trn.road.hw'),
  ('TRN.9420200',     11, 12, 60,  25, 'trn.road.hw'),
  ('TRN.9420600.LV1', 11, 13, 70,  24, 'trn.road.1'),
  ('TRN.9420600.LV2', 12, 14, 80,  23, 'trn.road.2'),
  ('TRN.9420600.LV3', 13, 15, 90,  22, 'trn.road.3'),
  ('TRN.9420600.LV4', 15, 16, 100, 21, 'trn.road.4')
) v (code, min_zoom, label_min_zoom, sort_key, z_order, style_key)
JOIN core.type_display_eff e ON e.type_code = 'TRN' AND e.role IN ('centerline', 'single')
ON CONFLICT (type_code, role) DO NOTHING;

-- 道路面的出現級改成下限 z13（實際由寬度決定：30 m 的路 z15、8 m 的巷 z17）；後台改過的不動
UPDATE core.feature_type_display SET min_zoom = 13 WHERE type_code = 'TRN' AND role = 'surface' AND min_zoom = 16;
