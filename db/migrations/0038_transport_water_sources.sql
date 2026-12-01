-- 0038 交通、水系匯入用的參照資料（決策紀錄第 20 條補充 2026-10-17：交通、水系的資料來源與道路的做法）
--
-- 1. 資料來源 T01～T03、H01～H03（資料來源紀錄同名各節；sha256 為主要的壓縮檔或 JSON）。
-- 2. 幾何的取得方式：臺中市道路圖、國土測繪中心交通路網、水利署河川圖資，以及「由中心線與路寬推算」（道路面；
--    使用者決定測試階段以路寬推出、正式上線時若有可用的道路面資料就整批替換——以這個代碼找出要替換的面）。
-- 3. 層級（地面、高架、地下）是屬性，不是分類（使用者 2026-10-17 決定：國道是等級、高架是建造方式，兩者無關）：
--    記在 attrs.level；core.v_line_area 依層級調整繪製順序（高架 +5、地下 −5），圖磚依 z_order 排序輸出，後畫的在上面。
--    層級與加減值寫在代碼表 ref.feature_level 一處。不用函式：pub view 呼叫的函式要 SECURITY DEFINER（踩過的坑第四節），
--    而 SECURITY DEFINER 函式不能內嵌、每列呼叫一次（0026 讓圖磚慢一倍）；view 以擁有者權限讀代碼表，兩個問題都沒有。
-- 4. 分類對照（規則只在對照表一處；匯入腳本只算出「類別代碼」，由這裡對到分類）：
--    TC_ROAD_CLASS（臺中市道路圖的道路類別，依路名與道路型態判斷，見 tools/data/import_transport_water.py）、
--    NLSC_TRN（國土測繪中心交通路網的系統）、WRA_RIVER（水利署河川圖資）、OSM 的水系標籤。

SET LOCAL fgis.source = 'seed:0038';
SET LOCAL fgis.reason = '0038 交通、水系匯入用的參照資料';

-- ============================================================
-- 1. 資料來源
-- ============================================================
INSERT INTO core.data_source (code, title, version, url, license, acquired_at, sha256, note) VALUES
  ('T01', '臺中市各類道路圖(最新版114年成果)', '114 年期末（R0002 1226、R0003 1106、R0004 1106、R0005 1229）',
   'https://data.gov.tw/dataset/177459', '政府資料開放授權條款－第1版', '2026-10-17 15:15:02+08',
   'be6b807b326d4aa47a17bb383b5df16ad146215dd08561d339590cf89a547caa',
   '提供機關：臺中市政府數位發展局。sha256 為道路中心線 114期末_R0002_1226 (2).7z；道路面 R0003 全市只有 1 個無效多邊形，不使用'),
  ('T02', '臺灣鐵路（交通路網數值圖）', '1150409', 'https://data.gov.tw/dataset/73220',
   '政府資料開放授權條款－第1版', '2026-10-17 15:12:42+08',
   '924f0b41f28205f4d77d3f6e27e753ecc29060e131f000457ea030ef76bf653b', '提供機關：內政部國土測繪中心。坐標 TWD97[2020] TM2，視同 EPSG:3826'),
  ('T03', '捷運（交通路網數值圖）', '1150409', 'https://data.gov.tw/dataset/73222',
   '政府資料開放授權條款－第1版', '2026-10-17 15:12:43+08',
   'f5b8e8f38e2653786e779d3bc2eaf9a75aa5d7040f1ffd09ba9441079a9790f9', '提供機關：內政部國土測繪中心。坐標 TWD97[2020] TM2，視同 EPSG:3826'),
  ('H01', '河川河道（面）', '平臺 2026-10-16 更新', 'https://data.gov.tw/dataset/25781',
   '政府資料開放授權條款－第1版', '2026-10-17 15:15:33+08',
   'ce5edd43f48e90fdab2f39abc5a192fb62bb19f242f6c4a541ac1b3c236e2aa2', '提供機關：經濟部水利署。sha256 為 RIVERPOLY.zip；參考用，非正式河川界線'),
  ('H02', '河川支流（線）', '平臺 2026-10-16 更新', 'https://data.gov.tw/dataset/25780',
   '政府資料開放授權條款－第1版', '2026-10-17 15:15:36+08',
   '473f7ec6414c9a7c856433b98b89f8a058daafe9926da195039b1315da650675', '提供機關：經濟部水利署。sha256 為 RIVERLIN.zip；一條河一筆多段線'),
  ('H03', 'OpenStreetMap 水域面與水道線（原臺中市 8 區外接矩形）', '2026-10-17T07:13:51Z～07:30:58Z',
   'https://overpass-api.de/', 'ODbL 1.0（© OpenStreetMap contributors）', '2026-10-17 15:33:47+08',
   '553db366ef923179916e717710dedc414804e2bdfc2c1f386be015beb51a72cc', 'sha256 為 osm_water.json')
ON CONFLICT (code) DO NOTHING;

-- ============================================================
-- 2. 幾何的取得方式
-- ============================================================
INSERT INTO ref.geom_method (code, name_zh) VALUES
  ('tc_road',       '臺中市道路圖'),
  ('nlsc_trn',      '國土測繪中心交通路網數值圖'),
  ('wra_river',     '水利署河川圖資'),
  ('derived_width', '由中心線與路寬推算（測試用，待正式資料替換）')
ON CONFLICT (code) DO NOTHING;

