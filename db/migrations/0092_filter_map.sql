-- 0092 篩選工具第二期：地圖只顯示符合的（開發期程第 10 項的 22-5；決策紀錄第 37 條「第二期」，使用者 2026-11-15 決定）
--
-- 圖磚只帶分類與少數屬性，行政區、其他屬性、狀態在瀏覽器裡判斷不了：每次移動地圖，前端向後端要目前畫面內符合的圖徵編號，
-- 依編號決定照常畫還是淡化；符合的另外在代表點畫小圓點（還沒到出現級的也看得到）。
--
-- 1. api.filter_where(條件, 角色)：第一期 api.filter_features 組條件的部分抽出來（FROM … WHERE …），清單與畫面內符合的共用，
--    條件與權限只寫一處。內容與 0091 相同（只搬位置），除了次要分類改成先查出 id（見函式裡的試算數字）；
--    只給本檔的兩支函式呼叫（不開給 fgis_app）。
-- 2. api.filter_features：改用 api.filter_where，其餘照 0091。
-- 3. api.filter_in_view(條件＋bbox, 角色)：畫面內符合的圖徵。
--    - 在畫面內＝有任何一個形狀碰到範圍，或代表點在範圍內（長的路、河，代表點常在畫面外）。
--    - 回傳 ids（全部符合的編號，排序）與 points（代表點在範圍內的：[編號, 經度, 緯度, …] 攤平）。
--    - 上限：編號 20,000 筆（超過回 truncated、不給編號，前端不淡化、提示要放大）；小圓點 5,000 個（超過不給 points，提示要放大）。
--      條件可以帶 maxIds、maxPoints 調得更小（測試用；不能調大）。
--
-- 改壞開關（冒煙測試檔頭）：filter_type_no_desc、filter_guest_attrs、filter_hidden_types、filter_secondary_class_off 改到 api.filter_where
-- （第 248、249 項）；filter_view_order_off 照舊在 api.filter_features；新增 filter_inview_bbox_off、filter_inview_exists_bbox_off、
-- filter_inview_cap_off（第 249 項）。
-- 「在畫面內」依情況選兩種寫法之一（見 api.filter_in_view 裡的試算數字）。

