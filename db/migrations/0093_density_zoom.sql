-- 0093 依密度決定地標的出現級 D1：資料庫（開發期程第 11 項；決策紀錄第 38 條「實作設計」，使用者 2026-11-17 決定）
--
-- 分類規則全市一套，市中心擠、市郊空（試作分析紀錄 A08）。改成預先依密度算出每個地標從第幾級出現、名稱從第幾級標，存起來；
-- 兩種算法（格子配額、排擠距離）都在資料庫，系統參數 map.density_algo 切換：0＝關閉（照分類規則，就是現在的排法戊）、1＝格子配額、2＝排擠距離。
-- **部署時是關閉**（使用者決定）：地圖不變；在 NAS 算一次、和離線模擬逐筆比對、使用者看過，再由使用者打開。
--
-- 1. 名稱的字數、字寬：core.label_chars、core.label_width（字寬：全形 1、其他 0.5，範圍取自 Python unicodedata 14.0 的 East Asian Width W／F，
--    與 tools/analysis/density_sim.py 相同；空白不算）。
-- 2. 分類的顯示設定加「最早級、最晚級、名稱最晚級」（auto_min_zoom、auto_max_zoom、auto_label_max_zoom；NULL＝這個分類不依密度）。
--    原本的出現級、名稱級保留（關閉時用）。解析表 core.type_display_eff、core.v_type_display_resolved 跟著加欄位（沿用上層的規則不變）。
--    初始值（決策紀錄第 38 條「參數」第 3 點）：地標主點的每一列，最早＝出現級−2（最少 11）、最晚＝出現級＋1（最多 17）；
--    第一層（出現級 ≤ 14、名稱級 ≤ 出現級＋1：車站、大學、醫院、量販、百貨…）最晚＝出現級；名稱最晚＝名稱級＋1（最多 17、不早於最晚級）。
--    公式只寫在 core.density_default_range；觸發器 t10_density_range 在新增或更新一列、三欄都空白時用它補上
--    （後台替細類另設顯示設定 admin.set_type_display 會新增一列，沒有這個觸發器那個細類就變成不依密度；冒煙測試基準抓到）。
-- 3. 系統參數：算法、格子（像素、圖示數、字數）、名稱字級（格子配額的名稱也檢查重疊，使用者 2026-11-17）、排擠距離、
--    存檔後的安靜時間、排程週期（後兩個 D3 才用）。
-- 4. 結果表 core.feature_zoom_auto（每筆的圖示級、名稱級、算法、計算時的位置）與重算紀錄 core.density_run。
--    結果表有清快取的觸發器（t99_tiles_notify）。
-- 5. pub.landmark_point：出現級 重要地標 → 主點連結的覆寫 → 密度結果（算法不是關閉、結果是同一個算法的）→ 分類設定
--    （關閉時用出現級；開著但這筆還沒算到時用最晚級）。Group 子圖徵晚幾級（0058）加在範圍上。
--    欄位名稱不變（GeoServer、Martin、前端不用改），最後加 density_min_zoom、density_max_zoom、density_label_max_zoom
--    （這筆依密度時的範圍，已加上 Group 的延後；重要地標、主點覆寫、分類沒設範圍的是 NULL）給算法讀。
-- 6. pub.tile_layer_zoom：開著時分類的級數改看最晚級、另計入密度結果的最小級；pub.tile_landmark_point 的低比例尺路徑
--    （0011、0013：一般路徑門檻以下只取重要地標）加上「出現級在門檻以下的」，密度提前的地標才畫得出來。
-- 7. 算法：core.density_inputs（從 pub.landmark_point 讀）、core.density_compute（算，不寫入）、core.density_recompute（算＋只寫有變的、記一筆）。
--    D1 先由擁有者在資料庫執行：SELECT core.density_recompute('manual', NULL, 1);（D2 才有後台按鈕，D3 才有存檔後與排程）
--
-- 驗收（本檔最後）：關閉時 pub.landmark_point 每一筆的出現級、名稱級與套用前完全相同。

SET LOCAL fgis.source = 'seed:0093';
SET LOCAL fgis.reason = '0093 依密度決定地標的出現級 D1（決策紀錄第 38 條）';

-- 套用前的地圖（驗收用）
CREATE TEMP TABLE t0093_before ON COMMIT DROP AS
SELECT id, min_zoom, max_zoom, label_min_zoom FROM pub.landmark_point;

-- ============================================================
-- 1. 名稱的字數、字寬
-- ============================================================
-- 空白：Python str.isspace() 的全部字元（\t\n\v\f\r、U+001C～0020、0085、00A0、1680、2000～200A、2028、2029、202F、205F、3000）
CREATE OR REPLACE FUNCTION core.label_strip(t text) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT regexp_replace(COALESCE(t, ''), '[\t\n\v\f\r\u001c- \u0085   -     　]', '', 'g')
$$;
COMMENT ON FUNCTION core.label_strip(text) IS '名稱去掉空白（與 Python str.isspace 相同的字元；0093）';
REVOKE ALL ON FUNCTION core.label_strip(text) FROM PUBLIC;

CREATE OR REPLACE FUNCTION core.label_chars(t text) RETURNS integer
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT length(core.label_strip(t))
$$;
COMMENT ON FUNCTION core.label_chars(text) IS '名稱的字數（不計空白；試作分析紀錄 A08 的負載定義；0093）';
REVOKE ALL ON FUNCTION core.label_chars(text) FROM PUBLIC;

