-- 0070 沒有幾何的圖徵（22-4c 第一步 c1；決策紀錄第 22 條第 4 點、第 32 條；使用者 2026-11-01 決定）
--
-- 1. core.feature.no_geom：刻意沒有幾何（台灣大道、組織；路線之後再併入），與「應該有、還沒畫」分開。設了就不能有形狀，主分類不能是建物
--    （完整性檢查；core.feature 的 t95_integrity 改成新增與改 no_geom 時都檢查）。0041 的公路路線（沒有任何形狀的）一併標上。
-- 2. edit.create_bare(名稱, 分類, 子圖徵, 子圖徵的版本號)：新增沒有幾何的圖徵；給子圖徵時同時以 Group 收它（使用者選：從 Group 新增上級＋通用的新增，
--    兩個入口都用這一支；畫面在 c2）。
-- 3. 搜尋（api.search_features，0065 的本體）：沒有幾何的圖徵兩頁都找得到（使用者選）——成員（使用中的 Group 子圖徵、地圖上看得到的）有形狀才回，
--    kind＝group，外接範圍取成員的形狀；鄉鎮市區列成員經過的（村里代碼留空，使用者選）。
-- 4. edit.locate_feature（0065 的本體）：沒有幾何的位置、外接範圍取成員；多回 noGeom。
-- 5. api.feature_members(id)：一筆圖徵（地圖上看得到的）的 Group 子圖徵與它們經過的鄉鎮市區（瀏覽頁的查詢面板；訪客也用得到，成員本來就在地圖上）。
-- 地圖沿線照舊標成員自己的名稱（使用者選），圖磚不改。沒有幾何的圖徵不進 pub view：本來就靠形狀連進 pub view，不用另外排除。
--
-- 改壞開關（冒煙測試檔頭）：nogeom_shape_ok、nogeom_building_ok、search_no_group、members_any_status、locate_nogeom_no_pos（第 230 項）。

SET LOCAL fgis.source = 'seed:0070';
SET LOCAL fgis.reason = '0070 沒有幾何的圖徵（22-4c c1）';

-- ============================================================
-- 1. 欄位、完整性檢查
-- ============================================================
ALTER TABLE core.feature ADD COLUMN IF NOT EXISTS no_geom boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN core.feature.no_geom IS
  '刻意沒有幾何（台灣大道、組織、路線；決策紀錄第 22 條第 4 點）：不能有形狀；不進 pub view、圖磚，搜尋由成員（Group 子圖徵）找到';

-- 本體複製自 0068，只加 0070 那一段
CREATE OR REPLACE FUNCTION core.check_feature_integrity(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  n   integer;
  bad text;
  pt  text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature WHERE id = p_id) THEN
    RETURN;
  END IF;
  SELECT count(*), min(type_code) INTO n, pt FROM core.feature_class WHERE feature_id = p_id AND is_primary;
  IF n <> 1 THEN
    RAISE EXCEPTION '圖徵 % 必須恰好有一個主分類（目前 % 個）', p_id, n;
  END IF;
  -- 0070：設定成沒有幾何的（決策紀錄第 22 條第 4 點）：不能有形狀、主分類不能是建物；其餘形狀相關的檢查不適用
  IF (SELECT no_geom FROM core.feature WHERE id = p_id) THEN
    IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN
      RAISE EXCEPTION '圖徵 % 設定成沒有幾何，不能有形狀：要畫形狀先把「沒有幾何」取消', p_id;
    END IF;
    IF pt = 'STR.BLD' OR pt LIKE 'STR.BLD.%' THEN
      RAISE EXCEPTION '圖徵 % 的主分類是建物，建物一定要有建物面，不能設成沒有幾何', p_id;
    END IF;
    RETURN;
  END IF;
  -- 0068：已合併（Merge 掉、不留形狀，決策紀錄第 26 條）而且已經沒有任何形狀的，下面形狀相關的檢查都不適用
  IF EXISTS (SELECT 1 FROM core.feature WHERE id = p_id AND status = 'merged')
     AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN
    RETURN;
  END IF;
  -- 幾何角色由幾何的有效分類決定（0054；0010 起原本是圖徵的主分類）
  SELECT fg.role INTO bad
  FROM core.feature_geom fg
  WHERE fg.feature_id = p_id
    AND NOT EXISTS (
      SELECT 1 FROM core.feature_class fc
      WHERE fc.feature_id = p_id AND fc.type_code = COALESCE(fg.type_code, pt) AND fg.role = ANY (COALESCE(core.type_allowed_roles(fc.type_code), '{}'))
    )
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的幾何分類不允許幾何角色 %', p_id, bad;
  END IF;
  -- 規則 A（0054，決策紀錄第 22 條 2026-10-27 補充）：和主分類不同主要分類的分類，要掛在它自己的某個幾何上
  -- （湖心亭：面是棚架、點是亭）；沒有幾何代表它的，多半是在它裡面或上面運作的另一個單位
  SELECT s.type_code INTO bad
  FROM core.feature_class s
  WHERE s.feature_id = p_id AND NOT s.is_primary
    AND split_part(s.type_code, '.', 1) <> split_part(pt, '.', 1)
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom g WHERE g.feature_id = p_id AND g.type_code = s.type_code)
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom_class gc WHERE gc.feature_id = p_id AND gc.type_code = s.type_code)
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的分類 % 和主分類不屬於同一個主要分類，又沒有用在它的任何一個面或點上：如果是在它裡面或上面運作的另一個單位，請另建地標，以範圍（共用同一個面）或坐落於連結；如果是它本身的性質，請設成它某個面或點的分類（決策紀錄第 22 條）', p_id, bad;
  END IF;
  -- 建物面（角色 footprint、有效分類是建物）：主分類是建物的圖徵恰好一個；任何圖徵最多一個（pub.building 以圖徵 id 為主鍵）
  SELECT count(*) INTO n FROM core.feature_geom fg
  WHERE fg.feature_id = p_id AND fg.role = 'footprint'
    AND (COALESCE(fg.type_code, pt) = 'STR.BLD' OR COALESCE(fg.type_code, pt) LIKE 'STR.BLD.%');
  IF (pt = 'STR.BLD' OR pt LIKE 'STR.BLD.%') AND n <> 1 THEN
    RAISE EXCEPTION '建物圖徵 % 必須恰好有一個建物面（目前 % 個）', p_id, n;
  ELSIF n > 1 THEN
    RAISE EXCEPTION '圖徵 % 最多只能有一個建物面（目前 % 個）：好幾棟建物請各自建圖徵，再以 Group 歸到這一筆（決策紀錄第 26 條）', p_id, n;
  END IF;
