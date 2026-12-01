-- 0027 後台第 2 階段：分類的管理函式（決策紀錄第 19 條補充）
--
-- 只管地標分類（LMK 之下；與搜尋、編輯頁相同的範圍）。都以擁有者身分執行、只給後端，後端檢查呼叫者是管理者。
--   admin.types()                       分類樹：狀態、圖徵筆數、顯示設定（自己的或沿用哪一層）、外部對照條數、舊名稱
--   admin.set_type_info(...)            改名稱、英文名、排序、說明（代碼不變）
--   admin.add_type(上層, 代碼末段, ...)  新增細類：預設的建物關係帶入上層的，顯示設定與允許的幾何沿用上層
--   admin.set_type_display(...)         自己設定出現級、名稱級、排擠順序（沒有自己的設定時，從沿用的那一層複製其餘欄位）
--   admin.reset_type_display(代碼, 角色) 拿掉自己的設定，回到沿用上層
--   admin.display_impact(代碼, 角色)     改這一層的顯示設定會影響多少筆地圖上的圖徵
--   admin.set_type_hidden(代碼, 是否)    不在地圖上顯示（含下層；pub view 以 pub.type_hidden 排除，0026）
--   admin.merge_preview／merge_type     合併：全部移到目的分類，舊名稱變成目的分類的搜尋關鍵字，舊分類淘汰
--   admin.start_split／cancel_split     拆分：整理中（不能再選）；移空後自動淘汰
--   admin.type_features(...)            某分類底下的圖徵（拆分時分批選）
--   admin.move_features(來源, 目的, ids) 把選的圖徵移到目的分類（拆分或一般的重新分類）
--   admin.delete_type(代碼)              刪除建錯的：沒有圖徵、外部對照、下層分類、舊名稱在用時才可以
-- 移動圖徵的分類：先刪掉來源那一列再把目的升成主分類（一筆只能有一個主分類，限制是立即檢查的）；
-- 允許的幾何角色由主分類決定，合併、移動前先檢查，不合的列出來擋下（否則提交時的完整性檢查才報錯，看不出是哪幾筆）。

SET LOCAL fgis.source = 'seed:0027';
SET LOCAL fgis.reason = '0027 後台：分類的管理函式（決策紀錄第 19 條補充）';

-- ============================================================
-- 0. 共用的檢查
-- ============================================================
CREATE OR REPLACE FUNCTION admin._lmk_type(p_code text) RETURNS core.feature_type
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type;
BEGIN
  SELECT * INTO t FROM core.feature_type WHERE code = p_code;
  IF NOT FOUND THEN
    RAISE EXCEPTION '沒有這個分類：%', p_code USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT (t.code = 'LMK' OR t.code LIKE 'LMK.%') THEN
    RAISE EXCEPTION '後台只管地標分類（LMK 之下）：%', p_code USING ERRCODE = 'check_violation';
  END IF;
  RETURN t;
END $$;

-- 移動一批圖徵的分類 p_from → p_to（主分類、次要分類都換；兩個都有的，留目的那一列）。回傳移動的圖徵數
CREATE OR REPLACE FUNCTION admin._reclass(p_from text, p_to text, p_ids bigint[]) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE n integer; bad text; promote bigint[]; roles text[] := COALESCE(core.type_allowed_roles(p_to), '{}');
BEGIN
  -- 目的分類當主分類時，允許的幾何角色要涵蓋這些圖徵現有的幾何
  SELECT string_agg(format('%s（%s）', COALESCE(f.name, '#' || f.id), fg.role), '、' ORDER BY f.id) INTO bad
  FROM core.feature_class fc
  JOIN core.feature f ON f.id = fc.feature_id
  JOIN core.feature_geom fg ON fg.feature_id = fc.feature_id
  WHERE fc.type_code = p_from AND fc.is_primary AND (p_ids IS NULL OR fc.feature_id = ANY (p_ids))
    AND NOT (fg.role = ANY (roles));
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '目的分類不允許這些圖徵現有的形狀，請先處理：%', left(bad, 500) USING ERRCODE = 'check_violation';
  END IF;
  SELECT count(DISTINCT fc.feature_id) INTO n FROM core.feature_class fc
  WHERE fc.type_code = p_from AND (p_ids IS NULL OR fc.feature_id = ANY (p_ids));
  -- 兩個分類都有的：先刪掉來源那一列，再把目的升成主分類（來源原本是主分類的）。
  -- 分兩個指令：一筆只能有一個主分類的限制是立即檢查的，同一個指令裡刪與改的先後沒有保證
  WITH d AS (
    DELETE FROM core.feature_class fc
    WHERE fc.type_code = p_from AND (p_ids IS NULL OR fc.feature_id = ANY (p_ids))
      AND EXISTS (SELECT 1 FROM core.feature_class t WHERE t.feature_id = fc.feature_id AND t.type_code = p_to)
    RETURNING fc.feature_id, fc.is_primary
  )
  SELECT array_agg(d.feature_id) FILTER (WHERE d.is_primary) INTO promote FROM d;
  UPDATE core.feature_class SET is_primary = true WHERE type_code = p_to AND feature_id = ANY (COALESCE(promote, '{}'));
  -- 其餘的直接換代碼（主、次不變）
  UPDATE core.feature_class SET type_code = p_to
  WHERE type_code = p_from AND (p_ids IS NULL OR feature_id = ANY (p_ids));
  RETURN n;
