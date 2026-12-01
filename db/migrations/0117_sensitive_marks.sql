-- 0117 機敏標記（開發期程第 7 項 P2；決策紀錄第 44 條第 10、13 節；使用者 2026-11-25 決定）
--
-- 圖徵的「有效機敏」＝下面任一個成立：
--   1. 分類：它的任何一個分類（自己或上層）設了機敏（core.feature_type.sensitive；有效值 sensitive_eff 由觸發器維護，同 0029 hidden_eff）。
--   2. 逐筆：圖徵自己標了機敏（core.feature.sensitive_mark；編輯頁設，要進階編輯者）。
--   3. 圖層：它的主要分類畫在設了機敏的圖層（core.map_layer.sensitive）。使用者決定「依主要分類算」：
--      內建圖層一個主要分類拆成兩層的（水系面／線、地標點／範圍），設了其中一層就是整個主要分類都算。
-- 受限欄位：core.type_attr_def.restricted（圖徵照常公開，只有那個欄位的值要進階檢視）。
--
-- 有效值存在另一張表 core.feature_sensitive（有列＝機敏），不寫在 core.feature：
-- 重算時不會動到圖徵的版本號（編輯頁開著的人不會因為別人改了分類的機敏而存檔衝突），也只有變動的那幾筆會觸發重做圖磚。
-- 規則只寫在 core.v_sensitive_rule 一處；所有地方只讀 core.feature_sensitive。
--
-- 這一支只有標記，讀取隔離（沒權限的看不到）在 0118；使用者決定 P2、P3 一起上線。
-- 冒煙測試第 302～305 項；改壞開關 sens_type_no_inherit、sens_layer_off、sens_mark_off、sens_set_open。

SET LOCAL fgis.source = 'seed:0117';
SET LOCAL fgis.reason = '0117 機敏標記（決策紀錄第 44 條 P2）';

-- ============================================================
-- 1. 標記的欄位
-- ============================================================
ALTER TABLE core.feature_type ADD COLUMN IF NOT EXISTS sensitive boolean NOT NULL DEFAULT false;
ALTER TABLE core.feature_type ADD COLUMN IF NOT EXISTS sensitive_eff boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN core.feature_type.sensitive IS '這個分類（與底下的細類）是機敏（0117；後台設，要進階管理者）';
COMMENT ON COLUMN core.feature_type.sensitive_eff IS '自己或上層設了機敏（觸發器 t81_sensitive_refresh 維護，不要手動改；0117）';
ALTER TABLE core.map_layer ADD COLUMN IF NOT EXISTS sensitive boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN core.map_layer.sensitive IS '這個圖層收的主要分類都是機敏（0117；依主要分類算，同一主要分類的另一層也算）';
ALTER TABLE core.type_attr_def ADD COLUMN IF NOT EXISTS restricted boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN core.type_attr_def.restricted IS '受限欄位：值要進階檢視才看得到（0117）';
ALTER TABLE core.feature ADD COLUMN IF NOT EXISTS sensitive_mark boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN core.feature.sensitive_mark IS '這一筆自己標了機敏（0117；編輯頁設，要進階編輯者）。有效值看 core.feature_sensitive';

-- ============================================================
-- 2. 分類的有效值（同 0029：分類表只有幾十列，有變就整張重算）
-- ============================================================
CREATE OR REPLACE FUNCTION core.trg_type_sensitive_refresh() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  UPDATE core.feature_type t SET sensitive_eff = x.s
  FROM (
    SELECT c.code,
           EXISTS (SELECT 1 FROM core.feature_type h
                   WHERE h.sensitive
                     AND (c.code = h.code OR left(c.code, length(h.code) + 1) = h.code || '.')) AS s   -- 改壞開關 sens_type_no_inherit
    FROM core.feature_type c
  ) x
  WHERE x.code = t.code AND t.sensitive_eff IS DISTINCT FROM x.s;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_type_sensitive_refresh() FROM PUBLIC;
