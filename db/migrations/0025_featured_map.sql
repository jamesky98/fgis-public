-- 0025 精選地標的地圖模式（決策紀錄第 19 條補充，方案 B）
--
-- 後台地圖上看畫面內的精選地標，點地標直接加入、修改、移除：
--   admin.featured_in_view(西, 南, 東, 北, 筆數)  畫面範圍內的精選（含問題種類、分類設定的級數），附範圍內的總筆數
--   admin.landmark_brief(id)                        點到圖磚上的地標時取名稱、分類、目前的出現級與名稱級、是否已精選
--                                                   （圖磚只帶 id、分類與標註文字；只回地圖上看得到的地標）

SET LOCAL fgis.source = 'seed:0025';
SET LOCAL fgis.reason = '0025 精選地標的地圖模式（決策紀錄第 19 條補充）';

CREATE OR REPLACE FUNCTION admin.featured_in_view(
  p_west double precision, p_south double precision, p_east double precision, p_north double precision,
  p_limit integer DEFAULT 500
) RETURNS TABLE (
  feature_id bigint, name text, type_code text, type_name text, status text,
  min_zoom smallint, label_min_zoom smallint, default_min_zoom smallint, default_label_min_zoom smallint,
  reason text, issue text, lon double precision, lat double precision, total bigint
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH box AS (
    SELECT ST_Transform(ST_MakeEnvelope(p_west, p_south, p_east, p_north, 4326), 3826) AS g
  )
  SELECT x.feature_id, x.name, x.type_code, x.type_name, x.status,
         x.min_zoom, x.label_min_zoom, x.default_min_zoom, x.default_label_min_zoom, x.reason, x.issue,
         ST_X(ST_Transform(x.rep_point, 4326)), ST_Y(ST_Transform(x.rep_point, 4326)), count(*) OVER ()
  FROM admin.v_featured x, box
  WHERE x.rep_point && box.g
  ORDER BY COALESCE(x.min_zoom, x.default_min_zoom), x.feature_id
  LIMIT least(greatest(COALESCE(p_limit, 500), 1), 2000)
$$;

CREATE OR REPLACE FUNCTION admin.landmark_brief(p_id bigint)
RETURNS TABLE (feature_id bigint, name text, type_name text, min_zoom smallint, label_min_zoom smallint, featured boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT lp.id, lp.name, t.name_zh, lp.min_zoom, lp.label_min_zoom, lp.is_featured
  FROM pub.landmark_point lp
  LEFT JOIN core.feature_type t ON t.code = lp.type_code
  WHERE lp.id = p_id
$$;

REVOKE ALL ON FUNCTION admin.featured_in_view(double precision, double precision, double precision, double precision, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.landmark_brief(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.featured_in_view(double precision, double precision, double precision, double precision, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.landmark_brief(bigint) TO fgis_app;
