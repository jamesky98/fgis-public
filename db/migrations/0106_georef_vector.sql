-- 0106 向量檔的定位檔（開發期程第 4 項 3c3；決策紀錄第 35 條「向量檔對位的流程與介面」：定位檔同 .georef.json，
--      多記 kind＝vector、讀入選項（坐標系統、文字編碼；重新讀入要同樣的選項坐標才會一樣）、各圖層名稱與筆數（取代像素寬高））
--
-- 0098 的 core.georef_record 已經留了 kind＝vector（可以沒有寬高），但還存不了：
-- 1. 方法只有影像的五種：向量檔是分段仿射（pwaffine），只給向量檔用；影像照舊不能用它。
-- 2. 控制點的來源點不能是負的：向量檔的來源點是平面坐標（本地坐標可以是負的、3826 是幾十萬），沒有像素寬高，不檢查範圍。
--    做法：core.georef_points_problem 在寬、高都沒有時（只有向量檔）不檢查範圍；簽名不變（CHECK、存檔函式、冒煙測試的改壞開關照用）。
-- 3. 沒地方記讀入選項與圖層：加 vector 欄（jsonb），向量檔一定要有、影像一定沒有，格式由 core.georef_vector_problem 檢查。
-- 4. 每人保留的份數（使用者 2026-11-22：「每人只保留最新的 20 份，新的定位檔紀錄會自動擠掉最舊的」）：
--    系統參數 edit.georef_keep（預設 20，1～200，後台「系統參數」可改）；影像與向量檔合計。存檔之後超過的，依儲存時間（updated_at）
--    最舊的先刪（再存一次舊的那份就變成最新的、不會被擠掉）；刪掉的寫進異動紀錄（t90_change_log），存檔的回應帶 evicted 讓編輯頁說明。
-- 冒煙測試第 274、275 項；改壞開關 georef_vector_range、georef_vector_info_unchecked、georef_list_no_vector、
-- georef_keep_off、georef_keep_by_created、georef_keep_all_owners。

SET LOCAL fgis.source = 'seed:0106';
SET LOCAL fgis.reason = '0106 向量檔的定位檔、每人保留的份數（決策紀錄第 35 條）';

INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('edit.georef_keep', 20, 1, 200, '份', 'system', '每人保留的定位檔份數（影像與向量檔合計）：存新的一份之後超過的，最久沒儲存的那幾份自動刪除')
ON CONFLICT (key) DO NOTHING;

-- ---------------------------------------------------------------- 控制點：沒有寬高（向量檔）時不檢查來源點的範圍
CREATE OR REPLACE FUNCTION core.georef_points_problem(p_points jsonb, p_width integer, p_height integer)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  e jsonb;
  i integer := 0;
  nos integer[] := '{}';
  n integer;
  col numeric;
  rw numeric;
