-- 0120 機敏的編輯隔離（開發期程第 7 項 P4；決策紀錄第 44 條第 15 節）
--
-- 看與改分開：看得到機敏（編輯頁的圖層、圖徵、關係、屬性）照 P3 用 view_r；改得到機敏要 edit_r。
-- 1. core.set_actor(操作者)：設 fgis.user，並依操作者有沒有 view_r 設 fgis.sens_scope（後端的編輯交易、讀取都先呼叫它；規則在資料庫）
-- 2. 讀：edit.shape、edit.feature 加過濾外殼（共用形狀的其他圖徵名稱也濾掉）；依編號讀的函式看不到時回 NULL、清單裡的機敏項目拿掉、
--    沒有 view_r 時受限欄位拿掉。edit.feature 的 located_in 保留編號（不帶名稱）：藏成 NULL 的話，一般編輯者存地標會把坐落於結束掉
-- 3. 改：core 的圖徵、分類、形狀、名稱、關係表加觸發器，操作者是帳號、沒有 edit_r 時，改到機敏圖徵（改前或改後是機敏都算）就擋；
--    受限欄位的值也只有 edit_r 能改。系統工作（操作者不是帳號：匯入、背景重算、命令列）不擋
-- 4. 共端點連動（使用者決定：照樣連動、伺服器端做）：一般編輯者存形狀時，共用舊頂點（edit.shared_vertex_m 內）的機敏形狀
--    （同圖層或後台打開連動的圖層）移到同樣的新位置。只處理頂點數不變的修改（拖點、整個移動）；連動時寫入防線放行
--
-- 冒煙測試第 310～314 項；改壞開關 sens_actor_scope、sens_edit_read_open、sens_guard_off、sens_guard_after_off、sens_attr_guard_off、sens_comove_off。

SET LOCAL fgis.source = 'seed:0120';
SET LOCAL fgis.reason = '0120 機敏的編輯隔離（決策紀錄第 44 條 P4）';

