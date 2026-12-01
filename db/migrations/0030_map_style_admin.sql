-- 0030 後台第 3 階段：樣式由 API 提供、後台可改（決策紀錄第 19 條補充「後台第 3 階段」）
--
-- 使用者決定（2026-10-13）：樣式改由後端 /api/map-style 提供，拿掉靜態檔 map-style.json 與匯出腳本，只用 API。
--   1. core.map_style_valid(kind, style)：樣式內容的檢查（CHECK 用，直接改 SQL 也存不進壞樣式）
--        fill／line：fill、stroke 是 #rrggbb，strokeWidth 0～10；fill 種類一定要有 fill，line 一定要有 stroke
--        symbol：icon 只能 dot／star／building，color 是 #rrggbb；text 可有 color（必填）、halo、size（8～24）
--        不能有不認得的欄位（前端不會用到，打錯字也不會有人發現）
--   2. api.map_style()：前端讀的樣式表與版本標記（樣式內容的 md5；後端當 ETag）
--   3. admin.styles／set_style／add_style／delete_style／set_type_style：後台改樣式、新增、刪除（沒人用的）、分類選樣式
-- 樣式套用在前端（圖磚只帶 style_key），改了不必重產圖磚，也不用清圖磚快取；使用者重新整理就看到。

SET LOCAL fgis.source = 'seed:0030';
SET LOCAL fgis.reason = '0030 後台：樣式由 API 提供、後台可改（決策紀錄第 19 條補充）';