BEGIN
  IF jsonb_typeof(p_points) IS DISTINCT FROM 'array' THEN RETURN '控制點要是陣列'; END IF;
  IF jsonb_array_length(p_points) > 1000 THEN RETURN '控制點最多 1000 點'; END IF;
  FOR e IN SELECT value FROM jsonb_array_elements(p_points) LOOP
    i := i + 1;
    IF jsonb_typeof(e) IS DISTINCT FROM 'object' THEN RETURN format('第 %s 點不是物件', i); END IF;
    IF jsonb_typeof(e -> 'no') IS DISTINCT FROM 'number' OR (e ->> 'no')::numeric <> trunc((e ->> 'no')::numeric) OR (e ->> 'no')::numeric < 1 OR (e ->> 'no')::numeric > 100000 THEN
      RETURN format('第 %s 點的點號要是正整數', i);
    END IF;
    n := (e ->> 'no')::integer;
    IF n = ANY (nos) THEN RETURN format('點號 #%s 重複', n); END IF;
    nos := nos || n;
    IF jsonb_typeof(e -> 'col') IS DISTINCT FROM 'number' OR jsonb_typeof(e -> 'row') IS DISTINCT FROM 'number' THEN RETURN format('#%s 的來源點（欄、列）要是數字', n); END IF;
    col := (e ->> 'col')::numeric;
    rw := (e ->> 'row')::numeric;
    -- 影像（有像素寬高）：來源點在 0～寬、0～高。向量檔（0106，沒有寬高）：平面坐標，可以是負的，不檢查範圍
    IF p_width IS NOT NULL OR p_height IS NOT NULL THEN
      IF col < 0 OR rw < 0 OR (p_width IS NOT NULL AND col > p_width) OR (p_height IS NOT NULL AND rw > p_height) THEN
        RETURN format('#%s 的來源點 (%s, %s) 在影像範圍外', n, col, rw);
      END IF;
    END IF;
    IF NOT ((jsonb_typeof(e -> 'x') = 'number' AND jsonb_typeof(e -> 'y') = 'number')
            OR (COALESCE(jsonb_typeof(e -> 'x'), 'null') = 'null' AND COALESCE(jsonb_typeof(e -> 'y'), 'null') = 'null')) THEN
      RETURN format('#%s 的目標點 X、Y 要一起是數字或一起是空的', n);
    END IF;
    IF jsonb_typeof(e -> 'enabled') IS DISTINCT FROM 'boolean' THEN RETURN format('#%s 的「用」要是 true 或 false', n); END IF;
    IF (e ->> 'srcFrom') IS DISTINCT FROM 'image' AND (e ->> 'srcFrom') IS DISTINCT FROM 'input' THEN RETURN format('#%s 的 srcFrom 要是 image 或 input', n); END IF;
    IF (e ->> 'dstFrom') IS DISTINCT FROM 'map' AND (e ->> 'dstFrom') IS DISTINCT FROM 'input' THEN RETURN format('#%s 的 dstFrom 要是 map 或 input', n); END IF;
    IF e ? 'note' AND (jsonb_typeof(e -> 'note') IS DISTINCT FROM 'string' OR length(e ->> 'note') > 200) THEN RETURN format('#%s 的備註要是 200 字以內的文字', n); END IF;
    IF EXISTS (SELECT 1 FROM jsonb_object_keys(e) k WHERE k NOT IN ('no', 'col', 'row', 'x', 'y', 'enabled', 'srcFrom', 'dstFrom', 'note')) THEN
      RETURN format('#%s 有不認得的欄位', n);
    END IF;
  END LOOP;
  RETURN NULL;
END
$$;
COMMENT ON FUNCTION core.georef_points_problem(jsonb, integer, integer) IS
  '定位檔的控制點格式檢查（0098；0106 起寬高都沒有的向量檔不檢查來源點範圍）：回傳第一個問題的說明，沒有問題回 NULL；core.georef_record 的 CHECK 與 edit.georef_put 共用';

-- ---------------------------------------------------------------- 向量檔的檔案資訊：讀入選項與各圖層
-- {"srs": "3826"|"4326"|"3828"|"local", "encoding": "auto"|"big5"|"utf8", "layers": [{"name": "…", "count": 12}, …]}（1～20 個圖層，同讀入的上限）
CREATE OR REPLACE FUNCTION core.georef_vector_problem(p jsonb)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  e jsonb;
  i integer := 0;
BEGIN
  IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RETURN '向量檔的檔案資訊要是物件'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(p) k WHERE k NOT IN ('srs', 'encoding', 'layers')) THEN RETURN '向量檔的檔案資訊有不認得的欄位'; END IF;
  IF (p ->> 'srs') IS NULL OR (p ->> 'srs') NOT IN ('3826', '4326', '3828', 'local') OR jsonb_typeof(p -> 'srs') IS DISTINCT FROM 'string' THEN
    RETURN '讀入的坐標系統要是 3826、4326、3828、local 其中之一（文字）';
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
COMMENT ON FUNCTION core.georef_vector_problem(jsonb) IS
  '向量檔定位檔的檔案資訊（讀入選項、各圖層名稱與筆數）格式檢查（0106）：回傳第一個問題的說明，沒有問題回 NULL；CHECK 與 edit.georef_put 共用';

ALTER TABLE core.georef_record ADD COLUMN IF NOT EXISTS vector jsonb;
COMMENT ON COLUMN core.georef_record.vector IS
  '向量檔的檔案資訊（0106）：讀入選項（坐標系統、文字編碼）與各圖層名稱、筆數（取代影像的像素寬高）；影像是 NULL';
-- 方法：影像照 0098 的五種；向量檔只有分段仿射（之後加方法改這裡）
ALTER TABLE core.georef_record DROP CONSTRAINT IF EXISTS georef_record_method_check;
ALTER TABLE core.georef_record DROP CONSTRAINT IF EXISTS georef_record_method;
ALTER TABLE core.georef_record ADD CONSTRAINT georef_record_method CHECK (
  (kind = 'image' AND method IN ('tps', 'affine', 'helmert', 'projective', 'file')) OR (kind = 'vector' AND method = 'pwaffine'));
