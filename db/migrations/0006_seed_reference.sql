-- 0006 試作用參考資料：資料來源、外部分類體系、分類樹、外部代碼對照、樣式、顯示設定
-- 依據：決策紀錄第 2、3、7、8、10 條；資料來源紀錄 D01～D04；試作分析紀錄 A03 的配對規則。
-- 全部 ON CONFLICT DO NOTHING：重跑不覆寫後台已修改的設定。
SET LOCAL fgis.source = 'seed:0006';
SET LOCAL fgis.reason = 'migration 0006 參考資料';

-- ============================================================
-- 資料來源（與 docs/designs/資料來源紀錄.md 同步）
-- ============================================================
INSERT INTO core.data_source (code, title, version, url, license, acquired_at, sha256, note) VALUES
  ('D01', '臺中市建物GIS圖資', '114 年期末版', 'https://data.gov.tw/dataset/158889',
   '政府資料開放授權條款－第1版', '2026-10-08 09:01:15+08',
   '950e5d06e6cd6296fd1d7d22b0cc3b13f5dbd12a203004775d049c462f4f508e', 'sha256 為 114期末建物SHP.7z'),
  ('D02', '鄉鎮市區界線(TWD97經緯度)', 'TOWN_MOI_1120317', 'https://maps.nlsc.gov.tw/pro/download.jsp',
   '自由下載、免費（詮釋資料 TW-07-301000100G-614001）', '2026-10-08 09:03:57+08',
   'e028e5a750eee48cf7913330655e5e5c5bb1f176868fbd0afdfc661fca60557c', NULL),
  ('D03', 'OpenStreetMap 地標候選（原臺中市 8 區外接矩形）', '2026-10-08T01:21:34Z～01:33:49Z',
   'https://overpass-api.de/', 'ODbL 1.0（© OpenStreetMap contributors）', '2026-10-08 09:35:21+08',
   '4e4b5390de03c101c696001667ffa87f9ade7593c67ec1d231f4e38c563da376', 'sha256 為 osm_poi.json'),
  ('D04', 'OpenStreetMap 區塊範圍', '2026-10-08T01:48:04Z～03:06:29Z',
   'https://overpass-api.de/', 'ODbL 1.0（© OpenStreetMap contributors）', '2026-10-08 11:06:00+08',
   '8e568fc993bd9d9ed81641a8ba55f2dc8881f99e078e828b32fd19e7cb16a9e8', 'sha256 為 osm_sites.json；relation 成員另見 relations_geom.json'),
  ('D05', '村里界圖TWD97(121分帶)', 'VILLAGE_NLSC_121_1150817', 'https://maps.nlsc.gov.tw/pro/download.jsp',
   '自由下載、免費（詮釋資料 TW-07-301000100G-613995）', '2026-10-08 13:08:31+08',
   '39a62d1208a8b37705d62ca5466d802bd7ded05780b9cd9ef6c3cffa35b85892', 'sha256 為 村(里)界(TWD97_121分帶).zip；坐標為 TWD97[2020] TM2，視同 EPSG:3826')
ON CONFLICT (code) DO NOTHING;

-- ============================================================
-- 外部分類體系
-- ============================================================
INSERT INTO core.classification_scheme (code, name, version, url, note) VALUES
  ('OSM',                'OpenStreetMap 標籤（鍵=值）', '2026-10-08 快照', 'https://wiki.openstreetmap.org/wiki/Map_features', '鍵=* 表示該鍵其餘的值'),
  ('OSM_BRAND_WIKIDATA', 'OpenStreetMap brand:wikidata', '2026-10-08 快照', 'https://www.wikidata.org/', '用於區分量販店與超市（試作分析紀錄 A03）'),
  ('TEMAP_MARK',         '臺灣通用電子地圖地標分類代碼', '114.01.08', 'https://data.gov.tw/dataset/173812', '圖層內容說明附表 2'),
  ('TOPO7',              '地形資料分類編碼（7 碼）', '103 年', NULL, '原件編碼表尚未取得（參考資料_圖徵標準.md）')
ON CONFLICT (code) DO NOTHING;