-- 全形（East Asian Width 為 W、F）的碼位：Python 3.11 unicodedata（Unicode 14.0），只取已指派的字元、跨過未指派的併成一段
CREATE OR REPLACE FUNCTION core.label_width(t text) RETURNS double precision
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT COALESCE(sum(CASE WHEN ascii(c) <@ '{
    [4352,4448),[8986,8988),[9001,9003),[9193,9197),[9200,9201),[9203,9204),[9725,9727),[9748,9750),[9800,9812),
    [9855,9856),[9875,9876),[9889,9890),[9898,9900),[9917,9919),[9924,9926),[9934,9935),[9940,9941),[9962,9963),
    [9970,9972),[9973,9974),[9978,9979),[9981,9982),[9989,9990),[9994,9996),[10024,10025),[10060,10061),
    [10062,10063),[10067,10070),[10071,10072),[10133,10136),[10160,10161),[10175,10176),[11035,11037),
    [11088,11089),[11093,11094),[11904,12351),[12353,12872),[12880,19904),[19968,42183),[43360,43389),
    [44032,55204),[63744,64218),[65040,65050),[65072,65132),[65281,65377),[65504,65511),[94176,111356),
    [126980,126981),[127183,127184),[127374,127375),[127377,127387),[127488,127777),[127789,127798),
    [127799,127869),[127870,127892),[127904,127947),[127951,127956),[127968,127985),[127988,127989),
    [127992,128063),[128064,128065),[128066,128253),[128255,128318),[128331,128335),[128336,128360),
    [128378,128379),[128405,128407),[128420,128421),[128507,128592),[128640,128710),[128716,128717),
    [128720,128723),[128725,128736),[128747,128749),[128756,128765),[128992,129009),[129292,129339),
    [129340,129350),[129351,129536),[129648,129783),[131072,201547)}'::int4multirange
    THEN 1.0 ELSE 0.5 END), 0)::double precision
  FROM regexp_split_to_table(core.label_strip(t), '') c
  WHERE c <> ''
$$;
COMMENT ON FUNCTION core.label_width(text) IS '名稱的字寬（全形 1、其他 0.5，不計空白；與 tools/analysis/density_sim.py 的 char_width 相同；0093）';
REVOKE ALL ON FUNCTION core.label_width(text) FROM PUBLIC;

-- ============================================================
-- 2. 分類的最早級、最晚級、名稱最晚級
-- ============================================================
ALTER TABLE core.feature_type_display
  ADD COLUMN IF NOT EXISTS auto_min_zoom smallint,
  ADD COLUMN IF NOT EXISTS auto_max_zoom smallint,
  ADD COLUMN IF NOT EXISTS auto_label_max_zoom smallint;
ALTER TABLE core.feature_type_display DROP CONSTRAINT IF EXISTS feature_type_display_auto_check;
ALTER TABLE core.feature_type_display ADD CONSTRAINT feature_type_display_auto_check CHECK (
  (auto_min_zoom IS NULL AND auto_max_zoom IS NULL AND auto_label_max_zoom IS NULL)
  OR (auto_min_zoom BETWEEN 11 AND 17 AND auto_max_zoom BETWEEN 11 AND 17 AND auto_label_max_zoom BETWEEN 11 AND 17
      AND auto_min_zoom <= auto_max_zoom AND auto_max_zoom <= auto_label_max_zoom));
COMMENT ON COLUMN core.feature_type_display.auto_min_zoom IS
  '依密度決定出現級時的最早級（市郊最早可以提前到這級；NULL＝這個分類不依密度）（0093，決策紀錄第 38 條）';
COMMENT ON COLUMN core.feature_type_display.auto_max_zoom IS
  '依密度決定出現級時的最晚級（再擠也在這級出現；還沒算到的也用這級）（0093）';
COMMENT ON COLUMN core.feature_type_display.auto_label_max_zoom IS
  '依密度決定名稱級時的最晚級（0093）';

ALTER TABLE core.type_display_eff
  ADD COLUMN IF NOT EXISTS auto_min_zoom smallint,
  ADD COLUMN IF NOT EXISTS auto_max_zoom smallint,
  ADD COLUMN IF NOT EXISTS auto_label_max_zoom smallint;

CREATE OR REPLACE FUNCTION core.trg_type_display_refresh() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  -- 兩個交易同時改時排隊（整張刪掉重建）
  PERFORM pg_advisory_xact_lock(hashtext('core.type_display_eff'));
  DELETE FROM core.type_display_eff;
  INSERT INTO core.type_display_eff
    (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules, defined_at,
     auto_min_zoom, auto_max_zoom, auto_label_max_zoom)
  SELECT DISTINCT ON (a.type_code, d.role)
         a.type_code, d.role, d.tile_layer, d.min_zoom, d.max_zoom, d.sort_key, d.z_order,
         d.label_min_zoom, d.label_field, d.style_key, d.rules, a.ancestor,
         d.auto_min_zoom, d.auto_max_zoom, d.auto_label_max_zoom
  FROM core.type_ancestor a
  JOIN core.feature_type_display d ON d.type_code = a.ancestor
  ORDER BY a.type_code, d.role, a.depth;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_type_display_refresh() FROM PUBLIC;

CREATE OR REPLACE VIEW core.v_type_display_resolved AS
SELECT type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules, defined_at,
       auto_min_zoom, auto_max_zoom, auto_label_max_zoom
FROM core.type_display_eff;

-- 預設範圍（決策紀錄第 38 條「參數」第 3 點）：最晚＝現行＋1（第一層：現行 ≤14 且名稱級 ≤ 現行＋1 的＝現行），最多 z17；
-- 最早＝現行−2（不早於 z11、不晚於最晚）；名稱最晚＝現行名稱級＋1（不早於最晚、最多 z17）。
-- 只給地標主點（landmark_point 的 anchor、LMK 底下、現行 ≤ z17）；其他的回 NULL（不依密度）。
CREATE OR REPLACE FUNCTION core.density_default_range(
  p_type text, p_role text, p_layer text, p_min smallint, p_label smallint,
  OUT auto_min_zoom smallint, OUT auto_max_zoom smallint, OUT auto_label_max_zoom smallint)
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE late smallint;
BEGIN
  IF p_role IS DISTINCT FROM 'anchor' OR p_layer IS DISTINCT FROM 'landmark_point'
     OR NOT (p_type = 'LMK' OR p_type LIKE 'LMK.%') OR p_min IS NULL OR p_min > 17 THEN
    RETURN;
  END IF;
  late := LEAST(17, p_min + CASE WHEN p_min <= 14 AND COALESCE(p_label, p_min) <= p_min + 1 THEN 0 ELSE 1 END);
  auto_min_zoom := LEAST(GREATEST(11, p_min - 2), late);
  auto_max_zoom := late;
  auto_label_max_zoom := LEAST(17, GREATEST(COALESCE(p_label, p_min) + 1, late));
END $$;
REVOKE ALL ON FUNCTION core.density_default_range(text, text, text, smallint, smallint) FROM PUBLIC;

