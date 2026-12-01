-- 0128 地圖上的資料來源標示（決策紀錄第 47 條決定二第 2 點；使用者 2026-11-30 選「依資料自動判斷」）
--
-- 1. core.data_source 補上顯名聲明要的欄位：提供機關、年份、授權種類、地圖上顯示的短文字（中英）。
--    政府資料開放授權條款第 3 條第 (二) 項：利用時要依附件的顯名聲明標示「提供機關／年份／資料名稱與版本」與條款網址，
--    沒標示視為自始未取得授權。ODbL（OSM）：地圖上不必操作就看得到「© OpenStreetMap」並連到授權頁。
-- 2. api.map_attribution()：每個圖磚來源（pub.tile_* 的名稱；後台新增的圖層是 extra:<圖層代碼>）目前用到哪些資料來源。
--    依圖徵的幾何來源（core.geom.source_code）與外部識別碼的來源（core.external_id.source_code）算，不依圖層寫死：
--    之後地標改成自建或由使用者建立（使用者 2026-11-30），OSM 的資料都換掉後地圖上就不再標 OSM；
--    改過形狀的 OSM 圖徵仍帶外部識別碼，照樣標（衍生自 OSM）。自己畫的（來源空白、沒有外部識別碼）不列來源。
--    圖徵屬於哪個圖磚來源：主要分類（第一段）× 幾何角色（同 pub.tile_layer_zoom 的對照）；後台新增的圖層依 core.map_layer_main。
--    只看可見的圖徵（core.v_visible_scoped：狀態可見、機敏過濾照 fgis.sens_scope）。分類設成不在地圖上顯示的、比例尺範圍外的也算進來：
--    多列一個來源無妨，少列才是問題（政府資料沒標示視為自始未取得授權）。
--    不讀 pub 的 view：2026-11-30 NAS 試跑第一版讀 pub view，要 21 秒（shared hit 1,400 萬：view 要算名稱、級數、機敏外殼），
--    改成直接讀 core 的幾何、外部識別碼。後端快取（backend/src/attribution）。
-- 3. D02、D05 補授權條款名稱（2026-11-30 查 data.gov.tw/dataset/7441、7438：提供機關內政部國土測繪中心，政府資料開放授權條款－第1版）。
--
-- 冒煙測試第 333 項；改壞開關 attribution_no_external、attribution_no_geom。

SET LOCAL fgis.source = 'seed:0128';
SET LOCAL fgis.reason = '0128 地圖上的資料來源標示';

ALTER TABLE core.data_source
  ADD COLUMN IF NOT EXISTS provider     text,
  ADD COLUMN IF NOT EXISTS provider_en  text,
  ADD COLUMN IF NOT EXISTS title_en     text,
  ADD COLUMN IF NOT EXISTS pub_year     smallint CHECK (pub_year BETWEEN 1900 AND 2200),
  ADD COLUMN IF NOT EXISTS license_kind text CHECK (license_kind IN ('OGDL-Taiwan-1.0', 'ODbL-1.0')),
  ADD COLUMN IF NOT EXISTS map_label    text,
  ADD COLUMN IF NOT EXISTS map_label_en text;
COMMENT ON COLUMN core.data_source.provider IS '提供機關（政府資料開放授權條款的顯名聲明第 1 項；OSM 是貢獻者）';
COMMENT ON COLUMN core.data_source.pub_year IS '顯名聲明的年份（西元；版本號的年份）';
COMMENT ON COLUMN core.data_source.license_kind IS '授權種類（SPDX 識別碼）：OGDL-Taiwan-1.0 要附顯名聲明；ODbL-1.0 標 © OpenStreetMap 並連到授權頁';
COMMENT ON COLUMN core.data_source.map_label IS '地圖右下角顯示的短文字（完整的顯名聲明在「關於／資料來源」頁）';

UPDATE core.data_source d SET provider = v.provider, provider_en = v.provider_en, title_en = v.title_en, pub_year = v.pub_year,
       license_kind = v.license_kind
