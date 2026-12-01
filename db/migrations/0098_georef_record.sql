-- 0098 參考影像的定位檔存進系統（開發期程第 4 項 3b2；決策紀錄第 35 條「存檔與交換檔」、2026-11-19「3b2 存檔與交換」）
--
-- 一份定位檔＝一個人對一個檔（以 SHA-256 認）的對位：方法、控制點、檔案資訊。不存轉換係數（由控制點算，只存一份）、不存殘差。
-- - 每人各存一份（決策紀錄第 35 條：匯入後存成匯入者自己的一份；交換檔是當時的快照，兩人各自修改不會同步）：
--   (擁有者, 種類, SHA-256) 唯一，同一個人再存一次是更新。
-- - 種類 kind：image（影像，3b2）；vector（向量檔，3c 再用，欄位先留著，寬高可以沒有）。
-- - 控制點 points 是 JSON 陣列，每一點：
--     no（正整數、不重複）、col、row（GDAL 像素坐標：左上角像素的左上角為 (0,0)、y 向下；影像範圍內）、
--     x、y（EPSG:3826，還沒點目標是 null，兩個要一起有或一起沒有）、enabled（布林）、
--     srcFrom（image／input）、dstFrom（map／input）、note（可省略，200 字以內）。
--   格式由 core.georef_points_problem 檢查（表的 CHECK 與存檔函式共用，訊息說哪一點哪裡不對）。
-- - 匯入別人的交換檔後存成自己的一份時，origin 記交換檔的建立者、更新時間、檔名（出處，只記不用）。
-- - jsonb_typeof 的比較一律用 IS DISTINCT FROM：鍵不存在時是 NULL，`<>` 會讓它過關（CLAUDE.md 第二節）。
-- - 存取只經過 edit.georef_get、edit.georef_put（後端以登入者身分呼叫，擁有者由後端傳入）；fgis_app 不能直接讀寫表。
-- - 異動紀錄照第 4 條由觸發器寫入（core.trg_change_log）。
--
-- 後端：GET／PUT /api/edit/georef/:sha256（編輯者以上，只讀寫自己的）。
-- 交易由 migrate.sh 包（--single-transaction）；檔案裡不要寫 BEGIN／COMMIT（2026-11-19 試跑時 COMMIT 把 0098 提交進 NAS，踩過的坑第五節）。


-- ============================================================
-- 1. 控制點的格式檢查：回傳第一個問題的說明，沒有問題回 NULL
-- ============================================================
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
    IF col < 0 OR rw < 0 OR (p_width IS NOT NULL AND col > p_width) OR (p_height IS NOT NULL AND rw > p_height) THEN
      RETURN format('#%s 的來源點 (%s, %s) 在影像範圍外', n, col, rw);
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
  '定位檔的控制點格式檢查（0098）：回傳第一個問題的說明，沒有問題回 NULL；core.georef_record 的 CHECK 與 edit.georef_put 共用';

-- ============================================================
-- 2. 表
-- ============================================================
CREATE TABLE IF NOT EXISTS core.georef_record (
  id          bigserial PRIMARY KEY,
  owner       text NOT NULL REFERENCES auth.app_user (username),
  kind        text NOT NULL DEFAULT 'image' CHECK (kind IN ('image', 'vector')),
  sha256      text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  file_name   text NOT NULL CHECK (length(file_name) BETWEEN 1 AND 255),
  file_size   bigint NOT NULL CHECK (file_size >= 0),
  width       integer CHECK (width > 0),
  height      integer CHECK (height > 0),
  method      text NOT NULL CHECK (method IN ('tps', 'affine', 'helmert', 'projective', 'file')),
  points      jsonb NOT NULL,
  origin      jsonb CHECK (origin IS NULL OR jsonb_typeof(origin) = 'object'),
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT georef_record_image_size CHECK (kind <> 'image' OR (width IS NOT NULL AND height IS NOT NULL)),
  CONSTRAINT georef_record_points CHECK (core.georef_points_problem(points, width, height) IS NULL),
  CONSTRAINT georef_record_one UNIQUE (owner, kind, sha256)
);
COMMENT ON TABLE core.georef_record IS
  '參考影像（之後含向量檔）的定位檔（0098；決策紀錄第 35 條）：一人一檔一份，方法、控制點、檔案資訊；不存係數與殘差。只經 edit.georef_get／georef_put 存取';
COMMENT ON COLUMN core.georef_record.origin IS '匯入交換檔時記出處（建立者、更新時間、檔名）；自己點的是 NULL';

DROP TRIGGER IF EXISTS t90_change_log ON core.georef_record;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.georef_record
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');

-- 回傳給後端的形狀（時間一律 +08:00，決策紀錄第 35 條交換檔的「更新時間」）
CREATE OR REPLACE FUNCTION core.georef_json(r core.georef_record) RETURNS jsonb
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object(
    'kind', r.kind, 'sha256', r.sha256, 'fileName', r.file_name, 'fileSize', r.file_size, 'width', r.width, 'height', r.height,
    'method', r.method, 'points', r.points, 'origin', r.origin, 'owner', r.owner,
    'createdAt', to_char(r.created_at AT TIME ZONE 'Asia/Taipei', 'YYYY-MM-DD"T"HH24:MI:SS') || '+08:00',
    'updatedAt', to_char(r.updated_at AT TIME ZONE 'Asia/Taipei', 'YYYY-MM-DD"T"HH24:MI:SS') || '+08:00')