-- 後台替細類另設顯示設定（admin.set_type_display 新增一列）、或直接新增一列時，沒填範圍就照上面的公式補上；
-- 已經有範圍的不動（之後在後台逐類調的值，改出現級時不會被蓋掉）。
CREATE OR REPLACE FUNCTION core.trg_type_display_auto() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE r record;
BEGIN
  IF NEW.auto_min_zoom IS NULL AND NEW.auto_max_zoom IS NULL AND NEW.auto_label_max_zoom IS NULL THEN
    r := core.density_default_range(NEW.type_code, NEW.role, NEW.tile_layer, NEW.min_zoom, NEW.label_min_zoom);
    NEW.auto_min_zoom := r.auto_min_zoom;
    NEW.auto_max_zoom := r.auto_max_zoom;
    NEW.auto_label_max_zoom := r.auto_label_max_zoom;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION core.trg_type_display_auto() FROM PUBLIC;
DROP TRIGGER IF EXISTS t10_density_range ON core.feature_type_display;
CREATE TRIGGER t10_density_range BEFORE INSERT OR UPDATE ON core.feature_type_display
  FOR EACH ROW EXECUTE FUNCTION core.trg_type_display_auto();

-- 初始值（同一支公式；觸發器跟著重算解析表）
UPDATE core.feature_type_display d
SET (auto_min_zoom, auto_max_zoom, auto_label_max_zoom) =
    (SELECT r.auto_min_zoom, r.auto_max_zoom, r.auto_label_max_zoom
     FROM core.density_default_range(d.type_code, d.role, d.tile_layer, d.min_zoom, d.label_min_zoom) r)
WHERE d.role = 'anchor' AND d.tile_layer = 'landmark_point'
  AND (d.type_code = 'LMK' OR d.type_code LIKE 'LMK.%')
  AND d.min_zoom <= 17;

-- ============================================================
-- 3. 系統參數
-- ============================================================
INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('map.density_algo', 0, 0, 2, '', 'system',
   '地標的出現級：0＝照分類規則（關閉）、1＝依密度・格子配額、2＝依密度・排擠距離。改了要重算才會用新的算法（決策紀錄第 38 條）'),
  ('map.density_grid_px', 256, 64, 1024, 'px', 'system',
   '格子配額：格子大小（畫面上的像素；每一級都切這麼大的格子）'),
  ('map.density_grid_icons', 10, 1, 100, '個', 'system',
   '格子配額：每格最多幾個圖示（已出現的、重要地標都算；到了最晚級的不受限制）'),
  ('map.density_grid_chars', 48, 0, 1000, '字', 'system',
   '格子配額：每格的名稱最多幾個字（到了名稱最晚級的不受限制）'),
  ('map.density_label_px', 12, 0, 32, 'px', 'system',
   '名稱框的字級：名稱框不能和已標的重疊（兩種算法都用；格子配額設 0＝只算字數、不檢查重疊）'),
  ('map.density_dist_px', 56, 8, 256, 'px', 'system',
   '排擠距離：畫面上這個距離內已有圖示就不出現（到了最晚級的不受限制）'),
  ('map.density_quiet_min', 5, 1, 1440, '分鐘', 'system',
   '存檔後安靜多久（這段時間沒有新的存檔）才重算附近的出現級（D3 起使用）'),
  ('map.density_period_days', 7, 1, 90, '天', 'system',
   '多久整批重算一次出現級（排程啟動時沒有異動就跳過；D3 起使用）')
ON CONFLICT (key) DO NOTHING;

-- ============================================================
-- 4. 結果表、重算紀錄
-- ============================================================
CREATE TABLE IF NOT EXISTS core.density_run (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  algo        smallint NOT NULL CHECK (algo IN (1, 2)),
  params      jsonb NOT NULL,
  source      text NOT NULL CHECK (source IN ('manual', 'save', 'schedule', 'test')),
  scope_ids   integer,                              -- 只重算部分圖徵時的筆數；NULL＝整批
  started_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  finished_at timestamptz,
  n_items     integer,                              -- 參與計算的地標（含重要地標等固定的）
  n_changed   integer,                              -- 結果有變（新增、改級數、刪除）的筆數
  actor       text NOT NULL DEFAULT COALESCE(NULLIF(current_setting('fgis.user', true), ''), current_user)
);
COMMENT ON TABLE core.density_run IS '依密度重算出現級的紀錄（0093，決策紀錄第 38 條）';
REVOKE ALL ON core.density_run FROM PUBLIC;

CREATE TABLE IF NOT EXISTS core.feature_zoom_auto (
  feature_id     bigint PRIMARY KEY REFERENCES core.feature (id) ON DELETE CASCADE,
  min_zoom       smallint NOT NULL CHECK (min_zoom BETWEEN 0 AND 24),
  label_min_zoom smallint NOT NULL CHECK (label_min_zoom BETWEEN 0 AND 24),
  algo           smallint NOT NULL CHECK (algo IN (1, 2)),
  x              double precision NOT NULL,         -- 計算時的位置（EPSG:3857 公尺；局部重算要知道舊位置，D3）
  y              double precision NOT NULL,
  run_id         bigint NOT NULL REFERENCES core.density_run (id),
  CHECK (label_min_zoom >= min_zoom)
);
COMMENT ON TABLE core.feature_zoom_auto IS
  '依密度算出的出現級、名稱級（0093）；pub.landmark_point 只在算法不是關閉、algo 相同時採用。由 core.density_recompute 寫入，不要手動改';
CREATE INDEX IF NOT EXISTS feature_zoom_auto_algo_zoom_idx ON core.feature_zoom_auto (algo, min_zoom);
CREATE INDEX IF NOT EXISTS feature_zoom_auto_run_idx ON core.feature_zoom_auto (run_id);
REVOKE ALL ON core.feature_zoom_auto FROM PUBLIC;
DROP TRIGGER IF EXISTS t99_tiles_notify ON core.feature_zoom_auto;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON core.feature_zoom_auto
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();