DROP TRIGGER IF EXISTS t81_sensitive_refresh ON core.feature_type;
CREATE TRIGGER t81_sensitive_refresh AFTER INSERT OR DELETE OR UPDATE OF sensitive, code, parent_code ON core.feature_type
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_type_sensitive_refresh();

-- ============================================================
-- 3. 主要分類畫在哪些圖層（內建：寫在各自的 pub view 裡；新增的：core.map_layer_main）
-- ============================================================
CREATE OR REPLACE FUNCTION core.main_layers(p_main text) RETURNS text[]
LANGUAGE sql STABLE PARALLEL SAFE SET search_path = pg_catalog, pg_temp AS $$
  SELECT CASE p_main
           WHEN 'LMK' THEN ARRAY['landmark_point', 'landmark_area']
           WHEN 'STR' THEN ARRAY['building']
           WHEN 'TRN' THEN ARRAY['transport']
           WHEN 'WTR' THEN ARRAY['water_area', 'water_line']
           ELSE ARRAY(SELECT m.layer_code FROM core.map_layer_main m WHERE m.main_code = p_main)
         END
$$;
REVOKE ALL ON FUNCTION core.main_layers(text) FROM PUBLIC;
COMMENT ON FUNCTION core.main_layers(text) IS '主要分類畫在哪些圖層（0117；內建的對照同 0072 core.builtin_main 與各 pub view）';

-- 設了機敏的圖層收的主要分類
CREATE OR REPLACE VIEW core.v_sensitive_main AS
SELECT t.code FROM core.feature_type t
WHERE t.parent_code IS NULL
  AND EXISTS (SELECT 1 FROM core.map_layer l WHERE l.sensitive AND l.code = ANY (core.main_layers(t.code)));   -- 改壞開關 sens_layer_off
REVOKE ALL ON core.v_sensitive_main FROM PUBLIC;

-- ============================================================
-- 4. 圖徵的有效機敏：規則只寫這裡
-- ============================================================
-- 寫成 view、三組以索引取的集合（逐筆標記、分類機敏、主要分類的圖層機敏），不要寫成「每一筆圖徵各查一次」：
-- 全部重算是三次掃描而不是 32 萬次子查詢；view 一定展開進呼叫端，WHERE feature_id = ANY (…) 推得進三組、用得上索引。
-- （2026-11-26 第一版寫成 SQL 函式、條件 p_ids IS NULL OR f.id = ANY (p_ids)：每次寫入圖徵都掃全部 32 萬筆，
--  冒煙測試從約 7 分鐘變 34 分鐘；踩過的坑第五節）
CREATE OR REPLACE VIEW core.v_sensitive_rule AS
SELECT f.id AS feature_id FROM core.feature f
WHERE f.sensitive_mark   -- 改壞開關 sens_mark_off
UNION
SELECT c.feature_id FROM core.feature_class c JOIN core.feature_type t ON t.code = c.type_code
WHERE t.sensitive_eff
UNION
SELECT c.feature_id FROM core.feature_class c JOIN core.v_sensitive_main m ON m.code = split_part(c.type_code, '.', 1)
WHERE c.is_primary;
REVOKE ALL ON core.v_sensitive_rule FROM PUBLIC;
COMMENT ON VIEW core.v_sensitive_rule IS
  '有效機敏的圖徵，規則只寫這裡（0117）：逐筆標記、任一分類（含上層）機敏、主要分類所在的圖層機敏。結果存在 core.feature_sensitive';

CREATE TABLE IF NOT EXISTS core.feature_sensitive (
  feature_id bigint PRIMARY KEY REFERENCES core.feature (id) ON DELETE CASCADE
);
COMMENT ON TABLE core.feature_sensitive IS '有效機敏的圖徵（0117；有列＝機敏）。由觸發器依 core.v_sensitive_rule 維護，不要手動改';
REVOKE ALL ON core.feature_sensitive FROM PUBLIC;

