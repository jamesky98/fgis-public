-- 0095 依密度決定出現級 D2：後台（決策紀錄第 38 條「實作設計」第 6 點、「D2 的決定」；開發期程第 11 項）
--
-- 1. 需要整批重算的判斷：重算紀錄 core.density_run 加 ranges_md5（開始重算時分類範圍的指紋，觸發器寫入）；
--    目前的算法有沒有整批算過、參數（params）或分類範圍和最後一次整批重算時不同 → 需要整批重算（使用者決定：改分類範圍、換算法、
--    改參數只標記，由管理者按或等排程，不在存檔時重算全市）。
-- 2. 後台函式（只給後端；SECURITY DEFINER）：
--    admin.density_status()                       算法、參數、需不需要整批重算與原因、最後一次重算、地圖上各級的筆數
--    admin.density_preview(算法, 參數[, ids])     用這組算法與參數算一次（不寫入），和地圖現在的出現級、名稱級比：各級筆數、變了幾筆、變動清單
--    admin.density_apply(算法, 參數)              存參數與算法（admin.set_setting，範圍檢查照舊）並整批重算；關閉（0）只存、不重算
--    admin.density_runs(筆數)                     重算紀錄（新的在前）
--    admin.set_type_density(分類, 角色, 最早, 最晚, 名稱最晚)  改分類的範圍；三個都空白＝回到預設公式（core.density_default_range）
--    參數（jsonb）的鍵：grid_px、grid_icons、grid_chars、label_px、dist_px（沒給的照目前的值）；範圍檢查用 core.app_setting 的上下限。
-- 3. admin.types() 的顯示設定加 autoMinZoom、autoMaxZoom、autoLabelMaxZoom（分類分頁顯示、修改範圍）。
-- 4. 重要地標（使用者 2026-11-18；決策紀錄第 38 條「D2 的決定」）：
--    - 「反而延後」「沒有作用」：打開依密度、分類有範圍、沒有主點覆寫時和分類的最晚級（名稱最晚級）比：晚於最晚級＝反而延後、
--      不早於最晚級＝沒有作用；關閉時照舊和分類的出現級比。admin.v_featured 加 density_max_zoom、density_label_max_zoom
--      （有這兩欄＝用範圍判斷），admin.featured_page、admin.featured_in_view 跟著回傳（回傳欄位改變：DROP 後重建、權限寫回）。
--    - 「太擠」改用畫面上的密度判斷，兩種都列（admin.featured_crowded）：
--      一格被占滿 crowded_cell：z11～z16 某一級、格子配額的某一格（map.density_grid_px）裡，到那一級已出現的重要地標數
--        達到每格圖示數（map.density_grid_icons）。同一群在下一級仍占滿同一格的，只列最大的那一級（範圍最小、最具體）。
--      兩個貼太近 crowded_close：兩個重要地標都出現的第一級（不早於 z11），畫面上的距離（與排擠距離的演算法相同：
--        x、y 方向都小於 map.density_dist_px）→ 圖示可能疊在一起。
--      只看地標點圖層的重要地標（含重要建物的代表點；道路、水系是線，不列）；不分算法、關閉時也判斷。
--      admin.featured_areas().crowded＝這一區有重要地標在太擠的群裡；admin.featured_issues() 的 crowded 拆成兩種（筆數是群數）。
--    - 拿掉系統參數 admin.featured_town_max（「一個鄉鎮市區超過幾筆」）。
--
-- 改壞開關（冒煙測試檔頭）：density_apply_no_recompute、density_stale_params_blind、density_stale_ranges_blind、
-- density_preview_writes、density_type_range_ignored（第 255 項）；featured_issue_range_off、featured_crowded_cell_off、
-- featured_crowded_close_off（第 256 項）。0024 的 featured_crowded_off 拿掉（判斷改寫，第 132 項的太擠改在第 256 項）。

SET LOCAL fgis.source = 'seed:0095';
SET LOCAL fgis.reason = '0095 依密度決定出現級 D2：後台（決策紀錄第 38 條）';

-- ============================================================
-- 1. 需要整批重算的判斷
-- ============================================================
-- 分類範圍的指紋：依密度的每一列（分類、角色、最早、最晚、名稱最晚）
CREATE OR REPLACE FUNCTION core.density_ranges_md5() RETURNS text
LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $$
  SELECT md5(COALESCE(string_agg(format('%s|%s|%s|%s|%s', d.type_code, d.role, d.auto_min_zoom, d.auto_max_zoom, d.auto_label_max_zoom),
                                 ';' ORDER BY d.type_code, d.role), ''))
  FROM core.feature_type_display d
  WHERE d.auto_max_zoom IS NOT NULL