END $$;

-- ============================================================
-- 1. 分類樹
-- ============================================================
CREATE OR REPLACE FUNCTION admin.types()
RETURNS TABLE (
  code text, parent_code text, name_zh text, name_en text, state text, map_hidden boolean, hidden_by text,
  sort_order integer, note text, default_link text, allowed_geom text[], n_primary bigint, n_secondary bigint,
  n_mappings bigint, aliases text[], display jsonb
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  WITH cnt AS (
    SELECT fc.type_code, count(*) FILTER (WHERE fc.is_primary) AS n_primary, count(*) FILTER (WHERE NOT fc.is_primary) AS n_secondary
    FROM core.feature_class fc WHERE fc.type_code = 'LMK' OR fc.type_code LIKE 'LMK.%' GROUP BY fc.type_code
  )
  SELECT t.code, t.parent_code, t.name_zh, t.name_en, t.state, t.map_hidden,
         (SELECT h.code FROM core.feature_type h
          WHERE h.map_hidden AND h.code <> t.code AND left(t.code, length(h.code) + 1) = h.code || '.'
          ORDER BY length(h.code) LIMIT 1),
         t.sort_order, t.note, t.default_link, t.allowed_geom,
         COALESCE(c.n_primary, 0), COALESCE(c.n_secondary, 0),
         (SELECT count(*) FROM core.feature_type_mapping m WHERE m.feature_type_code = t.code),
         (SELECT array_agg(a.name ORDER BY a.name) FROM core.feature_type_alias a WHERE a.type_code = t.code),
         (SELECT jsonb_agg(jsonb_build_object(
                   'role', d.role, 'minZoom', d.min_zoom, 'maxZoom', d.max_zoom, 'labelMinZoom', d.label_min_zoom,
                   'sortKey', d.sort_key, 'definedAt', d.defined_at, 'own', d.defined_at = t.code) ORDER BY d.role)
          FROM core.v_type_display_resolved d WHERE d.type_code = t.code)
  FROM core.feature_type t
  LEFT JOIN cnt c ON c.type_code = t.code
  WHERE t.code = 'LMK' OR t.code LIKE 'LMK.%'
  ORDER BY t.code
$$;

-- ============================================================
-- 2. 名稱、新增細類
-- ============================================================
CREATE OR REPLACE FUNCTION admin.set_type_info(p_code text, p_name_zh text, p_name_en text, p_sort_order integer, p_note text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code);
BEGIN
  IF p_name_zh IS NULL OR btrim(p_name_zh) = '' THEN
    RAISE EXCEPTION '名稱不能空白' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM core.feature_type s WHERE s.parent_code IS NOT DISTINCT FROM t.parent_code AND s.code <> t.code
             AND s.state <> 'retired' AND s.name_zh = btrim(p_name_zh)) THEN
    RAISE EXCEPTION '同一層已經有「%」', btrim(p_name_zh) USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.feature_type
  SET name_zh = btrim(p_name_zh), name_en = NULLIF(btrim(p_name_en), ''), sort_order = p_sort_order, note = NULLIF(btrim(p_note), '')
  WHERE code = p_code;
END $$;