-- 重算一批（NULL＝全部、空陣列＝不用算）：只增刪有變的列（沒變的不碰，不會觸發重做圖磚）。
-- 用 EXECUTE：每次依實際的 p_ids 規劃（NULL 的條件消掉、給定時走索引），不會落到通用計畫去掃全部
CREATE OR REPLACE FUNCTION core.sensitive_refresh(p_ids bigint[]) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE n integer;
BEGIN
  IF p_ids IS NOT NULL AND cardinality(p_ids) = 0 THEN
    RETURN 0;
  END IF;
  EXECUTE $q$
    WITH cur AS (SELECT DISTINCT r.feature_id AS id FROM core.v_sensitive_rule r WHERE $1 IS NULL OR r.feature_id = ANY ($1)),
    del AS (
      DELETE FROM core.feature_sensitive s
      WHERE ($1 IS NULL OR s.feature_id = ANY ($1)) AND NOT EXISTS (SELECT 1 FROM cur WHERE cur.id = s.feature_id)
      RETURNING 1),
    ins AS (
      INSERT INTO core.feature_sensitive (feature_id)
      SELECT cur.id FROM cur WHERE NOT EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = cur.id)
      RETURNING 1)
    SELECT ((SELECT count(*) FROM del) + (SELECT count(*) FROM ins))::integer
  $q$ INTO n USING p_ids;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION core.sensitive_refresh(bigint[]) FROM PUBLIC;

-- 圖徵層級的改動：只重算真的可能改變結果的那幾筆（逐筆標記、分類、主分類有變）；其他寫入（名稱、屬性）直接跳過
CREATE OR REPLACE FUNCTION core.trg_sensitive_feature() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE ids bigint[];
BEGIN
  IF TG_ARGV[0] = 'feature' THEN
    IF TG_OP = 'INSERT' THEN
      ids := ARRAY(SELECT n.id FROM n WHERE n.sensitive_mark);   -- 分類由 feature_class 的觸發器算
    ELSE
      ids := ARRAY(SELECT n.id FROM n JOIN o ON o.id = n.id WHERE n.sensitive_mark IS DISTINCT FROM o.sensitive_mark);
    END IF;
  ELSIF TG_OP = 'INSERT' THEN
    ids := ARRAY(SELECT DISTINCT n.feature_id FROM n);
  ELSIF TG_OP = 'DELETE' THEN
    -- 圖徵被刪掉時（ON DELETE CASCADE 先刪分類）就不用算了
    ids := ARRAY(SELECT DISTINCT o.feature_id FROM o WHERE EXISTS (SELECT 1 FROM core.feature f WHERE f.id = o.feature_id));
  ELSE   -- feature_class 的 UPDATE：分類或主分類有變的才算（只改屬性的跳過）
    ids := ARRAY(SELECT DISTINCT x.feature_id FROM (
                   (SELECT o.feature_id, o.type_code, o.is_primary FROM o EXCEPT SELECT n.feature_id, n.type_code, n.is_primary FROM n)
                   UNION ALL
                   (SELECT n.feature_id, n.type_code, n.is_primary FROM n EXCEPT SELECT o.feature_id, o.type_code, o.is_primary FROM o)) x);
  END IF;
  PERFORM core.sensitive_refresh(ids);
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_sensitive_feature() FROM PUBLIC;

-- 分類的有效值變了（t81 改 sensitive_eff 時觸發）：只重算掛在那些分類的圖徵；最上層變了（主要分類的圖層）才全部重算。
-- 新增、刪除分類不用算（新分類底下還沒有圖徵，有圖徵的分類刪不掉）
CREATE OR REPLACE FUNCTION core.trg_sensitive_type() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE codes text[];
BEGIN
  IF EXISTS (SELECT 1 FROM n JOIN o ON o.code = n.code
             WHERE (n.parent_code IS NULL) IS DISTINCT FROM (o.parent_code IS NULL)) THEN
    PERFORM core.sensitive_refresh(NULL);
    RETURN NULL;
  END IF;
  codes := ARRAY(SELECT n.code FROM n JOIN o ON o.code = n.code WHERE n.sensitive_eff IS DISTINCT FROM o.sensitive_eff);
  IF cardinality(codes) > 0 THEN
    PERFORM core.sensitive_refresh(ARRAY(SELECT DISTINCT c.feature_id FROM core.feature_class c WHERE c.type_code = ANY (codes)));
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_sensitive_type() FROM PUBLIC;