-- ============================================================
-- 分類樹（決策紀錄第 3 條）：頂層依地形資料分類十大類；試作只展開建物與地標
-- ============================================================
INSERT INTO core.feature_type (code, parent_code, name_zh, name_en, default_link, is_anchor, allowed_geom, sort_order) VALUES
  ('CTL', NULL, '測量控制點',         'Survey control',       'none', false, '{}', 10),
  ('BND', NULL, '界線',               'Boundary',             'none', false, '{}', 20),
  ('STR', NULL, '人工構造物',         'Structure',            'none', false, '{}', 30),
  ('TRN', NULL, '交通系統',           'Transportation',       'none', false, '{}', 40),
  ('WTR', NULL, '水系',               'Hydrography',          'none', false, '{}', 50),
  ('UTL', NULL, '公共設施管線',       'Utility',              'none', false, '{}', 60),
  ('VEG', NULL, '植被覆蓋及農漁畜牧', 'Vegetation',           'none', false, '{}', 70),
  ('LND', NULL, '地貌',               'Landform',             'none', false, '{}', 80),
  ('LMK', NULL, '地標',               'Landmark',             'located_in', false, '{anchor,footprint,site,entrance}', 90),
  ('ANN', NULL, '圖幅整飾及註記',     'Annotation',           'none', false, '{}', 100),

  ('STR.BLD', 'STR', '建物', 'Building', 'none', false, '{footprint}', 10),

  ('LMK.GOV',  'LMK', '政府機關及單位',     'Government',            'footprint',  false, '{}', 10),
  ('LMK.EDU',  'LMK', '文教機關及場所',     'Education & culture',   'site',       false, '{}', 20),
  ('LMK.MED',  'LMK', '醫療社福及殯葬設施', 'Health & welfare',      'located_in', false, '{}', 30),
  ('LMK.PUB',  'LMK', '公共及紀念場所',     'Public & memorial',     'footprint',  false, '{}', 40),
  ('LMK.LIFE', 'LMK', '生活機能設施及機構', 'Daily life',            'located_in', false, '{}', 50),
  ('LMK.TRN',  'LMK', '交通運輸設施',       'Transport facility',    'footprint',  false, '{}', 60),
  ('LMK.OTH',  'LMK', '其他地標',           'Other',                 'located_in', false, '{}', 70),
  ('LMK.BLDG', 'LMK', '地標性建物',         'Landmark building',     'none',       false, '{footprint}', 80),

  ('LMK.GOV.OFFICE', 'LMK.GOV', '政府機關', 'Government office', 'footprint', false, '{}', 10),
  ('LMK.GOV.POLICE', 'LMK.GOV', '警察機關', 'Police',            'footprint', false, '{}', 20),
  ('LMK.GOV.FIRE',   'LMK.GOV', '消防機關', 'Fire station',      'footprint', false, '{}', 30),

  ('LMK.EDU.UNIV',   'LMK.EDU', '大專院校',       'University',   'site',       false, '{}', 10),
  ('LMK.EDU.SCHOOL', 'LMK.EDU', '中小學',         'School',       'site',       false, '{}', 20),
  ('LMK.EDU.KINDER', 'LMK.EDU', '幼兒園',         'Kindergarten', 'site',       false, '{}', 30),
  ('LMK.EDU.LIB',    'LMK.EDU', '圖書館',         'Library',      'footprint',  false, '{}', 40),
  ('LMK.EDU.MUSEUM', 'LMK.EDU', '博物館、美術館', 'Museum',       'footprint',  false, '{}', 50),
  ('LMK.EDU.CRAM',   'LMK.EDU', '補習班、才藝班', 'Cram school',  'located_in', false, '{}', 60),

  ('LMK.MED.HOSP',    'LMK.MED', '醫院',     'Hospital',       'site',       false, '{}', 10),
  ('LMK.MED.CLINIC',  'LMK.MED', '診所',     'Clinic',         'located_in', false, '{}', 20),
  ('LMK.MED.PHARM',   'LMK.MED', '藥局',     'Pharmacy',       'located_in', false, '{}', 30),
  ('LMK.MED.SOCIAL',  'LMK.MED', '社福機構', 'Social facility','located_in', false, '{}', 40),
  ('LMK.MED.FUNERAL', 'LMK.MED', '殯葬設施', 'Funeral',        'footprint',  false, '{}', 50),

  ('LMK.PUB.PARK',       'LMK.PUB', '公園、綠地',     'Park',           'site',       false, '{}', 10),
  ('LMK.PUB.SPORT',      'LMK.PUB', '體育場館',       'Sports',         'site',       false, '{}', 20),
  ('LMK.PUB.WORSHIP',    'LMK.PUB', '宗教場所',       'Place of worship','footprint', false, '{}', 30),
  ('LMK.PUB.HERITAGE',   'LMK.PUB', '古蹟、紀念場所', 'Heritage',       'footprint',  false, '{}', 40),
  ('LMK.PUB.THEATRE',    'LMK.PUB', '劇院、藝文場館', 'Arts venue',     'footprint',  false, '{}', 50),
  ('LMK.PUB.COMMUNITY',  'LMK.PUB', '活動中心',       'Community centre','footprint', false, '{}', 60),
  ('LMK.PUB.ATTRACTION', 'LMK.PUB', '觀光景點',       'Attraction',     'located_in', false, '{}', 70),

  ('LMK.LIFE.MARKET',    'LMK.LIFE', '市場',             'Market',            'footprint',  false, '{}', 10),
  ('LMK.LIFE.HYPER',     'LMK.LIFE', '量販店',           'Hypermarket',       'footprint',  true,  '{}', 20),
  ('LMK.LIFE.DEPT',      'LMK.LIFE', '百貨公司',         'Department store',  'footprint',  true,  '{}', 30),
  ('LMK.LIFE.MALL',      'LMK.LIFE', '購物中心',         'Shopping mall',     'footprint',  true,  '{}', 40),
  ('LMK.LIFE.WHOLESALE', 'LMK.LIFE', '量販批發',         'Wholesale club',    'footprint',  true,  '{}', 50),
  ('LMK.LIFE.SUPER',     'LMK.LIFE', '超市',             'Supermarket',       'located_in', false, '{}', 60),
  ('LMK.LIFE.CONV',      'LMK.LIFE', '便利商店',         'Convenience store', 'located_in', false, '{}', 70),
  ('LMK.LIFE.FOOD',      'LMK.LIFE', '餐飲',             'Food & drink',      'located_in', false, '{}', 80),
  ('LMK.LIFE.SHOP',      'LMK.LIFE', '一般零售',         'Retail',            'located_in', false, '{}', 90),
  ('LMK.LIFE.SERVICE',   'LMK.LIFE', '生活服務',         'Personal service',  'located_in', false, '{}', 100),
  ('LMK.LIFE.FIN',       'LMK.LIFE', '金融機構',         'Bank',              'located_in', false, '{}', 110),
  ('LMK.LIFE.POST',      'LMK.LIFE', '郵局',             'Post office',       'footprint',  false, '{}', 120),
  ('LMK.LIFE.HOTEL',     'LMK.LIFE', '旅館',             'Hotel',             'footprint',  false, '{}', 130),
  ('LMK.LIFE.OFFICE',    'LMK.LIFE', '公司、事務所',     'Office',            'located_in', false, '{}', 140),

  ('LMK.TRN.STATION', 'LMK.TRN', '鐵路、捷運車站', 'Rail station',   'footprint',  false, '{}', 10),
  ('LMK.TRN.BUS',     'LMK.TRN', '客運站',         'Bus station',    'footprint',  false, '{}', 20),
  ('LMK.TRN.PARKING', 'LMK.TRN', '停車場',         'Parking',        'site',       false, '{}', 30),
  ('LMK.TRN.FUEL',    'LMK.TRN', '加油站',         'Fuel station',   'located_in', false, '{}', 40)
