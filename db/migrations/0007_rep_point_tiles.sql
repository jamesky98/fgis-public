-- 0007 代表點快取與 Martin 圖磚函式（決策紀錄第 6 條修訂；試作分析紀錄 A04 第 4 節）
--
-- 1. core.feature.rep_point：代表點快取。規則仍只有 core.feature_rep_point 一處（主點 > 範圍面 > 區塊面，
--    ST_PointOnSurface）；由村里代碼同一個觸發器在幾何變動時重算並存起來，與 village_code 同為衍生欄位：
--    不可手動修改、變動時不算使用者修改（不遞增版本號、不寫異動紀錄）。
--    注意：rep_point 為 NULL 的圖徵不會出現在 landmark_point（地圖、GeoServer 都看不到）。
--    匯入時設 fgis.defer_village=on 的期間，新圖徵的 rep_point 也是 NULL，結束前必須 core.refresh_village_codes()；
--    驗收查詢 core.v_rep_point_mismatch 應為 0 筆。
-- 2. core.v_visible_feature 在最後加上 rep_point、is_landmark；pub.landmark_point 改讀它（可見性與「是否為地標」只寫一處）。
-- 3. pub.tile_*：Martin 圖磚函式。依 feature_type_display 的比例尺篩選（前端不再判斷），依 sort_key 排序，
--    MVT feature id 為圖徵 id。讀 pub view（規則只寫一處），以查詢者身分執行（martin_ro 對 pub view 有讀取權）。
--    服務範圍外（臺灣周邊以外）的圖磚直接回空，不做坐標轉換（遠離 TM2 中央經線時轉換可能失敗）。
--
-- 回填：以 core.refresh_village_codes() 重算全部圖徵（試作 31.7 萬筆，A04 村里重算約 260 s）。
-- ALTER TABLE 取得 core.feature 的 ACCESS EXCLUSIVE 鎖直到交易結束，期間 Martin、GeoServer 讀取會被擋住：
-- 正式環境套用需要停機時段。套用後建議 VACUUM ANALYZE core.feature（每列產生新版本）。

-- ============================================================
-- 1. 欄位（索引在回填之後才建立）
-- ============================================================
ALTER TABLE core.feature ADD COLUMN IF NOT EXISTS rep_point geometry(Point, 3826);

