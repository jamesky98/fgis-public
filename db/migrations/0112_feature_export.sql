-- 0112 系統圖徵匯出成檔案（開發期程第 12 項；決策紀錄第 43 條「系統圖徵匯出」，使用者 2026-11-25 決定）
--
-- 使用者決定：範圍有「篩選結果」與「目前畫面內全部」；欄位是基本資料＋分類屬性；編輯者以上（編輯頁）；
-- 一筆圖徵有好幾個形狀時照地圖圖層分開（每個圖層＋點線面一層，同一個編號出現在好幾層，靠編號對回來）。
-- 轉檔沿用向量檔輸出的後端（backend/src/vector/vectorExport.ts 的 exportVector）：這裡只負責選出圖徵與欄位。
--
-- 1. api.export_geoms_sql(條件, 角色)：要匯出的形狀（圖徵編號、角色、圖層、點線面、幾何）的查詢本文，下面兩支共用（不開給 fgis_app）。
--    - 條件 {scope: filter | view, cond: 篩選條件（格式同 api.filter_where）, bbox: [西, 南, 東, 北]（經緯度；view 必填）,
--      layers: ['圖層:點線面', …]（沒給＝全部）}。
--    - 哪些圖徵：api.filter_where（篩選工具同一套條件與權限；沒給條件＝使用中的全部，cond.statuses 可以選其他狀態）。
--    - 哪些形狀：那些圖徵的全部形狀；view 只要碰到畫面範圍的形狀。圖層照 core.shape_layer（編輯頁同一套）。
-- 2. api.export_count(條件, 角色)：各圖層的筆數，與符合的圖徵用到的分類屬性欄位（對話窗列出、Shapefile 改欄位名稱用）。
-- 3. api.export_features(條件, 角色)：要匯出的每一列（形狀一列）：幾何（3826 的 GeoJSON，小數 4 位）、基本資料、
--    分類屬性（{欄位編號: 值}，代碼型換成選項名稱）。最多回 limit 列（預設 50,001：多一列讓後端知道超過上限 50,000）。
-- 角色只接受 editor（使用者決定編輯者以上；後端也擋）。
--
-- 冒煙測試第 291～294 項；改壞開關 export_role_open、export_view_no_bbox、export_layer_filter_off、export_code_label_off。

SET LOCAL fgis.source = 'seed:0112';
SET LOCAL fgis.reason = '0112 系統圖徵匯出成檔案';

-- ============================================================
-- 1. 要匯出的形狀
-- ============================================================
CREATE OR REPLACE FUNCTION api.export_geoms_sql(p jsonb, p_role text) RETURNS text
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  v_scope  text := COALESCE(p ->> 'scope', '');
  v_bbox   jsonb := p -> 'bbox';
  v_layers text[];
  box      text := '';
  lay      text := '';