ON CONFLICT (code) DO NOTHING;

-- ============================================================
-- 外部代碼對照
-- ============================================================

-- 臺灣通用電子地圖地標分類（附表 2，試作用到的部分）
INSERT INTO core.feature_type_mapping (scheme_code, external_code, feature_type_code, external_label, match_kind) VALUES
  ('TEMAP_MARK', '9910200', 'LMK.GOV.OFFICE',   '中央政府機關', 'narrower'),
  ('TEMAP_MARK', '9910300', 'LMK.GOV.OFFICE',   '中央政府所屬機關', 'narrower'),
  ('TEMAP_MARK', '9910503', 'LMK.GOV.OFFICE',   '直轄市政府', 'narrower'),
  ('TEMAP_MARK', '9910506', 'LMK.GOV.OFFICE',   '區公所', 'narrower'),
  ('TEMAP_MARK', '9910601', 'LMK.GOV.OFFICE',   '戶政事務所', 'narrower'),
  ('TEMAP_MARK', '9910602', 'LMK.GOV.OFFICE',   '地政事務所', 'narrower'),
  ('TEMAP_MARK', '9910603', 'LMK.GOV.POLICE',   '警察局隊、分駐所、派出所', 'exact'),
  ('TEMAP_MARK', '9910604', 'LMK.GOV.FIRE',     '消防局隊', 'exact'),
  ('TEMAP_MARK', '9920101', 'LMK.EDU.UNIV',     '大專院校', 'exact'),
  ('TEMAP_MARK', '9920102', 'LMK.EDU.SCHOOL',   '中學', 'narrower'),
  ('TEMAP_MARK', '9920103', 'LMK.EDU.SCHOOL',   '小學', 'narrower'),
  ('TEMAP_MARK', '9920105', 'LMK.EDU.KINDER',   '幼兒園', 'exact'),
  ('TEMAP_MARK', '9920201', 'LMK.EDU.LIB',      '圖書館', 'exact'),
  ('TEMAP_MARK', '9920202', 'LMK.EDU.MUSEUM',   '博物館', 'narrower'),
  ('TEMAP_MARK', '9920206', 'LMK.EDU.MUSEUM',   '美術館', 'narrower'),
  ('TEMAP_MARK', '9930101', 'LMK.MED.HOSP',     '醫學中心、醫院', 'exact'),
  ('TEMAP_MARK', '9930102', 'LMK.MED.CLINIC',   '衛生所', 'related'),
  ('TEMAP_MARK', '9930201', 'LMK.MED.FUNERAL',  '殯儀館', 'narrower'),
  ('TEMAP_MARK', '9930202', 'LMK.MED.FUNERAL',  '火化場', 'narrower'),
  ('TEMAP_MARK', '9930203', 'LMK.MED.FUNERAL',  '靈骨塔及納骨塔', 'narrower'),
  ('TEMAP_MARK', '9940101', 'LMK.PUB.THEATRE',  '劇院', 'narrower'),
  ('TEMAP_MARK', '9940102', 'LMK.PUB.THEATRE',  '音樂廳', 'narrower'),
  ('TEMAP_MARK', '9940103', 'LMK.PUB.COMMUNITY','活動中心', 'exact'),
  ('TEMAP_MARK', '9940105', 'LMK.PUB.PARK',     '公園', 'exact'),
  ('TEMAP_MARK', '9940113', 'LMK.PUB.ATTRACTION','觀光景點', 'exact'),
  ('TEMAP_MARK', '9940201', 'LMK.PUB.SPORT',    '體育館', 'narrower'),
  ('TEMAP_MARK', '9940202', 'LMK.PUB.SPORT',    '體育場', 'narrower'),
  ('TEMAP_MARK', '9940301', 'LMK.PUB.HERITAGE', '古蹟', 'narrower'),
  ('TEMAP_MARK', '9940302', 'LMK.PUB.HERITAGE', '紀念性場所', 'narrower'),
  ('TEMAP_MARK', '9950101', 'LMK.LIFE.MARKET',  '公有市場', 'narrower'),
  ('TEMAP_MARK', '9950103', 'LMK.LIFE.HYPER',   '大賣場、大型超級市場、大型零售量販店', 'exact'),
  ('TEMAP_MARK', '9950104', 'LMK.LIFE.CONV',    '連鎖便利商店', 'exact'),
  ('TEMAP_MARK', '9950105', 'LMK.LIFE.DEPT',    '百貨公司', 'exact'),
  ('TEMAP_MARK', '9950201', 'LMK.LIFE.POST',    '郵局', 'exact'),
  ('TEMAP_MARK', '9950300', 'LMK.LIFE.FIN',     '金融機構', 'exact'),
  ('TEMAP_MARK', '9950400', 'LMK.LIFE.HOTEL',   '旅館', 'exact'),
  ('TEMAP_MARK', '9960101', 'LMK.TRN.STATION',  '臺鐵車站', 'narrower'),
  ('TEMAP_MARK', '9960103', 'LMK.TRN.STATION',  '捷運車站', 'narrower'),
  ('TEMAP_MARK', '9960104', 'LMK.TRN.STATION',  '高鐵車站', 'narrower'),
  ('TEMAP_MARK', '9960102', 'LMK.TRN.BUS',      '汽車客運車站', 'exact'),
  ('TEMAP_MARK', '9960203', 'LMK.TRN.FUEL',     '加油站', 'exact'),
  ('TEMAP_MARK', '9960204', 'LMK.TRN.PARKING',  '停車場', 'exact')