-- 圖層的機敏、主要分類收進哪個圖層：牽涉到機敏圖層時才全部重算（一般的新增圖層、改順序、改名稱跳過）
CREATE OR REPLACE FUNCTION core.trg_sensitive_layer() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE hit boolean;
BEGIN
  -- 依 TG_OP 分開寫：同一條語句裡同時提到 n 與 o，新增（只有 n）、刪除（只有 o）時編譯就失敗（relation "o" does not exist）
  IF TG_TABLE_NAME = 'map_layer' THEN
    IF TG_OP = 'INSERT' THEN
      hit := EXISTS (SELECT 1 FROM n WHERE n.sensitive);
    ELSIF TG_OP = 'DELETE' THEN
      hit := EXISTS (SELECT 1 FROM o WHERE o.sensitive);
    ELSE
      hit := EXISTS (SELECT 1 FROM n JOIN o ON o.code = n.code WHERE n.sensitive IS DISTINCT FROM o.sensitive)
             OR EXISTS (SELECT 1 FROM n WHERE n.sensitive AND NOT EXISTS (SELECT 1 FROM o WHERE o.code = n.code));
    END IF;
  ELSE   -- map_layer_main：前後牽涉到的圖層有機敏的
    IF TG_OP = 'INSERT' THEN
      hit := EXISTS (SELECT 1 FROM n JOIN core.map_layer l ON l.code = n.layer_code WHERE l.sensitive);
    ELSIF TG_OP = 'DELETE' THEN
      hit := EXISTS (SELECT 1 FROM o JOIN core.map_layer l ON l.code = o.layer_code WHERE l.sensitive);
    ELSE
      hit := EXISTS (SELECT 1 FROM n JOIN core.map_layer l ON l.code = n.layer_code WHERE l.sensitive)
             OR EXISTS (SELECT 1 FROM o JOIN core.map_layer l ON l.code = o.layer_code WHERE l.sensitive);
    END IF;
  END IF;
  IF hit THEN
    PERFORM core.sensitive_refresh(NULL);
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_sensitive_layer() FROM PUBLIC;