-- ============================================================
-- 5. pub.landmark_point（0058 的定義，加密度結果；欄位名稱不變，最後加 3 欄）
-- ============================================================
CREATE OR REPLACE VIEW pub.landmark_point AS
SELECT
  vf.id,
  vf.name,
  sn.short_name,
  pt.code                                AS type_code,
  COALESCE(vf.display_rank, d.sort_key)          AS sort_key,
  -- 0093：開著（da.algo <> 0）、不是重要地標、分類有設範圍時：密度結果，還沒算到用最晚級；否則照分類的出現級
  COALESCE(fl.min_zoom, an.min_zoom, LEAST(
    CASE WHEN da.algo <> 0 AND d.auto_max_zoom IS NOT NULL AND fl.feature_id IS NULL
         THEN COALESCE(az.min_zoom, LEAST((d.auto_max_zoom + gc.delay)::smallint, 17::smallint))
         ELSE (d.min_zoom + gc.delay)::smallint END,
    COALESCE(an.max_zoom, d.max_zoom))) AS min_zoom,
  COALESCE(an.max_zoom, d.max_zoom)              AS max_zoom,
  COALESCE(fl.label_min_zoom,
    CASE WHEN da.algo <> 0 AND fl.feature_id IS NULL AND an.min_zoom IS NULL AND d.auto_max_zoom IS NOT NULL
         THEN COALESCE(az.label_min_zoom, LEAST((d.auto_label_max_zoom + gc.delay)::smallint, 17::smallint))
         ELSE LEAST((d.label_min_zoom + gc.delay)::smallint, 24::smallint) END) AS label_min_zoom,
  d.label_field,
  d.style_key,
  left(vf.village_code, 5)               AS county_code,
  left(vf.village_code, 8)               AS town_code,
  vf.village_code,
  (an.feature_id IS NULL)                AS is_derived,
  vf.rep_point                           AS geom,
  (fl.feature_id IS NOT NULL)            AS is_featured,
  -- 0093：這筆依密度時的範圍（已加上 Group 的延後；重要地標、主點覆寫、分類沒設範圍的是 NULL）
  CASE WHEN fl.feature_id IS NULL AND an.min_zoom IS NULL AND d.auto_max_zoom IS NOT NULL
       THEN LEAST((d.auto_min_zoom + gc.delay)::smallint, 17::smallint) END AS density_min_zoom,
  CASE WHEN fl.feature_id IS NULL AND an.min_zoom IS NULL AND d.auto_max_zoom IS NOT NULL
       THEN LEAST((d.auto_max_zoom + gc.delay)::smallint, 17::smallint) END AS density_max_zoom,
  CASE WHEN fl.feature_id IS NULL AND an.min_zoom IS NULL AND d.auto_max_zoom IS NOT NULL
       THEN LEAST((d.auto_label_max_zoom + gc.delay)::smallint, 17::smallint) END AS density_label_max_zoom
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
-- 0093：目前的算法（一列）
CROSS JOIN (SELECT COALESCE(max(st.value), 0)::smallint AS algo FROM core.app_setting st WHERE st.key = 'map.density_algo') da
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
-- 0058：Group 的子圖徵（有看得到的父圖徵）比分類的設定晚幾級出現，名稱也一樣；多層不累加。
-- 逐筆指定的級別（主點、重要地標）照指定的，不再延後
LEFT JOIN LATERAL (
  SELECT COALESCE(max(s.value), 0)::smallint AS delay FROM core.app_setting s
  WHERE s.key = 'map.group_child_delay'
    AND EXISTS (SELECT 1 FROM core.feature_relation ra
                JOIN core.feature pa ON pa.id = ra.to_feature
                JOIN ref.feature_status pas ON pas.code = pa.status AND pas.is_visible
                WHERE ra.from_feature = vf.id AND ra.rel_type = 'grouped_in' AND ra.valid_to IS NULL)
) gc ON true
-- 0093：密度結果（只用目前算法算出來的）
LEFT JOIN LATERAL (
  SELECT za.min_zoom, za.label_min_zoom FROM core.feature_zoom_auto za
  WHERE za.feature_id = vf.id AND za.algo = da.algo
) az ON true
WHERE vf.rep_point IS NOT NULL
  AND pt.code IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th
                  WHERE th.code = pt.code)
UNION ALL
-- 第三段（0056）：重要的建物，畫到建物面開始標名稱的前一級。從重要地標清單（幾十筆）出發逐筆查，不掃建物。
-- id 要取自 fb（0057）：取自 OFFSET 0 的 vb 時，外面的 id 條件推不進來，每查一筆都要把整份清單算一遍
SELECT
  fb.feature_id,
  vb.name,
  sb.short_name,
  vb.primary_type,
  COALESCE(vb.display_rank, db.sort_key),
  COALESCE(fb.min_zoom, LEAST((db.min_zoom + gb.delay)::smallint, db.max_zoom)),
  LEAST(db.max_zoom, (COALESCE(bf.label_min_zoom, 25) - 1)::smallint),
  COALESCE(fb.label_min_zoom, LEAST((db.label_min_zoom + gb.delay)::smallint, 24::smallint)),
  db.label_field,
  db.style_key,
  left(vb.village_code, 5),
  left(vb.village_code, 8),
  vb.village_code,
  true,
  vb.rep_point,
  true,
  -- 0093：重要地標不依密度
  NULL::smallint,
  NULL::smallint,
  NULL::smallint
FROM core.featured_landmark fb
CROSS JOIN LATERAL (SELECT * FROM core.v_visible_feature v WHERE v.id = fb.feature_id OFFSET 0) vb
-- 在建物圖層（看得到、分類沒有設成不顯示）、而且名稱不是由地標類的主點標的
JOIN LATERAL (SELECT b.label_min_zoom FROM pub.building b WHERE b.id = vb.id AND NOT b.has_landmark_point LIMIT 1) bf ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vb.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sb ON true
JOIN core.v_type_display_resolved db ON db.role = 'anchor' AND db.type_code = vb.primary_type
-- 0058：同第一段
LEFT JOIN LATERAL (
  SELECT COALESCE(max(sb.value), 0)::smallint AS delay FROM core.app_setting sb
  WHERE sb.key = 'map.group_child_delay'
    AND EXISTS (SELECT 1 FROM core.feature_relation rb
                JOIN core.feature pb ON pb.id = rb.to_feature
                JOIN ref.feature_status pbs ON pbs.code = pb.status AND pbs.is_visible
                WHERE rb.from_feature = fb.feature_id AND rb.rel_type = 'grouped_in' AND rb.valid_to IS NULL)
) gb ON true
WHERE vb.is_landmark IS NOT TRUE
  AND vb.rep_point IS NOT NULL;

-- ============================================================
-- 6. 圖層的最小級、地標點圖磚的低比例尺路徑
-- ============================================================
CREATE OR REPLACE VIEW pub.tile_layer_zoom AS
SELECT x.tile_layer,
       min(x.min_zoom) AS min_zoom,
       min(x.min_zoom) FILTER (WHERE NOT x.featured) AS base_min_zoom