$$;
REVOKE ALL ON FUNCTION core.density_ranges_md5() FROM PUBLIC;

ALTER TABLE core.density_run ADD COLUMN IF NOT EXISTS ranges_md5 text;
COMMENT ON COLUMN core.density_run.ranges_md5 IS '開始重算時分類範圍的指紋（core.density_ranges_md5；0095，判斷需不需要整批重算）';

CREATE OR REPLACE FUNCTION core.trg_density_run_ranges() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  NEW.ranges_md5 := core.density_ranges_md5();
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION core.trg_density_run_ranges() FROM PUBLIC;
DROP TRIGGER IF EXISTS t10_ranges ON core.density_run;
CREATE TRIGGER t10_ranges BEFORE INSERT ON core.density_run
  FOR EACH ROW EXECUTE FUNCTION core.trg_density_run_ranges();

-- 0093 之後的重算（分類範圍從 0093 起沒有改過：後台還不能改）
UPDATE core.density_run SET ranges_md5 = core.density_ranges_md5() WHERE ranges_md5 IS NULL;

-- 參數（jsonb 的鍵 ↔ 系統參數）
CREATE OR REPLACE FUNCTION core.density_param_keys()
RETURNS TABLE (pkey text, setting_key text)
LANGUAGE sql IMMUTABLE AS $$
  VALUES ('grid_px', 'map.density_grid_px'), ('grid_icons', 'map.density_grid_icons'), ('grid_chars', 'map.density_grid_chars'),
         ('label_px', 'map.density_label_px'), ('dist_px', 'map.density_dist_px')
$$;
REVOKE ALL ON FUNCTION core.density_param_keys() FROM PUBLIC;

