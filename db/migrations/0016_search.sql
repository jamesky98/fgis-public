-- 0016 地圖搜尋（決策紀錄第 16 條）
--
-- 後端 /api/search（訪客可用）呼叫 api.search_features；GeoServer、Martin 不經手。
-- 搜尋範圍：地標的名稱與其他名稱（簡稱、別名、品牌、英文、歷史名稱）、有名稱的建物、分類（只比對地標）。
-- 顯示規則只寫一處：只回傳 pub.landmark_point、pub.building 裡有的圖徵（已歇業、已合併的不出現；
-- 回傳的 kind／id 即 GeoServer 的圖層與 feature id，登入後可直接查屬性）。
-- 新增圖磚圖層（新的 pub view）時，這裡的種類對照要一起加，否則搜不到（CLAUDE.md 第一節對照表）。
--
-- 審查（2026-10-09，db-migration-reviewer）後的修正：分類比對先展開子樹再以等號連 feature_class（用得到索引）；
-- 坐標轉換與村里名稱放到取前 N 筆之後；search_path 加 pg_temp；LIKE 跳脫改用 E'' 字串（不受 standard_conforming_strings 影響）。

SET LOCAL fgis.source = 'seed:0016';
SET LOCAL fgis.reason = '0016 地圖搜尋（決策紀錄第 16 條）';

CREATE EXTENSION IF NOT EXISTS pg_trgm SCHEMA public;

-- ============================================================
-- 1. 比對用的正規化（查詢字與名稱兩邊都做）
--    NFKC（全形英數轉半形）→ 英文小寫 → 去空白（NFKC 已把全形空白轉成半形）→「台」一律轉「臺」
--    IMMUTABLE：lower() 依 LC_CTYPE、normalize() 依 PostgreSQL 的 Unicode 版本；
--    pg_upgrade 或換映像的作業系統之後要 REINDEX 下面兩個索引，否則搜尋會安靜地漏掉結果（dump／restore 會重建，沒有這個問題）。
--    不撤銷 PUBLIC 的 EXECUTE：寫入名稱時維護索引要用到它。
-- ============================================================
CREATE OR REPLACE FUNCTION core.search_norm(t text) RETURNS text
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS $$
  SELECT replace(replace(lower(normalize(t, NFKC)), ' ', ''), '台', '臺')
$$;
COMMENT ON FUNCTION core.search_norm(text) IS '搜尋比對用的正規化（決策紀錄第 16 條）；改了要重建 0016 的兩個索引';

-- 只對有名稱的圖徵（建物大多沒有名稱）。1～2 個字的查詢取不出 trigram，會改掃全部有名稱的列
CREATE INDEX IF NOT EXISTS feature_name_search_trgm ON core.feature
  USING gin (core.search_norm(name) gin_trgm_ops) WHERE name IS NOT NULL;
CREATE INDEX IF NOT EXISTS feature_altname_search_trgm ON core.feature_name
  USING gin (core.search_norm(name) gin_trgm_ops);

