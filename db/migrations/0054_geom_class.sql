-- 0054 幾何的分類（決策紀錄第 22 條第 3 點、2026-10-27 補充；開發期程 22-1）
--
-- 1. 每個幾何連結有自己的主分類與次要分類（都必須是圖徵已有的分類，以外鍵保證）：
--    core.feature_geom.type_code（NULL＝沿用圖徵的主分類，與 min_zoom 的 NULL 同一個慣例；既有的連結不必回填）、
--    core.feature_geom_class（幾何的次要分類，只存有的）。
--    「有效分類」＝ COALESCE(feature_geom.type_code, 圖徵的主分類)；地圖依它決定圖層、樣式、比例尺，也決定這個幾何可以是什麼角色。
-- 2. 提交時的完整性檢查（core.check_feature_integrity）：
--    a. 恰好一個主分類（不變）
--    b. 幾何角色由「幾何的有效分類」允許（原本是圖徵的主分類，0010）
--    c. 規則 A（使用者 2026-10-27 選）：和主分類不同主要分類的分類，必須是某個幾何的主分類或次要分類，否則擋下（取代 0033 的 cross_main_rank）
--    d. 建物面＝角色 footprint、有效分類是建物的連結：主分類是建物的圖徵恰好一個；任何圖徵最多一個（pub.building 以圖徵 id 為主鍵）
--    幾何連結的刪除也重新檢查（原本只有新增、修改；拿掉帶著跨主要分類的主點時要擋）。
-- 3. 分類：STR.BLD 改名「建物」；新增「棚架」STR.BLD.SHED，與六個房屋型態並排（使用者 2026-10-26 決定），樣式另一個（虛線外框、較淡）；
--    地標性建物（LMK.BLDG）取消（第 5 點）。
-- 4. 對外的 view 依幾何的有效分類選（欄位不變；core.v_landmark_face 最後加 type_code 一欄）：
--    pub.landmark_point（主點的分類是地標類的才畫）、pub.building、pub.landmark_area、admin.v_featured、core.v_line_area、core.v_line_single。
--    搜尋只讀 pub view，不用改。core.v_cross_secondary（替跨主要分類的次要分類另畫一個點）拿掉；feature_type.cross_main_rank 一併拿掉。
-- 5. 取消「地標性建物」（決策紀錄第 22 條 2026-10-27 補充「取消『地標性建物』」，使用者決定）：「重要」改成任何圖徵都能勾的標記
--    （精選地標改名擴充，另一個項目），名稱在誰身上就在誰身上勾。既有 49 筆（2026-10-27 查：都是建物的次要分類）只拿掉分類，
--    名稱留在建物上，改由 z17 起的建物面標；LMK.BLDG 改成已淘汰（不刪，歷史查得到）。
--    臺中車站與 4 棟站體的資料調整（車站地標改名、精選移過去、站體清空名稱與加古蹟、商場改坐落於）是個別資料，
--    在 db/seed/station_buildings_0054.sql，本檔之後接著跑。
-- 6. 編輯頁：edit.building 最後加 type_code（建物的分類，可改；棚架從這裡選），edit.options 的 houseTypes 列出建物底下所有分類。
--    house_type（臺中市代碼）仍可寫，等同選對應的分類（相容舊的寫法；兩個同時改且不一致時擋）。
--    「地標性建物」勾選（is_landmark_building）拿掉：view 少一欄，要 DROP 再建（觸發器、權限跟著重建）。
-- 7. 後台合併分類（admin._reclass）：來源那一列要刪掉時，幾何的分類先改指向目的分類（否則外鍵會把它清掉）。
--
-- 還沒做（另外的項目）：有地標使用的建物不放名稱（22-1b）；重要地標（精選改名擴充）；編輯頁逐個幾何設分類（22-4 新版面）；
-- edit.landmark 的「與建物的關係」仍以主分類判斷誰是建物（主分類是建物的圖徵恰好一個建物面，結果相同）。

SET LOCAL fgis.source = 'seed:0054';
SET LOCAL fgis.reason = '0054 幾何的分類（決策紀錄第 22 條）';

-- 0054 之前的地標性建物（驗收：分類拿掉、不再畫點、建物面照舊）
CREATE TEMP TABLE t0054_before ON COMMIT DROP AS
SELECT fc.feature_id AS id FROM core.feature_class fc WHERE fc.type_code = 'LMK.BLDG' AND NOT fc.is_primary;

-- ============================================================
-- 1. 幾何的主分類與次要分類
-- ============================================================
ALTER TABLE core.feature_geom ADD COLUMN IF NOT EXISTS type_code text;
ALTER TABLE core.feature_geom DROP CONSTRAINT IF EXISTS feature_geom_type_fk;
-- 必須是圖徵已有的分類；分類改代碼（後台移轉）時跟著改，那一列被刪時改回沿用圖徵的主分類
ALTER TABLE core.feature_geom ADD CONSTRAINT feature_geom_type_fk FOREIGN KEY (feature_id, type_code)
  REFERENCES core.feature_class (feature_id, type_code) ON UPDATE CASCADE ON DELETE SET NULL (type_code);
-- 有指定分類的連結很少（試作資料只有幾筆）：地標點先用它篩，不必每一棟建物都查主點（第 6 段 pub.landmark_point）
CREATE INDEX IF NOT EXISTS feature_geom_typed_idx ON core.feature_geom (feature_id) WHERE type_code IS NOT NULL;
COMMENT ON COLUMN core.feature_geom.type_code IS
  '這個幾何的主分類（NULL＝沿用圖徵的主分類）：地圖依它決定圖層、樣式、比例尺，也決定可以是什麼角色（0054，決策紀錄第 22 條）';

