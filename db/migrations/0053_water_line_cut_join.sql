-- 0053 水系線的截斷、接合（決策紀錄第 23 條 2026-10-25 補充；開發期程 23-3）
-- 由 tools/dev/mk_0053.py 產生（edit.unmerge_landmarks 從 0047 原樣複製再加一段檢查）。
--
-- 使用者決定（2026-10-25）：
--   1. 截斷：在線上點斷開點，一條線變成同一筆水系的兩條線；斷點之後順著畫線方向接下去的段一起變成新的那條
--   2. 接合：兩條相連的線合成一條；不同筆的線也可以，先把後選那條的水系合併進先選的（後端在同一個交易裡先呼叫 edit.merge_water）
--   3. 方向對不起來時以先選的為準，後選的自動反轉
-- 形狀由編輯頁算（預覽與存檔用同一份結果），這裡只檢查「沒有改到形狀」：與原本的 Hausdorff 距離、總長度在容許誤差內
-- （容許誤差＝共端點容許距離 edit.shared_vertex_m 與形狀變動判定 edit.geom_moved_m 較大者：斷點是在地圖坐標上插的，
--  轉回 3826 後不一定剛好在原本的直線上）。反轉方向照一般的改形狀（edit.water_line，0049 的變動判定會算成修改），這裡不用做。

SET LOCAL fgis.source = 'seed:0053';
SET LOCAL fgis.reason = '0053 水系線的截斷、接合（決策紀錄第 23 條 2026-10-25 補充）';

-- 形狀 p_gid 是不是水系（沒被合併）的線；是的話回傳那一列連結
CREATE OR REPLACE FUNCTION edit.water_line_link(p_gid bigint, p_what text) RETURNS core.feature_geom
LANGUAGE plpgsql AS $$
DECLARE l core.feature_geom%ROWTYPE;
BEGIN
  SELECT fg.* INTO l FROM core.feature_geom fg
  WHERE fg.geom_id = p_gid AND fg.role = 'centerline' AND core.is_water(fg.feature_id)
  ORDER BY fg.feature_id LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION '形狀 % 不是水系的線，不能%', p_gid, p_what;
  END IF;
  IF (SELECT status FROM core.feature WHERE id = l.feature_id) = 'merged' THEN
    RAISE EXCEPTION '這條線所屬的水系已經被合併，不能%', p_what;
  END IF;
  RETURN l;
END
$$;

-- ============================================================
-- 1. 截斷：p_keep 留在原本的形狀、p_take 另存一個新形狀（同一筆水系、同樣的單線標記與比例尺）；回傳新形狀的 id
-- ============================================================
CREATE OR REPLACE FUNCTION edit.cut_water_line(p_gid bigint, p_base integer, p_keep geometry, p_take geometry)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  l    core.feature_geom%ROWTYPE;
  og   geometry;
  kg   geometry;
  tg   geometry;
  tol  numeric := GREATEST(core.setting_value('edit.shared_vertex_m'), core.setting_value('edit.geom_moved_m'));
  ngid bigint;
BEGIN
  PERFORM edit.require_actor();
  l := edit.water_line_link(p_gid, '截斷');
  PERFORM edit.check_geom_version(p_gid, p_base);
  SELECT geom INTO og FROM core.geom WHERE id = p_gid;
  kg := edit.check_line(p_keep, '截斷後留下的那條線');
  tg := edit.check_line(p_take, '截斷出來的那條線');
  IF ST_HausdorffDistance(ST_Collect(kg, tg), og) > tol
     OR abs(ST_Length(kg) + ST_Length(tg) - ST_Length(og)) > tol THEN
    RAISE EXCEPTION '截斷後的兩條線和原本的線對不起來（截斷時不能改形狀；請重新載入後再截斷）';
  END IF;
  UPDATE core.geom SET geom = kg, method_code = 'manual_digitize' WHERE id = p_gid;
  INSERT INTO core.geom (geom, source_code, method_code)
  SELECT tg, g.source_code, 'manual_digitize' FROM core.geom g WHERE g.id = p_gid
  RETURNING id INTO ngid;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom, max_zoom, src, as_shape)
  VALUES (l.feature_id, ngid, 'centerline', l.min_zoom, l.max_zoom, l.src, l.as_shape);
  PERFORM edit.touch_feature(l.feature_id);
  RETURN ngid;
END
$$;