-- ============================================================
-- 2. 搜尋函式：api schema 只給後端（fgis_app）
-- ============================================================
CREATE SCHEMA IF NOT EXISTS api;
REVOKE ALL ON SCHEMA api FROM PUBLIC;
GRANT USAGE ON SCHEMA api TO fgis_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA api REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- 排序：
--   1 主名稱完全相同  2 主名稱開頭相同  3 其他名稱完全相同  4 其他名稱開頭相同
--   5 主名稱包含      6 其他名稱包含    7 分類相符
-- 同一級內：離 near（地圖中心）近的優先 → 精選地標 → 分類排擠優先序 → 名稱短的 → id
-- near 不在服務範圍（118～124°E、21～27°N，與 pub.tile_query_box 相同）時當作沒給，不做坐標轉換
-- 位置用代表點（rep_point）：代表點為 NULL 的圖徵不回傳（地圖上的地標點同樣不會出現；
-- 建物面仍會畫，但那是匯入後忘了重算代表點的錯誤狀態，由 core.v_rep_point_mismatch 檢查）
CREATE OR REPLACE FUNCTION api.search_features(
  q        text,
  near_lon double precision DEFAULT NULL,
  near_lat double precision DEFAULT NULL,
  lim      integer DEFAULT 10
) RETURNS TABLE (
  kind           text,      -- landmark（GeoServer 圖層 landmark_point）或 building
  id             bigint,
  name           text,
  matched_name   text,      -- 不是主名稱比對到時：比對到的其他名稱或分類名稱
  match          text,      -- name、short、alias、historical、brand、en、class
  type_code      text,
  type_name      text,
  town_name      text,
  village_name   text,
  lon            double precision,
  lat            double precision,
  min_zoom       smallint,
  label_min_zoom smallint
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH p AS (
    SELECT n.nq,
           replace(replace(replace(n.nq, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') AS pat,
           CASE WHEN near_lon BETWEEN 118 AND 124 AND near_lat BETWEEN 21 AND 27
                THEN ST_Transform(ST_SetSRID(ST_MakePoint(near_lon, near_lat), 4326), 3826) END AS near
    FROM (SELECT core.search_norm(q) AS nq) n
    WHERE n.nq <> ''
  ),
  hit AS (
    SELECT f.id AS fid,
           CASE WHEN core.search_norm(f.name) = p.nq THEN 1
                WHEN core.search_norm(f.name) LIKE p.pat || '%' THEN 2 ELSE 5 END AS tier,
           NULL::text AS matched_name, 'name'::text AS match
    FROM core.feature f, p
    WHERE f.name IS NOT NULL AND core.search_norm(f.name) LIKE '%' || p.pat || '%'
    UNION ALL
    -- 其他名稱：已失效的也搜（改名後搜舊名仍找得到，編輯情境 1）
    SELECT fn.feature_id,
           CASE WHEN core.search_norm(fn.name) = p.nq THEN 3
                WHEN core.search_norm(fn.name) LIKE p.pat || '%' THEN 4 ELSE 6 END,
           fn.name, fn.name_type
    FROM core.feature_name fn, p
    WHERE core.search_norm(fn.name) LIKE '%' || p.pat || '%'
    UNION ALL
    -- 分類：先找出名稱相符的分類並展開下層（feature_type 只有幾十列），再以等號連 feature_class（用得到索引）。
    -- 主分類與次要分類都算。只比對地標分類（LMK 之下，含地標性建物 LMK.BLDG；與 core.v_visible_feature.is_landmark 同一個定義），
    -- 否則搜「建物」會先撈出 30 萬棟再丟掉；最後是否算地標仍以 pub.landmark_point 為準（見下方）
    SELECT fc.feature_id, 7, s.name_zh, 'class'
    FROM (
      SELECT sub.code, t.name_zh
      FROM core.feature_type t, p, core.feature_type sub
      WHERE t.is_active AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')
        AND core.search_norm(t.name_zh) LIKE '%' || p.pat || '%'
        AND (sub.code = t.code OR left(sub.code, length(t.code) + 1) = t.code || '.')
    ) s
    JOIN core.feature_class fc ON fc.type_code = s.code
  ),
  best AS (
    SELECT DISTINCT ON (h.fid) h.fid, h.tier, h.matched_name, h.match
    FROM hit h
    ORDER BY h.fid, h.tier, h.matched_name
  ),
  ranked AS (
    SELECT k.kind, b.fid, vf.name, b.matched_name, b.match, k.type_code, k.min_zoom, k.label_min_zoom,
           vf.rep_point, vf.village_code,
           row_number() OVER (ORDER BY b.tier,
                                       CASE WHEN p.near IS NOT NULL THEN vf.rep_point <-> p.near END NULLS LAST,
                                       k.is_featured DESC, k.sort_key NULLS LAST, length(vf.name), b.fid) AS ord
    FROM best b
    CROSS JOIN p
    JOIN core.v_visible_feature vf ON vf.id = b.fid
    -- 種類與顯示設定一律取自 pub 的 view（地圖上有什麼，搜尋就只回什麼）；同時在兩者時算地標（地標性建物）。
    -- 分類比對到的只回地標
    CROSS JOIN LATERAL (
      SELECT x.kind, x.type_code, x.min_zoom, x.label_min_zoom, x.is_featured, x.sort_key
      FROM (
        SELECT 1 AS ord, 'landmark'::text AS kind, lp.type_code, lp.min_zoom, lp.label_min_zoom, lp.is_featured, lp.sort_key
        FROM pub.landmark_point lp WHERE lp.id = b.fid
        UNION ALL
        SELECT 2, 'building', bd.type_code, bd.min_zoom, bd.label_min_zoom, false, NULL::smallint
        FROM pub.building bd WHERE bd.id = b.fid AND b.match <> 'class'
      ) x
      ORDER BY x.ord LIMIT 1
    ) k
    WHERE vf.rep_point IS NOT NULL
    ORDER BY ord
    LIMIT least(greatest(COALESCE(lim, 10), 1), 50)
  )
  -- 坐標轉換與村里名稱只對取出的這幾筆做
  SELECT r.kind, r.fid, r.name, r.matched_name, r.match, r.type_code, t.name_zh, v.town_name, v.village_name,
         ST_X(ll.g), ST_Y(ll.g), r.min_zoom, r.label_min_zoom
  FROM ranked r
  CROSS JOIN LATERAL (SELECT ST_Transform(r.rep_point, 4326) AS g) ll
  LEFT JOIN core.feature_type t ON t.code = r.type_code
  LEFT JOIN ref.village v ON v.village_code = r.village_code
  ORDER BY r.ord
$$;
COMMENT ON FUNCTION api.search_features(text, double precision, double precision, integer) IS
  '地圖搜尋（決策紀錄第 16 條）；後端 /api/search 呼叫，只回傳地圖上看得到的圖徵';

REVOKE ALL ON FUNCTION api.search_features(text, double precision, double precision, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.search_features(text, double precision, double precision, integer) TO fgis_app;
