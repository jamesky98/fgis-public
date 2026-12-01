-- 0026 分類的狀態（使用中／整理中／已淘汰）、合併留下的舊名稱、不在地圖上顯示（決策紀錄第 19 條補充「後台第 2 階段」）
--
-- 使用者決定（2026-10-13）：不提供單獨的「停用」。整理分類用四種明確的動作：合併（舊名稱變成搜尋關鍵字）、
-- 拆分（整理中，移空後淘汰）、不在地圖上顯示（顯示設定，可還原）、刪除建錯的（沒有任何東西在用時）。
-- 這個 migration 改資料模型與用到它的地方；後台的管理函式在 0027。
--   1. core.feature_type.state：active 使用中／sorting 整理中／retired 已淘汰，取代 is_active（同一個規則不寫兩處）
--   2. core.feature_type_alias：合併時把舊分類的名稱掛到目的分類，搜尋分類名稱時一起比對
--   3. core.feature_type.map_hidden：這一類（含下層）不在地圖上顯示。用代碼前綴判斷上層（代碼含階層），不用遞迴 view：
--      pub.building 每個建物面都要判斷，遞迴 view 放進去會拖慢建物圖磚
--   4. 用到的地方：搜尋（整理中也比對、比對舊名稱）、編輯頁選項（整理中的列出但不能選）、
--      編輯時不能新設成不是使用中的分類、pub.landmark_point／landmark_area／building（不顯示的不畫；
--      不顯示的地標，它的建物面回來當一般建物）
-- 函式與 view 的本體從 0009、0005、0008、0017、0019、0022 原樣複製，只改標了 0026 的地方。
-- pub view 只改 WHERE，欄位不變（GeoServer 不用重設欄位）。

SET LOCAL fgis.source = 'seed:0026';
SET LOCAL fgis.reason = '0026 分類的狀態、舊名稱、不在地圖上顯示（決策紀錄第 19 條補充）';

-- ============================================================
-- 1. 資料表
-- ============================================================
ALTER TABLE core.feature_type ADD COLUMN IF NOT EXISTS state text NOT NULL DEFAULT 'active';
ALTER TABLE core.feature_type ADD COLUMN IF NOT EXISTS map_hidden boolean NOT NULL DEFAULT false;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'core' AND table_name = 'feature_type' AND column_name = 'is_active') THEN
    UPDATE core.feature_type SET state = CASE WHEN is_active THEN 'active' ELSE 'retired' END;
  END IF;
END $$;
ALTER TABLE core.feature_type DROP CONSTRAINT IF EXISTS feature_type_state_check;
ALTER TABLE core.feature_type ADD CONSTRAINT feature_type_state_check CHECK (state IN ('active', 'sorting', 'retired'));

CREATE TABLE IF NOT EXISTS core.feature_type_alias (
  type_code   text NOT NULL REFERENCES core.feature_type (code),
  name        text NOT NULL CHECK (btrim(name) <> ''),
  merged_from text,                      -- 從哪個分類合併過來（只記代碼；那個分類已淘汰）
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (type_code, name)
);
COMMENT ON TABLE core.feature_type_alias IS '分類的舊名稱（合併時留下）：搜尋分類名稱時一起比對（0026，決策紀錄第 19 條補充）';
DROP TRIGGER IF EXISTS t90_change_log ON core.feature_type_alias;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.feature_type_alias
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('type_code', 'name');
REVOKE ALL ON core.feature_type_alias FROM PUBLIC;

-- 這一類（含下層）在地圖上不顯示：自己或任何上層設了 map_hidden。代碼含階層，前綴比對即可（分類表只有幾十列）。
-- 放在 pub、以擁有者身分執行：pub view 裡呼叫的函式以「查詢的人」的權限執行（Martin、GeoServer 的帳號），
-- 它們只讀得到 pub，讀不到 core.feature_type。Martin 只發布 (z, x, y) 的圖磚函式，這個不會被發布
CREATE OR REPLACE FUNCTION pub.type_hidden(p_code text) RETURNS boolean
LANGUAGE sql STABLE PARALLEL SAFE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT EXISTS (
    SELECT 1 FROM core.feature_type h
    WHERE h.map_hidden AND (p_code = h.code OR left(p_code, length(h.code) + 1) = h.code || '.')
  )