FROM (VALUES
  ('D01', '臺中市政府數位發展局', 'Digital Development Bureau, Taichung City Government', 'Taichung City Building GIS Data', 2025, 'OGDL-Taiwan-1.0'),
  ('D02', '內政部國土測繪中心', 'National Land Surveying and Mapping Center, Ministry of the Interior', 'Township/District Boundaries (TWD97 longitude/latitude)', 2023, 'OGDL-Taiwan-1.0'),
  ('D05', '內政部國土測繪中心', 'National Land Surveying and Mapping Center, Ministry of the Interior', 'Village Boundaries (TWD97, 121° zone)', 2026, 'OGDL-Taiwan-1.0'),
  ('T01', '臺中市政府數位發展局', 'Digital Development Bureau, Taichung City Government', 'Taichung City Road Maps (2025 edition)', 2025, 'OGDL-Taiwan-1.0'),
  ('T02', '內政部國土測繪中心', 'National Land Surveying and Mapping Center, Ministry of the Interior', 'Railways (Transportation Network Digital Map)', 2026, 'OGDL-Taiwan-1.0'),
  ('T03', '內政部國土測繪中心', 'National Land Surveying and Mapping Center, Ministry of the Interior', 'MRT (Transportation Network Digital Map)', 2026, 'OGDL-Taiwan-1.0'),
  ('H01', '經濟部水利署', 'Water Resources Agency, Ministry of Economic Affairs', 'River Channels (polygons)', 2026, 'OGDL-Taiwan-1.0'),
  ('H02', '經濟部水利署', 'Water Resources Agency, Ministry of Economic Affairs', 'River Tributaries (lines)', 2026, 'OGDL-Taiwan-1.0'),
  ('D03', 'OpenStreetMap 貢獻者', 'OpenStreetMap contributors', 'OpenStreetMap landmark candidates', 2026, 'ODbL-1.0'),
  ('D04', 'OpenStreetMap 貢獻者', 'OpenStreetMap contributors', 'OpenStreetMap site areas', 2026, 'ODbL-1.0'),
  ('H03', 'OpenStreetMap 貢獻者', 'OpenStreetMap contributors', 'OpenStreetMap water areas and waterways', 2026, 'ODbL-1.0')
) AS v(code, provider, provider_en, title_en, pub_year, license_kind)
WHERE d.code = v.code;

-- 地圖上的短文字：政府資料寫機關名稱，OSM 照它的標示指引寫「© OpenStreetMap」（中英相同）
UPDATE core.data_source SET map_label = provider, map_label_en = provider_en WHERE license_kind = 'OGDL-Taiwan-1.0';
UPDATE core.data_source SET map_label = '© OpenStreetMap', map_label_en = '© OpenStreetMap' WHERE license_kind = 'ODbL-1.0';

UPDATE core.data_source SET license = '政府資料開放授權條款－第1版',
       note = concat_ws('；', note, '授權依 data.gov.tw/dataset/7441（2026-11-30 查；詮釋資料只寫自由下載）')
WHERE code = 'D02' AND license NOT LIKE '政府資料開放授權條款%';
UPDATE core.data_source SET license = '政府資料開放授權條款－第1版',
       note = concat_ws('；', note, '授權依 data.gov.tw/dataset/7438 村里界圖(TWD97經緯度)，同一份資料的另一個坐標版本（2026-11-30 查）')
WHERE code = 'D05' AND license NOT LIKE '政府資料開放授權條款%';

-- 用到的來源都要有提供機關、年份與地圖文字（之後新增資料來源時 migration 要一起填；冒煙測試第 333 項也查）
DO $chk$
DECLARE missing text;
BEGIN
  SELECT string_agg(code, '、' ORDER BY code) INTO missing FROM core.data_source
  WHERE provider IS NULL OR pub_year IS NULL OR license_kind IS NULL OR map_label IS NULL OR map_label_en IS NULL;
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION '0128：資料來源 % 沒有填提供機關、年份、授權種類或地圖文字', missing;
  END IF;