-- ============================================================
-- 3. 層級（地面、高架、地下）的繪製順序
-- ============================================================
-- 同一圖層內 z_order 大者在上（平面道路中心線 20、鐵路 30、捷運 40；面 10）。高架 +5：疊在平面道路上、仍在鐵路下。
-- 之後「分類自帶屬性欄位」（決策第 20 條第 2 階段）做好後，這張表就是「層級」欄位的合法值。
CREATE TABLE IF NOT EXISTS ref.feature_level (
  code       text PRIMARY KEY,
  name_zh    text NOT NULL,
  z_offset   smallint NOT NULL DEFAULT 0 CHECK (z_offset BETWEEN -9 AND 9),
  sort_order smallint NOT NULL DEFAULT 0
);
COMMENT ON TABLE ref.feature_level IS '層級（地面、高架、地下）與繪製順序的加減值；attrs.level 的值（0038）';
INSERT INTO ref.feature_level (code, name_zh, z_offset, sort_order) VALUES
  ('ground', '地面', 0, 1), ('elevated', '高架', 5, 2), ('underground', '地下', -5, 3)
ON CONFLICT (code) DO NOTHING;
REVOKE ALL ON ref.feature_level FROM PUBLIC;
-- 改了會影響圖磚（繪製順序）：照 0018 加清快取的觸發器
DROP TRIGGER IF EXISTS t99_tiles_notify ON ref.feature_level;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON ref.feature_level
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();

-- 本體從 0032 原樣複製，只改 z_order（欄位與型別不變）
CREATE OR REPLACE VIEW core.v_line_area AS
SELECT vf.id, g.id AS geom_id, vf.name, vf.primary_type AS type_code, fg.role, split_part(vf.primary_type, '.', 1) AS main_code,
       COALESCE(fg.min_zoom, d.min_zoom) AS min_zoom, COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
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
-- 4. 分類對照
-- ============================================================
INSERT INTO core.classification_scheme (code, name, version, url, note) VALUES
  ('TC_ROAD_CLASS', '臺中市道路圖：道路類別（本系統依路名與道路型態判斷）', '114', 'https://data.gov.tw/dataset/177459',
   '資料來源紀錄 T01；判斷規則見 tools/data/import_transport_water.py 的 road_class()'),
  ('NLSC_TRN', '國土測繪中心交通路網：系統', '1150409', 'https://data.gov.tw/dataset/73220', '資料來源紀錄 T02、T03'),
  ('WRA_RIVER', '水利署河川圖資', '2026-10-16', 'https://data.gov.tw/dataset/25781', '資料來源紀錄 H01、H02')
ON CONFLICT (code) DO NOTHING;

INSERT INTO core.feature_type_mapping (scheme_code, external_code, feature_type_code, external_label, match_kind) VALUES
  ('TC_ROAD_CLASS', 'national',   'TRN.9420100',  '國道（路名含國1、高速公路）', 'exact'),
  ('TC_ROAD_CLASS', 'provincial', 'TRN.9420200',  '省道（路名含台74、快速公路）', 'exact'),
  ('TC_ROAD_CLASS', 'urban',      'TRN.9420600',  '市區道路（其他）', 'broader'),
  ('NLSC_TRN', 'tra', 'TRN.9410100', '臺鐵', 'exact'),
  ('NLSC_TRN', 'hsr', 'TRN.9410200', '高鐵', 'exact'),
  ('NLSC_TRN', 'mrt', 'TRN.9430100', '捷運', 'exact'),
  ('WRA_RIVER', 'river', 'WTR.9510100', '河川（河道面與中心線）', 'exact'),
  ('OSM', 'waterway=river',  'WTR.9510100', NULL, 'exact'),
  ('OSM', 'waterway=stream', 'WTR.9510100', NULL, 'narrower'),
  ('OSM', 'waterway=canal',  'WTR.9590000', NULL, 'related'),
  ('OSM', 'waterway=drain',  'WTR.9590000', NULL, 'related'),
  ('OSM', 'waterway=ditch',  'WTR.9590000', NULL, 'related'),
  ('OSM', 'water=lake',       'WTR.9520100', NULL, 'exact'),
  ('OSM', 'water=pond',       'WTR.9520200', NULL, 'exact'),
  ('OSM', 'water=reservoir',  'WTR.9520600', NULL, 'exact'),
  ('OSM', 'landuse=reservoir', 'WTR.9520600', NULL, 'exact'),
  ('OSM', 'water=basin',      'WTR.9520700', NULL, 'related'),
  ('OSM', 'landuse=basin',    'WTR.9520700', NULL, 'related'),
  ('OSM', 'water=wastewater', 'WTR.9520700', NULL, 'related'),
  ('OSM', 'natural=water',    'WTR.9520000', NULL, 'broader')
ON CONFLICT DO NOTHING;

-- 驗收：每個代碼只對到一個分類，分類都存在
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(scheme_code || ':' || external_code, '、') INTO bad FROM (
    SELECT m.scheme_code, m.external_code FROM core.feature_type_mapping m
    WHERE m.scheme_code IN ('TC_ROAD_CLASS', 'NLSC_TRN', 'WRA_RIVER')
       OR (m.scheme_code = 'OSM' AND (m.external_code LIKE 'waterway=%' OR m.external_code LIKE 'water=%'
                                      OR m.external_code IN ('landuse=reservoir', 'landuse=basin', 'natural=water')))
    GROUP BY 1, 2 HAVING count(*) > 1 OR bool_or(NOT EXISTS (SELECT 1 FROM core.feature_type t WHERE t.code = m.feature_type_code))) x;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0038：分類對照有重複或分類不存在：%', bad;
  END IF;
END $$;