-- ============================================================
-- 2. 接合：同一筆水系的兩條線（p_a 先選、p_b 後選）合成一條，存在 p_a；p_b 的連結拿掉（形狀留著，異動有紀錄）。
--    不同筆的由後端先呼叫 edit.merge_water 合併成同一筆
-- ============================================================
CREATE OR REPLACE FUNCTION edit.join_water_lines(p_a bigint, p_a_base integer, p_b bigint, p_b_base integer, p_geom geometry)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  la  core.feature_geom%ROWTYPE;
  lb  core.feature_geom%ROWTYPE;
  ga  geometry;
  gb  geometry;
  g   geometry;
  sv  numeric := core.setting_value('edit.shared_vertex_m');
  tol numeric := GREATEST(core.setting_value('edit.shared_vertex_m'), core.setting_value('edit.geom_moved_m'));
  gap float8;
BEGIN
  PERFORM edit.require_actor();
  IF p_a IS NULL OR p_b IS NULL OR p_a = p_b THEN
    RAISE EXCEPTION '請選另一條線來接合';
  END IF;
  la := edit.water_line_link(p_a, '接合');
  lb := edit.water_line_link(p_b, '接合');
  IF la.feature_id <> lb.feature_id THEN
    RAISE EXCEPTION '兩條線不是同一筆水系：不同筆的要先合併';
  END IF;
  -- 依 id 順序上鎖（同合併）
  PERFORM edit.check_geom_version(LEAST(p_a, p_b), CASE WHEN p_a < p_b THEN p_a_base ELSE p_b_base END);
  PERFORM edit.check_geom_version(GREATEST(p_a, p_b), CASE WHEN p_a < p_b THEN p_b_base ELSE p_a_base END);
  SELECT geom INTO ga FROM core.geom WHERE id = p_a;
  SELECT geom INTO gb FROM core.geom WHERE id = p_b;
  SELECT min(ST_Distance(x.p, y.p)) INTO gap
  FROM (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(ga) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(ga) d) x
  CROSS JOIN (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(gb) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(gb) d) y;
  IF gap IS NULL OR gap > sv THEN
    RAISE EXCEPTION '兩條線的端點沒有接在一起（最近相距 % m，要在 % m 以內）：先把端點拖到一起（吸附）再接合', round(gap::numeric, 3), sv;
  END IF;
  g := edit.check_line(p_geom, '接合後的線');
  IF ST_NumGeometries(g) <> ST_NumGeometries(ga) + ST_NumGeometries(gb) - 1 THEN
    RAISE EXCEPTION '接合後應該是 % 段（現在 % 段）：請重新載入後再接合', ST_NumGeometries(ga) + ST_NumGeometries(gb) - 1, ST_NumGeometries(g);
  END IF;
  IF ST_HausdorffDistance(g, ST_Collect(ga, gb)) > tol
     OR abs(ST_Length(g) - ST_Length(ga) - ST_Length(gb)) > tol THEN
    RAISE EXCEPTION '接合後的線和原本的兩條對不起來（接合時不能改形狀；請重新載入後再接合）';
  END IF;
  UPDATE core.geom SET geom = g, method_code = 'manual_digitize' WHERE id = p_a;
  DELETE FROM core.feature_geom WHERE feature_id = lb.feature_id AND geom_id = p_b AND role = 'centerline';
  PERFORM edit.touch_feature(la.feature_id);
END
$$;

-- ============================================================
-- 3. 解除合併：搬過來的線、面有的被接合、拆開走了就不自動解除（0047 的本體，加一段檢查）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.unmerge_landmarks(p_merge_id bigint, p_keep_base integer)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  r     core.merge_record%ROWTYPE;
  today date := core.today_tw();
  x     bigint;
  g     bigint;
  rel   core.feature_relation%ROWTYPE;
