-- 向量檔定位檔的讀入坐標系統加上 UTM（開發期程第 23 項 E；決策紀錄第 1 條）。
-- 使用者可以選操作用的當地坐標系統（0130 auth.app_user.local_srid），讀入向量檔時的坐標系統也能選 UTM 各帶；
-- 定位檔記錄讀入選項（0106），不認得 UTM 就存不進去。可選的清單照 core.local_crs_ok，不另外寫一份。
-- 前端 georefFile.ts 的 vectorProblem 是同一套規則，一起改。CHECK（georef_record_vector）呼叫這支函式，不用重建：
-- 範圍只有放寬，既有的列都符合。
-- 冒煙測試第 274 項；改壞開關 georef_vector_no_utm、georef_vector_any_srs。
-- 依「已套用的 migration 不可修改」：底稿是 0106 的定義，只改 srs 那一段。
CREATE OR REPLACE FUNCTION core.georef_vector_problem(p jsonb)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  e jsonb;
  i integer := 0;
BEGIN
  IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RETURN '向量檔的檔案資訊要是物件'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(p) k WHERE k NOT IN ('srs', 'encoding', 'layers')) THEN RETURN '向量檔的檔案資訊有不認得的欄位'; END IF;
  IF (p ->> 'srs') IS NULL OR NOT (CASE WHEN (p ->> 'srs') IN ('4326', 'local') THEN true WHEN (p ->> 'srs') ~ '^[0-9]{4,5}$' THEN core.local_crs_ok((p ->> 'srs')::integer) ELSE false END) OR jsonb_typeof(p -> 'srs') IS DISTINCT FROM 'string' THEN
    RETURN '讀入的坐標系統要是 3826、4326、3828、UTM（326xx、327xx）、local 其中之一（文字）';
  END IF;
  IF (p ->> 'encoding') IS NULL OR (p ->> 'encoding') NOT IN ('auto', 'big5', 'utf8') THEN RETURN '讀入的文字編碼要是 auto、big5、utf8 其中之一'; END IF;
  IF jsonb_typeof(p -> 'layers') IS DISTINCT FROM 'array' OR jsonb_array_length(p -> 'layers') NOT BETWEEN 1 AND 20 THEN
    RETURN '圖層要是 1～20 個';
  END IF;
  FOR e IN SELECT value FROM jsonb_array_elements(p -> 'layers') LOOP
    i := i + 1;
    IF jsonb_typeof(e) IS DISTINCT FROM 'object' OR jsonb_typeof(e -> 'name') IS DISTINCT FROM 'string' OR length(e ->> 'name') NOT BETWEEN 1 AND 300 THEN
      RETURN format('第 %s 個圖層的名稱要是 1～300 字', i);
    END IF;
    IF jsonb_typeof(e -> 'count') IS DISTINCT FROM 'number' OR (e ->> 'count')::numeric <> trunc((e ->> 'count')::numeric) OR (e ->> 'count')::numeric NOT BETWEEN 0 AND 1000000 THEN
      RETURN format('第 %s 個圖層的筆數要是 0 以上的整數', i);
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_object_keys(e) k WHERE k NOT IN ('name', 'count')) THEN RETURN format('第 %s 個圖層有不認得的欄位', i); END IF;
  END LOOP;
  RETURN NULL;
END
$$;

-- CHECK 以寫入者（edit.georef_put 的擁有者 fgis_owner）的身分執行 core.local_crs_ok，擁有者本來就能執行，不用另外授權
REVOKE ALL ON FUNCTION core.georef_vector_problem(jsonb) FROM PUBLIC;
