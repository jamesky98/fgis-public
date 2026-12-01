-- 0009 精選地標清單（決策紀錄第 12 條，選項 B）
--
-- 人工挑選的地標可個別提前「出現」與「標名稱」的比例尺，不受分類設定限制。
-- 優先順序：精選設定 > 主點連結的個別覆寫（feature_geom.min_zoom）> 分類設定（feature_type_display）。
-- 精選是編輯決策：誰指定、為什麼，記在 reason 與異動紀錄（觸發器寫入），與決策第 10 條「地標性建物由人工指定」同性質。
--
-- 只對 landmark_point 有作用（地標點，含地標性建物）；不是地標的圖徵列在清單裡不會顯示，
-- 驗收查詢 core.v_featured_landmark_invalid 應為 0 筆。

SET LOCAL fgis.source = 'seed:0009';
SET LOCAL fgis.reason = '0009 精選地標清單（決策紀錄第 12 條）';

-- ============================================================
-- 1. 資料表
-- ============================================================
CREATE TABLE IF NOT EXISTS core.featured_landmark (
  feature_id     bigint PRIMARY KEY REFERENCES core.feature (id) ON DELETE CASCADE,
  min_zoom       smallint CHECK (min_zoom BETWEEN 0 AND 24),        -- NULL＝出現級沿用分類／連結設定
  label_min_zoom smallint CHECK (label_min_zoom BETWEEN 0 AND 24),  -- NULL＝名稱級沿用分類設定
  reason         text NOT NULL CHECK (btrim(reason) <> ''),         -- 為什麼精選（例如「臺中市主要交通樞紐」）
  src            text NOT NULL DEFAULT 'manual',
  -- 至少要提前一項，否則這列沒有作用
  CHECK (min_zoom IS NOT NULL OR label_min_zoom IS NOT NULL)
);

COMMENT ON TABLE core.featured_landmark IS
  '精選地標：個別提前出現級與名稱級（決策紀錄第 12 條）。指定者與時間見 core.change_log';

DROP TRIGGER IF EXISTS t10_src ON core.featured_landmark;
CREATE TRIGGER t10_src BEFORE INSERT OR UPDATE ON core.featured_landmark
  FOR EACH ROW EXECUTE FUNCTION core.trg_src();
DROP TRIGGER IF EXISTS t90_change_log ON core.featured_landmark;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.featured_landmark
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('feature_id');

-- ============================================================
-- 2. pub.landmark_point：出現級、名稱級加上精選設定；最後加 is_featured（既有欄位與 0007 相同）
-- ============================================================
CREATE OR REPLACE VIEW pub.landmark_point AS
SELECT
  vf.id,
  vf.name,
  sn.short_name,
  CASE WHEN vf.is_landmark THEN vf.primary_type ELSE 'LMK.BLDG' END AS type_code,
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
FROM core.v_visible_feature vf
LEFT JOIN core.feature_class bc ON bc.feature_id = vf.id AND bc.type_code = 'LMK.BLDG' AND NOT bc.is_primary
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id
LEFT JOIN LATERAL (
  SELECT a.feature_id, a.min_zoom, a.max_zoom FROM core.feature_geom a
  WHERE a.feature_id = vf.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = CASE WHEN vf.is_landmark THEN vf.primary_type ELSE 'LMK.BLDG' END
WHERE vf.rep_point IS NOT NULL
  AND (vf.is_landmark OR bc.feature_id IS NOT NULL);

-- ============================================================
-- 3. 圖層最小出現級：計入精選設定（否則精選地標提前的級數會被「整張回空」擋掉）
-- ============================================================
CREATE OR REPLACE VIEW pub.tile_layer_zoom AS
SELECT x.tile_layer, min(x.min_zoom) AS min_zoom
FROM (
  SELECT d.tile_layer, d.min_zoom FROM core.feature_type_display d
  UNION ALL
  SELECT l.tile_layer, fg.min_zoom
  FROM core.feature_geom fg
  JOIN (VALUES ('anchor', 'landmark_point'), ('footprint', 'building'),
               ('footprint', 'landmark_area'), ('site', 'landmark_area')) l (role, tile_layer) ON l.role = fg.role
  WHERE fg.min_zoom IS NOT NULL
  UNION ALL
  SELECT 'landmark_point', fl.min_zoom FROM core.featured_landmark fl WHERE fl.min_zoom IS NOT NULL
) x
GROUP BY x.tile_layer;

-- ============================================================
-- 4. tile_landmark_point：輸出 is_featured（前端可給精選地標不同樣式；其餘與 0007 相同）
-- ============================================================
CREATE OR REPLACE FUNCTION pub.tile_landmark_point(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_point'))
  SELECT ST_AsMVT(t, 'landmark_point', 4096, 'geom', 'id') FROM (
    SELECT p.id, p.type_code, p.sort_key, p.style_key, p.is_derived, p.is_featured,
           CASE WHEN z >= COALESCE(p.label_min_zoom, 0)
                THEN CASE WHEN p.label_field = 'short' THEN COALESCE(p.short_name, p.name) ELSE p.name END
           END AS label,
           ST_AsMVTGeom(ST_Transform(p.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.landmark_point p, bb
    WHERE bb.q IS NOT NULL AND p.geom && bb.q AND z BETWEEN p.min_zoom AND p.max_zoom
    ORDER BY p.sort_key, p.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

-- ============================================================
-- 5. 驗收查詢：清單裡、但地圖上不會出現的圖徵——應為 0 筆
--    - 不在 landmark_point（不是地標、已歇業、沒有代表點）
--    - 出現級大於最大級（精選的 min_zoom 設得比 max_zoom 大，任何級數都不出現）
--    未檢查：精選級數比分類規則晚（變成延後，決策說只提前）——要重算分類級數，會把規則寫第二份，交給後台輸入時檢查
-- ============================================================
CREATE OR REPLACE VIEW core.v_featured_landmark_invalid AS
SELECT fl.feature_id, f.name, f.status,
       CASE WHEN p.id IS NULL THEN '不在 landmark_point' ELSE '出現級大於最大級' END AS problem
FROM core.featured_landmark fl
JOIN core.feature f ON f.id = fl.feature_id
LEFT JOIN pub.landmark_point p ON p.id = fl.feature_id
WHERE NOT EXISTS (SELECT 1 FROM pub.landmark_point q WHERE q.id = fl.feature_id)
   OR p.min_zoom > p.max_zoom;