DROP TRIGGER IF EXISTS t82_sensitive_i ON core.feature;
DROP TRIGGER IF EXISTS t82_sensitive_u ON core.feature;
CREATE TRIGGER t82_sensitive_i AFTER INSERT ON core.feature REFERENCING NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_feature('feature');
CREATE TRIGGER t82_sensitive_u AFTER UPDATE ON core.feature REFERENCING OLD TABLE AS o NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_feature('feature');
DROP TRIGGER IF EXISTS t82_sensitive_i ON core.feature_class;
DROP TRIGGER IF EXISTS t82_sensitive_u ON core.feature_class;
DROP TRIGGER IF EXISTS t82_sensitive_d ON core.feature_class;
CREATE TRIGGER t82_sensitive_i AFTER INSERT ON core.feature_class REFERENCING NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_feature('class');
CREATE TRIGGER t82_sensitive_u AFTER UPDATE ON core.feature_class REFERENCING OLD TABLE AS o NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_feature('class');
CREATE TRIGGER t82_sensitive_d AFTER DELETE ON core.feature_class REFERENCING OLD TABLE AS o
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_feature('class');
-- 有轉換表的觸發器不能指定欄位（UPDATE OF），由函式自己比對
DROP TRIGGER IF EXISTS t83_sensitive_all ON core.feature_type;
DROP TRIGGER IF EXISTS t83_sensitive_u ON core.feature_type;
CREATE TRIGGER t83_sensitive_u AFTER UPDATE ON core.feature_type REFERENCING OLD TABLE AS o NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_type();
DROP TRIGGER IF EXISTS t83_sensitive_all ON core.map_layer;
DROP TRIGGER IF EXISTS t83_sensitive_i ON core.map_layer;
DROP TRIGGER IF EXISTS t83_sensitive_u ON core.map_layer;
DROP TRIGGER IF EXISTS t83_sensitive_d ON core.map_layer;
CREATE TRIGGER t83_sensitive_i AFTER INSERT ON core.map_layer REFERENCING NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_layer();
CREATE TRIGGER t83_sensitive_u AFTER UPDATE ON core.map_layer REFERENCING OLD TABLE AS o NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_layer();
CREATE TRIGGER t83_sensitive_d AFTER DELETE ON core.map_layer REFERENCING OLD TABLE AS o
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_layer();
DROP TRIGGER IF EXISTS t83_sensitive_all ON core.map_layer_main;
DROP TRIGGER IF EXISTS t83_sensitive_i ON core.map_layer_main;
DROP TRIGGER IF EXISTS t83_sensitive_u ON core.map_layer_main;
DROP TRIGGER IF EXISTS t83_sensitive_d ON core.map_layer_main;
CREATE TRIGGER t83_sensitive_i AFTER INSERT ON core.map_layer_main REFERENCING NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_layer();
CREATE TRIGGER t83_sensitive_u AFTER UPDATE ON core.map_layer_main REFERENCING OLD TABLE AS o NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_layer();
CREATE TRIGGER t83_sensitive_d AFTER DELETE ON core.map_layer_main REFERENCING OLD TABLE AS o
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_sensitive_layer();

-- 不寫異動紀錄：這是由規則算出來的值（同 0096 出現級的自動重算），誰改了什麼記在來源（core.feature 的逐筆標記、
-- core.feature_type／core.map_layer／core.map_layer_main 的設定）。逐列寫的話，大分類設成機敏（30 萬筆）一次就寫 30 萬列
-- （2026-11-26 實測設定 47 秒、取消 29 秒）。
DROP TRIGGER IF EXISTS t90_change_log ON core.feature_sensitive;
-- 圖磚：照 0100 第 7 節，圖徵層級只重做相關的格（超過 5,000 筆由 tile.mark 整批重做）；清 Martin 快取
DROP TRIGGER IF EXISTS t98_tile_dirty_i ON core.feature_sensitive;
DROP TRIGGER IF EXISTS t98_tile_dirty_d ON core.feature_sensitive;
DROP TRIGGER IF EXISTS t98_tile_dirty_t ON core.feature_sensitive;
CREATE TRIGGER t98_tile_dirty_i AFTER INSERT ON core.feature_sensitive REFERENCING NEW TABLE AS n
  FOR EACH STATEMENT EXECUTE FUNCTION tile.trg_dirty('feature_id');
CREATE TRIGGER t98_tile_dirty_d AFTER DELETE ON core.feature_sensitive REFERENCING OLD TABLE AS o
  FOR EACH STATEMENT EXECUTE FUNCTION tile.trg_dirty('feature_id');
CREATE TRIGGER t98_tile_dirty_t AFTER TRUNCATE ON core.feature_sensitive
  FOR EACH STATEMENT EXECUTE FUNCTION tile.trg_dirty('all');
DROP TRIGGER IF EXISTS t99_tiles_notify ON core.feature_sensitive;
CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON core.feature_sensitive
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify();

-- 分類、圖層只改機敏：不整批重做圖磚（受影響的圖徵由 core.feature_sensitive 的觸發器逐筆標記要重做的格）
CREATE OR REPLACE FUNCTION tile.trg_dirty_unless_names() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public SET jit = off AS $$
BEGIN
  -- 改前、改後各列拿掉不影響圖磚的欄位後一一對得上（多重集合相同）＝只改了英文名稱或機敏：不重做
  IF NOT EXISTS (
    SELECT 1
    FROM (SELECT to_jsonb(o) - ARRAY['name_en', 'updated_at', 'updated_by', 'version', 'sensitive', 'sensitive_eff'] AS j, count(*) AS cnt FROM o GROUP BY 1) a
    FULL JOIN (SELECT to_jsonb(n) - ARRAY['name_en', 'updated_at', 'updated_by', 'version', 'sensitive', 'sensitive_eff'] AS j, count(*) AS cnt FROM n GROUP BY 1) b
      ON a.j = b.j AND a.cnt = b.cnt
    WHERE a.j IS NULL OR b.j IS NULL) THEN
    RETURN NULL;
  END IF;
  PERFORM tile.invalidate_all();
  RETURN NULL;
