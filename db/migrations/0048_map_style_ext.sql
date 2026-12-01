-- 0048 樣式擴充（決策紀錄第 19 條 2026-10-23 補充「樣式擴充」、第 23 條「樣式」）
--
-- 使用者要求（待修項目，2026-10-20）與決定（2026-10-23）：
--   1. 點的圖示可以上傳 SVG：存資料庫（core.map_icon，後台上傳、重新整理就生效，不用部署）；當單色圖示，用前景色上色
--   2. 點樣式的前景色＝圖示色（color，原有）、背景色＝圖示外框色（outline，新增）；另加圖示大小（size）
--   3. 面（與線）的外框線樣式：實線、虛線、點線、一長一短（dash）；填充透明度（fillOpacity）
--   第 23 條（2026-10-22 定案）：中心線用細虛線＋下層白實線（casing：下層寬線）；水系中心線的流向箭頭（arrow，只有線樣式）
-- 做法：
--   - core.map_style_valid 放寬：認得的欄位多了上面幾個，仍然「不認得的欄位存不進去」
--   - core.map_icon：圖示表（代碼、名稱、SVG）。SVG 由後端先清理（只留圖形元素、拿掉程式與外部連結），
--     資料庫再擋一次（core.map_icon_svg_ok）：直接改 SQL 也存不進帶程式碼的 SVG
--   - 點樣式的圖示寫成 svg:<圖示代碼>；樣式指到不存在的圖示、刪掉還有樣式在用的圖示，都由觸發器擋（CHECK 不能查別的表）
--   - api.map_style 一併回傳圖示（版本標記涵蓋樣式與圖示：換了圖示，瀏覽器重新下載）
--   - 後台：admin.icons／save_icon／delete_icon
-- 樣式與圖示都只影響前端怎麼畫，不必重產圖磚、不清圖磚快取（同 0030）。

SET LOCAL fgis.source = 'seed:0048';
SET LOCAL fgis.reason = '0048 樣式擴充：線型、填充透明度、雙線、流向箭頭、SVG 圖示（決策紀錄第 19 條補充、第 23 條）';

