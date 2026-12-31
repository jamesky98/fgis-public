-- 0140：審查流程打開時，匯入的讀取（批次清單、問題列、差異、比對不到的）不擋（0139 部署後實測發現；決策紀錄第 49 條第 8 節）
--
-- 這四支只讀，卻呼叫 edit.require_actor：開關打開時它把帳號不經記操作的呼叫一律擋下（「審查流程已開啟：修改要送審」），
-- 匯入對話窗的歷史清單回 409。改呼叫只檢查能不能編輯系統圖徵的 edit.require_reader。
-- 寫入的函式照舊用 edit.require_actor。

CREATE FUNCTION edit.require_reader() RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), '');
BEGIN
  IF actor IS NULL THEN
    RAISE EXCEPTION '缺少操作者（fgis.user）：編輯必須以登入的編輯者身分送出';
  END IF;
  IF EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = actor)
     AND NOT 'feat_edit' = ANY (auth.actor_permissions(actor)) THEN
    RAISE EXCEPTION '只有能編輯系統圖徵的帳號能改' USING ERRCODE = 'check_violation';
  END IF;
END
$$;
REVOKE ALL ON FUNCTION edit.require_reader() FROM PUBLIC;

-- edit.import_batches（照 0135_import_batch.sql 的定義，只換掉 require_actor）
CREATE OR REPLACE FUNCTION edit.import_batches(p_limit integer DEFAULT 50) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM edit.require_reader();   -- 改壞開關 review_import_read
  RETURN COALESCE((SELECT jsonb_agg(edit.import_batch_json(b.id) ORDER BY b.id DESC)
                   FROM (SELECT id FROM core.import_batch x WHERE edit.import_can_manage(x.id)
                         ORDER BY id DESC LIMIT LEAST(GREATEST(p_limit, 1), 200)) b), '[]');
END $$;

-- edit.import_problems（照 0135_import_batch.sql 的定義，只換掉 require_actor）
CREATE OR REPLACE FUNCTION edit.import_problems(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM edit.require_reader();
  IF NOT edit.import_can_manage(p_batch) THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN COALESCE((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('row', row_no, 'status', status, 'id', feature_id, 'error', error)) ORDER BY row_no)
                   FROM (SELECT * FROM core.import_item WHERE batch_id = p_batch AND status IN ('failed', 'kept') ORDER BY row_no LIMIT 2000) i), '[]');
END $$;

-- edit.import_missing（照 0136_import_reimport.sql 的定義，只換掉 require_actor）
CREATE OR REPLACE FUNCTION edit.import_missing(p_scheme text, p_exts jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM edit.require_reader();
  IF jsonb_typeof(p_exts) <> 'array' OR jsonb_array_length(p_exts) > 50000 THEN
    RAISE EXCEPTION '一批最多 % 筆', 50000 USING ERRCODE = 'check_violation';
  END IF;
  RETURN (
    WITH x AS MATERIALIZED (SELECT DISTINCT v FROM jsonb_array_elements_text(p_exts) v),
    m AS (
      SELECT e.feature_id AS id, f.name, e.external_id AS ext
      FROM core.external_id e JOIN core.feature f ON f.id = e.feature_id
      WHERE e.scheme = btrim(p_scheme)
        AND NOT EXISTS (SELECT 1 FROM x WHERE x.v = e.external_id)
        AND NOT edit.hidden(f.id))
    SELECT jsonb_build_object('n', (SELECT count(*) FROM m),
             'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name, 'ext', ext) ORDER BY ext)
                                FROM (SELECT * FROM m ORDER BY ext LIMIT 100) s), '[]')));
END $$;

-- edit.import_conflicts（照 0136_import_reimport.sql 的定義，只換掉 require_actor）
CREATE OR REPLACE FUNCTION edit.import_conflicts(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE b core.import_batch;
BEGIN
  PERFORM edit.require_reader();
  IF NOT edit.import_can_manage(p_batch) THEN
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  SELECT * INTO b FROM core.import_batch WHERE id = p_batch;
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', c.id, 'featureId', fid, 'name', f.name, 'path', c.path, 'status', c.status,
             'attrName', (SELECT d.name_zh FROM core.type_attr_def d WHERE c.path = 'attrs.' || d.id),
             -- 形狀不送坐標（太大），只說有沒有不同
             'current', CASE WHEN c.path = 'geom' THEN NULL ELSE c.current_value END,
             'incoming', CASE WHEN c.path = 'geom' THEN NULL ELSE c.incoming_value END,
             'shared', CASE WHEN c.current_value = '"shared"' THEN true END,
             'kindDiffers', CASE WHEN c.path = 'geom' AND c.geom_id IS NULL AND c.current_value IS NULL THEN true END)) ORDER BY c.id)
    FROM (SELECT c.*, COALESCE(c.feature_id, (SELECT min(fg.feature_id) FROM core.feature_geom fg WHERE fg.geom_id = c.geom_id)) AS fid
          FROM core.import_conflict c WHERE c.incoming_src = b.source_code ORDER BY c.id LIMIT 2000) c
    LEFT JOIN core.feature f ON f.id = c.fid), '[]');
END $$;

-- 撤銷在審查開關打開時回傳的批次資訊（後端 featureImport.ts 的 undo）。
-- 原本直接呼叫 edit.import_batch_json：後端角色沒有它的執行權（它不檢查誰能看），
-- CASE 沒走到的分支一樣會檢查權限，開關關著時撤銷也回 403「permission denied for function import_batch_json」。
CREATE FUNCTION edit.import_batch_info(p_batch bigint) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM edit.require_reader();
  IF NOT edit.import_can_manage(p_batch) THEN   -- 改壞開關 import_info_anyone
    RAISE EXCEPTION '沒有這個匯入批次' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN edit.import_batch_json(p_batch);
END $$;
REVOKE ALL ON FUNCTION edit.import_batch_info(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.import_batch_info(bigint) TO fgis_app;