FROM (
  -- 0093：開著時，依密度的分類改看最晚級（還沒算到的用這級；提前的由密度結果那一段計入、走低比例尺路徑）
  SELECT d.tile_layer,
         CASE WHEN da.algo <> 0 AND d.auto_max_zoom IS NOT NULL THEN d.auto_max_zoom ELSE d.min_zoom END AS min_zoom,
         false AS featured
  FROM core.feature_type_display d
  CROSS JOIN (SELECT COALESCE(max(st.value), 0)::smallint AS algo FROM core.app_setting st WHERE st.key = 'map.density_algo') da
  UNION ALL
  SELECT l.tile_layer, fg.min_zoom, false
  FROM core.feature_geom fg
  JOIN (VALUES ('anchor', 'landmark_point'), ('footprint', 'building'),
               ('footprint', 'landmark_area'), ('site', 'landmark_area'),
               ('centerline', 'transport_line'), ('centerline', 'water_line'),
               ('surface', 'transport_area'), ('surface', 'water_area'),
               ('centerline', 'transport_single'), ('centerline', 'water_single')) l (role, tile_layer) ON l.role = fg.role
  WHERE fg.min_zoom IS NOT NULL
  UNION ALL
  -- 重要地標：地標與建物（代表點）在地標點圖層，交通、水系在中心線與單線圖層
  SELECT ml.tile_layer, fl.min_zoom, true
  FROM core.featured_landmark fl
  JOIN core.feature_class fc ON fc.feature_id = fl.feature_id AND fc.is_primary
  JOIN (VALUES ('LMK', 'landmark_point'), ('STR', 'landmark_point'),
               ('TRN', 'transport_line'), ('TRN', 'transport_single'),
               ('WTR', 'water_line'), ('WTR', 'water_single')) ml (main_code, tile_layer)
    ON ml.main_code = split_part(fc.type_code, '.', 1)
  WHERE fl.min_zoom IS NOT NULL
  UNION ALL
  -- 0093：密度結果的最小級（目前算法的；索引 feature_zoom_auto_algo_zoom_idx）。算作「提前的」：不拉低一般路徑的門檻
  SELECT 'landmark_point', min(za.min_zoom), true
  FROM core.feature_zoom_auto za
  WHERE za.algo = (SELECT COALESCE(max(st.value), 0)::smallint FROM core.app_setting st WHERE st.key = 'map.density_algo')
) x
WHERE x.min_zoom IS NOT NULL
GROUP BY x.tile_layer;

-- 依密度算出的出現級（目前算法的；圖磚函式的低比例尺路徑用，martin_ro 讀不到 core）
CREATE OR REPLACE VIEW pub.landmark_density_early AS
SELECT za.feature_id, za.min_zoom
FROM core.feature_zoom_auto za
WHERE za.algo = (SELECT COALESCE(max(st.value), 0)::smallint FROM core.app_setting st WHERE st.key = 'map.density_algo');
COMMENT ON VIEW pub.landmark_density_early IS '依密度算出的出現級（目前算法的；pub.tile_landmark_point 的低比例尺路徑用，0093）';

