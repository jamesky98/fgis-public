-- 0118 機敏的讀取隔離（開發期程第 7 項 P3；決策紀錄第 44 條第 14 節；使用者決定 P2、P3 一起上線）
--
-- 原則：公開的路徑完全不含機敏圖徵，受限欄位沒有值。看得到哪些由連線設定 fgis.sens_scope 決定（core.sens_scope()）：
--   沒設（預設）：只有公開的；'all'：全部，並看得到受限欄位（後端替有 view_r 的請求在交易裡設）；
--   'sensitive'：只有機敏的（機敏圖磚 pub.tile_r_* 用）。預設是「只有公開的」：漏改的路徑一律看不到機敏。
-- 不在 core.v_visible_feature 過濾：編輯的資料規則（edit.check_*、core.is_building）也讀它，規則要看得到全部。
--
-- 1. 依設定過濾的 view：core.v_feature_scoped、core.v_visible_scoped、core.v_feature_class_scoped（受限欄位的值拿掉）、
--    core.v_type_attr_def_scoped（受限欄位不列），與 core.path_attr_defs_scoped、core.feature_attrs_scoped。
-- 2. 12 個圖徵的 pub view 搬到 core.pubsrc_*，pub 裡同名的 view 從它選並依設定過濾（建物的結構、地上樓層受限時給空值）。
--    Martin、GeoServer、圖磚函式都用名稱引用，不用改。之後要改 pub view 的定義：改 core.pubsrc_*（CLAUDE.md 對照表）。
-- 3. 機敏圖磚 pub.tile_r_<來源>：同一套 tile.tile_*，SET fgis.sens_scope = 'sensitive'；不預先做好（nginx /tiles-r/ 要 view_r）。
-- 4. api 函式改讀第 1 點的 view（以定義的文字代換，同一個交易裡重建）；冒煙測試第 307 項擋之後有人照抄舊定義。
--
-- 冒煙測試第 306～309 項；改壞開關 sens_pub_open、sens_api_open、sens_attr_open、sens_tile_r_all。

SET LOCAL fgis.source = 'seed:0118';
SET LOCAL fgis.reason = '0118 機敏的讀取隔離（決策紀錄第 44 條 P3）';

-- ============================================================
-- 1. 看得到哪些
-- ============================================================
-- 不帶 SET 子句：才能展開成 current_setting()。帶 SET 的函式不會展開，每一列各呼叫一次（2026-11-26 實測建物 30 萬筆 1.8 → 5.7 秒）
CREATE OR REPLACE FUNCTION core.sens_scope() RETURNS text
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT COALESCE(pg_catalog.current_setting('fgis.sens_scope', true), '')
$$;
COMMENT ON FUNCTION core.sens_scope() IS
  '看得到哪些圖徵（0118）：空字串＝只有公開的（預設）、all＝全部與受限欄位、sensitive＝只有機敏的（機敏圖磚）';
GRANT EXECUTE ON FUNCTION core.sens_scope() TO PUBLIC;

-- 圖徵 id 這次看不看得到（寫成 view 裡的條件，表以 view 擁有者的權限讀；Martin、GeoServer 不用另外授權）
-- 條件寫成關聯的 EXISTS，放在 OR 的一邊：規劃器同時準備「雜湊一次」與「逐列以主鍵查」兩種做法，依 core.feature_sensitive 的大小選。
-- 2026-11-26 實測過三種不能用的寫法：
--   1. CASE 裡的 EXISTS，加上 core.sens_scope() 帶 SET（每一列呼叫一次函式）：搜尋 0.55 → 2.3 秒；
--   2. OR 裡的不相關 IN：平常雜湊一次很快，但 core.feature_sensitive 一大（大分類設成機敏，30 萬筆）規劃器估雜湊放不下，
--      退化成每一列掃一次整張表：冒煙測試第 307 項的搜尋跑滿 15 分鐘被中止；
--   3. 三段 UNION ALL（all／只看機敏／只看公開）：外面「以 id 連進來」的條件推不進 view，要先把整個 view 算出來，
--      搜尋「中路」0.5 → 34 秒、外框 17 ms → 6.4 秒。
CREATE FUNCTION pg_temp.sens_where(p_id text) RETURNS text LANGUAGE sql IMMUTABLE AS $f$
  SELECT format($q$ WHERE core.sens_scope() = 'all'
   OR (core.sens_scope() = 'sensitive') = EXISTS (SELECT 1 FROM core.feature_sensitive x WHERE x.feature_id = %s)$q$, p_id)
$f$;
-- 受限欄位的鍵（core.feature_class.attrs、core.v_visible_feature.primary_attrs 的鍵是欄位編號）
CREATE OR REPLACE VIEW core.v_restricted_attr_keys AS
SELECT d.id::text AS k FROM core.type_attr_def d WHERE d.restricted;
REVOKE ALL ON core.v_restricted_attr_keys FROM PUBLIC;

DO $$ BEGIN
  EXECUTE 'CREATE OR REPLACE VIEW core.v_feature_scoped AS ' || 'SELECT f.* FROM core.feature f' || pg_temp.sens_where('f.id');   -- 改壞開關 sens_api_open