BEGIN
  PERFORM edit.require_actor();
  SELECT * INTO r FROM core.merge_record WHERE id = p_merge_id FOR NO KEY UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION '找不到這次合併（%）', p_merge_id;
  END IF;
  IF r.undone_at IS NOT NULL THEN
    RAISE EXCEPTION '這次合併已經解除過了';
  END IF;
  PERFORM edit.check_version(r.keep_id, p_keep_base);
  IF (SELECT status FROM core.feature WHERE id = r.drop_id FOR NO KEY UPDATE) IS DISTINCT FROM 'merged' THEN
    RAISE EXCEPTION '被合併的那一筆已經不是「已合併」，無法自動解除';
  END IF;
  -- 0053：合併時搬過來的線、面有的已經不在保留者身上（被接合、拆開走了），搬回去會少一塊：不自動解除
  IF EXISTS (SELECT 1 FROM unnest(r.moved_geom_ids) m (gid)
             WHERE NOT EXISTS (SELECT 1 FROM core.feature_geom fg WHERE fg.feature_id = r.keep_id AND fg.geom_id = m.gid)) THEN
    RAISE EXCEPTION '合併之後，搬過來的線或面有的被接合或拆開過，已經不是合併時的樣子，不能自動解除合併';
  END IF;

  -- 1. 被合併者恢復原本的狀態；恢復顯示時，它的範圍面不能已被別的地標使用
  UPDATE core.feature SET status = r.drop_status, exist_to = r.drop_exist_to, exist_to_prec = r.drop_exist_to_prec
  WHERE id = r.drop_id;
  IF edit.is_visible(r.drop_status) THEN
    FOR g IN SELECT geom_id FROM core.feature_geom WHERE feature_id = r.drop_id AND role = 'footprint' ORDER BY 1 LOOP
      PERFORM edit.check_face_free(r.drop_id, g);
    END LOOP;
  END IF;
  UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
  WHERE id = r.merged_into_id AND valid_to IS NULL;

  -- 2. 這次加給保留者的分類、名稱拿掉（保留者後來把它改成主分類的不動）
  DELETE FROM core.feature_class WHERE feature_id = r.keep_id AND type_code = ANY (r.added_classes) AND NOT is_primary;
  DELETE FROM core.feature_name WHERE feature_id = r.keep_id AND id = ANY (r.added_name_ids);

  -- 3. 外部識別碼搬回（還在保留者身上的才搬）
  UPDATE core.external_id e SET feature_id = r.drop_id
  FROM jsonb_array_elements(r.moved_external) m
  WHERE e.feature_id = r.keep_id AND e.scheme = m ->> 0 AND e.external_id = m ->> 1 AND e.source_code = m ->> 2;

  -- 3b. 0047：水系合併時搬給保留者的線、面搬回（還在保留者身上的才搬；地標合併不搬形狀，這一步沒有東西）
  UPDATE core.feature_geom SET feature_id = r.drop_id
  WHERE feature_id = r.keep_id AND geom_id = ANY (r.moved_geom_ids);

  -- 4. 設施分區改回屬於被合併者（還屬於保留者的才改）
  FOREACH x IN ARRAY r.moved_parts LOOP
    UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
    WHERE from_feature = x AND to_feature = r.keep_id AND rel_type = 'part_of' AND valid_to IS NULL;
    IF FOUND THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
      VALUES (x, r.drop_id, 'part_of', today, 'confirmed');
      PERFORM edit.bump_version(x);
    END IF;
  END LOOP;

  -- 5. 合併時結束的關係重新建立（對象仍在使用中、目前沒有同樣的有效關係才建）
  FOR rel IN SELECT * FROM core.feature_relation WHERE id = ANY (r.ended_relation_ids) ORDER BY id LOOP
    IF edit.is_visible((SELECT status FROM core.feature WHERE id = rel.to_feature))
       AND NOT EXISTS (SELECT 1 FROM core.feature_relation
                       WHERE from_feature = rel.from_feature AND to_feature = rel.to_feature AND rel_type = rel.rel_type AND valid_to IS NULL) THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status, evidence)
      VALUES (rel.from_feature, rel.to_feature, rel.rel_type, today, rel.review_status, rel.evidence);
    END IF;
  END LOOP;

  UPDATE core.merge_record SET undone_at = now(), undone_by = core.current_actor() WHERE id = p_merge_id;
  PERFORM edit.bump_face_sharers(r.drop_id);   -- 被合併者的範圍面回到地標（H-1）
  PERFORM edit.bump_version(r.keep_id);
  PERFORM edit.bump_version(r.drop_id);
  RETURN r.drop_id;
END
$$;

REVOKE ALL ON FUNCTION edit.water_line_link(bigint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.cut_water_line(bigint, integer, geometry, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.join_water_lines(bigint, integer, bigint, integer, geometry) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.cut_water_line(bigint, integer, geometry, geometry) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.join_water_lines(bigint, integer, bigint, integer, geometry) TO fgis_app;