ON CONFLICT DO NOTHING;

-- OpenStreetMap 標籤（與 tools/data/match_poi_building.py 的規則一致；「鍵=*」為該鍵其餘值的退路）
INSERT INTO core.feature_type_mapping (scheme_code, external_code, feature_type_code, match_kind) VALUES
  ('OSM', 'office=government',          'LMK.GOV.OFFICE',    'exact'),
  ('OSM', 'amenity=townhall',           'LMK.GOV.OFFICE',    'narrower'),
  ('OSM', 'amenity=courthouse',         'LMK.GOV.OFFICE',    'narrower'),
  ('OSM', 'amenity=prison',             'LMK.GOV.OFFICE',    'related'),
  ('OSM', 'amenity=police',             'LMK.GOV.POLICE',    'exact'),
  ('OSM', 'amenity=fire_station',       'LMK.GOV.FIRE',      'exact'),
  ('OSM', 'amenity=university',         'LMK.EDU.UNIV',      'exact'),
  ('OSM', 'amenity=college',            'LMK.EDU.UNIV',      'narrower'),
  ('OSM', 'amenity=school',             'LMK.EDU.SCHOOL',    'exact'),
  ('OSM', 'amenity=kindergarten',       'LMK.EDU.KINDER',    'exact'),
  ('OSM', 'amenity=library',            'LMK.EDU.LIB',       'exact'),
  ('OSM', 'tourism=museum',             'LMK.EDU.MUSEUM',    'exact'),
  ('OSM', 'tourism=gallery',            'LMK.EDU.MUSEUM',    'related'),
  ('OSM', 'amenity=prep_school',        'LMK.EDU.CRAM',      'exact'),
  ('OSM', 'amenity=language_school',    'LMK.EDU.CRAM',      'narrower'),
  ('OSM', 'amenity=music_school',       'LMK.EDU.CRAM',      'narrower'),
  ('OSM', 'amenity=hospital',           'LMK.MED.HOSP',      'exact'),
  ('OSM', 'amenity=doctors',            'LMK.MED.CLINIC',    'narrower'),
  ('OSM', 'amenity=clinic',             'LMK.MED.CLINIC',    'exact'),
  ('OSM', 'amenity=dentist',            'LMK.MED.CLINIC',    'narrower'),
  ('OSM', 'healthcare=*',               'LMK.MED.CLINIC',    'related'),
  ('OSM', 'amenity=pharmacy',           'LMK.MED.PHARM',     'exact'),
  ('OSM', 'shop=chemist',               'LMK.MED.PHARM',     'related'),
  ('OSM', 'amenity=social_facility',    'LMK.MED.SOCIAL',    'exact'),
  ('OSM', 'amenity=nursing_home',       'LMK.MED.SOCIAL',    'narrower'),
  ('OSM', 'amenity=childcare',          'LMK.MED.SOCIAL',    'narrower'),
  ('OSM', 'amenity=crematorium',        'LMK.MED.FUNERAL',   'narrower'),
  ('OSM', 'amenity=funeral_hall',       'LMK.MED.FUNERAL',   'narrower'),
  ('OSM', 'amenity=grave_yard',         'LMK.MED.FUNERAL',   'narrower'),
  ('OSM', 'leisure=park',               'LMK.PUB.PARK',      'exact'),
  ('OSM', 'leisure=nature_reserve',     'LMK.PUB.PARK',      'related'),
  ('OSM', 'leisure=dog_park',           'LMK.PUB.PARK',      'narrower'),
  ('OSM', 'leisure=stadium',            'LMK.PUB.SPORT',     'narrower'),
  ('OSM', 'leisure=sports_centre',      'LMK.PUB.SPORT',     'narrower'),
  ('OSM', 'leisure=sports_hall',        'LMK.PUB.SPORT',     'narrower'),
  ('OSM', 'leisure=golf_course',        'LMK.PUB.SPORT',     'narrower'),
  ('OSM', 'leisure=ice_rink',           'LMK.PUB.SPORT',     'narrower'),
  ('OSM', 'leisure=*',                  'LMK.PUB.SPORT',     'related'),
  ('OSM', 'amenity=place_of_worship',   'LMK.PUB.WORSHIP',   'exact'),
  ('OSM', 'historic=*',                 'LMK.PUB.HERITAGE',  'related'),
  ('OSM', 'amenity=theatre',            'LMK.PUB.THEATRE',   'narrower'),
  ('OSM', 'amenity=cinema',             'LMK.PUB.THEATRE',   'related'),
  ('OSM', 'amenity=arts_centre',        'LMK.PUB.THEATRE',   'narrower'),
  ('OSM', 'amenity=conference_centre',  'LMK.PUB.THEATRE',   'related'),
  ('OSM', 'amenity=community_centre',   'LMK.PUB.COMMUNITY', 'exact'),
  ('OSM', 'tourism=attraction',         'LMK.PUB.ATTRACTION','exact'),
  ('OSM', 'tourism=*',                  'LMK.PUB.ATTRACTION','related'),
  ('OSM', 'amenity=marketplace',        'LMK.LIFE.MARKET',   'exact'),
  ('OSM', 'shop=supermarket',           'LMK.LIFE.SUPER',    'broader'),  -- 依品牌判斷是否為量販（A03）
  ('OSM', 'shop=supermarket',           'LMK.LIFE.HYPER',    'broader'),
  ('OSM', 'shop=department_store',      'LMK.LIFE.DEPT',     'exact'),
  ('OSM', 'shop=mall',                  'LMK.LIFE.MALL',     'exact'),
  ('OSM', 'shop=wholesale',             'LMK.LIFE.WHOLESALE','exact'),
  ('OSM', 'shop=convenience',           'LMK.LIFE.CONV',     'exact'),
  ('OSM', 'amenity=restaurant',         'LMK.LIFE.FOOD',     'narrower'),
  ('OSM', 'amenity=fast_food',          'LMK.LIFE.FOOD',     'narrower'),
  ('OSM', 'amenity=cafe',               'LMK.LIFE.FOOD',     'narrower'),
  ('OSM', 'amenity=food_court',         'LMK.LIFE.FOOD',     'narrower'),
  ('OSM', 'amenity=bar',                'LMK.LIFE.FOOD',     'narrower'),
  ('OSM', 'amenity=ice_cream',          'LMK.LIFE.FOOD',     'narrower'),
  ('OSM', 'shop=*',                     'LMK.LIFE.SHOP',     'related'),
  ('OSM', 'shop=hairdresser',           'LMK.LIFE.SERVICE',  'narrower'),
  ('OSM', 'shop=laundry',               'LMK.LIFE.SERVICE',  'narrower'),
  ('OSM', 'amenity=bank',               'LMK.LIFE.FIN',      'exact'),
  ('OSM', 'amenity=post_office',        'LMK.LIFE.POST',     'exact'),
  ('OSM', 'tourism=hotel',              'LMK.LIFE.HOTEL',    'exact'),
  ('OSM', 'tourism=motel',              'LMK.LIFE.HOTEL',    'narrower'),
  ('OSM', 'tourism=hostel',             'LMK.LIFE.HOTEL',    'narrower'),
  ('OSM', 'tourism=guest_house',        'LMK.LIFE.HOTEL',    'narrower'),
  ('OSM', 'office=*',                   'LMK.LIFE.OFFICE',   'related'),
  ('OSM', 'railway=station',            'LMK.TRN.STATION',   'exact'),
  ('OSM', 'public_transport=station',   'LMK.TRN.STATION',   'related'),
  ('OSM', 'amenity=bus_station',        'LMK.TRN.BUS',       'exact'),
  ('OSM', 'amenity=parking',            'LMK.TRN.PARKING',   'exact'),
  ('OSM', 'amenity=fuel',               'LMK.TRN.FUEL',      'exact'),
  ('OSM', 'amenity=*',                  'LMK.OTH',           'related')