END $$;
REVOKE ALL ON core.v_feature_scoped FROM PUBLIC;
COMMENT ON VIEW core.v_feature_scoped IS 'core.feature 依 core.sens_scope() 過濾（0118）：api 函式讀這個，不直接讀 core.feature';

-- 欄位照原表（用目錄組出欄位清單，原表加欄位後重跑這段就好）；只換 attrs
DO $$
DECLARE cols text;
BEGIN
  SELECT string_agg(CASE WHEN a.attname = 'attrs'
                         THEN 'CASE WHEN core.sens_scope() = ''all'' THEN c.attrs ELSE c.attrs - ARRAY(SELECT k FROM core.v_restricted_attr_keys) END AS attrs'
                         ELSE format('c.%I', a.attname) END, ', ' ORDER BY a.attnum)
  INTO cols FROM pg_attribute a WHERE a.attrelid = 'core.feature_class'::regclass AND a.attnum > 0 AND NOT a.attisdropped;
  EXECUTE 'CREATE OR REPLACE VIEW core.v_feature_class_scoped AS ' || 'SELECT ' || cols || ' FROM core.feature_class c' || pg_temp.sens_where('c.feature_id');

  SELECT string_agg(CASE WHEN a.attname = 'primary_attrs'
                         THEN 'CASE WHEN core.sens_scope() = ''all'' THEN v.primary_attrs ELSE v.primary_attrs - ARRAY(SELECT k FROM core.v_restricted_attr_keys) END AS primary_attrs'
                         ELSE format('v.%I', a.attname) END, ', ' ORDER BY a.attnum)
  INTO cols FROM pg_attribute a WHERE a.attrelid = 'core.v_visible_feature'::regclass AND a.attnum > 0 AND NOT a.attisdropped;
  EXECUTE 'CREATE OR REPLACE VIEW core.v_visible_scoped AS ' || 'SELECT ' || cols || ' FROM core.v_visible_feature v' || pg_temp.sens_where('v.id');
END $$;
REVOKE ALL ON core.v_feature_class_scoped, core.v_visible_scoped FROM PUBLIC;
COMMENT ON VIEW core.v_feature_class_scoped IS 'core.feature_class 依 core.sens_scope() 過濾、受限欄位的值拿掉（0118）';
COMMENT ON VIEW core.v_visible_scoped IS 'core.v_visible_feature 依 core.sens_scope() 過濾、受限欄位的值拿掉（0118）：規則仍讀 core.v_visible_feature';

CREATE OR REPLACE VIEW core.v_type_attr_def_scoped AS
SELECT d.* FROM core.type_attr_def d WHERE core.sens_scope() = 'all' OR NOT d.restricted;   -- 改壞開關 sens_attr_open
REVOKE ALL ON core.v_type_attr_def_scoped FROM PUBLIC;
COMMENT ON VIEW core.v_type_attr_def_scoped IS '屬性欄位定義：沒有 all 時不列受限欄位（0118）';

-- 欄位定義與屬性 JSON：沒有 all 時拿掉受限欄位（元素有 id 鍵）
CREATE OR REPLACE FUNCTION core.drop_restricted(p jsonb) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT CASE WHEN core.sens_scope() = 'all' OR p IS NULL OR jsonb_typeof(p) <> 'array' THEN p
              ELSE COALESCE((SELECT jsonb_agg(e ORDER BY o) FROM jsonb_array_elements(p) WITH ORDINALITY x (e, o)
                             WHERE NOT EXISTS (SELECT 1 FROM core.type_attr_def d WHERE d.restricted AND d.id::text = e ->> 'id')), '[]') END
$$;
REVOKE ALL ON FUNCTION core.drop_restricted(jsonb) FROM PUBLIC;

CREATE OR REPLACE FUNCTION core.path_attr_defs_scoped(p_code text) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT core.drop_restricted(core.path_attr_defs(p_code))
$$;
REVOKE ALL ON FUNCTION core.path_attr_defs_scoped(text) FROM PUBLIC;

CREATE OR REPLACE FUNCTION core.feature_attrs_scoped(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(c || jsonb_build_object('fields', core.drop_restricted(c -> 'fields')) ORDER BY o), '[]')
  FROM jsonb_array_elements(core.feature_attrs(p_id)) WITH ORDINALITY x (c, o)
$$;
REVOKE ALL ON FUNCTION core.feature_attrs_scoped(bigint) FROM PUBLIC;

-- ============================================================
-- 2. pub 的圖徵 view：本體搬到 core.pubsrc_*，pub 留同名的過濾外殼
-- ============================================================
DO $$
DECLARE v text; cols text; grants record; cmt text;
  views text[] := ARRAY['building_part', 'building', 'landmark_point', 'landmark_area', 'transport_area', 'transport_line',
                        'transport_single', 'water_area', 'water_line', 'water_single', 'extra_feature', 'feature_name_en'];