-- 衍生欄位不算「實質」變動（0004 的 row_payload 加上 rep_point）
CREATE OR REPLACE FUNCTION core.row_payload(p_row jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT p_row - 'updated_at' - 'updated_by' - 'version' - 'village_code' - 'rep_point' - 'provenance' - 'src'
$$;

-- 衍生欄位（village_code、rep_point）只有重算函式（fgis.village_refresh=on）能改
-- 已知限制：自訂 GUC 任何工作階段都能設定，可藉此繞過；WFS-T 用戶端無法設定 GUC，目前風險低
CREATE OR REPLACE FUNCTION core.trg_touch() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_TABLE_NAME = 'feature' AND COALESCE(current_setting('fgis.village_refresh', true), '') <> 'on' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.village_code := NULL;
      NEW.rep_point    := NULL;
    ELSIF NEW.village_code IS DISTINCT FROM OLD.village_code THEN
      RAISE EXCEPTION 'village_code 由系統依幾何計算，不可手動修改（圖徵 %）', NEW.id;
    ELSIF NEW.rep_point IS DISTINCT FROM OLD.rep_point THEN
      RAISE EXCEPTION 'rep_point 由系統依幾何計算，不可手動修改（圖徵 %）', NEW.id;
    END IF;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.created_at := now();
    NEW.created_by := core.current_actor();
    NEW.updated_at := NEW.created_at;
    NEW.updated_by := NEW.created_by;
    NEW.version    := 1;
  ELSE
    NEW.created_at := OLD.created_at;
    NEW.created_by := OLD.created_by;
    IF core.row_payload(to_jsonb(NEW)) IS DISTINCT FROM core.row_payload(to_jsonb(OLD)) THEN
      NEW.updated_at := now();
      NEW.updated_by := core.current_actor();
      NEW.version    := OLD.version + 1;
    ELSE
      -- 只有衍生欄位變動：不算使用者修改，不動版本號，避免編輯者被誤判並發衝突
      NEW.updated_at := OLD.updated_at;
      NEW.updated_by := OLD.updated_by;
      NEW.version    := OLD.version;
    END IF;
  END IF;
  RETURN NEW;
END
$$;

-- ============================================================
-- 2. 重算：代表點與村里代碼一起維護（函式名稱沿用 0004，觸發器不必改）
-- ============================================================
CREATE OR REPLACE FUNCTION core.refresh_feature_village(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  pt geometry := core.feature_rep_point(p_id);
  vc char(11);
BEGIN
  IF pt IS NOT NULL THEN
    SELECT v.village_code INTO vc FROM ref.village v WHERE ST_Intersects(v.geom, pt) ORDER BY v.village_code LIMIT 1;
  END IF;
  PERFORM set_config('fgis.village_refresh', 'on', true);
  UPDATE core.feature SET village_code = vc, rep_point = pt
  WHERE id = p_id AND (village_code IS DISTINCT FROM vc OR rep_point IS DISTINCT FROM pt);
  PERFORM set_config('fgis.village_refresh', 'off', true);
END
$$;

CREATE OR REPLACE FUNCTION core.refresh_village_codes() RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  n bigint;
BEGIN
  PERFORM set_config('fgis.village_refresh', 'on', true);
  WITH rp AS (
    SELECT f.id, core.feature_rep_point(f.id) AS pt FROM core.feature f
  ), m AS (
    SELECT rp.id, rp.pt,
           (SELECT v.village_code FROM ref.village v WHERE ST_Intersects(v.geom, rp.pt)
            ORDER BY v.village_code LIMIT 1) AS vc
    FROM rp
  )
  UPDATE core.feature f SET village_code = m.vc, rep_point = m.pt
  FROM m WHERE f.id = m.id AND (f.village_code IS DISTINCT FROM m.vc OR f.rep_point IS DISTINCT FROM m.pt);
  GET DIAGNOSTICS n = ROW_COUNT;
  PERFORM set_config('fgis.village_refresh', 'off', true);
  RETURN n;   -- 全部重算後建議 VACUUM ANALYZE core.feature
END
$$;

-- 回填既有圖徵（回填只改衍生欄位，依 row_payload 不寫異動紀錄、不遞增版本號）
SELECT core.refresh_village_codes();

CREATE INDEX IF NOT EXISTS feature_rep_point_gix ON core.feature USING gist (rep_point);

-- 驗收查詢：存下的代表點與即時計算不一致的圖徵（應為 0 筆；冒煙測試第 75 項、匯入腳本結束時檢查）
CREATE OR REPLACE VIEW core.v_rep_point_mismatch AS
SELECT f.id
FROM core.feature f
WHERE f.rep_point IS DISTINCT FROM core.feature_rep_point(f.id);

-- ============================================================
-- 3. 可見圖徵基底：0005 的欄位不變，最後加上 rep_point、is_landmark（CREATE OR REPLACE VIEW 只能在最後加欄位）
-- ============================================================
CREATE OR REPLACE VIEW core.v_visible_feature AS
SELECT f.id, f.name, f.status, f.exist_from, f.exist_from_prec, f.exist_to, f.exist_to_prec, f.village_code,
       f.attrs, f.display_rank, f.provenance, f.version, f.created_at, f.created_by, f.updated_at, f.updated_by,
       fc.type_code AS primary_type,
       f.rep_point,
       (fc.type_code = 'LMK' OR fc.type_code LIKE 'LMK.%') AS is_landmark
FROM core.feature f
JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
JOIN ref.feature_status s  ON s.code = f.status AND s.is_visible;

-- 「是否為地標」改用 is_landmark（欄位不變）
CREATE OR REPLACE VIEW core.v_landmark_face AS
SELECT vf.id AS feature_id, fg.geom_id, fg.role, fg.min_zoom, fg.max_zoom, vf.primary_type
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role IN ('footprint', 'site')
WHERE vf.is_landmark;

-- ============================================================
-- 4. pub.landmark_point：讀 v_visible_feature 的 rep_point（單一 SELECT，範圍篩選可用 feature_rep_point_gix）
--    欄位與 0005 相同（CREATE OR REPLACE VIEW 要求欄位名稱、型別、順序不變）
-- ============================================================
CREATE OR REPLACE VIEW pub.landmark_point AS
SELECT
  vf.id,
  vf.name,
  sn.short_name,
  CASE WHEN vf.is_landmark THEN vf.primary_type ELSE 'LMK.BLDG' END AS type_code,
  COALESCE(vf.display_rank, d.sort_key)  AS sort_key,
  COALESCE(an.min_zoom, d.min_zoom)      AS min_zoom,
  COALESCE(an.max_zoom, d.max_zoom)      AS max_zoom,
  d.label_min_zoom,
  d.label_field,
  d.style_key,
  left(vf.village_code, 5)               AS county_code,
  left(vf.village_code, 8)               AS town_code,
  vf.village_code,
  (an.feature_id IS NULL)                AS is_derived,
  vf.rep_point                           AS geom
FROM core.v_visible_feature vf
LEFT JOIN core.feature_class bc ON bc.feature_id = vf.id AND bc.type_code = 'LMK.BLDG' AND NOT bc.is_primary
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
-- 5. Martin 圖磚函式（Martin 自動發布 pub 的函式）
--    - 服務範圍：118°E～124°E、21°N～27°N（含金門、澎湖、馬祖）；範圍外回空，不做坐標轉換
--    - 範圍：圖磚外擴 64/4096（標註、符號跨圖磚邊界不被切），先裁到服務範圍再轉 3826
--    - 比例尺：z 在 min_zoom～max_zoom 之間才輸出；z 低於該圖層所有設定的最小值時整張直接回空
--      （否則 z10 的一張圖磚會掃過範圍內全部建物再逐筆丟掉）
--    - 名稱（label）：z ≥ label_min_zoom 才輸出；label_field = short 時用簡稱
-- ============================================================
-- 各圖磚圖層最小的出現比例尺（分類顯示設定與個別連結覆寫取最小）。由 view 讀 core（擁有者權限），
-- 圖磚函式以 martin_ro 身分執行也讀得到；沒有幾何欄位，Martin 不會把它當圖層發布
CREATE INDEX IF NOT EXISTS feature_geom_min_zoom_idx ON core.feature_geom (min_zoom) WHERE min_zoom IS NOT NULL;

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
) x
GROUP BY x.tile_layer;

CREATE OR REPLACE FUNCTION pub.tile_query_box(z integer, x integer, y integer) RETURNS geometry
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT CASE
    WHEN ST_TileEnvelope(z, x, y, margin => 64.0 / 4096)
         && ST_Transform(ST_MakeEnvelope(118, 21, 124, 27, 4326), 3857)
    THEN ST_Transform(ST_Intersection(ST_TileEnvelope(z, x, y, margin => 64.0 / 4096),
                                      ST_Transform(ST_MakeEnvelope(118, 21, 124, 27, 4326), 3857)), 3826)
  END
$$;

CREATE OR REPLACE FUNCTION pub.tile_landmark_point(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_point'))
  SELECT ST_AsMVT(t, 'landmark_point', 4096, 'geom', 'id') FROM (
    SELECT p.id, p.type_code, p.sort_key, p.style_key, p.is_derived,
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

CREATE OR REPLACE FUNCTION pub.tile_building(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'building'))
  SELECT ST_AsMVT(t, 'building', 4096, 'geom', 'id') FROM (
    SELECT b.id, b.type_code, b.house_type, b.structure, b.floors_above, b.z_order, b.style_key,
           ST_AsMVTGeom(ST_Transform(b.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.building b, bb
    WHERE bb.q IS NOT NULL AND b.geom && bb.q AND z BETWEEN b.min_zoom AND b.max_zoom
  ) t
  WHERE t.geom IS NOT NULL
$$;

-- 地標面的主鍵是 (id, geom_id)；MVT feature id 只能一個值且 geom_id 不保證唯一，所以不設 feature id，id 與 geom_id 放屬性
CREATE OR REPLACE FUNCTION pub.tile_landmark_area(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  WITH bb AS (SELECT ST_TileEnvelope(z, x, y) AS env, pub.tile_query_box(z, x, y) AS q
              WHERE z >= (SELECT min_zoom FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_area'))
  SELECT ST_AsMVT(t, 'landmark_area', 4096, 'geom') FROM (
    SELECT a.id, a.geom_id, a.type_code, a.role, a.z_order, a.style_key,
           ST_AsMVTGeom(ST_Transform(a.geom, 3857), bb.env, 4096, 64, true) AS geom
    FROM pub.landmark_area a, bb
    WHERE bb.q IS NOT NULL AND a.geom && bb.q AND z BETWEEN a.min_zoom AND a.max_zoom
    ORDER BY a.z_order, a.id
  ) t
  WHERE t.geom IS NOT NULL
$$;

-- Martin 以函式註解補充 TileJSON（只寫服務範圍；不寫 minzoom：比例尺規則只在 feature_type_display 一處，
-- 後台調低 min_zoom 時 TileJSON 不會跟著變，用戶端會不去要圖磚）
COMMENT ON FUNCTION pub.tile_landmark_point(integer, integer, integer) IS
  '{"description":"地標點（依 feature_type_display 篩選比例尺）","bounds":[118,21,124,27]}';
COMMENT ON FUNCTION pub.tile_building(integer, integer, integer) IS
  '{"description":"建物（已是營業中地標範圍的面不畫）","bounds":[118,21,124,27]}';
COMMENT ON FUNCTION pub.tile_landmark_area(integer, integer, integer) IS
  '{"description":"地標範圍面與區塊面","bounds":[118,21,124,27]}';

ANALYZE core.feature;