END
$$;

DROP TRIGGER IF EXISTS t95_integrity ON core.feature;
CREATE CONSTRAINT TRIGGER t95_integrity AFTER INSERT OR UPDATE OF no_geom ON core.feature
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.trg_feature_integrity();

-- 0041 的公路路線：主分類在路線底下、沒有任何形狀、沒結束的
DO $$
DECLARE n integer;
BEGIN
  UPDATE core.feature f SET no_geom = true
  WHERE NOT f.no_geom
    AND f.status NOT IN ('merged', 'duplicate')
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom g WHERE g.feature_id = f.id)
    AND EXISTS (SELECT 1 FROM core.feature_class c WHERE c.feature_id = f.id AND c.is_primary
                AND (c.type_code = 'TRN.ROUTE' OR c.type_code LIKE 'TRN.ROUTE.%'));
  GET DIAGNOSTICS n = ROW_COUNT;
  RAISE NOTICE '0070：沒有幾何的路線標上 % 筆', n;
END $$;

-- ============================================================
-- 2. 新增沒有幾何的圖徵
-- ============================================================
CREATE OR REPLACE FUNCTION edit.create_bare(p_name text, p_type text, p_child bigint DEFAULT NULL, p_child_base integer DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE nid bigint;
BEGIN
  PERFORM edit.require_actor();
  IF NULLIF(btrim(p_name), '') IS NULL THEN
    RAISE EXCEPTION '請填名稱：沒有幾何的圖徵在地圖上看不到，靠名稱找';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.feature_type WHERE code = p_type AND state = 'active') THEN
    RAISE EXCEPTION '請選擇分類（%不是可以選的分類）', COALESCE(p_type, '');
  END IF;
  IF p_type = 'STR.BLD' OR p_type LIKE 'STR.BLD.%' THEN
    RAISE EXCEPTION '建物一定要有建物面，不能新增沒有幾何的建物';
  END IF;
  INSERT INTO core.feature (name, status, no_geom) VALUES (btrim(p_name), 'active', true) RETURNING id INTO nid;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (nid, p_type, true);
  IF p_child IS NOT NULL THEN
    PERFORM edit.set_group(p_child, nid, true, p_child, p_child_base);
  END IF;
  RETURN nid;
END
$$;