CREATE OR REPLACE FUNCTION admin.add_type(p_parent text, p_segment text, p_name_zh text, p_name_en text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE par core.feature_type := admin._lmk_type(p_parent); v_code text;
BEGIN
  IF par.state <> 'active' THEN
    RAISE EXCEPTION '上層「%」正在整理或已淘汰，不能再加細類', par.name_zh USING ERRCODE = 'check_violation';
  END IF;
  IF p_segment IS NULL OR p_segment !~ '^[A-Z0-9_]{1,20}$' THEN
    RAISE EXCEPTION '代碼的最後一段：1～20 個大寫英文、數字或底線' USING ERRCODE = 'check_violation';
  END IF;
  v_code := par.code || '.' || p_segment;
  IF EXISTS (SELECT 1 FROM core.feature_type WHERE code = v_code) THEN
    RAISE EXCEPTION '代碼 % 已經有了', v_code USING ERRCODE = 'check_violation';
  END IF;
  IF p_name_zh IS NULL OR btrim(p_name_zh) = '' THEN
    RAISE EXCEPTION '名稱不能空白' USING ERRCODE = 'check_violation';
  END IF;
  IF EXISTS (SELECT 1 FROM core.feature_type s WHERE s.parent_code = par.code AND s.state <> 'retired' AND s.name_zh = btrim(p_name_zh)) THEN
    RAISE EXCEPTION '同一層已經有「%」', btrim(p_name_zh) USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO core.feature_type (code, parent_code, name_zh, name_en, default_link, allowed_geom, state)
  VALUES (v_code, par.code, btrim(p_name_zh), NULLIF(btrim(p_name_en), ''), par.default_link, '{}', 'active');
  RETURN v_code;
END $$;

-- ============================================================
-- 3. 顯示設定
-- ============================================================
CREATE OR REPLACE FUNCTION admin.set_type_display(
  p_code text, p_role text, p_min_zoom smallint, p_max_zoom smallint, p_label_min_zoom smallint, p_sort_key smallint
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code); d core.v_type_display_resolved;
BEGIN
  SELECT * INTO d FROM core.v_type_display_resolved WHERE type_code = p_code AND role = p_role;
  IF NOT FOUND THEN
    RAISE EXCEPTION '「%」沒有「%」的顯示設定可以調整', t.name_zh, p_role USING ERRCODE = 'check_violation';
  END IF;
  IF p_min_zoom IS NULL OR p_max_zoom IS NULL OR p_sort_key IS NULL THEN
    RAISE EXCEPTION '出現級、最大級、排擠順序都要填' USING ERRCODE = 'check_violation';
  END IF;
  IF p_min_zoom NOT BETWEEN 0 AND 24 OR p_max_zoom NOT BETWEEN 0 AND 24 OR p_min_zoom > p_max_zoom THEN
    RAISE EXCEPTION '出現級要在 0～24、且不大於最大級' USING ERRCODE = 'check_violation';
  END IF;
  IF p_label_min_zoom IS NOT NULL AND p_label_min_zoom NOT BETWEEN 0 AND 24 THEN
    RAISE EXCEPTION '名稱級要在 0～24 或空白' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO core.feature_type_display
    (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules)
  VALUES (p_code, p_role, d.tile_layer, p_min_zoom, p_max_zoom, p_sort_key, d.z_order, p_label_min_zoom, d.label_field, d.style_key, d.rules)
  ON CONFLICT (type_code, role) DO UPDATE
    SET min_zoom = EXCLUDED.min_zoom, max_zoom = EXCLUDED.max_zoom, sort_key = EXCLUDED.sort_key, label_min_zoom = EXCLUDED.label_min_zoom;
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
                 WHERE x.role = p_role AND x.type_code <> p_code AND left(p_code, length(x.type_code) + 1) = x.type_code || '.') THEN
    RAISE EXCEPTION '上層沒有「%」的設定可以沿用，這一層的設定不能拿掉', p_role USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM core.feature_type_display WHERE type_code = p_code AND role = p_role;
END $$;

-- 改 p_code 這一層的顯示設定，會影響的圖徵：主分類是它或它的下層、而且目前沿用的設定來自它或它的上層（下層自己設定的不受影響）
CREATE OR REPLACE FUNCTION admin.display_impact(p_code text, p_role text) RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT count(*)
  FROM core.v_visible_feature vf
  JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = p_role
  WHERE (vf.primary_type = p_code OR left(vf.primary_type, length(p_code) + 1) = p_code || '.')
    AND (d.defined_at = p_code OR left(p_code, length(d.defined_at) + 1) = d.defined_at || '.')
