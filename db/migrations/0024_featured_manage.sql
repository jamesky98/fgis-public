-- 0024 精選地標的管理：依行政區篩選、分頁、問題清單（決策紀錄第 19 條補充）
--
-- 使用者（2026-10-13）：精選地標之後可能成千上萬筆，0023 的 admin.featured() 一次列出全部不可行。
-- 改為：
--   admin.featured_areas()  各縣市、鄉鎮市區有幾筆精選、幾筆有問題（選地區用）
--   admin.featured_page()   依縣市／鄉鎮市區、名稱、問題種類篩選；排序；分頁（同時回傳總筆數）
--   admin.featured_issues() 問題清單的摘要：各種問題幾筆、哪些鄉鎮市區精選太多
-- 問題種類（每一筆）：
--   hidden     精選了但地圖上看不到（歇業、已合併、沒有代表點）
--   later      精選的級數比分類設定還晚：反而延後出現（多半是填錯）
--   no_effect  精選的級數與分類設定相同或沒填：這一筆精選沒有作用
-- 太擠（每一個鄉鎮市區）：精選超過系統參數 admin.featured_town_max 筆
--
-- 「分類設定的級數」與 pub.landmark_point（0009）同一個算法：出現級＝主點的覆寫或分類設定，名稱級＝分類設定。
-- 規則寫了兩處：冒煙測試第 133 項檢查兩邊一致（精選的級數蓋上去之後要等於 pub.landmark_point 的值）。

SET LOCAL fgis.source = 'seed:0024';
SET LOCAL fgis.reason = '0024 精選地標的管理：行政區篩選、分頁、問題清單（決策紀錄第 19 條補充）';

INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('admin.featured_town_max', 30, 1, 5000, '筆', 'system',
   '一個鄉鎮市區的精選地標超過這個數量時，列入問題清單（太擠；等「依密度決定出現級」定案後改用密度判斷）')
ON CONFLICT (key) DO NOTHING;

-- ============================================================
-- 1. 每一筆精選的現況：地區、分類設定的級數、問題種類（內部 view，不給後端直接讀）
-- ============================================================
CREATE OR REPLACE VIEW admin.v_featured AS
SELECT fl.feature_id, f.name, f.status, fc.type_code, t.name_zh AS type_name,
       left(f.village_code, 5) AS county_code, left(f.village_code, 8) AS town_code, f.village_code,
       fl.min_zoom, fl.label_min_zoom, fl.reason,
       -- 分類設定的級數（與 pub.landmark_point 的 COALESCE 去掉精選那一項相同）
       COALESCE(an.min_zoom, d.min_zoom) AS default_min_zoom,
       d.label_min_zoom                  AS default_label_min_zoom,
       f.rep_point,
       CASE
         WHEN NOT EXISTS (SELECT 1 FROM pub.landmark_point lp WHERE lp.id = fl.feature_id) THEN 'hidden'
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
-- 顯示用的分類與 pub.landmark_point 相同：主分類是地標類（LMK 之下）就用它，否則（地標性建物）用 LMK.BLDG
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = CASE WHEN fc.type_code = 'LMK' OR fc.type_code LIKE 'LMK.%' THEN fc.type_code ELSE 'LMK.BLDG' END;
REVOKE ALL ON admin.v_featured FROM PUBLIC;

-- 鄉鎮市區的名稱（ref.village 每個村里一列，取同一鄉鎮的任一列）
CREATE OR REPLACE VIEW admin.v_town AS
SELECT DISTINCT ON (left(v.village_code, 8))
       left(v.village_code, 5) AS county_code, v.county_name, left(v.village_code, 8) AS town_code, v.town_name
FROM ref.village v
ORDER BY left(v.village_code, 8), v.village_code;
REVOKE ALL ON admin.v_town FROM PUBLIC;