-- ============================================================
-- 1. 操作者與看得到的範圍
-- ============================================================
CREATE OR REPLACE FUNCTION core.set_actor(p_actor text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  PERFORM set_config('fgis.user', COALESCE(p_actor, ''), true);
  PERFORM set_config('fgis.sens_scope',
                     CASE WHEN 'view_r' = ANY (auth.actor_permissions(p_actor)) THEN 'all' ELSE '' END, true);   -- 改壞開關 sens_actor_scope
END $$;
REVOKE ALL ON FUNCTION core.set_actor(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.set_actor(text) TO fgis_app;
COMMENT ON FUNCTION core.set_actor(text) IS
  '設定操作者（fgis.user），並依他有沒有 view_r 設定看得到機敏的範圍（fgis.sens_scope）；只在交易內有效（0120）';

-- 這一筆對目前的範圍看不看得到（看不到＝機敏、範圍不是 all）
CREATE OR REPLACE FUNCTION edit.hidden(p_id bigint) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT core.sens_scope() <> 'all' AND EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = p_id)
$$;
REVOKE ALL ON FUNCTION edit.hidden(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.hidden(bigint) TO fgis_app;

-- 陣列裡 id 看不到的元素拿掉（元素是 {id, …}；不是陣列原樣回）
CREATE OR REPLACE FUNCTION edit.drop_hidden(p jsonb) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT CASE WHEN p IS NULL OR jsonb_typeof(p) <> 'array' OR core.sens_scope() = 'all' THEN p
              ELSE COALESCE((SELECT jsonb_agg(e ORDER BY o) FROM jsonb_array_elements(p) WITH ORDINALITY x (e, o)
                             WHERE NOT (e ? 'id' AND jsonb_typeof(e -> 'id') = 'number'
                                        AND EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = (e ->> 'id')::bigint))), '[]') END
$$;
REVOKE ALL ON FUNCTION edit.drop_hidden(jsonb) FROM PUBLIC;
-- edit.shape 的外殼呼叫它：view 裡的函式以查詢者的權限執行（開始執行時就檢查，那一列沒用到也一樣）
GRANT EXECUTE ON FUNCTION edit.drop_hidden(jsonb) TO fgis_app;

-- ============================================================
-- 1b. 機敏的重算（0117 core.sensitive_refresh 的修正）
-- ============================================================
-- 0117 的寫法在部署後的資料庫上把 STR.BLD（30.5 萬筆）設成機敏要超過 15 分鐘（試跑時 1 分鐘內）：
-- 「加進清單」用 NOT EXISTS 對照 core.feature_sensitive，規劃器估「200 筆、表裡 1 列」選了逐列對照（Nested Loop Anti Join），
-- 每一筆都把整張表掃一遍；而這張表雖然是空的，檔案裡堆了大量已刪除的列（試跑、量測寫進 30 萬筆再 ROLLBACK），
-- 等於 30 萬次掃描整個膨脹的檔案。試跑時表是同一個交易裡剛建的、乾淨的，所以沒發現（踩過的坑第五節）。
-- 改法：不靠規劃器的估計——
--   1. 5,000 筆以內（一般編輯）：照舊依編號算；加進清單改用 ON CONFLICT DO NOTHING（靠主鍵，不做對照）
--   2. 很多筆或全部：整批重算；有效值先放進有主鍵的暫存表，刪、加都用索引對
CREATE OR REPLACE FUNCTION core.sensitive_refresh(p_ids bigint[]) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE n integer := 0; k integer;
BEGIN
  IF p_ids IS NOT NULL AND cardinality(p_ids) = 0 THEN
    RETURN 0;
  END IF;
  IF p_ids IS NOT NULL AND cardinality(p_ids) <= 5000 THEN
    EXECUTE $q$
      WITH cur AS (SELECT DISTINCT r.feature_id AS id FROM core.v_sensitive_rule r WHERE r.feature_id = ANY ($1)),
      del AS (
        DELETE FROM core.feature_sensitive s
        WHERE s.feature_id = ANY ($1) AND NOT EXISTS (SELECT 1 FROM cur WHERE cur.id = s.feature_id)
        RETURNING 1),
      ins AS (
        INSERT INTO core.feature_sensitive (feature_id) SELECT cur.id FROM cur
        ON CONFLICT (feature_id) DO NOTHING
        RETURNING 1)
      SELECT ((SELECT count(*) FROM del) + (SELECT count(*) FROM ins))::integer
    $q$ INTO n USING p_ids;
    RETURN n;
  END IF;
  CREATE TEMP TABLE IF NOT EXISTS sens_cur (id bigint PRIMARY KEY) ON COMMIT DROP;
  TRUNCATE sens_cur;
  INSERT INTO sens_cur SELECT DISTINCT r.feature_id FROM core.v_sensitive_rule r;
  DELETE FROM core.feature_sensitive s WHERE NOT EXISTS (SELECT 1 FROM sens_cur c WHERE c.id = s.feature_id);
  GET DIAGNOSTICS k = ROW_COUNT;
  n := k;
  INSERT INTO core.feature_sensitive (feature_id) SELECT c.id FROM sens_cur c ON CONFLICT (feature_id) DO NOTHING;
  GET DIAGNOSTICS k = ROW_COUNT;
  RETURN n + k;
END $$;
REVOKE ALL ON FUNCTION core.sensitive_refresh(bigint[]) FROM PUBLIC;

-- ============================================================
-- 2. 讀
-- ============================================================
-- 2a. edit.shape、edit.feature：原定義包成子查詢，外面加過濾（欄位不變，INSTEAD OF 觸發器保留）。
--     過濾寫成最外層的 NOT EXISTS（反向連結；0119、踩過的坑第五節）
DO $$
DECLARE def text; cols text;
BEGIN
  def := rtrim(btrim(pg_get_viewdef('edit.shape'::regclass, true)), ';');
  SELECT string_agg(CASE a.attname
           WHEN 'shared_with' THEN $c$CASE WHEN s.shared_with IS NULL OR core.sens_scope() = 'all' THEN s.shared_with ELSE edit.drop_hidden(s.shared_with) END AS shared_with$c$
           WHEN 'shared_by' THEN $c$CASE WHEN core.sens_scope() = 'all' OR s.shared_with IS NULL THEN s.shared_by
                ELSE (SELECT string_agg(COALESCE(e ->> 'name', '#' || (e ->> 'id')), '、' ORDER BY (e ->> 'id')::bigint)
                      FROM jsonb_array_elements(edit.drop_hidden(s.shared_with)) e) END AS shared_by$c$
           ELSE format('s.%I', a.attname) END, ', ' ORDER BY a.attnum)
  INTO cols FROM pg_attribute a WHERE a.attrelid = 'edit.shape'::regclass AND a.attnum > 0 AND NOT a.attisdropped;
  EXECUTE format($v$CREATE OR REPLACE VIEW edit.shape AS SELECT %s FROM (%s) s
WHERE NOT EXISTS (SELECT 1 FROM core.feature_sensitive x WHERE x.feature_id = s.feature_id AND core.sens_scope() <> 'all')$v$, cols, def);   -- 改壞開關 sens_edit_read_open

  def := rtrim(btrim(pg_get_viewdef('edit.feature'::regclass, true)), ';');
  SELECT string_agg(format('s.%I', a.attname), ', ' ORDER BY a.attnum)
  INTO cols FROM pg_attribute a WHERE a.attrelid = 'edit.feature'::regclass AND a.attnum > 0 AND NOT a.attisdropped;
  EXECUTE format($v$CREATE OR REPLACE VIEW edit.feature AS SELECT %s FROM (%s) s
WHERE NOT EXISTS (SELECT 1 FROM core.feature_sensitive x WHERE x.feature_id = s.id AND core.sens_scope() <> 'all')$v$, cols, def);
END $$;
COMMENT ON VIEW edit.shape IS '通用編輯：每個（圖徵、形狀、角色）一列（0074）；0120 起依 core.sens_scope() 過濾機敏（共用形狀的其他圖徵也濾）';
COMMENT ON VIEW edit.feature IS '通用編輯的圖徵（0074）；0120 起依 core.sens_scope() 過濾機敏（located_in 保留編號，見 0120 檔頭）';

-- 2b. 依編號讀的函式：原本的改名成 *_all（只給這裡的外殼呼叫），同名的外殼看不到時回 NULL、清單裡的機敏拿掉
DO $$
BEGIN
  IF to_regprocedure('edit.feature_relations_all(bigint)') IS NULL THEN
    ALTER FUNCTION edit.feature_relations(bigint) RENAME TO feature_relations_all;
    ALTER FUNCTION edit.feature_shapes(bigint) RENAME TO feature_shapes_all;
    ALTER FUNCTION edit.locate_feature(bigint) RENAME TO locate_feature_all;
    ALTER FUNCTION edit.active_parts_of(bigint) RENAME TO active_parts_of_all;
    ALTER FUNCTION edit.feature_attrs(bigint) RENAME TO feature_attrs_all;
  END IF;
END $$;
REVOKE ALL ON FUNCTION edit.feature_relations_all(bigint), edit.feature_shapes_all(bigint), edit.locate_feature_all(bigint),
                       edit.active_parts_of_all(bigint), edit.feature_attrs_all(bigint) FROM PUBLIC, fgis_app;

CREATE OR REPLACE FUNCTION edit.feature_relations(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT (SELECT jsonb_object_agg(k, edit.drop_hidden(v)) FROM jsonb_each(edit.feature_relations_all(p_id)) e (k, v))
  WHERE NOT edit.hidden(p_id)   -- 改壞開關 sens_edit_read_open（外殼）
$$;
CREATE OR REPLACE FUNCTION edit.feature_shapes(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT CASE WHEN s IS NULL OR jsonb_typeof(s) <> 'array' THEN s
              ELSE COALESCE((SELECT jsonb_agg(CASE WHEN x ? 'sharedWith' THEN jsonb_set(x, '{sharedWith}', COALESCE(edit.drop_hidden(x -> 'sharedWith'), 'null'))
                                                   ELSE x END ORDER BY o)
                             FROM jsonb_array_elements(s) WITH ORDINALITY y (x, o)), '[]') END
  FROM (SELECT edit.feature_shapes_all(p_id) AS s) t
  WHERE NOT edit.hidden(p_id)
$$;
CREATE OR REPLACE FUNCTION edit.locate_feature(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT edit.locate_feature_all(p_id) WHERE NOT edit.hidden(p_id)
$$;
CREATE OR REPLACE FUNCTION edit.active_parts_of(p_id bigint) RETURNS TABLE (id bigint, name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT a.id, a.name FROM edit.active_parts_of_all(p_id) a WHERE NOT edit.hidden(p_id) AND NOT edit.hidden(a.id)
$$;
-- 屬性：沒有 view_r 時受限欄位拿掉（同 0118 core.feature_attrs_scoped 的做法）
CREATE OR REPLACE FUNCTION edit.feature_attrs(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT CASE WHEN a IS NULL OR jsonb_typeof(a) <> 'array' THEN a
              ELSE COALESCE((SELECT jsonb_agg(c || jsonb_build_object('fields', core.drop_restricted(c -> 'fields')) ORDER BY o)
                             FROM jsonb_array_elements(a) WITH ORDINALITY x (c, o)), '[]') END
  FROM (SELECT edit.feature_attrs_all(p_id) AS a) t
  WHERE NOT edit.hidden(p_id)
$$;
-- 機敏狀態（0117）：看不到的回 NULL
CREATE OR REPLACE FUNCTION edit.feature_sensitive(p_feature bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object(
    'mark', f.sensitive_mark,
    'effective', EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = f.id),
    -- 原因：[{code, name}]（名稱是中文，前端依代碼換成介面語言）
    'types', COALESCE((SELECT jsonb_agg(DISTINCT jsonb_build_object('code', t.code, 'name', t.name_zh))
                       FROM core.feature_class c JOIN core.feature_type t ON t.code = c.type_code
                       WHERE c.feature_id = f.id AND t.sensitive_eff), '[]'),
    'layers', COALESCE((SELECT jsonb_agg(DISTINCT jsonb_build_object('code', l.code, 'name', l.name_zh)) FROM core.feature_class c
                        JOIN core.map_layer l ON l.sensitive AND l.code = ANY (core.main_layers(split_part(c.type_code, '.', 1)))
                        WHERE c.feature_id = f.id AND c.is_primary), '[]'))
  FROM core.feature f WHERE f.id = p_feature AND NOT edit.hidden(p_feature)
$$;
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['edit.feature_relations(bigint)', 'edit.feature_shapes(bigint)', 'edit.locate_feature(bigint)',
                           'edit.active_parts_of(bigint)', 'edit.feature_attrs(bigint)', 'edit.feature_sensitive(bigint)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO fgis_app', f);
  END LOOP;
END $$;

-- ============================================================
-- 3. 改：寫入防線
-- ============================================================
-- 操作者要不要擋：是帳號（auth.app_user）、沒有 edit_r 才擋；系統工作（操作者不是帳號）與伺服器端連動（fgis.sens_comove）不擋
CREATE OR REPLACE FUNCTION core.sens_guard_applies() RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE actor text := NULLIF(current_setting('fgis.user', true), '');
BEGIN
  IF actor IS NULL OR COALESCE(current_setting('fgis.sens_comove', true), '') = 'on' THEN
    RETURN false;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.app_user u WHERE u.username = actor) THEN
    RETURN false;
  END IF;
  RETURN NOT 'edit_r' = ANY (auth.actor_permissions(actor));
END $$;
REVOKE ALL ON FUNCTION core.sens_guard_applies() FROM PUBLIC;

CREATE OR REPLACE FUNCTION core.sens_guard_check(p_ids bigint[]) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF cardinality(p_ids) > 0 AND core.sens_guard_applies()
     AND EXISTS (SELECT 1 FROM unnest(p_ids) i JOIN core.feature_sensitive s ON s.feature_id = i) THEN   -- 改壞開關 sens_guard_off
    RAISE EXCEPTION '這筆是機敏資料，只有進階編輯者能改' USING ERRCODE = 'check_violation';
  END IF;
END $$;
REVOKE ALL ON FUNCTION core.sens_guard_check(bigint[]) FROM PUBLIC;

-- 觸發器：TG_ARGV[0]＝表的種類。改前（t80，機敏的有效值還沒依這次的改動重算）與改後（t84，0117 的 t82 重算之後）各查一次
CREATE OR REPLACE FUNCTION core.trg_sens_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE ids bigint[] := '{}';
BEGIN
  IF NOT core.sens_guard_applies() THEN
    RETURN NULL;
  END IF;
  CASE TG_ARGV[0]
    WHEN 'feature' THEN
      IF TG_OP <> 'INSERT' THEN ids := ARRAY(SELECT o.id FROM o); END IF;
    WHEN 'fid' THEN
      IF TG_OP <> 'INSERT' THEN ids := ids || ARRAY(SELECT o.feature_id FROM o); END IF;
      IF TG_OP <> 'DELETE' THEN ids := ids || ARRAY(SELECT n.feature_id FROM n); END IF;
    WHEN 'geom' THEN
      ids := ARRAY(SELECT fg.feature_id FROM core.feature_geom fg JOIN o ON o.id = fg.geom_id);
    WHEN 'rel' THEN
      -- 關係算在起點那一筆（坐落於的地標、Group 的子圖徵）：公開地標結束坐落於機敏建物照樣可以
      IF TG_OP <> 'INSERT' THEN ids := ids || ARRAY(SELECT o.from_feature FROM o); END IF;
      IF TG_OP <> 'DELETE' THEN ids := ids || ARRAY(SELECT n.from_feature FROM n); END IF;
    ELSE
      RAISE EXCEPTION 'core.trg_sens_guard：不認得的種類 %', TG_ARGV[0];
  END CASE;
  PERFORM core.sens_guard_check(ARRAY(SELECT DISTINCT x FROM unnest(ids) x));
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_sens_guard() FROM PUBLIC;

-- 改後：分類改了之後變成機敏（新增到、或改分類到機敏的分類；使用者決定擋下）
CREATE OR REPLACE FUNCTION core.trg_sens_guard_after() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF core.sens_guard_applies() THEN
    IF EXISTS (SELECT 1 FROM n JOIN core.feature_sensitive s ON s.feature_id = n.feature_id) THEN   -- 改壞開關 sens_guard_after_off
      RAISE EXCEPTION '這個分類是機敏的，只有進階編輯者能用' USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_sens_guard_after() FROM PUBLIC;

-- 受限欄位的值：只有 edit_r 能改（core.feature_class.attrs 的鍵是欄位編號）
-- 依 TG_OP 分開寫：新增只有 n，同一條語句提到 o 會編譯失敗（relation "o" does not exist；0117 踩過）
CREATE OR REPLACE FUNCTION core.trg_restricted_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE hit boolean;
BEGIN
  IF NOT core.sens_guard_applies() THEN
    RETURN NULL;
  END IF;
  IF TG_OP = 'INSERT' THEN
    hit := EXISTS (SELECT 1 FROM n CROSS JOIN core.v_restricted_attr_keys k WHERE (n.attrs -> k.k) IS NOT NULL);
  ELSE
    hit := EXISTS (SELECT 1 FROM n LEFT JOIN o ON o.feature_id = n.feature_id AND o.type_code = n.type_code
                   CROSS JOIN core.v_restricted_attr_keys k
                   WHERE (n.attrs -> k.k) IS DISTINCT FROM (o.attrs -> k.k));
  END IF;
  IF hit THEN   -- 改壞開關 sens_attr_guard_off
    RAISE EXCEPTION '受限欄位只有進階編輯者能改' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_restricted_guard() FROM PUBLIC;

DO $$
DECLARE r record; ev text;
BEGIN
  FOR r IN SELECT * FROM (VALUES
      ('core.feature', 'feature', ARRAY['UPDATE', 'DELETE']),
      ('core.feature_class', 'fid', ARRAY['INSERT', 'UPDATE', 'DELETE']),
      ('core.feature_geom', 'fid', ARRAY['INSERT', 'UPDATE', 'DELETE']),
      ('core.geom', 'geom', ARRAY['UPDATE', 'DELETE']),
      ('core.feature_name', 'fid', ARRAY['INSERT', 'UPDATE', 'DELETE']),
      ('core.feature_relation', 'rel', ARRAY['INSERT', 'UPDATE', 'DELETE'])) v (tbl, kind, evs) LOOP
    FOREACH ev IN ARRAY r.evs LOOP
      EXECUTE format('DROP TRIGGER IF EXISTS %I ON %s', 't80_sens_guard_' || lower(left(ev, 1)), r.tbl);
      EXECUTE format('CREATE TRIGGER %I AFTER %s ON %s REFERENCING %s FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sens_guard(%L)',
                     't80_sens_guard_' || lower(left(ev, 1)), ev, r.tbl,
                     CASE ev WHEN 'INSERT' THEN 'NEW TABLE AS n' WHEN 'DELETE' THEN 'OLD TABLE AS o' ELSE 'OLD TABLE AS o NEW TABLE AS n' END,
                     r.kind);
    END LOOP;
  END LOOP;
END $$;
DROP TRIGGER IF EXISTS t84_sens_guard_after_i ON core.feature_class;
DROP TRIGGER IF EXISTS t84_sens_guard_after_u ON core.feature_class;
CREATE TRIGGER t84_sens_guard_after_i AFTER INSERT ON core.feature_class REFERENCING NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sens_guard_after();
CREATE TRIGGER t84_sens_guard_after_u AFTER UPDATE ON core.feature_class REFERENCING OLD TABLE AS o NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sens_guard_after();
DROP TRIGGER IF EXISTS t80_restricted_guard_i ON core.feature_class;
DROP TRIGGER IF EXISTS t80_restricted_guard_u ON core.feature_class;
CREATE TRIGGER t80_restricted_guard_i AFTER INSERT ON core.feature_class REFERENCING NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_restricted_guard();
CREATE TRIGGER t80_restricted_guard_u AFTER UPDATE ON core.feature_class REFERENCING OLD TABLE AS o NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_restricted_guard();

-- ============================================================
-- 4. 共端點連動到看不到的機敏形狀（伺服器端）
-- ============================================================
-- 把 g 裡與 olds[i] 相距 tol 內的頂點換成 news[i]（點、線、面、多部件都可以；其他頂點不動）
CREATE OR REPLACE FUNCTION edit.move_vertices(g geometry, olds geometry[], news geometry[], tol double precision) RETURNS geometry
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE t text := GeometryType(g); parts geometry[]; rings geometry[]; ln geometry; p geometry; i int; j int;
BEGIN
  IF t IN ('MULTIPOINT', 'MULTILINESTRING', 'MULTIPOLYGON', 'GEOMETRYCOLLECTION') THEN
    parts := ARRAY(SELECT edit.move_vertices(d.geom, olds, news, tol) FROM ST_Dump(g) d ORDER BY d.path);
    RETURN ST_SetSRID(ST_Collect(parts), ST_SRID(g));
  ELSIF t = 'POLYGON' THEN
    -- 環要用線（ST_ExteriorRing、ST_InteriorRingN）：ST_DumpRings 拆出來的仍是面，遞迴下去不會停（stack depth limit exceeded）
    rings := ARRAY[edit.move_vertices(ST_ExteriorRing(g), olds, news, tol)]
             || ARRAY(SELECT edit.move_vertices(ST_InteriorRingN(g, gs.k), olds, news, tol) FROM generate_series(1, ST_NumInteriorRings(g)) gs (k) ORDER BY gs.k);
    RETURN ST_SetSRID(ST_MakePolygon(rings[1], rings[2:]), ST_SRID(g));
  ELSIF t = 'LINESTRING' THEN
    ln := g;
    FOR i IN 1 .. ST_NPoints(g) LOOP
      p := ST_PointN(g, i);
      FOR j IN 1 .. cardinality(olds) LOOP
        IF ST_DWithin(p, olds[j], tol) THEN
          ln := ST_SetPoint(ln, i - 1, news[j]);
          EXIT;
        END IF;
      END LOOP;
    END LOOP;
    RETURN ln;
  ELSIF t = 'POINT' THEN
    FOR j IN 1 .. cardinality(olds) LOOP
      IF ST_DWithin(g, olds[j], tol) THEN
        RETURN ST_SetSRID(news[j], ST_SRID(g));
      END IF;
    END LOOP;
    RETURN g;
  END IF;
  RETURN g;
END $$;
REVOKE ALL ON FUNCTION edit.move_vertices(geometry, geometry[], geometry[], double precision) FROM PUBLIC;

-- 形狀 p_gid（圖層 p_layer）從 p_old 改成 p_new 時，看不到的機敏形狀共用舊頂點的跟著移。回傳移了幾個形狀
CREATE OR REPLACE FUNCTION edit.comove_hidden(p_gid bigint, p_layer text, p_old geometry, p_new geometry) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  tol double precision := core.setting_value('edit.shared_vertex_m');
  moved_tol double precision := core.setting_value('edit.geom_moved_m');
  o geometry[]; nw geometry[]; olds geometry[] := '{}'; news geometry[] := '{}'; i int; n int := 0; r record; ng geometry;
BEGIN
  -- 看得到機敏的人：前端已經一起移了。沒有任何機敏圖徵時不用算（每次存形狀都會進來）
  IF core.sens_scope() = 'all' OR NOT EXISTS (SELECT 1 FROM core.feature_sensitive) THEN
    RETURN 0;
  END IF;
  o := ARRAY(SELECT d.geom FROM ST_DumpPoints(p_old) d ORDER BY d.path);
  nw := ARRAY(SELECT d.geom FROM ST_DumpPoints(p_new) d ORDER BY d.path);
  IF cardinality(o) <> cardinality(nw) THEN
    RETURN 0;   -- 頂點數變了（加點、刪點、聚合）：對不出舊點到新點，不連動
  END IF;
  FOR i IN 1 .. cardinality(o) LOOP
    IF NOT ST_DWithin(o[i], nw[i], moved_tol) THEN
      olds := olds || o[i];
      news := news || nw[i];
    END IF;
  END LOOP;
  IF cardinality(olds) = 0 THEN
    RETURN 0;
  END IF;
  PERFORM set_config('fgis.sens_comove', 'on', true);
  -- 從機敏清單出發（機敏的通常很少）：不從範圍找起，移大面積的形狀時才不會碰到範圍內成千上萬個形狀
  FOR r IN
    SELECT DISTINCT g.id, g.geom
    FROM core.feature_sensitive s
    JOIN core.feature f ON f.id = s.feature_id AND f.status = 'active'
    JOIN core.feature_geom fg ON fg.feature_id = f.id
    JOIN core.geom g ON g.id = fg.geom_id
    JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
    WHERE g.id <> p_gid
      AND g.geom && ST_Expand(ST_Collect(olds), tol)
      AND (core.shape_layer(COALESCE(fg.type_code, pc.type_code), fg.role) = p_layer
           OR EXISTS (SELECT 1 FROM core.layer_link k
                      WHERE (k.layer_a = p_layer AND k.layer_b = core.shape_layer(COALESCE(fg.type_code, pc.type_code), fg.role))
                         OR (k.layer_b = p_layer AND k.layer_a = core.shape_layer(COALESCE(fg.type_code, pc.type_code), fg.role))))
    ORDER BY g.id
  LOOP
    ng := edit.move_vertices(r.geom, olds, news, tol);
    IF NOT ST_Equals(ng, r.geom) AND ST_IsValid(ng) THEN
      UPDATE core.geom SET geom = ng WHERE id = r.id;   -- 改壞開關 sens_comove_off
      n := n + 1;
    END IF;
  END LOOP;
  PERFORM set_config('fgis.sens_comove', '', true);
  RETURN n;
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('fgis.sens_comove', '', true);
  RAISE;
END $$;
REVOKE ALL ON FUNCTION edit.comove_hidden(bigint, text, geometry, geometry) FROM PUBLIC;

-- edit.trg_shape：0088 的本體，改了幾何之後呼叫 edit.comove_hidden（CREATE OR REPLACE 保留觸發器與權限）
CREATE OR REPLACE FUNCTION edit.trg_shape() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  gid bigint;
  ng  geometry;
  x   bigint;
  who text;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION '要拿掉一個形狀請用 edit.remove_shape（要比對圖徵與形狀的版本號）';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.feature_id IS NULL THEN
      RAISE EXCEPTION '請指定要加形狀的圖徵';
    END IF;
    PERFORM set_config('fgis.edit_self', NEW.feature_id::text, true);
    PERFORM edit.require_generic(NEW.feature_id);
    PERFORM edit.check_version(NEW.feature_id, NEW.feature_base_version);
    IF (SELECT status FROM core.feature WHERE id = NEW.feature_id) = 'merged' THEN
      RAISE EXCEPTION '已合併的圖徵不能再修改';
    END IF;
    gid := edit.add_shape(NEW.feature_id, NEW.role, NEW.geom, NEW.own_type, NEW.as_shape);
    PERFORM edit.bump_version(NEW.feature_id, true);
    NEW.id := gid;
    NEW.version := (SELECT version FROM core.geom WHERE id = gid);
    NEW.feature_version := (SELECT version FROM core.feature WHERE id = NEW.feature_id);
    RETURN NEW;
  END IF;

  -- UPDATE：改形狀、單線標記（比對形狀的版本號；圖徵的版本號不動，只更新最後修改者，同水系 0047）
  PERFORM set_config('fgis.edit_self', OLD.feature_id::text, true);
  PERFORM edit.require_generic(OLD.feature_id);
  -- 0088：共用的面只能由畫它的那筆改（路口面在道路那一邊只能看，使用者 2026-11-11）；改壞開關 shared_road_edit_ok
  IF NOT OLD.drawn THEN
    SELECT COALESCE(f.name, '#' || f.id) INTO who
    FROM core.feature_geom fg JOIN core.feature f ON f.id = fg.feature_id
    WHERE fg.geom_id = OLD.id AND fg.drawn ORDER BY fg.feature_id LIMIT 1;
    RAISE EXCEPTION '這是共用的面，由「%」畫：在道路底下只能看，要改請選路口再改', COALESCE(who, '#' || OLD.id);
  END IF;
  PERFORM edit.check_geom_version(OLD.id, NEW.base_version);   -- 改壞開關 shape_version_unchecked
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.feature_id IS DISTINCT FROM OLD.feature_id OR NEW.role IS DISTINCT FROM OLD.role THEN
    RAISE EXCEPTION '形狀的 id、所屬圖徵、角色不可修改';
  END IF;
  IF NEW.own_type IS DISTINCT FROM OLD.own_type THEN
    RAISE EXCEPTION '形狀自己的分類不能在這裡改';
  END IF;
  IF NEW.as_shape IS DISTINCT FROM OLD.as_shape THEN
    IF OLD.role <> 'centerline' THEN
      RAISE EXCEPTION '只有中心線可以標成單線';
    END IF;
    UPDATE core.feature_geom SET as_shape = NEW.as_shape WHERE feature_id = OLD.feature_id AND geom_id = OLD.id AND role = OLD.role;
    PERFORM edit.touch_feature(OLD.feature_id);
  END IF;
  ng := edit.check_shape(NEW.geom, OLD.role);
  IF edit.geom_moved(OLD.geom, ng) THEN
    UPDATE core.geom SET geom = ng, method_code = 'manual_digitize' WHERE id = OLD.id;
    -- 共用這個形狀的每一筆都更新最後修改者（形狀的版本號已經加一）
    FOR x IN SELECT DISTINCT feature_id FROM core.feature_geom WHERE geom_id = OLD.id ORDER BY 1 LOOP
      PERFORM edit.touch_feature(x);
    END LOOP;
    -- 0120：看不到的機敏形狀共用舊頂點的跟著移（伺服器端連動；使用者 2026-11-26 決定）
    PERFORM edit.comove_hidden(OLD.id, OLD.layer, OLD.geom, ng);
  END IF;
  NEW.version := (SELECT version FROM core.geom WHERE id = OLD.id);
  RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION edit.trg_shape() FROM PUBLIC;
