-- 0113 系統圖徵匯出：幾何不帶 crs（0112 部署後實測，使用者 2026-11-25 要求部署實測）
--
-- 症狀：匯出的 GeoJSON（TWD97 TM2）每個幾何裡多一個 "crs": {"type": "name", "properties": {"name": "EPSG:3826"}}。
-- 原因：ST_AsGeoJSON 的 options 預設是 8（非 EPSG:4326 的幾何附短的 CRS）；檔案層級已有 crs（後端轉檔加），幾何裡的是多餘的。
-- 做法：api.export_features 改用 ST_AsGeoJSON(geom, 4, 0)，其他照 0112。
-- 冒煙測試第 292 項加檢查；改壞開關 export_geojson_crs。

SET LOCAL fgis.source = 'seed:0113';
SET LOCAL fgis.reason = '0113 系統圖徵匯出的幾何不帶 crs';

CREATE OR REPLACE FUNCTION api.export_features(p jsonb, p_role text)
RETURNS TABLE (
  feature_id bigint, layer text, dim text, role text, geojson text,
  name text, short_name text, name_en text, type_code text, type_path text, status text,
  exist_from text, exist_to text, town text, village text, attrs jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  q   text := api.export_geoms_sql(p, p_role);
  lim integer := LEAST(GREATEST(COALESCE((p ->> 'limit')::integer, 50001), 1), 50001);
BEGIN
  RETURN QUERY EXECUTE format($q$
    WITH s AS (%s)
    SELECT s.feature_id, s.layer, s.dim, s.role, ST_AsGeoJSON(s.geom, 4, 0),   -- 0113：options 0＝不附 crs（預設 8 會在每個幾何裡附 EPSG:3826）
           f.name, sn.short_name, f.name_en, pc.type_code,
           (SELECT string_agg(t.name_zh, ' › ' ORDER BY a.depth DESC)
            FROM core.type_ancestor a JOIN core.feature_type t ON t.code = a.ancestor WHERE a.type_code = pc.type_code),
           st.name_zh,
           CASE f.exist_from_prec WHEN 'Y' THEN to_char(f.exist_from, 'YYYY') WHEN 'M' THEN to_char(f.exist_from, 'YYYY-MM')
                                  WHEN 'D' THEN to_char(f.exist_from, 'YYYY-MM-DD') END,
           CASE f.exist_to_prec WHEN 'Y' THEN to_char(f.exist_to, 'YYYY') WHEN 'M' THEN to_char(f.exist_to, 'YYYY-MM')
                                WHEN 'D' THEN to_char(f.exist_to, 'YYYY-MM-DD') END,
           v.town_name, v.village_name, av.attrs
    FROM s
    JOIN core.feature f ON f.id = s.feature_id
    JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
    JOIN ref.feature_status st ON st.code = f.status
    LEFT JOIN ref.village v ON v.village_code = f.village_code
    LEFT JOIN LATERAL (
      SELECT n.name AS short_name FROM core.feature_name n
      WHERE n.feature_id = f.id AND n.name_type = 'short' AND n.valid_to IS NULL
      ORDER BY n.id LIMIT 1
    ) sn ON true
    LEFT JOIN LATERAL (
      SELECT jsonb_object_agg(kv.key,
               CASE WHEN d.data_type = 'code'   -- 改壞開關 export_code_label_off
                    THEN COALESCE(to_jsonb(i.name_zh), kv.value) ELSE kv.value END) AS attrs
      FROM core.feature_class fc
      CROSS JOIN LATERAL jsonb_each(fc.attrs) kv
      JOIN core.type_attr_def d ON kv.key ~ '^[0-9]+$' AND d.id = kv.key::integer
      LEFT JOIN core.code_list_item i ON d.data_type = 'code' AND i.list_code = d.code_list AND i.code = kv.value #>> '{}'
      WHERE fc.feature_id = f.id AND jsonb_typeof(kv.value) <> 'null'
    ) av ON true
    ORDER BY s.layer, s.dim, s.feature_id, s.role
    LIMIT %s$q$, q, lim);
END
$$;
REVOKE ALL ON FUNCTION api.export_features(jsonb, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.export_features(jsonb, text) TO fgis_app;