CREATE OR REPLACE FUNCTION pub.tile_landmark_point(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH lz AS (SELECT min_zoom, COALESCE(base_min_zoom, min_zoom) AS base_min_zoom
              FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_point'),
  -- NOT MATERIALIZED：bb 被兩條路徑引用，預設會被存成暫存結果，空間索引就用不到（0012）
  bb AS NOT MATERIALIZED (
         SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
         WHERE z >= (SELECT min_zoom FROM lz)),
  -- MATERIALIZED：先算出全部精選地標，不讓規劃器改用空間索引從大範圍出發（0013）
  -- 0093：加上依密度提前到一般路徑門檻以下的（從結果表的幾十～幾百筆出發逐筆查；關閉時是空的）。
  -- 不寫成「is_featured OR min_zoom < 門檻」：規劃器就不能從重要地標清單出發，關閉時低比例尺的圖磚也要把全部地標算一遍
  fp AS MATERIALIZED (
    SELECT * FROM pub.landmark_point WHERE is_featured
    UNION ALL
    SELECT * FROM pub.landmark_point
    WHERE NOT is_featured AND id IN (SELECT e.feature_id FROM pub.landmark_density_early e WHERE e.min_zoom < (SELECT base_min_zoom FROM lz))),
  cand AS (
    -- 一般路徑：範圍內全部地標
    SELECT p.*, bb.env FROM pub.landmark_point p, bb
    WHERE z >= (SELECT base_min_zoom FROM lz) AND bb.q IS NOT NULL AND p.geom && bb.q
    UNION ALL
    -- 低比例尺路徑：只取精選地標與提前的（其他在這些級數本來就不會出現）
    SELECT fp.*, bb.env FROM fp, bb
    WHERE z < (SELECT base_min_zoom FROM lz) AND bb.q IS NOT NULL AND fp.geom && bb.q
  )
  SELECT ST_AsMVT(t, 'landmark_point', 4096, 'geom', 'id') FROM (
    SELECT c.id, c.type_code, c.sort_key, c.style_key, c.is_derived, c.is_featured,
           CASE WHEN z >= COALESCE(c.label_min_zoom, 0)
                THEN CASE WHEN c.label_field = 'short' THEN COALESCE(c.short_name, c.name) ELSE c.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(c.geom, 3857), c.env, 4096, 64, true) AS geom
    FROM cand c
    WHERE z BETWEEN c.min_zoom AND c.max_zoom
    ORDER BY c.sort_key, c.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

-- ============================================================
-- 7. 算法
-- ============================================================
-- 輸入：地圖上的每個地標點（pub.landmark_point，含重要建物的點）。位置換成 EPSG:3857（畫面的像素是 3857 公尺）；
-- 名稱照圖磚的規則（short 而且有簡稱用簡稱）。fixed_*：重要地標、主點覆寫、分類沒設範圍的，級數固定（照 pub.landmark_point），
-- 不參與排序，但占配額／先放進已出現的；其他的有 early、late、label_late。
-- p_ids：只算這些圖徵（冒煙測試、D3 的局部重算）；NULL＝全部。
CREATE OR REPLACE FUNCTION core.density_inputs(p_ids bigint[] DEFAULT NULL)
RETURNS TABLE (id bigint, x double precision, y double precision, label text, chars integer, width double precision,
               fixed_icon smallint, fixed_label smallint, early smallint, late smallint, label_late smallint, sort_key integer)
LANGUAGE sql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT lp.id, ST_X(g), ST_Y(g), lb, core.label_chars(lb), core.label_width(lb),
         CASE WHEN lp.density_max_zoom IS NULL THEN lp.min_zoom END,
         CASE WHEN lp.density_max_zoom IS NULL THEN COALESCE(lp.label_min_zoom, lp.min_zoom) END,
         lp.density_min_zoom, lp.density_max_zoom, lp.density_label_max_zoom, lp.sort_key::integer
  FROM pub.landmark_point lp
  CROSS JOIN LATERAL ST_Transform(lp.geom, 3857) g
  CROSS JOIN LATERAL (SELECT CASE WHEN lp.label_field = 'short' THEN COALESCE(lp.short_name, lp.name) ELSE lp.name END AS lb) l
  WHERE p_ids IS NULL OR lp.id = ANY (p_ids)
$$;
REVOKE ALL ON FUNCTION core.density_inputs(bigint[]) FROM PUBLIC;

-- 計算（不寫入）。p_algo：1＝格子配額、2＝排擠距離。p_params：{grid_px, grid_icons, grid_chars, label_px, dist_px}（數字）。
-- 與 tools/analysis/density_sim.py 的 grid()、dist() 逐步相同（試作分析紀錄 A13；NAS 試跑時逐筆比對）：
-- - 重要度＝分類的最早級、最晚級（越早越重要）→ sort_key（小的優先）→ 名稱字數（短的優先）→ 圖徵編號。
-- - z11～z16 逐級：到了最晚級的先出現（不管配額、距離）；格子配額＝每格依重要度補到圖示數；排擠距離＝距離內沒有已出現的才出現。
--   名稱：圖示已出現的才標；到了名稱最晚級的照標；格子配額＝每格字數不超過配額（放不下的跳過、看下一個），label_px > 0 時名稱框也不能重疊；
--   排擠距離＝名稱框不重疊（沒有名稱的直接算標了）。z17 全部出現、全部標名稱。
-- - 格子與 Python 相同：每級切 grid_px 像素的格子（原點在 3857 的左上角），一個像素＝2×20037508.342789244／(256×2^z) 公尺；
--   框的重疊比較用嚴格的大於、小於（貼邊不算重疊）。
CREATE OR REPLACE FUNCTION core.density_compute(p_algo integer, p_params jsonb, p_ids bigint[] DEFAULT NULL)
RETURNS TABLE (feature_id bigint, min_zoom smallint, label_min_zoom smallint, x double precision, y double precision)
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  w_    constant double precision := 20037508.342789244;
  gpx   double precision := (p_params ->> 'grid_px')::double precision;
  gicon integer := (p_params ->> 'grid_icons')::integer;
  gchar integer := (p_params ->> 'grid_chars')::integer;
  fpx   integer := NULLIF((p_params ->> 'label_px')::integer, 0);
  dpx   double precision := (p_params ->> 'dist_px')::double precision;
  z     integer;
  m     double precision;
  sz    double precision;
  r     double precision;
  hw    double precision;
  hh    double precision;
  c     record;
  cc    integer;
  ok    boolean;
  got   bigint[];
BEGIN
  IF p_algo NOT IN (1, 2) THEN
    RAISE EXCEPTION '算法要是 1（格子配額）或 2（排擠距離），收到 %', p_algo;
  END IF;
  IF p_algo = 1 AND (gpx IS NULL OR gicon IS NULL OR gchar IS NULL) THEN
    RAISE EXCEPTION '格子配額要有 grid_px、grid_icons、grid_chars：%', p_params;
  END IF;
  IF p_algo = 2 AND (dpx IS NULL OR fpx IS NULL) THEN
    RAISE EXCEPTION '排擠距離要有 dist_px、label_px（大於 0）：%', p_params;
  END IF;

  DROP TABLE IF EXISTS pg_temp.dz_item;
  CREATE TEMP TABLE dz_item ON COMMIT DROP AS
  SELECT i.id, i.x, i.y, i.chars, i.width, i.early, i.late, i.label_late,
         CASE WHEN i.early IS NULL THEN NULL
              ELSE row_number() OVER (ORDER BY (i.early IS NULL), i.early, i.late, i.sort_key, i.chars, i.id) END AS rk,
         i.fixed_icon::integer AS icon_z,
         i.fixed_label::integer AS label_z,
         0::double precision AS cx, 0::double precision AS cy
  FROM core.density_inputs(p_ids) i;
  ALTER TABLE pg_temp.dz_item ADD PRIMARY KEY (id);
  ANALYZE pg_temp.dz_item;
  DROP TABLE IF EXISTS pg_temp.dz_box;
  CREATE TEMP TABLE dz_box (x0 double precision, y0 double precision, x1 double precision, y1 double precision) ON COMMIT DROP;
  CREATE INDEX ON pg_temp.dz_box USING gist (box(point(x0, y0), point(x1, y1)));
  DROP TABLE IF EXISTS pg_temp.dz_cell;
  CREATE TEMP TABLE dz_cell (cx double precision, cy double precision, chars integer, PRIMARY KEY (cx, cy)) ON COMMIT DROP;

  FOR z IN 11..16 LOOP
    m := (2 * w_) / (256 * power(2, z));
    -- 到了最晚級：不管配額、距離（重要地標等固定的已有級數，不在這裡）
    UPDATE pg_temp.dz_item SET icon_z = z WHERE icon_z IS NULL AND late <= z;

    IF p_algo = 1 THEN
      sz := gpx * m;
      UPDATE pg_temp.dz_item SET cx = floor((dz_item.x + w_) / sz), cy = floor((w_ - dz_item.y) / sz);
      -- 圖示：每格已出現的（含到了最晚級、固定的）之外，依重要度補到配額
      WITH used AS (SELECT i.cx, i.cy, count(*) AS n FROM pg_temp.dz_item i WHERE i.icon_z <= z GROUP BY i.cx, i.cy),
      cand AS (
        SELECT i.id, row_number() OVER (PARTITION BY i.cx, i.cy ORDER BY i.rk) AS rn, COALESCE(u.n, 0) AS n
        FROM pg_temp.dz_item i LEFT JOIN used u ON u.cx = i.cx AND u.cy = i.cy
        WHERE i.icon_z IS NULL AND i.early <= z)
      UPDATE pg_temp.dz_item SET icon_z = z FROM cand
      WHERE dz_item.id = cand.id AND cand.rn <= gicon - cand.n;
      -- 名稱：每格的字數（已標的）、名稱框（已標、有名稱的）
      TRUNCATE pg_temp.dz_cell;
      INSERT INTO pg_temp.dz_cell SELECT i.cx, i.cy, sum(i.chars) FROM pg_temp.dz_item i WHERE i.label_z <= z GROUP BY i.cx, i.cy;
      TRUNCATE pg_temp.dz_box;
      IF fpx IS NOT NULL THEN
        hh := (fpx + 4) * m / 2;
        INSERT INTO pg_temp.dz_box
        SELECT i.x - (i.width * fpx + 16) * m / 2, i.y - hh, i.x + (i.width * fpx + 16) * m / 2, i.y + hh
        FROM pg_temp.dz_item i WHERE i.label_z <= z AND i.chars > 0;
        ANALYZE pg_temp.dz_box;
      END IF;
      got := '{}';
      FOR c IN SELECT i.id, i.x, i.y, i.chars, i.width, i.label_late, i.cx, i.cy FROM pg_temp.dz_item i
               WHERE i.label_z IS NULL AND i.icon_z <= z ORDER BY i.rk LOOP
        SELECT COALESCE((SELECT k.chars FROM pg_temp.dz_cell k WHERE k.cx = c.cx AND k.cy = c.cy), 0) INTO cc;
        ok := cc + c.chars <= gchar;
        IF ok AND fpx IS NOT NULL AND c.chars > 0 THEN
          hw := (c.width * fpx + 16) * m / 2;
          hh := (fpx + 4) * m / 2;
          ok := NOT EXISTS (SELECT 1 FROM pg_temp.dz_box b    -- 格子配額的名稱框不重疊（使用者 2026-11-17）
                            WHERE box(point(b.x0, b.y0), point(b.x1, b.y1)) && box(point(c.x - hw, c.y - hh), point(c.x + hw, c.y + hh))
                              AND b.x0 < c.x + hw AND c.x - hw < b.x1 AND b.y0 < c.y + hh AND c.y - hh < b.y1);
        END IF;
        IF c.label_late <= z OR ok THEN
          got := got || c.id;
          INSERT INTO pg_temp.dz_cell VALUES (c.cx, c.cy, c.chars)
            ON CONFLICT ON CONSTRAINT dz_cell_pkey DO UPDATE SET chars = dz_cell.chars + excluded.chars;
          IF fpx IS NOT NULL AND c.chars > 0 THEN
            hw := (c.width * fpx + 16) * m / 2;
            hh := (fpx + 4) * m / 2;
            INSERT INTO pg_temp.dz_box VALUES (c.x - hw, c.y - hh, c.x + hw, c.y + hh);
          END IF;
        END IF;
      END LOOP;
      UPDATE pg_temp.dz_item SET label_z = z WHERE id = ANY (got);

    ELSE
      -- 排擠距離：已出現的點各占一個邊長 dist_px 的方框（兩點距離小於 dist_px ≈ 方框重疊）
      r := dpx * m;
      TRUNCATE pg_temp.dz_box;
      INSERT INTO pg_temp.dz_box SELECT i.x - r / 2, i.y - r / 2, i.x + r / 2, i.y + r / 2 FROM pg_temp.dz_item i WHERE i.icon_z <= z;
      ANALYZE pg_temp.dz_box;
      got := '{}';
      FOR c IN SELECT i.id, i.x, i.y FROM pg_temp.dz_item i WHERE i.icon_z IS NULL AND i.early <= z ORDER BY i.rk LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_temp.dz_box b    -- 排擠距離的圖示
                       WHERE box(point(b.x0, b.y0), point(b.x1, b.y1)) && box(point(c.x - r / 2, c.y - r / 2), point(c.x + r / 2, c.y + r / 2))
                         AND b.x0 < c.x + r / 2 AND c.x - r / 2 < b.x1 AND b.y0 < c.y + r / 2 AND c.y - r / 2 < b.y1) THEN
          got := got || c.id;
          INSERT INTO pg_temp.dz_box VALUES (c.x - r / 2, c.y - r / 2, c.x + r / 2, c.y + r / 2);
        END IF;
      END LOOP;
      UPDATE pg_temp.dz_item SET icon_z = z WHERE id = ANY (got);
      -- 名稱框
      TRUNCATE pg_temp.dz_box;
      hh := (fpx + 4) * m / 2;
      INSERT INTO pg_temp.dz_box
      SELECT i.x - (i.width * fpx + 16) * m / 2, i.y - hh, i.x + (i.width * fpx + 16) * m / 2, i.y + hh
      FROM pg_temp.dz_item i WHERE i.label_z <= z AND i.chars > 0;
      ANALYZE pg_temp.dz_box;
      got := '{}';
      FOR c IN SELECT i.id, i.x, i.y, i.chars, i.width, i.label_late FROM pg_temp.dz_item i
               WHERE i.label_z IS NULL AND i.icon_z <= z ORDER BY i.rk LOOP
        IF c.chars = 0 THEN
          got := got || c.id;
          CONTINUE;
        END IF;
        hw := (c.width * fpx + 16) * m / 2;
        hh := (fpx + 4) * m / 2;
        IF c.label_late <= z OR NOT EXISTS (
             SELECT 1 FROM pg_temp.dz_box b    -- 排擠距離的名稱框
             WHERE box(point(b.x0, b.y0), point(b.x1, b.y1)) && box(point(c.x - hw, c.y - hh), point(c.x + hw, c.y + hh))
               AND b.x0 < c.x + hw AND c.x - hw < b.x1 AND b.y0 < c.y + hh AND c.y - hh < b.y1) THEN
          got := got || c.id;
          INSERT INTO pg_temp.dz_box VALUES (c.x - hw, c.y - hh, c.x + hw, c.y + hh);
        END IF;
      END LOOP;
      UPDATE pg_temp.dz_item SET label_z = z WHERE id = ANY (got);
    END IF;
  END LOOP;

  -- z17：全部出現、全部標名稱
  UPDATE pg_temp.dz_item SET icon_z = 17 WHERE icon_z IS NULL;
  UPDATE pg_temp.dz_item SET label_z = 17 WHERE label_z IS NULL;

  RETURN QUERY
  SELECT i.id, i.icon_z::smallint, GREATEST(i.label_z, i.icon_z)::smallint, i.x, i.y
  FROM pg_temp.dz_item i WHERE i.early IS NOT NULL;
END $$;
REVOKE ALL ON FUNCTION core.density_compute(integer, jsonb, bigint[]) FROM PUBLIC;

-- 目前的參數（系統參數 → jsonb）
CREATE OR REPLACE FUNCTION core.density_params() RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'grid_px',    (SELECT value FROM core.app_setting WHERE key = 'map.density_grid_px'),
    'grid_icons', (SELECT value FROM core.app_setting WHERE key = 'map.density_grid_icons'),
    'grid_chars', (SELECT value FROM core.app_setting WHERE key = 'map.density_grid_chars'),
    'label_px',   (SELECT value FROM core.app_setting WHERE key = 'map.density_label_px'),
    'dist_px',    (SELECT value FROM core.app_setting WHERE key = 'map.density_dist_px'))