$$;

CREATE OR REPLACE FUNCTION admin.set_type_hidden(p_code text, p_hidden boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code);
BEGIN
  IF p_code = 'LMK' THEN
    RAISE EXCEPTION '最上層「地標」不能整個不顯示' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.feature_type SET map_hidden = COALESCE(p_hidden, false) WHERE code = t.code;
END $$;

-- ============================================================
-- 4. 合併
-- ============================================================
CREATE OR REPLACE FUNCTION admin.merge_preview(p_from text, p_to text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE f core.feature_type := admin._lmk_type(p_from); t core.feature_type := admin._lmk_type(p_to);
        roles text[] := COALESCE(core.type_allowed_roles(p_to), '{}'); problems text[] := '{}';
BEGIN
  IF f.code = t.code THEN problems := problems || '來源與目的是同一個分類'::text; END IF;
  IF f.state = 'retired' THEN problems := problems || format('「%s」已淘汰', f.name_zh); END IF;
  IF t.state <> 'active' THEN problems := problems || format('目的分類「%s」不是使用中', t.name_zh); END IF;
  IF f.code = 'LMK' OR f.parent_code = 'LMK' THEN problems := problems || '最上層與大類不能合併（只能合併細類）'::text; END IF;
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

CREATE OR REPLACE FUNCTION admin.merge_type(p_from text, p_to text) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE pv jsonb := admin.merge_preview(p_from, p_to); f core.feature_type := admin._lmk_type(p_from); n integer;
BEGIN
  IF jsonb_array_length(pv -> 'problems') > 0 THEN
    RAISE EXCEPTION '不能合併：%', (SELECT string_agg(x, '；') FROM jsonb_array_elements_text(pv -> 'problems') x)
      USING ERRCODE = 'check_violation';
  END IF;
  n := admin._reclass(p_from, p_to, NULL);
  -- 外部對照改指向目的分類（目的已有同一條的就刪掉來源那條）
  DELETE FROM core.feature_type_mapping m WHERE m.feature_type_code = p_from
    AND EXISTS (SELECT 1 FROM core.feature_type_mapping x WHERE x.scheme_code = m.scheme_code AND x.external_code = m.external_code
                AND x.feature_type_code = p_to);
  UPDATE core.feature_type_mapping SET feature_type_code = p_to WHERE feature_type_code = p_from;
  -- 舊名稱（與它原本的舊名稱）變成目的分類的搜尋關鍵字
  INSERT INTO core.feature_type_alias (type_code, name, merged_from) VALUES (p_to, f.name_zh, p_from)
  ON CONFLICT DO NOTHING;
  INSERT INTO core.feature_type_alias (type_code, name, merged_from)
  SELECT p_to, a.name, a.merged_from FROM core.feature_type_alias a WHERE a.type_code = p_from
  ON CONFLICT DO NOTHING;
  DELETE FROM core.feature_type_alias WHERE type_code = p_from;
  DELETE FROM core.feature_type_display WHERE type_code = p_from;
  UPDATE core.feature_type SET state = 'retired' WHERE code = p_from;
  RETURN n;
END $$;

-- ============================================================
-- 5. 拆分與移轉
-- ============================================================
CREATE OR REPLACE FUNCTION admin.start_split(p_code text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code);
BEGIN
  IF t.state <> 'active' THEN
    RAISE EXCEPTION '「%」不是使用中', t.name_zh USING ERRCODE = 'check_violation';
  END IF;
  IF t.code = 'LMK' OR t.parent_code = 'LMK' THEN
    RAISE EXCEPTION '最上層與大類不能拆分（只能拆細類；要細分大類就在底下新增細類）' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.feature_type SET state = 'sorting' WHERE code = p_code;
END $$;

CREATE OR REPLACE FUNCTION admin.cancel_split(p_code text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code);
BEGIN
  IF t.state <> 'sorting' THEN
    RAISE EXCEPTION '「%」不在整理中', t.name_zh USING ERRCODE = 'check_violation';
  END IF;
  UPDATE core.feature_type SET state = 'active' WHERE code = p_code;
END $$;

-- 某分類底下的圖徵（主分類或次要分類），可依名稱與鄉鎮市區篩選、分頁
CREATE OR REPLACE FUNCTION admin.type_features(
  p_code text, p_q text DEFAULT NULL, p_town text DEFAULT NULL, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0
) RETURNS TABLE (feature_id bigint, name text, status text, is_primary boolean, other_types text[], town_name text, total bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  WITH q AS (
    SELECT replace(replace(replace(core.search_norm(p_q), E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') AS pat
  )
  SELECT f.id, f.name, f.status, fc.is_primary,
         (SELECT array_agg(t.name_zh ORDER BY o.is_primary DESC, t.name_zh) FROM core.feature_class o
          JOIN core.feature_type t ON t.code = o.type_code WHERE o.feature_id = f.id AND o.type_code <> p_code),
         (SELECT tw.town_name FROM admin.v_town tw WHERE tw.town_code = left(f.village_code, 8)),
         count(*) OVER ()
  FROM core.feature_class fc
  JOIN core.feature f ON f.id = fc.feature_id
  CROSS JOIN q
  WHERE fc.type_code = p_code
    AND (p_town IS NULL OR left(f.village_code, 8) = p_town)
    AND (q.pat IS NULL OR q.pat = '' OR core.search_norm(f.name) LIKE '%' || q.pat || '%')
  ORDER BY fc.is_primary DESC, f.name, f.id
  LIMIT least(greatest(COALESCE(p_limit, 50), 1), 200) OFFSET greatest(COALESCE(p_offset, 0), 0)
$$;

-- 把選的圖徵從 p_from 移到 p_to。來源在整理中、移空了就自動淘汰。回傳 (移動筆數, 來源剩下筆數)
CREATE OR REPLACE FUNCTION admin.move_features(p_from text, p_to text, p_ids bigint[])
RETURNS TABLE (moved integer, remaining bigint, retired boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE f core.feature_type := admin._lmk_type(p_from); t core.feature_type := admin._lmk_type(p_to); n integer; left_ bigint;
BEGIN
  IF f.code = t.code THEN
    RAISE EXCEPTION '來源與目的是同一個分類' USING ERRCODE = 'check_violation';
  END IF;
  IF f.state = 'retired' THEN
    RAISE EXCEPTION '「%」已淘汰', f.name_zh USING ERRCODE = 'check_violation';
  END IF;
  IF t.state <> 'active' THEN
    RAISE EXCEPTION '目的分類「%」不是使用中', t.name_zh USING ERRCODE = 'check_violation';
  END IF;
  IF p_ids IS NULL OR cardinality(p_ids) = 0 THEN
    RAISE EXCEPTION '沒有選要移的圖徵' USING ERRCODE = 'check_violation';
  END IF;
  n := admin._reclass(p_from, p_to, p_ids);
  SELECT count(*) INTO left_ FROM core.feature_class WHERE type_code = p_from;
  IF f.state = 'sorting' AND left_ = 0 THEN
    DELETE FROM core.feature_type_display WHERE type_code = p_from;
    UPDATE core.feature_type SET state = 'retired' WHERE code = p_from;
  END IF;
  RETURN QUERY SELECT n, left_, (f.state = 'sorting' AND left_ = 0);
END $$;

-- ============================================================
-- 6. 刪除建錯的分類
-- ============================================================
CREATE OR REPLACE FUNCTION admin.delete_type(p_code text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code); why text[] := '{}';
BEGIN
  IF t.code = 'LMK' OR t.parent_code = 'LMK' THEN why := why || '最上層與大類不能刪'::text; END IF;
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

-- ============================================================
-- 7. 權限：只給後端（內部用的 lmk_type、reclass 也不給 PUBLIC）
-- ============================================================
-- 底線開頭的是內部用（_reclass 不做合併的檢查），只收回 PUBLIC、不給後端（冒煙測試第 131 項檢查兩種都對）
DO $$
DECLARE f regprocedure; nm text;
BEGIN
  FOR f, nm IN SELECT p.oid::regprocedure, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'admin' AND p.proname IN ('_lmk_type', '_reclass', 'types', 'set_type_info', 'add_type',
             'set_type_display', 'reset_type_display', 'display_impact', 'set_type_hidden', 'merge_preview', 'merge_type',
             'start_split', 'cancel_split', 'type_features', 'move_features', 'delete_type')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    IF left(nm, 1) <> '_' THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO fgis_app', f);
    END IF;
  END LOOP;
END $$;