$$;
REVOKE ALL ON FUNCTION pub.type_hidden(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION pub.type_hidden(text) TO martin_ro, geoserver_rw, fgis_app;

-- ============================================================
-- 2. 地圖（pub view：只改 WHERE）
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
  AND (vf.is_landmark OR bc.feature_id IS NOT NULL)
  AND NOT pub.type_hidden(CASE WHEN vf.is_landmark THEN vf.primary_type ELSE 'LMK.BLDG' END);

CREATE OR REPLACE VIEW pub.landmark_area AS
SELECT
  vf.id,
  g.id                                AS geom_id,
  vf.name,
  vf.primary_type                     AS type_code,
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
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = lf.role
WHERE NOT pub.type_hidden(vf.primary_type);

CREATE OR REPLACE VIEW pub.building AS
SELECT
  vf.id,
  vf.name,
  vf.primary_type                     AS type_code,
  vf.attrs ->> 'house_type'           AS house_type,
  vf.attrs ->> 'structure'            AS structure,
  CASE WHEN jsonb_typeof(vf.attrs -> 'floors_above') = 'number'
       THEN round((vf.attrs ->> 'floors_above')::numeric)::int END AS floors_above,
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
  (bc.feature_id IS NOT NULL)         AS has_landmark_point   -- 名稱由 landmark_point 標，建物面不標
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role = 'footprint'
JOIN core.geom g          ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = 'footprint'
LEFT JOIN core.feature_class bc ON bc.feature_id = vf.id AND bc.type_code = 'LMK.BLDG' AND NOT bc.is_primary
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
WHERE (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%')
  AND NOT EXISTS (SELECT 1 FROM core.v_landmark_face lf
                  WHERE lf.geom_id = g.id AND lf.role = 'footprint' AND NOT pub.type_hidden(lf.primary_type));

-- ============================================================
-- 3. 搜尋（0022 的本體；分類比對改 0026）
-- ============================================================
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
    -- 0026：整理中的分類也比對（拆分還沒移完的圖徵仍在它底下）；合併留下的舊名稱（core.feature_type_alias）也算，回傳比對到的名稱
    SELECT fc.feature_id, 7, s.name_zh, 'class'
    FROM (
      SELECT sub.code, m.name_zh
      FROM core.feature_type t
      CROSS JOIN p
      CROSS JOIN LATERAL (
        SELECT t.name_zh WHERE core.search_norm(t.name_zh) LIKE '%' || p.pat || '%'
        UNION ALL
        SELECT al.name FROM core.feature_type_alias al
        WHERE al.type_code = t.code AND core.search_norm(al.name) LIKE '%' || p.pat || '%'
        LIMIT 1
      ) m
      JOIN core.feature_type sub
        ON (sub.code = t.code OR left(sub.code, length(t.code) + 1) = t.code || '.')
      WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')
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
           -- 第 5～7 級（包含、別名包含、分類相符）併成一組、組內依距離（0022）；沒有 near 時距離都是 NULL，等於照舊依級數
           row_number() OVER (ORDER BY CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END,
                                       CASE WHEN p.near IS NOT NULL THEN vf.rep_point <-> p.near END NULLS LAST,
                                       b.tier, k.is_featured DESC, k.sort_key NULLS LAST, length(vf.name), b.fid) AS ord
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


-- ============================================================
-- 4. 編輯頁的選項與分類設定（0019、0017 的本體；改 0026）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),
                'selectable', t.state = 'active')
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code <> 'merged'),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;


CREATE OR REPLACE FUNCTION edit.set_classes(p_id bigint, p_primary text, p_extra text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  extra text[];
  bad   text;
BEGIN
  p_primary := NULLIF(btrim(p_primary), '');
  IF p_primary IS NULL THEN
    RAISE EXCEPTION '請選擇主分類';
  END IF;
  IF NOT (p_primary = 'LMK' OR p_primary LIKE 'LMK.%') THEN
    RAISE EXCEPTION '地標的主分類必須是地標類（收到 %）', p_primary;
  END IF;
  extra := COALESCE(string_to_array(edit.norm_types(p_extra, p_primary), ','), '{}');
  SELECT string_agg(c, '、') INTO bad FROM unnest(extra || p_primary) c
  WHERE NOT EXISTS (SELECT 1 FROM core.feature_type t WHERE t.code = c);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '分類代碼不存在：%', bad;
  END IF;
  -- 0026：整理中、已淘汰的分類不能新加給圖徵（這一筆原本就有的不算，照常存檔）
  SELECT string_agg(t.name_zh, '、') INTO bad
  FROM unnest(extra || p_primary) c
  JOIN core.feature_type t ON t.code = c AND t.state <> 'active'
  WHERE NOT EXISTS (SELECT 1 FROM core.feature_class fc WHERE fc.feature_id = p_id AND fc.type_code = c);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '分類「%」正在整理或已淘汰，請改選其他分類', bad;
  END IF;
  DELETE FROM core.feature_class WHERE feature_id = p_id AND type_code <> p_primary AND NOT (type_code = ANY (extra));
  UPDATE core.feature_class SET is_primary = false WHERE feature_id = p_id AND is_primary AND type_code <> p_primary;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (p_id, p_primary, true)
  ON CONFLICT (feature_id, type_code) DO UPDATE SET is_primary = true WHERE NOT core.feature_class.is_primary;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary)
  SELECT p_id, c, false FROM unnest(extra) c
  ON CONFLICT (feature_id, type_code) DO NOTHING;
END
$$;


-- ============================================================
-- 5. is_active 由 state 取代（上面的函式都已改讀 state）
-- ============================================================
ALTER TABLE core.feature_type DROP COLUMN IF EXISTS is_active;