CREATE TABLE IF NOT EXISTS core.feature_geom_class (
  feature_id bigint NOT NULL,
  geom_id    bigint NOT NULL,
  type_code  text NOT NULL,
  src        text NOT NULL DEFAULT 'manual',
  PRIMARY KEY (feature_id, geom_id, type_code),
  FOREIGN KEY (feature_id, geom_id) REFERENCES core.feature_geom (feature_id, geom_id) ON UPDATE CASCADE ON DELETE CASCADE,
  FOREIGN KEY (feature_id, type_code) REFERENCES core.feature_class (feature_id, type_code) ON UPDATE CASCADE ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS feature_geom_class_type_idx ON core.feature_geom_class (type_code);
COMMENT ON TABLE core.feature_geom_class IS
  '幾何的次要分類（篩選、搜尋用；必須是圖徵已有的分類）。例：站體建物面的「古蹟」（0054，決策紀錄第 22 條）';
REVOKE ALL ON core.feature_geom_class FROM PUBLIC;

DROP TRIGGER IF EXISTS t10_src ON core.feature_geom_class;
CREATE TRIGGER t10_src BEFORE INSERT OR UPDATE ON core.feature_geom_class
  FOR EACH ROW EXECUTE FUNCTION core.trg_src();
DROP TRIGGER IF EXISTS t90_change_log ON core.feature_geom_class;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.feature_geom_class
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('feature_id', 'geom_id', 'type_code');
DROP TRIGGER IF EXISTS t95_integrity ON core.feature_geom_class;
CREATE CONSTRAINT TRIGGER t95_integrity AFTER INSERT OR UPDATE OR DELETE ON core.feature_geom_class
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.trg_feature_integrity();
DROP TRIGGER IF EXISTS t99_tiles_notify ON core.feature_geom_class;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON core.feature_geom_class
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();

-- 幾何連結被刪時也重新檢查（拿掉帶著跨主要分類的主點、拿掉建物的建物面）
DROP TRIGGER IF EXISTS t95_integrity ON core.feature_geom;
CREATE CONSTRAINT TRIGGER t95_integrity AFTER INSERT OR UPDATE OR DELETE ON core.feature_geom
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.trg_feature_integrity();

-- ============================================================
-- 2. 分類：建物、棚架（地標性建物的淘汰在第 8 段，先拿掉使用中的）
-- ============================================================
UPDATE core.feature_type SET name_zh = '建物', name_en = 'Building',
       note = '固定於土地、有頂蓋、以樑柱或牆壁支撐的獨立構造物（決策紀錄第 22 條第 1 點）；底下是六個房屋型態與棚架，型態不明的房屋掛在這一層'
WHERE code = 'STR.BLD';
INSERT INTO core.feature_type (code, parent_code, name_zh, name_en, default_link, allowed_geom, sort_order, note) VALUES
  ('STR.BLD.SHED', 'STR.BLD', '棚架', 'Shed / canopy', 'none', '{}', 7,
   '有頂蓋、沒有牆：加油站頂棚、車棚、月台雨棚、亭的頂蓋（決策紀錄第 22 條第 1 點）')
ON CONFLICT (code) DO NOTHING;

-- 棚架的樣式：比房屋淡、虛線外框（看起來不像有牆的房子）。其餘照建物的顯示設定（顯示設定是整列沿用上層，所以要自己一列）
INSERT INTO core.map_style (style_key, kind, style) VALUES
  ('bld.shed', 'fill', '{"fill":"#e9e3dd","fillOpacity":0.7,"stroke":"#a89c91","strokeWidth":0.8,"dash":"dash"}')
ON CONFLICT (style_key) DO NOTHING;
INSERT INTO core.feature_type_display
  (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules)
SELECT 'STR.BLD.SHED', d.role, d.tile_layer, d.min_zoom, d.max_zoom, d.sort_key, d.z_order, d.label_min_zoom, d.label_field, 'bld.shed', d.rules
FROM core.feature_type_display d WHERE d.type_code = 'STR.BLD' AND d.role = 'footprint'
ON CONFLICT (type_code, role) DO NOTHING;

-- ============================================================
-- 3. 完整性檢查
-- ============================================================
CREATE OR REPLACE FUNCTION core.check_feature_integrity(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  n   integer;
  bad text;
  pt  text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature WHERE id = p_id) THEN
    RETURN;
  END IF;
  SELECT count(*), min(type_code) INTO n, pt FROM core.feature_class WHERE feature_id = p_id AND is_primary;
  IF n <> 1 THEN
    RAISE EXCEPTION '圖徵 % 必須恰好有一個主分類（目前 % 個）', p_id, n;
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
  -- 建物面（角色 footprint、有效分類是建物）：主分類是建物的圖徵恰好一個；任何圖徵最多一個（pub.building 以圖徵 id 為主鍵）
  SELECT count(*) INTO n FROM core.feature_geom fg
  WHERE fg.feature_id = p_id AND fg.role = 'footprint'
    AND (COALESCE(fg.type_code, pt) = 'STR.BLD' OR COALESCE(fg.type_code, pt) LIKE 'STR.BLD.%');
  IF (pt = 'STR.BLD' OR pt LIKE 'STR.BLD.%') AND n <> 1 THEN
    RAISE EXCEPTION '建物圖徵 % 必須恰好有一個建物面（目前 % 個）', p_id, n;
  ELSIF n > 1 THEN
    RAISE EXCEPTION '圖徵 % 最多只能有一個建物面（目前 % 個）：好幾棟建物請各自建圖徵，再以 Group 歸到這一筆（決策紀錄第 26 條）', p_id, n;
  END IF;
END
$$;

-- ============================================================
-- 4. 建物的分類、建物面
-- ============================================================
-- 編輯頁選的建物分類（0054：棚架沒有臺中市的房屋型態碼，改以分類代碼選）。空白＝「建物」（型態不明）
CREATE OR REPLACE FUNCTION core.building_type_class(p_code text) RETURNS text
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE c text; st text;
BEGIN
  IF NULLIF(btrim(p_code), '') IS NULL THEN
    RETURN 'STR.BLD';
  END IF;
  SELECT t.code, t.state INTO c, st FROM core.feature_type t
  WHERE t.code = btrim(p_code) AND (t.code = 'STR.BLD' OR t.code LIKE 'STR.BLD.%');
  IF c IS NULL THEN
    RAISE EXCEPTION '建物的分類不正確：%（請從選單選）', p_code USING ERRCODE = 'check_violation';
  END IF;
  IF st IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION '建物的分類「%」目前不能選（分類%）', p_code, CASE st WHEN 'sorting' THEN '整理中' ELSE '已淘汰' END
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN c;
END $$;
REVOKE ALL ON FUNCTION core.building_type_class(text) FROM PUBLIC;

-- 建物的建物面（0054：只看有效分類是建物的；原本是第一個 footprint）
CREATE OR REPLACE FUNCTION core.building_footprint(p_building bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT fg.geom_id FROM core.feature_geom fg
  JOIN core.feature_class pc ON pc.feature_id = fg.feature_id AND pc.is_primary
  WHERE fg.feature_id = p_building AND fg.role = 'footprint'
    AND (COALESCE(fg.type_code, pc.type_code) = 'STR.BLD' OR COALESCE(fg.type_code, pc.type_code) LIKE 'STR.BLD.%')
  ORDER BY fg.geom_id LIMIT 1
$$;

-- ============================================================
-- 5. 後台合併、移轉（0033 的本體，加註明 0054 的一段）
-- ============================================================
-- search_path 加 public（0054）：這裡會改 feature_geom（含外鍵 SET NULL），它的觸發器 t20_role_check 用沒加 schema 的 ST_GeometryType，
-- 觸發器沿用呼叫者的 search_path
CREATE OR REPLACE FUNCTION admin._reclass(p_from text, p_to text, p_ids bigint[]) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE n integer; bad text; promote bigint[]; roles text[] := COALESCE(core.type_allowed_roles(p_to), '{}');
BEGIN
  -- 目的分類當主分類時，允許的幾何角色要涵蓋這些圖徵現有的幾何
  SELECT string_agg(format('%s（%s）', COALESCE(f.name, '#' || f.id), fg.role), '、' ORDER BY f.id) INTO bad
  FROM core.feature_class fc
  JOIN core.feature f ON f.id = fc.feature_id
  JOIN core.feature_geom fg ON fg.feature_id = fc.feature_id
  WHERE fc.type_code = p_from AND fc.is_primary AND (p_ids IS NULL OR fc.feature_id = ANY (p_ids))
    AND NOT (fg.role = ANY (roles));
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '目的分類不允許這些圖徵現有的形狀，請先處理：%', left(bad, 500) USING ERRCODE = 'check_violation';
  END IF;
  SELECT count(DISTINCT fc.feature_id) INTO n FROM core.feature_class fc
  WHERE fc.type_code = p_from AND (p_ids IS NULL OR fc.feature_id = ANY (p_ids));
  -- 一次搬太多會鎖住大量資料、寫大量異動紀錄、後台請求逾時（0033，決策紀錄第 20 條補充）
  IF n > core.setting_value('admin.reclass_max') THEN
    RAISE EXCEPTION '一次要移動 % 筆，超過上限 % 筆：請分批移轉，或由開發以 migration 處理', n, core.setting_value('admin.reclass_max')
      USING ERRCODE = 'check_violation';
  END IF;
  -- 0054：兩個分類都有、來源那一列要刪掉的，幾何的分類先改指向目的分類
  -- （外鍵在那一列被刪時會把幾何的主分類清成沿用、次要分類刪掉；只換代碼的由外鍵 ON UPDATE CASCADE 跟著換）
  UPDATE core.feature_geom fg SET type_code = p_to
  WHERE fg.type_code = p_from AND (p_ids IS NULL OR fg.feature_id = ANY (p_ids))
    AND EXISTS (SELECT 1 FROM core.feature_class t WHERE t.feature_id = fg.feature_id AND t.type_code = p_to);
  INSERT INTO core.feature_geom_class (feature_id, geom_id, type_code)
  SELECT gc.feature_id, gc.geom_id, p_to FROM core.feature_geom_class gc
  WHERE gc.type_code = p_from AND (p_ids IS NULL OR gc.feature_id = ANY (p_ids))
    AND EXISTS (SELECT 1 FROM core.feature_class t WHERE t.feature_id = gc.feature_id AND t.type_code = p_to)
  ON CONFLICT DO NOTHING;
  -- 兩個分類都有的：先刪掉來源那一列，再把目的升成主分類（來源原本是主分類的）。
  -- 分兩個指令：一筆只能有一個主分類的限制是立即檢查的，同一個指令裡刪與改的先後沒有保證
  WITH d AS (
    DELETE FROM core.feature_class fc
    WHERE fc.type_code = p_from AND (p_ids IS NULL OR fc.feature_id = ANY (p_ids))
      AND EXISTS (SELECT 1 FROM core.feature_class t WHERE t.feature_id = fc.feature_id AND t.type_code = p_to)
    RETURNING fc.feature_id, fc.is_primary
  )
  SELECT array_agg(d.feature_id) FILTER (WHERE d.is_primary) INTO promote FROM d;
  UPDATE core.feature_class SET is_primary = true WHERE type_code = p_to AND feature_id = ANY (COALESCE(promote, '{}'));
  -- 其餘的直接換代碼（主、次不變）
  UPDATE core.feature_class SET type_code = p_to
  WHERE type_code = p_from AND (p_ids IS NULL OR feature_id = ANY (p_ids));
  RETURN n;
END $$;

-- ============================================================
-- 6. 對外的 view：依幾何的有效分類（欄位不變）
-- ============================================================
-- 營業中地標的面（範圍、區塊）：有效分類是地標類的連結（0054；原本是主分類是地標的圖徵的所有範圍、區塊）。
-- landmark_area 的內容，也是 building 要排除的面。最後加 type_code（這個面的有效分類）
CREATE OR REPLACE VIEW core.v_landmark_face AS
SELECT vf.id AS feature_id, fg.geom_id, fg.role, fg.min_zoom, fg.max_zoom, vf.primary_type,
       COALESCE(fg.type_code, vf.primary_type) AS type_code
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role IN ('footprint', 'site')
WHERE split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) = 'LMK';

-- 地標點：主點的有效分類是地標類的；沒有主點、主分類是地標的，由面推導（不變）
CREATE OR REPLACE VIEW pub.landmark_point AS
SELECT
  vf.id,
  vf.name,
  sn.short_name,
  pt.code                                AS type_code,
  COALESCE(vf.display_rank, d.sort_key)          AS sort_key,
  COALESCE(fl.min_zoom, an.min_zoom, d.min_zoom) AS min_zoom,
  COALESCE(an.max_zoom, d.max_zoom)              AS max_zoom,
  COALESCE(fl.label_min_zoom, d.label_min_zoom)  AS label_min_zoom,
  d.label_field,
  d.style_key,
  left(vf.village_code, 5)               AS county_code,
  left(vf.village_code, 8)               AS town_code,
  vf.village_code,
  (an.feature_id IS NULL)                AS is_derived,
  vf.rep_point                           AS geom,
  (fl.feature_id IS NOT NULL)            AS is_featured
-- 候選先分兩段（結果不變，pt 的判斷照舊）：主分類是地標的（與 0054 之前同一條路），以及主分類不是地標、但有指定分類主點的（極少數，
-- 由部分索引 feature_geom_typed_idx 出發）。2026-10-28 NAS 試跑：不先篩時圖磚範圍內每一棟建物都要先查主點，z14 由 0.21 s 變 0.30 s；
-- 寫成一個 OR 條件時規劃器改成整張 feature_class 循序掃描，z16 由 0.026 s 變 0.13 s（踩過的坑第二節）
FROM (
  SELECT * FROM core.v_visible_feature WHERE is_landmark
  UNION ALL
  -- 從這一小撮出發、逐筆以主鍵查（OFFSET 0 不讓規劃器攤平）：攤平時它會先把圖磚範圍內的圖徵全掃一遍（空間索引的筆數估得太低）
  SELECT x.* FROM (SELECT DISTINCT g.feature_id FROM core.feature_geom g WHERE g.role = 'anchor' AND g.type_code IS NOT NULL) tg
  CROSS JOIN LATERAL (SELECT * FROM core.v_visible_feature v WHERE v.id = tg.feature_id OFFSET 0) x
  WHERE x.is_landmark IS NOT TRUE
) vf
LEFT JOIN LATERAL (
  SELECT a.feature_id, a.min_zoom, a.max_zoom, COALESCE(a.type_code, vf.primary_type) AS type_code FROM core.feature_geom a
  WHERE a.feature_id = vf.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
LEFT JOIN LATERAL (
  SELECT CASE WHEN an.feature_id IS NOT NULL THEN CASE WHEN split_part(an.type_code, '.', 1) = 'LMK' THEN an.type_code END
              WHEN vf.is_landmark THEN vf.primary_type END AS code
) pt ON true
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = pt.code
WHERE vf.rep_point IS NOT NULL
  AND pt.code IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th
                  WHERE th.code = pt.code);

-- 建物：有效分類是建物的建物面；屬性（結構、樓層）讀那個分類那一列（0044 的欄位編號）
CREATE OR REPLACE VIEW pub.building AS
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
            AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden ah WHERE ah.code = COALESCE(a.type_code, vf.primary_type))) AS has_landmark_point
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
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden bh WHERE bh.code = COALESCE(fg.type_code, vf.primary_type))
  AND NOT EXISTS (SELECT 1 FROM core.v_landmark_face lf
                  WHERE lf.geom_id = g.id AND lf.role = 'footprint' AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = lf.type_code));