BEGIN
  IF p_role IS DISTINCT FROM 'editor' THEN   -- 改壞開關 export_role_open
    RAISE EXCEPTION '匯出系統圖徵要編輯者以上';
  END IF;
  IF v_scope NOT IN ('filter', 'view') THEN
    RAISE EXCEPTION '匯出的範圍只能是篩選結果或目前畫面';
  END IF;
  IF v_scope = 'view' THEN   -- 改壞開關 export_view_no_bbox
    IF jsonb_typeof(v_bbox) IS DISTINCT FROM 'array' OR jsonb_array_length(v_bbox) <> 4
       OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_bbox) x WHERE jsonb_typeof(x) <> 'number') THEN
      RAISE EXCEPTION '目前畫面的範圍不正確';
    END IF;
    -- 經緯度的範圍換成 3826 的外框（四個角都轉，取外框）
    -- 相連的兩段 E'…' 不能直接並排（第二段的 E 是語法錯誤，2026-11-25 NAS 試跑），用 || 接
    box := format(E'\n      AND g.geom && ST_Transform(ST_MakeEnvelope(%s, %s, %s, %s, 4326), 3826)'
                  || E'\n      AND ST_Intersects(g.geom, ST_Transform(ST_MakeEnvelope(%s, %s, %s, %s, 4326), 3826))',
                  (v_bbox ->> 0)::float8, (v_bbox ->> 1)::float8, (v_bbox ->> 2)::float8, (v_bbox ->> 3)::float8,
                  (v_bbox ->> 0)::float8, (v_bbox ->> 1)::float8, (v_bbox ->> 2)::float8, (v_bbox ->> 3)::float8);
  END IF;
  IF jsonb_typeof(p -> 'layers') = 'array' THEN   -- 改壞開關 export_layer_filter_off
    SELECT array_agg(x) INTO v_layers FROM jsonb_array_elements_text(p -> 'layers') x;
    lay := format(E'\n  AND x.layer || '':'' || x.dim = ANY (%L::text[])', COALESCE(v_layers, '{}'));
  END IF;
  RETURN format($q$
SELECT x.feature_id, x.role, x.layer, x.dim, x.geom FROM (
  SELECT fg.feature_id, fg.role,
         core.shape_layer(COALESCE(fg.type_code, pc.type_code), fg.role) AS layer,
         CASE ST_Dimension(g.geom) WHEN 0 THEN 'point' WHEN 1 THEN 'line' ELSE 'area' END AS dim,
         g.geom
  FROM core.feature_geom fg
  JOIN core.geom g ON g.id = fg.geom_id
  JOIN core.feature_class pc ON pc.feature_id = fg.feature_id AND pc.is_primary
  WHERE fg.feature_id IN (SELECT f.id %s)%s
) x
WHERE x.layer IS NOT NULL%s$q$,
    api.filter_where(COALESCE(p -> 'cond', '{}'), 'editor'), box, lay);
END
$$;
REVOKE ALL ON FUNCTION api.export_geoms_sql(jsonb, text) FROM PUBLIC;

-- ============================================================
-- 2. 各圖層的筆數與用到的分類屬性欄位
-- ============================================================
-- 回傳 {layers: [{key: '圖層:點線面', count}], total, features（圖徵數）, fields: [{id, name, dataType, ownerName}]}
CREATE OR REPLACE FUNCTION api.export_count(p jsonb, p_role text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  q   text := api.export_geoms_sql(p, p_role);
  out jsonb;
BEGIN
  EXECUTE format($q$
    WITH s AS (%s),
    lc AS (SELECT s.layer || ':' || s.dim AS key, count(*) AS n FROM s GROUP BY 1),
    ids AS (SELECT DISTINCT s.feature_id FROM s),
    used AS (
      SELECT DISTINCT k.key::integer AS id
      FROM ids JOIN core.feature_class fc ON fc.feature_id = ids.feature_id
      CROSS JOIN LATERAL jsonb_object_keys(fc.attrs) k(key)
      WHERE k.key ~ '^[0-9]+$')
    SELECT jsonb_build_object(
      'layers', COALESCE((SELECT jsonb_agg(jsonb_build_object('key', lc.key, 'count', lc.n) ORDER BY lc.key) FROM lc), '[]'),
      'total', COALESCE((SELECT sum(lc.n) FROM lc), 0),
      'features', (SELECT count(*) FROM ids),
      'fields', COALESCE((
        SELECT jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name_zh, 'dataType', d.data_type, 'ownerName', ot.name_zh)
                         ORDER BY ot.code, d.sort_order, d.id)
        FROM used JOIN core.type_attr_def d ON d.id = used.id JOIN core.feature_type ot ON ot.code = d.type_code), '[]'))$q$, q)
  INTO out;
  RETURN out;
END
$$;
REVOKE ALL ON FUNCTION api.export_count(jsonb, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.export_count(jsonb, text) TO fgis_app;

-- ============================================================
-- 3. 要匯出的每一列
-- ============================================================
-- 存在時間依精確度寫成「2020」「2020-05」「2020-05-01」；分類是整條路徑的名稱（地標 › 商店 › 便利商店）；
-- 分類屬性合併這一筆所有分類列的值（屬性存在分類列上，一條分類路徑一份），代碼型換成選項的名稱。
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
    SELECT s.feature_id, s.layer, s.dim, s.role, ST_AsGeoJSON(s.geom, 4),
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