END $chk$;

CREATE OR REPLACE FUNCTION api.map_attribution() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp SET jit = off AS $$
  WITH g AS (   -- 可見的圖徵：主要分類、幾何角色、來源（幾何本身的來源，或圖徵的外部識別碼的來源）
    SELECT v.primary_type, fg.role, gm.source_code
    FROM core.v_visible_scoped v
    JOIN core.feature_geom fg ON fg.feature_id = v.id
    JOIN core.geom gm ON gm.id = fg.geom_id
    WHERE gm.source_code IS NOT NULL                                          -- 改壞開關 attribution_no_geom
    UNION
    SELECT v.primary_type, fg.role, e.source_code
    FROM core.v_visible_scoped v
    JOIN core.external_id e ON e.feature_id = v.id                            -- 改壞開關 attribution_no_external
    JOIN core.feature_geom fg ON fg.feature_id = v.id
  ), m(main, role, layer) AS (VALUES   -- 內建圖層（pub.tile_layer_zoom 的對照；重要建物的代表點在地標點圖層，0056）
    ('LMK', 'anchor', 'tile_landmark_point'), ('LMK', 'entrance', 'tile_landmark_point'),
    ('LMK', 'footprint', 'tile_landmark_area'), ('LMK', 'site', 'tile_landmark_area'),
    ('STR', 'footprint', 'tile_building'), ('STR', 'anchor', 'tile_landmark_point'),
    ('TRN', 'centerline', 'tile_transport_line'), ('TRN', 'centerline', 'tile_transport_single'), ('TRN', 'surface', 'tile_transport_area'),
    ('WTR', 'centerline', 'tile_water_line'), ('WTR', 'centerline', 'tile_water_single'), ('WTR', 'surface', 'tile_water_area')
  ), s AS (
    SELECT m.layer, g.source_code FROM g JOIN m ON m.main = split_part(g.primary_type, '.', 1) AND m.role = g.role
    UNION
    SELECT 'extra:' || mm.layer_code, g.source_code
    FROM g
    JOIN core.map_layer_main mm ON g.primary_type = mm.main_code OR g.primary_type LIKE mm.main_code || '.%'
    JOIN core.map_layer ml ON ml.code = mm.layer_code AND ml.active
  )
  SELECT jsonb_build_object(
    'sources', (SELECT COALESCE(jsonb_agg(jsonb_build_object(
                  'code', d.code, 'title', d.title, 'titleEn', d.title_en, 'version', d.version, 'url', d.url,
                  'provider', d.provider, 'providerEn', d.provider_en, 'year', d.pub_year, 'license', d.license_kind,
                  'label', d.map_label, 'labelEn', d.map_label_en) ORDER BY d.code), '[]'::jsonb)
                FROM core.data_source d WHERE d.code IN (SELECT s.source_code FROM s)),
    'layers', (SELECT COALESCE(jsonb_object_agg(x.layer, x.codes), '{}'::jsonb)
               FROM (SELECT s.layer, jsonb_agg(s.source_code ORDER BY s.source_code) AS codes FROM s GROUP BY s.layer) x))
$$;
COMMENT ON FUNCTION api.map_attribution() IS
  '地圖上的資料來源標示（0128）：用到的資料來源與每個圖磚來源（tile_*、extra:<圖層>）用到哪些；依幾何與外部識別碼的來源算';
REVOKE ALL ON FUNCTION api.map_attribution() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.map_attribution() TO fgis_app;

DO $v$
DECLARE r jsonb := api.map_attribution();
BEGIN
  RAISE NOTICE '0128：用到的資料來源 % 個，圖磚來源 % 個', jsonb_array_length(r -> 'sources'), (SELECT count(*) FROM jsonb_object_keys(r -> 'layers'));
END $v$;
