-- 0091 篩選工具第一期：依條件列出清單（開發期程第 10 項的 22-5；決策紀錄第 37 條，使用者 2026-11-13 決定）
--
-- 1. api.filter_options(角色)：篩選面板的選項——分類樹（瀏覽頁不含不在地圖上顯示的分類）、有圖徵的鄉鎮市區與村里、
--    狀態（只給編輯者）。
-- 2. api.filter_features(條件, 角色)：符合的圖徵，一頁 50 筆＋總筆數。
--    條件之間是「而且」，同一個條件選好幾個是「或」。
--    - 分類：主分類與次要分類都算，選上層包含底下的細類（core.type_ancestor 含自己）。
--    - 行政區：鄉鎮市區（村里代碼前 8 碼）或村里（圖徵的村里代碼，觸發器依幾何填，第 5 條）。
--    - 狀態（只有編輯者）：不選＝只看使用中；選了就看選的（已合併的一律不列）。
--      瀏覽頁（訪客、檢視者）一律只有地圖上看得到的：狀態可顯示、分類沒有設成不在地圖上顯示、有代表點。
--    - 屬性（檢視者以上）：先選一個分類，欄位要在那條分類路徑上（core.path_attr_defs）；依型別：文字＝包含、數字與日期＝範圍、
--      是否＝是／否、代碼＝其中一個。值只看自己的（Group 不繼承，第 26 條）。交通另有「層級」（圖徵的 attrs.level，空＝地面）。
--    - 排序（使用者決定「地圖範圍內的排在前面」）：代表點在送來的地圖範圍內的在前，同一組依離地圖中心的距離，再依 id；
--      沒有代表點的（沒有幾何的圖徵，只有編輯頁列得到）排最後。
--    - 每筆帶查詢用的圖層與形狀（同搜尋：地標點、建物、交通線、交通面、水系線、水系面、新圖層），瀏覽頁點一筆查屬性用。
--    權限在這裡再擋一次（後端也擋）：訪客送屬性條件、非編輯者送狀態都丟錯。條件的值都以參數或 %L 帶入。
--
-- 改壞開關（冒煙測試檔頭）：filter_type_no_desc、filter_guest_attrs、filter_view_order_off、filter_hidden_types（第 248 項）。

-- ============================================================
-- 1. 選項
-- ============================================================
CREATE OR REPLACE FUNCTION api.filter_options(p_role text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT COALESCE(jsonb_agg(jsonb_build_object('code', t.code, 'name', t.name_zh, 'parent', t.parent_code)
                                        ORDER BY t.sort_order NULLS LAST, t.code), '[]')
              FROM core.feature_type t
              WHERE t.state IN ('active', 'sorting') AND (p_role = 'editor' OR NOT t.hidden_eff)),
    'towns', (SELECT COALESCE(jsonb_agg(jsonb_build_object('code', z.code, 'name', z.town_name, 'villages', z.villages) ORDER BY z.code), '[]')
              FROM (SELECT left(v.village_code, 8) AS code, min(v.town_name) AS town_name,
                           jsonb_agg(jsonb_build_object('code', v.village_code, 'name', v.village_name) ORDER BY v.village_code) AS villages
                    FROM ref.village v
                    WHERE left(v.village_code, 8) IN (SELECT DISTINCT left(f.village_code, 8) FROM core.feature f WHERE f.village_code IS NOT NULL)
                    GROUP BY left(v.village_code, 8)) z),
    'statuses', CASE WHEN p_role = 'editor' THEN
                  (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh) ORDER BY s.sort_order)
                   FROM ref.feature_status s WHERE s.code <> 'merged') END)