ALTER TABLE core.georef_record DROP CONSTRAINT IF EXISTS georef_record_vector;
ALTER TABLE core.georef_record ADD CONSTRAINT georef_record_vector CHECK (
  CASE WHEN kind = 'vector' THEN vector IS NOT NULL AND core.georef_vector_problem(vector) IS NULL AND width IS NULL AND height IS NULL
       ELSE vector IS NULL END);

-- ---------------------------------------------------------------- 每人保留的份數：超過的、最久沒儲存的先刪，回刪掉的（種類、檔名、SHA-256）
CREATE OR REPLACE FUNCTION core.georef_trim(p_owner text) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_keep integer := GREATEST(1, COALESCE((SELECT floor(a.value)::integer FROM core.app_setting a WHERE a.key = 'edit.georef_keep'), 20));
  v_out jsonb;
BEGIN
  WITH old AS (
    SELECT r.id FROM core.georef_record r
    WHERE r.owner = p_owner
    ORDER BY r.updated_at DESC, r.id DESC
    OFFSET v_keep
  ), gone AS (
    DELETE FROM core.georef_record r USING old WHERE r.id = old.id
    RETURNING r.kind, r.file_name, r.sha256, r.updated_at
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object('kind', g.kind, 'fileName', g.file_name, 'sha256', g.sha256) ORDER BY g.updated_at, g.file_name), '[]'::jsonb)
  INTO v_out FROM gone g;
  RETURN v_out;
END
$$;
COMMENT ON FUNCTION core.georef_trim(text) IS
  '每人保留的定位檔份數（0106；系統參數 edit.georef_keep）：超過的依儲存時間最舊的先刪，回刪掉的種類、檔名、SHA-256；edit.georef_put 存完呼叫';

-- ---------------------------------------------------------------- 讀、存、列出：帶 vector
CREATE OR REPLACE FUNCTION core.georef_json(r core.georef_record) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object(
    'kind', r.kind, 'sha256', r.sha256, 'fileName', r.file_name, 'fileSize', r.file_size, 'width', r.width, 'height', r.height,
    'vector', r.vector, 'method', r.method, 'points', r.points, 'origin', r.origin, 'owner', r.owner,
    'createdAt', to_char(r.created_at AT TIME ZONE 'Asia/Taipei', 'YYYY-MM-DD"T"HH24:MI:SS') || '+08:00',
    'updatedAt', to_char(r.updated_at AT TIME ZONE 'Asia/Taipei', 'YYYY-MM-DD"T"HH24:MI:SS') || '+08:00')
$$;