-- ============================================================
-- 1. 樣式內容的檢查
-- ============================================================
CREATE OR REPLACE FUNCTION core.map_style_valid(p_kind text, p_style jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, pg_temp AS $$
  -- 整個包 COALESCE：空物件時 bool_and 是 NULL，CHECK 遇到 NULL 會當成通過
  SELECT COALESCE(CASE
    WHEN p_style IS NULL OR jsonb_typeof(p_style) <> 'object' THEN false
    WHEN p_kind IN ('fill', 'line') THEN
      (SELECT bool_and(k IN ('fill', 'stroke', 'strokeWidth')) FROM jsonb_object_keys(p_style) k)
      AND (NOT p_style ? 'fill' OR (jsonb_typeof(p_style -> 'fill') = 'string' AND p_style ->> 'fill' ~ '^#[0-9a-fA-F]{6}$'))
      AND (NOT p_style ? 'stroke' OR (jsonb_typeof(p_style -> 'stroke') = 'string' AND p_style ->> 'stroke' ~ '^#[0-9a-fA-F]{6}$'))
      AND (NOT p_style ? 'strokeWidth' OR (jsonb_typeof(p_style -> 'strokeWidth') = 'number'
                                           AND (p_style ->> 'strokeWidth')::numeric BETWEEN 0 AND 10))
      AND (p_kind <> 'fill' OR p_style ? 'fill')
      AND (p_kind <> 'line' OR p_style ? 'stroke')
    WHEN p_kind = 'symbol' THEN
      (SELECT bool_and(k IN ('icon', 'color', 'text')) FROM jsonb_object_keys(p_style) k)
      AND p_style ->> 'icon' IN ('dot', 'star', 'building')
      AND jsonb_typeof(p_style -> 'color') = 'string' AND p_style ->> 'color' ~ '^#[0-9a-fA-F]{6}$'
      AND (NOT p_style ? 'text' OR (
            jsonb_typeof(p_style -> 'text') = 'object'
            AND (SELECT COALESCE(bool_and(k IN ('color', 'halo', 'size')), true) FROM jsonb_object_keys(p_style -> 'text') k)
            AND jsonb_typeof(p_style #> '{text,color}') = 'string' AND p_style #>> '{text,color}' ~ '^#[0-9a-fA-F]{6}$'
            AND (NOT (p_style -> 'text') ? 'halo' OR (jsonb_typeof(p_style #> '{text,halo}') = 'string'
                                                      AND p_style #>> '{text,halo}' ~ '^#[0-9a-fA-F]{6}$'))
            AND (NOT (p_style -> 'text') ? 'size' OR (jsonb_typeof(p_style #> '{text,size}') = 'number'
                                                      AND (p_style #>> '{text,size}')::numeric BETWEEN 8 AND 24))))
    ELSE false
  END, false)
$$;

-- 既有的樣式必須先通過，才加上限制（不通過就整個 migration 失敗，列出是哪一個）
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(style_key, '、') INTO bad FROM core.map_style WHERE NOT COALESCE(core.map_style_valid(kind, style), false);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '既有的樣式不符合 core.map_style_valid：%', bad;
  END IF;
END $$;
ALTER TABLE core.map_style DROP CONSTRAINT IF EXISTS map_style_valid;
ALTER TABLE core.map_style ADD CONSTRAINT map_style_valid CHECK (core.map_style_valid(kind, style));
ALTER TABLE core.map_style DROP CONSTRAINT IF EXISTS map_style_key_format;
ALTER TABLE core.map_style ADD CONSTRAINT map_style_key_format CHECK (style_key ~ '^[a-z0-9_]+(\.[a-z0-9_]+)*$' AND length(style_key) <= 40);

-- ============================================================
-- 2. 前端讀的樣式表（公開；後端 /api/map-style）
-- ============================================================
CREATE OR REPLACE FUNCTION api.map_style() RETURNS TABLE (styles jsonb, etag text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  WITH s AS (
    SELECT COALESCE(jsonb_object_agg(m.style_key, jsonb_build_object('kind', m.kind, 'style', m.style)), '{}'::jsonb) AS j
    FROM core.map_style m
  )
  SELECT s.j, md5(s.j::text) FROM s
$$;
REVOKE ALL ON FUNCTION api.map_style() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.map_style() TO fgis_app;

-- ============================================================
-- 3. 後台
-- ============================================================
CREATE OR REPLACE FUNCTION admin.styles()
RETURNS TABLE (style_key text, kind text, style jsonb, version integer, updated_at timestamptz, updated_by text, used_by jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT m.style_key, m.kind, m.style, m.version, m.updated_at, m.updated_by,
         COALESCE((SELECT jsonb_agg(jsonb_build_object('code', d.type_code, 'name', t.name_zh, 'role', d.role) ORDER BY d.type_code, d.role)
                   FROM core.feature_type_display d JOIN core.feature_type t ON t.code = d.type_code
                   WHERE d.style_key = m.style_key), '[]'::jsonb)
  FROM core.map_style m
  ORDER BY m.style_key
$$;

CREATE OR REPLACE FUNCTION admin._check_style(p_kind text, p_style jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT COALESCE(core.map_style_valid(p_kind, p_style), false) THEN
    RAISE EXCEPTION '樣式內容不正確：顏色要是 #rrggbb；線寬 0～10；字級 8～24；點的圖示只能是 dot、star、building；不能有其他欄位'
      USING ERRCODE = 'check_violation';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION admin.set_style(p_key text, p_style jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE k text;
BEGIN
  SELECT kind INTO k FROM core.map_style WHERE style_key = p_key FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個樣式：%', p_key USING ERRCODE = 'no_data_found';
  END IF;
  PERFORM admin._check_style(k, p_style);
  UPDATE core.map_style SET style = p_style WHERE style_key = p_key;
END $$;

CREATE OR REPLACE FUNCTION admin.add_style(p_key text, p_kind text, p_style jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF p_key IS NULL OR p_key !~ '^[a-z0-9_]+(\.[a-z0-9_]+)*$' OR length(p_key) > 40 THEN
    RAISE EXCEPTION '樣式代碼：小寫英數字與底線，以點分段，最長 40 字（例如 lmk.point.school）' USING ERRCODE = 'check_violation';
  END IF;
  IF p_kind NOT IN ('fill', 'line', 'symbol') THEN
    RAISE EXCEPTION '樣式種類只能是 fill、line、symbol' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM core.map_style WHERE style_key = p_key) THEN
    RAISE EXCEPTION '樣式代碼 % 已經有了', p_key USING ERRCODE = 'check_violation';
  END IF;
  PERFORM admin._check_style(p_kind, p_style);
  INSERT INTO core.map_style (style_key, kind, style) VALUES (p_key, p_kind, p_style);
END $$;

CREATE OR REPLACE FUNCTION admin.delete_style(p_key text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE users text;
BEGIN
  SELECT string_agg(DISTINCT t.name_zh, '、') INTO users
  FROM core.feature_type_display d JOIN core.feature_type t ON t.code = d.type_code WHERE d.style_key = p_key;
  IF users IS NOT NULL THEN
    RAISE EXCEPTION '樣式 % 還有分類在用（%），不能刪', p_key, users USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.map_style WHERE style_key = p_key;
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個樣式：%', p_key USING ERRCODE = 'no_data_found';
  END IF;
END $$;

-- 分類選樣式：點（anchor）用 symbol，範圍面（footprint、site）用 fill 或 line。
-- 沒有自己的顯示設定時，從沿用的那一層複製其餘欄位（同 0027 admin.set_type_display）
CREATE OR REPLACE FUNCTION admin.set_type_style(p_code text, p_role text, p_style_key text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code); d core.v_type_display_resolved; k text;
BEGIN
  SELECT * INTO d FROM core.v_type_display_resolved WHERE type_code = p_code AND role = p_role;
  IF NOT FOUND THEN
    RAISE EXCEPTION '「%」沒有「%」的顯示設定', t.name_zh, p_role USING ERRCODE = 'check_violation';
  END IF;
  SELECT kind INTO k FROM core.map_style WHERE style_key = p_style_key;
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個樣式：%', p_style_key USING ERRCODE = 'no_data_found';
  END IF;
  IF (p_role = 'anchor') <> (k = 'symbol') THEN
    RAISE EXCEPTION '樣式種類不合：點要用 symbol 樣式，範圍面要用 fill 或 line 樣式（% 是 %）', p_style_key, k
      USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO core.feature_type_display
    (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules)
  VALUES (p_code, p_role, d.tile_layer, d.min_zoom, d.max_zoom, d.sort_key, d.z_order, d.label_min_zoom, d.label_field, p_style_key, d.rules)
  ON CONFLICT (type_code, role) DO UPDATE SET style_key = EXCLUDED.style_key;
END $$;

-- 分類樹的顯示設定加上樣式代碼（後台分類分頁選樣式用）。本體從 0027 原樣複製，只加 styleKey
CREATE OR REPLACE FUNCTION admin.types()
RETURNS TABLE (
  code text, parent_code text, name_zh text, name_en text, state text, map_hidden boolean, hidden_by text,
  sort_order integer, note text, default_link text, allowed_geom text[], n_primary bigint, n_secondary bigint,
  n_mappings bigint, aliases text[], display jsonb
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  WITH cnt AS (
    SELECT fc.type_code, count(*) FILTER (WHERE fc.is_primary) AS n_primary, count(*) FILTER (WHERE NOT fc.is_primary) AS n_secondary
    FROM core.feature_class fc WHERE fc.type_code = 'LMK' OR fc.type_code LIKE 'LMK.%' GROUP BY fc.type_code
  )
  SELECT t.code, t.parent_code, t.name_zh, t.name_en, t.state, t.map_hidden,
         (SELECT h.code FROM core.feature_type h
          WHERE h.map_hidden AND h.code <> t.code AND left(t.code, length(h.code) + 1) = h.code || '.'
          ORDER BY length(h.code) LIMIT 1),
         t.sort_order, t.note, t.default_link, t.allowed_geom,
         COALESCE(c.n_primary, 0), COALESCE(c.n_secondary, 0),
         (SELECT count(*) FROM core.feature_type_mapping m WHERE m.feature_type_code = t.code),
         (SELECT array_agg(a.name ORDER BY a.name) FROM core.feature_type_alias a WHERE a.type_code = t.code),
         (SELECT jsonb_agg(jsonb_build_object(
                   'role', d.role, 'minZoom', d.min_zoom, 'maxZoom', d.max_zoom, 'labelMinZoom', d.label_min_zoom,
                   'sortKey', d.sort_key, 'definedAt', d.defined_at, 'own', d.defined_at = t.code,
                   'styleKey', d.style_key) ORDER BY d.role)
          FROM core.v_type_display_resolved d WHERE d.type_code = t.code)
  FROM core.feature_type t
  LEFT JOIN cnt c ON c.type_code = t.code
  WHERE t.code = 'LMK' OR t.code LIKE 'LMK.%'
  ORDER BY t.code
$$;

REVOKE ALL ON FUNCTION admin.styles() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin._check_style(text, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.set_style(text, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.add_style(text, text, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.delete_style(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.set_type_style(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.styles() TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.set_style(text, jsonb) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.add_style(text, text, jsonb) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.delete_style(text) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.set_type_style(text, text, text) TO fgis_app;