-- ============================================================
-- 3. 搜尋找得到沒有幾何的圖徵（0065 的本體）
-- ============================================================
CREATE OR REPLACE FUNCTION api.search_features(
  q        text,
  near_lon double precision DEFAULT NULL,
  near_lat double precision DEFAULT NULL,
  lim      integer DEFAULT 10
) RETURNS TABLE (
  kind           text,      -- landmark（GeoServer 圖層 landmark_point）、building、transport、water；0070 起多一個 group（沒有幾何的圖徵）
  id             bigint,
  name           text,
  matched_name   text,      -- 不是主名稱比對到時：比對到的其他名稱或分類名稱
  match          text,      -- name、short、alias、historical、brand、en、class；0065 起多一個 id（以「#編號」找到）
  type_code      text,
  type_name      text,
  town_name      text,
  village_name   text,
  lon            double precision,
  lat            double precision,
  min_zoom       smallint,
  label_min_zoom smallint,
  -- 0041：點選與查詢用的圖層與 feature；線、面的外接範圍（縮放用；點為 NULL）。0060 起不回傳路線（kind 不會是 route）
  layer          text,      -- landmark_point、building、transport_line、water_line、water_area
  query_id       bigint,
  geom_id        bigint,    -- 主鍵 (id, geom_id) 的圖層才有
  min_lon        double precision,
  min_lat        double precision,
  max_lon        double precision,
  max_lat        double precision
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp SET jit = off SET random_page_cost = 1.1 AS $$
  WITH p AS (
    SELECT n.nq,
           replace(replace(replace(n.nq, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') AS pat,
           CASE WHEN near_lon BETWEEN 118 AND 124 AND near_lat BETWEEN 21 AND 27
                THEN ST_Transform(ST_SetSRID(ST_MakePoint(near_lon, near_lat), 4326), 3826) END AS near
    FROM (SELECT core.search_norm(q) AS nq) n
    WHERE n.nq <> ''
  ),
  hit AS (
    -- 0065：「#編號」直接找那一筆，排在最前面（第 0 級）。只認 # 或全形＃接數字；純數字照舊比對名稱（門牌、名稱裡的數字）。
    --       找到了能不能回傳，照樣由下方的 pub view 決定：地圖上看不到的（歇業、重複、不顯示的分類）瀏覽頁找不到
    SELECT f.id AS fid, 0 AS tier, NULL::text AS matched_name, 'id'::text AS match
    FROM core.feature f
    WHERE f.id = substring(q FROM '^\s*[#＃]\s*([0-9]{1,18})\s*$')::bigint
    UNION ALL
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
           COALESCE(vf.rep_point, k.rep_point) AS rep_point, vf.village_code, k.layer, k.query_id, k.geom_id, k.geom AS shape,
           -- 第 5～7 級（包含、別名包含、分類相符）併成一組、組內依距離（0022）；沒有 near 時距離都是 NULL，等於照舊依級數
           row_number() OVER (ORDER BY CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END,
                                       CASE WHEN p.near IS NOT NULL THEN COALESCE(vf.rep_point, k.rep_point) <-> p.near END NULLS LAST,
                                       b.tier, k.is_featured DESC, k.sort_key NULLS LAST, length(vf.name), b.fid) AS ord
    FROM best b
    CROSS JOIN p
    JOIN core.v_visible_feature vf ON vf.id = b.fid
    -- 種類與顯示設定一律取自 pub 的 view（地圖上有什麼，搜尋就只回什麼）；同時在兩者時算地標（地標性建物）。
    -- 分類比對到的只回地標
    CROSS JOIN LATERAL (
      SELECT x.kind, x.type_code, x.min_zoom, x.label_min_zoom, x.is_featured, x.sort_key, x.layer, x.query_id, x.geom_id, x.geom, x.rep_point
      FROM (
        SELECT 1 AS ord, 'landmark'::text AS kind, lp.type_code, lp.min_zoom, lp.label_min_zoom, lp.is_featured, lp.sort_key,
               'landmark_point'::text AS layer, lp.id AS query_id, NULL::bigint AS geom_id, NULL::geometry AS geom, NULL::geometry AS rep_point
        FROM pub.landmark_point lp WHERE lp.id = b.fid
        UNION ALL
        SELECT 2, 'building', bd.type_code, bd.min_zoom, bd.label_min_zoom, false, NULL::smallint,
               'building', bd.id, NULL::bigint, NULL::geometry, NULL::geometry
        FROM pub.building bd WHERE bd.id = b.fid AND b.match <> 'class'
        UNION ALL
        -- 0041：交通、水系（分類比對不回傳：使用者 2026-10-18 決定只比對名稱）。一個圖徵可有多個幾何：取中心線（geom_id 小的）
        -- 0060：路線停用，路線成員的路段照一般的路段回傳（原本由路線代表、不單獨回傳）
        -- 0042：新加的支先依候選圖徵的主要分類擋（只引用外層 vf，每個候選一次性判斷）；不擋時每個候選都把交通、水系的 view 整個算一遍
        SELECT 3, 'transport', tl.type_code, tl.min_zoom, tl.label_min_zoom, false, tl.sort_key,
               'transport_line', tl.id, tl.geom_id, tl.geom, NULL::geometry
        FROM pub.transport_line tl WHERE split_part(vf.primary_type, '.', 1) = 'TRN' AND tl.id = b.fid AND b.match <> 'class'
        UNION ALL
        SELECT 4, 'water', wl.type_code, wl.min_zoom, wl.label_min_zoom, false, wl.sort_key,
               'water_line', wl.id, wl.geom_id, wl.geom, NULL::geometry
        FROM pub.water_line wl WHERE split_part(vf.primary_type, '.', 1) = 'WTR' AND wl.id = b.fid AND b.match <> 'class'
        UNION ALL
        SELECT 5, 'water', wa.type_code, wa.min_zoom, NULL::smallint, false, NULL::smallint,
               'water_area', wa.id, wa.geom_id, wa.geom, NULL::geometry
        FROM pub.water_area wa WHERE split_part(vf.primary_type, '.', 1) = 'WTR' AND wa.id = b.fid AND b.match <> 'class'
        UNION ALL
        -- 0070：沒有幾何的圖徵（使用者 2026-11-01：兩頁都找得到）。成員＝使用中的 Group 子圖徵、地圖上看得到的；成員有形狀才回。
        --       外接範圍＝成員的形狀合起來、代表點＝它的中心；沒有圖層（查詢用 api.feature_members）。分類比對不回（同交通、水系）
        SELECT 6, 'group', vf.primary_type, NULL::smallint, NULL::smallint, false, NULL::smallint,
               NULL::text, b.fid, NULL::bigint, m.geom, ST_Centroid(ST_Envelope(m.geom))
        FROM (SELECT ST_Collect(g.geom) AS geom
              FROM core.feature f0
              JOIN core.feature_relation r ON r.to_feature = f0.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
              JOIN core.v_visible_feature cv ON cv.id = r.from_feature AND NOT pub.type_hidden(cv.primary_type)
              JOIN core.feature_geom fg ON fg.feature_id = cv.id AND fg.role IN ('anchor', 'site', 'footprint', 'surface', 'centerline')
              JOIN core.geom g ON g.id = fg.geom_id
              WHERE f0.id = b.fid AND f0.no_geom) m
        WHERE m.geom IS NOT NULL AND b.match <> 'class' AND NOT pub.type_hidden(vf.primary_type)
      ) x
      ORDER BY x.ord, x.geom_id LIMIT 1
    ) k
    WHERE COALESCE(vf.rep_point, k.rep_point) IS NOT NULL
    ORDER BY ord
    LIMIT least(greatest(COALESCE(lim, 10), 1), 50)
  )
  -- 坐標轉換、外接範圍、村里名稱只對取出的這幾筆做。線、面跨好幾個區時列出經過的區（0041），村里不列
  SELECT r.kind, r.fid, r.name, r.matched_name, r.match, r.type_code, t.name_zh,
         COALESCE(tw.towns, v.town_name), CASE WHEN tw.towns IS NULL THEN v.village_name END,
         ST_X(ll.g), ST_Y(ll.g), r.min_zoom, r.label_min_zoom,
         r.layer, r.query_id, r.geom_id, ST_XMin(bx.e), ST_YMin(bx.e), ST_XMax(bx.e), ST_YMax(bx.e)
  FROM ranked r
  CROSS JOIN LATERAL (SELECT ST_Transform(r.rep_point, 4326) AS g) ll
  LEFT JOIN LATERAL (SELECT ST_Transform(ST_Envelope(r.shape), 4326) AS e WHERE r.shape IS NOT NULL) bx ON true
  LEFT JOIN LATERAL (
    SELECT string_agg(z.town_name, '、' ORDER BY z.town_name) AS towns
    FROM (SELECT DISTINCT vt.town_name FROM ref.village vt
          WHERE r.shape IS NOT NULL AND vt.geom && r.shape AND ST_Intersects(vt.geom, r.shape)) z
    -- 0070：沒有幾何的圖徵沒有村里代碼（使用者選留空），只在一個區時也列成員所在的區
    HAVING count(*) > 1 OR (r.kind = 'group' AND count(*) > 0)
  ) tw ON true
  LEFT JOIN core.feature_type t ON t.code = r.type_code
  LEFT JOIN ref.village v ON v.village_code = r.village_code
  ORDER BY r.ord
$$;

-- ============================================================
-- 4. 編號定位：沒有幾何的取成員（0065 的本體）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.locate_feature(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT edit.relation_item(f.id) || jsonb_build_object(
    'noGeom', f.no_geom,
    'duplicateOf', (SELECT jsonb_build_object('id', o.id, 'name', o.name)
                    FROM core.feature_relation r JOIN core.feature o ON o.id = r.to_feature
                    WHERE r.from_feature = f.id AND r.rel_type = 'duplicate_of' AND r.valid_to IS NULL
                    ORDER BY r.id DESC LIMIT 1),
    'mergedInto', (SELECT jsonb_build_object('id', o.id, 'name', o.name)
                   FROM core.feature_relation r JOIN core.feature o ON o.id = r.to_feature
                   WHERE r.from_feature = f.id AND r.rel_type = 'merged_into' AND r.valid_to IS NULL
                   ORDER BY r.id DESC LIMIT 1),
    'lon', round(ST_X(c.p)::numeric, 7), 'lat', round(ST_Y(c.p)::numeric, 7),
    'bbox', CASE WHEN bx.e IS NOT NULL THEN jsonb_build_array(round(ST_XMin(bx.e)::numeric, 7), round(ST_YMin(bx.e)::numeric, 7),
                                                              round(ST_XMax(bx.e)::numeric, 7), round(ST_YMax(bx.e)::numeric, 7)) END)
  FROM core.feature f
  -- 外接範圍：所有形狀（含已不在地圖上的圖徵）；0070：沒有幾何的取使用中的 Group 子圖徵（任何狀態，同編輯頁的「#編號」）的形狀
  LEFT JOIN LATERAL (
    SELECT ST_Collect(g.geom) AS g
    FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
    WHERE fg.feature_id = f.id
       OR (f.no_geom AND fg.feature_id IN (SELECT r.from_feature FROM core.feature_relation r
                                           WHERE r.to_feature = f.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL))
  ) sh ON true
  CROSS JOIN LATERAL (SELECT ST_Transform(ST_Envelope(sh.g), 4326) AS e) bx
  -- 位置：代表點（觸發器依 core.feature_rep_point 維護，0004、0007；只有線的也有）；0070：沒有幾何的取成員外接範圍的中心
  CROSS JOIN LATERAL (SELECT ST_Transform(COALESCE(f.rep_point, CASE WHEN f.no_geom THEN ST_Centroid(ST_Envelope(sh.g)) END), 4326) AS p) c
  WHERE f.id = p_id
$$;

-- ============================================================
-- 5. 成員與經過的鄉鎮市區（瀏覽頁的查詢面板）
-- ============================================================
CREATE OR REPLACE FUNCTION api.feature_members(p_id bigint) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  WITH me AS (
    SELECT vf.id, vf.name, vf.primary_type FROM core.v_visible_feature vf WHERE vf.id = p_id AND NOT pub.type_hidden(vf.primary_type)
  ),
  mem AS (
    SELECT cv.id, cv.name, cv.primary_type
    FROM me
    JOIN core.feature_relation r ON r.to_feature = me.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL
    JOIN core.v_visible_feature cv ON cv.id = r.from_feature AND NOT pub.type_hidden(cv.primary_type)
  ),
  shp AS (
    SELECT ST_Collect(g.geom) AS g
    FROM mem JOIN core.feature_geom fg ON fg.feature_id = mem.id AND fg.role IN ('anchor', 'site', 'footprint', 'surface', 'centerline')
    JOIN core.geom g ON g.id = fg.geom_id
  )
  SELECT jsonb_build_object(
    'id', me.id, 'name', me.name, 'typeCode', me.primary_type, 'typeName', t.name_zh, 'noGeom', f.no_geom,
    'members', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'name', m.name, 'typeName', mt.name_zh)
                                          ORDER BY m.name NULLS LAST, m.id)
                         FROM mem m LEFT JOIN core.feature_type mt ON mt.code = m.primary_type), '[]'::jsonb),
    'towns', COALESCE((SELECT jsonb_agg(z.town_name ORDER BY z.town_name)
                       FROM (SELECT DISTINCT vt.town_name FROM ref.village vt, shp
                             WHERE shp.g IS NOT NULL AND vt.geom && shp.g AND ST_Intersects(vt.geom, shp.g)) z), '[]'::jsonb))
  FROM me
  JOIN core.feature f ON f.id = me.id
  LEFT JOIN core.feature_type t ON t.code = me.primary_type
$$;

REVOKE ALL ON FUNCTION edit.create_bare(text, text, bigint, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION api.feature_members(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.create_bare(text, text, bigint, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION api.feature_members(bigint) TO fgis_app;