CREATE OR REPLACE FUNCTION edit.georef_put(p_owner text, p_rec jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_kind text := COALESCE(p_rec ->> 'kind', 'image');
  v_sha text := lower(p_rec ->> 'sha256');
  v_w integer;
  v_h integer;
  v_vec jsonb;
  v_problem text;
  r core.georef_record;
BEGIN
  IF p_owner IS NULL OR NOT EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = p_owner) THEN
    RAISE EXCEPTION '沒有這個帳號：%', p_owner USING ERRCODE = '22023';
  END IF;
  IF v_kind NOT IN ('image', 'vector') THEN RAISE EXCEPTION '種類要是 image 或 vector' USING ERRCODE = '22023'; END IF;
  IF v_sha IS NULL OR v_sha !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'SHA-256 要是 64 個十六進位字' USING ERRCODE = '22023'; END IF;
  IF v_kind = 'image' AND ((p_rec ->> 'method') IS NULL OR (p_rec ->> 'method') NOT IN ('tps', 'affine', 'helmert', 'projective', 'file')) THEN
    RAISE EXCEPTION '演算方法要是 tps、affine、helmert、projective、file 其中之一' USING ERRCODE = '22023';
  END IF;
  IF v_kind = 'vector' AND (p_rec ->> 'method') IS DISTINCT FROM 'pwaffine' THEN
    RAISE EXCEPTION '向量檔的演算方法要是 pwaffine（分段仿射）' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_rec -> 'fileName') IS DISTINCT FROM 'string' OR length(p_rec ->> 'fileName') NOT BETWEEN 1 AND 255 THEN
    RAISE EXCEPTION '檔名要是 1～255 字' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_rec -> 'fileSize') IS DISTINCT FROM 'number' OR (p_rec ->> 'fileSize')::numeric < 0 THEN
    RAISE EXCEPTION '檔案大小要是 0 以上的數字' USING ERRCODE = '22023';
  END IF;
  IF v_kind = 'image' THEN
    IF jsonb_typeof(p_rec -> 'width') = 'number' THEN v_w := (p_rec ->> 'width')::integer; END IF;
    IF jsonb_typeof(p_rec -> 'height') = 'number' THEN v_h := (p_rec ->> 'height')::integer; END IF;
    IF v_w IS NULL OR v_h IS NULL OR v_w <= 0 OR v_h <= 0 THEN
      RAISE EXCEPTION '影像的像素寬高要是正整數' USING ERRCODE = '22023';
    END IF;
  ELSE
    -- 向量檔：沒有像素寬高（帶了也不存），要有讀入選項與圖層
    v_vec := p_rec -> 'vector';
    v_problem := core.georef_vector_problem(v_vec);
    IF v_problem IS NOT NULL THEN RAISE EXCEPTION '%', v_problem USING ERRCODE = '22023'; END IF;
  END IF;
  v_problem := core.georef_points_problem(p_rec -> 'points', v_w, v_h);
  IF v_problem IS NOT NULL THEN RAISE EXCEPTION '控制點：%', v_problem USING ERRCODE = '22023'; END IF;
  IF p_rec ? 'origin' AND jsonb_typeof(p_rec -> 'origin') NOT IN ('object', 'null') THEN
    RAISE EXCEPTION '出處要是物件' USING ERRCODE = '22023';
  END IF;

  INSERT INTO core.georef_record AS g (owner, kind, sha256, file_name, file_size, width, height, vector, method, points, origin)
  VALUES (p_owner, v_kind, v_sha, p_rec ->> 'fileName', (p_rec ->> 'fileSize')::bigint, v_w, v_h, v_vec, p_rec ->> 'method', p_rec -> 'points',
          NULLIF(p_rec -> 'origin', 'null'::jsonb))
  ON CONFLICT (owner, kind, sha256) DO UPDATE
    SET file_name = EXCLUDED.file_name, file_size = EXCLUDED.file_size, width = EXCLUDED.width, height = EXCLUDED.height,
        vector = EXCLUDED.vector, method = EXCLUDED.method, points = EXCLUDED.points,
        -- 沒帶 origin＝不動（一般的儲存）；帶 null＝清掉；帶物件＝換成這個出處（匯入後存檔）
        origin = CASE WHEN p_rec ? 'origin' THEN EXCLUDED.origin ELSE g.origin END,
        updated_at = now()
  RETURNING * INTO r;
  -- 每人保留的份數：剛存的這份是最新的，不會被擠掉
  RETURN core.georef_json(r) || jsonb_build_object('evicted', core.georef_trim(p_owner));
END
$$;

CREATE OR REPLACE FUNCTION edit.georef_list(p_owner text, p_kind text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(
           jsonb_build_object(
             'kind', r.kind, 'sha256', r.sha256, 'fileName', r.file_name, 'fileSize', r.file_size, 'width', r.width, 'height', r.height,
             'vector', r.vector, 'method', r.method,
             'pointCount', jsonb_array_length(r.points),
             'enabledCount', (SELECT count(*) FROM jsonb_array_elements(r.points) e WHERE (e ->> 'enabled')::boolean),
             'origin', r.origin,
             'createdAt', to_char(r.created_at AT TIME ZONE 'Asia/Taipei', 'YYYY-MM-DD"T"HH24:MI:SS') || '+08:00',
             'updatedAt', to_char(r.updated_at AT TIME ZONE 'Asia/Taipei', 'YYYY-MM-DD"T"HH24:MI:SS') || '+08:00')
           ORDER BY r.updated_at DESC, r.id DESC), '[]'::jsonb)
  FROM core.georef_record r
  WHERE r.owner = p_owner AND r.kind = p_kind
$$;

REVOKE ALL ON FUNCTION core.georef_vector_problem(jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.georef_trim(text) FROM PUBLIC;
-- 其他函式是 CREATE OR REPLACE：權限照 0098、0105 的（REVOKE PUBLIC、GRANT fgis_app），不用重給