-- ============================================================
-- 1. 條件（清單與畫面內符合的共用）
-- ============================================================
-- 條件（jsonb）：{types, towns, villages, statuses, levels, attrType, attrs}（格式見 0091）
-- 角色：guest（瀏覽頁沒登入）、viewer（瀏覽頁登入）、editor（編輯頁）
-- 回傳：FROM core.feature f（pc 主要分類、pt 分類、s 狀態）… WHERE …（值以 %L 帶入）
CREATE OR REPLACE FUNCTION api.filter_where(p jsonb, p_role text) RETURNS text
LANGUAGE plpgsql STABLE SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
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
  v_codes    text[];
  v_acodes   text[];
  v_sec      bigint[];
  ae         text[] := '{}';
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
    -- 分類：先展開成細類的代碼清單，再直接比對分類代碼（連分類樹時規劃器估不到筆數，0091 第二次試跑）。
    -- 次要分類（全庫個位數）先查出圖徵 id：沒有就只比主要分類（用得到分類的索引），有的話把那幾個 id 以字面值放進 OR，
    -- 而且兩邊都比同一張表（pc.type_code、pc.feature_id）：兩個索引可以合併（BitmapOr）；寫成 f.id 時地標全部 z13 仍 2.25 s（第四次試跑）。
    -- 0091 寫成「OR f.id = ANY (ARRAY(子查詢))」時 OR 讓分類的索引用不到：清單的地標全部 0.17 → 0.45 s；
    -- 畫面內符合的改成逐筆查（EXISTS）後更明顯——便利商店 z17 2.09 s，同一個查詢不帶 OR 只要 5.5 ms（2026-11-15 NAS 第三次試跑）
    SELECT array_agg(DISTINCT a.type_code) INTO v_codes FROM core.type_ancestor a WHERE a.ancestor = ANY (v_types);   -- 改壞開關 filter_type_no_desc
    v_codes := COALESCE(v_codes, '{}');
    SELECT array_agg(DISTINCT tc.feature_id ORDER BY tc.feature_id) INTO v_sec
    FROM core.feature_class tc WHERE NOT tc.is_primary AND tc.type_code = ANY (v_codes);   -- 改壞開關 filter_secondary_class_off
    w := w || CASE WHEN v_sec IS NULL THEN format(E'\n    AND pc.type_code = ANY (%L::text[])', v_codes)
                   ELSE format(E'\n    AND (pc.type_code = ANY (%L::text[]) OR pc.feature_id = ANY (%L::bigint[]))', v_codes, v_sec) END;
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
  RETURN format($q$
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
END
$$;
REVOKE ALL ON FUNCTION api.filter_where(jsonb, text) FROM PUBLIC;

-- ============================================================
-- 2. 清單（0091，條件改用 api.filter_where）
-- ============================================================
-- 條件另有 view: {bbox: [西, 南, 東, 北], center: [經度, 緯度]}（範圍內的排前面）、page: 1 起算
CREATE OR REPLACE FUNCTION api.filter_features(p jsonb, p_role text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  per        constant integer := 50;
  bbox       geometry;
  ctr        geometry;
  pg         integer := GREATEST(COALESCE((p ->> 'page')::integer, 1), 1);
  total      bigint;
  items      jsonb;
  base       text;
  ids        bigint[];
BEGIN
  base := api.filter_where(p, p_role);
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

-- ============================================================
-- 3. 畫面內符合的（地圖只顯示符合的）
-- ============================================================
-- 條件另有 bbox: [西, 南, 東, 北]（經緯度，必填）；maxIds、maxPoints 只能調小、plan 指定寫法（測試用）
-- 回傳 {count, truncated, ids, points, pointsTruncated}：
--   count：畫面內符合的筆數（超過上限時是上限＋1）；truncated：超過編號上限（ids、points 都是 null）
--   ids：符合的編號（排序）；points：代表點在範圍內的 [編號, 經度, 緯度, …]（攤平，小數 6 位），超過小圓點上限時 null 且 pointsTruncated
CREATE OR REPLACE FUNCTION api.filter_in_view(p jsonb, p_role text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
DECLARE
  cap_ids    integer := GREATEST(LEAST(COALESCE((p ->> 'maxIds')::integer, 20000), 20000), 1);
  cap_pts    integer := GREATEST(LEAST(COALESCE((p ->> 'maxPoints')::integer, 5000), 5000), 0);
  base       text;
  bbox       geometry;
  n          bigint;
  ids        bigint[];
  npts       bigint;
  pts        jsonb;
  plan       text;
  n_cond     bigint;
  n_sp       bigint;
  spatial    text;
BEGIN
  base := api.filter_where(p, p_role);
  IF COALESCE(p ->> 'plan', '') NOT IN ('', 'in', 'exists') THEN
    RAISE EXCEPTION '寫法只能是 in 或 exists';
  END IF;
  IF NOT (jsonb_typeof(p -> 'bbox') = 'array' AND jsonb_array_length(p -> 'bbox') = 4) THEN
    RAISE EXCEPTION '要給地圖範圍';
  END IF;
  bbox := ST_Transform(ST_MakeEnvelope((p -> 'bbox' ->> 0)::float8, (p -> 'bbox' ->> 1)::float8,
                                       (p -> 'bbox' ->> 2)::float8, (p -> 'bbox' ->> 3)::float8, 4326), 3826);
  IF bbox IS NULL OR ST_IsEmpty(bbox) THEN
    RAISE EXCEPTION '地圖範圍不正確';
  END IF;

  -- 在畫面內＝有形狀的外接框碰到範圍（長的路、河代表點常在外面；只比外接框：多算進一點也只是多一個編號），或代表點在範圍內。
  -- 兩種寫法各有很慢的情況（2026-11-15 NAS 第二次試算，真實資料、EXPLAIN ANALYZE）：
  --   A 先找範圍內的形狀（IN）：範圍大時要把全部形狀找出來雜湊——便利商店 z13 1,338 ms、地標全部 z13 1,629 ms；建物全部 z17 379 ms
  --   B 逐筆查符合的有沒有形狀在範圍內（EXISTS）：便利商店 z13 5.5 ms、地標全部 z13 92 ms；建物全部 z17（30 萬筆逐筆查）4,402 ms
  -- 規劃器自己選不對（A 的範圍估得到，但「條件符合幾筆」與「範圍內有幾筆」的取捨它不會換成 B），所以先各數一次（都有 LIMIT，便宜）：
  -- 符合條件的不到 5,000 筆、或範圍內的圖徵超過 5 萬筆（範圍大，符合的很快就湊滿上限）用 B，其他用 A。
  -- plan＝'in'／'exists' 可以指定寫法（冒煙測試兩種都驗；後端不轉送）
  plan := NULLIF(p ->> 'plan', '');
  IF plan IS NULL THEN
    EXECUTE format('SELECT count(*) FROM (SELECT 1 %s LIMIT 5001) z', base) INTO n_cond;
    IF n_cond > 5000 THEN
      SELECT count(*) INTO n_sp FROM (SELECT 1 FROM core.feature r WHERE r.rep_point && bbox LIMIT 50001) z;
    END IF;
    plan := CASE WHEN n_cond <= 5000 OR n_sp > 50000 THEN 'exists' ELSE 'in' END;
  END IF;
  -- 範圍以字面值帶入（%L）：規劃器才估得到範圍內有幾筆（同 0091 條件以 %L 帶入的理由）
  spatial := CASE plan
    WHEN 'exists' THEN format(E'\n        AND (f.rep_point && %1$L::geometry OR EXISTS (SELECT 1 FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id'
                              '\n               WHERE fg.feature_id = f.id AND g.geom && %1$L::geometry))', bbox)   -- 改壞開關 filter_inview_exists_bbox_off
    ELSE format(E'\n        AND f.id IN (SELECT fg.feature_id FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE g.geom && %1$L::geometry'
                '\n                     UNION SELECT r.id FROM core.feature r WHERE r.rep_point && %1$L::geometry)', bbox) END;   -- 改壞開關 filter_inview_bbox_off

  -- 多取上限＋1 筆判斷有沒有超過（B 湊滿就停）
  EXECUTE format($q$
    WITH c AS MATERIALIZED (SELECT f.id %1$s%2$s LIMIT %3$s)
    SELECT (SELECT count(*) FROM c), ARRAY(SELECT c.id FROM c ORDER BY c.id)$q$,
    base, spatial, cap_ids + 1)
  INTO n, ids;

  IF n > cap_ids THEN   -- 改壞開關 filter_inview_cap_off
    RETURN jsonb_build_object('count', n, 'truncated', true, 'ids', NULL, 'points', NULL, 'pointsTruncated', true);
  END IF;
  -- 小圓點：代表點在範圍內的（超過上限就不算座標）
  SELECT count(*) INTO npts FROM core.feature f WHERE f.id = ANY (ids) AND f.rep_point && bbox;
  IF npts <= cap_pts THEN
    SELECT COALESCE(jsonb_agg(v ORDER BY o, k), '[]') INTO pts FROM (
      SELECT f.id AS o, z.k, z.v
      FROM core.feature f,
           LATERAL (SELECT ST_Transform(f.rep_point, 4326) AS g) ll,
           LATERAL (VALUES (1, to_jsonb(f.id)), (2, to_jsonb(round(ST_X(ll.g)::numeric, 6))), (3, to_jsonb(round(ST_Y(ll.g)::numeric, 6)))) z (k, v)
      WHERE f.id = ANY (ids) AND f.rep_point && bbox) y;
  END IF;
  RETURN jsonb_build_object('count', n, 'truncated', false, 'ids', to_jsonb(ids), 'points', pts, 'pointsTruncated', npts > cap_pts);
END
$$;
REVOKE ALL ON FUNCTION api.filter_in_view(jsonb, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.filter_in_view(jsonb, text) TO fgis_app;