-- 檢查並補齊參數：沒給的照目前的值；不認得的鍵、不是數字、超出系統參數上下限的擋下
CREATE OR REPLACE FUNCTION admin._density_params(p jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE k text; r record; v numeric; out jsonb := '{}';
BEGIN
  IF p IS NOT NULL AND jsonb_typeof(p) <> 'object' THEN
    RAISE EXCEPTION '參數要是物件' USING ERRCODE = 'check_violation';
  END IF;
  FOR k IN SELECT jsonb_object_keys(COALESCE(p, '{}')) LOOP
    IF NOT EXISTS (SELECT 1 FROM core.density_param_keys() x WHERE x.pkey = k) THEN
      RAISE EXCEPTION '不認得的參數：%', k USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;
  FOR r IN SELECT x.pkey, s.value, s.min_value, s.max_value, s.unit, s.description
           FROM core.density_param_keys() x JOIN core.app_setting s ON s.key = x.setting_key LOOP
    IF p ? r.pkey THEN
      IF jsonb_typeof(p -> r.pkey) <> 'number' THEN
        RAISE EXCEPTION '%要是數字', r.description USING ERRCODE = 'check_violation';
      END IF;
      v := (p ->> r.pkey)::numeric;
      IF v < r.min_value OR v > r.max_value THEN
        RAISE EXCEPTION '%超出範圍：要在 % ～ %（%）之間', r.description, r.min_value, r.max_value, r.unit USING ERRCODE = 'check_violation';
      END IF;
    ELSE
      v := r.value;
    END IF;
    out := out || jsonb_build_object(r.pkey, v);
  END LOOP;
  RETURN out;
END $$;
REVOKE ALL ON FUNCTION admin._density_params(jsonb) FROM PUBLIC;

-- ============================================================
-- 2. 後台函式
-- ============================================================
CREATE OR REPLACE FUNCTION admin.density_status() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE
  v_algo   integer := COALESCE((SELECT value FROM core.app_setting WHERE key = 'map.density_algo')::integer, 0);
  v_params jsonb := core.density_params();
  v_md5    text := core.density_ranges_md5();
  lf       core.density_run;
  reasons  text[] := '{}';
BEGIN
  SELECT * INTO lf FROM core.density_run
  WHERE algo = v_algo AND scope_ids IS NULL AND finished_at IS NOT NULL AND source <> 'test'
  ORDER BY id DESC LIMIT 1;
  IF v_algo <> 0 THEN
    IF lf.id IS NULL THEN
      reasons := reasons || '這個算法還沒有整批算過'::text;
    ELSE
      IF lf.params IS DISTINCT FROM v_params THEN reasons := reasons || '參數改過'::text; END IF;
      IF lf.ranges_md5 IS DISTINCT FROM v_md5 THEN reasons := reasons || '分類的範圍改過'::text; END IF;
    END IF;
  END IF;
  RETURN jsonb_build_object(
    'algo', v_algo,
    'params', v_params,
    'settings', (SELECT jsonb_agg(jsonb_build_object('key', s.key, 'value', s.value, 'minValue', s.min_value, 'maxValue', s.max_value,
                                                     'unit', s.unit, 'description', s.description,
                                                     'updatedAt', s.updated_at, 'updatedBy', s.updated_by) ORDER BY s.key)
                 FROM core.app_setting s WHERE s.key LIKE 'map.density\_%'),
    'needsRecompute', cardinality(reasons) > 0,
    'reasons', to_jsonb(reasons),
    'lastFull', CASE WHEN lf.id IS NOT NULL THEN jsonb_build_object('id', lf.id, 'algo', lf.algo, 'source', lf.source,
                     'startedAt', lf.started_at, 'finishedAt', lf.finished_at, 'nItems', lf.n_items, 'nChanged', lf.n_changed, 'actor', lf.actor) END,
    'results', (SELECT count(*) FROM core.feature_zoom_auto za WHERE za.algo = v_algo),
    -- 地圖上各級：從這一級開始出現（圖示）、開始標名稱的筆數（z11 含更早的；地標點只掃一次）
    'zoom', (WITH lp AS MATERIALIZED (
               SELECT GREATEST(x.min_zoom, 11) AS zi, GREATEST(x.label_min_zoom, x.min_zoom, 11) AS zl FROM pub.landmark_point x)
             SELECT jsonb_agg(jsonb_build_object('z', s.z, 'icons', s.icons, 'labels', s.labels) ORDER BY s.z)
             FROM (SELECT z.z, count(*) FILTER (WHERE lp.zi = z.z) AS icons, count(*) FILTER (WHERE lp.zl = z.z) AS labels
                   FROM generate_series(11, 17) z(z) CROSS JOIN lp GROUP BY z.z) s)
  );
END $$;

-- 預覽：用這組算法與參數算一次（不寫入），和地圖現在的級數比。p_ids：只算這些（冒煙測試用；後台不給）
CREATE OR REPLACE FUNCTION admin.density_preview(p_algo integer, p_params jsonb, p_ids bigint[] DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  v_params jsonb := admin._density_params(p_params);
  t0 timestamptz := clock_timestamp();
  j  jsonb;
BEGIN
  IF p_algo IS NULL OR p_algo NOT IN (1, 2) THEN
    RAISE EXCEPTION '預覽要選格子配額（1）或排擠距離（2）' USING ERRCODE = 'check_violation';
  END IF;
  IF p_algo = 2 AND (v_params ->> 'label_px')::numeric = 0 THEN
    RAISE EXCEPTION '排擠距離要有名稱框的字級（大於 0）' USING ERRCODE = 'check_violation';
  END IF;
  DROP TABLE IF EXISTS pg_temp.dz_preview;
  CREATE TEMP TABLE dz_preview ON COMMIT DROP AS
  SELECT lp.id, lp.name, lp.type_code, lp.town_code, lp.sort_key,
         lp.min_zoom AS min_now, COALESCE(lp.label_min_zoom, lp.min_zoom) AS label_now,
         COALESCE(c.min_zoom, lp.min_zoom) AS min_new, COALESCE(c.label_min_zoom, lp.label_min_zoom, lp.min_zoom) AS label_new,
         c.feature_id IS NOT NULL AS computed
  FROM pub.landmark_point lp
  LEFT JOIN core.density_compute(p_algo, v_params, p_ids) c ON c.feature_id = lp.id
  WHERE p_ids IS NULL OR lp.id = ANY (p_ids);

  SELECT jsonb_build_object(
    'algo', p_algo,
    'params', v_params,
    'items', count(*),
    'computed', count(*) FILTER (WHERE p.computed),
    'changed', count(*) FILTER (WHERE (p.min_now, p.label_now) IS DISTINCT FROM (p.min_new, p.label_new)),
    'earlier', count(*) FILTER (WHERE p.min_new < p.min_now),
    'later', count(*) FILTER (WHERE p.min_new > p.min_now),
    'labelEarlier', count(*) FILTER (WHERE p.label_new < p.label_now),
    'labelLater', count(*) FILTER (WHERE p.label_new > p.label_now))
  INTO j FROM pg_temp.dz_preview p;

  j := j || jsonb_build_object(
    'zoom', (SELECT jsonb_agg(jsonb_build_object('z', s.z, 'iconsNow', s.i0, 'iconsNew', s.i1, 'labelsNow', s.l0, 'labelsNew', s.l1) ORDER BY s.z)
             FROM (SELECT z.z,
                          count(*) FILTER (WHERE GREATEST(p.min_now, 11) = z.z) AS i0,
                          count(*) FILTER (WHERE GREATEST(p.min_new, 11) = z.z) AS i1,
                          count(*) FILTER (WHERE GREATEST(p.label_now, p.min_now, 11) = z.z) AS l0,
                          count(*) FILTER (WHERE GREATEST(p.label_new, p.min_new, 11) = z.z) AS l1
                   FROM generate_series(11, 17) z(z) CROSS JOIN pg_temp.dz_preview p GROUP BY z.z) s),
    -- 變動清單：級數差最多的在前（最多 300 筆）
    'changes', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'typeName', t.name_zh, 'townName', tw.town_name,
                                  'minNow', p.min_now, 'minNew', p.min_new, 'labelNow', p.label_now, 'labelNew', p.label_new)
                                ORDER BY abs(p.min_new - p.min_now) DESC, abs(p.label_new - p.label_now) DESC, p.min_new, p.sort_key, p.id)
                         FROM (SELECT * FROM pg_temp.dz_preview q
                               WHERE (q.min_now, q.label_now) IS DISTINCT FROM (q.min_new, q.label_new)
                               ORDER BY abs(q.min_new - q.min_now) DESC, abs(q.label_new - q.label_now) DESC, q.min_new, q.sort_key, q.id
                               LIMIT 300) p
                         LEFT JOIN core.feature_type t ON t.code = p.type_code
                         LEFT JOIN admin.v_town tw ON tw.town_code = p.town_code), '[]'::jsonb),
    'seconds', round(extract(epoch FROM clock_timestamp() - t0)::numeric, 2));
  DROP TABLE IF EXISTS pg_temp.dz_preview;
  RETURN j;