-- 地標的面：分類、樣式、比例尺依這個面的有效分類
CREATE OR REPLACE VIEW pub.landmark_area AS
SELECT
  vf.id,
  g.id                                AS geom_id,
  vf.name,
  lf.type_code                        AS type_code,
  lf.role,
  COALESCE(lf.min_zoom, d.min_zoom)   AS min_zoom,
  COALESCE(lf.max_zoom, d.max_zoom)   AS max_zoom,
  d.z_order,
  d.style_key,
  left(vf.village_code, 5)            AS county_code,
  left(vf.village_code, 8)            AS town_code,
  vf.village_code,
  g.geom
FROM core.v_landmark_face lf
JOIN core.v_visible_feature vf ON vf.id = lf.feature_id
JOIN core.geom g               ON g.id = lf.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = lf.type_code AND d.role = lf.role
WHERE NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = lf.type_code);

-- 精選地標的管理清單：顯示用的分類直接取 pub.landmark_point（0054；原本自己寫一份 v_cross_secondary 的判斷）
CREATE OR REPLACE VIEW admin.v_featured AS
SELECT fl.feature_id, f.name, f.status, fc.type_code, t.name_zh AS type_name,
       left(f.village_code, 5) AS county_code, left(f.village_code, 8) AS town_code, f.village_code,
       fl.min_zoom, fl.label_min_zoom, fl.reason,
       -- 分類設定的級數（與 pub.landmark_point 的 COALESCE 去掉精選那一項相同）
       COALESCE(an.min_zoom, d.min_zoom) AS default_min_zoom,
       d.label_min_zoom                  AS default_label_min_zoom,
       f.rep_point,
       CASE
         WHEN lp.type_code IS NULL THEN 'hidden'
         WHEN fl.min_zoom > COALESCE(an.min_zoom, d.min_zoom) OR fl.label_min_zoom > d.label_min_zoom THEN 'later'
         WHEN (fl.min_zoom IS NULL OR fl.min_zoom >= COALESCE(an.min_zoom, d.min_zoom))
          AND (fl.label_min_zoom IS NULL OR fl.label_min_zoom >= d.label_min_zoom) THEN 'no_effect'
       END AS issue