BEGIN
  -- 先全部搬走（view 之間以物件編號互相引用，搬了照樣接得上）
  FOREACH v IN ARRAY views LOOP
    IF to_regclass('core.pubsrc_' || v) IS NULL THEN
      EXECUTE format('ALTER VIEW pub.%I SET SCHEMA core', v);
      EXECUTE format('ALTER VIEW core.%I RENAME TO %I', v, 'pubsrc_' || v);
    END IF;
  END LOOP;
  FOREACH v IN ARRAY views LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = format('core.%I', 'pubsrc_' || v)::regclass AND attname = 'id' AND NOT attisdropped) THEN
      RAISE EXCEPTION 'core.pubsrc_% 沒有 id 欄位', v;
    END IF;
    SELECT string_agg(CASE
             WHEN v IN ('building_part', 'building') AND a.attname IN ('structure', 'floors_above') THEN
               format($c$CASE WHEN core.sens_scope() = 'all' OR NOT EXISTS (SELECT 1 FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = %L AND d.restricted) THEN s.%I END AS %I$c$,
                      a.attname, a.attname, a.attname)
             ELSE format('s.%I', a.attname) END, ', ' ORDER BY a.attnum)
    INTO cols FROM pg_attribute a WHERE a.attrelid = format('core.%I', 'pubsrc_' || v)::regclass AND a.attnum > 0 AND NOT a.attisdropped;
    EXECUTE format('CREATE OR REPLACE VIEW pub.%I AS ', v) || format('SELECT %s FROM core.%I s', cols, 'pubsrc_' || v) || pg_temp.sens_where('s.id');
    -- 權限與註解照搬（GeoServer、Martin、後端原本讀得到的照樣讀得到）
    FOR grants IN SELECT grantee, privilege_type FROM information_schema.role_table_grants
                  WHERE table_schema = 'core' AND table_name = 'pubsrc_' || v AND grantee <> current_user LOOP
      EXECUTE format('GRANT %s ON pub.%I TO %I', grants.privilege_type, v, grants.grantee);
    END LOOP;
    SELECT obj_description(format('core.%I', 'pubsrc_' || v)::regclass, 'pg_class') INTO cmt;
    EXECUTE format('COMMENT ON VIEW pub.%I IS %L', v,
                   '機敏過濾的外殼（0118）：本體在 core.pubsrc_' || v || '，要改定義改那裡。' || COALESCE(' 原註解：' || cmt, ''));
    EXECUTE format('REVOKE ALL ON core.%I FROM PUBLIC', 'pubsrc_' || v);
  END LOOP;
END $$;

-- ============================================================
-- 3. 機敏圖磚：同一套 tile.tile_*，只看機敏的；不預先做好
-- ============================================================
DO $do$
DECLARE s text; cmt text;
BEGIN
  FOREACH s IN ARRAY tile.sources() LOOP
    EXECUTE format($w$
CREATE OR REPLACE FUNCTION pub.%1$I(z integer, x integer, y integer) RETURNS bytea
LANGUAGE sql STABLE PARALLEL SAFE SET jit = off SET fgis.sens_scope = 'sensitive' AS $f$
  SELECT tile.%2$I(z, x, y)   -- 改壞開關 sens_tile_r_all
$f$$w$, 'tile_r_' || s, 'tile_' || s);
    SELECT obj_description(format('tile.%I(integer, integer, integer)', 'tile_' || s)::regprocedure, 'pg_proc') INTO cmt;
    EXECUTE format('COMMENT ON FUNCTION pub.%I(integer, integer, integer) IS %L', 'tile_r_' || s, cmt);
    EXECUTE format('REVOKE ALL ON FUNCTION pub.%I(integer, integer, integer) FROM PUBLIC', 'tile_r_' || s);
    EXECUTE format('GRANT EXECUTE ON FUNCTION pub.%I(integer, integer, integer) TO martin_ro', 'tile_r_' || s);
  END LOOP;
END $do$;

-- ============================================================
-- 4. api 函式改讀依設定過濾的 view（定義的文字代換後重建；權限、註解不變）
-- ============================================================
DO $$
DECLARE r record; def text; nd text;
BEGIN
  FOR r IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'api' AND p.prokind = 'f' LOOP
    def := pg_get_functiondef(r.oid);
    nd := def;
    nd := regexp_replace(nd, 'core\.v_visible_feature(?![_a-z0-9])', 'core.v_visible_scoped', 'g');
    nd := regexp_replace(nd, 'core\.feature_class(?![_a-z0-9])', 'core.v_feature_class_scoped', 'g');
    nd := regexp_replace(nd, 'core\.feature(?![_a-z0-9])', 'core.v_feature_scoped', 'g');
    nd := regexp_replace(nd, 'core\.type_attr_def(?![_a-z0-9])', 'core.v_type_attr_def_scoped', 'g');
    nd := regexp_replace(nd, 'core\.path_attr_defs\(', 'core.path_attr_defs_scoped(', 'g');
    nd := regexp_replace(nd, 'core\.feature_attrs\(', 'core.feature_attrs_scoped(', 'g');
    IF nd <> def THEN
      EXECUTE nd;
    END IF;
  END LOOP;
END $$;