END $$;

-- 套用：存參數與算法並整批重算（同一個交易：重算失敗時參數也不存）；關閉只存
CREATE OR REPLACE FUNCTION admin.density_apply(p_algo integer, p_params jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE v_params jsonb := admin._density_params(p_params); r record;
BEGIN
  IF p_algo IS NULL OR p_algo NOT IN (0, 1, 2) THEN
    RAISE EXCEPTION '算法要是 0（關閉）、1（格子配額）或 2（排擠距離）' USING ERRCODE = 'check_violation';
  END IF;
  FOR r IN SELECT x.setting_key, (v_params ->> x.pkey)::numeric AS v, s.value
           FROM core.density_param_keys() x JOIN core.app_setting s ON s.key = x.setting_key LOOP
    IF r.v IS DISTINCT FROM r.value THEN
      PERFORM admin.set_setting(r.setting_key, r.v);
    END IF;
  END LOOP;
  IF (SELECT value FROM core.app_setting WHERE key = 'map.density_algo') IS DISTINCT FROM p_algo THEN
    PERFORM admin.set_setting('map.density_algo', p_algo);
  END IF;
  IF p_algo = 0 THEN
    RETURN jsonb_build_object('algo', 0);
  END IF;
  RETURN core.density_recompute('manual', NULL, p_algo);
END $$;

CREATE OR REPLACE FUNCTION admin.density_runs(p_limit integer DEFAULT 20)
RETURNS TABLE (id bigint, algo smallint, params jsonb, source text, scope_ids integer, started_at timestamptz, finished_at timestamptz,
               n_items integer, n_changed integer, actor text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT r.id, r.algo, r.params, r.source, r.scope_ids, r.started_at, r.finished_at, r.n_items, r.n_changed, r.actor
  FROM core.density_run r
  WHERE r.source <> 'test'
  ORDER BY r.id DESC
  LIMIT least(greatest(COALESCE(p_limit, 20), 1), 200)
$$;

-- 改分類的範圍（依密度的最早級、最晚級、名稱最晚級）。這一層沒有自己的顯示設定時另設一列（其他欄位照沿用的），
-- 同 admin.set_type_display。三個都空白＝回到預設公式（觸發器 t10_density_range 補上）
CREATE OR REPLACE FUNCTION admin.set_type_density(p_code text, p_role text, p_min smallint, p_max smallint, p_label_max smallint)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE t core.feature_type := admin._lmk_type(p_code); d core.v_type_display_resolved;
BEGIN
  SELECT * INTO d FROM core.v_type_display_resolved WHERE type_code = p_code AND role = p_role;
  IF NOT FOUND OR (core.density_default_range(p_code, p_role, d.tile_layer, d.min_zoom, d.label_min_zoom)).auto_max_zoom IS NULL THEN
    RAISE EXCEPTION '「%」的「%」不依密度決定出現級（只有地標點的主點）', t.name_zh, p_role USING ERRCODE = 'check_violation';
  END IF;
  IF NOT ((p_min IS NULL AND p_max IS NULL AND p_label_max IS NULL)
          OR (p_min BETWEEN 11 AND 17 AND p_max BETWEEN 11 AND 17 AND p_label_max BETWEEN 11 AND 17
              AND p_min <= p_max AND p_max <= p_label_max)) THEN
    RAISE EXCEPTION '最早級、最晚級、名稱最晚級都要在 11～17，而且最早 ≤ 最晚 ≤ 名稱最晚（三個都空白＝回到預設）' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO core.feature_type_display
    (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules,
     auto_min_zoom, auto_max_zoom, auto_label_max_zoom)
  VALUES (p_code, p_role, d.tile_layer, d.min_zoom, d.max_zoom, d.sort_key, d.z_order, d.label_min_zoom, d.label_field, d.style_key, d.rules,
          p_min, p_max, p_label_max)
  ON CONFLICT (type_code, role) DO UPDATE
    SET auto_min_zoom = EXCLUDED.auto_min_zoom, auto_max_zoom = EXCLUDED.auto_max_zoom, auto_label_max_zoom = EXCLUDED.auto_label_max_zoom;
END $$;

-- ============================================================
-- 3. admin.types()：顯示設定加範圍（0031 的定義，display 多三個鍵）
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
                   'styleKey', d.style_key,
                   'autoMinZoom', d.auto_min_zoom, 'autoMaxZoom', d.auto_max_zoom, 'autoLabelMaxZoom', d.auto_label_max_zoom) ORDER BY d.role)
          FROM core.v_type_display_resolved d WHERE d.type_code = t.code)
  FROM core.feature_type t
  LEFT JOIN cnt c ON c.type_code = t.code
  ORDER BY t.code