$$;
REVOKE ALL ON FUNCTION core.density_params() FROM PUBLIC;

-- 重算並寫入結果（只寫有變的：結果表有清快取的觸發器，沒變的不動），記一筆 core.density_run。
-- p_algo：NULL＝目前的系統參數；關閉（0）時要指定 1 或 2（D1：先算好、比對過，再打開）。
-- p_ids：只重算這些圖徵（只刪、改這些的結果）；NULL＝整批。
CREATE OR REPLACE FUNCTION core.density_recompute(p_source text DEFAULT 'manual', p_ids bigint[] DEFAULT NULL, p_algo integer DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  v_algo   integer := COALESCE(p_algo, (SELECT value FROM core.app_setting WHERE key = 'map.density_algo')::integer, 0);
  v_params jsonb := core.density_params();
  v_run    bigint;
  v_items  integer;
  v_del    integer;
  v_up     integer;
  t0       timestamptz := clock_timestamp();
BEGIN
  IF v_algo NOT IN (1, 2) THEN
    RAISE EXCEPTION '出現級的算法是關閉（map.density_algo＝0）：要指定 p_algo 1（格子配額）或 2（排擠距離）';
  END IF;
  -- 同時只跑一個（整批或局部）
  PERFORM pg_advisory_xact_lock(hashtext('core.density_recompute'));
  INSERT INTO core.density_run (algo, params, source, scope_ids)
  VALUES (v_algo, v_params, p_source, cardinality(p_ids)) RETURNING id INTO v_run;

  DROP TABLE IF EXISTS pg_temp.dz_result;
  CREATE TEMP TABLE dz_result ON COMMIT DROP AS SELECT * FROM core.density_compute(v_algo, v_params, p_ids);
  SELECT count(*) INTO v_items FROM pg_temp.dz_item;

  -- 範圍內、但已經不在計算裡的（歇業、改成重要地標…）：刪掉結果
  DELETE FROM core.feature_zoom_auto za
  WHERE (p_ids IS NULL OR za.feature_id = ANY (p_ids))
    AND NOT EXISTS (SELECT 1 FROM pg_temp.dz_result r WHERE r.feature_id = za.feature_id);
  GET DIAGNOSTICS v_del = ROW_COUNT;
  -- 新增或有變的（級數、算法、位置）
  INSERT INTO core.feature_zoom_auto AS za (feature_id, min_zoom, label_min_zoom, algo, x, y, run_id)
  SELECT r.feature_id, r.min_zoom, r.label_min_zoom, v_algo, r.x, r.y, v_run FROM pg_temp.dz_result r
  ON CONFLICT (feature_id) DO UPDATE
    SET min_zoom = excluded.min_zoom, label_min_zoom = excluded.label_min_zoom, algo = excluded.algo,
        x = excluded.x, y = excluded.y, run_id = excluded.run_id
    WHERE (za.min_zoom, za.label_min_zoom, za.algo, za.x, za.y) IS DISTINCT FROM
          (excluded.min_zoom, excluded.label_min_zoom, excluded.algo, excluded.x, excluded.y);
  GET DIAGNOSTICS v_up = ROW_COUNT;

  UPDATE core.density_run SET finished_at = clock_timestamp(), n_items = v_items, n_changed = v_del + v_up WHERE id = v_run;
  RETURN jsonb_build_object('run', v_run, 'algo', v_algo, 'items', v_items, 'computed', (SELECT count(*) FROM pg_temp.dz_result),
                            'changed', v_del + v_up, 'deleted', v_del,
                            'seconds', round(extract(epoch FROM clock_timestamp() - t0)::numeric, 2),
                            'icon_zoom', (SELECT jsonb_object_agg(k, n) FROM (SELECT r.min_zoom AS k, count(*) AS n FROM pg_temp.dz_result r GROUP BY 1) s));
END $$;
REVOKE ALL ON FUNCTION core.density_recompute(text, bigint[], integer) FROM PUBLIC;

-- ============================================================
-- 驗收
-- ============================================================
DO $$
DECLARE n_diff bigint; n_all bigint; n_rows bigint; bad text;
BEGIN
  -- 1. 關閉時地圖完全不變
  SELECT count(*) INTO n_all FROM t0093_before;
  SELECT count(*) INTO n_diff FROM (
    (SELECT id, min_zoom, max_zoom, label_min_zoom FROM pub.landmark_point EXCEPT SELECT * FROM t0093_before)
    UNION ALL
    (SELECT * FROM t0093_before EXCEPT SELECT id, min_zoom, max_zoom, label_min_zoom FROM pub.landmark_point)) x;
  IF n_diff <> 0 THEN
    RAISE EXCEPTION '0093：關閉時 pub.landmark_point 的出現級與套用前不同（差 % 列、共 % 列）', n_diff, n_all;
  END IF;
  -- 2. 地標主點的分類都有範圍
  SELECT count(*), string_agg(type_code, '、') FILTER (WHERE auto_max_zoom IS NULL) INTO n_rows, bad
  FROM core.feature_type_display
  WHERE role = 'anchor' AND tile_layer = 'landmark_point' AND (type_code = 'LMK' OR type_code LIKE 'LMK.%') AND min_zoom <= 17;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0093：地標的顯示設定沒有範圍：%', bad;
  END IF;
  RAISE NOTICE '0093：地圖上的地標點 % 筆，關閉時出現級不變；地標主點的顯示設定 % 列都有最早／最晚級', n_all, n_rows;
END $$;