ON CONFLICT DO NOTHING;

-- 品牌代碼（試作分析紀錄 A03：量販店與超市的區分）
INSERT INTO core.feature_type_mapping (scheme_code, external_code, feature_type_code, external_label, match_kind) VALUES
  ('OSM_BRAND_WIKIDATA', 'Q3117359', 'LMK.LIFE.HYPER',     '家樂福集團（2026 年量販更名萬家福）', 'exact'),
  ('OSM_BRAND_WIKIDATA', 'Q4648764', 'LMK.LIFE.HYPER',     '愛買', 'exact'),
  ('OSM_BRAND_WIKIDATA', 'Q715583',  'LMK.LIFE.WHOLESALE', '好市多', 'exact'),
  ('OSM_BRAND_WIKIDATA', 'Q2689639', 'LMK.LIFE.SUPER',     '家樂福超市（2026 年更名樂家康）', 'exact')
ON CONFLICT DO NOTHING;

-- ============================================================
-- 樣式（決策紀錄第 8 條，選項 A；色碼存完整值）
-- ============================================================
INSERT INTO core.map_style (style_key, kind, style) VALUES
  ('bld.default',        'fill',   '{"fill":"#d9d0c9","stroke":"#b5a99f","strokeWidth":0.5}'),
  ('lmk.area.footprint', 'fill',   '{"fill":"#f2c48d","stroke":"#c98a3e","strokeWidth":1}'),
  ('lmk.area.site',      'fill',   '{"fill":"#cfe8c4","stroke":"#7fb069","strokeWidth":1}'),
  ('lmk.point.default',  'symbol', '{"icon":"dot","color":"#5b6b7b","text":{"color":"#1f2933","halo":"#ffffff","size":12}}'),
  ('lmk.point.major',    'symbol', '{"icon":"star","color":"#c0392b","text":{"color":"#1f2933","halo":"#ffffff","size":13}}'),
  ('lmk.point.bldg',     'symbol', '{"icon":"building","color":"#6d4c41","text":{"color":"#1f2933","halo":"#ffffff","size":12}}')