$$;

-- ============================================================
-- 4. 重要地標
-- ============================================================
-- 4-1. 問題種類：打開依密度時和分類的範圍比（0056 的定義；df 多兩欄，最後加兩欄）
CREATE OR REPLACE VIEW admin.v_featured AS
SELECT fl.feature_id, f.name, f.status, fc.type_code, t.name_zh AS type_name,
       left(f.village_code, 5) AS county_code, left(f.village_code, 8) AS town_code, f.village_code,
       fl.min_zoom, fl.label_min_zoom, fl.reason,
       df.min_zoom       AS default_min_zoom,
       df.label_min_zoom AS default_label_min_zoom,
       f.rep_point,
       CASE
         WHEN NOT COALESCE(df.on_map, false) THEN 'hidden'
         WHEN fl.min_zoom > COALESCE(df.density_max_zoom, df.min_zoom)
           OR fl.label_min_zoom > COALESCE(df.density_label_max_zoom, df.label_min_zoom) THEN 'later'
         WHEN (fl.min_zoom IS NULL OR fl.min_zoom >= COALESCE(df.density_max_zoom, df.min_zoom))
          AND (fl.label_min_zoom IS NULL OR fl.label_min_zoom >= COALESCE(df.density_label_max_zoom, df.label_min_zoom)) THEN 'no_effect'
       END AS issue,
       df.density_max_zoom,
       df.density_label_max_zoom