-- ============================================================
-- 1. 樣式內容的檢查
-- ============================================================
CREATE OR REPLACE FUNCTION core.style_hex_ok(v jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_typeof(v) = 'string' AND v #>> '{}' ~ '^#[0-9a-fA-F]{6}$', false)
$$;

CREATE OR REPLACE FUNCTION core.style_num_ok(v jsonb, lo numeric, hi numeric) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_typeof(v) = 'number' AND (v #>> '{}')::numeric BETWEEN lo AND hi, false)
$$;

-- 欄位（2026-10-23 起）：
--   fill／line：fill、fillOpacity（0～1）、stroke、strokeWidth（0～10）、dash（solid／dash／dot／dashdot）、
--              casing（下層寬線：color 必填、width 0～20）；line 另可有 arrow（流向箭頭：color 必填、halo、size 8～30、
--              spacing 40～400 px、offset -20～20 px）。fill 種類一定要有 fill，line 一定要有 stroke
--   symbol：icon（dot／star／building，或 svg:<圖示代碼>）、color（圖示色）、outline（圖示外框色）、size（圖示大小 8～40 px）、
--           text（color 必填、halo、size 8～24）
CREATE OR REPLACE FUNCTION core.map_style_valid(p_kind text, p_style jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, pg_temp AS $$
  -- 整個包 COALESCE：空物件時 bool_and 是 NULL，CHECK 遇到 NULL 會當成通過
  SELECT COALESCE(CASE
    WHEN p_style IS NULL OR jsonb_typeof(p_style) <> 'object' THEN false
    WHEN p_kind IN ('fill', 'line') THEN
      (SELECT bool_and(k IN ('fill', 'fillOpacity', 'stroke', 'strokeWidth', 'dash', 'casing')
                       OR (p_kind = 'line' AND k = 'arrow')) FROM jsonb_object_keys(p_style) k)
      AND (NOT p_style ? 'fill' OR core.style_hex_ok(p_style -> 'fill'))
      AND (NOT p_style ? 'fillOpacity' OR core.style_num_ok(p_style -> 'fillOpacity', 0, 1))
      AND (NOT p_style ? 'stroke' OR core.style_hex_ok(p_style -> 'stroke'))
      AND (NOT p_style ? 'strokeWidth' OR core.style_num_ok(p_style -> 'strokeWidth', 0, 10))
      AND (NOT p_style ? 'dash' OR p_style ->> 'dash' IN ('solid', 'dash', 'dot', 'dashdot'))
      AND (NOT p_style ? 'casing' OR (
            jsonb_typeof(p_style -> 'casing') = 'object'
            AND (SELECT COALESCE(bool_and(k IN ('color', 'width')), true) FROM jsonb_object_keys(p_style -> 'casing') k)
            AND core.style_hex_ok(p_style #> '{casing,color}')
            AND (NOT (p_style -> 'casing') ? 'width' OR core.style_num_ok(p_style #> '{casing,width}', 0, 20))))
      AND (NOT p_style ? 'arrow' OR (
            jsonb_typeof(p_style -> 'arrow') = 'object'
            AND (SELECT COALESCE(bool_and(k IN ('color', 'halo', 'size', 'spacing', 'offset')), true) FROM jsonb_object_keys(p_style -> 'arrow') k)
            AND core.style_hex_ok(p_style #> '{arrow,color}')
            AND (NOT (p_style -> 'arrow') ? 'halo' OR core.style_hex_ok(p_style #> '{arrow,halo}'))
            AND (NOT (p_style -> 'arrow') ? 'size' OR core.style_num_ok(p_style #> '{arrow,size}', 8, 30))
            AND (NOT (p_style -> 'arrow') ? 'spacing' OR core.style_num_ok(p_style #> '{arrow,spacing}', 40, 400))
            AND (NOT (p_style -> 'arrow') ? 'offset' OR core.style_num_ok(p_style #> '{arrow,offset}', -20, 20))))
      AND (p_kind <> 'fill' OR p_style ? 'fill')
      AND (p_kind <> 'line' OR p_style ? 'stroke')
    WHEN p_kind = 'symbol' THEN
      (SELECT bool_and(k IN ('icon', 'color', 'outline', 'size', 'text')) FROM jsonb_object_keys(p_style) k)
      AND (p_style ->> 'icon' IN ('dot', 'star', 'building') OR p_style ->> 'icon' ~ '^svg:[a-z0-9_]+(\.[a-z0-9_]+)*$')
      AND core.style_hex_ok(p_style -> 'color')
      AND (NOT p_style ? 'outline' OR core.style_hex_ok(p_style -> 'outline'))
      AND (NOT p_style ? 'size' OR core.style_num_ok(p_style -> 'size', 8, 40))
      AND (NOT p_style ? 'text' OR (
            jsonb_typeof(p_style -> 'text') = 'object'
            AND (SELECT COALESCE(bool_and(k IN ('color', 'halo', 'size')), true) FROM jsonb_object_keys(p_style -> 'text') k)
            AND core.style_hex_ok(p_style #> '{text,color}')
            AND (NOT (p_style -> 'text') ? 'halo' OR core.style_hex_ok(p_style #> '{text,halo}'))
            AND (NOT (p_style -> 'text') ? 'size' OR core.style_num_ok(p_style #> '{text,size}', 8, 24))))
    ELSE false
  END, false)
$$;

-- 既有樣式都要通過新的檢查（只放寬，理論上不會有不合格的；有的話中止，不要靜靜換掉）
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(style_key, '、') INTO bad FROM core.map_style WHERE NOT COALESCE(core.map_style_valid(kind, style), false);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '既有的樣式不符合 core.map_style_valid：%', bad;
  END IF;
END $$;

-- ============================================================
-- 2. 圖示表
-- ============================================================
-- SVG 的最後防線（後端已經清理過，這裡擋「直接改 SQL」或後端漏掉的）：
-- <svg 開頭、</svg> 結尾、20 KB 以內；不能有程式（script、事件屬性、javascript:）、外部或內部參照（href、url(、@import）、
-- 內嵌文件（foreignObject、iframe、image、use）、DTD／實體宣告
CREATE OR REPLACE FUNCTION core.map_icon_svg_ok(p_svg text) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(
    length(p_svg) BETWEEN 20 AND 20000
    AND btrim(p_svg) ~* '^<svg[\s>]' AND btrim(p_svg) ~* '</svg>$'
    AND p_svg !~* '<\s*(script|foreignobject|iframe|image|use|style|a)[\s>/]'
    AND p_svg !~* '<!(doctype|entity|\[cdata)'
    AND p_svg !~* '\son[a-z]+\s*='
    AND p_svg !~* '(href|javascript:|url\(|@import)',
  false)
$$;

CREATE TABLE IF NOT EXISTS core.map_icon (
  icon_key   text PRIMARY KEY CONSTRAINT map_icon_key_format CHECK (icon_key ~ '^[a-z0-9_]+(\.[a-z0-9_]+)*$' AND length(icon_key) <= 40),
  name_zh    text NOT NULL CONSTRAINT map_icon_name CHECK (length(btrim(name_zh)) BETWEEN 1 AND 50),
  svg        text NOT NULL CONSTRAINT map_icon_svg_ok CHECK (core.map_icon_svg_ok(svg)),
  version    integer NOT NULL DEFAULT 1,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text
);
COMMENT ON TABLE core.map_icon IS '地圖的點圖示（SVG，單色：前端以樣式的 color 上色；0048）。樣式以 svg:<icon_key> 引用';

DROP TRIGGER IF EXISTS t10_touch ON core.map_icon;
CREATE TRIGGER t10_touch BEFORE INSERT OR UPDATE ON core.map_icon
  FOR EACH ROW EXECUTE FUNCTION core.trg_touch_style();
DROP TRIGGER IF EXISTS t90_change_log ON core.map_icon;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.map_icon
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('icon_key');

-- 樣式指到的圖示要存在；還有樣式在用的圖示不能刪、不能改代碼（CHECK 不能查別的表，用觸發器）
CREATE OR REPLACE FUNCTION core.trg_map_style_icon() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE k text;
BEGIN
  IF TG_TABLE_NAME = 'map_style' THEN
    k := substr(NEW.style ->> 'icon', 5);
    IF NEW.kind = 'symbol' AND NEW.style ->> 'icon' LIKE 'svg:%' AND NOT EXISTS (SELECT 1 FROM core.map_icon WHERE icon_key = k) THEN
      RAISE EXCEPTION '樣式 % 指到不存在的圖示：%', NEW.style_key, k USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  -- map_icon 的刪除或改代碼
  SELECT string_agg(style_key, '、' ORDER BY style_key) INTO k FROM core.map_style
  WHERE kind = 'symbol' AND style ->> 'icon' = 'svg:' || OLD.icon_key;
  IF k IS NOT NULL AND (TG_OP = 'DELETE' OR NEW.icon_key IS DISTINCT FROM OLD.icon_key) THEN
    RAISE EXCEPTION '圖示 % 還有樣式在用（%），不能刪或改代碼', OLD.icon_key, k USING ERRCODE = 'check_violation';
  END IF;
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS t20_icon_exists ON core.map_style;
CREATE TRIGGER t20_icon_exists BEFORE INSERT OR UPDATE ON core.map_style
  FOR EACH ROW EXECUTE FUNCTION core.trg_map_style_icon();
DROP TRIGGER IF EXISTS t20_icon_in_use ON core.map_icon;
CREATE TRIGGER t20_icon_in_use BEFORE DELETE OR UPDATE OF icon_key ON core.map_icon
  FOR EACH ROW EXECUTE FUNCTION core.trg_map_style_icon();

-- ============================================================
-- 3. 前端讀的樣式表（公開；後端 /api/map-style）：加上圖示。版本標記涵蓋兩者
-- ============================================================
DROP FUNCTION IF EXISTS api.map_style();
CREATE FUNCTION api.map_style() RETURNS TABLE (styles jsonb, icons jsonb, etag text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  WITH s AS (
    SELECT jsonb_build_object(
      'styles', COALESCE((SELECT jsonb_object_agg(m.style_key, jsonb_build_object('kind', m.kind, 'style', m.style)) FROM core.map_style m), '{}'::jsonb),
      'icons', COALESCE((SELECT jsonb_object_agg(i.icon_key, i.svg) FROM core.map_icon i), '{}'::jsonb)) AS j
  )
  SELECT s.j -> 'styles', s.j -> 'icons', md5(s.j::text) FROM s
$$;
REVOKE ALL ON FUNCTION api.map_style() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.map_style() TO fgis_app;

-- ============================================================
-- 4. 後台
-- ============================================================
CREATE OR REPLACE FUNCTION admin._check_style(p_kind text, p_style jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT COALESCE(core.map_style_valid(p_kind, p_style), false) THEN
    RAISE EXCEPTION '樣式內容不正確：顏色要是 #rrggbb；線寬 0～10；填充透明度 0～1；線型只能是實線、虛線、點線、一長一短；字級 8～24；點的圖示只能是 dot、star、building 或上傳的圖示，圖示大小 8～40；流向箭頭只能用在線樣式；不能有其他欄位'
      USING ERRCODE = 'check_violation';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION admin.icons()
RETURNS TABLE (icon_key text, name_zh text, svg text, version integer, updated_at timestamptz, updated_by text, used_by text[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT i.icon_key, i.name_zh, i.svg, i.version, i.updated_at, i.updated_by,
         COALESCE((SELECT array_agg(m.style_key ORDER BY m.style_key) FROM core.map_style m
                   WHERE m.kind = 'symbol' AND m.style ->> 'icon' = 'svg:' || i.icon_key), '{}')
  FROM core.map_icon i
  ORDER BY i.icon_key
$$;

-- 新增或更新（代碼相同就更新名稱與 SVG，版本加一）；SVG 由後端清理過才傳進來
CREATE OR REPLACE FUNCTION admin.save_icon(p_key text, p_name text, p_svg text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF p_key IS NULL OR p_key !~ '^[a-z0-9_]+(\.[a-z0-9_]+)*$' OR length(p_key) > 40 THEN
    RAISE EXCEPTION '圖示代碼：小寫英數字與底線，以點分段，最長 40 字（例如 gas_station）' USING ERRCODE = 'check_violation';
  END IF;
  IF p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION '圖示名稱要 1～50 字' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT COALESCE(core.map_icon_svg_ok(p_svg), false) THEN
    RAISE EXCEPTION 'SVG 不能用：要是 20 KB 以內的單一 <svg>，不能有程式、連結或內嵌的圖片與文件' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO core.map_icon (icon_key, name_zh, svg) VALUES (p_key, btrim(p_name), p_svg)
  ON CONFLICT (icon_key) DO UPDATE SET name_zh = EXCLUDED.name_zh, svg = EXCLUDED.svg;
END $$;

CREATE OR REPLACE FUNCTION admin.delete_icon(p_key text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  DELETE FROM core.map_icon WHERE icon_key = p_key;   -- 還有樣式在用時由 t20_icon_in_use 擋下並說明
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個圖示：%', p_key USING ERRCODE = 'no_data_found';
  END IF;
END $$;

-- ============================================================
-- 5. 權限（新增的函式逐一收回 PUBLIC；CLAUDE.md 第一節「改權限」）
-- ============================================================
REVOKE ALL ON TABLE core.map_icon FROM PUBLIC;
REVOKE ALL ON FUNCTION core.style_hex_ok(jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.style_num_ok(jsonb, numeric, numeric) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.map_icon_svg_ok(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.trg_map_style_icon() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin._check_style(text, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.icons() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.save_icon(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.delete_icon(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.icons() TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.save_icon(text, text, text) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.delete_icon(text) TO fgis_app;
