-- 0123 一般編輯拆成四種的補強（0122 部署後審查；使用者 2026-11-28「照建議全做」）
--
-- 1. 只有 edit_r、沒有 edit 的群組：0122 之前 edit_r 推得出 edit（一般編輯的全部），0122 只換了有 edit 的群組，
--    這種群組少了 temp_edit、temp_export、feat_export（feat_edit 由 edit_r 推得出）。補上這三種，只補 0122 套用之後
--    權限沒人改過的群組（管理者部署後刻意的調整不蓋回去）。測試站沒有這種群組（2026-11-28 唯讀核對），套用後不變。
-- 2. 系統圖徵匯出的第二道：api.export_geoms_sql（匯出的筆數與每一列都經過它）自己問操作者有沒有 feat_export；
--    原本只有後端呼叫的 api.export_begin 擋，後端漏呼叫就匯得出（公開範圍）。p_role 的檢查照舊留著（後端一律傳 editor）。
-- 3. 定位檔的第二道：edit.georef_put、edit.georef_delete 要 temp_edit（原本只有後端擋）。
--
-- 冒煙測試第 319、320 項；改壞開關 split_export_sql_open、split_georef_put_open、split_georef_delete_open。

SET LOCAL fgis.source = 'seed:0123';
SET LOCAL fgis.reason = '0123 一般編輯拆成四種的補強（只有 edit_r 的群組、匯出與定位檔的第二道）';

-- ============================================================
-- 1. 只有 edit_r 的群組補上 0122 少給的三種
-- ============================================================
WITH applied AS (
  SELECT applied_at FROM public.schema_migrations WHERE version = '0122_edit_split.sql'
),
target AS (
  SELECT g.id FROM auth.user_group g
  WHERE EXISTS (SELECT 1 FROM auth.group_permission p WHERE p.group_id = g.id AND p.permission = 'edit_r')
    AND NOT EXISTS (SELECT 1 FROM auth.group_permission p WHERE p.group_id = g.id
                    AND p.permission IN ('temp_edit', 'temp_export', 'feat_edit', 'feat_export'))
    -- 0122 套用之後這個群組的權限沒人改過（0122 自己寫的紀錄與套用時間相同，不算）
    AND NOT EXISTS (SELECT 1 FROM core.change_log c, applied a
                    WHERE c.table_name LIKE '%group_permission' AND (c.row_key ->> 'group_id')::bigint = g.id
                      AND c.changed_at > a.applied_at)
)
INSERT INTO auth.group_permission (group_id, permission)
SELECT t.id, p FROM target t CROSS JOIN unnest(ARRAY['temp_edit', 'temp_export', 'feat_export']) p
ON CONFLICT (group_id, permission) DO NOTHING;

-- ============================================================
-- 2. 系統圖徵匯出的第二道（其他照 0112，再套 0118 第 4 節的代換：core.feature_class → core.v_feature_class_scoped）
--    0118 是用文字代換重建 api 函式，0112 的原文已不是生效中的定義；照原文複製會讓匯出改回直接讀 core 表
--    （繞過機敏過濾；冒煙測試第 307 項擋，2026-11-28 第一次試跑就是這樣紅的）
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
  -- 0123：操作者是帳號（後端的匯出交易由 api.export_begin 設）就要有 feat_export；沒有操作者也擋（後端漏呼叫 export_begin）。
  -- 操作者不是帳號（命令列、測試的系統身分）不擋，同 edit.require_actor
  IF NULLIF(current_setting('fgis.user', true), '') IS NULL
     OR (EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = current_setting('fgis.user', true))
         AND NOT 'feat_export' = ANY (auth.actor_permissions(current_setting('fgis.user', true)))) THEN   -- 改壞開關 split_export_sql_open
    RAISE EXCEPTION '只有能匯出系統圖徵的帳號能匯出' USING ERRCODE = 'check_violation';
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
  JOIN core.v_feature_class_scoped pc ON pc.feature_id = fg.feature_id AND pc.is_primary
  WHERE fg.feature_id IN (SELECT f.id %s)%s
) x
WHERE x.layer IS NOT NULL%s$q$,
    api.filter_where(COALESCE(p -> 'cond', '{}'), 'editor'), box, lay);
END
$$;
REVOKE ALL ON FUNCTION api.export_geoms_sql(jsonb, text) FROM PUBLIC;

-- ============================================================
-- 3. 定位檔的第二道（其他照 0106、0105）
-- ============================================================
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
  -- 0123：存定位檔要能編輯臨時圖層（後端 requireTempEdit 先擋，這裡是第二道）
  IF NOT 'temp_edit' = ANY (auth.actor_permissions(p_owner)) THEN   -- 改壞開關 split_georef_put_open
    RAISE EXCEPTION '只有能編輯臨時圖層的帳號能改定位檔' USING ERRCODE = 'check_violation';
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

CREATE OR REPLACE FUNCTION edit.georef_delete(p_owner text, p_kind text, p_sha256 text) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  -- 0123：刪定位檔要能編輯臨時圖層（後端 requireTempEdit 先擋，這裡是第二道）
  IF NOT 'temp_edit' = ANY (auth.actor_permissions(p_owner)) THEN   -- 改壞開關 split_georef_delete_open
    RAISE EXCEPTION '只有能編輯臨時圖層的帳號能改定位檔' USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.georef_record r
  WHERE r.owner = p_owner AND r.kind = p_kind AND r.sha256 = lower(p_sha256);
  RETURN FOUND;
END
$$;
REVOKE ALL ON FUNCTION edit.georef_put(text, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.georef_delete(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.georef_put(text, jsonb) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.georef_delete(text, text, text) TO fgis_app;
