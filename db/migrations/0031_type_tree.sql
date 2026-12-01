-- 0031 分類骨幹：代碼與階層脫鉤、七個主要分類、對齊地形資料分類樹（決策紀錄第 20 條；分類候選清單.md）
--
-- 使用者決定（2026-10-16）：
--   1. 代碼與階層脫鉤：代碼是永久不變的編號，上層只記在 parent_code；重整分類樹只改上層、不動圖徵。
--      主要分類仍是代碼的第一段（LMK、STR…），由觸發器檢查——「是不是地標／建物」的判斷（LMK.%、STR.BLD%）因此照舊成立，
--      不必改十幾支 migration 的 view 與函式。代價：跨主要分類搬動要新建代碼再移轉圖徵（後台的合併、移轉），不能直接改上層。
--   2. 主要分類七個：測量控制點 CTL、界線 BND、建物 STR（原「人工構造物」，代碼不變）、交通 TRN、水系 WTR、管線 UTL、地標 LMK。
--      植被覆蓋及農漁畜牧 VEG、地貌 LND、圖幅整飾及註記 ANN 這次不建（沒有在用，刪除；日後要加再新增）。
--   3. 新增分類的代碼＝「主要分類（或 STR.BLD）＋地形 7 碼」，例如 LMK.9950100（購物場所）、STR.BLD.9310100（永久性房屋）。
--      建物的細類用 STR.BLD. 開頭：「是不是建物」以 STR.BLD 前綴判斷（core.is_building 等）。
--   4. 既有 50 個地標細類對齊地形樹（搬法見下方第 4 節，只改上層）；小類、細類全建；細目只建既有的與併入的 46 項
--      （人工構造物：建物只留房屋、牆垣不做、其餘併到地標；輸送管、階梯不做——分類候選清單.md）。
--   5. 「排序」＝ feature.display_rank（地圖排擠權重），不新增欄位。
--
-- 原本依代碼前綴判斷「上下層」的地方改成依分類樹：core.type_ancestor（分類與它的每一個上層，含自己；觸發器維護，
-- 與 0029 的 hidden_eff 同一種做法）。改的有：不在地圖上顯示的繼承（hidden_eff）、搜尋的分類展開下層、
-- 後台的分類樹（hidden_by）、顯示設定的沿用與影響筆數。後台改為管整棵分類樹（待修項目：要包含所有圖徵）；
-- 「最上層與大類不能合併、拆分、刪除」改為依樹判斷（最上層、與最上層的直接下層）。
--
-- 搬動不改顯示：中間插入的小類、細類都沒有自己的顯示設定，沿用的結果與搬動前相同。
-- 第 6 節在同一個交易裡比對既有分類搬動前後的顯示設定、允許的幾何、不顯示，有任何不同就整個回復。

SET LOCAL fgis.source = 'seed:0031';
SET LOCAL fgis.reason = '0031 分類骨幹（決策紀錄第 20 條）';

-- 搬動前的快照（第 6 節比對用；交易結束就消失）
CREATE TEMP TABLE _before ON COMMIT DROP AS
SELECT t.code,
       (SELECT jsonb_agg(to_jsonb(d) ORDER BY d.role) FROM core.v_type_display_resolved d WHERE d.type_code = t.code) AS display,
       core.type_allowed_roles(t.code) AS roles,
       t.hidden_eff
FROM core.feature_type t;

-- ============================================================
-- 1. 代碼與階層脫鉤
-- ============================================================
-- 拿掉 0003 的兩個 CHECK（頂層沒有「.」、下層代碼＝上層代碼＋一段）；保留代碼格式的 CHECK
DO $$
DECLARE c record;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
           WHERE conrelid = 'core.feature_type'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) LIKE '%parent_code%'
  LOOP
    EXECUTE format('ALTER TABLE core.feature_type DROP CONSTRAINT %I', c.conname);
  END LOOP;
END $$;

-- 分類與它的每一個上層（含自己，depth 0）。由觸發器整張重算（分類表只有幾百列）；不要手動改
CREATE TABLE IF NOT EXISTS core.type_ancestor (
  type_code text NOT NULL REFERENCES core.feature_type (code) ON DELETE CASCADE,
  ancestor  text NOT NULL REFERENCES core.feature_type (code) ON DELETE CASCADE,
  depth     smallint NOT NULL,
  PRIMARY KEY (type_code, ancestor)
);
CREATE INDEX IF NOT EXISTS type_ancestor_ancestor_idx ON core.type_ancestor (ancestor);
COMMENT ON TABLE core.type_ancestor IS '分類與它的每一個上層（含自己）；觸發器 t70_ancestor_refresh 維護（0031）';
REVOKE ALL ON core.type_ancestor FROM PUBLIC;

-- 樹的規則（每一列新增或改上層時）：代碼不可修改；最上層的代碼沒有「.」；上層存在且不形成循環；
-- 代碼的第一段＝所屬的主要分類（最上層）的代碼
CREATE OR REPLACE FUNCTION core.trg_type_tree_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
DECLARE root text; hops integer := 0; cur text;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.code IS DISTINCT FROM OLD.code THEN
    RAISE EXCEPTION '分類代碼不可修改（%）：代碼是永久編號，要改位置請改上層', OLD.code USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.parent_code IS NULL THEN
    IF strpos(NEW.code, '.') > 0 THEN
      RAISE EXCEPTION '最上層（主要分類）的代碼不能有「.」：%', NEW.code USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  cur := NEW.parent_code;
  LOOP
    IF cur = NEW.code THEN
      RAISE EXCEPTION '分類 % 的上層不能是自己或自己的下層', NEW.code USING ERRCODE = 'check_violation';
    END IF;
    root := cur;
    SELECT parent_code INTO cur FROM core.feature_type WHERE code = cur;
    EXIT WHEN cur IS NULL;
    hops := hops + 1;
    IF hops > 20 THEN
      RAISE EXCEPTION '分類樹超過 20 層（%）', NEW.code USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;
  IF split_part(NEW.code, '.', 1) <> root THEN
    RAISE EXCEPTION '分類 % 的代碼第一段要是所屬主要分類 %（跨主要分類要新建分類再移轉圖徵）', NEW.code, root
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION core.trg_type_tree_check() FROM PUBLIC;
DROP TRIGGER IF EXISTS t05_tree_check ON core.feature_type;
CREATE TRIGGER t05_tree_check BEFORE INSERT OR UPDATE OF code, parent_code ON core.feature_type
  FOR EACH ROW EXECUTE FUNCTION core.trg_type_tree_check();

CREATE OR REPLACE FUNCTION core.trg_type_ancestor_refresh() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  DELETE FROM core.type_ancestor;
  INSERT INTO core.type_ancestor (type_code, ancestor, depth)
  WITH RECURSIVE a AS (
    SELECT code AS type_code, code AS ancestor, parent_code, 0 AS depth FROM core.feature_type
    UNION ALL
    SELECT a.type_code, t.code, t.parent_code, a.depth + 1
    FROM a JOIN core.feature_type t ON t.code = a.parent_code
  )
  SELECT type_code, ancestor, depth FROM a;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION core.trg_type_ancestor_refresh() FROM PUBLIC;
-- t70 在 t80_hidden_refresh 之前（同一時機的 AFTER 觸發器依名稱順序）：hidden_eff 要讀新的上層關係
DROP TRIGGER IF EXISTS t70_ancestor_refresh ON core.feature_type;
CREATE TRIGGER t70_ancestor_refresh AFTER INSERT OR DELETE OR UPDATE OF code, parent_code ON core.feature_type
  FOR EACH STATEMENT EXECUTE FUNCTION core.trg_type_ancestor_refresh();

