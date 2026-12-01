-- 0119 機敏過濾改寫成反向連結（0118 的修正；決策紀錄第 44 條第 14 節、踩過的坑第五節）
--
-- 0118 的過濾條件是 core.sens_scope() = 'all' OR (core.sens_scope() = 'sensitive') = EXISTS (…)。規劃器看不懂這一整串，
-- 粗估會濾掉約 2/3 的列，連結順序跟著變差：33dc397 部署後搜尋「地標」1.2 → 1.7 s（門檻 1.5 s）。執行計畫：
--   分類比對原本以分類代碼走索引，改成整張 core.feature_class（32.6 萬列）全掃、再連分類樹成 99 萬列（約 0.73 s）；
--   英文名稱那一段全掃 core.feature（約 0.2 s）。
-- 改法：只看公開的（預設）寫成最外層的 NOT EXISTS——規劃器做成反向連結，估得準，量大時會用磁碟，不會變成逐列掃整張表；
-- 只看機敏的（機敏圖磚）另外一個 OR 條件，預設時左邊就成立，不會去查。view 仍是單一查詢，「依 id 連進來」照樣推得進去。
-- 欄位不變（CREATE OR REPLACE VIEW），權限、註解保留。
--
-- 冒煙測試第 306～309 項照舊（改壞開關 sens_pub_open、sens_api_open 整個換掉 view，不受影響）。

SET LOCAL fgis.source = 'seed:0119';
SET LOCAL fgis.reason = '0119 機敏過濾改寫成反向連結';

-- 依 core.sens_scope() 過濾的條件（本檔各 view 共用；之後新增過濾的 view 照這個寫）：
--   預設（只有公開的）：機敏的不要；all：全部；sensitive：只有機敏的
CREATE FUNCTION pg_temp.sens_where(p_id text) RETURNS text LANGUAGE sql IMMUTABLE AS $f$
  SELECT format($q$ WHERE NOT EXISTS (SELECT 1 FROM core.feature_sensitive x WHERE x.feature_id = %1$s AND core.sens_scope() NOT IN ('all', 'sensitive'))
   AND (core.sens_scope() <> 'sensitive' OR EXISTS (SELECT 1 FROM core.feature_sensitive x WHERE x.feature_id = %1$s))$q$, p_id)
$f$;

-- ============================================================
-- 1. api 函式讀的 view
-- ============================================================
DO $$ BEGIN
  EXECUTE 'CREATE OR REPLACE VIEW core.v_feature_scoped AS ' || 'SELECT f.* FROM core.feature f' || pg_temp.sens_where('f.id');   -- 改壞開關 sens_api_open
END $$;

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

-- ============================================================
-- 2. pub 的過濾外殼（本體在 core.pubsrc_*；欄位同 0118，建物的結構、地上樓層受限時給空值）
-- ============================================================
DO $$
DECLARE v text; cols text;
  views text[] := ARRAY['building_part', 'building', 'landmark_point', 'landmark_area', 'transport_area', 'transport_line',
                        'transport_single', 'water_area', 'water_line', 'water_single', 'extra_feature', 'feature_name_en'];
BEGIN
  FOREACH v IN ARRAY views LOOP
    SELECT string_agg(CASE
             WHEN v IN ('building_part', 'building') AND a.attname IN ('structure', 'floors_above') THEN
               format($c$CASE WHEN core.sens_scope() = 'all' OR NOT EXISTS (SELECT 1 FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = %L AND d.restricted) THEN s.%I END AS %I$c$,
                      a.attname, a.attname, a.attname)
             ELSE format('s.%I', a.attname) END, ', ' ORDER BY a.attnum)
    INTO cols FROM pg_attribute a WHERE a.attrelid = format('core.%I', 'pubsrc_' || v)::regclass AND a.attnum > 0 AND NOT a.attisdropped;
    EXECUTE format('CREATE OR REPLACE VIEW pub.%I AS ', v) || format('SELECT %s FROM core.%I s', cols, 'pubsrc_' || v) || pg_temp.sens_where('s.id');
  END LOOP;
END $$;