FROM core.featured_landmark fl
JOIN core.feature f ON f.id = fl.feature_id
LEFT JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
LEFT JOIN core.feature_type t ON t.code = fc.type_code
LEFT JOIN LATERAL (
  -- 地標、建物：地標點圖層（建物是代表點，0056）的點顯示設定（與 pub.landmark_point 的 COALESCE 去掉重要地標那一項相同）
  -- 0095：打開依密度、分類有範圍、沒有主點覆寫時，另給最晚級、名稱最晚級（問題種類和範圍比）
  SELECT lp.type_code IS NOT NULL AS on_map, COALESCE(an.min_zoom, d.min_zoom) AS min_zoom, d.label_min_zoom,
         CASE WHEN da.algo <> 0 AND an.min_zoom IS NULL THEN d.auto_max_zoom END AS density_max_zoom,
         CASE WHEN da.algo <> 0 AND an.min_zoom IS NULL THEN d.auto_label_max_zoom END AS density_label_max_zoom
  FROM (SELECT 1) one
  CROSS JOIN (SELECT COALESCE(max(st.value), 0)::smallint AS algo FROM core.app_setting st WHERE st.key = 'map.density_algo') da
  LEFT JOIN LATERAL (SELECT x.type_code FROM pub.landmark_point x WHERE x.id = f.id) lp ON true
  LEFT JOIN LATERAL (
    SELECT a.min_zoom FROM core.feature_geom a
    WHERE a.feature_id = f.id AND a.role = 'anchor'
    ORDER BY a.geom_id LIMIT 1
  ) an ON true
  LEFT JOIN core.v_type_display_resolved d ON d.role = 'anchor' AND d.type_code = COALESCE(lp.type_code, fc.type_code)
  WHERE split_part(fc.type_code, '.', 1) NOT IN ('TRN', 'WTR')
  UNION ALL
  -- 交通、水系：中心線的顯示設定（各段取最早的）；不依密度
  SELECT EXISTS (SELECT 1 FROM pub.transport_line tl WHERE tl.id = f.id) OR EXISTS (SELECT 1 FROM pub.water_line wl WHERE wl.id = f.id)
           OR EXISTS (SELECT 1 FROM pub.transport_single ts WHERE ts.id = f.id) OR EXISTS (SELECT 1 FROM pub.water_single ws WHERE ws.id = f.id),
         min(COALESCE(g.min_zoom, d.min_zoom))::smallint, min(d.label_min_zoom)::smallint,
         NULL::smallint, NULL::smallint
  FROM core.feature_geom g
  LEFT JOIN core.v_type_display_resolved d ON d.role = 'centerline' AND d.type_code = COALESCE(g.type_code, fc.type_code)
  WHERE g.feature_id = f.id AND g.role = 'centerline' AND split_part(fc.type_code, '.', 1) IN ('TRN', 'WTR')
  HAVING count(*) > 0
) df ON true;
REVOKE ALL ON admin.v_featured FROM PUBLIC;