$$;
REVOKE ALL ON FUNCTION api.filter_options(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.filter_options(text) TO fgis_app;

-- ============================================================
-- 2. 篩選
-- ============================================================
-- 條件（jsonb）：{types: [分類], towns: [8 碼], villages: [11 碼], statuses: [狀態], levels: [ground|elevated|underground],
--   attrType: 分類, attrs: [{id: 欄位編號, contains | min | max | from | to | value(bool) | values([代碼])}],
--   view: {bbox: [西, 南, 東, 北], center: [經度, 緯度]}, page: 1 起算}
-- 角色：guest（瀏覽頁沒登入）、viewer（瀏覽頁登入）、editor（編輯頁）
CREATE OR REPLACE FUNCTION api.filter_features(p jsonb, p_role text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  per        constant integer := 50;
  editor     boolean := p_role = 'editor';
  v_types    text[];
  v_towns    text[];
  v_villages text[];
  v_status   text[];
  v_levels   text[];
  v_attrtype text := NULLIF(p ->> 'attrType', '');
  v_conds    jsonb := COALESCE(p -> 'attrs', '[]');
  c          jsonb;
  d          jsonb;
  k          text;
  e          text;
  w          text := '';
  bbox       geometry;
  ctr        geometry;
  pg         integer := GREATEST(COALESCE((p ->> 'page')::integer, 1), 1);
  total      bigint;
  items      jsonb;
  base       text;
  v_codes    text[];
  v_acodes   text[];
  ae         text[] := '{}';
  ids        bigint[];
BEGIN
  IF p_role IS NULL OR p_role NOT IN ('guest', 'viewer', 'editor') THEN
    RAISE EXCEPTION '篩選的角色不正確';
  END IF;
  SELECT array_agg(x) INTO v_types FROM jsonb_array_elements_text(COALESCE(p -> 'types', '[]')) x;
  SELECT array_agg(x) INTO v_towns FROM jsonb_array_elements_text(COALESCE(p -> 'towns', '[]')) x;
  SELECT array_agg(x) INTO v_villages FROM jsonb_array_elements_text(COALESCE(p -> 'villages', '[]')) x;
  SELECT array_agg(x) INTO v_status FROM jsonb_array_elements_text(COALESCE(p -> 'statuses', '[]')) x;
  SELECT array_agg(x) INTO v_levels FROM jsonb_array_elements_text(COALESCE(p -> 'levels', '[]')) x;
  IF COALESCE(cardinality(v_status), 0) > 0 AND NOT editor THEN
    RAISE EXCEPTION '狀態只能在編輯頁篩選';
  END IF;
  IF (jsonb_array_length(v_conds) > 0 OR COALESCE(cardinality(v_levels), 0) > 0) AND p_role = 'guest' THEN   -- 改壞開關 filter_guest_attrs
    RAISE EXCEPTION '屬性條件要登入才能用';
  END IF;
  IF jsonb_array_length(v_conds) > 0 AND v_attrtype IS NULL THEN
    RAISE EXCEPTION '屬性條件要先選一個分類';
  END IF;
  IF jsonb_array_length(v_conds) > 20 OR COALESCE(cardinality(v_types), 0) > 200 OR COALESCE(cardinality(v_villages), 0) > 500 THEN
    RAISE EXCEPTION '篩選條件太多';
  END IF;
  IF pg > 2000 THEN
    RAISE EXCEPTION '頁數太大';
  END IF;
  IF jsonb_typeof(p -> 'view' -> 'bbox') = 'array' AND jsonb_array_length(p -> 'view' -> 'bbox') = 4 THEN
    bbox := ST_Transform(ST_MakeEnvelope((p -> 'view' -> 'bbox' ->> 0)::float8, (p -> 'view' -> 'bbox' ->> 1)::float8,
                                         (p -> 'view' -> 'bbox' ->> 2)::float8, (p -> 'view' -> 'bbox' ->> 3)::float8, 4326), 3826);
  END IF;
  IF jsonb_typeof(p -> 'view' -> 'center') = 'array' AND jsonb_array_length(p -> 'view' -> 'center') = 2 THEN
    ctr := ST_Transform(ST_SetSRID(ST_MakePoint((p -> 'view' -> 'center' ->> 0)::float8, (p -> 'view' -> 'center' ->> 1)::float8), 4326), 3826);
  END IF;

  -- 屬性條件：欄位要在選的分類的路徑上；每個條件組成一段比對式，迴圈之後全部放進同一列分類（屬於選的分類（含細類））
  FOR c IN SELECT * FROM jsonb_array_elements(v_conds) LOOP
    SELECT x INTO d FROM jsonb_array_elements(core.path_attr_defs(v_attrtype)) x WHERE x ->> 'id' = c ->> 'id';
    IF d IS NULL THEN
      RAISE EXCEPTION '屬性欄位 % 不在分類 % 的路徑上', c ->> 'id', v_attrtype;
    END IF;
    k := format('%L', d ->> 'id');
    e := CASE d ->> 'dataType'
      WHEN 'text' THEN
        CASE WHEN NULLIF(c ->> 'contains', '') IS NOT NULL
             THEN format('position(lower(%L) IN lower(fc.attrs ->> %s)) > 0', c ->> 'contains', k) END
      WHEN 'number' THEN
        concat_ws(' AND ', format('jsonb_typeof(fc.attrs -> %s) = ''number''', k),
                  CASE WHEN c ? 'min' AND c ->> 'min' IS NOT NULL THEN format('(fc.attrs ->> %s)::numeric >= %L::numeric', k, c ->> 'min') END,
                  CASE WHEN c ? 'max' AND c ->> 'max' IS NOT NULL THEN format('(fc.attrs ->> %s)::numeric <= %L::numeric', k, c ->> 'max') END)
      WHEN 'integer' THEN
        concat_ws(' AND ', format('jsonb_typeof(fc.attrs -> %s) = ''number''', k),
                  CASE WHEN c ? 'min' AND c ->> 'min' IS NOT NULL THEN format('(fc.attrs ->> %s)::numeric >= %L::numeric', k, c ->> 'min') END,
                  CASE WHEN c ? 'max' AND c ->> 'max' IS NOT NULL THEN format('(fc.attrs ->> %s)::numeric <= %L::numeric', k, c ->> 'max') END)
      WHEN 'date' THEN
        concat_ws(' AND ', format('jsonb_typeof(fc.attrs -> %s) = ''string''', k),
                  CASE WHEN NULLIF(c ->> 'from', '') IS NOT NULL THEN format('(fc.attrs ->> %s)::date >= %L::date', k, c ->> 'from') END,
                  CASE WHEN NULLIF(c ->> 'to', '') IS NOT NULL THEN format('(fc.attrs ->> %s)::date <= %L::date', k, c ->> 'to') END)
      WHEN 'bool' THEN
        CASE WHEN jsonb_typeof(c -> 'value') = 'boolean' THEN format('fc.attrs -> %s = %L::jsonb', k, (c -> 'value')::text) END
      WHEN 'code' THEN
        CASE WHEN jsonb_typeof(c -> 'values') = 'array' AND jsonb_array_length(c -> 'values') > 0
             THEN format('fc.attrs ->> %s = ANY (%L::text[])', k, (SELECT array_agg(x) FROM jsonb_array_elements_text(c -> 'values') x)) END
    END;
    IF e IS NULL THEN
      RAISE EXCEPTION '屬性「%」的條件沒有填值', d ->> 'name';
    END IF;
    ae := ae || e;
  END LOOP;
  IF cardinality(ae) > 0 THEN
    -- 全部條件在同一列分類（屬性存在分類列上，一條分類路徑一份）；分類同樣先展開成細類代碼，再找符合的圖徵一次
    -- （逐筆連分類樹的 EXISTS：2026-11-15 NAS 第三次試跑，建物＋R.C.、5 樓以上 4.8 秒，超過 3 秒上限）
    SELECT array_agg(DISTINCT a.type_code) INTO v_acodes FROM core.type_ancestor a WHERE a.ancestor = v_attrtype;
    w := w || format(E'\n    AND f.id IN (SELECT fc.feature_id FROM core.feature_class fc WHERE fc.type_code = ANY (%L::text[])'
                     '\n                 AND %s)', COALESCE(v_acodes, '{}'), array_to_string(ae, E'\n                 AND '));
  END IF;

  -- 只放實際有的條件（值以 %L 帶入）：固定寫成「$1 IS NULL OR …」時規劃器只能每一筆都跑一次子查詢
  -- （2026-11-13 NAS 第一次試跑：中區的便利商店 28 筆也要 8.4 秒、建物全部 17.7 秒）
  IF v_types IS NOT NULL THEN
    -- 分類：先展開成細類的代碼清單，再直接比對分類代碼。寫成「連分類樹」時規劃器估不到筆數（建物 30 萬筆估成 5,976），
    -- 選了逐筆查索引（2026-11-15 NAS 第二次試跑：建物全部 10 秒）；直接比對代碼有統計可用。
    -- 主要分類直接比對（pc 已經連進來），次要分類（全庫個位數）先查成一串 id：寫成「任一分類 IN (子查詢)」時
    -- 規劃器把不重複的圖徵數估成 4.4 萬（實際 30 萬），仍逐筆查圖徵表 30 萬次（第三次試跑：建物全部 2.0 秒）
    SELECT array_agg(DISTINCT a.type_code) INTO v_codes FROM core.type_ancestor a WHERE a.ancestor = ANY (v_types);   -- 改壞開關 filter_type_no_desc
    w := w || format(E'\n    AND (pc.type_code = ANY (%1$L::text[])'
                     '\n         OR f.id = ANY (ARRAY(SELECT tc.feature_id FROM core.feature_class tc'
                     '\n                              WHERE NOT tc.is_primary AND tc.type_code = ANY (%1$L::text[]))))', COALESCE(v_codes, '{}'));
  END IF;
  IF v_towns IS NOT NULL OR v_villages IS NOT NULL THEN
    -- 鄉鎮市區＝村里代碼的前 8 碼：寫成範圍（用得到 feature_village_idx），村里用等於
    SELECT string_agg(x, ' OR ') INTO e FROM (
      SELECT format('(f.village_code >= %L AND f.village_code < %L)', t, t || 'A') AS x FROM unnest(v_towns) t
      UNION ALL
      SELECT format('f.village_code = ANY (%L::bpchar[])', v_villages) WHERE v_villages IS NOT NULL) z;
    w := w || E'\n    AND (' || e || ')';
  END IF;
  IF v_levels IS NOT NULL THEN
    w := w || format(E'\n    AND COALESCE(NULLIF(f.attrs ->> ''level'', ''''), ''ground'') = ANY (%L::text[])', v_levels);
  END IF;
  base := format($q$
    FROM core.feature f
    JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
    JOIN core.feature_type pt ON pt.code = pc.type_code
    JOIN ref.feature_status s ON s.code = f.status
    WHERE f.status <> 'merged'
      AND %s%s$q$,
    CASE WHEN NOT editor THEN 's.is_visible AND NOT pt.hidden_eff AND f.rep_point IS NOT NULL'   -- 改壞開關 filter_hidden_types
         WHEN v_status IS NULL THEN 'f.status = ''active'''
         ELSE format('f.status = ANY (%L::text[])', v_status) END,
    w);

  -- 符合的圖徵只找一次：筆數與這一頁的 id 都從它取。這一頁直接排序取前 N 筆（不用整個結果的視窗函式）；地圖範圍內的在前、再依離中心的距離
  EXECUTE format($q$
    WITH c AS MATERIALIZED (SELECT f.id, f.rep_point %s)
    SELECT (SELECT count(*) FROM c),
           ARRAY(SELECT c.id FROM c
                 ORDER BY COALESCE($1::geometry IS NOT NULL AND c.rep_point && $1 AND ST_Intersects(c.rep_point, $1), false) DESC,   -- 改壞開關 filter_view_order_off
                          CASE WHEN $2::geometry IS NOT NULL THEN c.rep_point <-> $2 END NULLS LAST, c.id
                 LIMIT %s OFFSET %s)$q$, base, per, (pg - 1) * per)
  INTO total, ids USING bbox, ctr;

  -- 這一頁的明細：依取出的順序展開
  EXECUTE $q$
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
             'id', r.id, 'name', r.name, 'status', r.status, 'statusName', r.status_name, 'typeCode', r.type_code, 'typeName', r.type_name,
             'townName', vl.town_name, 'villageName', vl.village_name,
             'lon', ST_X(ll.g), 'lat', ST_Y(ll.g), 'inView', r.in_view,
             'layer', q.layer, 'geomId', q.geom_id) ORDER BY r.n), '[]')
    FROM (
      SELECT f.id, u.n, f.name, f.status, s.name_zh AS status_name, pc.type_code, pt.name_zh AS type_name, f.village_code, f.rep_point,
             COALESCE($2::geometry IS NOT NULL AND f.rep_point && $2 AND ST_Intersects(f.rep_point, $2), false) AS in_view
      FROM unnest($1::bigint[]) WITH ORDINALITY u (id, n)
      JOIN core.feature f ON f.id = u.id
      JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary
      JOIN core.feature_type pt ON pt.code = pc.type_code
      JOIN ref.feature_status s ON s.code = f.status
    ) r
    LEFT JOIN ref.village vl ON vl.village_code = r.village_code
    LEFT JOIN LATERAL (SELECT ST_Transform(r.rep_point, 4326) AS g) ll ON true
    -- 查詢用的圖層與形狀（同搜尋；地圖上沒有的是 NULL）。每一支先依主要分類擋（同 0042）：
    -- 不擋時每一筆都把交通、水系的 view 整個算一遍
    LEFT JOIN LATERAL (
      SELECT x.layer, x.geom_id FROM (
        SELECT 1 AS o, 'landmark_point'::text AS layer, NULL::bigint AS geom_id FROM pub.landmark_point lp
          WHERE split_part(r.type_code, '.', 1) = 'LMK' AND lp.id = r.id
        UNION ALL SELECT 2, 'building', NULL FROM pub.building bd WHERE split_part(r.type_code, '.', 1) = 'STR' AND bd.id = r.id
        UNION ALL SELECT 3, 'transport_line', tl.geom_id FROM pub.transport_line tl WHERE split_part(r.type_code, '.', 1) = 'TRN' AND tl.id = r.id
        UNION ALL SELECT 4, 'transport_area', ta.geom_id FROM pub.transport_area ta WHERE split_part(r.type_code, '.', 1) = 'TRN' AND ta.id = r.id
        UNION ALL SELECT 5, 'water_line', wl.geom_id FROM pub.water_line wl WHERE split_part(r.type_code, '.', 1) = 'WTR' AND wl.id = r.id
        UNION ALL SELECT 6, 'water_area', wa.geom_id FROM pub.water_area wa WHERE split_part(r.type_code, '.', 1) = 'WTR' AND wa.id = r.id
        UNION ALL SELECT 7, 'extra_feature', ex.geom_id FROM pub.extra_feature ex
          WHERE EXISTS (SELECT 1 FROM core.map_layer_main mm WHERE mm.main_code = split_part(r.type_code, '.', 1)) AND ex.id = r.id
      ) x ORDER BY x.o, x.geom_id LIMIT 1
    ) q ON true$q$
  INTO items USING ids, bbox;

  RETURN jsonb_build_object('total', total, 'page', pg, 'perPage', per, 'items', items);
END
$$;
REVOKE ALL ON FUNCTION api.filter_features(jsonb, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.filter_features(jsonb, text) TO fgis_app;