-- ============================================================
-- 2. 函式（以擁有者身分執行，只給後端）
-- ============================================================
CREATE OR REPLACE FUNCTION admin.featured_areas()
RETURNS TABLE (county_code text, county_name text, town_code text, town_name text, n bigint, n_issues bigint, crowded boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT tw.county_code, tw.county_name, tw.town_code, tw.town_name, count(*),
         count(*) FILTER (WHERE x.issue IS NOT NULL),
         count(*) > core.setting_value('admin.featured_town_max')
  FROM admin.v_featured x
  JOIN admin.v_town tw ON tw.town_code = x.town_code
  GROUP BY tw.county_code, tw.county_name, tw.town_code, tw.town_name
  ORDER BY tw.county_code, tw.town_code
$$;

-- 篩選：縣市、鄉鎮市區（代碼）、名稱（部分相符，與搜尋相同的正規化）、問題種類（any＝任何問題）；
-- 排序：zoom（出現級早的在前）、name、area；分頁：limit 1～200
CREATE OR REPLACE FUNCTION admin.featured_page(
  p_county text DEFAULT NULL, p_town text DEFAULT NULL, p_q text DEFAULT NULL, p_issue text DEFAULT NULL,
  p_sort text DEFAULT 'zoom', p_limit integer DEFAULT 50, p_offset integer DEFAULT 0
) RETURNS TABLE (
  feature_id bigint, name text, type_code text, type_name text, status text,
  county_name text, town_name text, min_zoom smallint, label_min_zoom smallint,
  default_min_zoom smallint, default_label_min_zoom smallint, reason text, issue text,
  lon double precision, lat double precision, total bigint
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH q AS (
    SELECT replace(replace(replace(core.search_norm(p_q), E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') AS pat
  ), hit AS (
    SELECT x.*, tw.county_name, tw.town_name, count(*) OVER () AS total
    FROM admin.v_featured x
    LEFT JOIN admin.v_town tw ON tw.town_code = x.town_code
    CROSS JOIN q
    WHERE (p_county IS NULL OR x.county_code = p_county)
      AND (p_town IS NULL OR x.town_code = p_town)
      AND (q.pat IS NULL OR q.pat = '' OR core.search_norm(x.name) LIKE '%' || q.pat || '%')
      AND (p_issue IS NULL OR (p_issue = 'any' AND x.issue IS NOT NULL) OR x.issue = p_issue)
  )
  SELECT h.feature_id, h.name, h.type_code, h.type_name, h.status, h.county_name, h.town_name,
         h.min_zoom, h.label_min_zoom, h.default_min_zoom, h.default_label_min_zoom, h.reason, h.issue,
         ST_X(ST_Transform(h.rep_point, 4326)), ST_Y(ST_Transform(h.rep_point, 4326)), h.total
  FROM hit h
  ORDER BY
    CASE WHEN p_sort = 'name' THEN h.name END,
    CASE WHEN p_sort = 'area' THEN h.town_code END,
    COALESCE(h.min_zoom, h.default_min_zoom), COALESCE(h.label_min_zoom, h.default_label_min_zoom), h.name, h.feature_id
  LIMIT least(greatest(COALESCE(p_limit, 50), 1), 200) OFFSET greatest(COALESCE(p_offset, 0), 0)
$$;

CREATE OR REPLACE FUNCTION admin.featured_issues()
RETURNS TABLE (kind text, n bigint, towns text[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT x.issue, count(*), NULL::text[] FROM admin.v_featured x WHERE x.issue IS NOT NULL GROUP BY x.issue
  UNION ALL
  SELECT 'crowded', count(*), array_agg(a.town_code ORDER BY a.n DESC)
  FROM admin.featured_areas() a WHERE a.crowded
  HAVING count(*) > 0
$$;

-- 0023 的 admin.featured() 一次列出全部：被 featured_page 取代
DROP FUNCTION IF EXISTS admin.featured();

REVOKE ALL ON FUNCTION admin.featured_areas() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.featured_page(text, text, text, text, text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.featured_issues() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.featured_areas() TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.featured_page(text, text, text, text, text, integer, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.featured_issues() TO fgis_app;