-- 不在地圖上顯示：自己或任何一個上層設了 map_hidden（0029 的前綴比對改成依樹）
CREATE OR REPLACE FUNCTION core.trg_type_hidden_refresh() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  UPDATE core.feature_type t SET hidden_eff = x.h
  FROM (
    SELECT c.code,
           EXISTS (SELECT 1 FROM core.type_ancestor a JOIN core.feature_type h ON h.code = a.ancestor
                   WHERE a.type_code = c.code AND h.map_hidden) AS h
    FROM core.feature_type c
  ) x
  WHERE x.code = t.code AND t.hidden_eff IS DISTINCT FROM x.h;
  RETURN NULL;
END $$;

-- 第一次填值（觸發 t70 與 t80）
UPDATE core.feature_type SET parent_code = parent_code WHERE code = (SELECT min(code) FROM core.feature_type);

-- ============================================================
-- 2. 依樹判斷上下層的函式（本體從 0026、0027、0030 原樣複製，只改註明 0031 的地方）
-- ============================================================
CREATE OR REPLACE FUNCTION api.search_features(
  q        text,
  near_lon double precision DEFAULT NULL,
  near_lat double precision DEFAULT NULL,
  lim      integer DEFAULT 10
) RETURNS TABLE (
  kind           text,      -- landmark（GeoServer 圖層 landmark_point）或 building
  id             bigint,
  name           text,
  matched_name   text,      -- 不是主名稱比對到時：比對到的其他名稱或分類名稱
  match          text,      -- name、short、alias、historical、brand、en、class
  type_code      text,
  type_name      text,
  town_name      text,
  village_name   text,
  lon            double precision,
  lat            double precision,
  min_zoom       smallint,
  label_min_zoom smallint
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH p AS (
    SELECT n.nq,
           replace(replace(replace(n.nq, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') AS pat,
           CASE WHEN near_lon BETWEEN 118 AND 124 AND near_lat BETWEEN 21 AND 27
                THEN ST_Transform(ST_SetSRID(ST_MakePoint(near_lon, near_lat), 4326), 3826) END AS near
    FROM (SELECT core.search_norm(q) AS nq) n
    WHERE n.nq <> ''
  ),
  hit AS (
    SELECT f.id AS fid,
           CASE WHEN core.search_norm(f.name) = p.nq THEN 1
                WHEN core.search_norm(f.name) LIKE p.pat || '%' THEN 2 ELSE 5 END AS tier,
           NULL::text AS matched_name, 'name'::text AS match
    FROM core.feature f, p
    WHERE f.name IS NOT NULL AND core.search_norm(f.name) LIKE '%' || p.pat || '%'
    UNION ALL
    -- 其他名稱：已失效的也搜（改名後搜舊名仍找得到，編輯情境 1）
    SELECT fn.feature_id,
           CASE WHEN core.search_norm(fn.name) = p.nq THEN 3
                WHEN core.search_norm(fn.name) LIKE p.pat || '%' THEN 4 ELSE 6 END,
           fn.name, fn.name_type
    FROM core.feature_name fn, p
    WHERE core.search_norm(fn.name) LIKE '%' || p.pat || '%'
    UNION ALL
    -- 分類：先找出名稱相符的分類並展開下層（feature_type 只有幾十列），再以等號連 feature_class（用得到索引）。
    -- 主分類與次要分類都算。只比對地標分類（LMK 之下，含地標性建物 LMK.BLDG；與 core.v_visible_feature.is_landmark 同一個定義），
    -- 否則搜「建物」會先撈出 30 萬棟再丟掉；最後是否算地標仍以 pub.landmark_point 為準（見下方）
    -- 0026：整理中的分類也比對（拆分還沒移完的圖徵仍在它底下）；合併留下的舊名稱（core.feature_type_alias）也算，回傳比對到的名稱
    SELECT fc.feature_id, 7, s.name_zh, 'class'
    FROM (
      SELECT sub.type_code AS code, m.name_zh
      FROM core.feature_type t
      CROSS JOIN p
      CROSS JOIN LATERAL (
        SELECT t.name_zh WHERE core.search_norm(t.name_zh) LIKE '%' || p.pat || '%'
        UNION ALL
        SELECT al.name FROM core.feature_type_alias al
        WHERE al.type_code = t.code AND core.search_norm(al.name) LIKE '%' || p.pat || '%'
        LIMIT 1
      ) m
      -- 0031：下層依分類樹（parent_code）展開，不再看代碼前綴
      JOIN core.type_ancestor sub ON sub.ancestor = t.code
      WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')
    ) s
    JOIN core.feature_class fc ON fc.type_code = s.code
  ),
  best AS (
    SELECT DISTINCT ON (h.fid) h.fid, h.tier, h.matched_name, h.match
    FROM hit h
    ORDER BY h.fid, h.tier, h.matched_name
  ),
  ranked AS (
    SELECT k.kind, b.fid, vf.name, b.matched_name, b.match, k.type_code, k.min_zoom, k.label_min_zoom,
           vf.rep_point, vf.village_code,
           -- 第 5～7 級（包含、別名包含、分類相符）併成一組、組內依距離（0022）；沒有 near 時距離都是 NULL，等於照舊依級數
           row_number() OVER (ORDER BY CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END,
                                       CASE WHEN p.near IS NOT NULL THEN vf.rep_point <-> p.near END NULLS LAST,
                                       b.tier, k.is_featured DESC, k.sort_key NULLS LAST, length(vf.name), b.fid) AS ord
    FROM best b
    CROSS JOIN p
    JOIN core.v_visible_feature vf ON vf.id = b.fid
    -- 種類與顯示設定一律取自 pub 的 view（地圖上有什麼，搜尋就只回什麼）；同時在兩者時算地標（地標性建物）。
    -- 分類比對到的只回地標
    CROSS JOIN LATERAL (
      SELECT x.kind, x.type_code, x.min_zoom, x.label_min_zoom, x.is_featured, x.sort_key
      FROM (
        SELECT 1 AS ord, 'landmark'::text AS kind, lp.type_code, lp.min_zoom, lp.label_min_zoom, lp.is_featured, lp.sort_key
        FROM pub.landmark_point lp WHERE lp.id = b.fid
        UNION ALL
        SELECT 2, 'building', bd.type_code, bd.min_zoom, bd.label_min_zoom, false, NULL::smallint
        FROM pub.building bd WHERE bd.id = b.fid AND b.match <> 'class'
      ) x
      ORDER BY x.ord LIMIT 1
    ) k
    WHERE vf.rep_point IS NOT NULL
    ORDER BY ord
    LIMIT least(greatest(COALESCE(lim, 10), 1), 50)
  )
  -- 坐標轉換與村里名稱只對取出的這幾筆做
  SELECT r.kind, r.fid, r.name, r.matched_name, r.match, r.type_code, t.name_zh, v.town_name, v.village_name,
         ST_X(ll.g), ST_Y(ll.g), r.min_zoom, r.label_min_zoom
  FROM ranked r
  CROSS JOIN LATERAL (SELECT ST_Transform(r.rep_point, 4326) AS g) ll
  LEFT JOIN core.feature_type t ON t.code = r.type_code
  LEFT JOIN ref.village v ON v.village_code = r.village_code
  ORDER BY r.ord
$$;

CREATE OR REPLACE FUNCTION admin.types()
RETURNS TABLE (
  code text, parent_code text, name_zh text, name_en text, state text, map_hidden boolean, hidden_by text,
  sort_order integer, note text, default_link text, allowed_geom text[], n_primary bigint, n_secondary bigint,
  n_mappings bigint, aliases text[], display jsonb
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  WITH cnt AS (
    SELECT fc.type_code, count(*) FILTER (WHERE fc.is_primary) AS n_primary, count(*) FILTER (WHERE NOT fc.is_primary) AS n_secondary
    FROM core.feature_class fc GROUP BY fc.type_code
  )
  SELECT t.code, t.parent_code, t.name_zh, t.name_en, t.state, t.map_hidden,
         (SELECT h.code FROM core.type_ancestor a JOIN core.feature_type h ON h.code = a.ancestor
          WHERE a.type_code = t.code AND a.depth > 0 AND h.map_hidden
          ORDER BY a.depth DESC LIMIT 1),
         t.sort_order, t.note, t.default_link, t.allowed_geom,
         COALESCE(c.n_primary, 0), COALESCE(c.n_secondary, 0),
         (SELECT count(*) FROM core.feature_type_mapping m WHERE m.feature_type_code = t.code),
         (SELECT array_agg(a.name ORDER BY a.name) FROM core.feature_type_alias a WHERE a.type_code = t.code),
         (SELECT jsonb_agg(jsonb_build_object(
                   'role', d.role, 'minZoom', d.min_zoom, 'maxZoom', d.max_zoom, 'labelMinZoom', d.label_min_zoom,
                   'sortKey', d.sort_key, 'definedAt', d.defined_at, 'own', d.defined_at = t.code,
                   'styleKey', d.style_key) ORDER BY d.role)
          FROM core.v_type_display_resolved d WHERE d.type_code = t.code)
  FROM core.feature_type t
  LEFT JOIN cnt c ON c.type_code = t.code
  ORDER BY t.code
$$;

-- 後台改為管整棵分類樹（0027 只管 LMK 之下）；名稱沿用 _lmk_type，呼叫它的函式不必改
CREATE OR REPLACE FUNCTION admin._lmk_type(p_code text) RETURNS core.feature_type
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type;
BEGIN
  SELECT * INTO t FROM core.feature_type WHERE code = p_code;
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個分類：%', p_code USING ERRCODE = 'no_data_found';
  END IF;
  RETURN t;
END $$;

CREATE OR REPLACE FUNCTION admin.reset_type_display(p_code text, p_role text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature_type_display WHERE type_code = p_code AND role = p_role) THEN
    RAISE EXCEPTION '「%」本來就沿用上層的設定', t.name_zh USING ERRCODE = 'no_data_found';
  END IF;
  -- 拿掉之後要有上層可以沿用（最上層的設定不能拿掉）
  IF NOT EXISTS (SELECT 1 FROM core.feature_type_display x
                 JOIN core.type_ancestor a ON a.ancestor = x.type_code AND a.type_code = p_code AND a.depth > 0
                 WHERE x.role = p_role) THEN
    RAISE EXCEPTION '上層沒有「%」的設定可以沿用，這一層的設定不能拿掉', p_role USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.feature_type_display WHERE type_code = p_code AND role = p_role;
END $$;

CREATE OR REPLACE FUNCTION admin.display_impact(p_code text, p_role text) RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT count(*)
  FROM core.v_visible_feature vf
  JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = p_role
  WHERE EXISTS (SELECT 1 FROM core.type_ancestor a WHERE a.type_code = vf.primary_type AND a.ancestor = p_code)
    AND EXISTS (SELECT 1 FROM core.type_ancestor a WHERE a.type_code = p_code AND a.ancestor = d.defined_at)
$$;

CREATE OR REPLACE FUNCTION admin.set_type_hidden(p_code text, p_hidden boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code);
BEGIN
  IF t.parent_code IS NULL THEN
    RAISE EXCEPTION '最上層「%」不能整個不顯示', t.name_zh USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.feature_type SET map_hidden = COALESCE(p_hidden, false) WHERE code = t.code;
END $$;

CREATE OR REPLACE FUNCTION admin.merge_preview(p_from text, p_to text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE f core.feature_type := admin._lmk_type(p_from); t core.feature_type := admin._lmk_type(p_to);
        roles text[] := COALESCE(core.type_allowed_roles(p_to), '{}'); problems text[] := '{}';
BEGIN
  IF f.code = t.code THEN problems := problems || '來源與目的是同一個分類'::text; END IF;
  IF f.state = 'retired' THEN problems := problems || format('「%s」已淘汰', f.name_zh); END IF;
  IF t.state <> 'active' THEN problems := problems || format('目的分類「%s」不是使用中', t.name_zh); END IF;
  IF f.parent_code IS NULL OR f.parent_code IN (SELECT r.code FROM core.feature_type r WHERE r.parent_code IS NULL) THEN problems := problems || '最上層與大類不能合併（只能合併細類）'::text; END IF;
  IF EXISTS (SELECT 1 FROM core.feature_type c WHERE c.parent_code = f.code AND c.state <> 'retired') THEN
    problems := problems || format('「%s」底下還有細類，先處理細類', f.name_zh);
  END IF;
  RETURN jsonb_build_object(
    'from', f.name_zh, 'to', t.name_zh,
    'primary', (SELECT count(*) FROM core.feature_class WHERE type_code = f.code AND is_primary),
    'secondary', (SELECT count(*) FROM core.feature_class WHERE type_code = f.code AND NOT is_primary),
    'both', (SELECT count(*) FROM core.feature_class a JOIN core.feature_class b ON b.feature_id = a.feature_id AND b.type_code = t.code
             WHERE a.type_code = f.code),
    'mappings', (SELECT count(*) FROM core.feature_type_mapping WHERE feature_type_code = f.code),
    'geomConflicts', (SELECT count(DISTINCT fc.feature_id) FROM core.feature_class fc
                      JOIN core.feature_geom fg ON fg.feature_id = fc.feature_id
                      WHERE fc.type_code = f.code AND fc.is_primary AND NOT (fg.role = ANY (roles))),
    'problems', to_jsonb(problems)
  );
END $$;

CREATE OR REPLACE FUNCTION admin.start_split(p_code text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code);
BEGIN
  IF t.state <> 'active' THEN
    RAISE EXCEPTION '「%」不是使用中', t.name_zh USING ERRCODE = 'check_violation';
  END IF;
  IF t.parent_code IS NULL OR t.parent_code IN (SELECT r.code FROM core.feature_type r WHERE r.parent_code IS NULL) THEN
    RAISE EXCEPTION '最上層與大類不能拆分（只能拆細類；要細分大類就在底下新增細類）' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.feature_type SET state = 'sorting' WHERE code = p_code;
END $$;

CREATE OR REPLACE FUNCTION admin.delete_type(p_code text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code); why text[] := '{}';
BEGIN
  IF t.parent_code IS NULL OR t.parent_code IN (SELECT r.code FROM core.feature_type r WHERE r.parent_code IS NULL) THEN why := why || '最上層與大類不能刪'::text; END IF;
  IF EXISTS (SELECT 1 FROM core.feature_class WHERE type_code = p_code) THEN why := why || '還有圖徵在用'::text; END IF;
  IF EXISTS (SELECT 1 FROM core.feature_type_mapping WHERE feature_type_code = p_code) THEN why := why || '還有外部對照指向它'::text; END IF;
  IF EXISTS (SELECT 1 FROM core.feature_type WHERE parent_code = p_code) THEN why := why || '底下還有細類'::text; END IF;
  IF EXISTS (SELECT 1 FROM core.feature_type_alias WHERE type_code = p_code) THEN why := why || '有合併過來的舊名稱掛在它上面'::text; END IF;
  IF cardinality(why) > 0 THEN
    RAISE EXCEPTION '「%」不能刪除：%', t.name_zh, array_to_string(why, '、') USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.feature_type_display WHERE type_code = p_code;
  DELETE FROM core.feature_type WHERE code = p_code;
END $$;

-- 編輯頁的分類選單依樹排（0031：代碼不再表示階層），加上 sort；本體從 0026 原樣複製
CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code <> 'merged'),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;

-- ============================================================
-- 3. 七個主要分類
-- ============================================================
UPDATE core.feature_type SET name_zh = '建物', name_en = 'Building', sort_order = 30 WHERE code = 'STR';
UPDATE core.feature_type SET name_zh = '房屋', name_en = 'House', note = '地形分類 9310000；試作的建物（臺中市建物 GIS 圖資）都在這一類' WHERE code = 'STR.BLD';
UPDATE core.feature_type SET name_zh = '交通', name_en = 'Transportation', sort_order = 40 WHERE code = 'TRN';
UPDATE core.feature_type SET name_zh = '管線', name_en = 'Utility', sort_order = 60 WHERE code = 'UTL';
UPDATE core.feature_type SET sort_order = 10 WHERE code = 'CTL';
UPDATE core.feature_type SET sort_order = 20 WHERE code = 'BND';
UPDATE core.feature_type SET sort_order = 50 WHERE code = 'WTR';
UPDATE core.feature_type SET sort_order = 90 WHERE code = 'LMK';

DO $$
DECLARE c text;
BEGIN
  FOREACH c IN ARRAY ARRAY['VEG', 'LND', 'ANN'] LOOP
    IF EXISTS (SELECT 1 FROM core.feature_type WHERE parent_code = c)
       OR EXISTS (SELECT 1 FROM core.feature_class WHERE type_code = c)
       OR EXISTS (SELECT 1 FROM core.feature_type_mapping WHERE feature_type_code = c)
       OR EXISTS (SELECT 1 FROM core.feature_type_alias WHERE type_code = c) THEN
      RAISE EXCEPTION '主要分類 % 還有東西在用，不能刪（0031 預期它是空的）', c;
    END IF;
    DELETE FROM core.feature_type_display WHERE type_code = c;
    DELETE FROM core.feature_type WHERE code = c;
  END LOOP;
END $$;

-- ============================================================
-- 4. 新的小類、細類與併入地標的細目（地形資料分類架構，資料來源紀錄 R01）
-- ============================================================
-- 由 docs/designs/分類候選清單.md（地形資料分類架構 R01）產生；共 184 列（併入地標的人工構造物 46 項）
INSERT INTO core.feature_type (code, parent_code, name_zh, name_en, default_link, allowed_geom, sort_order) VALUES
  ('CTL.9110000', 'CTL', '測量基準點', 'Datum point', 'none', '{}', 10),
  ('CTL.9110100', 'CTL.9110000', '大地基準點', 'Geodetic point', 'none', '{}', 1),
  ('CTL.9110200', 'CTL.9110000', '絕對重力點', 'Absolute gravity point', 'none', '{}', 2),
  ('CTL.9110300', 'CTL.9110000', '重力基準站', 'Gravity base station', 'none', '{}', 3),
  ('CTL.9110400', 'CTL.9110000', '水準原點', 'Original benchmark', 'none', '{}', 4),
  ('CTL.9110500', 'CTL.9110000', '潮位站', 'Tide station', 'none', '{}', 5),
  ('CTL.9110600', 'CTL.9110000', '衛星追蹤站', 'Satellite tracking station', 'none', '{}', 6),
  ('CTL.9110700', 'CTL.9110000', '深度原點', 'Origin of bathymetry', 'none', '{}', 7),
  ('CTL.9120000', 'CTL', '基本控制點', 'Basic control point', 'none', '{}', 20),
  ('CTL.9120100', 'CTL.9120000', '衛星控制點', 'Satellite control point', 'none', '{}', 1),
  ('CTL.9120200', 'CTL.9120000', '三角點', 'Triangulation point', 'none', '{}', 2),
  ('CTL.9120300', 'CTL.9120000', '精密導線點', 'Precise traverse point', 'none', '{}', 3),
  ('CTL.9120400', 'CTL.9120000', '一等水準點', 'First order benchmark', 'none', '{}', 4),
  ('CTL.9120500', 'CTL.9120000', '重力點', 'Gravity point', 'none', '{}', 5),
  ('CTL.9130000', 'CTL', '加密控制點', 'Densified control point', 'none', '{}', 30),
  ('CTL.9130100', 'CTL.9130000', '加密衛星控制點', 'Densified satellite control point', 'none', '{}', 1),
  ('CTL.9130200', 'CTL.9130000', '加密三角點', 'Densified triangulation point', 'none', '{}', 2),
  ('CTL.9130300', 'CTL.9130000', '加密導線點', 'Densified traverse point', 'none', '{}', 3),
  ('CTL.9130400', 'CTL.9130000', '加密水準點', 'Densified benchmark', 'none', '{}', 4),
  ('CTL.9130500', 'CTL.9130000', '加密重力點', 'Densified gravity point', 'none', '{}', 5),
  ('CTL.9190000', 'CTL', '其他測量控制點', 'Other control point', 'none', '{}', 90),
  ('CTL.9190100', 'CTL.9190000', '航測控制點', 'Photogrammetric control point', 'none', '{}', 1),
  ('CTL.9190200', 'CTL.9190000', '衛星定位點', 'Satellite positioning point', 'none', '{}', 2),
  ('CTL.9190300', 'CTL.9190000', '導線點', 'Traverse point', 'none', '{}', 3),
  ('CTL.9190400', 'CTL.9190000', '水準點', 'Benchmark', 'none', '{}', 4),
  ('CTL.9190500', 'CTL.9190000', '潮位站水準點', 'Benchmark of tidal station', 'none', '{}', 5),
  ('CTL.9190600', 'CTL.9190000', '交會點', 'Intersection or resection point', 'none', '{}', 6),
  ('CTL.9190700', 'CTL.9190000', '自由測站點', 'Free station', 'none', '{}', 7),
  ('BND.9210000', 'BND', '國界', 'International boundary', 'none', '{}', 10),
  ('BND.9210100', 'BND.9210000', '國界線', 'Determined international boundary', 'none', '{}', 1),
  ('BND.9210200', 'BND.9210000', '未定國界線', 'Undetermined', 'none', '{}', 2),
  ('BND.9220000', 'BND', '省(市)等界', 'Provinces/municipalities boundary', 'none', '{}', 20),
  ('BND.9230000', 'BND', '縣(市)界', 'Counties/cities boundary', 'none', '{}', 30),
  ('BND.9240000', 'BND', '鄉(鎮、市、區)界', 'Townships/cities/districts boundary', 'none', '{}', 40),
  ('BND.9250000', 'BND', '村(里)界', 'Villages boundary', 'none', '{}', 50),
  ('BND.9260000', 'BND', '疑義界線', 'Doubtful boundary', 'none', '{}', 60),
  ('BND.9270000', 'BND', '特種界線', 'Particular boundaries', 'none', '{}', 70),
  ('BND.9270100', 'BND.9270000', '國有林事業區界', 'Boundary of national', 'none', '{}', 1),
  ('BND.9270200', 'BND.9270000', '林班界', 'Compartment boundary', 'none', '{}', 2),
  ('BND.9270300', 'BND.9270000', '小班界', 'Sub-compartment boundary', 'none', '{}', 3),
  ('TRN.9410000', 'TRN', '鐵路', 'Railroad', 'none', '{}', 10),
  ('TRN.9410100', 'TRN.9410000', '臺灣鐵路', 'Taiwan railway', 'none', '{}', 1),
  ('TRN.9410200', 'TRN.9410000', '高速鐵路', 'High-speed railway', 'none', '{}', 2),
  ('TRN.9410300', 'TRN.9410000', '專用鐵路', 'Exclusive railway', 'none', '{}', 3),
  ('TRN.9410400', 'TRN.9410000', '其他鐵路', 'Other railway', 'none', '{}', 4),
  ('TRN.9410900', 'TRN.9410000', '鐵路附屬設施', 'Affiliated facilities of railroad', 'none', '{}', 9),
  ('TRN.9420000', 'TRN', '道路', 'Road', 'none', '{}', 20),
  ('TRN.9420100', 'TRN.9420000', '國道', 'National expressway', 'none', '{}', 1),
  ('TRN.9420200', 'TRN.9420000', '省道', 'Provincial highway', 'none', '{}', 2),
  ('TRN.9420300', 'TRN.9420000', '縣道(市道)', 'County highway', 'none', '{}', 3),
  ('TRN.9420400', 'TRN.9420000', '鄉道(區道)', 'Rural road', 'none', '{}', 4),
  ('TRN.9420500', 'TRN.9420000', '專用公路', 'Exclusive highway', 'none', '{}', 5),
  ('TRN.9420600', 'TRN.9420000', '市區道路', 'Urban road', 'none', '{}', 6),
  ('TRN.9420700', 'TRN.9420000', '其他道路', 'Other roads', 'none', '{}', 7),
  ('TRN.9420900', 'TRN.9420000', '道路構造物及附屬設施', 'Affiliated facilities of road', 'none', '{}', 9),
  ('TRN.9430000', 'TRN', '大眾捷運', 'Rapid transit line', 'none', '{}', 30),
  ('TRN.9430100', 'TRN.9430000', '捷運', 'Rapid transit', 'none', '{}', 1),
  ('TRN.9430200', 'TRN.9430000', '輕軌捷運', 'Light rapid transit', 'none', '{}', 2),
  ('TRN.9430900', 'TRN.9430000', '捷運附屬設施', 'Affiliated facilities of rapid transit', 'none', '{}', 9),
  ('TRN.9440000', 'TRN', '路工設施', 'Road build facilities', 'none', '{}', 40),
  ('TRN.9440100', 'TRN.9440000', '隧道', 'Tunnel', 'none', '{}', 1),
  ('TRN.9440200', 'TRN.9440000', '橋樑', 'Bridge', 'none', '{}', 2),
  ('TRN.9440300', 'TRN.9440000', '雜項工程', 'Other road build facilities', 'none', '{}', 3),
  ('TRN.9450000', 'TRN', '機場附屬設施', 'Affiliated facilities of airport', 'none', '{}', 50),
  ('TRN.9450200', 'TRN.9450000', '(機場)附屬設施', 'Affiliated facilities of airport', 'none', '{}', 2),
  ('TRN.9460000', 'TRN', '港灣附屬設施', 'Affiliated facilities of port', 'none', '{}', 60),
  ('TRN.9460200', 'TRN.9460000', '(港灣)附屬設施', 'Affiliated facilities of port', 'none', '{}', 2),
  ('TRN.9490000', 'TRN', '其他交通系統', 'Other transportation system', 'none', '{}', 90),
  ('WTR.9510000', 'WTR', '河川及附屬設施', 'Affiliated facilities of river', 'none', '{}', 10),
  ('WTR.9510100', 'WTR.9510000', '河川', 'River', 'none', '{}', 1),
  ('WTR.9510200', 'WTR.9510000', '河川附屬設施', 'Affiliated facilities of river', 'none', '{}', 2),
  ('WTR.9510300', 'WTR.9510000', '岸邊工程', 'Bank, coast, or shore construction', 'none', '{}', 3),
  ('WTR.9510400', 'WTR.9510000', '河岸、河中地形', 'River bank', 'none', '{}', 4),
  ('WTR.9510500', 'WTR.9510000', '水流性質', 'Running water properties', 'none', '{}', 5),
  ('WTR.9520000', 'WTR', '面狀水域', 'Water area', 'none', '{}', 20),
  ('WTR.9520100', 'WTR.9520000', '湖泊', 'Lake', 'none', '{}', 1),
  ('WTR.9520200', 'WTR.9520000', '池塘', 'Pond', 'none', '{}', 2),
  ('WTR.9520300', 'WTR.9520000', '乾池', 'Dry pool', 'none', '{}', 3),
  ('WTR.9520400', 'WTR.9520000', '沼澤', 'Swamp', 'none', '{}', 4),
  ('WTR.9520500', 'WTR.9520000', '濕地', 'Wetland', 'none', '{}', 5),
  ('WTR.9520600', 'WTR.9520000', '水庫', 'Reservoir', 'none', '{}', 6),
  ('WTR.9520700', 'WTR.9520000', '蓄水池', 'Cistern', 'none', '{}', 7),
  ('WTR.9520800', 'WTR.9520000', '潟湖', 'Lagoon', 'none', '{}', 8),
  ('WTR.9530000', 'WTR', '海岸', 'Coast', 'none', '{}', 30),
  ('WTR.9530100', 'WTR.9530000', '崖岸', 'Cliffy coast', 'none', '{}', 1),
  ('WTR.9530200', 'WTR.9530000', '海岸線', 'Coast-line', 'none', '{}', 2),
  ('WTR.9540000', 'WTR', '岸濱及水底地質', 'Shore properties', 'none', '{}', 40),
  ('WTR.9540100', 'WTR.9540000', '岸濱地質', 'Shore geology', 'none', '{}', 1),
  ('WTR.9540200', 'WTR.9540000', '水底地質', 'Water bottom geology', 'none', '{}', 2),
  ('WTR.9590000', 'WTR', '其他水系', 'Other water system', 'none', '{}', 90),
  ('UTL.9610000', 'UTL', '線路', 'Transmission line', 'none', '{}', 10),
  ('UTL.9610100', 'UTL.9610000', '電力線路', 'Power transmission line', 'none', '{}', 1),
  ('UTL.9610200', 'UTL.9610000', '電信線路', 'Telecommunication line', 'none', '{}', 2),
  ('UTL.9620000', 'UTL', '管路', 'Pipe line', 'none', '{}', 20),
  ('UTL.9620100', 'UTL.9620000', '水管', 'Water pipe', 'none', '{}', 1),
  ('UTL.9620200', 'UTL.9620000', '油管', 'Oil pipe', 'none', '{}', 2),
  ('UTL.9620300', 'UTL.9620000', '瓦斯管', 'Gas pipe', 'none', '{}', 3),
  ('UTL.9690000', 'UTL', '其他公共設施管線', 'Other public utility network', 'none', '{}', 90),
  ('UTL.9690100', 'UTL.9690000', '塔、桿、燈柱', 'Tower, pole, light post', 'none', '{}', 1),
  ('UTL.9690200', 'UTL.9690000', '人孔', 'Manhole', 'none', '{}', 2),
  ('UTL.9690300', 'UTL.9690000', '箱體、設施', 'Cabinet and utility', 'none', '{}', 3),
  ('STR.BLD.9310100', 'STR.BLD', '永久性房屋(建築區)', 'Permanent building (built-up area)', 'none', '{}', 1),
  ('STR.BLD.9310200', 'STR.BLD', '建築中房屋', 'Building under construction', 'none', '{}', 2),
  ('STR.BLD.9310300', 'STR.BLD', '臨時性房屋', 'Temporary building', 'none', '{}', 3),
  ('LMK.9970000', 'LMK', '宗教場所', 'Religious place', 'footprint', '{}', 65),
  ('LMK.9980000', 'LMK', '工業設施廠房', 'Industrial factory', 'footprint', '{}', 68),
  ('LMK.9910100', 'LMK.GOV', '總統府', 'Presidential office', 'footprint', '{}', 1),
  ('LMK.9910200', 'LMK.GOV', '中央政府機關', 'Central government agency', 'footprint', '{}', 2),
  ('LMK.9910300', 'LMK.GOV', '中央政府所屬機關', NULL, 'footprint', '{}', 3),
  ('LMK.9910400', 'LMK.GOV', '地方立法機關', 'Local administrative organization', 'footprint', '{}', 4),
  ('LMK.9910500', 'LMK.GOV', '地方行政機關', 'Local legislate organization', 'footprint', '{}', 5),
  ('LMK.9910600', 'LMK.GOV', '直轄市、縣(市)政府所屬單位', NULL, 'footprint', '{}', 6),
  ('LMK.9910700', 'LMK.GOV', '軍事機關', 'Military organization', 'footprint', '{}', 7),
  ('LMK.9920100', 'LMK.EDU', '學校及訓練機構', 'Schools and training organizations', 'site', '{}', 1),
  ('LMK.9920200', 'LMK.EDU', '陳列及展覽場所', 'Exhibition facility', 'footprint', '{}', 2),
  ('LMK.9920300', 'LMK.EDU', '研究機構', 'Research institution', 'footprint', '{}', 3),
  ('LMK.9930100', 'LMK.MED', '醫療及社會福利機構', 'Medical and social', 'located_in', '{}', 1),
  ('LMK.9940100', 'LMK.PUB', '休閒設施', 'Recreation facilities', 'site', '{}', 1),
  ('LMK.9940200', 'LMK.PUB', '健康設施', 'Healthy facilities', 'site', '{}', 2),
  ('LMK.9940400', 'LMK.PUB', '碑、塔、像', 'Stele, tower, statue', 'none', '{}', 4),
  ('LMK.9940500', 'LMK.PUB', '天文及氣象機關', NULL, 'footprint', '{}', 5),
  ('LMK.9950100', 'LMK.LIFE', '購物場所', 'Shopping facilities', 'located_in', '{}', 1),
  ('LMK.9950200', 'LMK.LIFE', '郵政、電信及電力機構', NULL, 'located_in', '{}', 2),
  ('LMK.9960100', 'LMK.TRN', '車站', 'Railroad or bus station', 'footprint', '{}', 1),
  ('LMK.9960200', 'LMK.TRN', '道路附屬設施', 'Affiliated facilities of road', 'located_in', '{}', 2),
  ('LMK.9960300', 'LMK.TRN', '機場', 'Airport', 'site', '{}', 3),
  ('LMK.9960400', 'LMK.TRN', '港灣', 'Harbor', 'site', '{}', 4),
  ('LMK.9960500', 'LMK.TRN', '碼頭', 'Dock', 'none', '{}', 5),
  ('LMK.9980100', 'LMK.9980000', '工廠', 'Factory', 'footprint', '{}', 1),
  ('LMK.9980200', 'LMK.9980000', '發電廠', 'Power plant', 'footprint', '{}', 2),
  ('LMK.9980300', 'LMK.9980000', '造船廠', 'Shipbuilding yard', 'footprint', '{}', 3),
  ('LMK.9980400', 'LMK.9980000', '自來水廠', 'Waterworks', 'footprint', '{}', 4),
  ('LMK.9370200', 'LMK.9980000', '工業設施', 'Industrial facilities', 'footprint', '{}', 10),
  ('LMK.9370300', 'LMK.9980000', '環保設施', 'Environmental protection facilities', 'footprint', '{}', 11),
  ('LMK.9370400', 'LMK.9980000', '礦', 'Mine', 'site', '{}', 12),
  ('LMK.9370900', 'LMK.9980000', '其他工礦設施', NULL, 'none', '{}', 13),
  ('LMK.9380100', 'LMK.9980000', '通訊設施', 'Communication facilities', 'none', '{}', 14),
  ('LMK.9380200', 'LMK.9980000', '傳播設施', 'Broadcasting facilities', 'footprint', '{}', 15),
  ('LMK.9350203', 'LMK.MED.FUNERAL', '墓地', 'Cemetery', 'none', '{}', 1),
  ('LMK.9350204', 'LMK.MED.FUNERAL', '獨立墓', 'Individual grave', 'none', '{}', 2),
  ('LMK.9350908', 'LMK.9940400', '大佛像', 'Giant statue of Buddha', 'none', '{}', 1),
  ('LMK.9370201', 'LMK.9370200', '變電所', 'Power substation', 'none', '{}', 1),
  ('LMK.9370202', 'LMK.9370200', '船塢', 'Dock', 'none', '{}', 2),
  ('LMK.9370203', 'LMK.9370200', '倉庫', 'Warehouse', 'none', '{}', 3),
  ('LMK.9370204', 'LMK.9370200', '油庫', 'Oil depot', 'none', '{}', 4),
  ('LMK.9370205', 'LMK.9370200', '抽水站', 'Pumping station', 'none', '{}', 5),
  ('LMK.9370206', 'LMK.9370200', '堆積場', 'Collection and distribution yard', 'none', '{}', 6),
  ('LMK.9370301', 'LMK.9370300', '污水處理廠', 'Sewage treatment plant', 'none', '{}', 1),
  ('LMK.9370302', 'LMK.9370300', '垃圾處理場', 'Disposal area', 'none', '{}', 2),
  ('LMK.9370303', 'LMK.9370300', '焚化爐(厰)', 'Incinerator', 'none', '{}', 3),
  ('LMK.9370304', 'LMK.9370300', '環境品質檢驗站', NULL, 'none', '{}', 4),
  ('LMK.9370401', 'LMK.9370400', '礦場', 'Mineral field', 'none', '{}', 1),
  ('LMK.9370402', 'LMK.9370400', '溫泉區', 'Hot spring area', 'none', '{}', 2),
  ('LMK.9370403', 'LMK.9370400', '冷泉區', 'Cold spring area', 'none', '{}', 3),
  ('LMK.9370902', 'LMK.9370900', '煙囪', 'Chimney', 'none', '{}', 1),
  ('LMK.9370903', 'LMK.9370900', '油井、瓦斯井', 'Oil well/ gas well', 'none', '{}', 2),
  ('LMK.9370904', 'LMK.9370900', '油槽', 'Oil tank', 'none', '{}', 3),
  ('LMK.9370905', 'LMK.9370900', '天然氣儲氣設備', 'Gas storage', 'none', '{}', 4),
  ('LMK.9370906', 'LMK.9370900', '貯存槽', 'Storage tank', 'none', '{}', 5),
  ('LMK.9370908', 'LMK.9370900', '磚瓦窯', 'Brick kiln', 'none', '{}', 6),
  ('LMK.9380101', 'LMK.9380100', '雷達站', 'Radar station', 'none', '{}', 1),
  ('LMK.9380102', 'LMK.9380100', '微波中繼站', 'Microwave relay station', 'none', '{}', 2),
  ('LMK.9380103', 'LMK.9380100', '衛星資料接收站', 'Satellite ground station', 'none', '{}', 3),
  ('LMK.9380104', 'LMK.9380100', '無線電台', 'Radio station', 'none', '{}', 4),
  ('LMK.9380105', 'LMK.9380100', '天線', 'Antenna', 'none', '{}', 5),
  ('LMK.9380201', 'LMK.9380200', '廣播電台', 'Radio station', 'none', '{}', 1),
  ('LMK.9380202', 'LMK.9380200', '電視電台', 'Television station', 'none', '{}', 2),
  ('LMK.9380203', 'LMK.9380200', '攝影棚', 'Studio', 'none', '{}', 3),
  ('LMK.9350901', 'LMK.OTH', '塔', 'Tower', 'none', '{}', 1),
  ('LMK.9350902', 'LMK.OTH', '亭', 'Pavilion', 'none', '{}', 2),
  ('LMK.9350903', 'LMK.OTH', '水塔', 'Water tower', 'none', '{}', 3),
  ('LMK.9350904', 'LMK.OTH', '水井', 'Well', 'none', '{}', 4),
  ('LMK.9350905', 'LMK.OTH', '噴泉', 'Fountain', 'none', '{}', 5),
  ('LMK.9350906', 'LMK.OTH', '消防栓', 'Fire hydrant', 'none', '{}', 6),
  ('LMK.9350907', 'LMK.OTH', '防空洞', 'Bomb shelter', 'none', '{}', 7),
  ('LMK.9350909', 'LMK.OTH', '金爐', 'Ghost money burner', 'none', '{}', 8),
  ('LMK.9380901', 'LMK.OTH', '廣告架', 'Advertisement frame', 'none', '{}', 9),
  ('LMK.9390001', 'LMK.OTH', '界標', 'Landmark', 'none', '{}', 10),
  ('LMK.9390002', 'LMK.OTH', '廢墟', 'Ruins', 'none', '{}', 11),
  ('LMK.9390003', 'LMK.OTH', '靶場', 'Range', 'none', '{}', 12),
  ('LMK.9390005', 'LMK.OTH', '碉堡', 'Fort', 'none', '{}', 13),
  ('LMK.9390006', 'LMK.OTH', '瞭望台(塔)', 'Lookout post', 'none', '{}', 14),
  ('LMK.9390007', 'LMK.OTH', '升旗台', 'Flag stand', 'none', '{}', 15),
  ('LMK.9390008', 'LMK.OTH', '回歸線標', 'Mark of tropic of cancer', 'none', '{}', 16)
ON CONFLICT (code) DO NOTHING;

-- 地標的小類排序
UPDATE core.feature_type SET sort_order = s FROM (VALUES
  ('LMK.GOV', 10), ('LMK.EDU', 20), ('LMK.MED', 30), ('LMK.PUB', 40), ('LMK.LIFE', 50), ('LMK.TRN', 60),
  ('LMK.9970000', 65), ('LMK.9980000', 68), ('LMK.OTH', 70), ('LMK.BLDG', 80), ('LMK.PART', 90)) v(c, s)
WHERE code = v.c;
UPDATE core.feature_type SET note = '涵蓋地形分類多個細類（中央、地方行政機關等），之後可在後台拆分' WHERE code = 'LMK.GOV.OFFICE';

-- 既有地標細類對齊地形樹（只改上層；搬法表見決策紀錄第 20 條補充）
UPDATE core.feature_type SET parent_code = 'LMK.9910600' WHERE code = 'LMK.GOV.POLICE';
UPDATE core.feature_type SET parent_code = 'LMK.9910600' WHERE code = 'LMK.GOV.FIRE';
UPDATE core.feature_type SET parent_code = 'LMK.9920100' WHERE code = 'LMK.EDU.UNIV';
UPDATE core.feature_type SET parent_code = 'LMK.9920100' WHERE code = 'LMK.EDU.SCHOOL';
UPDATE core.feature_type SET parent_code = 'LMK.9920100' WHERE code = 'LMK.EDU.KINDER';
UPDATE core.feature_type SET parent_code = 'LMK.9920100' WHERE code = 'LMK.EDU.CRAM';
UPDATE core.feature_type SET parent_code = 'LMK.9920200' WHERE code = 'LMK.EDU.LIB';
UPDATE core.feature_type SET parent_code = 'LMK.9920200' WHERE code = 'LMK.EDU.MUSEUM';
UPDATE core.feature_type SET parent_code = 'LMK.9930100' WHERE code = 'LMK.MED.HOSP';
UPDATE core.feature_type SET parent_code = 'LMK.9930100' WHERE code = 'LMK.MED.CLINIC';
UPDATE core.feature_type SET parent_code = 'LMK.9930100' WHERE code = 'LMK.MED.PHARM';
UPDATE core.feature_type SET parent_code = 'LMK.9930100' WHERE code = 'LMK.MED.SOCIAL';
UPDATE core.feature_type SET parent_code = 'LMK.9940100' WHERE code = 'LMK.PUB.PARK';
UPDATE core.feature_type SET parent_code = 'LMK.9940100' WHERE code = 'LMK.PUB.THEATRE';
UPDATE core.feature_type SET parent_code = 'LMK.9940100' WHERE code = 'LMK.PUB.COMMUNITY';
UPDATE core.feature_type SET parent_code = 'LMK.9940100' WHERE code = 'LMK.PUB.ATTRACTION';
UPDATE core.feature_type SET parent_code = 'LMK.9940200' WHERE code = 'LMK.PUB.SPORT';
UPDATE core.feature_type SET parent_code = 'LMK.9970000' WHERE code = 'LMK.PUB.WORSHIP';
UPDATE core.feature_type SET parent_code = 'LMK.9950100' WHERE code = 'LMK.LIFE.MARKET';
UPDATE core.feature_type SET parent_code = 'LMK.9950100' WHERE code = 'LMK.LIFE.HYPER';
UPDATE core.feature_type SET parent_code = 'LMK.9950100' WHERE code = 'LMK.LIFE.CONV';
UPDATE core.feature_type SET parent_code = 'LMK.9950100' WHERE code = 'LMK.LIFE.DEPT';
UPDATE core.feature_type SET parent_code = 'LMK.9950100' WHERE code = 'LMK.LIFE.MALL';
UPDATE core.feature_type SET parent_code = 'LMK.9950100' WHERE code = 'LMK.LIFE.WHOLESALE';
UPDATE core.feature_type SET parent_code = 'LMK.9950100' WHERE code = 'LMK.LIFE.SUPER';
UPDATE core.feature_type SET parent_code = 'LMK.9950100' WHERE code = 'LMK.LIFE.SHOP';
UPDATE core.feature_type SET parent_code = 'LMK.9950200' WHERE code = 'LMK.LIFE.POST';
UPDATE core.feature_type SET parent_code = 'LMK.9960100' WHERE code = 'LMK.TRN.STATION';
UPDATE core.feature_type SET parent_code = 'LMK.9960100' WHERE code = 'LMK.TRN.BUS';
UPDATE core.feature_type SET parent_code = 'LMK.9960200' WHERE code = 'LMK.TRN.FUEL';
UPDATE core.feature_type SET parent_code = 'LMK.9960200' WHERE code = 'LMK.TRN.PARKING';

-- ============================================================
-- 5. 地形 7 碼對照（TOPO7）
-- ============================================================
UPDATE core.classification_scheme
SET version = '103 年 11 月', url = 'https://bmap-nlsc.moi.gov.tw/files/terrain_data_structure_10311.pdf',
    note = '內政部《地形資料分類架構》（資料來源紀錄 R01）'
WHERE code = 'TOPO7';

-- 新分類：代碼最後一段就是地形 7 碼
INSERT INTO core.feature_type_mapping (scheme_code, external_code, feature_type_code, external_label, match_kind)
SELECT 'TOPO7', right(t.code, 7), t.code, t.name_zh, 'exact'
FROM core.feature_type t
WHERE t.code ~ '\.[0-9]{7}$'
ON CONFLICT DO NOTHING;

-- 既有分類
INSERT INTO core.feature_type_mapping (scheme_code, external_code, feature_type_code, match_kind) VALUES
  ('TOPO7', '9900000', 'LMK', 'exact'),
  ('TOPO7', '9300000', 'STR', 'broader'),
  ('TOPO7', '9310000', 'STR.BLD', 'exact'),
  ('TOPO7', '9100000', 'CTL', 'exact'),
  ('TOPO7', '9200000', 'BND', 'exact'),
  ('TOPO7', '9400000', 'TRN', 'exact'),
  ('TOPO7', '9500000', 'WTR', 'exact'),
  ('TOPO7', '9600000', 'UTL', 'exact'),
  ('TOPO7', '9910000', 'LMK.GOV', 'exact'),
  ('TOPO7', '9920000', 'LMK.EDU', 'exact'),
  ('TOPO7', '9930000', 'LMK.MED', 'exact'),
  ('TOPO7', '9940000', 'LMK.PUB', 'exact'),
  ('TOPO7', '9950000', 'LMK.LIFE', 'exact'),
  ('TOPO7', '9960000', 'LMK.TRN', 'exact'),
  ('TOPO7', '9990000', 'LMK.OTH', 'exact'),
  ('TOPO7', '9910200', 'LMK.GOV.OFFICE', 'narrower'),
  ('TOPO7', '9910300', 'LMK.GOV.OFFICE', 'narrower'),
  ('TOPO7', '9910500', 'LMK.GOV.OFFICE', 'narrower'),
  ('TOPO7', '9910603', 'LMK.GOV.POLICE', 'exact'),
  ('TOPO7', '9910604', 'LMK.GOV.FIRE', 'exact'),
  ('TOPO7', '9920101', 'LMK.EDU.UNIV', 'exact'),
  ('TOPO7', '9920102', 'LMK.EDU.SCHOOL', 'narrower'),
  ('TOPO7', '9920103', 'LMK.EDU.SCHOOL', 'narrower'),
  ('TOPO7', '9920105', 'LMK.EDU.KINDER', 'exact'),
  ('TOPO7', '9920201', 'LMK.EDU.LIB', 'exact'),
  ('TOPO7', '9920202', 'LMK.EDU.MUSEUM', 'exact'),
  ('TOPO7', '9930101', 'LMK.MED.HOSP', 'exact'),
  ('TOPO7', '9930102', 'LMK.MED.CLINIC', 'related'),
  ('TOPO7', '9930103', 'LMK.MED.SOCIAL', 'narrower'),
  ('TOPO7', '9930104', 'LMK.MED.SOCIAL', 'narrower'),
  ('TOPO7', '9930200', 'LMK.MED.FUNERAL', 'exact'),
  ('TOPO7', '9350200', 'LMK.MED.FUNERAL', 'related'),
  ('TOPO7', '9940101', 'LMK.PUB.THEATRE', 'narrower'),
  ('TOPO7', '9940102', 'LMK.PUB.THEATRE', 'narrower'),
  ('TOPO7', '9940103', 'LMK.PUB.COMMUNITY', 'exact'),
  ('TOPO7', '9940104', 'LMK.PUB.ATTRACTION', 'related'),
  ('TOPO7', '9940105', 'LMK.PUB.PARK', 'exact'),
  ('TOPO7', '9940201', 'LMK.PUB.SPORT', 'narrower'),
  ('TOPO7', '9940202', 'LMK.PUB.SPORT', 'narrower'),
  ('TOPO7', '9940300', 'LMK.PUB.HERITAGE', 'exact'),
  ('TOPO7', '9970100', 'LMK.PUB.WORSHIP', 'exact'),
  ('TOPO7', '9950101', 'LMK.LIFE.MARKET', 'exact'),
  ('TOPO7', '9950103', 'LMK.LIFE.HYPER', 'exact'),
  ('TOPO7', '9950104', 'LMK.LIFE.CONV', 'exact'),
  ('TOPO7', '9950105', 'LMK.LIFE.DEPT', 'exact'),
  ('TOPO7', '9950201', 'LMK.LIFE.POST', 'exact'),
  ('TOPO7', '9950300', 'LMK.LIFE.FIN', 'exact'),
  ('TOPO7', '9960101', 'LMK.TRN.STATION', 'narrower'),
  ('TOPO7', '9960103', 'LMK.TRN.STATION', 'narrower'),
  ('TOPO7', '9960104', 'LMK.TRN.STATION', 'narrower'),
  ('TOPO7', '9960102', 'LMK.TRN.BUS', 'exact'),
  ('TOPO7', '9960203', 'LMK.TRN.FUEL', 'exact'),
  ('TOPO7', '9960204', 'LMK.TRN.PARKING', 'exact')
ON CONFLICT DO NOTHING;

-- ============================================================
-- 6. 驗收：既有分類搬動前後，顯示設定、允許的幾何、不顯示都不變
-- ============================================================
DO $$
DECLARE bad text; n integer;
BEGIN
  SELECT string_agg(b.code, '、' ORDER BY b.code) INTO bad
  FROM _before b JOIN core.feature_type t ON t.code = b.code
  WHERE b.display IS DISTINCT FROM (SELECT jsonb_agg(to_jsonb(d) ORDER BY d.role) FROM core.v_type_display_resolved d WHERE d.type_code = b.code)
     OR b.roles IS DISTINCT FROM core.type_allowed_roles(b.code)
     OR b.hidden_eff IS DISTINCT FROM t.hidden_eff;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '0031 搬動後這些分類的顯示設定、允許的幾何或不顯示變了：%', bad;
  END IF;
  -- 每一列都在樹上（最上層只有七個主要分類）、祖先表與分類表一致
  SELECT count(*) INTO n FROM core.feature_type WHERE parent_code IS NULL;
  IF n <> 7 THEN
    RAISE EXCEPTION '最上層應該是 7 個主要分類，實際 % 個', n;
  END IF;
  IF EXISTS (SELECT 1 FROM core.feature_type t WHERE NOT EXISTS (SELECT 1 FROM core.type_ancestor a WHERE a.type_code = t.code AND a.depth = 0))
     OR EXISTS (SELECT 1 FROM core.type_ancestor a JOIN core.feature_type r ON r.code = a.ancestor
                WHERE r.parent_code IS NULL AND split_part(a.type_code, '.', 1) <> r.code) THEN
    RAISE EXCEPTION 'core.type_ancestor 與分類表不一致';
  END IF;
END $$;
