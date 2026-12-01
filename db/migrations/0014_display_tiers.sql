-- 0014 地標點的分級（出現級／名稱級）改為四層「戊」（試作分析紀錄 A08 第 6 節；使用者 2026-10-08 選定）
--
-- 現行（0006）只有兩層：主要地標 z14（名稱 z15）、其餘 z17。開方根定律檢驗與畫面負載（圖示＋名稱字數）顯示：
-- 市中心每張圖磚 z15 負載 193（最擠）、z16 51（最空），z16→z17 一級跳上去。
-- 戊：四層、名稱比圖示晚一級出現（名稱分散到不同級）；公園、學校的圖示留在 z14（市郊 z14 才不會全空），名稱 z16。
--   模擬（市中心每張圖磚負載）：z14 64、z15 73、z16 87、z17 143。
--
--   層 一 z14／z15：車站、大學、醫院、量販、百貨、商場、批發（0006 已是，不變）
--   層 二 z15／z16：政府機關、地標性建物、博物館、劇場、古蹟、景點、圖書館、運動場館、市場
--         公園、學校 z14／z16
--   層 三 z16／z17：金融機構、郵局、超市、旅館、加油站、宗教場所
--   層 四 z17／z17：其餘（沿用 LMK 的預設列，不變）
--
-- 只改顯示設定（資料），不改 view 與圖磚函式；精選地標（featured_landmark）與主點連結的個別覆寫仍優先。
-- 子類沒有自己的列時沿用最近的上層（core.v_type_display_resolved），所以「LMK.GOV」一列涵蓋全部政府機關子類。
-- 改的是圖磚內容：部署會重建 Martin（清掉記憶體圖磚快取）。

SET LOCAL fgis.source = 'seed:0014';
SET LOCAL fgis.reason = '0014 地標點分級四層（A08 第 6 節，戊）';

INSERT INTO core.feature_type_display
  (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key) VALUES
  -- 層二
  ('LMK.GOV',            'anchor', 'landmark_point', 15, 24, 30, 0, 16, 'name', 'lmk.point.major'),
  ('LMK.BLDG',           'anchor', 'landmark_point', 15, 24, 30, 0, 16, 'name', 'lmk.point.bldg'),
  ('LMK.EDU.MUSEUM',     'anchor', 'landmark_point', 15, 24, 30, 0, 16, 'name', 'lmk.point.major'),
  ('LMK.PUB.THEATRE',    'anchor', 'landmark_point', 15, 24, 30, 0, 16, 'name', 'lmk.point.major'),
  ('LMK.PUB.HERITAGE',   'anchor', 'landmark_point', 15, 24, 30, 0, 16, 'name', 'lmk.point.major'),
  ('LMK.PUB.ATTRACTION', 'anchor', 'landmark_point', 15, 24, 30, 0, 16, 'name', 'lmk.point.major'),
  ('LMK.EDU.LIB',        'anchor', 'landmark_point', 15, 24, 30, 0, 16, 'name', 'lmk.point.major'),
  ('LMK.PUB.SPORT',      'anchor', 'landmark_point', 15, 24, 30, 0, 16, 'name', 'lmk.point.major'),
  ('LMK.LIFE.MARKET',    'anchor', 'landmark_point', 15, 24, 30, 0, 16, 'name', 'lmk.point.major'),
  -- 層二，但圖示留在 z14
  ('LMK.PUB.PARK',       'anchor', 'landmark_point', 14, 24, 25, 0, 16, 'name', 'lmk.point.major'),
  ('LMK.EDU.SCHOOL',     'anchor', 'landmark_point', 14, 24, 25, 0, 16, 'name', 'lmk.point.major'),
  -- 層三
  ('LMK.LIFE.FIN',       'anchor', 'landmark_point', 16, 24, 40, 0, 17, 'name', 'lmk.point.default'),
  ('LMK.LIFE.POST',      'anchor', 'landmark_point', 16, 24, 40, 0, 17, 'name', 'lmk.point.default'),
  ('LMK.LIFE.SUPER',     'anchor', 'landmark_point', 16, 24, 40, 0, 17, 'name', 'lmk.point.default'),
  ('LMK.LIFE.HOTEL',     'anchor', 'landmark_point', 16, 24, 40, 0, 17, 'name', 'lmk.point.default'),
  ('LMK.TRN.FUEL',       'anchor', 'landmark_point', 16, 24, 40, 0, 17, 'name', 'lmk.point.default'),
  ('LMK.PUB.WORSHIP',    'anchor', 'landmark_point', 16, 24, 40, 0, 17, 'name', 'lmk.point.default')
ON CONFLICT (type_code, role) DO UPDATE SET
  min_zoom       = EXCLUDED.min_zoom,
  max_zoom       = EXCLUDED.max_zoom,
  sort_key       = EXCLUDED.sort_key,
  label_min_zoom = EXCLUDED.label_min_zoom,
  label_field    = EXCLUDED.label_field,
  style_key      = EXCLUDED.style_key;

-- 自我檢查：解析後的設定與戊一致（有任何一類不符就中止，不留下半套設定）
DO $$
DECLARE bad text;
BEGIN
  WITH want (type_code, min_zoom, label_min_zoom) AS (VALUES
    ('LMK.TRN.STATION', 14, 15), ('LMK.EDU.UNIV', 14, 15), ('LMK.MED.HOSP', 14, 15), ('LMK.LIFE.HYPER', 14, 15),
    ('LMK.LIFE.DEPT', 14, 15), ('LMK.LIFE.MALL', 14, 15), ('LMK.LIFE.WHOLESALE', 14, 15),
    ('LMK.GOV.OFFICE', 15, 16), ('LMK.GOV.POLICE', 15, 16), ('LMK.BLDG', 15, 16), ('LMK.EDU.MUSEUM', 15, 16),
    ('LMK.PUB.ATTRACTION', 15, 16), ('LMK.LIFE.MARKET', 15, 16),
    ('LMK.PUB.PARK', 14, 16), ('LMK.EDU.SCHOOL', 14, 16),
    ('LMK.LIFE.FIN', 16, 17), ('LMK.LIFE.HOTEL', 16, 17), ('LMK.PUB.WORSHIP', 16, 17),
    ('LMK.LIFE.FOOD', 17, 17), ('LMK.LIFE.CONV', 17, 17), ('LMK.MED.CLINIC', 17, 17), ('LMK.PART', 17, 17))
  SELECT string_agg(format('%s 預期 %s/%s 實際 %s/%s', w.type_code, w.min_zoom, w.label_min_zoom, d.min_zoom, d.label_min_zoom), '；')
  INTO bad
  FROM want w
  LEFT JOIN core.v_type_display_resolved d ON d.type_code = w.type_code AND d.role = 'anchor'
  WHERE d.min_zoom IS DISTINCT FROM w.min_zoom OR d.label_min_zoom IS DISTINCT FROM w.label_min_zoom;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0014 分級設定與預期不符：%', bad;
  END IF;
END $$;