END $$;
COMMENT ON FUNCTION tile.trg_dirty_unless_names() IS
  '全面性設定表的更新：只改了英文名稱、機敏（與修改時間、修改者、版本號）不整批重做圖磚，其他照舊全部重做（0109、0117）';
REVOKE ALL ON FUNCTION tile.trg_dirty_unless_names() FROM PUBLIC;
-- core.map_layer 的 t98_tile_dirty_u 已在 0109 改用上面這支

-- ============================================================
-- 5. 設定（後台、編輯頁）：誰能設由資料庫擋
-- ============================================================
CREATE OR REPLACE FUNCTION auth.require_permission(p_actor text, p_need text, p_msg text) RETURNS void
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  IF NOT p_need = ANY (auth.actor_permissions(p_actor)) THEN   -- 改壞開關 sens_set_open
    RAISE EXCEPTION '%', p_msg USING ERRCODE = 'check_violation';
  END IF;
END $$;
REVOKE ALL ON FUNCTION auth.require_permission(text, text, text) FROM PUBLIC;

CREATE OR REPLACE FUNCTION admin.set_type_sensitive(p_actor text, p_code text, p_on boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM auth.require_permission(p_actor, 'admin_r', '機敏設定只有進階管理者能改');
  UPDATE core.feature_type SET sensitive = p_on WHERE code = p_code;
  IF NOT FOUND THEN
    RAISE EXCEPTION '找不到分類「%」', p_code USING ERRCODE = 'no_data_found';
  END IF;
END $$;
REVOKE ALL ON FUNCTION admin.set_type_sensitive(text, text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.set_type_sensitive(text, text, boolean) TO fgis_app;

CREATE OR REPLACE FUNCTION admin.set_layer_sensitive(p_actor text, p_layer text, p_on boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM auth.require_permission(p_actor, 'admin_r', '機敏設定只有進階管理者能改');
  UPDATE core.map_layer SET sensitive = p_on WHERE code = p_layer;
  IF NOT FOUND THEN
    RAISE EXCEPTION '找不到圖層「%」', p_layer USING ERRCODE = 'no_data_found';
  END IF;
END $$;
REVOKE ALL ON FUNCTION admin.set_layer_sensitive(text, text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.set_layer_sensitive(text, text, boolean) TO fgis_app;

CREATE OR REPLACE FUNCTION admin.set_attr_restricted(p_actor text, p_id integer, p_on boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM auth.require_permission(p_actor, 'admin_r', '機敏設定只有進階管理者能改');
  UPDATE core.type_attr_def SET restricted = p_on WHERE id = p_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION '找不到這個屬性欄位' USING ERRCODE = 'no_data_found';
  END IF;
END $$;
REVOKE ALL ON FUNCTION admin.set_attr_restricted(text, integer, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.set_attr_restricted(text, integer, boolean) TO fgis_app;

-- 逐筆：進階編輯者。分類或圖層是機敏的，取消逐筆標記之後仍然是機敏（有效值照規則算）
-- search_path 要有 public：core.feature 的觸發器比較幾何（PostGIS 的運算子在 public），少了就報 operator is not unique: geometry = geometry
CREATE OR REPLACE FUNCTION edit.set_feature_sensitive(p_actor text, p_feature bigint, p_on boolean) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
  PERFORM auth.require_permission(p_actor, 'edit_r', '逐筆的機敏標記只有進階編輯者能改');
  UPDATE core.feature SET sensitive_mark = p_on WHERE id = p_feature AND sensitive_mark IS DISTINCT FROM p_on;
  IF NOT FOUND AND NOT EXISTS (SELECT 1 FROM core.feature WHERE id = p_feature) THEN
    RAISE EXCEPTION '找不到圖徵 #%', p_feature USING ERRCODE = 'no_data_found';
  END IF;
  RETURN EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = p_feature);
END $$;
REVOKE ALL ON FUNCTION edit.set_feature_sensitive(text, bigint, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.set_feature_sensitive(text, bigint, boolean) TO fgis_app;

-- 一筆的機敏狀態與原因（編輯頁的屬性面板顯示）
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
  FROM core.feature f WHERE f.id = p_feature
$$;
REVOKE ALL ON FUNCTION edit.feature_sensitive(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.feature_sensitive(bigint) TO fgis_app;

-- 後台：目前的機敏設定（分類、圖層、受限欄位）與各自影響的筆數
CREATE OR REPLACE FUNCTION admin.sensitive_settings() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', COALESCE((SELECT jsonb_agg(t.code ORDER BY t.code) FROM core.feature_type t WHERE t.sensitive), '[]'),
    'layers', COALESCE((SELECT jsonb_agg(l.code ORDER BY l.code) FROM core.map_layer l WHERE l.sensitive), '[]'),
    'attrs', COALESCE((SELECT jsonb_agg(a.id ORDER BY a.id) FROM core.type_attr_def a WHERE a.restricted), '[]'),
    'features', (SELECT count(*) FROM core.feature_sensitive),
    -- 全部的屬性欄位（後台以搜尋框找欄位名稱或分類，使用者 2026-11-26「下拉式選單不容易尋找」）；欄位定義在 typeCode，細類也有
    'fields', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name_zh, 'typeCode', a.type_code, 'state', a.state)
                                        ORDER BY a.type_code, a.sort_order, a.id)
                        FROM core.type_attr_def a), '[]'))
$$;
REVOKE ALL ON FUNCTION admin.sensitive_settings() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.sensitive_settings() TO fgis_app;

-- 設了會影響幾筆（kind＝type：這個分類與細類；layer：這個圖層的主要分類，連同同一主要分類的另一層）
CREATE OR REPLACE FUNCTION admin.sensitive_impact(p_kind text, p_code text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE mains text[]; n bigint; also text[];
BEGIN
  IF p_kind = 'type' THEN
    SELECT count(DISTINCT c.feature_id) INTO n FROM core.feature_class c
    WHERE c.type_code = p_code OR left(c.type_code, length(p_code) + 1) = p_code || '.';
    RETURN jsonb_build_object('features', n, 'otherLayers', '[]'::jsonb);
  ELSIF p_kind = 'layer' THEN
    mains := ARRAY(SELECT t.code FROM core.feature_type t WHERE t.parent_code IS NULL AND p_code = ANY (core.main_layers(t.code)));
    SELECT count(DISTINCT c.feature_id) INTO n FROM core.feature_class c
    WHERE c.is_primary AND split_part(c.type_code, '.', 1) = ANY (mains);
    also := ARRAY(SELECT DISTINCT x FROM unnest(mains) m, unnest(core.main_layers(m)) x WHERE x <> p_code ORDER BY 1);
    RETURN jsonb_build_object('features', n, 'otherLayers', to_jsonb(also));
  END IF;
  RAISE EXCEPTION '不認得的種類 %', p_kind USING ERRCODE = 'check_violation';
END $$;
REVOKE ALL ON FUNCTION admin.sensitive_impact(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.sensitive_impact(text, text) TO fgis_app;

-- ============================================================
-- 6. 第一次填值（現在都沒有設，結果是空的；照樣跑一次，規則改了重跑也對）
-- ============================================================
UPDATE core.feature_type SET sensitive = sensitive WHERE code = (SELECT min(code) FROM core.feature_type);
SELECT core.sensitive_refresh(NULL);