$$;

-- ============================================================
-- 3. 存取（後端呼叫；擁有者由後端依登入者傳入）
-- ============================================================
-- 讀一份：沒有回 NULL
CREATE OR REPLACE FUNCTION edit.georef_get(p_owner text, p_kind text, p_sha256 text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT core.georef_json(r) FROM core.georef_record r
  WHERE r.owner = p_owner AND r.kind = p_kind AND r.sha256 = lower(p_sha256)
$$;

-- 存一份（有就更新）：p_rec 的鍵同 core.georef_json（kind、sha256、fileName、fileSize、width、height、method、points、origin）。
-- 格式不對時丟出 22023（invalid_parameter_value），訊息直接給編輯者看
CREATE OR REPLACE FUNCTION edit.georef_put(p_owner text, p_rec jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_kind text := COALESCE(p_rec ->> 'kind', 'image');
  v_sha text := lower(p_rec ->> 'sha256');
  v_w integer;
  v_h integer;
  v_problem text;
  r core.georef_record;
BEGIN
  IF p_owner IS NULL OR NOT EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = p_owner) THEN
    RAISE EXCEPTION '沒有這個帳號：%', p_owner USING ERRCODE = '22023';
  END IF;
  IF v_kind NOT IN ('image', 'vector') THEN RAISE EXCEPTION '種類要是 image 或 vector' USING ERRCODE = '22023'; END IF;
  IF v_sha IS NULL OR v_sha !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'SHA-256 要是 64 個十六進位字' USING ERRCODE = '22023'; END IF;
  IF (p_rec ->> 'method') IS NULL OR (p_rec ->> 'method') NOT IN ('tps', 'affine', 'helmert', 'projective', 'file') THEN
    RAISE EXCEPTION '演算方法要是 tps、affine、helmert、projective、file 其中之一' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_rec -> 'fileName') IS DISTINCT FROM 'string' OR length(p_rec ->> 'fileName') NOT BETWEEN 1 AND 255 THEN
    RAISE EXCEPTION '檔名要是 1～255 字' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_rec -> 'fileSize') IS DISTINCT FROM 'number' OR (p_rec ->> 'fileSize')::numeric < 0 THEN
    RAISE EXCEPTION '檔案大小要是 0 以上的數字' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_rec -> 'width') = 'number' THEN v_w := (p_rec ->> 'width')::integer; END IF;
  IF jsonb_typeof(p_rec -> 'height') = 'number' THEN v_h := (p_rec ->> 'height')::integer; END IF;
  IF v_kind = 'image' AND (v_w IS NULL OR v_h IS NULL OR v_w <= 0 OR v_h <= 0) THEN
    RAISE EXCEPTION '影像的像素寬高要是正整數' USING ERRCODE = '22023';
  END IF;
  v_problem := core.georef_points_problem(p_rec -> 'points', v_w, v_h);
  IF v_problem IS NOT NULL THEN RAISE EXCEPTION '控制點：%', v_problem USING ERRCODE = '22023'; END IF;
  IF p_rec ? 'origin' AND jsonb_typeof(p_rec -> 'origin') NOT IN ('object', 'null') THEN
    RAISE EXCEPTION '出處要是物件' USING ERRCODE = '22023';
  END IF;

  INSERT INTO core.georef_record AS g (owner, kind, sha256, file_name, file_size, width, height, method, points, origin)
  VALUES (p_owner, v_kind, v_sha, p_rec ->> 'fileName', (p_rec ->> 'fileSize')::bigint, v_w, v_h, p_rec ->> 'method', p_rec -> 'points',
          NULLIF(p_rec -> 'origin', 'null'::jsonb))
  ON CONFLICT (owner, kind, sha256) DO UPDATE
    SET file_name = EXCLUDED.file_name, file_size = EXCLUDED.file_size, width = EXCLUDED.width, height = EXCLUDED.height,
        method = EXCLUDED.method, points = EXCLUDED.points,
        -- 沒帶 origin＝不動（一般的儲存）；帶 null＝清掉；帶物件＝換成這個出處（匯入後存檔）
        origin = CASE WHEN p_rec ? 'origin' THEN EXCLUDED.origin ELSE g.origin END,
        updated_at = now()
  RETURNING * INTO r;
  RETURN core.georef_json(r);
END
$$;

-- ============================================================
-- 4. 權限：fgis_app 只能呼叫兩支函式，不能直接碰表；服務帳號都不行
-- ============================================================
REVOKE ALL ON TABLE core.georef_record FROM PUBLIC;
REVOKE ALL ON SEQUENCE core.georef_record_id_seq FROM PUBLIC;
REVOKE ALL ON FUNCTION core.georef_points_problem(jsonb, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.georef_json(core.georef_record) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.georef_get(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.georef_put(text, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.georef_get(text, text, text) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.georef_put(text, jsonb) TO fgis_app;