-- 4-2. 清單與地圖模式回傳範圍（回傳欄位改變：DROP 後重建，0024、0025 的內容，最後加兩欄）
DROP FUNCTION IF EXISTS admin.featured_page(text, text, text, text, text, integer, integer);
CREATE FUNCTION admin.featured_page(
  p_county text DEFAULT NULL, p_town text DEFAULT NULL, p_q text DEFAULT NULL, p_issue text DEFAULT NULL,
  p_sort text DEFAULT 'zoom', p_limit integer DEFAULT 50, p_offset integer DEFAULT 0
) RETURNS TABLE (
  feature_id bigint, name text, type_code text, type_name text, status text,
  county_name text, town_name text, min_zoom smallint, label_min_zoom smallint,
  default_min_zoom smallint, default_label_min_zoom smallint, reason text, issue text,
  lon double precision, lat double precision, total bigint,
  density_max_zoom smallint, density_label_max_zoom smallint
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH q AS (
    SELECT replace(replace(replace(core.search_norm(p_q), E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') AS pat
  ), hit AS (
    SELECT x.*, tw.county_name, tw.town_name, count(*) OVER () AS total
    FROM admin.v_featured x
    LEFT JOIN admin.v_town tw ON tw.town_code = x.town_code
    CROSS JOIN q
    WHERE (p_county IS NULL OR x.county_code = p_county)
      AND (p_town IS NULL OR x.town_code = p_town)
      AND (q.pat IS NULL OR q.pat = '' OR core.search_norm(x.name) LIKE '%' || q.pat || '%')
      AND (p_issue IS NULL OR (p_issue = 'any' AND x.issue IS NOT NULL) OR x.issue = p_issue)
  )
  SELECT h.feature_id, h.name, h.type_code, h.type_name, h.status, h.county_name, h.town_name,
         h.min_zoom, h.label_min_zoom, h.default_min_zoom, h.default_label_min_zoom, h.reason, h.issue,
         ST_X(ST_Transform(h.rep_point, 4326)), ST_Y(ST_Transform(h.rep_point, 4326)), h.total,
         h.density_max_zoom, h.density_label_max_zoom
  FROM hit h
  ORDER BY
    CASE WHEN p_sort = 'name' THEN h.name END,
    CASE WHEN p_sort = 'area' THEN h.town_code END,
    COALESCE(h.min_zoom, h.default_min_zoom), COALESCE(h.label_min_zoom, h.default_label_min_zoom), h.name, h.feature_id
  LIMIT least(greatest(COALESCE(p_limit, 50), 1), 200) OFFSET greatest(COALESCE(p_offset, 0), 0)
$$;

DROP FUNCTION IF EXISTS admin.featured_in_view(double precision, double precision, double precision, double precision, integer);
CREATE FUNCTION admin.featured_in_view(
  p_west double precision, p_south double precision, p_east double precision, p_north double precision,
  p_limit integer DEFAULT 500
) RETURNS TABLE (
  feature_id bigint, name text, type_code text, type_name text, status text,
  min_zoom smallint, label_min_zoom smallint, default_min_zoom smallint, default_label_min_zoom smallint,
  reason text, issue text, lon double precision, lat double precision, total bigint,
  density_max_zoom smallint, density_label_max_zoom smallint
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH box AS (
    SELECT ST_Transform(ST_MakeEnvelope(p_west, p_south, p_east, p_north, 4326), 3826) AS g
  )
  SELECT x.feature_id, x.name, x.type_code, x.type_name, x.status,
         x.min_zoom, x.label_min_zoom, x.default_min_zoom, x.default_label_min_zoom, x.reason, x.issue,
         ST_X(ST_Transform(x.rep_point, 4326)), ST_Y(ST_Transform(x.rep_point, 4326)), count(*) OVER (),
         x.density_max_zoom, x.density_label_max_zoom
  FROM admin.v_featured x, box
  WHERE x.rep_point && box.g
  ORDER BY COALESCE(x.min_zoom, x.default_min_zoom), x.feature_id
  LIMIT least(greatest(COALESCE(p_limit, 500), 1), 2000)
$$;

-- 4-3. 太擠（兩種）：每一群一列（哪一級、哪幾筆、在哪些鄉鎮市區、群的中心經緯度）
CREATE OR REPLACE FUNCTION admin.featured_crowded()
RETURNS TABLE (kind text, zoom smallint, feature_ids bigint[], names text[], town_codes text[], lon double precision, lat double precision)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH prm AS (
    SELECT core.setting_value('map.density_grid_px')::double precision AS gpx,
           core.setting_value('map.density_grid_icons')::integer AS gicon,
           core.setting_value('map.density_dist_px')::double precision AS dpx,
           20037508.342789244::double precision AS w
  ),
  -- 地標點圖層上的重要地標（含重要建物的代表點），z16 以前出現的；畫面座標用 3857
  fp AS MATERIALIZED (
    SELECT lp.id, lp.name, lp.town_code, GREATEST(lp.min_zoom, 11)::integer AS z0, g, ST_X(g) AS x, ST_Y(g) AS y
    FROM pub.landmark_point lp CROSS JOIN LATERAL ST_Transform(lp.geom, 3857) g
    WHERE lp.is_featured AND lp.min_zoom <= 16
  ),
  zz AS (SELECT z, (2 * prm.w) / (256 * power(2, z)) AS m FROM generate_series(11, 16) z, prm),
  -- 一格被占滿：格子與 core.density_compute 相同（原點在 3857 左上角）
  cell AS (
    SELECT zz.z, array_agg(fp.id ORDER BY fp.id) AS ids
    FROM fp JOIN zz ON fp.z0 <= zz.z CROSS JOIN prm
    GROUP BY zz.z, floor((fp.x + prm.w) / (prm.gpx * zz.m)), floor((prm.w - fp.y) / (prm.gpx * zz.m)), prm.gicon
    HAVING count(*) >= prm.gicon
  ),
  cell_kept AS (
    SELECT c.* FROM cell c
    WHERE NOT EXISTS (SELECT 1 FROM cell c2 WHERE c2.z = c.z + 1 AND c2.ids = c.ids)
  ),
  -- 兩個貼太近：兩個都出現的第一級，x、y 方向都小於排擠距離（同 core.density_compute 的排擠距離）
  close AS (
    SELECT GREATEST(a.z0, b.z0) AS z, ARRAY[a.id, b.id] AS ids
    FROM fp a JOIN fp b ON a.id < b.id AND ST_DWithin(a.g, b.g, (SELECT prm.dpx * zz.m * 1.5 FROM prm, zz WHERE zz.z = 11))
    CROSS JOIN prm
    JOIN zz ON zz.z = GREATEST(a.z0, b.z0)
    WHERE abs(a.x - b.x) < prm.dpx * zz.m AND abs(a.y - b.y) < prm.dpx * zz.m
  ),
  grp AS (
    SELECT 'crowded_cell'::text AS kind, z, ids FROM cell_kept
    UNION ALL
    SELECT 'crowded_close', z, ids FROM close
  )
  SELECT g.kind, g.z::smallint, g.ids,
         (SELECT array_agg(fp.name ORDER BY fp.id) FROM fp WHERE fp.id = ANY (g.ids)),
         (SELECT array_agg(DISTINCT fp.town_code) FROM fp WHERE fp.id = ANY (g.ids) AND fp.town_code IS NOT NULL),
         ST_X(cc.c), ST_Y(cc.c)
  FROM grp g
  CROSS JOIN LATERAL (SELECT ST_Transform(ST_Centroid(ST_Collect(fp.g)), 4326) AS c FROM fp WHERE fp.id = ANY (g.ids)) cc
  ORDER BY g.kind, cardinality(g.ids) DESC, g.z, g.ids
$$;

CREATE OR REPLACE FUNCTION admin.featured_areas()
RETURNS TABLE (county_code text, county_name text, town_code text, town_name text, n bigint, n_issues bigint, crowded boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  WITH cr AS (SELECT DISTINCT unnest(c.town_codes) AS town_code FROM admin.featured_crowded() c)
  SELECT tw.county_code, tw.county_name, tw.town_code, tw.town_name, count(*),
         count(*) FILTER (WHERE x.issue IS NOT NULL),
         EXISTS (SELECT 1 FROM cr WHERE cr.town_code = tw.town_code)
  FROM admin.v_featured x
  JOIN admin.v_town tw ON tw.town_code = x.town_code
  GROUP BY tw.county_code, tw.county_name, tw.town_code, tw.town_name
  ORDER BY tw.county_code, tw.town_code
$$;

-- 太擠的筆數是群數；towns：有重要地標在這些群裡的鄉鎮市區（群多的在前）
CREATE OR REPLACE FUNCTION admin.featured_issues()
RETURNS TABLE (kind text, n bigint, towns text[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT x.issue, count(*), NULL::text[] FROM admin.v_featured x WHERE x.issue IS NOT NULL GROUP BY x.issue
  UNION ALL
  SELECT c.kind, count(*),
         (SELECT array_agg(t.town_code ORDER BY t.n DESC, t.town_code)
          FROM (SELECT u.town_code, count(*) AS n FROM admin.featured_crowded() c2 CROSS JOIN LATERAL unnest(c2.town_codes) u(town_code)
                WHERE c2.kind = c.kind GROUP BY u.town_code) t)
  FROM admin.featured_crowded() c
  GROUP BY c.kind
$$;

-- 4-4. 拿掉「一個鄉鎮市區超過幾筆」的門檻
DELETE FROM core.app_setting WHERE key = 'admin.featured_town_max';

-- ============================================================
-- 5. 權限：後台函式只給後端（底線開頭的內部函式不給）
-- ============================================================
REVOKE ALL ON FUNCTION admin.density_status() FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.density_preview(integer, jsonb, bigint[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.density_apply(integer, jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.density_runs(integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.set_type_density(text, text, smallint, smallint, smallint) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.featured_page(text, text, text, text, text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.featured_in_view(double precision, double precision, double precision, double precision, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.featured_crowded() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.density_status() TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.density_preview(integer, jsonb, bigint[]) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.density_apply(integer, jsonb) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.density_runs(integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.set_type_density(text, text, smallint, smallint, smallint) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.featured_page(text, text, text, text, text, integer, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.featured_in_view(double precision, double precision, double precision, double precision, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION admin.featured_crowded() TO fgis_app;