FROM core.featured_landmark fl
JOIN core.feature f ON f.id = fl.feature_id
LEFT JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
LEFT JOIN core.feature_type t ON t.code = fc.type_code
LEFT JOIN LATERAL (
  SELECT a.min_zoom FROM core.feature_geom a
  WHERE a.feature_id = f.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
LEFT JOIN LATERAL (SELECT x.type_code FROM pub.landmark_point x WHERE x.id = f.id) lp ON true
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = COALESCE(lp.type_code, fc.type_code);

-- 交通、水系：依幾何的有效分類（0052、0051 的本體，vf.primary_type 換成 COALESCE(fg.type_code, vf.primary_type)）
CREATE OR REPLACE VIEW core.v_line_area AS
SELECT vf.id, g.id AS geom_id, vf.name, COALESCE(fg.type_code, vf.primary_type) AS type_code, fg.role,
       split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) AS main_code,
       CASE WHEN fg.role = 'surface'
            THEN COALESCE((SELECT sz.zoom FROM core.v_shape_zoom sz WHERE sz.feature_id = vf.id), fg.min_zoom, d.min_zoom)
            ELSE COALESCE(fg.min_zoom, d.min_zoom) END::smallint AS min_zoom,
       COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint AS z_order, d.sort_key, d.style_key, d.label_min_zoom, d.label_field,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role IN ('centerline', 'surface')
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = fg.role
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
WHERE split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type));