ON CONFLICT (style_key) DO NOTHING;

-- ============================================================
-- 顯示設定（資料表設計第 6 節第 6 題：建物 z15+、區塊 z13+、主力等地標 z14+、一般店家 z17+）
-- 子類沒有設定時沿用上層（core.v_type_display_resolved）
-- ============================================================
INSERT INTO core.feature_type_display
  (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key) VALUES
  ('STR.BLD',            'footprint', 'building',       15, 24, 100, 20, 17, 'name', 'bld.default'),
  ('LMK',                'anchor',    'landmark_point', 17, 24,  50,  0, 17, 'name', 'lmk.point.default'),
  ('LMK',                'footprint', 'landmark_area',  15, 24, 100, 30, 17, 'name', 'lmk.area.footprint'),
  ('LMK',                'site',      'landmark_area',  13, 24, 100, 10, 15, 'name', 'lmk.area.site'),
  ('LMK.GOV',            'anchor',    'landmark_point', 14, 24,  20,  0, 15, 'name', 'lmk.point.major'),
  ('LMK.EDU.UNIV',       'anchor',    'landmark_point', 14, 24,  20,  0, 15, 'name', 'lmk.point.major'),
  ('LMK.EDU.SCHOOL',     'anchor',    'landmark_point', 14, 24,  25,  0, 16, 'name', 'lmk.point.major'),
  ('LMK.MED.HOSP',       'anchor',    'landmark_point', 14, 24,  15,  0, 15, 'name', 'lmk.point.major'),
  ('LMK.PUB.PARK',       'anchor',    'landmark_point', 14, 24,  25,  0, 15, 'name', 'lmk.point.major'),
  ('LMK.LIFE.HYPER',     'anchor',    'landmark_point', 14, 24,  10,  0, 15, 'name', 'lmk.point.major'),
  ('LMK.LIFE.DEPT',      'anchor',    'landmark_point', 14, 24,  10,  0, 15, 'name', 'lmk.point.major'),
  ('LMK.LIFE.MALL',      'anchor',    'landmark_point', 14, 24,  10,  0, 15, 'name', 'lmk.point.major'),
  ('LMK.LIFE.WHOLESALE', 'anchor',    'landmark_point', 14, 24,  10,  0, 15, 'name', 'lmk.point.major'),
  ('LMK.TRN.STATION',    'anchor',    'landmark_point', 14, 24,  10,  0, 15, 'name', 'lmk.point.major'),
  ('LMK.BLDG',           'anchor',    'landmark_point', 14, 24,  20,  0, 15, 'name', 'lmk.point.bldg')
ON CONFLICT (type_code, role) DO NOTHING;