CREATE OR REPLACE VIEW core.v_line_single AS
SELECT vf.id, g.id AS geom_id, vf.name, COALESCE(fg.type_code, vf.primary_type) AS type_code,
       split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) AS main_code,
       COALESCE(fg.min_zoom, d.min_zoom) AS min_zoom, COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint AS z_order, d.sort_key, d.style_key,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom, false AS overview
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'centerline' AND fg.as_shape
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = 'single'
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
WHERE split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type))
UNION ALL
SELECT vf.id, g.id, vf.name, COALESCE(fg.type_code, vf.primary_type), split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1),
       COALESCE(fg.min_zoom, d.min_zoom), LEAST(COALESCE(fg.max_zoom, d.max_zoom), sz.zoom - 1)::smallint,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint, d.sort_key, d.style_key,
       vf.attrs ->> 'level', vf.village_code, g.geom, true
FROM core.v_visible_feature vf
JOIN core.v_shape_zoom sz ON sz.feature_id = vf.id
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'centerline' AND NOT fg.as_shape
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = 'single'
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
WHERE split_part(COALESCE(fg.type_code, vf.primary_type), '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = COALESCE(fg.type_code, vf.primary_type));

-- ============================================================
-- 7. 編輯頁：建物（0044 的本體，改註明 0054 的地方；拿掉 is_landmark_building、最後加 type_code）
-- ============================================================
-- 少一欄，CREATE OR REPLACE 做不到：DROP 再建，觸發器與權限在本段最後重建（0017）
DROP VIEW IF EXISTS edit.building;
CREATE VIEW edit.building AS
SELECT
  f.id,
  f.name,
  hm.external_code                               AS house_type,   -- 0033：房屋型態是分類（臺中市代碼；棚架沒有）
  pc.attrs ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure') AS structure,
  (pc.attrs ->> (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'))::int AS floors_above,
  f.status,
  fo.footprint_of,                                -- 以這棟建物為範圍的營業中地標（可修改：連上／拿掉）
  sh.shared_by,                                   -- 共用這個形狀的其他圖徵（只讀；改形狀前提示）
  f.version,
  NULL::integer                                  AS base_version,   -- 更新時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  g.geom,
  pc.type_code                                   -- 0054：建物的分類（可改；棚架從這裡選）
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'STR.BLD' OR pc.type_code LIKE 'STR.BLD.%')
-- 0054：建物面＝有效分類是建物的 footprint（主分類是建物的圖徵恰好一個）
JOIN core.feature_geom fg ON fg.feature_id = f.id AND fg.role = 'footprint'
                         AND (COALESCE(fg.type_code, pc.type_code) = 'STR.BLD' OR COALESCE(fg.type_code, pc.type_code) LIKE 'STR.BLD.%')
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.feature_type_mapping hm ON hm.scheme_code = 'TC_BLD_B1B' AND hm.feature_type_code = pc.type_code
LEFT JOIN LATERAL (
  SELECT lf.feature_id AS footprint_of FROM core.v_landmark_face lf
  WHERE lf.geom_id = g.id AND lf.role = 'footprint' AND lf.feature_id <> f.id
  ORDER BY lf.feature_id LIMIT 1
) fo ON true
LEFT JOIN LATERAL (
  SELECT string_agg(COALESCE(x.name, '#' || x.id), '、' ORDER BY x.id) AS shared_by
  FROM core.feature_geom o JOIN core.feature x ON x.id = o.feature_id
  WHERE o.geom_id = g.id AND o.feature_id <> f.id
) sh ON true
WHERE f.status <> 'merged';


CREATE OR REPLACE FUNCTION edit.trg_building() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  fid     bigint;
  gid     bigint;
  v0      integer;
  changed boolean := false;
  nm      text;
  ng      geometry;
  patch   jsonb := '{}';
  et      date;
  nt      text;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    ng := edit.to_3826(NEW.geom);
    IF ng IS NULL OR GeometryType(ng) NOT IN ('POLYGON', 'MULTIPOLYGON') THEN
      RAISE EXCEPTION '請在地圖上畫出建物的形狀（面）';
    END IF;
    IF NOT ST_IsValid(ng) THEN
      RAISE EXCEPTION '形狀無效：%（請修正後再存）', ST_IsValidReason(ng);
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN core.today_tw() END;
    INSERT INTO core.feature (name, status, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'), et, CASE WHEN et IS NOT NULL THEN 'D' END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    -- 建物的分類（0054：type_code；沒給就照臺中市的房屋型態碼，0033）：沒填的留在「建物」
    -- 0044：結構、地上樓層是「建物」的屬性欄位，值存在主分類那一列（觸發器 t05_attrs 檢查代碼表與範圍）
    nt := CASE WHEN NULLIF(btrim(NEW.type_code), '') IS NOT NULL THEN core.building_type_class(NEW.type_code)
               ELSE core.house_type_class(NEW.house_type) END;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary, attrs)
    VALUES (fid, nt, true,
            jsonb_strip_nulls(jsonb_build_object((SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure'), NULLIF(btrim(NEW.structure), ''), (SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'), NEW.floors_above)));
    INSERT INTO core.geom (geom, method_code) VALUES (ng, 'manual_digitize') RETURNING id INTO gid;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fid, gid, 'footprint');
    IF NEW.footprint_of IS NOT NULL THEN
      IF NOT core.is_landmark(NEW.footprint_of) THEN
        RAISE EXCEPTION '以這棟建物為範圍的必須是地標（收到 %）', NEW.footprint_of;
      END IF;
      PERFORM edit.link_footprint(NEW.footprint_of, gid);
      PERFORM edit.bump_version(NEW.footprint_of);   -- 地標的「與建物的關係」變了（H-1）
    END IF;
    NEW.id := fid;
    NEW.version := (SELECT version FROM core.feature WHERE id = fid);
    RETURN NEW;
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改為已消失；還有營業中的地標在裡面就擋下；已不顯示的不能再刪（審查 M-3）
    PERFORM edit.check_status('demolished', OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    PERFORM edit.check_building_free(fid);
    et := core.today_tw();
    UPDATE core.feature SET status = 'demolished', exist_to = COALESCE(exist_to, et),
                            exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
    WHERE id = fid;
    RETURN OLD;
  END IF;

  -- UPDATE
  PERFORM edit.check_version(fid, NEW.base_version);
  IF NEW.id IS DISTINCT FROM OLD.id THEN
    RAISE EXCEPTION 'id 不可修改';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM edit.check_status(NEW.status, OLD.status);
  END IF;
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  gid := core.building_footprint(fid);
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    PERFORM edit.check_building_free(fid);
  END IF;
  -- 屬性：只動改了的鍵，與名稱、狀態在同一條 UPDATE 內合併（版本號只 +1；不讀出整份再寫回，CLAUDE.md 第二節）
  -- 建物的分類（0054：type_code；只改 house_type 時照臺中市代碼對照，0033）：改主分類，不寫屬性
  IF NEW.type_code IS DISTINCT FROM OLD.type_code THEN
    IF NEW.house_type IS DISTINCT FROM OLD.house_type
       AND core.house_type_class(NEW.house_type) IS DISTINCT FROM core.building_type_class(NEW.type_code) THEN
      RAISE EXCEPTION '建物的分類與房屋型態不一致（%、%）：請只改其中一個', NEW.type_code, NEW.house_type;
    END IF;
    nt := core.building_type_class(NEW.type_code);
  ELSIF NEW.house_type IS DISTINCT FROM OLD.house_type THEN
    nt := core.house_type_class(NEW.house_type);
  END IF;
  IF nt IS NOT NULL AND nt IS DISTINCT FROM OLD.type_code THEN
    UPDATE core.feature_class SET type_code = nt
    WHERE feature_id = fid AND is_primary;
    changed := true;
  END IF;
  -- 0044：結構、地上樓層改寫主分類那一列的屬性（null＝清除）；只動改了的鍵，在一條 UPDATE 內合併
  IF NEW.structure IS DISTINCT FROM OLD.structure THEN
    patch := patch || jsonb_build_object((SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure'), NULLIF(btrim(NEW.structure), ''));
  END IF;
  IF NEW.floors_above IS DISTINCT FROM OLD.floors_above THEN
    patch := patch || jsonb_build_object((SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above'), NEW.floors_above);
  END IF;
  IF patch <> '{}' THEN
    UPDATE core.feature_class SET attrs = attrs || patch WHERE feature_id = fid AND is_primary;
    changed := true;
  END IF;
  UPDATE core.feature
  SET name = nm,
      status = NEW.status,
      exist_to = CASE WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN COALESCE(exist_to, core.today_tw())
                      WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN NULL
                      ELSE exist_to END,
      exist_to_prec = CASE WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN COALESCE(exist_to_prec, 'D')
                           WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN NULL
                           ELSE exist_to_prec END
  WHERE id = fid;
  changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;
  -- 以這棟建物為範圍的地標（情境 5、7：多棟建物的主體逐棟連上）
  IF NEW.footprint_of IS DISTINCT FROM OLD.footprint_of THEN
    IF OLD.footprint_of IS NOT NULL THEN
      DELETE FROM core.feature_geom WHERE feature_id = OLD.footprint_of AND geom_id = gid AND role = 'footprint';
      PERFORM edit.check_has_geom(OLD.footprint_of);
      PERFORM edit.bump_version(OLD.footprint_of);
    END IF;
    IF NEW.footprint_of IS NOT NULL THEN
      IF NOT core.is_landmark(NEW.footprint_of) THEN
        RAISE EXCEPTION '以這棟建物為範圍的必須是地標（收到 %）', NEW.footprint_of;
      END IF;
      PERFORM edit.link_footprint(NEW.footprint_of, gid);
      -- 改為範圍後，原本「坐落於」這棟的關係結束
      UPDATE core.feature_relation SET valid_to = GREATEST(core.today_tw(), COALESCE(valid_from, core.today_tw()))
      WHERE from_feature = NEW.footprint_of AND to_feature = fid AND rel_type = 'located_in' AND valid_to IS NULL;
      PERFORM edit.bump_version(NEW.footprint_of);
    END IF;
    changed := true;
  END IF;
  -- 形狀：共用的形狀只存一份，建物與專用整棟的地標同時看到新形狀（情境 2）
  IF edit.geom_moved(OLD.geom, NEW.geom) THEN
    ng := edit.to_3826(NEW.geom);
    IF GeometryType(ng) NOT IN ('POLYGON', 'MULTIPOLYGON') THEN
      RAISE EXCEPTION '建物的形狀必須是面';
    END IF;
    IF NOT ST_IsValid(ng) THEN
      RAISE EXCEPTION '形狀無效：%（請修正後再存）', ST_IsValidReason(ng);
    END IF;
    UPDATE core.geom SET geom = ng, method_code = 'manual_digitize' WHERE id = gid;
    PERFORM edit.bump_sharers(gid, fid);   -- 只有範圍面的地標，代表點跟著動（H-1）
    changed := true;
  END IF;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.building;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.building
  FOR EACH ROW EXECUTE FUNCTION edit.trg_building();
GRANT SELECT, INSERT, UPDATE, DELETE ON edit.building TO fgis_app;

-- 0047 的本體，只改 houseTypes：建物底下所有可選的分類（含沒有臺中市代碼的棚架）；code 是臺中市代碼（棚架為 null）
CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),
                'allowsSite', 'site' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),   -- 0046
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')),
    -- 0047：水系的分類（編輯頁新增、修改水系時的選單；與地標的 types 同一個形狀）
    'waterTypes', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'WTR' OR t.code LIKE 'WTR.%')),
    -- 建物的分類（0054：房屋型態與棚架；編輯頁的選單，送 typeCode）。code 是臺中市建物資料的房屋型態碼（TC_BLD_B1B），棚架沒有
    'houseTypes', (SELECT jsonb_agg(jsonb_build_object('code', m.external_code, 'name', t.name_zh, 'typeCode', t.code) ORDER BY t.sort_order, t.code)
                   FROM core.feature_type t
                   LEFT JOIN core.feature_type_mapping m ON m.scheme_code = 'TC_BLD_B1B' AND m.feature_type_code = t.code
                   WHERE t.code LIKE 'STR.BLD.%' AND t.state = 'active'),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code <> 'merged'),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;

-- ============================================================
-- 8. 取消地標性建物（決策紀錄第 22 條 2026-10-27 補充「取消『地標性建物』」第 4 點）
-- ============================================================
DO $$
DECLARE bad text; feat text; n int;
BEGIN
  -- 以地標性建物為主分類的：2026-10-27 查過沒有；有的話停下來（要先決定改成什麼分類）
  SELECT string_agg(format('#%s %s', fc.feature_id, COALESCE(f.name, '')), '；') INTO bad
  FROM core.feature_class fc JOIN core.feature f ON f.id = fc.feature_id
  WHERE fc.type_code = 'LMK.BLDG' AND fc.is_primary;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0054：這些圖徵的主分類是地標性建物，請先改成別的分類：%', left(bad, 2000);
  END IF;
  -- 地標性建物以外、跨主要分類的次要分類：2026-10-27 查過沒有；有的話停下來列出（不默默留著，提交時也會被規則 A 擋）
  SELECT string_agg(format('#%s %s（主 %s、次 %s）', s.feature_id, COALESCE(f.name, ''), p.type_code, s.type_code), '；') INTO bad
  FROM core.feature_class s
  JOIN core.feature_class p ON p.feature_id = s.feature_id AND p.is_primary
  JOIN core.feature f ON f.id = s.feature_id
  WHERE NOT s.is_primary AND split_part(s.type_code, '.', 1) <> split_part(p.type_code, '.', 1) AND s.type_code <> 'LMK.BLDG';
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0054：這些圖徵的次要分類與主分類不同主要分類，請先決定掛在哪個幾何上：%', left(bad, 2000);
  END IF;
  -- 精選的：拿掉分類後不再是地標點，精選失效（不默默消失：警告，後台精選清單也會列為無效）
  SELECT string_agg(format('#%s %s', fl.feature_id, COALESCE(f.name, '')), '、') INTO feat
  FROM core.featured_landmark fl JOIN t0054_before b ON b.id = fl.feature_id JOIN core.feature f ON f.id = fl.feature_id;
  DELETE FROM core.feature_class WHERE type_code = 'LMK.BLDG' AND NOT is_primary;
  GET DIAGNOSTICS n = ROW_COUNT;
  UPDATE core.feature_type SET state = 'retired',
         note = '2026-10-27 取消（0054，決策紀錄第 22 條補充「取消『地標性建物』」）：「重要」改成任何圖徵都能勾的標記（精選地標）'
  WHERE code = 'LMK.BLDG';
  RAISE NOTICE '0054：拿掉地標性建物分類 % 筆，分類改成已淘汰', n;
  IF feat IS NOT NULL THEN
    RAISE WARNING '0054：這些精選原本掛在地標性建物上，拿掉分類後失效，請接著跑 db/seed/station_buildings_0054.sql：%', feat;
  END IF;
END $$;

-- 新欄位 feature_geom.type_code 沒有統計資料時，規劃器把「有指定分類的主點」估成上萬筆（實際幾筆），
-- 地標點圖磚的成本估計超過 JIT 門檻，每張圖磚多花約 3 秒編譯（2026-10-28 NAS 試跑：z14 0.18 s 查詢＋3.24 s JIT）。
-- 自動 ANALYZE 遲早會跑，但在那之前圖磚都會變慢，所以這裡自己做（踩過的坑第二節）
ANALYZE core.feature_geom;
ANALYZE core.feature_geom_class;
ANALYZE core.feature_class;

-- ============================================================
-- 9. 拿掉另畫一個點的做法（跨主要分類的分類改由幾何代表，規則 A）
-- ============================================================
DROP VIEW IF EXISTS core.v_cross_secondary;
ALTER TABLE core.feature_type DROP COLUMN IF EXISTS cross_main_rank;

-- ============================================================
-- 10. 驗收
-- ============================================================
DO $$
DECLARE n_left int; n_pt int; n_bld int; n_face int; n_bad int;
BEGIN
  -- 轉換排隊中的完整性檢查在這裡就跑（不留到提交）：失敗時訊息停在 0054，同一交易後面的指令也不會碰到
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT count(*) INTO n_left FROM core.feature_class WHERE type_code = 'LMK.BLDG';
  -- 原本的地標性建物不再畫點
  SELECT count(*) INTO n_pt FROM t0054_before b JOIN pub.landmark_point lp ON lp.id = b.id;
  -- 建物面照舊：在建物圖層，或建物面是某個地標的範圍（由那個地標畫，建物圖層本來就排除）
  SELECT count(*) FILTER (WHERE EXISTS (SELECT 1 FROM pub.building pb WHERE pb.id = b.id)),
         count(*) FILTER (WHERE EXISTS (SELECT 1 FROM core.v_landmark_face lf
                                         WHERE lf.geom_id = core.building_footprint(b.id) AND lf.role = 'footprint' AND lf.feature_id <> b.id))
  INTO n_bld, n_face
  FROM t0054_before b;
  -- 規則 A：所有跨主要分類的分類都有幾何代表
  SELECT count(*) INTO n_bad FROM core.feature_class s
  JOIN core.feature_class p ON p.feature_id = s.feature_id AND p.is_primary
  WHERE NOT s.is_primary AND split_part(s.type_code, '.', 1) <> split_part(p.type_code, '.', 1)
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom g WHERE g.feature_id = s.feature_id AND g.type_code = s.type_code)
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom_class gc WHERE gc.feature_id = s.feature_id AND gc.type_code = s.type_code);
  IF n_left > 0 OR n_pt > 0 OR n_bld + n_face <> (SELECT count(*) FROM t0054_before) OR n_bad > 0 THEN
    RAISE EXCEPTION '0054 驗收失敗：地標性建物分類還有 % 筆、仍畫點 % 筆、建物圖層 % ＋地標的範圍 % ≠ % 筆、沒有幾何代表的跨主要分類 % 筆',
      n_left, n_pt, n_bld, n_face, (SELECT count(*) FROM t0054_before), n_bad;
  END IF;
  RAISE NOTICE '0054 驗收：原本 % 筆地標性建物，建物圖層 % 筆（z17 起由建物面標名）、建物面是地標範圍的 % 筆，都不再另畫點',
    (SELECT count(*) FROM t0054_before), n_bld, n_face;
END $$;
